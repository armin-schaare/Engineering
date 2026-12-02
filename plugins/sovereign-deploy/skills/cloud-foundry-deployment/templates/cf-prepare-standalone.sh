#!/bin/sh
# Prepares the Next.js standalone bundle for Cloud Foundry deployment.
# Run from the app root after `<package-manager> run build`.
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
