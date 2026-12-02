#!/usr/bin/env bash
# Provisions STACKIT Object Storage for a project: enables the service (idempotent),
# creates an S3 bucket (optionally with Object Lock / WORM), creates a credentials
# group, and issues a fresh S3 access key / secret key inside that group.
#
# Optionally stores the resulting S3 credentials as a CF user-provided service (CUPS)
# in a CF space for seamless handoff to a CF app (its cf-start.js maps the CUPS to the
# S3_* env vars the app expects). Without CF flags the credentials and the env-var
# block are printed to stdout.
#
# Idempotent: an existing bucket / credentials group with the same name is reused;
# only a new credential (access key + secret key) is always issued, because STACKIT
# only reveals the secret key once at creation time.
#
# IMPORTANT — credential scope: STACKIT Object Storage S3 credentials are PROJECT-WIDE.
# A credentials group's keys can read/write EVERY bucket in the STACKIT project, not
# just --bucket. Separate credentials groups give separate, individually-revocable keys
# but NOT bucket-level isolation. True isolation between stages/tenants requires
# separate STACKIT projects.
#
# Prerequisites:
#   - stackit CLI installed and authenticated (stackit auth login)
#   - jq installed
#   - cf CLI v8 installed (only if --cf-api/--cf-org/--cf-space are given)
#
# Usage:
#   ./setup-stackit-object-storage-bucket.sh \
#     --project-id        <uuid>             \
#     --bucket            <bucket-name>      \
#    [--region            eu01|eu02]         \
#    [--object-lock]                         \
#    [--credentials-group <name>]            \
#    [--expire-date       <RFC3339>]         \
#    [--cf-api            <url>]             \
#    [--cf-org            <name>]            \
#    [--cf-space          <name>]           \
#    [--cf-passcode       <one-time-code>]  \
#    [--cups-name         <name>]
#
# Required:
#   --project-id    STACKIT project UUID
#   --bucket        S3 bucket name (DNS-style, globally unique within the project)
#
# Optional:
#   --region            STACKIT region; default eu01 (Germany). eu02 = Austria.
#   --object-lock       Create the bucket with Object Lock enabled (WORM). Must be set
#                       at creation time — it cannot be turned on for an existing bucket.
#   --credentials-group Name of the credentials group; default "<bucket>-cg".
#   --expire-date       Optional credential expiry (RFC3339, e.g. 2027-01-01T00:00:00Z).
#   --no-bucket-policy  Skip the default least-privilege bucket policy (see below).
#   --group-urn         Override the credentials-group principal URN for the bucket
#                       policy (only needed if the CLI does not return it).
#
# Bucket policy (default ON): by default the script scopes the new bucket to ONLY this
# credentials group via an S3 bucket policy (Allow this group + Deny every other
# principal). This is what actually isolates the bucket — STACKIT S3 keys are otherwise
# project-wide. It is applied with `aws s3api put-bucket-policy` or `s3cmd setpolicy`
# (whichever is on PATH). If the group principal URN can't be resolved or no S3 policy
# tool is installed, the script PRINTS the ready-to-apply policy + command instead of
# guessing — a wrong principal in a Deny statement can lock you out of the bucket.
#   --cups-name         CUPS name; default "<bucket>-s3". Only used with CF flags.
#   --cf-api/-org/-space  Create the S3 CUPS in this CF space (all three required together).
#   --cf-passcode       One-time SSO passcode (omit if already logged in to CF).

set -euo pipefail

# ── Argument parsing ─────────────────────────────────────────────────────────
PROJECT_ID=""
BUCKET=""
REGION="eu01"
OBJECT_LOCK="false"
CRED_GROUP=""
EXPIRE_DATE=""
BUCKET_POLICY="true"
GROUP_URN_OVERRIDE=""
CUPS_NAME=""
CF_API=""
CF_ORG=""
CF_SPACE=""
CF_PASSCODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-id)        PROJECT_ID="$2";  shift 2 ;;
    --bucket)            BUCKET="$2";      shift 2 ;;
    --region)            REGION="$2";      shift 2 ;;
    --object-lock)       OBJECT_LOCK="true"; shift 1 ;;
    --credentials-group) CRED_GROUP="$2";  shift 2 ;;
    --expire-date)       EXPIRE_DATE="$2"; shift 2 ;;
    --no-bucket-policy)  BUCKET_POLICY="false"; shift 1 ;;
    --group-urn)         GROUP_URN_OVERRIDE="$2"; shift 2 ;;
    --cups-name)         CUPS_NAME="$2";   shift 2 ;;
    --cf-api)            CF_API="$2";      shift 2 ;;
    --cf-org)            CF_ORG="$2";      shift 2 ;;
    --cf-space)          CF_SPACE="$2";    shift 2 ;;
    --cf-passcode)       CF_PASSCODE="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for var in PROJECT_ID BUCKET; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var//_/-} is required." >&2; exit 1
  fi
