#!/bin/sh
# Deploys one CF space: creates the app record, binds the database CUPS,
# stages the app (without starting it), runs Prisma migrations as a CF task,
# then starts the app.
#
# Order matters: services must be bound BEFORE staging so that VCAP_SERVICES
# is populated when the app first starts. Migrations run against the staged
# droplet before the app starts serving traffic, ensuring the schema is
# always current before the first request.
#
# Database credentials are injected automatically via VCAP_SERVICES from the
# bound CUPS — no DATABASE_URL variable needed in the CI pipeline.
#
# Required env vars (set in GitLab CI/CD):
#   CF_ORG         – CF organisation name
#   CF_SPACE       – CF space name (also used as the app name)
#
# CUPS are bound by convention: <CF_SPACE>-db-operator and <CF_SPACE>-db-migrator
# These must exist in the CF space (created by the cloud-foundry-postgres-database skill).

set -eu

echo "==> Targeting space: ${CF_SPACE}"
cf target -o "${CF_ORG}" -s "${CF_SPACE}"

# Optional cache/droplet reset (via CI variable CF_RESET=true).
# The CF nodejs buildpack keeps an app-GUID-scoped staging cache. After a run of
# broken deploys, stale files from old droplets can bleed into the new droplet
# (e.g. a leftover .profile.d script, or missing scripts/). Deleting the app +
# routes discards that cache (new GUID = empty cache); cf create-app/bind/push
# below recreate everything cleanly. The CUPS survive (space-scoped). NOTE: any
# runtime secrets set via `cf set-env` are lost — re-set them afterwards. Off by
# default so normal deploys never touch the app (or its secrets).
if [ "${CF_RESET:-}" = "true" ]; then
  echo "==> CF_RESET=true → deleting app + routes (discard buildpack cache)..."
  cf delete "${CF_SPACE}" -r -f || true
fi

echo "==> Ensuring app record exists..."
# Creates the app metadata so services can be bound before the first push.
# Idempotent: CF CLI v7+ returns exit 0 if the app already exists.
cf create-app "${CF_SPACE}" || true

echo "==> Binding database services..."
# cf bind-service is a no-op (exit 0) if already bound — safe to run every deploy.
# Binding before cf push ensures VCAP_SERVICES is populated when the app first starts.
cf bind-service "${CF_SPACE}" "${CF_SPACE}-db-operator"
cf bind-service "${CF_SPACE}" "${CF_SPACE}-db-migrator"

echo "==> Pushing app (upload only, no stage/start)..."
# Select the manifest for this space: live gets apex + www routes, preview gets
# the preview subdomain. Both manifests declare the routes declaratively so they
# survive redeployments.
case "${CF_SPACE}" in
  *-live)    MANIFEST="manifest-live.yml" ;;
  *-preview) MANIFEST="manifest-preview.yml" ;;
  *)         MANIFEST="manifest.yml" ;;
esac
echo "    Using ${MANIFEST}"
cd .next/standalone
# --redact-env is required, not cosmetic: before uploading, `cf push` prints a diff of
# "current app env vs. manifest". The secrets set below via `cf set-env` live in the app env
# but deliberately NOT in the manifest, so the diff renders each one as a removed entry —
# value included — into the CI job log, which anyone with Developer access can read.
# `cf set-env` itself masks its output; the push diff is what leaks. Note that pushing BEFORE
# set-env does not avoid this: from the SECOND deploy onward the previous deploy's values are
# already in the app env when the push runs.
cf push \
  --no-start \
  --redact-env \
  -f "${MANIFEST}"
cd - > /dev/null

