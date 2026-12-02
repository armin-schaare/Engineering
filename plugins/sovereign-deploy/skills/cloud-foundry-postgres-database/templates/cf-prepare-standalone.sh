#!/bin/sh
# Prepares the Next.js standalone bundle for Cloud Foundry deployment.
# Run from the app root after `next build`.
#
# Copies all CF deployment assets into .next/standalone/ so that
# `cf push` can be run directly from there.

set -eu

STANDALONE=".next/standalone"

echo "==> Copying static assets..."
cp -r .next/static "${STANDALONE}/.next/static"
# public/ is optional — some projects omit it
[ -d public ] && cp -r public "${STANDALONE}/public" || true

echo "==> Copying CF config..."
cp manifest-live.yml    "${STANDALONE}/"
cp manifest-preview.yml "${STANDALONE}/"
cp Procfile             "${STANDALONE}/"
cp .cfignore            "${STANDALONE}/"
cp -r scripts           "${STANDALONE}/scripts"

# Copy Prisma files only when the project uses Prisma (i.e. the prisma package
# is installed). When Prisma is absent the migration task exits early on its own.
if [ -d node_modules/prisma ]; then
  echo "==> Copying Prisma files..."
  # Next.js standalone does not bundle the generated Prisma client — copy it
  # explicitly so the app can query the database at runtime.
  # These dirs only exist once models are defined; the || true makes this a
  # no-op on a fresh scaffold with no models yet.
  [ -d node_modules/.prisma ] && cp -r node_modules/.prisma "${STANDALONE}/node_modules/.prisma" || true
  [ -d node_modules/@prisma ] && cp -r node_modules/@prisma "${STANDALONE}/node_modules/@prisma" || true
  # Prisma schema is needed by the migration task (cf run-task cf-migrate.js).
  [ -d prisma ] && cp -r prisma "${STANDALONE}/prisma" || true
  # Copy the Prisma CLI into prisma-cli/ instead of node_modules/ so that CF's
  # npm install does not treat it as a managed package. When prisma lives in
  # node_modules/, npm resolves its transitive dep @prisma/dev (PGLite — a
  # bundled Postgres, ~500 MB extracted) and installs it during CF staging,
  # bloating the droplet and exhausting the migration task container's disk quota.
  # cf-migrate.js invokes the CLI via `node prisma-cli/build/index.js` directly.
  # -L dereferences symlinks: pnpm stores packages as symlinks into .pnpm/,
  # so plain `cp -r` would copy the symlink itself (dangling on the CF dyno).
  cp -rL node_modules/prisma "${STANDALONE}/prisma-cli"
  # @prisma/config (loaded by `migrate deploy` to read prisma.config) EAGERLY
  # imports non-@prisma runtime deps (deepmerge-ts, c12, effect, empathic …) at
  # module load. Those must not resolve from the app-root node_modules: Next only
  # traces the files actually reached there (e.g. just deepmerge-ts/dist/index.cjs
  # once a prod dep like mailparser→html-to-text@10 pulls the CJS path), so the
  # ESM-only @prisma/config import of index.mjs fails (ERR_MODULE_NOT_FOUND) and
  # the migration crashes. cf-complete-prisma-cli.js mirrors the CLI's FULL
  # dependency closure into prisma-cli/node_modules/ so the CLI resolves everything
  # locally and completely. Build-time only — not invoked at runtime on the dyno.
  echo "==> Completing Prisma CLI dependency closure (self-contained)..."
  node scripts/cf-complete-prisma-cli.js "${STANDALONE}"
else
  echo "==> Skipping Prisma (not installed)."
fi

echo "==> Configuring for CF staging..."
# ignore-scripts stops the CF nodejs buildpack from re-running postinstall
# scripts (e.g. @prisma/client's `prisma generate`) during its native module
# rebuild step — the client was already generated at CI build time above.
# Prepend the project's .npmrc (if any): its scoped registry + auth let the buildpack's
# staging `npm install` resolve private @scope deps from their registry instead of 404/401ing
# against the default one. The auth token must be present in the staging env — set it via
# `cf set-env` in cf-deploy.sh (it must match the ${VAR} the project .npmrc references).
{ [ -f .npmrc ] && cat .npmrc; printf 'ignore-scripts=true\nfund=false\naudit=false\n'; } > "${STANDALONE}/.npmrc"
# Pin npm to 10.x in the standalone package.json. npm 11 is the buildpack
# default but OOMs in the CF staging container when traversing large
# node_modules trees. npm 10 handles the same tree with a fraction of the RAM.
node -e "const fs=require('fs'),p=JSON.parse(fs.readFileSync('${STANDALONE}/package.json','utf8'));p.engines=Object.assign(p.engines||{},{npm:'10.x'});fs.writeFileSync('${STANDALONE}/package.json',JSON.stringify(p))"
# Pre-generate package-lock.json so CF's npm install finds all deps already
# satisfied and exits in seconds instead of ~45s on every deploy.
# Must run in a clean temp dir: the standalone node_modules contains pnpm's
# .pnpm/ virtual store, which crashes npm's tree traversal with
# "Cannot read properties of null (reading 'isDescendantOf')".
LOCKGEN=$(mktemp -d)
cp "${STANDALONE}/package.json" "${LOCKGEN}/"
# Seed with the COMMITTED lockfile: npm then keeps every already-locked version that
# satisfies its range and only resolves what is genuinely missing. Without the seed,
# ALL ranges re-resolve against the registry at deploy time, so the droplet drifts
# from the versions the build used whenever upstream releases in between — and
# Next.js breaks hard on such build/runtime skew (a .next built by 16.2.12 crash-
# loops under a 16.3.0 runtime, which reads `experimental.instantInsights` off the
# older serialized config). pnpm projects have no package-lock.json to seed from;
# their ranges still re-resolve here — pin exact versions in package.json if the
# app is sensitive to build/runtime skew.
[ -f package-lock.json ] && cp package-lock.json "${LOCKGEN}/package-lock.json"
# Reuse the bundle .npmrc assembled above (scoped registry + auth + buildpack flags): otherwise
# this clean-dir install resolves private @scope deps against the default registry (404), and the
# generated lock won't match what staging installs. Auth token comes from the env (CI var / .env).
cp "${STANDALONE}/.npmrc" "${LOCKGEN}/.npmrc"
( cd "${LOCKGEN}" && npm install --package-lock-only --ignore-scripts --no-fund --no-audit )
cp "${LOCKGEN}/package-lock.json" "${STANDALONE}/package-lock.json"
rm -rf "${LOCKGEN}"

echo "==> Standalone bundle ready."
