#!/usr/bin/env bash
# Provisions a STACKIT LogMe (a9s LogMe2 - OpenSearch + Fluentd) log store as a
# shared, per-stage logging sink on Cloud Foundry, and publishes a discovery CUPS
# that downstream app spaces use to attach a syslog drain.
#
# LogMe is a syslog_drain service: apps do not talk to it directly. A service key
# yields a syslog_drain_url (syslog-tls://...:514); consumer spaces wrap that URL
# in a per-app syslog-drain CUPS (cf cups <space>-logs -l <url>) and bind their
# apps to it. The CF platform (not the app) delivers each app's logs to the drain,
# so it works across spaces/orgs with no network policy. Every drained message
# carries HOSTNAME=<org>.<space>.<app> and PROCID=[APP/PROC/WEB|WORKER/idx], so
# multiple apps + processes are distinguishable in OpenSearch Dashboards.
#
# Prerequisites:
#   - cf CLI v8 installed
#   - jq installed
#   - A CF org with a services-<stage> space (created here if missing)
#   - The 'logme' marketplace service available on the foundation (STACKIT: yes)
#
# Usage:
#   ./setup-cf-logme-service.sh \
#     --api             <CF_API>                    \
#     --org             <CF_ORG>                     \
#     --stage           <live|preview>              \
#    [--services-space  <SPACE>]                     (default services-<stage>)
#     --stackit-project <STACKIT_PROJECT>           (names the instance; not needed
#                                                     with --instance-name)
#    [--instance-name   <NAME>]                      (default <stackit-project>-logs-<stage>)
#    [--logme-service   <MARKETPLACE_SERVICE>]       (default: auto-resolved from
#                                                     `cf marketplace` by matching
#                                                     /logme/i — STACKIT: appcloud-logme2)
#    [--plan            <PLAN>]                       (default logme2-1.4.10-single —
#                                                     the smallest single-node plan;
#                                                     `cf marketplace -e <service>` lists
#                                                     the rest, e.g. logme2-2.8.50-single)
#    [--retention-days  <N>]                          (default 30; builds the default
#                                                     -c retention JSON as
#                                                     {"ism_deletion_after":"<N>d"} —
#                                                     LogMe2 uses OpenSearch ISM)
#    [--create-params   <JSON>]                       (raw -c provisioning params;
#                                                     overrides --retention-days)
#    [--passcode        <CF_PASSCODE>]                (omit if already logged in)

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
CF_API=""
CF_ORG=""
STAGE=""
STACKIT_PROJECT=""
SERVICES_SPACE=""
INSTANCE_NAME=""
LOGME_SERVICE=""
PLAN="logme2-1.4.10-single"
RETENTION_DAYS="30"
CREATE_PARAMS=""
CF_PASSCODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --api)            CF_API="$2";          shift 2 ;;
    --org)            CF_ORG="$2";          shift 2 ;;
    --stage)          STAGE="$2";           shift 2 ;;
    --stackit-project) STACKIT_PROJECT="$2"; shift 2 ;;
    --services-space) SERVICES_SPACE="$2";  shift 2 ;;
    --instance-name)  INSTANCE_NAME="$2";   shift 2 ;;
    --logme-service)  LOGME_SERVICE="$2";   shift 2 ;;
    --plan)           PLAN="$2";            shift 2 ;;
    --retention-days) RETENTION_DAYS="$2";  shift 2 ;;
    --create-params)  CREATE_PARAMS="$2";   shift 2 ;;
    --passcode)       CF_PASSCODE="$2";     shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

# ── Validate required args ──────────────────────────────────────────────────
for var in CF_API CF_ORG STAGE; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var//_/-} is required." >&2; exit 1
  fi
done

if [[ -z "$STACKIT_PROJECT" && -z "$INSTANCE_NAME" ]]; then
  echo "Error: --stackit-project is required (it names the instance <stackit-project>-logs-<stage>);" >&2
  echo "       pass --instance-name instead to keep an existing instance's name." >&2
  exit 1
fi

if [[ "$STAGE" != "live" && "$STAGE" != "preview" ]]; then
  echo "Error: --stage must be 'live' or 'preview' (got: '$STAGE')." >&2; exit 1
fi

# ── Prerequisites check ─────────────────────────────────────────────────────
for cmd in cf jq; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is not installed or not in PATH." >&2; exit 1
  fi
done