done

CRED_GROUP="${CRED_GROUP:-${BUCKET}-cg}"
CUPS_NAME="${CUPS_NAME:-${BUCKET}-s3}"

# Validate CF flags — all three or none
CF_FLAG_COUNT=0
[[ -n "$CF_API" ]]   && ((CF_FLAG_COUNT++)) || true
[[ -n "$CF_ORG" ]]   && ((CF_FLAG_COUNT++)) || true
[[ -n "$CF_SPACE" ]] && ((CF_FLAG_COUNT++)) || true
if [[ $CF_FLAG_COUNT -gt 0 && $CF_FLAG_COUNT -lt 3 ]]; then
  echo "Error: --cf-api, --cf-org, and --cf-space must all be provided together." >&2
  exit 1
fi
CREATE_CUPS=$( [[ $CF_FLAG_COUNT -eq 3 ]] && echo true || echo false )

# ── Prerequisites check ───────────────────────────────────────────────────────
for cmd in stackit jq; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is not installed or not in PATH." >&2; exit 1
  fi
done
if [[ "$CREATE_CUPS" == "true" ]] && ! command -v cf &>/dev/null; then
  echo "Error: 'cf' CLI is required when --cf-api/org/space are provided." >&2; exit 1
fi

# Region-derived S3 endpoint host (S3-compatible API).
ENDPOINT="https://object.storage.${REGION}.onstackit.cloud"

# ── Display configuration ────────────────────────────────────────────────────
echo "STACKIT project   : $PROJECT_ID"
echo "Bucket            : $BUCKET"
echo "Region            : $REGION"
echo "Endpoint          : $ENDPOINT"
echo "Object Lock (WORM): $OBJECT_LOCK"
echo "Credentials group : $CRED_GROUP"
echo "Bucket policy     : $( [[ "$BUCKET_POLICY" == "true" ]] && echo 'least-privilege (scope to this group)' || echo 'none (--no-bucket-policy)' )"
[[ -n "$EXPIRE_DATE" ]] && echo "Credential expiry : $EXPIRE_DATE"
if [[ "$CREATE_CUPS" == "true" ]]; then
  echo "S3 CUPS           : ${CUPS_NAME}  (space: ${CF_SPACE})"
else
  echo "Credentials       : printed to stdout"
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

REGION_ARGS=(--project-id "$PROJECT_ID" --region "$REGION")

# ── Enable Object Storage (idempotent) ────────────────────────────────────────
echo ""
echo "==> Ensuring Object Storage is enabled for the project..."
# `enable` is safe to re-run; tolerate an "already enabled" error.
if stackit object-storage enable "${REGION_ARGS[@]}" --assume-yes &>/dev/null; then
  echo "    Object Storage enabled."
else
  echo "    Object Storage already enabled (or enable was a no-op)."
fi

# ── Create bucket (idempotent) ────────────────────────────────────────────────
echo ""
echo "==> Ensuring bucket '${BUCKET}' exists..."
EXISTING_BUCKET=$(stackit object-storage bucket list "${REGION_ARGS[@]}" --output-format json 2>/dev/null \
  | jq -r --arg n "$BUCKET" 'first(.. | objects | select(.name == $n) | .name) // empty' 2>/dev/null || true)

if [[ -n "$EXISTING_BUCKET" ]]; then
  echo "    Already exists — skipping creation."
  if [[ "$OBJECT_LOCK" == "true" ]]; then
    echo "    NOTE: --object-lock was requested but the bucket already exists." >&2
    echo "          Object Lock can only be set at creation time; verify it in the portal." >&2
  fi
else
  LOCK_ARGS=()
  [[ "$OBJECT_LOCK" == "true" ]] && LOCK_ARGS+=(--object-lock-enabled)
  stackit object-storage bucket create "$BUCKET" "${REGION_ARGS[@]}" \
    --assume-yes "${LOCK_ARGS[@]}" --output-format json >/dev/null
  echo "    Bucket created${OBJECT_LOCK:+ (Object Lock: $OBJECT_LOCK)}."
fi

# ── Create credentials group (idempotent) ─────────────────────────────────────
echo ""
echo "==> Ensuring credentials group '${CRED_GROUP}' exists..."
# List and create outputs differ in shape (list items are flat; create wraps them in
# .credentialsGroup) — extract recursively so both work.
CRED_GROUP_JSON=$(stackit object-storage credentials-group list "${REGION_ARGS[@]}" --output-format json 2>/dev/null \
  | jq -c --arg n "$CRED_GROUP" 'first(.. | objects | select(.displayName == $n or .name == $n)) // empty' 2>/dev/null || true)

