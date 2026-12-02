#!/usr/bin/env bash
# Sets up a dedicated database, operator user (DML only), and migrator user
# (DDL) inside an existing STACKIT Postgres Flex instance for each CF app
# space, then creates or updates CF user-provided services (CUPS) in those
# spaces for VCAP_SERVICES-based credential injection.
#
# Idempotent for database and user existence — credentials are always rotated
# on re-run. After re-running, restart any running apps to pick up the new
# VCAP_SERVICES credentials (cf restart <app>).
#
# Admin credentials can be supplied either as:
#   Option A: a CUPS in a CF services space (--admin-cups-name + --services-space)
#   Option B: direct arguments (--admin-host/port/user/pass)
#
# Prerequisites:
#   - cf CLI v8 installed
#   - psql (PostgreSQL client) installed
#   - jq installed
#   - openssl installed
#
# Usage:
#
#   Option A — admin credentials from a CUPS:
#   ./setup-cf-postgres-database.sh \
#     --api              <CF_API>              \
#     --org              <CF_ORG>              \
#     --services-space   <CF_SERVICES_SPACE>   \
#     --admin-cups-name  <CUPS_NAME>           \
#     --app-space        <space> [--app-space <space>]...
#    [--passcode         <CF_PASSCODE>]        (omit if already logged in)
#
#   Option B — admin credentials as direct arguments:
#   ./setup-cf-postgres-database.sh \
#     --api         <CF_API>      \
#     --org         <CF_ORG>      \
#     --admin-host  <host>        \
#     --admin-port  <port>        \
#     --admin-user  <username>    \
#     --admin-pass  <password>    \
#     --app-space   <space> [--app-space <space>]...
#    [--passcode    <CF_PASSCODE>]             (omit if already logged in)
#
# Required arguments:
#   --api         CF API endpoint
#   --org         CF organisation name
#   --app-space   App space to provision (repeatable)
#
# Credential source (one of):
#   --services-space + --admin-cups-name   (reads from CF CUPS)
#   --admin-host + --admin-port + --admin-user + --admin-pass
#
# Optional — STACKIT Postgres Flex user provisioning:
#   --stackit-project-id  <UUID>   STACKIT project ID
#   --stackit-instance-id <UUID>   STACKIT Postgres Flex instance ID
#
#   When provided, operator and migrator users are created/reset via the
#   STACKIT CLI instead of psql CREATE USER (required when the admin user
#   lacks CREATEROLE, which is the default for STACKIT Flex instances).
#   psql is still used for database creation and GRANT statements.
#   Requires the 'stackit' CLI to be installed and authenticated.
#
# Optional — DB/user/CUPS naming override:
#   --db-name-base <base>   Use <base> (e.g. "platform-live") as the root for
#                           DB, user, and CUPS names instead of deriving them
#                           from the app space name. Produces:
#                             DB:        <base-underscored>           e.g. platform_live
#                             operator:  <base-underscored>_operator   e.g. platform_live_operator
#                             migrator:  <base-underscored>_migrator   e.g. platform_live_migrator
#                             CUPS op:   <base>-db-operator            e.g. platform-live-db-operator
#                             CUPS mig:  <base>-db-migrator            e.g. platform-live-db-migrator
#                           Used by the cloud-foundry-shared-docker-service skill
#                           to scope the shared service's own DB by service name
#                           rather than by the shared services-<stage> space name
#                           (which would collide as soon as a second shared service
#                           is provisioned in the same space).
#                           Applies to ALL --app-space values passed in the same
#                           invocation, so this is typically used with a single
#                           --app-space.
#
# Optional — additional migrator-writable schema:
#   --queue-schema <name>   Grant the migrator CREATE-on-database, then pre-create
#                           one extra admin-owned schema (beyond public) granting
#                           the migrator CREATE on it and the operator USAGE. The
#                           CREATE-on-database grant is the key: a pg-boss-style
#                           consumer runs CREATE SCHEMA IF NOT EXISTS at every start,
#                           and managed Postgres checks CREATE-on-database BEFORE the
#                           "already exists" short-circuit — so a pre-created schema
#                           alone is not enough; with the grant the consumer self-
#                           provisions and self-heals. Same schema name in every
#                           --app-space of the run. Generic mechanism — the pg-boss
#                           worker queue schema is one consumer, but its worker-side
#                           wiring lives in the cloud-foundry-pgboss-worker skill.
#
#   --queue-schema-only     Provision ONLY that schema against an ALREADY set-up
#                           environment: skip database creation, user provisioning,
#                           password rotation and CUPS. Requires --queue-schema.
#                           No credentials change, so no app restart is needed — safe
#                           against a live deployment.

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
CF_API=""
CF_ORG=""
CF_SERVICES_SPACE=""
ADMIN_CUPS_NAME=""
ADMIN_HOST=""
ADMIN_PORT="5432"
ADMIN_USER=""
ADMIN_PASS=""
ADMIN_DB="postgres"
APP_SPACES=()
CF_PASSCODE=""
STACKIT_PROJECT_ID=""
STACKIT_INSTANCE_ID=""
DB_NAME_BASE=""
QUEUE_SCHEMA=""
QUEUE_SCHEMA_ONLY=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --api)             CF_API="$2";           shift 2 ;;
    --org)             CF_ORG="$2";           shift 2 ;;
    --services-space)  CF_SERVICES_SPACE="$2"; shift 2 ;;
    --admin-cups-name) ADMIN_CUPS_NAME="$2";  shift 2 ;;
    --admin-host)      ADMIN_HOST="$2";       shift 2 ;;
    --admin-port)      ADMIN_PORT="$2";       shift 2 ;;
    --admin-user)      ADMIN_USER="$2";       shift 2 ;;
    --admin-pass)      ADMIN_PASS="$2";       shift 2 ;;
    --app-space)          APP_SPACES+=("$2");       shift 2 ;;
    --passcode)           CF_PASSCODE="$2";         shift 2 ;;
    --stackit-project-id) STACKIT_PROJECT_ID="$2";  shift 2 ;;
    --stackit-instance-id) STACKIT_INSTANCE_ID="$2"; shift 2 ;;
    --db-name-base)       DB_NAME_BASE="$2";        shift 2 ;;
    --queue-schema)       QUEUE_SCHEMA="$2";        shift 2 ;;
    --queue-schema-only)  QUEUE_SCHEMA_ONLY=true;   shift   ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

