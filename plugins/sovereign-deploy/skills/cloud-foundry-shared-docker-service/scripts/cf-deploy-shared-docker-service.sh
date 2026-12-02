#!/usr/bin/env bash
# Deploys a self-hosted Docker image as a shared service on Cloud Foundry into a
# services-<stage> space, with both internal (apps.internal) and public (custom
# domain) routes. Optionally pushes a separate migrator image as a task-only
# app (cf push --task) and triggers it via `cf run-task`. Publishes a
# <service>-info CUPS for downstream consumers.
#
# Prerequisites:
#   - cf CLI v8 installed
#   - jq installed
#   - CF_DOCKER_PASSWORD exported in the environment (registry pull token)
#   - Operator + migrator DB CUPS already exist in the publisher services-<stage>
#     space (provision via cloud-foundry-postgres-database --db-name-base ...)
#   - Custom domain already registered on CF (cloud-foundry-custom-domain skill)
#
# Usage:
#   ./cf-deploy-shared-docker-service.sh \
#     --api               <CF_API>                      \
#     --org               <PUBLISHER_CF_ORG>            \
#     --stage             <live|preview>                \
#     --service           <SERVICE_NAME>                \
#     --image             <REGISTRY_IMAGE>:<TAG>        \
#     --registry-username <REGISTRY_USERNAME>           \
#     --port              <CONTAINER_PORT>              \
#     --memory            <MEM>                         (e.g. 1G)
#     --disk              <DISK>                        (e.g. 1G)
#     --instances         <N>                           (e.g. 1)
#    [--strategy          <rolling|recreate>]           (update strategy for an
#                                                        existing app; default
#                                                        rolling = zero-downtime but
#                                                        needs ~2x memory transiently.
#                                                        recreate = brief downtime,
#                                                        1x memory — use on CF orgs
#                                                        whose quota can't absorb the
#                                                        rolling spike.)
#     --health-endpoint   <PATH>                        (e.g. /health)
#     --public-domain     <DOMAIN>                      (e.g. platform.example.com)
#    [--public-hostname   <HOSTNAME>]                   (single DNS label, e.g. preview;
#                                                        omit to map the apex route of
#                                                        --public-domain. CF hostnames
#                                                        cannot contain dots — register
#                                                        the intermediate level as its
#                                                        own CF domain instead.)
#     --operator-cups     <CUPS_NAME>                   (e.g. platform-live-db-operator)
#    [--db-url-env        <ENV_NAME>]                   (set <ENV_NAME> on the apps to the
#                                                        CUPS 'uri' credential — for services
#                                                        that read DB config from env vars
#                                                        instead of VCAP_SERVICES, e.g.
#                                                        PLATFORM__DATABASE__URL)
#    [--syslog-drain-url  <syslog-tls://...:514>]        (attach a STACKIT LogMe syslog
#                                                        drain: creates/updates a
#                                                        <service>-<stage>-logs CUPS and
#                                                        binds it so this service's logs
#                                                        are retained in the shared per-stage
#                                                        log store. Read it from the
#                                                        logme-<stage>-info discovery CUPS —
#                                                        see the cloud-foundry-logme-service
#                                                        skill. Omit to skip logging.)
#    [--migrator-image    <REGISTRY_IMAGE>:<TAG>]
#    [--migrator-cups     <CUPS_NAME>                   (required if --migrator-image is set)]
#    [--migrator-memory   <MEM>                         (default 256M)]
#    [--migrator-disk     <DISK>                        (default 1G; sized for the
#                                                        migrator image, which the task
#                                                        container has to unpack)]
#    [--migrator-command  "<command>"                   (required with --migrator-image;
#                                                        docker tasks don't fall back to
#                                                        the image CMD, e.g. "/migrator")]
#    [--env               KEY=VALUE]                    (repeatable)
#    [--passcode          <CF_PASSCODE>]                (omit if already logged in)

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
CF_API=""
CF_ORG=""
STAGE=""
SERVICE=""
IMAGE=""
REGISTRY_USERNAME=""
PORT=""
MEMORY="1G"
DISK="1G"
INSTANCES="1"
STRATEGY="rolling"   # rolling (zero-downtime, ~2x memory) | recreate (brief downtime, 1x memory)
HEALTH_ENDPOINT="/health"
PUBLIC_HOSTNAME=""
PUBLIC_DOMAIN=""
OPERATOR_CUPS=""
DB_URL_ENV=""
SYSLOG_DRAIN_URL=""
MIGRATOR_IMAGE=""
MIGRATOR_CUPS=""
MIGRATOR_MEMORY="256M"
MIGRATOR_DISK="1G"
MIGRATOR_COMMAND=""
ENV_PAIRS=()
CF_PASSCODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --api)               CF_API="$2";              shift 2 ;;
    --org)               CF_ORG="$2";              shift 2 ;;
    --stage)             STAGE="$2";               shift 2 ;;
    --service)           SERVICE="$2";             shift 2 ;;
    --image)             IMAGE="$2";               shift 2 ;;
    --registry-username) REGISTRY_USERNAME="$2";   shift 2 ;;
    --port)              PORT="$2";                shift 2 ;;
    --memory)            MEMORY="$2";              shift 2 ;;
    --disk)              DISK="$2";                shift 2 ;;
    --instances)         INSTANCES="$2";           shift 2 ;;
    --strategy)          STRATEGY="$2";            shift 2 ;;
    --health-endpoint)   HEALTH_ENDPOINT="$2";     shift 2 ;;
    --public-hostname)   PUBLIC_HOSTNAME="$2";     shift 2 ;;
    --public-domain)     PUBLIC_DOMAIN="$2";       shift 2 ;;
    --operator-cups)     OPERATOR_CUPS="$2";       shift 2 ;;
    --db-url-env)        DB_URL_ENV="$2";          shift 2 ;;
    --syslog-drain-url)  SYSLOG_DRAIN_URL="$2";    shift 2 ;;
    --migrator-image)    MIGRATOR_IMAGE="$2";      shift 2 ;;
    --migrator-cups)     MIGRATOR_CUPS="$2";       shift 2 ;;
    --migrator-memory)   MIGRATOR_MEMORY="$2";     shift 2 ;;
    --migrator-disk)     MIGRATOR_DISK="$2";       shift 2 ;;
    --migrator-command)  MIGRATOR_COMMAND="$2";    shift 2 ;;
    --env)               ENV_PAIRS+=("$2");        shift 2 ;;
    --passcode)          CF_PASSCODE="$2";         shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

