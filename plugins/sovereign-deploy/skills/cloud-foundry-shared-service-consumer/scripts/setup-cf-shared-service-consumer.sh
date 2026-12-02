#!/usr/bin/env bash
# Wires a CF consumer space to a shared service published by
# cloud-foundry-shared-docker-service. Reads the <service>-info CUPS from the
# publisher's services-<stage> space, creates a per-consumer-space <service>
# CUPS with the resolved internal URL, and adds the cross-space network policy.
#
# Prerequisites:
#   - cf CLI v8 installed
#   - jq installed
#   - Publisher skill has already been run for this (service, stage) — the
#     <service>-info CUPS must exist in <publisher-org>/services-<stage>.
#
# Usage:
#   ./setup-cf-shared-service-consumer.sh \
#     --api              <CF_API>                \
#     --service          <SERVICE_NAME>          \
#     --publisher-org    <PUBLISHER_CF_ORG>      \
#     --publisher-space  <services-<stage>>      \
#     --consumer-org     <CONSUMER_CF_ORG>       \
#     --consumer-space   <CONSUMER_SPACE>        \
#     --port             <CONTAINER_PORT>        \
#    [--protocol         <tcp|udp>               (default: tcp)] \
#    [--passcode         <CF_PASSCODE>]          (omit if logged in)

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
CF_API=""
SERVICE=""
PUBLISHER_ORG=""
PUBLISHER_SPACE=""
CONSUMER_ORG=""
CONSUMER_SPACE=""
PORT=""
PROTOCOL="tcp"
CF_PASSCODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --api)              CF_API="$2";           shift 2 ;;
    --service)          SERVICE="$2";          shift 2 ;;
    --publisher-org)    PUBLISHER_ORG="$2";    shift 2 ;;
    --publisher-space)  PUBLISHER_SPACE="$2";  shift 2 ;;
    --consumer-org)     CONSUMER_ORG="$2";     shift 2 ;;
    --consumer-space)   CONSUMER_SPACE="$2";   shift 2 ;;
    --port)             PORT="$2";             shift 2 ;;
    --protocol)         PROTOCOL="$2";         shift 2 ;;
    --passcode)         CF_PASSCODE="$2";      shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for var in CF_API SERVICE PUBLISHER_ORG PUBLISHER_SPACE CONSUMER_ORG CONSUMER_SPACE PORT; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var//_/-} is required." >&2; exit 1
  fi
done

for cmd in cf jq; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is not installed or not in PATH." >&2; exit 1
  fi
done

INFO_CUPS="${SERVICE}-info"
CONSUMER_CUPS="$SERVICE"

echo "Service          : $SERVICE"
echo "Publisher        : ${PUBLISHER_ORG}/${PUBLISHER_SPACE} (info CUPS: ${INFO_CUPS})"
echo "Consumer         : ${CONSUMER_ORG}/${CONSUMER_SPACE} (CUPS: ${CONSUMER_CUPS})"
echo "Port / protocol  : ${PORT}/${PROTOCOL}"
echo ""

# ── CF login ────────────────────────────────────────────────────────────────
if ! cf target &>/dev/null 2>&1; then
  if [[ -z "$CF_PASSCODE" ]]; then
    echo "Error: not logged in to CF. Re-run with --passcode <one-time-passcode>." >&2
    exit 1
  fi
  cf api "$CF_API"
  echo "Logging in to CF via SSO passcode..."
  cf login --sso-passcode "$CF_PASSCODE" -o "$CONSUMER_ORG" \
    || cf target -o "$CONSUMER_ORG"
fi

# ── Read the publisher's info CUPS ──────────────────────────────────────────
echo "==> Reading info CUPS from ${PUBLISHER_ORG}/${PUBLISHER_SPACE}..."
cf target -o "$PUBLISHER_ORG" -s "$PUBLISHER_SPACE" >/dev/null

# MUST scope the lookup to the publisher SPACE. The /v2 query `?q=name:<x>` is NOT
# space-scoped — it returns every instance of that name the user can see (e.g. both
# services-live AND services-preview have `<service>-info`), and `.resources[0]` would
# then pick an arbitrary one. Without `q=space_guid:` a live wiring can silently read the
# preview info CUPS (and vice versa). Filter by the publisher space's GUID.
PUBLISHER_SPACE_GUID=$(cf space "$PUBLISHER_SPACE" --guid 2>/dev/null)
if [[ -z "$PUBLISHER_SPACE_GUID" ]]; then
  echo "Error: could not resolve GUID for space '${PUBLISHER_ORG}/${PUBLISHER_SPACE}'." >&2
  exit 1
fi
INFO_CREDS=$(cf curl \
  "/v2/user_provided_service_instances?q=name:${INFO_CUPS}&q=space_guid:${PUBLISHER_SPACE_GUID}" \
  | jq -r '.resources[0].entity.credentials // empty')

if [[ -z "$INFO_CREDS" || "$INFO_CREDS" == "null" ]]; then
  echo "Error: info CUPS '${INFO_CUPS}' not found in ${PUBLISHER_ORG}/${PUBLISHER_SPACE}." >&2
  echo "       Run cloud-foundry-shared-docker-service first for service '${SERVICE}' at stage '${PUBLISHER_SPACE#services-}'." >&2
  exit 1
fi

INTERNAL_URL=$(echo "$INFO_CREDS" | jq -r '.internal_url // empty')
PUBLIC_URL=$(  echo "$INFO_CREDS" | jq -r '.public_url   // empty')
INTERNAL_HOST=$(echo "$INFO_CREDS" | jq -r '.host // empty')
INFO_PORT=$(   echo "$INFO_CREDS" | jq -r '.port // empty')
PUB_APP=$(     echo "$INFO_CREDS" | jq -r '.app_name // empty')

