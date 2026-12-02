#!/usr/bin/env bash
set -euo pipefail
# Linux/macOS - downloads the latest STACKIT CLI release and verifies SHA-256 checksum before extracting
VER=$(curl -s https://api.github.com/repos/stackitcloud/stackit-cli/releases/latest | jq -r '.tag_name')
VERNUM="${VER#v}"
case "$(uname -s)" in
  Linux)  OS=linux ;;
  Darwin) OS=darwin ;;
  *) echo "Unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac
case "$(uname -m)" in
  x86_64|amd64)  ARCH=amd64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac
BASE="stackit-cli_${VERNUM}_${OS}_${ARCH}"
ROOT="https://github.com/stackitcloud/stackit-cli/releases/download/$VER"
curl -fsSL "$ROOT/$BASE.tar.gz"                        -o /tmp/stackit.tar.gz
curl -fsSL "$ROOT/stackit-cli_${VERNUM}_checksums.txt" -o /tmp/stackit-checksums.txt
expected=$(grep -F "$BASE.tar.gz" /tmp/stackit-checksums.txt | awk '{print $1}')
if command -v sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum /tmp/stackit.tar.gz | awk '{print $1}')
else
  actual=$(shasum -a 256 /tmp/stackit.tar.gz | awk '{print $1}')   # macOS
fi
[ -n "$expected" ] && [ "$expected" = "$actual" ] || { echo "Checksum mismatch! expected=$expected actual=$actual" >&2; exit 1; }
mkdir -p ~/.local/bin
tar xz -C ~/.local/bin -f /tmp/stackit.tar.gz
echo "Installed to ~/.local/bin - ensure this directory is in your PATH."
