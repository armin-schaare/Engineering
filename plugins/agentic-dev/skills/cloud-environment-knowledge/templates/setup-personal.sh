#!/bin/bash
#
# Claude Code cloud environment setup script — personal fragment.
#
# Provides: one person's customizations — attribution trailers and a user
# CLAUDE.md, including the Cloud sessions rule that keeps sessions off the
# default branch. Personal environments only; an organization-shared one has
# none.
#
# Assembly: one of up to three fragments joined into an environment's Setup
# script, in this order: forge (setup-forge.sh), personal (setup-personal.sh),
# project (setup-project.sh). cloud-environment-knowledge's
# scripts/assemble-setup-script.py joins them; the result is pasted into the
# environment dialog, never edited there. This one comes after the forge
# fragment, or alone where the forge needs none (GitHub, or Default).
#
# Runs: as root on Ubuntu 24.04, once per environment build, before Claude Code
# launches. Its files are snapshotted into every later session of the
# environment; its processes are not.
#
# Credentials: none written and none needed. The git author is not set here
# either: it goes in Environment variables as GIT_AUTHOR_NAME and
# GIT_AUTHOR_EMAIL, never as user.*, which a harness hook re-asserts on every
# session start (cloud-environment-knowledge skill, "Git identity and commit
# signing").

set -uo pipefail

plog() { printf 'personal-setup: %s\n' "$*"; }

# --- user settings: attribution ---------------------------------------------
# Merged into /root/.claude/settings.json rather than overwriting it, because
# the harness writes its own keys there.
#
#   attribution.commit ""     drop the Co-Authored-By trailer
#   attribution.pr ""         drop the pull request footer
#   attribution.sessionUrl    false drops the claude.ai session link, which is a
#                             SEPARATE key — emptying .commit alone leaves it
#
# Delete this block to keep the default trailers.
if python3 - <<'PYEOF'
import json, pathlib
p = pathlib.Path("/root/.claude/settings.json")
d = json.loads(p.read_text()) if p.exists() else {}
d.setdefault("attribution", {}).update({"commit": "", "pr": "", "sessionUrl": False})
p.parent.mkdir(parents=True, exist_ok=True)
p.write_text(json.dumps(d, indent=2) + "\n")
PYEOF
then plog "attribution trailers disabled in user settings"
else plog "could not write user settings"
fi

# --- user instructions: CLAUDE.md -------------------------------------------
# Loaded as user instructions in every session of this environment. Nothing is
# read from your machine: paste the portable parts of your local
# ~/.claude/CLAUDE.md over the placeholder, leaving out anything tied to that
# machine. Without a local CLAUDE.md, delete only the placeholder and keep the
# "Cloud sessions" section, which holds for everyone.
mkdir -p /root/.claude
cat > /root/.claude/CLAUDE.md <<'EOF'
# CLAUDE.md (cloud sessions)

<!-- Replace with the portable parts of your local ~/.claude/CLAUDE.md. -->

## Cloud sessions

**Never push to the default branch** (`main` or any other protected branch), not even in repositories I solely own: push a feature branch. In my own repositories, stop there — I land the branch from my local checkout and re-sign it. In shared repositories, open a pull request against the default branch and leave the merge to me — it is squash-merged in the forge's web UI. Commits here are signed with the harness's key; never configure or add a personal signing key, and never change the committer yourself (`GIT_COMMITTER_*`, `git -c user.*`, `--reset-author`): the environment sets it where the forge requires it. If a push is rejected over the committer or a signature, stop and report the `remote:` lines.
EOF
plog "user CLAUDE.md written"

exit 0
