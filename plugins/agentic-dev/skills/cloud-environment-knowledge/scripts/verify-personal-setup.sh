#!/usr/bin/env bash
#
# Verifies the personal customizations of a cloud environment from inside a
# session running in it: attribution settings, user CLAUDE.md, git identity and
# signing, and synced plugins. Prints one line per check and exits non-zero if a
# check fails. Plugin listing is informational.
#
# Usage: bash verify-personal-setup.sh [--author-email <email>] [--committer harness|author]
#   --committer harness (default, GitHub): GIT_COMMITTER_* must stay unset so the
#   harness signature verifies. --committer author (GitLab): the committer must be
#   the author, since GitLab's push rules check the committer's email.

set -uo pipefail

AUTHOR_EMAIL=""
COMMITTER="harness"
while [ $# -gt 0 ]; do
  case "$1" in
    --author-email) AUTHOR_EMAIL="${2:-}"; shift 2 ;;
    --committer) COMMITTER="${2:-}"; shift 2
      case "$COMMITTER" in harness|author) ;; *) echo "--committer takes harness or author" >&2; exit 2 ;; esac ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

failures=0
pass() { printf '  ✅ %s\n' "$*"; }
fail() { printf '  ‼️  %s\n' "$*"; failures=$((failures + 1)); }
info() { printf '  ℹ️  %s\n' "$*"; }

echo "Cloud environment — personal customizations"

# 1. Cloud session? Locally none of this applies.
if [ "${CLAUDE_CODE_REMOTE:-}" = "true" ]; then
  pass "running in a cloud session"
else
  info "not a cloud session — run this in a session started in the environment"
fi

# 2. Attribution keys, from the setup-script fragment. Whether Claude Code
#    honors this file in the cloud is confirmed only by a real commit's trailers.
#    Exit codes: 0 all three keys, 1 none, 2 some — only a partial set is wrong.
settings="${HOME}/.claude/settings.json"
python3 - "$settings" <<'PYEOF'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
a = json.loads(p.read_text()).get("attribution", {}) if p.exists() else {}
hits = [a.get("commit") == "", a.get("pr") == "", a.get("sessionUrl") is False]
sys.exit(0 if all(hits) else 2 if any(hits) else 1)
PYEOF
case $? in
  0) pass "attribution keys set in ${settings}" ;;
  1) info "no attribution keys in ${settings} — default trailers apply. If the"
     echo "      setup script has an attribution block, it did not run: start a NEW session." ;;
  *) fail "attribution only partly disabled in ${settings} — commit, pr and"
     echo "      sessionUrl are independent keys; set all three." ;;
esac

# 3. User CLAUDE.md.
if [ -s "${HOME}/.claude/CLAUDE.md" ]; then
  pass "user CLAUDE.md present ($(wc -l < "${HOME}/.claude/CLAUDE.md") lines)"
else
  info "no user CLAUDE.md — fine if none was intended"
fi

# 4. Git identity: author from the environment, committer left to the harness.
author=$(git var GIT_AUTHOR_IDENT 2>/dev/null | sed 's/ [0-9]* [-+][0-9]*$//')
committer=$(git var GIT_COMMITTER_IDENT 2>/dev/null | sed 's/ [0-9]* [-+][0-9]*$//')
echo "      author:    ${author:-?}"
echo "      committer: ${committer:-?}"
# The author comes from GIT_AUTHOR_* in Environment variables if set, else from
# git's author.* keys if someone set them; user.* is the harness's own.
if [ -n "${GIT_AUTHOR_EMAIL:-}" ]; then
  source="GIT_AUTHOR_* in Environment variables"
elif [ -n "$(git config --global --get author.email 2>/dev/null)" ]; then
  source="author.* in the global git config"
else
  source=""
fi
author_email="$(printf '%s' "$author" | sed -n 's/.*<\(.*\)>.*/\1/p')"
if [ -z "$source" ]; then
  if [ -n "$AUTHOR_EMAIL" ]; then
    fail "no author configured — commits are authored by the harness identity."
    echo "      Add GIT_AUTHOR_NAME and GIT_AUTHOR_EMAIL to Environment variables."
  else
    info "no author configured — commits are authored by the harness identity"
  fi
elif [ -n "$AUTHOR_EMAIL" ] && [ "$author_email" != "$AUTHOR_EMAIL" ]; then
  fail "author is ${author_email:-?}, expected ${AUTHOR_EMAIL} (from ${source})"
else
  pass "author comes from ${source}"
fi
committer_email="$(printf '%s' "$committer" | sed -n 's/.*<\(.*\)>.*/\1/p')"
if [ "$COMMITTER" = "author" ]; then
  if [ -z "${GIT_COMMITTER_EMAIL:-}" ] || [ -z "${GIT_COMMITTER_NAME:-}" ]; then
    fail "GIT_COMMITTER_* is not set — GitLab's 'Reject unverified users' push rule"
    echo "      rejects the harness committer. Add GIT_COMMITTER_NAME and"
    echo "      GIT_COMMITTER_EMAIL (the author's values) to Environment variables."
  elif [ "$committer_email" != "$author_email" ]; then
    fail "committer is ${committer_email:-?}, author is ${author_email:-?} — set both to the same"
  else
    pass "committer is the author (GIT_COMMITTER_* in Environment variables)"
  fi
elif [ -n "${GIT_COMMITTER_EMAIL:-}${GIT_COMMITTER_NAME:-}" ]; then
  fail "GIT_COMMITTER_* is set — the signing key belongs to the harness committer,"
  echo "      so signatures stop verifying. Remove GIT_COMMITTER_* from the variables."
fi

# 5. Signing, as the harness ships it.
if [ "$(git config --get commit.gpgsign)" = "true" ]; then
  pass "commit signing on (format: $(git config --get gpg.format || echo openpgp))"
else
  fail "commit signing off — the harness signs every commit; a GitLab group with"
  echo "      'Reject unsigned commits' rejects the push. Remove any commit.gpgsign override."
fi

# 6. Plugins synced from the claude.ai account — informational.
synced="${HOME}/.claude/plugins/synced"
if [ -d "$synced" ] && [ -n "$(ls -A "$synced" 2>/dev/null)" ]; then
  # Layout: synced/<account-id>/<folder>/. The folder is named after the plugin, except
  # for connector plugins (github, gitlab), whose folder is an ID — so read the name from
  # each plugin.json and fall back to the folder name.
  names=$(for d in "$synced"/*/*/; do
    python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' \
      "${d}.claude-plugin/plugin.json" 2>/dev/null || basename "$d"
  done | sort | tr '\n' ' ')
  info "plugins synced from claude.ai: ${names}"
else
  info "no synced plugins under ${synced} — check the skills Claude lists instead"
fi
if [ -n "${CLAUDE_CODE_PLUGIN_DIRS:-}" ]; then
  info "CLAUDE_CODE_PLUGIN_DIRS: ${CLAUDE_CODE_PLUGIN_DIRS}"
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "All checks passed. Confirm trailers and authorship on one real commit."
  exit 0
fi
echo "${failures} check(s) failed — see the notes above."
exit 1