# ── Validate required args ──────────────────────────────────────────────────
for var in CF_API CF_ORG STAGE SERVICE IMAGE REGISTRY_USERNAME PORT \
           PUBLIC_DOMAIN OPERATOR_CUPS; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var//_/-} is required." >&2; exit 1
  fi
done

if [[ "$STAGE" != "live" && "$STAGE" != "preview" ]]; then
  echo "Error: --stage must be 'live' or 'preview' (got: '$STAGE')." >&2; exit 1
fi

if [[ "$STRATEGY" != "rolling" && "$STRATEGY" != "recreate" ]]; then
  echo "Error: --strategy must be 'rolling' or 'recreate' (got: '$STRATEGY')." >&2; exit 1
fi

if [[ -z "${CF_DOCKER_PASSWORD:-}" ]]; then
  echo "Error: CF_DOCKER_PASSWORD must be exported in the environment (registry pull token)." >&2
  exit 1
fi

# Migrator: image and CUPS go together
if [[ -n "$MIGRATOR_IMAGE" && -z "$MIGRATOR_CUPS" ]]; then
  echo "Error: --migrator-cups is required when --migrator-image is set." >&2; exit 1
fi
# Docker images expose no 'task' process type, so cf run-task needs an explicit
# command (the image's CMD is not used as a fallback).
if [[ -n "$MIGRATOR_IMAGE" && -z "$MIGRATOR_COMMAND" ]]; then
  echo "Error: --migrator-command is required when --migrator-image is set (e.g. the image's CMD, like \"/migrator\")." >&2; exit 1