if [[ -n "$CRED_GROUP_JSON" ]]; then
  CRED_GROUP_ID=$(echo "$CRED_GROUP_JSON" | jq -r 'first(.. | objects | .credentialsGroupId? // empty) // empty')
  echo "    Already exists (id: ${CRED_GROUP_ID})."
else
  CRED_GROUP_JSON=$(stackit object-storage credentials-group create --name "$CRED_GROUP" "${REGION_ARGS[@]}" \
    --assume-yes --output-format json)
  CRED_GROUP_ID=$(echo "$CRED_GROUP_JSON" | jq -r 'first(.. | objects | .credentialsGroupId? // empty) // empty')
  if [[ -z "$CRED_GROUP_ID" ]]; then
    echo "Error: Could not parse credentials-group ID from output:" >&2
    echo "$CRED_GROUP_JSON" >&2; exit 1
  fi
  echo "    Created (id: ${CRED_GROUP_ID})."
fi

# Resolve the StorageGRID principal URN for bucket policies. The CLI returns it; the
# group segment is a short name (NOT the UUID), so it must be read, never assembled.
GROUP_URN=$(echo "$CRED_GROUP_JSON" | jq -r 'first(.. | objects | .urn? // empty) // empty')
if [[ -z "$GROUP_URN" && -n "$GROUP_URN_OVERRIDE" ]]; then
  GROUP_URN="$GROUP_URN_OVERRIDE"
fi

# ── Issue a fresh credential (access key + secret key) ────────────────────────
echo ""
echo "==> Issuing S3 credentials in group '${CRED_GROUP}'..."
EXPIRE_ARGS=()
[[ -n "$EXPIRE_DATE" ]] && EXPIRE_ARGS+=(--expire-date "$EXPIRE_DATE")

CRED_OUT=$(stackit object-storage credentials create \
  --credentials-group-id "$CRED_GROUP_ID" "${REGION_ARGS[@]}" \
  --assume-yes "${EXPIRE_ARGS[@]}" --output-format json)

ACCESS_KEY=$(echo "$CRED_OUT" | jq -r 'first(.. | objects | .accessKey? // empty) // empty')
SECRET_KEY=$(echo "$CRED_OUT" | jq -r 'first(.. | objects | .secretAccessKey? // empty) // empty')

if [[ -z "$ACCESS_KEY" || -z "$SECRET_KEY" ]]; then
  echo "Error: Could not parse access/secret key from credentials output:" >&2
  echo "$CRED_OUT" >&2; exit 1
fi
echo "    Access key issued (secret is shown only once)."

# ── Scope the bucket to this credentials group (default ON) ────────────────────
# A least-privilege bucket policy is what actually isolates the bucket: STACKIT S3
# keys are project-wide otherwise. The Deny/NotPrincipal statement is the part that
# enforces isolation — and the part that can lock you out if the principal is wrong,
# so we never apply it blindly.
if [[ "$BUCKET_POLICY" == "true" ]]; then
  echo ""
  echo "==> Applying least-privilege bucket policy..."

  if [[ -z "$GROUP_URN" ]]; then
    echo "    Could not resolve the credentials-group principal URN from the CLI."
    echo "    Skipping auto-apply to avoid a lock-out. Re-run with --account-id <id>,"
    echo "    or apply this policy manually (replace <group-urn>):"
    GROUP_URN="<group-urn>"
    APPLY="false"
  else
    APPLY="true"
  fi

  POLICY_JSON=$(jq -nc --arg urn "$GROUP_URN" --arg bkt "$BUCKET" '{
    Statement: [
      { Sid: "allow-owning-group", Effect: "Allow",
        Principal: { AWS: $urn }, Action: "s3:*",
        Resource: [ "arn:aws:s3:::\($bkt)", "arn:aws:s3:::\($bkt)/*" ] },
      { Sid: "deny-other-principals", Effect: "Deny",
        NotPrincipal: { AWS: $urn }, Action: "s3:*",
        Resource: [ "arn:aws:s3:::\($bkt)", "arn:aws:s3:::\($bkt)/*" ] }
    ]
  }')
  POLICY_FILE=$(mktemp)
  printf '%s\n' "$POLICY_JSON" > "$POLICY_FILE"

  POLICY_APPLIED="false"
  POLICY_ERR=""
  if [[ "$APPLY" == "true" ]]; then
    if command -v aws &>/dev/null; then
      # Pass the policy INLINE (not file://) — a native aws.exe on Windows/Git Bash
      # cannot resolve a POSIX /tmp path, which silently breaks file:// here.
      if POLICY_ERR=$(AWS_ACCESS_KEY_ID="$ACCESS_KEY" AWS_SECRET_ACCESS_KEY="$SECRET_KEY" AWS_REGION="$REGION" \
         aws s3api put-bucket-policy --endpoint-url "$ENDPOINT" \
           --bucket "$BUCKET" --policy "$POLICY_JSON" 2>&1); then
        echo "    Policy applied via aws s3api."
        POLICY_APPLIED="true"
      fi
    elif command -v s3cmd &>/dev/null; then
      if POLICY_ERR=$(s3cmd --access_key="$ACCESS_KEY" --secret_key="$SECRET_KEY" \
           --host="${ENDPOINT#https://}" --host-bucket="${ENDPOINT#https://}" \
           setpolicy "$POLICY_FILE" "s3://$BUCKET" 2>&1); then
        echo "    Policy applied via s3cmd."
        POLICY_APPLIED="true"
      fi
    fi
  fi

  if [[ "$POLICY_APPLIED" != "true" ]]; then
    echo "    ⚠️  Not auto-applied. Install aws CLI or s3cmd and run, or apply via portal."
    [[ -n "$POLICY_ERR" ]] && echo "    (tool error: ${POLICY_ERR})"
    echo "    Recovery if you lock yourself out: the project owner can overwrite the"
    echo "    bucket policy from the STACKIT portal (root identity is not bound by Deny)."
    echo "    ── Policy ($POLICY_FILE) ──"
    cat "$POLICY_FILE"
    echo ""
    echo "    aws s3api put-bucket-policy --endpoint-url ${ENDPOINT} --bucket ${BUCKET} --policy file://${POLICY_FILE}"
    echo "    # or:  s3cmd setpolicy ${POLICY_FILE} s3://${BUCKET}"
  else
    rm -f "$POLICY_FILE"
  fi
