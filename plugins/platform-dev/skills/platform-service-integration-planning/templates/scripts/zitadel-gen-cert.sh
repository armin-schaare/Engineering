#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# Generate a self-signed TLS certificate for the local ZITADEL stack.
#
# Part of the `platform-service-integration-planning` skill. Copy this file into your
# repo at scripts/zitadel-gen-cert.sh. The generated files are git-ignored, never committed:
# whatever brings the stack up (the test-env bootstrap, CI's full e2e job) runs this script when
# one of them is missing, because docker-compose bind-mounts ca.pem into the Platform Service —
# a fresh checkout without it leaves the platform container unhealthy. It is idempotent:
#   bash scripts/zitadel-gen-cert.sh            # no-op when all three files exist
#   bash scripts/zitadel-gen-cert.sh --force    # regenerate
# Needs openssl (install it in CI images that lack it). Runs on Linux, macOS and Git Bash.
#
# Why HTTPS is REQUIRED locally: the ZITADEL login UI (v2) sets its 'sessions' cookie
# with the Secure flag. Over plain HTTP, zitadel.localtest.me is NOT a secure context
# (window.isSecureContext === false), so the browser drops the cookie and the password
# page dead-ends ("Could not get the context of the user ..."). With HTTPS the context
# is secure and the cookie is accepted.
#
# The cert is used by the Traefik proxy (TLS termination) and lives under
# docker/zitadel/. It is self-signed → the browser shows a one-time
# warning (accept locally). The Platform Service trusts the CA via
# PLATFORM__TLS__CA_CERT_PATH; Node/NextAuth trusts it via NODE_EXTRA_CA_CERTS=…/ca.pem.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

CERT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/docker/zitadel"
DOMAIN="zitadel.localtest.me"

# Git Bash on Windows rewrites arguments that look like POSIX paths; -subj "/CN=…" is one, and
# the rewrite breaks it. Exclude only those values, so the real file paths are still converted
# for the native openssl.exe. No effect anywhere else.
export MSYS2_ARG_CONV_EXCL="/CN="

mkdir -p "$CERT_DIR"

# All three files, not just cert.pem/key.pem: a missing ca.pem alone must regenerate too.
if [[ -f "$CERT_DIR/ca.pem" && -f "$CERT_DIR/cert.pem" && -f "$CERT_DIR/key.pem" && "${1:-}" != "--force" ]]; then
  echo "Certificates already exist in $CERT_DIR (regenerate with --force)"
  exit 0
fi

# Step 1: CA key + self-signed CA certificate (CA:TRUE)
openssl req -x509 -nodes -newkey rsa:2048 \
  -keyout "$CERT_DIR/ca-key.pem" \
  -out "$CERT_DIR/ca.pem" \
  -days 3650 \
  -subj "/CN=Local Dev CA/O=Local Dev" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" \
  2>/dev/null

# Step 2: server key + CSR
openssl req -nodes -newkey rsa:2048 \
  -keyout "$CERT_DIR/key.pem" \
  -out "$CERT_DIR/csr.pem" \
  -subj "/CN=$DOMAIN/O=Local Dev" \
  2>/dev/null

# Step 3: sign the server certificate with the CA (CA:FALSE, with SAN). The extensions go
# through a real file: a native openssl.exe (Git Bash) cannot open a <(…) process substitution.
printf "subjectAltName=DNS:%s,DNS:localhost,IP:127.0.0.1\nbasicConstraints=CA:FALSE\n" "$DOMAIN" \
  > "$CERT_DIR/cert.ext"
openssl x509 -req \
  -in "$CERT_DIR/csr.pem" \
  -CA "$CERT_DIR/ca.pem" \
  -CAkey "$CERT_DIR/ca-key.pem" \
  -CAcreateserial \
  -out "$CERT_DIR/cert.pem" \
  -days 3650 \
  -extfile "$CERT_DIR/cert.ext" \
  2>/dev/null

rm -f "$CERT_DIR/csr.pem" "$CERT_DIR/ca.srl" "$CERT_DIR/cert.ext"

chmod 644 "$CERT_DIR/ca.pem" "$CERT_DIR/cert.pem"
chmod 600 "$CERT_DIR/ca-key.pem" "$CERT_DIR/key.pem"

echo "Certificates generated:"
echo "  $CERT_DIR/ca.pem      (CA trust anchor for rustls/reqwest + Node, CA:TRUE)"
echo "  $CERT_DIR/cert.pem    (server certificate for Traefik, CA:FALSE)"
echo "  $CERT_DIR/key.pem     (server key for Traefik)"
echo
echo "Next steps:"
echo "  1. docker compose --profile zitadel up -d --force-recreate zitadel-proxy zitadel-api zitadel-login"
echo "  2. In .env.local: OIDC_ISSUER=https://$DOMAIN:8080 and point NODE_EXTRA_CA_CERTS at ca.pem."
