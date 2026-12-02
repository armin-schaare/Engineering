#!/usr/bin/env bash
#
# Verifies a project environment from inside a session running in it: that the
# environment runs the committed project fragment (no drift), that every
# variable the fragment declares is set, and then the project's own checks.
# Prints one line per check and exits non-zero if any fails.
#
# Usage: bash verify-project-setup.sh [--repo <path to the project clone>]

set -uo pipefail

REPO="."
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

DIR="${REPO%/}/.claude/cloud-environment"
FRAGMENT="${DIR}/setup-project.sh"
failures=0

pass() { printf '  ✅ %s\n' "$*"; }
fail() { printf '  ‼️  %s\n' "$*"; failures=$((failures + 1)); }

echo "Project environment — verification (${REPO})"

if [ ! -f "$FRAGMENT" ]; then
  echo "  ℹ️  no ${FRAGMENT} — this project has no project environment; nothing to check."
  exit 0
fi

# Read a NAME="value" assignment from the committed fragment without running it.
read_assignment() {
  sed -n "s/^$1=\"\\([^\"]*\\)\".*/\\1/p" "$FRAGMENT" | head -1
}

project="$(read_assignment CLOUD_ENV_PROJECT)"
required="$(read_assignment CLOUD_ENV_REQUIRED_VARS)"

# 1. Drift: the stamp the environment's script wrote against the committed file.
committed="$(sha256sum "$FRAGMENT" | cut -d' ' -f1)"
stamp_file="/var/lib/claude-cloud-environment/${project}.sha256"
if [ ! -f "$stamp_file" ]; then
  fail "no drift stamp ${stamp_file} — the environment does not run this project's fragment,"
  echo "      or runs a version older than the stamp. Re-assemble the setup script"
  echo "      from the committed file and paste it into the environment."
elif [ "$(cat "$stamp_file")" = "$committed" ]; then
  pass "environment runs the committed fragment (${committed:0:12})"
else
  fail "drift: the environment runs fragment $(cut -c1-12 "$stamp_file"), the"
  echo "      committed one is ${committed:0:12}. Re-assemble the setup script and"
  echo "      paste it into the environment (an Owner, for an organization one)."
fi

# 2. Declared variables — names and lengths only, never values.
for name in $required; do
  # The list comes from a file in the repository: refuse anything that is not a
  # plain variable name before it reaches an indirect expansion.
  if ! [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    fail "CLOUD_ENV_REQUIRED_VARS holds '${name}', which is not a variable name — skipped"
    continue
  fi
  value="${!name:-}"
  if [ -n "$value" ]; then
    pass "${name} is set (${#value} characters)"
  else
    fail "${name} is not set — add it to the environment's Environment variables"
  fi
done

# 3. The project's own checks (services start, registries resolve, ...).
if [ -f "${DIR}/verify.sh" ]; then
  echo
  (cd "$REPO" && bash .claude/cloud-environment/verify.sh) || failures=$((failures + 1))
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "Project checks passed."
  exit 0
fi
echo "${failures} project check(s) failed — see the notes above."
exit 1
