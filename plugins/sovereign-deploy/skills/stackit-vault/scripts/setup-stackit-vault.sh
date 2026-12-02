#!/usr/bin/env bash
# Provisions a STACKIT Secrets Manager instance (a HashiCorp Vault KV v2-compatible
# secret store) for a STACKIT project, and creates a UserPass user to authenticate with.
# STACKIT Secrets Manager is the managed "HashiCorp Vault on STACKIT": it exposes a KV v2-
# compatible REST API at https://prod.sm.<region>.stackit.cloud and authenticates via UserPass.
#
# This is a PURE PROVISIONER — it is agnostic to who consumes the store. It outputs the
# connection tuple (url, mount, username, password) and, optionally, writes the UserPass into
# CI/CD variables whose NAMES THE CALLER SUPPLIES (so no consumer-specific naming leaks in).
# Mapping those values onto a consumer's config (e.g. the Platform Service (PS)'s
# PLATFORM__SECRET_STORE__* env) is the consumer integration's job, not this script's.
#
# Idempotent: an existing instance with the same --name is reused. A user is ALWAYS created
# fresh, because STACKIT reveals the generated password only once at creation.
#
# ── Read vs. write, and stage isolation ──────────────────────────────────────
# --write grants the user write access to the secrets engine (default is read-only). A
# consumer that creates/updates/deletes secrets (e.g. the Platform Service) needs --write.
# A STACKIT SM user's access is engine-wide (the whole instance), so isolating environments
# (e.g. preview must not read prod secrets) requires a SEPARATE INSTANCE per environment —
# run this script once per instance with a distinct --name. There is no path-level ACL.
#
# Prerequisites:
#   - stackit CLI installed and authenticated (stackit auth login)
#   - jq installed
#   - glab installed and authenticated (only if --gitlab-project is given)
#
# Usage:
#   ./setup-stackit-vault.sh \
#     --project-id     <uuid>            \
#     --name           <instance-name>   \
#    [--region         eu01]             \
#    [--read-only]                       \
#    [--user-description <text>]         \
#    [--gitlab-project <group/repo>]     \
#    [--username-var   <CI_VAR_NAME>]    \
#    [--password-var   <CI_VAR_NAME>]
#
# Required:
#   --project-id   STACKIT project UUID (stackit project list)
#   --name         Secrets Manager instance name (unique within the project)
#
# Optional:
#   --region           STACKIT region; default eu01. SM availability is region-limited — the
#                      API host is derived https://prod.sm.<region>.stackit.cloud but is read
#                      from the instance describe when present.
#   --read-only        Create a read-only user (default is WRITE — most consumers need write).
#   --user-description  Description for the SM user; default "<name>-user".
#   --gitlab-project   If set, write the UserPass into this GitLab project's CI/CD variables
#                      (Protected+Masked) via glab. Requires --username-var and --password-var.
#   --username-var     CI/CD variable name to hold the username (caller-supplied — name it for
#                      the consumer, e.g. PLATFORM__SECRET_STORE__AUTH__USERNAME_PREVIEW).
#   --password-var     CI/CD variable name to hold the password.
#
# This script does not configure or redeploy any consumer — it prints the connection tuple.

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
PROJECT_ID=""
NAME=""
REGION="eu01"
WRITE="true"
USER_DESC=""
GITLAB_PROJECT=""
USERNAME_VAR=""
PASSWORD_VAR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-id)       PROJECT_ID="$2";     shift 2 ;;
    --name)             NAME="$2";           shift 2 ;;
    --region)           REGION="$2";         shift 2 ;;
    --read-only)        WRITE="false";       shift 1 ;;
    --user-description) USER_DESC="$2";      shift 2 ;;
    --gitlab-project)   GITLAB_PROJECT="$2"; shift 2 ;;
    --username-var)     USERNAME_VAR="$2";   shift 2 ;;
    --password-var)     PASSWORD_VAR="$2";   shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for var in PROJECT_ID NAME; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var//_/-} is required." >&2; exit 1
  fi
done

USER_DESC="${USER_DESC:-${NAME}-user}"

