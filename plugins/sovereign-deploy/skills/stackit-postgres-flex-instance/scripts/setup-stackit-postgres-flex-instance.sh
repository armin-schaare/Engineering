#!/usr/bin/env bash
# Provisions a STACKIT Postgres Flex server instance at STACKIT project level
# and resets the admin user password to produce fresh credentials.
#
# Optionally stores admin credentials as a CF user-provided service (CUPS) in
# a CF services space for seamless handoff to the cloud-foundry-postgres-database
# skill. Without CF flags the credentials are printed to stdout.
#
# Idempotent: if an instance with --name already exists in the project, creation
# is skipped and only the admin password is reset.
#
# Prerequisites:
#   - stackit CLI installed and authenticated (stackit auth login)
#   - jq installed
#   - cf CLI v8 installed (only if --cf-api/--cf-org/--cf-services-space are given)
#
# Usage:
#   ./setup-stackit-postgres-flex-instance.sh \
#     --project-id   <uuid>                    \
#     --name         <instance-name>           \
#     --flavor-id    <uuid>                    \
#     --storage-gb   <int>                     \
#     --pg-version   <string>                  \
#     --profile      production|development    \
#     --acl          <cidr>[,<cidr>]           \
#    [--allow-open-acl]                        \
#    [--cf-api           <url>]                \
#    [--cf-org           <name>]               \
#    [--cf-services-space <name>]
#
# Required arguments:
#   --project-id    STACKIT project UUID
#   --name          Postgres Flex instance name (e.g. launchpad-postgres-flex)
#   --flavor-id     STACKIT flavor UUID (run: stackit postgres flexibleserver options
#                   --project-id <id> --flavors --output-format json)
#   --storage-gb    Storage size in GB (e.g. 10)
#   --pg-version    Postgres major version (e.g. 16)
#   --profile       production or development
#   --acl           Comma-separated CIDR blocks allowed to connect. No default:
#                   measure the CF foundation's egress rather than guessing, e.g.
#                     cf ssh <app> -c "curl -s https://ifconfig.me/ip"
#                   and allowlist that address's registered block. Do NOT copy the
#                   CIDRs from STACKIT's Flex-with-Cloud-Foundry docs; those are
#                   illustrative examples, not a published egress list.
#
# Optional arguments (all three required together for CUPS handoff):
#   --cf-api            CF API endpoint
#   --cf-org            CF organisation name
#   --cf-services-space CF space where the admin CUPS will be created
#   --cf-passcode       One-time SSO passcode (omit if already logged in to CF)
#   --allow-open-acl    Permit --acl 0.0.0.0/0. Refused by default: the instance is
#                       published on a public FQDN, so an open ACL exposes it to the
#                       whole Internet with only the password in front of it.

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
PROJECT_ID=""
INSTANCE_NAME=""
ADMIN_USERNAME=""
FLAVOR_ID=""
STORAGE_GB="10"
PG_VERSION=""
PROFILE=""
ACL=""
ALLOW_OPEN_ACL=false
CF_API=""
CF_ORG=""
CF_SERVICES_SPACE=""
CF_PASSCODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-id)        PROJECT_ID="$2";        shift 2 ;;
    --name)              INSTANCE_NAME="$2";      shift 2 ;;
    --admin-username)    ADMIN_USERNAME="$2";     shift 2 ;;
    --flavor-id)         FLAVOR_ID="$2";          shift 2 ;;
    --storage-gb)        STORAGE_GB="$2";         shift 2 ;;
    --pg-version)        PG_VERSION="$2";         shift 2 ;;
    --profile)           PROFILE="$2";            shift 2 ;;
    --acl)               ACL="$2";               shift 2 ;;
    --allow-open-acl)    ALLOW_OPEN_ACL=true;    shift 1 ;;
    --cf-api)            CF_API="$2";            shift 2 ;;
    --cf-org)            CF_ORG="$2";            shift 2 ;;
    --cf-services-space) CF_SERVICES_SPACE="$2"; shift 2 ;;
    --cf-passcode)       CF_PASSCODE="$2";       shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for var in PROJECT_ID INSTANCE_NAME ADMIN_USERNAME FLAVOR_ID PROFILE; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var//_/-} is required." >&2; exit 1
  fi
done

if [[ "$PROFILE" != "production" && "$PROFILE" != "development" ]]; then
  echo "Error: --profile must be 'production' or 'development'." >&2; exit 1
fi