for v in INTERNAL_URL INTERNAL_HOST INFO_PORT PUB_APP; do
  if [[ -z "${!v}" ]]; then
    echo "Error: info CUPS payload is missing field '${v,,}'. Payload was:" >&2
    echo "$INFO_CREDS" | jq . >&2
    exit 1
  fi
done

# Stage-consistency guard: the resolved info CUPS must describe THIS publisher stage.
# Defence-in-depth on top of the space-scoped lookup above — also catches a genuinely
# mis-published info CUPS (e.g. preview values sitting in services-live) before we wire the
# consumer to the wrong backend. By convention the service app is `<service>-<stage>`.
EXPECTED_STAGE="${PUBLISHER_SPACE#services-}"
EXPECTED_APP="${SERVICE}-${EXPECTED_STAGE}"
if [[ "$PUB_APP" != "$EXPECTED_APP" ]]; then
  echo "Error: info CUPS stage mismatch — expected app '${EXPECTED_APP}' for ${PUBLISHER_SPACE}," >&2
  echo "       but '${INFO_CUPS}' resolves to '${PUB_APP}' (internal_url: ${INTERNAL_URL})." >&2
  echo "       That info CUPS describes a different stage — re-publish it via" >&2
  echo "       cloud-foundry-shared-docker-service for stage '${EXPECTED_STAGE}'." >&2
  exit 1
fi

# If --port disagrees with the info-CUPS port, prefer the info-CUPS value and warn.
if [[ "$PORT" != "$INFO_PORT" ]]; then
  echo "Warning: --port ${PORT} disagrees with info CUPS port ${INFO_PORT}. Using info CUPS port." >&2
  PORT="$INFO_PORT"
fi

echo "    internal_url : $INTERNAL_URL"
echo "    public_url   : $PUBLIC_URL"
echo "    app          : $PUB_APP"
echo ""

# ── Switch to consumer space, create/update CUPS ────────────────────────────
echo "==> Creating consumer CUPS '${CONSUMER_CUPS}' in ${CONSUMER_ORG}/${CONSUMER_SPACE}..."
cf target -o "$CONSUMER_ORG" -s "$CONSUMER_SPACE" >/dev/null

CONSUMER_PAYLOAD=$(jq -n \
  --arg url           "$INTERNAL_URL" \
  --arg public_url    "$PUBLIC_URL" \
  --arg host          "$INTERNAL_HOST" \
  --arg port          "$PORT" \
  '{
    url:        $url,
    public_url: $public_url,
    host:       $host,
    port:       ($port|tonumber)
  }')

if cf service "$CONSUMER_CUPS" &>/dev/null; then
  cf update-user-provided-service "$CONSUMER_CUPS" -p "$CONSUMER_PAYLOAD"
  echo "    Updated CUPS '${CONSUMER_CUPS}'."
else
  cf create-user-provided-service "$CONSUMER_CUPS" -p "$CONSUMER_PAYLOAD"
  echo "    Created CUPS '${CONSUMER_CUPS}'."
fi
echo ""

# ── Add network policy ──────────────────────────────────────────────────────
echo "==> Adding network policy: ${CONSUMER_SPACE} → ${PUBLISHER_SPACE}/${PUB_APP}:${PORT}/${PROTOCOL}..."

# Apply per-app from the consumer space side. We add a wildcard policy from
# every app in the consumer space — since cf only supports per-app source,
# we iterate over the consumer space's apps. If there are no apps yet, print
# a hint and skip; the policy can be added later by re-running the skill.
CONSUMER_APPS=$(cf apps | awk 'NR>3 && $1!~/^$/{print $1}' || true)

if [[ -z "$CONSUMER_APPS" ]]; then
  echo "    No apps in consumer space yet — network policy will be added on first re-run after the consumer app exists."
  echo "    Alternatively, add it manually:"
  echo "      cf add-network-policy <consumer-app> ${PUB_APP} -s ${PUBLISHER_SPACE} -o ${PUBLISHER_ORG} --protocol ${PROTOCOL} --port ${PORT}"
else
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    if cf network-policies --source "$app" 2>/dev/null \
       | awk -v dest="$PUB_APP" -v port="$PORT" -v proto="$PROTOCOL" \
             '$2==dest && $3==proto && $4==port {found=1} END{exit !found}'; then
      echo "    Policy already exists for ${app} → ${PUB_APP}."
    else
      cf add-network-policy "$app" "$PUB_APP" \
        -s "$PUBLISHER_SPACE" \
        -o "$PUBLISHER_ORG" \
        --protocol "$PROTOCOL" \
        --port "$PORT"
      echo "    Added policy: ${app} → ${PUB_APP}."
    fi
  done <<< "$CONSUMER_APPS"
fi
echo ""

# ── Summary ─────────────────────────────────────────────────────────────────
echo "✅  Consumer wiring complete for service '${SERVICE}' in ${CONSUMER_ORG}/${CONSUMER_SPACE}."
echo ""
echo "   For each consumer app in this space:"
echo "     cf bind-service <consumer-app> ${CONSUMER_CUPS}"
echo "     cf restart      <consumer-app>"
echo ""
echo "   In consumer app code, read VCAP_SERVICES:"
echo "     services = JSON.parse(process.env.VCAP_SERVICES)"
echo "     svc      = services['user-provided'].find(s => s.name === '${CONSUMER_CUPS}')"
echo "     url      = svc.credentials.url        # internal: ${INTERNAL_URL}"
echo "     publicUrl= svc.credentials.public_url # external: ${PUBLIC_URL}"