# ── Derived values ──────────────────────────────────────────────────────────
SERVICES_SPACE="${SERVICES_SPACE:-services-${STAGE}}"
INSTANCE_NAME="${INSTANCE_NAME:-${STACKIT_PROJECT}-logs-${STAGE}}"
SERVICE_KEY="${INSTANCE_NAME}-key"
INFO_CUPS="logme-${STAGE}-info"

# Default retention param: LogMe2 uses OpenSearch ISM, which deletes indices older
# than `ism_deletion_after` (a duration string, e.g. "30d"). Verified against the
# plan's provisioning schema on STACKIT. Override entirely with --create-params.
if [[ -z "$CREATE_PARAMS" ]]; then
  CREATE_PARAMS=$(jq -nc --arg after "${RETENTION_DAYS}d" '{ism_deletion_after:$after}')
fi

# ── CF login ────────────────────────────────────────────────────────────────
if ! cf target &>/dev/null 2>&1; then
  if [[ -z "$CF_PASSCODE" ]]; then
    echo "Error: not logged in to CF. Re-run with --passcode <one-time-passcode>." >&2
    exit 1
  fi
  cf api "$CF_API"
  echo "Logging in to CF via SSO passcode..."
  cf login --sso-passcode "$CF_PASSCODE" -o "$CF_ORG" || cf target -o "$CF_ORG"
fi
cf target -o "$CF_ORG" >/dev/null

# ── Ensure services-<stage> space exists ────────────────────────────────────
if cf space "$SERVICES_SPACE" &>/dev/null; then
  echo "Space '$SERVICES_SPACE' already exists."
else
  echo "Creating space '$SERVICES_SPACE'..."
  cf create-space "$SERVICES_SPACE" -o "$CF_ORG"
fi
cf target -o "$CF_ORG" -s "$SERVICES_SPACE" >/dev/null

# ── Resolve the LogMe marketplace service name ──────────────────────────────
if [[ -z "$LOGME_SERVICE" ]]; then
  echo "Resolving LogMe marketplace service..."
  LOGME_SERVICE=$(cf curl "/v3/service_offerings?per_page=200" \
    | jq -r '.resources[].name' | grep -iE 'logme' | head -n1 || true)
  if [[ -z "$LOGME_SERVICE" ]]; then
    echo "Error: could not auto-resolve a 'logme' service from the marketplace." >&2
    echo "       Run 'cf marketplace' and pass the exact name via --logme-service." >&2
    exit 1
  fi
  echo "Resolved LogMe service: $LOGME_SERVICE"
fi

echo ""
echo "CF org           : $CF_ORG"
echo "Services space   : $SERVICES_SPACE"
echo "LogMe service    : $LOGME_SERVICE"
echo "Plan             : $PLAN"
echo "Instance name    : $INSTANCE_NAME"
echo "Provision params : $CREATE_PARAMS"
echo "Info CUPS        : $INFO_CUPS"
echo ""

# ── Create the LogMe instance (idempotent) ──────────────────────────────────
if cf service "$INSTANCE_NAME" &>/dev/null; then
  echo "LogMe instance '$INSTANCE_NAME' already exists — skipping create."
else
  echo "Creating LogMe instance '$INSTANCE_NAME' (plan $PLAN)..."
  cf create-service "$LOGME_SERVICE" "$PLAN" "$INSTANCE_NAME" -c "$CREATE_PARAMS"
fi

# Poll provisioning until the last operation reaches a terminal state. a9s
# provisioning is asynchronous (dedicated ELK stack) and can take several minutes.
# Filter the LIST endpoint by name + space: a direct GET
# /v3/service_instances/<guid> is rejected as CF-NotFound ("Unknown request") on
# some STACKIT foundations, but the list-by-name filter is reliable.
echo "Waiting for LogMe instance to finish provisioning..."
SPACE_GUID=$(cf space "$SERVICES_SPACE" --guid | tr -d '[:space:]')
op=""
for _ in $(seq 1 120); do
  op=$(cf curl "/v3/service_instances?names=${INSTANCE_NAME}&space_guids=${SPACE_GUID}" \
       | jq -r '.resources[0].last_operation | "\(.type):\(.state)"')
  case "$op" in
    *:succeeded) echo "Provisioning $op."; break ;;
    *:failed)
      echo "Error: LogMe provisioning $op." >&2
      cf service "$INSTANCE_NAME" >&2 || true
      exit 1
      ;;
    *) sleep 10 ;;
  esac