fi
if [[ -z "$MIGRATOR_IMAGE" && -n "$MIGRATOR_CUPS" ]]; then
  echo "Error: --migrator-image is required when --migrator-cups is set." >&2; exit 1
fi

# ── Prerequisites check ─────────────────────────────────────────────────────
for cmd in cf jq; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is not installed or not in PATH." >&2; exit 1
  fi
done

# ── Helpers ─────────────────────────────────────────────────────────────────
# Resolve the 'uri' credential of a user-provided service. Needed for apps that
# read DB config from env vars instead of parsing VCAP_SERVICES.
cups_uri() {
  local cups_name="$1" guid uri
  guid=$(cf service "$cups_name" --guid)
  uri=$(cf curl "/v3/service_instances/${guid}/credentials" | jq -r '.uri // empty')
  if [[ -z "$uri" ]]; then
    echo "Error: CUPS '${cups_name}' has no 'uri' credential." >&2
    return 1
  fi
  printf '%s' "$uri"
}

# ── Derived values ──────────────────────────────────────────────────────────
PUBLISHER_SPACE="services-${STAGE}"
# App names are stage-suffixed (<service>-<stage>) so live and preview are
# distinguishable across spaces and so the app name matches the internal route
# host below (no <stage>-<stage> duplication). The info CUPS stays <service>-info
# (its space is already stage-specific).
SERVICE_APP="${SERVICE}-${STAGE}"
MIGRATOR_APP="${SERVICE_APP}-migrator"
# Internal route hosts are unique per host+domain across the whole foundation,
# so the stage must be part of the host — and it equals the app name above.
INTERNAL_HOST="$SERVICE_APP"
INTERNAL_DOMAIN="apps.internal"
INTERNAL_URL="http://${INTERNAL_HOST}.${INTERNAL_DOMAIN}:${PORT}"
if [[ -n "$PUBLIC_HOSTNAME" ]]; then
  PUBLIC_FQDN="${PUBLIC_HOSTNAME}.${PUBLIC_DOMAIN}"
else
  PUBLIC_FQDN="$PUBLIC_DOMAIN"
fi
PUBLIC_URL="https://${PUBLIC_FQDN}"
INFO_CUPS="${SERVICE}-info"

echo "CF org           : $CF_ORG"
echo "Publisher space  : $PUBLISHER_SPACE"
echo "Service          : $SERVICE_APP"
echo "Image            : $IMAGE"
echo "Port             : $PORT"
echo "Memory / disk    : $MEMORY / $DISK"
echo "Instances        : $INSTANCES"
echo "Health endpoint  : $HEALTH_ENDPOINT"
echo "Internal URL     : $INTERNAL_URL"
echo "Public URL       : $PUBLIC_URL"
echo "Operator CUPS    : $OPERATOR_CUPS"
if [[ -n "$MIGRATOR_IMAGE" ]]; then
  echo "Migrator image   : $MIGRATOR_IMAGE"
  echo "Migrator CUPS    : $MIGRATOR_CUPS"
  echo "Migrator command : ${MIGRATOR_COMMAND:-<image CMD>}"
fi
echo "Env vars         : ${#ENV_PAIRS[@]} pair(s)"
echo "Info CUPS        : $INFO_CUPS"
if [[ -n "$SYSLOG_DRAIN_URL" ]]; then
  echo "Log drain        : ${SERVICE_APP}-logs -> ${SYSLOG_DRAIN_URL}"
fi
echo ""

# ── CF login ────────────────────────────────────────────────────────────────
if ! cf target &>/dev/null 2>&1; then
  if [[ -z "$CF_PASSCODE" ]]; then
    echo "Error: not logged in to CF. Re-run with --passcode <one-time-passcode>." >&2
    exit 1
  fi
  cf api "$CF_API"
  echo "Logging in to CF via SSO passcode..."
  cf login --sso-passcode "$CF_PASSCODE" -o "$CF_ORG" \
    || cf target -o "$CF_ORG"
fi
cf target -o "$CF_ORG" >/dev/null

# ── Ensure publisher space exists ───────────────────────────────────────────
if cf space "$PUBLISHER_SPACE" &>/dev/null; then
  echo "Space '$PUBLISHER_SPACE' already exists."
