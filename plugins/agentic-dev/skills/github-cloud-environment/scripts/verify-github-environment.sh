#!/usr/bin/env bash
#
# Verifies a GitHub cloud environment from inside a session running in it, in
# the session's GitHub repository: the GitHub proxy path, then the personal
# customizations (cloud-environment-knowledge's verify-personal-setup.sh).
# Prints one line per check and exits non-zero if any check fails.
#
# Usage: bash verify-github-environment.sh [--author-email <email>]
#          [--repo <project clone>] [--no-personal]

set -uo pipefail

PASS_ARGS=()
REPO=""
PERSONAL=1
while [ $# -gt 0 ]; do
  case "$1" in
    --author-email) PASS_ARGS+=(--author-email "${2:-}"); shift 2 ;;
    --repo) REPO="${2:-}"; shift 2 ;;
    --no-personal) PERSONAL=0; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

failures=0
pass() { printf '  ✅ %s\n' "$*"; }
fail() { printf '  ‼️  %s\n' "$*"; failures=$((failures + 1)); }
info() { printf '  ℹ️  %s\n' "$*"; }

echo "GitHub cloud environment — verification"

# 1. Token: the proxy placeholder, not a real token pasted into the variables.
case "${GH_TOKEN:-}" in
  proxy-injected) pass "GH_TOKEN is the proxy placeholder — the credential stays outside the VM" ;;
  "")             info "GH_TOKEN unset — gh relies on the built-in proxy path" ;;
  *)              fail "GH_TOKEN holds a real token — it is readable by every user of the"
                  echo "      environment. Remove it from Environment variables." ;;
esac

# 2. The repository: a GitHub remote, readable over REST through the proxy.
remote=$(git remote get-url origin 2>/dev/null || true)
slug=$(printf '%s' "$remote" | sed -E 's#^.*github\.com[:/]+##; s#\.git$##')
if [ -z "$remote" ]; then
  info "no git remote here — cd into the session's repository for the API check"
elif [ "$slug" = "$remote" ]; then
  info "origin is not on github.com (${remote}) — API check skipped"
elif gh api "repos/${slug}" --jq .full_name >/dev/null 2>&1; then
  pass "REST API reaches ${slug} through the proxy"
else
  fail "could not read ${slug} over REST — is the repository attached to this"
  echo "      session, and is GitHub connected (Claude GitHub App or /web-setup)?"
fi

# 3. GraphQL is blocked by design — informational, so gh pr/issue failures are
#    not misread as a broken environment.
info "gh pr / gh issue use GraphQL, which the proxy blocks — use gh api or the GitHub tools"

# 4. Personal customizations, shared with the GitLab environment. An
#    organization-shared environment has none (--no-personal).
kb="$(cd "$(dirname "$0")/../../cloud-environment-knowledge/scripts" 2>/dev/null && pwd)"
if [ "$PERSONAL" -eq 1 ]; then
  echo
  if [ -f "${kb}/verify-personal-setup.sh" ]; then
    bash "${kb}/verify-personal-setup.sh" "${PASS_ARGS[@]}" || failures=$((failures + 1))
  else
    fail "verify-personal-setup.sh not found next to this skill (${kb})"
  fi
fi

# 5. Project environment: drift against the committed fragment, its variables,
#    and the project's own checks — only with an explicit --repo, since it runs
#    the repository's own verify.sh.
if [ -n "$REPO" ]; then
  echo
  bash "${kb}/verify-project-setup.sh" --repo "$REPO" || failures=$((failures + 1))
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "GitHub environment verified."
  exit 0
fi
echo "Verification failed — see the notes above."
exit 1
