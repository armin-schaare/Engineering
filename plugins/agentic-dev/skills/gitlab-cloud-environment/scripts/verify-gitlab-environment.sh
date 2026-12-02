#!/usr/bin/env bash
#
# Verifies a GitLab cloud environment from inside a session running in it.
# Run after creating or changing the environment. Prints one line per check and
# exits non-zero if any check fails, so the skill can tell "works" from
# "looks configured".
#
# Usage: bash verify-gitlab-environment.sh [--project <group/project>]
#          [--repo <project clone>] [--no-personal]

set -uo pipefail

PROJECT=""
REPO=""
PERSONAL=1
while [ $# -gt 0 ]; do
  case "$1" in
    --project) PROJECT="${2:-}"; shift 2 ;;
    --repo) REPO="${2:-}"; shift 2 ;;
    --no-personal) PERSONAL=0; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

GITLAB_HOST="${GITLAB_HOST:-gitlab.com}"
failures=0

pass() { printf '  ✅ %s\n' "$*"; }
fail() { printf '  ‼️  %s\n' "$*"; failures=$((failures + 1)); }

echo "GitLab cloud environment — verification (host: ${GITLAB_HOST})"

# 1. Is this even a cloud session? Locally the environment does not apply.
if [ "${CLAUDE_CODE_REMOTE:-}" = "true" ]; then
  pass "running in a cloud session"
else
  echo "  ℹ️  not a cloud session — a cloud environment's setup script and"
  echo "      variables do not apply here. Run this inside a session started"
  echo "      in the GitLab environment."
fi

# 2. glab, from the setup script.
if command -v glab >/dev/null 2>&1; then
  pass "glab installed ($(glab --version 2>/dev/null | head -1))"
else
  fail "glab not found — the setup script did not run or failed. Check the"
  echo "      environment's Setup script field, then start a NEW session:"
  echo "      a cached environment skips the script until the script changes."
fi

# 3. The PAT, from the Environment variables field.
if [ -n "${GITLAB_TOKEN:-}" ]; then
  pass "GITLAB_TOKEN is set (${#GITLAB_TOKEN} characters)"
else
  fail "GITLAB_TOKEN is not set — add it to the environment's Environment"
  echo "      variables field, then start a NEW session (running sessions keep"
  echo "      the values they started with)."
fi

# 4. Does the token actually authenticate? This is the check that matters:
#    a present-but-expired or wrongly-scoped token passes check 3 and fails here.
if command -v glab >/dev/null 2>&1 && [ -n "${GITLAB_TOKEN:-}" ]; then
  if user=$(glab api user 2>/dev/null | python3 -c 'import sys,json; print(json.load(sys.stdin)["username"])' 2>/dev/null); then
    pass "token authenticates to ${GITLAB_HOST} as ${user}"
  else
    fail "token did not authenticate against ${GITLAB_HOST} — expired, wrong"
    echo "      host, or missing User: Read (fine-grained) or the 'api' scope."
  fi
fi

# 5. Push credentials. git credential fill is the same path git push takes.
cred=$(printf 'protocol=https\nhost=%s\n\n' "${GITLAB_HOST}" | git credential fill 2>/dev/null)
if printf '%s' "$cred" | grep -q '^password=.'; then
  pass "git credential helper answers for https://${GITLAB_HOST}"
else
  fail "no git credentials for https://${GITLAB_HOST} — git push will prompt"
  echo "      and fail. Check the credential helper in the setup script, and"
  echo "      that GITLAB_HOST there matches this host."
fi

# 6. Optional end-to-end read against a real project.
if [ -n "$PROJECT" ] && command -v glab >/dev/null 2>&1; then
  if glab api "projects/${PROJECT//\//%2F}" >/dev/null 2>&1; then
    pass "read ${PROJECT} through the API"
  else
    fail "could not read ${PROJECT} — check the path and the token's access"
  fi
fi

# 7. Personal customizations, shared with the GitHub environment. An
#    organization-shared environment has none (--no-personal).
kb="$(cd "$(dirname "$0")/../../cloud-environment-knowledge/scripts" 2>/dev/null && pwd)"
if [ "$PERSONAL" -eq 1 ]; then
  echo
  if [ -f "${kb}/verify-personal-setup.sh" ]; then
    bash "${kb}/verify-personal-setup.sh" --committer author || failures=$((failures + 1))
  else
    fail "verify-personal-setup.sh not found next to this skill (${kb})"
  fi
fi

# 8. Project environment: drift against the committed fragment, its variables,
#    and the project's own checks.
if [ -n "$REPO" ]; then
  echo
  bash "${kb}/verify-project-setup.sh" --repo "$REPO" || failures=$((failures + 1))
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "All checks passed. Clone a GitLab project with:"
  echo "  git clone https://${GITLAB_HOST}/<group>/<project>.git"
  exit 0
fi
echo "${failures} check(s) failed — see the notes above."
exit 1