else
  echo ""
  echo "==> Skipping bucket policy (--no-bucket-policy). Keys keep project-wide reach."
fi

# ── Store or print credentials ────────────────────────────────────────────────
if [[ "$CREATE_CUPS" == "true" ]]; then
  echo ""
  echo "==> Creating S3 CUPS '${CUPS_NAME}' in space '${CF_SPACE}'..."

  if ! cf target &>/dev/null 2>&1; then
    if [[ -z "$CF_PASSCODE" ]]; then
      echo "Error: not logged in to CF. Re-run with --cf-passcode <one-time-passcode>." >&2
      exit 1
    fi
    cf api "$CF_API"
    echo "Logging in to CF via SSO passcode..."
    cf login --sso-passcode "$CF_PASSCODE" -o "$CF_ORG" -s "$CF_SPACE" || cf target -o "$CF_ORG"
  fi
  cf target -o "$CF_ORG" -s "$CF_SPACE"

  CUPS_PAYLOAD=$(jq -n \
    --arg endpoint  "$ENDPOINT"   \
    --arg accessKey "$ACCESS_KEY" \
    --arg secretKey "$SECRET_KEY" \
    --arg bucket    "$BUCKET"     \
    --arg region    "$REGION"     \
    '{endpoint:$endpoint, accessKey:$accessKey, secretKey:$secretKey, bucket:$bucket, region:$region}')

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
echo "✅  STACKIT Object Storage ready."
echo ""
echo "   Bucket            : ${BUCKET}"
echo "   Region            : ${REGION}"
echo "   Endpoint          : ${ENDPOINT}"
echo "   Object Lock (WORM): ${OBJECT_LOCK}"
echo "   Credentials group : ${CRED_GROUP} (${CRED_GROUP_ID})"
echo "   Bucket policy     : $( [[ "$BUCKET_POLICY" == "true" ]] && echo "${POLICY_APPLIED:-false}" || echo 'skipped' )"
echo ""

if [[ "$CREATE_CUPS" == "true" ]]; then
  echo "   S3 credentials stored in CUPS '${CUPS_NAME}'"
  echo "   (org: ${CF_ORG}, space: ${CF_SPACE})"
  echo "   The app's cf-start.js maps this CUPS to S3_ENDPOINT / S3_ACCESS_KEY /"
  echo "   S3_SECRET_KEY / S3_BUCKET_NAME / S3_REGION."
else
  echo "   ── App env vars (store the secret key securely — shown only once) ──"
  echo "   S3_ENDPOINT=${ENDPOINT}"
  echo "   S3_ACCESS_KEY=${ACCESS_KEY}"
  echo "   S3_SECRET_KEY=${SECRET_KEY}"
  echo "   S3_BUCKET_NAME=${BUCKET}"
  echo "   S3_REGION=${REGION}"
  echo "   ───────────────────────────────────────────────────────────────────"
fi