echo "==> Configuring app environment..."
# App secrets must NOT live in the manifest — set them here from CI/CD variables.
# cf set-env takes effect on the next start — setting here before cf start is correct.
# Split them into two groups so a missing value fails fast at deploy time instead
# of producing a silently broken app:
#
# Required — the app cannot function without them. Listing a name here aborts the
# deploy if its CI/CD variable is unset (e.g. a GitLab Protected Variable not
# present on this branch/environment). Add one name per required secret:
for VAR in ; do   # e.g. NEXTAUTH_SECRET NEXTAUTH_URL — add your required secrets
  eval "VAL=\${${VAR}:-}"
  if [ -z "${VAL}" ]; then
    echo "ERROR: required variable '${VAR}' is not set (missing CI/CD variable?)."
    exit 1
  fi
  cf set-env "${CF_SPACE}" "${VAR}" "${VAL}"
done
# Optional — set only when present; the :- default makes an unset var a no-op
# (e.g. local runs). Add one name per optional secret:
for VAR in ; do
  eval "VAL=\${${VAR}:-}"
  [ -n "${VAL}" ] && cf set-env "${CF_SPACE}" "${VAR}" "${VAL}"
done
#
# Private-registry runtime deps (e.g. a company Nexus @scope): the buildpack's STAGING
# `npm install` resolves them via the registry in the bundle .npmrc (see cf-prepare-standalone.sh)
# and needs auth at staging time. Set the token here so it lands in the app env before staging;
# the name must match the ${VAR} the bundle .npmrc references:
#   cf set-env "${CF_SPACE}" NPM_TOKEN "$(printf '%s' "$REG_USER:$REG_PASS" | base64 | tr -d '\n')"

echo "==> Starting app (stages the fresh package; cf-start.js migrates before serving)..."
# IMPORTANT: `cf push --no-start` does NOT stage a droplet, so running migrations
# via a `cf run-task` here would hit no droplet (fresh app → "App is not staged")
# or a STALE one from a prior deploy. `cf start` stages the freshly-uploaded
# package; the migration runs inside the web start command (scripts/cf-start.js →
# scripts/cf-migrate.js, migrator CUPS) against the NEW droplet before traffic.
#
# On failure, dump the recent logs (incl. the migration output) — `cf start`
# otherwise reports only "failed" without the underlying error.
if ! cf start "${CF_SPACE}"; then
  echo "ERROR: App start / migration failed — recent app logs:"
  cf logs "${CF_SPACE}" --recent || true
  exit 1
fi

echo "==> Verifying process stability..."
# `cf start` succeeds as soon as every instance has passed its health check ONCE.
# For a worker process (health-check-type `process`) that only means "was
# spawned" — a worker that crashes seconds later still yields a green deploy
# while background jobs are silently dead (observed: a pg-boss major-upgrade
# schema wall crash-looped the worker behind a green deploy job). Require every
# process with desired instances > 0 to be fully running CONTINUOUSLY for
# STABLE_SECS (sampled every 5s); a fast crash-loop cannot survive that.
# Processes deliberately scaled to 0 are ignored.
STABLE_SECS=30
DEADLINE_SECS=180
deadline=$(( $(date +%s) + DEADLINE_SECS ))
stable_since=0
while :; do
  if out=$(cf app "${CF_SPACE}" 2>/dev/null) \
     && printf '%s\n' "${out}" | awk '
          /^type:/      { type=$2 }
          /^instances:/ { split($2, a, "/"); if (a[2] != 0 && a[1] != a[2]) { print "    not ready: " type " " $2; bad=1 } }
          END           { exit bad }'; then
    now=$(date +%s)
    [ "${stable_since}" -eq 0 ] && stable_since=${now}
    if [ $(( now - stable_since )) -ge "${STABLE_SECS}" ]; then
      echo "    All processes continuously running for ${STABLE_SECS}s."
      break
    fi
  else
    stable_since=0
  fi
  if [ "$(date +%s)" -ge "${deadline}" ]; then
    echo "ERROR: processes not stable after ${DEADLINE_SECS}s (crash loop?) — recent app logs:"
    cf logs "${CF_SPACE}" --recent || true
    exit 1
  fi
  sleep 5
done

echo "==> Deployment complete."
