#!/bin/bash
#
# Claude Code cloud environment setup script — project fragment: <project>.
#
# Provides: what this one project needs beyond the forge — toolchains, native
# services, access to private package registries. Committed to the project as
# .claude/cloud-environment/setup-project.sh and shared by everyone on the
# team; changed through the forge skill, which re-assembles setup.sh alongside.
#
# Assembly: one of up to three fragments joined into an environment's Setup
# script, in this order: forge (setup-forge.sh), personal (setup-personal.sh),
# project (setup-project.sh). cloud-environment-knowledge's
# scripts/assemble-setup-script.py joins them; the result is pasted into the
# environment dialog, never edited there. This one comes last: it appends to the
# CLAUDE.md the personal fragment creates. The assembler fills in
# CLOUD_ENV_FRAGMENT_SHA256 below with this file's SHA-256, so a session can
# tell whether its environment still runs the committed version.
#
# Runs: as root on Ubuntu 24.04, once per environment build, before Claude Code
# launches. Its files are snapshotted into every later session of the
# environment; its processes are not.
#
# Credentials: none written. Every value it needs at run time is read from
# Environment variables by the tool that uses it; the names are listed in
# CLOUD_ENV_REQUIRED_VARS so the verify script can check them.

set -uo pipefail

CLOUD_ENV_PROJECT="<project>"            # e.g. order-service
CLOUD_ENV_REQUIRED_VARS=""               # space-separated names, e.g. "CARGO_REGISTRIES_ACME_TOKEN"
CLOUD_ENV_FRAGMENT_SHA256="@FRAGMENT_SHA256@"

prlog() { printf 'project-setup(%s): %s\n' "$CLOUD_ENV_PROJECT" "$*"; }

# --- 1. packages and toolchains ----------------------------------------------
# Native packages for the services the tests need (CI `services:`), and any
# toolchain the project pins (rust-toolchain.toml, .nvmrc, .python-version).
# Keep the whole script under ~5 minutes, or the environment is not cached.
#
# apt-get update -qq && apt-get install -y -qq <packages> || prlog "apt install failed"

# --- 2. private registries ---------------------------------------------------
# Registry *configuration* only, never a token: cargo, npm, uv and Gradle read
# their credentials from environment variables at run time.
#
# Example (cargo): the index URL is public configuration; the token comes from
# CARGO_REGISTRIES_<NAME>_TOKEN in Environment variables.

# --- 3. instructions for the session -----------------------------------------
# Appended to the user CLAUDE.md, never overwriting it: a personal fragment may
# have written it already. Running processes are not snapshotted, so services
# are started per session by the script this section names.
mkdir -p /root/.claude
cat >> /root/.claude/CLAUDE.md <<EOF

## Project: ${CLOUD_ENV_PROJECT}

After cloning ${CLOUD_ENV_PROJECT}, run \`bash .claude/cloud-environment/start-services.sh\` from its root before building or testing it.
EOF

# Organization-shared environments carry no personal fragment, so the rule that
# keeps sessions off the default branch has to come from here. Keep this block
# if the project's environment is (or may become) organization-shared; it is
# harmless next to a personal fragment that says the same.
cat >> /root/.claude/CLAUDE.md <<'EOF'

## Cloud sessions

**Never push to the default branch** or any other protected branch: push a feature branch and open a merge or pull request against the default branch, and leave the merge to a person. Never configure or add a personal signing key, and never change the committer yourself (`GIT_COMMITTER_*`, `git -c user.*`, `--reset-author`): the environment sets it where the forge requires it. If a push is rejected over the committer or a signature, stop and report the `remote:` lines.
EOF

# --- 4. drift stamp ----------------------------------------------------------
# verify-project-setup.sh compares this with the committed file's hash.
mkdir -p /var/lib/claude-cloud-environment
printf '%s\n' "$CLOUD_ENV_FRAGMENT_SHA256" \
  > "/var/lib/claude-cloud-environment/${CLOUD_ENV_PROJECT}.sha256"
prlog "done"

exit 0