else
  echo "Creating space '$PUBLISHER_SPACE'..."
  cf create-space "$PUBLISHER_SPACE" -o "$CF_ORG"
fi
cf target -o "$CF_ORG" -s "$PUBLISHER_SPACE" >/dev/null

# ── Verify pre-existing CUPS ────────────────────────────────────────────────
if ! cf service "$OPERATOR_CUPS" &>/dev/null; then
  echo "Error: operator CUPS '${OPERATOR_CUPS}' not found in space '${PUBLISHER_SPACE}'." >&2
  echo "       Provision it first via:" >&2
  echo "         cloud-foundry-postgres-database --app-space ${PUBLISHER_SPACE} --db-name-base ${SERVICE}-${STAGE}" >&2
  exit 1
fi

if [[ -n "$MIGRATOR_IMAGE" ]] && ! cf service "$MIGRATOR_CUPS" &>/dev/null; then
  echo "Error: migrator CUPS '${MIGRATOR_CUPS}' not found in space '${PUBLISHER_SPACE}'." >&2
  echo "       Provision it together with the operator CUPS via:" >&2
  echo "         cloud-foundry-postgres-database --app-space ${PUBLISHER_SPACE} --db-name-base ${SERVICE}-${STAGE}" >&2
  exit 1
fi

# ── Push and run the migrator (if requested) ────────────────────────────────
if [[ -n "$MIGRATOR_IMAGE" ]]; then
  echo ""
  echo "╌╌╌ Migrator ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌"

  # Always delete + re-push so the new image tag is pulled
  if cf app "$MIGRATOR_APP" &>/dev/null; then
    echo "Deleting existing migrator app '$MIGRATOR_APP'..."
    cf delete -f "$MIGRATOR_APP"
  fi

  # --task stages the app (creating the droplet cf run-task needs) without
  # starting it and without a route. --no-start would skip staging entirely,
  # leaving run-task to fail with "Process task not found".
  echo "Pushing migrator app '$MIGRATOR_APP' (task-only, staged but not started)..."
  cf push "$MIGRATOR_APP" \
    --docker-image    "$MIGRATOR_IMAGE" \
    --docker-username "$REGISTRY_USERNAME" \
    -m "$MIGRATOR_MEMORY" -k "$MIGRATOR_DISK" \
    --task

  echo "Binding migrator CUPS '$MIGRATOR_CUPS'..."
  cf bind-service "$MIGRATOR_APP" "$MIGRATOR_CUPS"

  if [[ -n "$DB_URL_ENV" ]]; then
    echo "Setting ${DB_URL_ENV} from migrator CUPS uri..."
    cf set-env "$MIGRATOR_APP" "$DB_URL_ENV" "$(cups_uri "$MIGRATOR_CUPS")" >/dev/null
  fi

  # Forward env vars to the migrator too (it may need DB_NAME, SCHEMA, etc.)
  for pair in "${ENV_PAIRS[@]}"; do
    key="${pair%%=*}"
    val="${pair#*=}"
    cf set-env "$MIGRATOR_APP" "$key" "$val" >/dev/null
  done

  echo "Running migration task..."
  # A task does NOT inherit the app's -m/-k; without these flags it silently falls
  # back to the platform defaults (256M/512M here), so --migrator-disk would have no
  # effect on the migration itself. Pass them explicitly. Disk is not org-quota'd;
  # memory is (org quota "small" = 10G total), so raising --migrator-memory can be
  # rejected with "memory_in_mb exceeds organization memory quota".
  task_output=$(cf run-task "$MIGRATOR_APP" --command "$MIGRATOR_COMMAND" \
    -m "$MIGRATOR_MEMORY" -k "$MIGRATOR_DISK" --name "migrate-$(date +%s)")
  task_id=$(echo "$task_output" | awk '/task name:/{print $NF}' || true)
  echo "$task_output"

  # Poll task status until terminal
  echo "Waiting for migration task to complete..."
  for _ in $(seq 1 60); do
    status=$(cf tasks "$MIGRATOR_APP" | awk 'NR==4{print $3}')
    case "$status" in
      SUCCEEDED) echo "Migration task SUCCEEDED."; break ;;
      FAILED)
        echo "Error: migration task FAILED. Recent logs:" >&2
        cf logs "$MIGRATOR_APP" --recent || true
        exit 1
        ;;
      RUNNING|PENDING|"") sleep 5 ;;
      *) echo "Unexpected task status: $status"; sleep 5 ;;
    esac
  done

  if [[ "$status" != "SUCCEEDED" ]]; then
    echo "Error: migration task did not reach SUCCEEDED within timeout." >&2
    exit 1
  fi