if [[ -n "$GITLAB_PROJECT" && ( -z "$USERNAME_VAR" || -z "$PASSWORD_VAR" ) ]]; then
  echo "Error: --gitlab-project requires --username-var and --password-var (the CI/CD variable names to set)." >&2
  exit 1
fi

STACKIT=(stackit --project-id "$PROJECT_ID" --region "$REGION" -y)

echo "▶ Verifying STACKIT authentication…" >&2
if ! stackit auth get-access-token >/dev/null 2>&1; then
  echo "Error: STACKIT CLI not authenticated. Run: stackit auth login" >&2; exit 1
fi

# ── 1. Instance (idempotent by name) ─────────────────────────────────────────
echo "▶ Resolving Secrets Manager instance '${NAME}'…" >&2
# `|| true` is load-bearing: head -n1 exits after the first line and can SIGPIPE the
# upstream, and under `set -o pipefail` that makes the pipeline non-zero even on a
# successful lookup - which, in an assignment under `set -e`, aborts the script. It
# is a race, so it fails intermittently and only once an instance actually exists.
INSTANCE_ID="$(
  "${STACKIT[@]}" secrets-manager instance list -o json 2>/dev/null \
    | jq -r --arg n "$NAME" '.[] | select(.name == $n) | .id' | head -n1 || true
)"

if [[ -z "$INSTANCE_ID" || "$INSTANCE_ID" == "null" ]]; then
  echo "  Creating instance '${NAME}'…" >&2
  CREATE_JSON="$("${STACKIT[@]}" secrets-manager instance create --name "$NAME" -o json)"
  INSTANCE_ID="$(printf '%s' "$CREATE_JSON" | jq -r '.id // .instanceId // empty')"
else
  echo "  Reusing existing instance (id: ${INSTANCE_ID})." >&2
fi

if [[ -z "$INSTANCE_ID" || "$INSTANCE_ID" == "null" ]]; then
  echo "Error: could not determine the Secrets Manager instance id." >&2; exit 1
fi

# Base URL — prefer the instance's own API URL if the describe exposes it; else derive.
DESCRIBE_JSON="$("${STACKIT[@]}" secrets-manager instance describe "$INSTANCE_ID" -o json 2>/dev/null || echo '{}')"
BASE_URL="$(printf '%s' "$DESCRIBE_JSON" | jq -r '.apiUrl // .secretsEngine // .url // empty')"
BASE_URL="${BASE_URL:-https://prod.sm.${REGION}.stackit.cloud}"

# ── 2. UserPass user (always fresh — password shown once) ─────────────────────
WRITE_FLAG=(); ACCESS="read-only"
if [[ "$WRITE" == "true" ]]; then WRITE_FLAG=(--write); ACCESS="WRITE"; fi
echo "▶ Creating a ${ACCESS} UserPass user (description: ${USER_DESC})…" >&2
USER_JSON="$("${STACKIT[@]}" secrets-manager user create --instance-id "$INSTANCE_ID" "${WRITE_FLAG[@]}" --description "$USER_DESC" -o json)"
SM_USERNAME="$(printf '%s' "$USER_JSON" | jq -r '.username // empty')"
SM_PASSWORD="$(printf '%s' "$USER_JSON" | jq -r '.password // empty')"

if [[ -z "$SM_USERNAME" || -z "$SM_PASSWORD" ]]; then
  echo "Error: user create did not return username/password. Raw response:" >&2
  printf '%s\n' "$USER_JSON" >&2
  exit 1
fi