# Validate required args
for var in CF_API CF_ORG; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var//_/-} is required." >&2; exit 1
  fi
done
if [[ ${#APP_SPACES[@]} -eq 0 ]]; then
  echo "Error: at least one --app-space is required." >&2; exit 1
fi

# Validate credential source
USE_CUPS=false
USE_DIRECT=false
if [[ -n "$ADMIN_CUPS_NAME" ]]; then
  [[ -z "$CF_SERVICES_SPACE" ]] && { echo "Error: --services-space is required with --admin-cups-name." >&2; exit 1; }
  USE_CUPS=true
elif [[ -n "$ADMIN_HOST" || -n "$ADMIN_USER" || -n "$ADMIN_PASS" ]]; then
  for var in ADMIN_HOST ADMIN_USER ADMIN_PASS; do
    [[ -z "${!var}" ]] && { echo "Error: --${var//_/-} is required when using direct credentials." >&2; exit 1; }
  done
  USE_DIRECT=true
else
  echo "Error: provide either --admin-cups-name (+ --services-space) or --admin-host/user/pass." >&2
  exit 1
fi

# ── STACKIT user provisioning mode ───────────────────────────────────────────
USE_STACKIT_USERS=false
if [[ -n "$STACKIT_PROJECT_ID" || -n "$STACKIT_INSTANCE_ID" ]]; then
  for var in STACKIT_PROJECT_ID STACKIT_INSTANCE_ID; do
    [[ -z "${!var}" ]] && {
      echo "Error: --stackit-project-id and --stackit-instance-id must be used together." >&2
      exit 1
    }
  done
  USE_STACKIT_USERS=true
fi

# ── additional schema (opt-in) ───────────────────────────────────────────────
# Interpolated as a quoted identifier into CREATE SCHEMA — restrict to a plain
# SQL identifier so it can't break out of the quoting.
if [[ -n "$QUEUE_SCHEMA" && ! "$QUEUE_SCHEMA" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
  echo "Error: --queue-schema must be a valid SQL identifier (letters, digits, underscore; no leading digit)." >&2
  exit 1
fi
# --queue-schema-only provisions ONLY that schema against an already-set-up DB
# (existing operator/migrator users) — no DB/user/password rotation, no CUPS.
if [[ "$QUEUE_SCHEMA_ONLY" == "true" && -z "$QUEUE_SCHEMA" ]]; then
  echo "Error: --queue-schema-only requires --queue-schema <name>." >&2
  exit 1
fi

# ── Prerequisites check ─────────────────────────────────────────────────────
# Schema-only with direct admin creds is a pure psql operation (no CF, no CUPS
# JSON, no password generation); everything else needs the full toolset.
if [[ "$QUEUE_SCHEMA_ONLY" == "true" && "$USE_CUPS" != "true" ]]; then
  REQUIRED_CMDS=(psql)
else
  REQUIRED_CMDS=(cf psql jq openssl)
fi
[[ "$USE_STACKIT_USERS" == "true" ]] && REQUIRED_CMDS+=(stackit)
for cmd in "${REQUIRED_CMDS[@]}"; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is not installed or not in PATH." >&2; exit 1
  fi
done

echo "CF org       : $CF_ORG"
echo "App spaces   : ${APP_SPACES[*]}"
if [[ -n "$DB_NAME_BASE" ]]; then
  echo "DB name base : ${DB_NAME_BASE} (override — applies to all spaces in this run)"
fi
if [[ "$USE_CUPS" == "true" ]]; then
  echo "Admin creds  : CUPS '${ADMIN_CUPS_NAME}' in space '${CF_SERVICES_SPACE}'"
else
  echo "Admin creds  : direct (host: ${ADMIN_HOST}:${ADMIN_PORT}, user: ${ADMIN_USER})"
fi
if [[ "$USE_STACKIT_USERS" == "true" ]]; then
  echo "User mode    : STACKIT CLI (project: ${STACKIT_PROJECT_ID}, instance: ${STACKIT_INSTANCE_ID})"
else
  echo "User mode    : psql CREATE USER"
fi
if [[ -n "$QUEUE_SCHEMA" ]]; then
  if [[ "$QUEUE_SCHEMA_ONLY" == "true" ]]; then
    echo "Queue schema : ${QUEUE_SCHEMA} (SCHEMA-ONLY — no DB/user/CUPS changes)"
  else
    echo "Queue schema : ${QUEUE_SCHEMA}"
  fi
fi
echo ""

# ── CF login (only needed to access CUPS: read the admin CUPS or create the
# per-space CUPS). Schema-only with DIRECT admin credentials touches no CUPS, so
# it needs no CF at all — skip the login and run as a pure psql operation. ──────
if [[ "$QUEUE_SCHEMA_ONLY" == "true" && "$USE_CUPS" != "true" ]]; then
  echo "Schema-only with direct admin credentials — skipping CF login (no CUPS access needed)."
else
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
  cf target -o "$CF_ORG"
fi

# ── Read admin credentials from CUPS (Option A) ───────────────────────────────
if [[ "$USE_CUPS" == "true" ]]; then
  echo "==> Reading admin credentials from CUPS '${ADMIN_CUPS_NAME}'..."
  cf target -o "$CF_ORG" -s "$CF_SERVICES_SPACE" >/dev/null

  # Use v2 API — the v3 credentials endpoint is not supported on all CF providers
  CUPS_CREDS=$(cf curl \
    "/v2/user_provided_service_instances?q=name:${ADMIN_CUPS_NAME}" \
    | jq -r '.resources[0].entity.credentials // empty')

  if [[ -z "$CUPS_CREDS" || "$CUPS_CREDS" == "null" ]]; then
    echo "Error: CUPS '${ADMIN_CUPS_NAME}' not found in space '${CF_SERVICES_SPACE}'." >&2
    exit 1
  fi

  ADMIN_HOST=$(echo "$CUPS_CREDS" | jq -r '.host')
  ADMIN_PORT=$(echo "$CUPS_CREDS" | jq -r '.port // "5432"')
  ADMIN_USER=$(echo "$CUPS_CREDS" | jq -r '.username')
  ADMIN_PASS=$(echo "$CUPS_CREDS" | jq -r '.password')
  ADMIN_DB=$(echo   "$CUPS_CREDS" | jq -r '.database // "postgres"')
  echo "    Host: ${ADMIN_HOST}:${ADMIN_PORT}, user: ${ADMIN_USER}"
  echo ""
fi

ADMIN_URL="postgresql://${ADMIN_USER}:${ADMIN_PASS}@${ADMIN_HOST}:${ADMIN_PORT}/${ADMIN_DB}?sslmode=require"

# ── CUPS upsert helper ────────────────────────────────────────────────────────
upsert_cups() {
  local name="$1"
  local payload="$2"
  if cf service "$name" &>/dev/null 2>&1; then
    cf update-user-provided-service "$name" -p "$payload"
    echo "      Updated CUPS '${name}'."
  else
    cf create-user-provided-service "$name" -p "$payload"
    echo "      Created CUPS '${name}'."
  fi
}

# ── STACKIT user helper ───────────────────────────────────────────────────────
# Creates or resets a Postgres Flex user via the STACKIT CLI.
# Prints the (new) password to stdout; all other output goes to stderr.
# Remaining args are the STACKIT roles for a NEW user (an existing user's roles are
# left as they are). The operator gets `login` only: it runs DML, and the Postgres
# CREATEDB attribute (create whole databases) serves nothing it does. The migrator
# keeps `createdb`. Note that pg-boss's `CREATE SCHEMA` needs CREATE-on-database,
# which is a GRANT (see --queue-schema), not this attribute.
stackit_provision_user() {
  local username="$1"; shift
  local role_args=() role
  for role in "$@"; do role_args+=(--role "$role"); done

  local user_list user_id
  # CLI returns a plain JSON array (not wrapped in {"items":[...]}); the login is `name`
  # in current CLI releases (earlier: `username`) — match either, or an existing user looks absent
  user_list=$(stackit postgresflex user list \
    --project-id  "$STACKIT_PROJECT_ID" \
    --instance-id "$STACKIT_INSTANCE_ID" \
    --output-format json 2>/dev/null || echo '[]')
  user_id=$(echo "$user_list" | jq -r --arg u "$username" \
    '.[] | select((.name // .username)==$u) | .id // empty')

  local result password
  if [[ -z "$user_id" ]]; then
    echo "      Creating STACKIT user '${username}'..." >&2
    result=$(stackit postgresflex user create \
      --assume-yes \
      --project-id  "$STACKIT_PROJECT_ID" \
      --instance-id "$STACKIT_INSTANCE_ID" \
      --username "$username" \
      "${role_args[@]}" \
      --output-format json)
    password=$(echo "$result" | jq -r '.item.password // .password // empty')
  else
    echo "      Resetting password for STACKIT user '${username}' (id: ${user_id})..." >&2
    result=$(stackit postgresflex user reset-password \
      --assume-yes \
      --project-id  "$STACKIT_PROJECT_ID" \
      --instance-id "$STACKIT_INSTANCE_ID" \
      --user-id "$user_id" \
      --output-format json)
    password=$(echo "$result" | jq -r '.item.password // .password // empty')
  fi

  if [[ -z "$password" || "$password" == "null" ]]; then
    echo "Error: could not extract password from STACKIT CLI output:" >&2
    echo "$result" >&2
    exit 1
  fi
  echo "$password"
}

# ── Per-space provisioning ────────────────────────────────────────────────────
# Naming convention (hyphens → underscores, lowercase):
#   CF space nova-live → DB nova_live
#   operator user: nova_live_operator  (DML only)
#   migrator user: nova_live_migrator  (full DDL)
#   CUPS (operator): nova-live-db-operator
#   CUPS (migrator): nova-live-db-migrator
#
# When --db-name-base is set, the DB/user/CUPS names use that base instead of
# the space name. For shared services in a services-<stage> space:
#   --app-space services-live --db-name-base platform-live →
#     DB:        platform_live
#     operator:  platform_live_operator
#     migrator:  platform_live_migrator
#     CUPS op:   platform-live-db-operator   (in services-live space)
#     CUPS mig:  platform-live-db-migrator   (in services-live space)

setup_space() {
  local space="$1"
  local name_base db_name operator_user migrator_user cups_base
  if [[ -n "$DB_NAME_BASE" ]]; then
    name_base="$DB_NAME_BASE"
  else
    name_base="$space"
  fi
  db_name=$(echo "$name_base" | tr '[:upper:]-' '[:lower:]_')
  operator_user="${db_name}_operator"
  migrator_user="${db_name}_migrator"
  cups_base=$(echo "$name_base" | tr '[:upper:]' '[:lower:]')

  echo "╌╌╌ Space: ${space} ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌"

  local db_url="postgresql://${ADMIN_USER}:${ADMIN_PASS}@${ADMIN_HOST}:${ADMIN_PORT}/${db_name}?sslmode=require"

  # Schema-only mode: the database, operator and migrator already exist — only
  # (idempotently) provision the extra schema and its grants. No CREATE DATABASE,
  # no password rotation, no CUPS changes → safe to run against a live environment.
  if [[ "$QUEUE_SCHEMA_ONLY" == "true" ]]; then
    provision_queue_schema "$db_url" "$migrator_user" "$operator_user"
    echo "    Done (schema only)."
    echo ""
    return
  fi

  # Create database (idempotent)
  echo "    Creating database '${db_name}'..."
  psql "$ADMIN_URL" << SQL
\set ON_ERROR_STOP on
SELECT 'CREATE DATABASE "${db_name}"' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${db_name}')\gexec
SQL

  # ── Operator user — DML only (SELECT, INSERT, UPDATE, DELETE), no DDL ───────
  echo "    Provisioning operator user '${operator_user}'..."
  local operator_pass
  if [[ "$USE_STACKIT_USERS" == "true" ]]; then
    operator_pass=$(stackit_provision_user "$operator_user" login)
  else
    operator_pass=$(openssl rand -base64 24 | tr -d '+/=')
    psql "$db_url" << SQL
\set ON_ERROR_STOP on
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${operator_user}') THEN
    CREATE USER "${operator_user}" WITH PASSWORD '${operator_pass}';
  ELSE
    ALTER USER "${operator_user}" WITH PASSWORD '${operator_pass}';
  END IF;
END \$\$;
SQL
  fi
  psql "$db_url" << SQL
\set ON_ERROR_STOP on
GRANT CONNECT ON DATABASE "${db_name}" TO "${operator_user}";
GRANT USAGE  ON SCHEMA public TO "${operator_user}";
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES    IN SCHEMA public TO "${operator_user}";
GRANT USAGE, SELECT                  ON ALL SEQUENCES IN SCHEMA public TO "${operator_user}";
SQL

  # ── Migrator user — full DDL for running migrations ───────────────────────
  echo "    Provisioning migrator user '${migrator_user}'..."
  local migrator_pass
  if [[ "$USE_STACKIT_USERS" == "true" ]]; then
    migrator_pass=$(stackit_provision_user "$migrator_user" login createdb)
  else
    migrator_pass=$(openssl rand -base64 24 | tr -d '+/=')
    psql "$db_url" << SQL
\set ON_ERROR_STOP on
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${migrator_user}') THEN
    CREATE USER "${migrator_user}" WITH PASSWORD '${migrator_pass}';
  ELSE
    ALTER USER "${migrator_user}" WITH PASSWORD '${migrator_pass}';
  END IF;
END \$\$;
SQL
  fi
  psql "$db_url" << SQL
\set ON_ERROR_STOP on
GRANT CONNECT ON DATABASE "${db_name}" TO "${migrator_user}";
GRANT ALL ON SCHEMA public                  TO "${migrator_user}";
GRANT ALL ON ALL TABLES    IN SCHEMA public TO "${migrator_user}";
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO "${migrator_user}";
SQL

  # Additional schema (opt-in via --queue-schema). See provision_queue_schema().
  if [[ -n "$QUEUE_SCHEMA" ]]; then
    provision_queue_schema "$db_url" "$migrator_user" "$operator_user"
  fi

  # Create CUPS in the app space
  echo "    Creating CUPS in space '${space}'..."
  cf target -o "$CF_ORG" -s "$space" >/dev/null

  local operator_uri="postgresql://${operator_user}:${operator_pass}@${ADMIN_HOST}:${ADMIN_PORT}/${db_name}?sslmode=require"
  local migrator_uri="postgresql://${migrator_user}:${migrator_pass}@${ADMIN_HOST}:${ADMIN_PORT}/${db_name}?sslmode=require"

  local operator_payload migrator_payload
  operator_payload=$(jq -n --arg uri "$operator_uri" '{uri:$uri}')
  migrator_payload=$(jq -n --arg uri "$migrator_uri" '{uri:$uri}')

  upsert_cups "${cups_base}-db-operator" "$operator_payload"
  upsert_cups "${cups_base}-db-migrator" "$migrator_payload"

  echo "    Done."
  echo ""
}

# ── additional-schema helper ──────────────────────────────────────────────────
# Grants the migrator CREATE-on-database (the key step), then pre-creates the
# schema (admin-owned) and grants the migrator CREATE + the operator USAGE on it.
# Runs on the admin connection ($db_url).
#
# Why CREATE-on-database, not just CREATE-on-schema: a pg-boss-style consumer runs
# `CREATE SCHEMA IF NOT EXISTS <name>` at every start, and managed Postgres
# (STACKIT Flex) checks CREATE-on-database BEFORE the "already exists" short-circuit
# — verified empirically: as the migrator, `CREATE SCHEMA IF NOT EXISTS x` fails
# with `permission denied for database` even when x already exists. So a pre-created
# schema alone is NOT enough: the moment the queue tables are lost (a shared DB
# loses them), the consumer re-runs its installer, hits CREATE SCHEMA and crash-
# loops. With CREATE-on-database the consumer self-provisions schema + tables and
# self-heals; the pre-creation below just gives it a head start. We grant on the
# database (not `CREATE SCHEMA ... AUTHORIZATION migrator`, which needs role
# membership managed instances disallow). Idempotent. (Primary consumer: a pg-boss
# worker's queue schema — see the cloud-foundry-pgboss-worker skill.)
provision_queue_schema() {
  local db_url="$1" migrator_user="$2" operator_user="$3"
  echo "    Provisioning schema '${QUEUE_SCHEMA}' + CREATE-on-database for the migrator..."
  psql "$db_url" << SQL
\set ON_ERROR_STOP on
SELECT format('GRANT CREATE ON DATABASE %I TO %I', current_database(), '${migrator_user}') \gexec
CREATE SCHEMA IF NOT EXISTS "${QUEUE_SCHEMA}";
GRANT ALL   ON SCHEMA "${QUEUE_SCHEMA}" TO "${migrator_user}";
GRANT USAGE ON SCHEMA "${QUEUE_SCHEMA}" TO "${operator_user}";
SQL
}

# Resolve the CUPS-name base once per script run, mirroring setup_space() logic.
if [[ -n "$DB_NAME_BASE" ]]; then
  SUMMARY_BASE="$DB_NAME_BASE"
else
  SUMMARY_BASE=""   # per-space — filled in inside the loop below
fi

for SPACE in "${APP_SPACES[@]}"; do
  setup_space "$SPACE"
done

# ── Summary ───────────────────────────────────────────────────────────────────
if [[ "$QUEUE_SCHEMA_ONLY" == "true" ]]; then
  echo "✅  Schema '${QUEUE_SCHEMA}' provisioned + migrator granted CREATE-on-database (schema-only)."
  echo ""
  echo "   No credentials or CUPS were changed — no app restart required."
  echo "   The migrator can now create schemas/objects and self-provision the queue"
  echo "   schema; grant the operator DML on those objects as the app requires (a"
  echo "   pg-boss worker does this itself at start-up and self-heals on loss)."
  exit 0
fi

echo "✅  Postgres database setup complete."
echo ""
echo "   CUPS created/updated:"
for SPACE in "${APP_SPACES[@]}"; do
  if [[ -n "$SUMMARY_BASE" ]]; then
    CUPS_BASE=$(echo "$SUMMARY_BASE" | tr '[:upper:]' '[:lower:]')
    echo "     ${CUPS_BASE}-db-operator   (in space ${SPACE})"
    echo "     ${CUPS_BASE}-db-migrator   (in space ${SPACE})"
  else
    echo "     ${SPACE}-db-operator"
    echo "     ${SPACE}-db-migrator"
  fi
done
echo ""
echo "   Next steps for each app space:"
for SPACE in "${APP_SPACES[@]}"; do
  if [[ -n "$SUMMARY_BASE" ]]; then
    CUPS_BASE=$(echo "$SUMMARY_BASE" | tr '[:upper:]' '[:lower:]')
  else
    CUPS_BASE="$SPACE"
  fi
  echo "   cf target -o ${CF_ORG} -s ${SPACE}"
  echo "   cf bind-service <app> ${CUPS_BASE}-db-operator"
  echo "   cf bind-service <app> ${CUPS_BASE}-db-migrator"
  echo "   cf restart <app>   # picks up VCAP_SERVICES with new credentials"
  echo ""
done
echo "   ⚠️  Credentials were rotated. Restart (cf restart) or redeploy any running apps."