fi

# ── Push the service app ────────────────────────────────────────────────────
echo ""
echo "╌╌╌ Service app ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌"

# First deploy vs. update need opposite orders, because --strategy rolling
# cannot be combined with --no-start:
#   - First deploy: push --no-start, then wire up bindings/env/routes, then start.
#   - Update: wire up bindings/env/routes on the existing app first, then do a
#     rolling push (which stages the new image and restarts with the new env).
if cf app "$SERVICE_APP" &>/dev/null; then
  APP_EXISTS=true
  echo "Service app '$SERVICE_APP' exists — wiring first, then rolling update."
else
  APP_EXISTS=false
  echo "Service app '$SERVICE_APP' does not exist — creating (staged, not started)."
  cf push "$SERVICE_APP" \
    --docker-image    "$IMAGE" \
    --docker-username "$REGISTRY_USERNAME" \
    -m "$MEMORY" -k "$DISK" -i "$INSTANCES" \
    --health-check-type http \
    --endpoint "$HEALTH_ENDPOINT" \
    --no-route --no-start
fi

echo "Binding operator CUPS '$OPERATOR_CUPS'..."
cf bind-service "$SERVICE_APP" "$OPERATOR_CUPS"

if [[ -n "$DB_URL_ENV" ]]; then
  echo "Setting ${DB_URL_ENV} from operator CUPS uri..."
  cf set-env "$SERVICE_APP" "$DB_URL_ENV" "$(cups_uri "$OPERATOR_CUPS")" >/dev/null
fi

# Set env vars
for pair in "${ENV_PAIRS[@]}"; do
  key="${pair%%=*}"
  val="${pair#*=}"
  echo "Setting env: $key"
  cf set-env "$SERVICE_APP" "$key" "$val" >/dev/null
done

# Attach the STACKIT LogMe syslog drain (if requested) so this service's logs are
# retained in the shared per-stage log store. Create/update the <service>-<stage>-logs
# CUPS from the drain URL and bind it; the drain activates on the start/rolling push
# below. Read the URL from the logme-<stage>-info CUPS (cloud-foundry-logme-service).
if [[ -n "$SYSLOG_DRAIN_URL" ]]; then
  LOGS_CUPS="${SERVICE_APP}-logs"
  if cf service "$LOGS_CUPS" &>/dev/null; then
    echo "Updating log-drain CUPS '$LOGS_CUPS'..."
    cf update-user-provided-service "$LOGS_CUPS" -l "$SYSLOG_DRAIN_URL"
  else
    echo "Creating log-drain CUPS '$LOGS_CUPS'..."
    cf create-user-provided-service "$LOGS_CUPS" -l "$SYSLOG_DRAIN_URL"
  fi
  echo "Binding log-drain CUPS '$LOGS_CUPS'..."
  cf bind-service "$SERVICE_APP" "$LOGS_CUPS"
fi

# Map internal route
if cf curl "/v3/routes?hosts=${INTERNAL_HOST}&domains=${INTERNAL_DOMAIN}" | jq -e '.resources | length > 0' >/dev/null; then
  echo "Internal route '${INTERNAL_HOST}.${INTERNAL_DOMAIN}' already exists; ensuring map..."
fi
echo "Mapping internal route ${INTERNAL_HOST}.${INTERNAL_DOMAIN} (port ${PORT})..."
cf map-route "$SERVICE_APP" "$INTERNAL_DOMAIN" --hostname "$INTERNAL_HOST" --app-protocol http1

