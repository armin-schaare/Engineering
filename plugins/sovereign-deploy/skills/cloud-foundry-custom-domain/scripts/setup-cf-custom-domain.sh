#!/usr/bin/env bash
# Registers a custom domain in Cloud Foundry and maps routes for live and
# preview spaces. Safe to run multiple times — create-domain and map-route
# are idempotent.
#
# Works with any CF provider (STACKIT, SAP BTP, IBM Cloud, anynines, etc.).
#
# Prerequisites:
#   - cf CLI (v8) installed (pass --passcode <CF_PASSCODE> if not already logged in)
#
# Usage:
#   ./setup-cf-custom-domain.sh \
#     --api    <CF_API>          \
#     --org    <CF_ORG>          \
#     --live   <CF_SPACE_LIVE>   \
#     --preview <CF_SPACE_PREVIEW> \
#     --domain <CUSTOM_DOMAIN>
#
# Optional:
#   --preview-hostname <hostname>   (default: "preview")

set -euo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
LIVE_HOSTNAMES=("" "www")   # "" = apex route; adjust here for non-standard setups
PREVIEW_HOSTNAME="preview"

# ── Argument parsing ─────────────────────────────────────────────────────────
CF_API=""
CF_ORG=""
CF_SPACE_LIVE=""
CF_SPACE_PREVIEW=""
CUSTOM_DOMAIN=""
CF_PASSCODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --api)              CF_API="$2";            shift 2 ;;
    --org)              CF_ORG="$2";            shift 2 ;;
    --live)             CF_SPACE_LIVE="$2";     shift 2 ;;
    --preview)          CF_SPACE_PREVIEW="$2";  shift 2 ;;
    --domain)           CUSTOM_DOMAIN="$2";     shift 2 ;;
    --preview-hostname) PREVIEW_HOSTNAME="$2";  shift 2 ;;
    --passcode)         CF_PASSCODE="$2";       shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

for var in CF_API CF_ORG CF_SPACE_LIVE CF_SPACE_PREVIEW CUSTOM_DOMAIN; do
  if [[ -z "${!var}" ]]; then
    echo "Error: --${var,,} is required." >&2
    exit 1
  fi
done

# ── Prerequisites check ─────────────────────────────────────────────────────
if ! command -v cf &>/dev/null; then
  echo "Error: 'cf' CLI is not installed or not in PATH." >&2
  exit 1
fi

# ── CF auth ──────────────────────────────────────────────────────────────────
# Check for an existing session BEFORE calling cf api (which resets the token).
# If already authenticated, just re-target the org. Otherwise log in via
# --sso-passcode (pass the one-time passcode via --passcode).
if ! cf target &>/dev/null 2>&1; then
  if [[ -z "$CF_PASSCODE" ]]; then
    echo "Error: not logged in to CF. Re-run with --passcode <one-time-passcode>." >&2
    exit 1
  fi
  cf api "$CF_API"
  echo "Logging in to CF via SSO passcode..."
  cf login --sso-passcode "$CF_PASSCODE" -o "$CF_ORG" -s "$CF_SPACE_LIVE" \
    || cf target -o "$CF_ORG"
fi
cf target -o "$CF_ORG"
echo "CF org  : $CF_ORG"
echo "Domain  : $CUSTOM_DOMAIN"
echo ""

# ── Register domain (idempotent) ─────────────────────────────────────────────
echo "Registering domain '$CUSTOM_DOMAIN' in org '$CF_ORG'..."
cf create-domain "$CF_ORG" "$CUSTOM_DOMAIN" || echo "  (domain already registered — continuing)"

# ── Map routes for live space ────────────────────────────────────────────────
echo ""
echo "╌╌╌ Live space: $CF_SPACE_LIVE ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌"
cf target -o "$CF_ORG" -s "$CF_SPACE_LIVE"
for hostname in "${LIVE_HOSTNAMES[@]}"; do
  if [[ -z "$hostname" ]]; then
    echo "  Mapping apex route → $CUSTOM_DOMAIN"
    cf map-route "$CF_SPACE_LIVE" "$CUSTOM_DOMAIN"
  else
    echo "  Mapping $hostname.$CUSTOM_DOMAIN"
    cf map-route "$CF_SPACE_LIVE" "$CUSTOM_DOMAIN" --hostname "$hostname"
  fi
done

# ── Map routes for preview space ─────────────────────────────────────────────
echo ""
echo "╌╌╌ Preview space: $CF_SPACE_PREVIEW ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌"
cf target -o "$CF_ORG" -s "$CF_SPACE_PREVIEW"
echo "  Mapping $PREVIEW_HOSTNAME.$CUSTOM_DOMAIN"
# map-route requires the app to exist; fall back to create-route if not yet deployed
if ! cf map-route "$CF_SPACE_PREVIEW" "$CUSTOM_DOMAIN" --hostname "$PREVIEW_HOSTNAME" 2>/dev/null; then
  echo "  App not deployed yet — creating unbound route instead"
  cf create-route "$CUSTOM_DOMAIN" --hostname "$PREVIEW_HOSTNAME"
fi

# ── Verify ───────────────────────────────────────────────────────────────────
echo ""
echo "Route overview (filtered to $CUSTOM_DOMAIN):"
cf target -o "$CF_ORG" -s "$CF_SPACE_LIVE"
cf routes | grep -F "$CUSTOM_DOMAIN" || echo "  (none found — check cf routes output above)"

echo ""
echo "Done. Custom domain routes are mapped."
