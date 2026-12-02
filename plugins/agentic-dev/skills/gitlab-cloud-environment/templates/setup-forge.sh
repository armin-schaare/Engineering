#!/bin/bash
#
# Claude Code cloud environment setup script — forge fragment: GitLab.
#
# Provides: what the GitHub harness has natively and GitLab does not — the
# `glab` CLI, and a git credential helper so `git push` to GitLab works. Issue
# and MR work through MCP comes from the GitLab connector, not from here.
#
# Assembly: one of up to three fragments joined into an environment's Setup
# script, in this order: forge (setup-forge.sh), personal (setup-personal.sh),
# project (setup-project.sh). cloud-environment-knowledge's
# scripts/assemble-setup-script.py joins them; the result is pasted into the
# environment dialog, never edited there. This one comes first.
#
# Runs: as root on Ubuntu 24.04, once per environment build, before Claude Code
# launches. Its files are snapshotted into every later session of the
# environment; its processes are not.
#
# Credentials: none written. The token belongs in the environment's Environment
# variables as GITLAB_TOKEN, because a token written here would be baked into
# the long-lived snapshot; the credential helper reads it at push time. It is
# not a Network secret either: those authenticate GitLab's API, not git over
# HTTPS.

set -uo pipefail

# Self-managed GitLab: replace the default with your host, e.g. gitlab.example.com.
# Also add that host to the allowed domains on the environment's network
# access page.
GITLAB_HOST="${GITLAB_HOST:-gitlab.com}"

GLAB_VERSION="1.122.0"
GLAB_SHA256_amd64="242326668011a110ea6dcbe865cfbf3ab763f9909851c90ef0da23ab1f2f3808"
GLAB_SHA256_arm64="78910c21b6b517c0936e413df96e59f942558a3a4e4109370a452761f7d0f253"

log() { printf 'gitlab-env: %s\n' "$*"; }

# --- 1. glab -----------------------------------------------------------------
install_glab() {
  local arch asset url expected tmp
  case "$(uname -m)" in
    x86_64)  arch=amd64; expected="$GLAB_SHA256_amd64" ;;
    aarch64) arch=arm64; expected="$GLAB_SHA256_arm64" ;;
    *) log "unsupported architecture $(uname -m)"; return 1 ;;
  esac

  asset="glab_${GLAB_VERSION}_linux_${arch}.tar.gz"
  # The generic package registry percent-encodes dots within path segments.
  url="https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/packages/generic/glab/${GLAB_VERSION//./%2E}/${asset//./%2E}"

  tmp="$(mktemp -d)" || return 1
  # shellcheck disable=SC2064  # expand tmp now, not when the trap fires
  trap "rm -rf '${tmp}'" RETURN

  curl -fsSL --max-time 180 --retry 3 --retry-delay 2 -o "${tmp}/${asset}" "${url}" || {
    log "download failed: ${url}"; return 1; }

  printf '%s  %s\n' "${expected}" "${asset}" | (cd "${tmp}" && sha256sum -c --status -) || {
    log "checksum mismatch for ${asset}; refusing to install"; return 1; }

  tar -xzf "${tmp}/${asset}" -C "${tmp}" || return 1
  install -m 0755 "${tmp}/bin/glab" /usr/local/bin/glab || return 1
  log "installed glab ${GLAB_VERSION}"
}

if command -v glab >/dev/null 2>&1; then
  log "glab already present"
elif ! install_glab; then
  log "glab install failed — sessions will start, but GitLab commands will not work"
fi

# --- 2. git push credentials -------------------------------------------------
# GitLab accepts a PAT as the password with any username; oauth2 is conventional.
# The helper is a shell snippet git evaluates at push time, so GITLAB_TOKEN is
# read from the session environment and never written into this snapshot.
# shellcheck disable=SC2016  # GITLAB_TOKEN must reach git's config unexpanded
git config --global --replace-all \
  "credential.https://${GITLAB_HOST}.helper" \
  '!f() { echo username=oauth2; echo "password=${GITLAB_TOKEN}"; }; f'
log "git credential helper configured for https://${GITLAB_HOST}"

# A non-zero exit here stops every session in the environment from starting.
exit 0