# ── 3. Handoff ───────────────────────────────────────────────────────────────
PASSWORD_MASKED="yes"
if [[ -n "$GITLAB_PROJECT" ]]; then
  echo "▶ Writing UserPass into GitLab CI/CD variables of ${GITLAB_PROJECT} (Protected)…" >&2
  # `glab variable set` is create-only (no upsert) → delete any existing var first so the
  # script is idempotent on re-run (otherwise: 400 "key has already been taken").
  glab variable delete "$USERNAME_VAR" -R "$GITLAB_PROJECT" >/dev/null 2>&1 || true
  glab variable delete "$PASSWORD_VAR" -R "$GITLAB_PROJECT" >/dev/null 2>&1 || true
  # Self-documenting CI/CD variables: give each a --description so a maintainer reading the
  # Settings → CI/CD → Variables list knows what it feeds and how to rotate it, without
  # cross-referencing the pipeline. GitLab caps descriptions at 255 chars — keep them terse.
  USERNAME_DESC="STACKIT Secrets Manager UserPass username for vault-kv secret store (instance ${NAME}); feeds PLATFORM__SECRET_STORE__AUTH__USERNAME. Set by the stackit-vault skill. Rotate together with ${PASSWORD_VAR}."
  PASSWORD_DESC="STACKIT Secrets Manager UserPass password for vault-kv secret store (instance ${NAME}); feeds PLATFORM__SECRET_STORE__AUTH__PASSWORD. Set by the stackit-vault skill. Rotate together with ${USERNAME_VAR}."
  # GitLab rejects descriptions >255 chars (400) — that would fail BOTH the masked set and its
  # protected fallback and LOSE the once-shown password. Truncate defensively so the value always lands.
  USERNAME_DESC="${USERNAME_DESC:0:255}"
  PASSWORD_DESC="${PASSWORD_DESC:0:255}"
  # Username is an identifier, not a secret → Protected, not masked (STACKIT usernames
  # often fail GitLab's mask rules anyway: min 8 chars, restricted charset).
  glab variable set "$USERNAME_VAR" -R "$GITLAB_PROJECT" --protected --description "$USERNAME_DESC" --value "$SM_USERNAME" >/dev/null
  # Password → try masked+protected; GitLab rejects values outside its mask charset
  # (400 {value: [is invalid]}). Fall back to Protected-only so the once-shown password is
  # NEVER lost to a masking rejection — losing it means deleting the user and re-issuing.
  if ! glab variable set "$PASSWORD_VAR" -R "$GITLAB_PROJECT" --masked --protected --description "$PASSWORD_DESC" --value "$SM_PASSWORD" >/dev/null 2>&1; then
    PASSWORD_MASKED="no"
    glab variable set "$PASSWORD_VAR" -R "$GITLAB_PROJECT" --protected --description "$PASSWORD_DESC" --value "$SM_PASSWORD" >/dev/null
    echo "  ⚠ Password not mask-compatible — stored Protected but UNMASKED. Consider re-issuing" >&2
    echo "    the user for a mask-compatible password, or use GitLab 'masked and hidden'." >&2
  fi
  echo "  ✓ Set ${USERNAME_VAR} (protected) / ${PASSWORD_VAR} (protected, masked=${PASSWORD_MASKED})" >&2
fi

cat <<EOF

════════════════════════════════════════════════════════════════════════════════
 STACKIT Secrets Manager provisioned — connection tuple
════════════════════════════════════════════════════════════════════════════════
 Instance name : ${NAME}
 Instance id   : ${INSTANCE_ID}      (← KV v2 MOUNT)
 Base URL      : ${BASE_URL}
 Region        : ${REGION}
 Auth          : UserPass (${ACCESS}), auth mount "userpass"
 Username      : ${SM_USERNAME}
EOF

# The password is a secret. Only echo it when there is NO store to hand it to
# (manual handoff). When it is written to a CI/CD var, it is never echoed — so it
# cannot leak into logs/transcripts. STACKIT reveals it only once, so a store
# write that fails must abort loudly (set -e) rather than silently drop it.
if [[ -n "$GITLAB_PROJECT" ]]; then
  echo " Password      : «written to Protected CI/CD var ${PASSWORD_VAR} (masked=${PASSWORD_MASKED}) in ${GITLAB_PROJECT}, not echoed»"
  echo " Username also stored as ${USERNAME_VAR} (protected)."
else
  echo " Password      : ${SM_PASSWORD}"
  echo " ⚠ Shown ONLY here — STACKIT never reveals it again. Capture it now."
fi

cat <<'EOF'

 Hand these to the consumer's integration step. For the Platform Service (PS), that is
 platform-service-integration-scaffold (Phase 3·B2-secrets) / -knowledge (§ "Secret store"),
 which maps them onto PLATFORM__SECRET_STORE__* and owns the vault-feature / preview-first checks.
════════════════════════════════════════════════════════════════════════════════
EOF