# Validate CF flags — all three or none
CF_FLAG_COUNT=0
[[ -n "$CF_API" ]]            && ((CF_FLAG_COUNT++)) || true
[[ -n "$CF_ORG" ]]            && ((CF_FLAG_COUNT++)) || true
[[ -n "$CF_SERVICES_SPACE" ]] && ((CF_FLAG_COUNT++)) || true
if [[ $CF_FLAG_COUNT -gt 0 && $CF_FLAG_COUNT -lt 3 ]]; then
  echo "Error: --cf-api, --cf-org, and --cf-services-space must all be provided together." >&2
  exit 1
fi
CREATE_CUPS=$( [[ $CF_FLAG_COUNT -eq 3 ]] && echo true || echo false )

# ACL - required, and never silently open. A Postgres Flex instance is published on a
# public FQDN, so the ACL is the only network boundary in front of the database.
if [[ -z "$ACL" ]]; then
  echo "Error: --acl is required; there is no safe default." >&2
  echo "   Measure the target CF foundation's egress and pass its registered block:" >&2
  echo "     cf ssh <app> -c \"curl -s https://ifconfig.me/ip; echo\"" >&2
  echo "     curl -s https://rdap.db.ripe.net/ip/<OBSERVED_IP> | jq -r .handle" >&2
  echo "   Do not copy CIDRs from STACKIT's docs - those are examples, not an egress list." >&2
  exit 1
fi
if [[ ",${ACL// /}," == *",0.0.0.0/0,"* ]]; then
  if [[ "$ALLOW_OPEN_ACL" != "true" ]]; then
    echo "Error: refusing to provision with an open ACL (0.0.0.0/0)." >&2
    echo "   That exposes the database to the entire Internet, guarded only by the password." >&2
    echo "   Pass the measured CF egress block instead, or re-run with --allow-open-acl." >&2
    exit 1
  fi
  echo "⚠️  --allow-open-acl set: provisioning an Internet-exposed instance." >&2
fi

# Replicas from profile
REPLICAS=1
[[ "$PROFILE" == "production" ]] && REPLICAS=3

# ── Prerequisites check ───────────────────────────────────────────────────────
for cmd in stackit jq; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is not installed or not in PATH." >&2; exit 1
  fi
done
if [[ "$CREATE_CUPS" == "true" ]] && ! command -v cf &>/dev/null; then
  echo "Error: 'cf' CLI is required when --cf-api/org/services-space are provided." >&2; exit 1
fi

# ── Display configuration ────────────────────────────────────────────────────
echo "STACKIT project  : $PROJECT_ID"
echo "Instance name    : $INSTANCE_NAME"
echo "Admin username   : $ADMIN_USERNAME"
echo "Flavor ID        : $FLAVOR_ID"
echo "Postgres version : $PG_VERSION"
echo "Storage          : ${STORAGE_GB} GB"
echo "Replicas         : $REPLICAS"
echo "ACL              : $ACL"
echo "Profile          : $PROFILE"
if [[ "$CREATE_CUPS" == "true" ]]; then
  echo "Admin CUPS       : ${INSTANCE_NAME}-admin  (space: ${CF_SERVICES_SPACE})"
else
  echo "Admin creds      : printed to stdout"
fi
echo ""

# ── Verify STACKIT auth ───────────────────────────────────────────────────────
echo "==> Verifying STACKIT auth..."
if ! stackit auth get-access-token &>/dev/null; then
  echo "Error: Not authenticated. Run: stackit auth login" >&2; exit 1
fi

PROJECT_NAME=$(stackit project describe \
  --project-id "$PROJECT_ID" \
  --output-format json 2>/dev/null \
  | jq -r '.name // "unknown"' || echo "unknown")
echo "    Project: $PROJECT_NAME ($PROJECT_ID)"

# ── Create Postgres Flex instance (idempotent) ────────────────────────────────
echo ""
echo "==> Ensuring Postgres Flex instance '${INSTANCE_NAME}' exists..."

INSTANCE_ID=$(stackit postgresflex instance list \
  --project-id "$PROJECT_ID" \
  --output-format json 2>/dev/null \
  | jq -r --arg name "$INSTANCE_NAME" \
      '.items[] | select(.name == $name) | .id' 2>/dev/null \
  | head -1 || true)

# Derive --type flag from profile (development=Single, production=Replica)
INSTANCE_TYPE="Single"
[[ "$PROFILE" == "production" ]] && INSTANCE_TYPE="Replica"

if [[ -n "$INSTANCE_ID" ]]; then
  echo "    Already exists (id: ${INSTANCE_ID}) — skipping creation."
