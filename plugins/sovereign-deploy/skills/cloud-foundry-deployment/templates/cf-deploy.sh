#!/bin/sh
# Deploys one CF space.
#
# Required env vars (set in the GitLab CI/CD deploy job variables: block):
#   CF_ORG   – CF organisation name
#   CF_SPACE – CF space name (also used as the CF app name)
#
# Secret env vars (API keys, webhook URLs, etc.) must NOT go in the manifest.
# Store them as GitLab CI/CD project variables (CF_<SECRET_NAME>) and forward
# them in the deploy job variables: block. Then add a cf set-env call below
# in the "Configuring app environment" section.

set -eu

echo "==> Targeting space: ${CF_SPACE}"
cf target -o "${CF_ORG}" -s "${CF_SPACE}"

echo "==> Configuring app environment..."
# App secrets must NOT live in the manifest — set them here from CI/CD variables.
# cf set-env takes effect on the next start — setting here before cf push is correct.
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

echo "==> Ensuring log drain (STACKIT LogMe)..."
# Keep the <space>-logs syslog-drain CUPS in sync with the drain URL from CI, so
# rotation flows through the pipeline, and keep the app bound so its logs are
# retained in the shared LogMe store. The drain URL comes from the publisher's
# logme-<stage>-info discovery CUPS (see the cloud-foundry-logme-service skill).
# No-op when CF_SYSLOG_DRAIN_URL is unset, so projects without centralized logging
# are unaffected. Binding covers both the web and worker processes (same droplet).
if [ -n "${CF_SYSLOG_DRAIN_URL:-}" ]; then
  LOGS_CUPS="${CF_SPACE}-logs"
  if cf service "${LOGS_CUPS}" >/dev/null 2>&1; then
    cf update-user-provided-service "${LOGS_CUPS}" -l "${CF_SYSLOG_DRAIN_URL}"
  else
    cf create-user-provided-service "${LOGS_CUPS}" -l "${CF_SYSLOG_DRAIN_URL}"
  fi
  # Bind before push when the app already exists so the drain is active from the
  # restart that cf push performs. (On the very first deploy the app is created by
  # cf push below; the one-time Phase 2c bind+restart handles that initial case.)
  if cf app "${CF_SPACE}" >/dev/null 2>&1; then
    cf bind-service "${CF_SPACE}" "${LOGS_CUPS}" >/dev/null 2>&1 || true
  fi
fi

echo "==> Pushing app..."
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
# "current app env vs. manifest". Every secret set above via `cf set-env` lives in the app
# env but deliberately NOT in the manifest, so the diff renders each one as a removed entry
# — value included — into the CI job log, which anyone with Developer access can read.
# `cf set-env` itself masks its output; the push diff is what leaks. This bites from the
# SECOND deploy onward (on the first, the app env is still empty), which is why it survives
# the initial smoke test unnoticed.
cf push --redact-env -f "${MANIFEST}"

# First-ever deploy: the app was just created above, so bind the drain now. The
# drain activates on the next start/restage; steady-state deploys already bound
# it before the push above, so this is an idempotent no-op thereafter.
if [ -n "${CF_SYSLOG_DRAIN_URL:-}" ]; then
  cf bind-service "${CF_SPACE}" "${CF_SPACE}-logs" >/dev/null 2>&1 || true
fi

echo "==> Verifying process stability..."
# `cf push`/`cf start` succeed as soon as every instance has passed its health
# check ONCE. For a worker process (health-check-type `process`) that only means
# "was spawned" — a worker that crashes seconds later still yields a green deploy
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