done
if [[ "$op" != *:succeeded ]]; then
  echo "Error: LogMe instance did not reach 'succeeded' within timeout (last: ${op:-unknown})." >&2
  exit 1
fi

# ── Create a service key and extract the syslog drain + dashboard details ────
if ! cf service-key "$INSTANCE_NAME" "$SERVICE_KEY" &>/dev/null; then
  echo "Creating service key '$SERVICE_KEY'..."
  cf create-service-key "$INSTANCE_NAME" "$SERVICE_KEY"
fi

# cf service-key prints a header line then the credentials JSON. Slice from the
# first '{' so jq gets valid JSON regardless of the header wording.
KEY_JSON=$(cf service-key "$INSTANCE_NAME" "$SERVICE_KEY" | sed -n '/{/,$p')

# The service-key credentials expose the drain URL + OpenSearch host/user/pass/CA.
# Field layout verified against STACKIT appcloud-logme2: { cacrt, host, password,
# syslog_drain_url, username }. Parse the key for those; the OpenSearch Dashboards
# URL is NOT in the key — it is the service *instance's* dashboard_url (below).
SYSLOG_DRAIN_URL=$(echo "$KEY_JSON" | jq -r '
  .syslog_drain_url // .credentials.syslog_drain_url // empty' 2>/dev/null || true)
DASH_USER=$(echo "$KEY_JSON" | jq -r '.credentials.username // .username // empty' 2>/dev/null || true)
DASH_PASS=$(echo "$KEY_JSON" | jq -r '.credentials.password // .password // empty' 2>/dev/null || true)

# OpenSearch Dashboards URL from the service instance (a9s service dashboard).
DASHBOARD_URL=$(cf curl "/v3/service_instances?names=${INSTANCE_NAME}&space_guids=${SPACE_GUID}" \
  | jq -r '.resources[0].dashboard_url // empty' 2>/dev/null || true)

if [[ -z "$SYSLOG_DRAIN_URL" ]]; then
  echo "" >&2
  echo "Warning: could not auto-extract 'syslog_drain_url' from the service key." >&2
  echo "         Read it manually from the raw credentials below and re-run consumers" >&2
  echo "         with an explicit --syslog-drain-url:" >&2
  echo "$KEY_JSON" >&2
fi

# ── Publish discovery CUPS ──────────────────────────────────────────────────
echo ""
echo "Publishing discovery CUPS '${INFO_CUPS}'..."
INFO_PAYLOAD=$(jq -n \
  --arg syslog_drain_url "$SYSLOG_DRAIN_URL" \
  --arg dashboard_url    "$DASHBOARD_URL" \
  --arg instance_name    "$INSTANCE_NAME" \
  --arg publisher_org    "$CF_ORG" \
  --arg publisher_space  "$SERVICES_SPACE" \
  '{
    syslog_drain_url: $syslog_drain_url,
    dashboard_url:    $dashboard_url,
    instance_name:    $instance_name,
    publisher_org:    $publisher_org,
    publisher_space:  $publisher_space
  }')

if cf service "$INFO_CUPS" &>/dev/null; then
  cf update-user-provided-service "$INFO_CUPS" -p "$INFO_PAYLOAD"
else
  cf create-user-provided-service "$INFO_CUPS" -p "$INFO_PAYLOAD"
fi

# ── Summary ─────────────────────────────────────────────────────────────────
echo ""
echo "LogMe log store '${INSTANCE_NAME}' ready in ${CF_ORG}/${SERVICES_SPACE}."
echo ""
echo "   Syslog drain URL : ${SYSLOG_DRAIN_URL:-<read from service key manually>}"
echo "   Dashboard URL    : ${DASHBOARD_URL:-<see service key>}"
if [[ -n "$DASH_USER" ]]; then
  echo "   Dashboard login  : ${DASH_USER} / ${DASH_PASS}"
fi
echo "   Discovery CUPS   : ${INFO_CUPS}  (in ${CF_ORG}/${SERVICES_SPACE})"
echo ""
echo "   App spaces attach a drain via the deployment skills, or directly:"
echo "     cf target -o <ORG> -s <APP_SPACE>"
echo "     cf cups <APP_SPACE>-logs -l \"${SYSLOG_DRAIN_URL:-<syslog_drain_url>}\""
echo "     cf bind-service <APP> <APP_SPACE>-logs && cf restart <APP>"