else
  echo "    Creating instance (this may take several minutes)..."

  # Build --acl flags from comma-separated list
  ACL_ARGS=()
  IFS=',' read -ra ACL_LIST <<< "$ACL"
  for cidr in "${ACL_LIST[@]}"; do
    ACL_ARGS+=(--acl "${cidr// /}")
  done

  CREATE_OUTPUT=$(stackit postgresflex instance create \
    --assume-yes  \
    --project-id  "$PROJECT_ID"    \
    --name        "$INSTANCE_NAME" \
    --flavor-id   "$FLAVOR_ID"     \
    --storage-size "$STORAGE_GB"   \
    --version     "$PG_VERSION"    \
    --type        "$INSTANCE_TYPE" \
    "${ACL_ARGS[@]}"               \
    --output-format json)

  INSTANCE_ID=$(echo "$CREATE_OUTPUT" | jq -r '.id // .item.id // empty')
  if [[ -z "$INSTANCE_ID" ]]; then
    echo "Error: Could not parse instance ID from create output:" >&2
    echo "$CREATE_OUTPUT" >&2
    exit 1
  fi
  echo "    Instance created (id: ${INSTANCE_ID})"

  # Wait for READY
  echo "    Waiting for READY status..."
  for attempt in $(seq 1 60); do
    STATUS=$(stackit postgresflex instance describe "$INSTANCE_ID" \
      --project-id "$PROJECT_ID" \
      --output-format json \
      | jq -r '.status // "UNKNOWN"')
    if [[ "${STATUS,,}" == "ready" ]]; then
      echo "    Status: READY ✓"
      break
    fi
    if [[ "$attempt" -eq 60 ]]; then
      echo "Error: Instance did not reach READY after 10 minutes (last status: $STATUS)." >&2
      echo "       Check the STACKIT portal for details." >&2
      exit 1
    fi
    echo "    Status: $STATUS — waiting 10 s (${attempt}/60)..."
    sleep 10
  done
fi

# ── Get or create admin user, obtaining connection details ────────────────────
echo ""
echo "==> Getting admin user and connection details..."

ADMIN_DB="stackit"
ADMIN_PORT="5432"

# Look up THE ADMIN USER BY NAME — never "the first user". On a shared instance the
# list holds every app's operator and migrator, and resetting one of those would
# silently break that app's database login.
# The CLI returns a plain JSON array (not {"items":[...]}), and the login is `name` in
# current releases (earlier: `username`) — match either.
USER_LIST=$(stackit postgresflex user list \
  --instance-id "$INSTANCE_ID" \
  --project-id  "$PROJECT_ID" \
  --output-format json)
ADMIN_USER_ID=$(echo "$USER_LIST" | jq -r --arg u "$ADMIN_USERNAME" \
  '.[] | select((.name // .username) == $u) | .id // empty')

if [[ -n "$ADMIN_USER_ID" ]]; then
  # The admin exists — rotate its password to obtain usable credentials. Anything that
  # stored the old one (the admin CUPS below, a password manager) must be updated;
  # with --create-cups this script updates the CUPS itself.
  ADMIN_USER="$ADMIN_USERNAME"
  RESET_RESULT=$(stackit postgresflex user reset-password "$ADMIN_USER_ID" \
    --assume-yes \
    --instance-id "$INSTANCE_ID" \
    --project-id  "$PROJECT_ID" \
    --output-format json)

  ADMIN_PASS=$(echo "$RESET_RESULT" | jq -r '.password // .item.password // empty')
  if [[ -z "$ADMIN_PASS" ]]; then
    echo "Error: Could not parse the new password from the reset output." >&2
    exit 1
  fi

  # Derive host: instance-id.postgresql.eu01.onstackit.cloud
  ADMIN_HOST="${INSTANCE_ID}.postgresql.eu01.onstackit.cloud"
  echo "    Admin user: ${ADMIN_USER} (password reset)"
else
  # Absent — create it (host is returned in the create response). `createdb` because
  # the admin creates the per-stage databases; `login` explicitly, since passing any
  # --role replaces the CLI's default of [login].
  CREATE_USER_RESULT=$(stackit postgresflex user create \
    --assume-yes \
    --instance-id "$INSTANCE_ID" \
    --project-id  "$PROJECT_ID" \
    --username    "$ADMIN_USERNAME"  \
    --role        login \
    --role        createdb \
    --output-format json)

  ADMIN_USER=$(echo "$CREATE_USER_RESULT" | jq -r '.item.name // .item.username // .name // .username // empty')
  ADMIN_USER="${ADMIN_USER:-$ADMIN_USERNAME}"
  ADMIN_PASS=$(echo "$CREATE_USER_RESULT" | jq -r '.item.password // .password // empty')
  ADMIN_HOST=$(echo "$CREATE_USER_RESULT" | jq -r '.item.host // .host // empty')
  ADMIN_PORT=$(echo "$CREATE_USER_RESULT" | jq -r '(.item.port // .port // 5432) | tostring')
  ADMIN_HOST="${ADMIN_HOST:-${INSTANCE_ID}.postgresql.eu01.onstackit.cloud}"

  if [[ -z "$ADMIN_PASS" ]]; then
    echo "Error: Could not parse the password from the user create output." >&2
    exit 1
  fi
  echo "    Admin user: ${ADMIN_USER} (created)"