# Map public route. Pre-check the domain via the JSON API (text output of
# `cf domains` proved flaky across runs); on an inconclusive check, warn and
# let cf map-route produce the authoritative error.
echo "Mapping public route ${PUBLIC_FQDN}..."
domain_found=false
for _ in 1 2; do
  if cf curl "/v3/domains?names=${PUBLIC_DOMAIN}" | jq -e '.resources | length > 0' >/dev/null 2>&1; then
    domain_found=true; break
  fi
  sleep 3
done
if [[ "$domain_found" != "true" ]]; then
  echo "Warning: domain '${PUBLIC_DOMAIN}' not visible via /v3/domains — attempting map-route anyway." >&2
  echo "         If it fails, register the domain first (cloud-foundry-custom-domain skill)." >&2
fi
if [[ -n "$PUBLIC_HOSTNAME" ]]; then
  cf map-route "$SERVICE_APP" "$PUBLIC_DOMAIN" --hostname "$PUBLIC_HOSTNAME"
else
  cf map-route "$SERVICE_APP" "$PUBLIC_DOMAIN"
fi

# Start (first deploy) or update an existing app via the chosen --strategy.
#
#   rolling  (default) — zero-downtime: cf stages a NEW instance alongside the
#            running one, then swaps. Needs ~2x the app's memory transiently, so
#            on a memory-constrained CF org the staging step fails with
#            "organization's memory limit exceeded: staging requires <MEM>".
#   recreate           — brief downtime, but only 1x memory: stop the old
#            instance first (freeing its quota), then push the new image. Use on
#            foundations whose org quota can't absorb rolling's transient 2x.
#
# Neither push uses --no-route: on an existing app that flag unmaps all routes
# that were just wired up. Without any route flag, cf push keeps the app's
# existing routes and does not add a default one.
# --redact-env on the pushes below: by this point the app carries secrets set via
# `cf set-env` above — notably $DB_URL_ENV, a Postgres URI *including the password*.
# A manifest-based `cf push` prints a diff of "current app env vs. manifest" and renders
# anything absent from the manifest as a removed entry WITH ITS VALUE, straight into the CI
# job log (see the cloud-foundry-deployment / -postgres-database skills, where this leaked a
# registry credential). These pushes are flag-based with no manifest, and that variant was not
# observed to print an env diff — so this flag is precautionary rather than a fix for a
# reproduced leak.
#
# It exists only on newer cf CLIs, and CI job images routinely lag. Passing it
# unconditionally is NOT safe: cf push aborts with "Incorrect Usage: unknown flag
# `redact-env'", and under --strategy recreate the app has already been stopped by
# then, so an unsupported flag turns a failed deploy into an outage. Detect it once
# and degrade to not redacting.
# Capture the help text, then match it. Do NOT pipe into `grep -q`: grep exits on the
# first match and can SIGPIPE cf, and under `set -o pipefail` that makes the pipeline
# non-zero even though the match succeeded. It is a race, so it fails intermittently -
# measured at 5 detections in 25 runs of the pipeline form vs 25/25 for this one.
REDACT_ENV=()
cf_push_help="$(cf push --help 2>&1 || true)"
case "$cf_push_help" in
  *--redact-env*) REDACT_ENV=(--redact-env) ;;
  *) echo "Note: this cf CLI has no --redact-env; pushing without it." >&2 ;;
esac
if [[ "$APP_EXISTS" == "true" ]]; then
  if [[ "$STRATEGY" == "rolling" ]]; then
    echo "Rolling-deploying service app (zero-downtime)..."
    cf push "$SERVICE_APP" \
      --docker-image    "$IMAGE" \
      --docker-username "$REGISTRY_USERNAME" \
      -m "$MEMORY" -k "$DISK" -i "$INSTANCES" \
      --health-check-type http \
      --endpoint "$HEALTH_ENDPOINT" \
      ${REDACT_ENV[@]+"${REDACT_ENV[@]}"} \
      --strategy rolling
  else
    # recreate: stop first so the old instance's memory is released before the
    # new one is staged — guarantees the push fits the org quota. Trades a brief
    # outage (between the stop and the new instance passing its health check)
    # for not needing the rolling 2x-memory headroom.
    echo "Recreate-deploying service app (brief downtime, low-quota safe)..."
    cf stop "$SERVICE_APP"
    cf push "$SERVICE_APP" \
      --docker-image    "$IMAGE" \
      --docker-username "$REGISTRY_USERNAME" \
      -m "$MEMORY" -k "$DISK" -i "$INSTANCES" \
      --health-check-type http \
      --endpoint "$HEALTH_ENDPOINT" \
      ${REDACT_ENV[@]+"${REDACT_ENV[@]}"}
  fi
