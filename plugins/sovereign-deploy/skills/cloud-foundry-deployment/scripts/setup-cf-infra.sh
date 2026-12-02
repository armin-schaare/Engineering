#!/usr/bin/env bash
# Creates CF service accounts for each deployment space and wires their
# credentials into GitLab CI/CD as named variables (CF_SA_USERNAME_LIVE,
# CF_SA_PASSWORD_LIVE, CF_SA_USERNAME_PREVIEW, CF_SA_PASSWORD_PREVIEW).
#
# Works with any CF provider (STACKIT, SAP BTP, IBM Cloud, anynines, etc.).
#
# Prerequisites:
#   - cf CLI (v8) installed
#   - glab CLI authenticated via:  glab auth login
#   - jq installed
#
# Usage:
#   ./setup-cf-infra.sh \
#     --api      <CF_API>           \
#     --org      <CF_ORG>           \
#     --live     <CF_SPACE_LIVE>    \
#     --preview  <CF_SPACE_PREVIEW> \
#    [--passcode <CF_PASSCODE>]     (omit if already logged in to CF)

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
CF_API=""
CF_ORG=""
CF_SPACE_LIVE=""
CF_SPACE_PREVIEW=""
CF_PASSCODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --api)      CF_API="$2";            shift 2 ;;
    --org)      CF_ORG="$2";            shift 2 ;;
    --live)     CF_SPACE_LIVE="$2";     shift 2 ;;
    --preview)  CF_SPACE_PREVIEW="$2";  shift 2 ;;
    --passcode) CF_PASSCODE="$2";       shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for var in CF_API CF_ORG CF_SPACE_LIVE CF_SPACE_PREVIEW; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var,,} is required." >&2
    exit 1
  fi
done

SA_NAME="gitlab-ci-deployer"   # CF service instance name (per space)
SK_NAME="gitlab-ci"            # CF service key name

# ── Prerequisites check ─────────────────────────────────────────────────────
for cmd in cf glab jq git; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is not installed or not in PATH." >&2
    exit 1
  fi
done

# ── Detect GitLab project from git remote ───────────────────────────────────
REMOTE_URL=$(git remote get-url origin 2>/dev/null || true)
if [[ "$REMOTE_URL" =~ ^git@[^:]+:(.+)\.git$ ]]; then
  GITLAB_PROJECT="${BASH_REMATCH[1]}"
elif [[ "$REMOTE_URL" =~ ^https?://[^/]+/(.+?)(.git)?$ ]]; then
  GITLAB_PROJECT="${BASH_REMATCH[1]}"
else
  echo "Error: Could not parse GitLab project path from remote: $REMOTE_URL" >&2
  exit 1
fi

echo "GitLab project : $GITLAB_PROJECT"
echo "CF org         : $CF_ORG"
echo ""

# ── CF login ────────────────────────────────────────────────────────────────
if ! cf target &>/dev/null 2>&1; then
  if [[ -z "$CF_PASSCODE" ]]; then
    echo "Error: not logged in to CF. Re-run with --passcode <one-time-passcode>." >&2
    exit 1
  fi
  cf api "$CF_API"
  echo "Logging in to CF via SSO passcode..."
  # Pre-target org and live space to suppress the interactive org/space prompt.
  # If the live space doesn't exist yet, CF errors after authentication; the token
  # is still obtained so re-targeting to org-only is enough.
  cf login --sso-passcode "$CF_PASSCODE" -o "$CF_ORG" -s "$CF_SPACE_LIVE" \
    || cf target -o "$CF_ORG"
fi

# ── Create spaces (idempotent) ───────────────────────────────────────────────
for space in "$CF_SPACE_LIVE" "$CF_SPACE_PREVIEW"; do
  if cf space "$space" &>/dev/null; then
    echo "Space '$space' already exists."
  else
    echo "Creating space '$space'..."
    cf create-space "$space" -o "$CF_ORG"
  fi
done

# ── GitLab variable upsert ──────────────────────────────────────────────────
# glab variable set only creates; update only updates. Try update first, then set.
# Value is always piped via stdin to handle special characters safely.
set_gitlab_var() {
  local key="$1"
  local value="$2"
  shift 2
  if ! echo "$value" | glab variable update "$key" "$@" -R "$GITLAB_PROJECT" 2>/dev/null; then
    echo "$value" | glab variable set "$key" "$@" -R "$GITLAB_PROJECT"
  fi
}

# ── Helper ──────────────────────────────────────────────────────────────────
# $1 = CF space name, $2 = variable suffix (LIVE or PREVIEW)
setup_space() {
  local space="$1"
  local var_suffix="$2"

  echo ""
  echo "╌╌╌ Space: $space  (variable suffix: _$var_suffix) ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌"
  cf target -o "$CF_ORG" -s "$space"

  # Create service instance (idempotent)
  if cf service "$SA_NAME" &>/dev/null; then
    echo "  Service instance '$SA_NAME' already exists."
  else
    echo "  Creating service instance '$SA_NAME'..."
    cf create-service space-scoped-service-account space-deployer "$SA_NAME"
  fi

  # Create service key (idempotent)
  if cf service-key "$SA_NAME" "$SK_NAME" &>/dev/null; then
    echo "  Service key '$SK_NAME' already exists."
  else
    echo "  Creating service key '$SK_NAME'..."
    cf create-service-key "$SA_NAME" "$SK_NAME"
  fi

  # Extract credentials — strip CF header lines, keep only the JSON block
  local raw json username password
  raw=$(cf service-key "$SA_NAME" "$SK_NAME")
  json=$(echo "$raw" | awk '/^\{/{found=1} found{print}')

  username=$(echo "$json" | jq -r '.credentials.username // .username')
  password=$(echo "$json" | jq -r '.credentials.password // .password')

  if [[ -z "$username" || "$username" == "null" || -z "$password" || "$password" == "null" ]]; then
    echo "  Error: could not parse credentials from service key output:" >&2
    echo "$raw" >&2
    exit 1
  fi

  echo "  Username: $username"
  echo "  Setting GitLab CI/CD variables..."

  # Username: masked (value is safe — alphanumeric + limited punctuation)
  # Password: plain variable — CF passwords contain arbitrary special characters
  #           that GitLab refuses to mask or hide; the project is private.
  set_gitlab_var "CF_SA_USERNAME_${var_suffix}" "$username" --masked \
    --description "CF service-account username for space ${space} (${SA_NAME} service instance)."
  set_gitlab_var "CF_SA_PASSWORD_${var_suffix}" "$password" \
    --description "Password for CF_SA_USERNAME_${var_suffix}. Rotate by recreating the service key on ${SA_NAME}. Not maskable (charset)."

  echo "  Done."
}

# ── Run for each space ───────────────────────────────────────────────────────
setup_space "$CF_SPACE_LIVE"    "LIVE"
setup_space "$CF_SPACE_PREVIEW" "PREVIEW"

echo ""
echo "Bootstrap complete."
echo ""
echo "  CF_SA_USERNAME_LIVE    / CF_SA_PASSWORD_LIVE     (space: $CF_SPACE_LIVE)"
echo "  CF_SA_USERNAME_PREVIEW / CF_SA_PASSWORD_PREVIEW  (space: $CF_SPACE_PREVIEW)"