fi

echo "    Host: ${ADMIN_HOST}:${ADMIN_PORT}"

# ── Store or print admin credentials ─────────────────────────────────────────
ADMIN_URI="postgresql://${ADMIN_USER}:${ADMIN_PASS}@${ADMIN_HOST}:${ADMIN_PORT}/${ADMIN_DB}?sslmode=require"

if [[ "$CREATE_CUPS" == "true" ]]; then
  echo ""
  echo "==> Creating admin CUPS '${INSTANCE_NAME}-admin' in space '${CF_SERVICES_SPACE}'..."

  # CF login
  if ! cf target &>/dev/null 2>&1; then
    if [[ -z "$CF_PASSCODE" ]]; then
      echo "Error: not logged in to CF. Re-run with --cf-passcode <one-time-passcode>." >&2
      exit 1
    fi
    cf api "$CF_API"
    echo "Logging in to CF via SSO passcode..."
    cf login --sso-passcode "$CF_PASSCODE" -o "$CF_ORG" -s "$CF_SERVICES_SPACE" \
      || cf target -o "$CF_ORG"
  fi
  cf target -o "$CF_ORG" -s "$CF_SERVICES_SPACE"

  CUPS_NAME="${INSTANCE_NAME}-admin"
  CUPS_PAYLOAD=$(jq -n \
    --arg host     "$ADMIN_HOST" \
    --arg port     "$ADMIN_PORT" \
    --arg username "$ADMIN_USER" \
    --arg password "$ADMIN_PASS" \
    --arg database "$ADMIN_DB"   \
    --arg uri      "$ADMIN_URI"  \
    '{host:$host, port:$port, username:$username, password:$password, database:$database, uri:$uri}')

  if cf service "$CUPS_NAME" &>/dev/null 2>&1; then
    cf update-user-provided-service "$CUPS_NAME" -p "$CUPS_PAYLOAD"
    echo "    Updated existing CUPS '${CUPS_NAME}'."
  else
    cf create-user-provided-service "$CUPS_NAME" -p "$CUPS_PAYLOAD"
    echo "    Created CUPS '${CUPS_NAME}'."
  fi
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "✅  STACKIT Postgres Flex instance ready."
echo ""
echo "   Instance name  : ${INSTANCE_NAME}"
echo "   Instance ID    : ${INSTANCE_ID}"
echo "   Postgres       : ${PG_VERSION}"
echo "   Host           : ${ADMIN_HOST}:${ADMIN_PORT}"
echo "   Admin user     : ${ADMIN_USER}"
echo "   Profile        : ${PROFILE}"
echo ""

if [[ "$CREATE_CUPS" == "true" ]]; then
  echo "   Admin credentials stored in CUPS '${INSTANCE_NAME}-admin'"
  echo "   (org: ${CF_ORG}, space: ${CF_SERVICES_SPACE})"
  echo ""
  echo "   Pass to cloud-foundry-postgres-database skill:"
  echo "     --cf-api            ${CF_API}"
  echo "     --cf-org            ${CF_ORG}"
  echo "     --services-space    ${CF_SERVICES_SPACE}"
  echo "     --admin-cups-name   ${INSTANCE_NAME}-admin"
else
  echo "   ── Admin credentials (store securely) ──────────────────────────"
  echo "   Host     : ${ADMIN_HOST}"
  echo "   Port     : ${ADMIN_PORT}"
  echo "   Username : ${ADMIN_USER}"
  echo "   Password : ${ADMIN_PASS}"
  echo "   Database : ${ADMIN_DB}"
  echo "   ────────────────────────────────────────────────────────────────"
  echo ""
  echo "   Pass to cloud-foundry-postgres-database skill:"
  echo "     --admin-host ${ADMIN_HOST}"
  echo "     --admin-port ${ADMIN_PORT}"
  echo "     --admin-user ${ADMIN_USER}"
  echo "     --admin-pass '<password above>'"
fi

if [[ "$PROFILE" == "production" ]]; then
  echo ""
  echo "   ⚠️  Production checklist:"
  echo "   • Configure standby replicas and PgBouncer in STACKIT portal"
  echo "     for instance '${INSTANCE_NAME}'"
  echo "   • Re-check the ACL still matches the foundation egress (currently: ${ACL})"
fi