else
  echo "Starting service app..."
  cf start "$SERVICE_APP"
fi

# ── Verify ──────────────────────────────────────────────────────────────────
echo ""
echo "Verifying service is healthy..."
# Poll the health endpoint itself rather than cf's human output. The previous loop
# matched `cf app` with /^state/, which matches nothing: the real lines are
# "requested state:   started" (starts with "requested") and an indented
# "     state     since". So $state was always empty, the loop never broke early,
# and every deploy burned all 30 iterations (~150s plus 30 cf calls) before falling
# through to a single un-retried probe. Polling HTTP tests what actually matters,
# needs no CLI output parsing, and returns as soon as the app serves traffic.
http_code="000"
for _ in $(seq 1 30); do
  http_code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 "${PUBLIC_URL}${HEALTH_ENDPOINT}" || echo "000")
  [[ "$http_code" == "200" ]] && break
  sleep 5
done

if [[ "$http_code" == "200" ]]; then
  echo "Health check OK (HTTP 200 on ${PUBLIC_URL}${HEALTH_ENDPOINT})."
else
  echo "Warning: health check returned HTTP ${http_code} on ${PUBLIC_URL}${HEALTH_ENDPOINT}." >&2
  echo "         The app may still be starting. Check 'cf logs ${SERVICE_APP} --recent'." >&2
fi

# ── Publish info CUPS ───────────────────────────────────────────────────────
echo ""
echo "Publishing info CUPS '${INFO_CUPS}'..."
INFO_PAYLOAD=$(jq -n \
  --arg internal_url "$INTERNAL_URL" \
  --arg public_url   "$PUBLIC_URL" \
  --arg host         "${INTERNAL_HOST}.${INTERNAL_DOMAIN}" \
  --arg port         "$PORT" \
  --arg app_name     "$SERVICE_APP" \
  --arg publisher_org "$CF_ORG" \
  --arg publisher_space "$PUBLISHER_SPACE" \
  '{
    internal_url:    $internal_url,
    public_url:      $public_url,
    host:            $host,
    port:            ($port|tonumber),
    app_name:        $app_name,
    publisher_org:   $publisher_org,
    publisher_space: $publisher_space
  }')

if cf service "$INFO_CUPS" &>/dev/null; then
  cf update-user-provided-service "$INFO_CUPS" -p "$INFO_PAYLOAD"
else
  cf create-user-provided-service "$INFO_CUPS" -p "$INFO_PAYLOAD"
fi

# ── Summary ─────────────────────────────────────────────────────────────────
echo ""
echo "✅  Shared service '${SERVICE_APP}' deployed in ${CF_ORG}/${PUBLISHER_SPACE}."
echo ""
echo "   Public URL    : $PUBLIC_URL"
echo "   Internal URL  : $INTERNAL_URL"
echo "   Info CUPS     : $INFO_CUPS  (in ${CF_ORG}/${PUBLISHER_SPACE})"
echo ""
echo "   Consumers wire up via:"
echo "     bash <skill-dir>/scripts/setup-cf-shared-service-consumer.sh \\"
echo "       --api               ${CF_API} \\"
echo "       --service           ${SERVICE} \\"
echo "       --publisher-org     ${CF_ORG} \\"
echo "       --publisher-space   ${PUBLISHER_SPACE} \\"
echo "       --consumer-org      <CONSUMER_ORG> \\"
echo "       --consumer-space    <CONSUMER_SPACE> \\"
echo "       --port              ${PORT}"
