#!/usr/bin/env bash
# Checks, inside the runner's job, what a Claude cloud session auditing the
# Renovate setup cannot check itself, and hands it the result as an annotation.
#
#   What                                   Why the session cannot   Why the job can
#   Dependabot settings per repository     its GitHub proxy         calls GitHub directly
#                                          refuses the request      with the app's token
#   Updates held because their source      the debug log is stored  the log is still on
#   reports no release date (debug log)    outside GitHub           the job's disk
#
# Annotations are the way back because the session can read them:
#   gh api repos/<this repository>/check-runs/<job id>/annotations
# Every run publishes one, whoever or whatever started it.
#
# Usage: GH_TOKEN=... report-audit.sh <renovate.ndjson>
#
# It only reports: a finding never fails the run. "unknown" means that a value
# could not be read, never that it is fine.
set -uo pipefail

log=${1:?usage: report-audit.sh <renovate.ndjson>}

# Annotation text is one line; these escapes are GitHub's.
annotate() { # level title message
  local m=$3
  m=${m//'%'/%25}; m=${m//$'\r'/}; m=${m//$'\n'/%0A}
  printf '::%s title=%s::%s\n' "$1" "$2" "$m"
}

if [ ! -s "$log" ]; then
  annotate warning "Renovate audit" "unknown: this run wrote no debug log"
  exit 0
fi

if ! repos=$(jq -r 'select(.msg == "Repository finished" and .enabled == true) | .repository' "$log" | tr -d '\r' | sort -u); then
  annotate warning "Renovate audit" "unknown: the debug log could not be read"
  exit 0
fi

if [ -z "$repos" ]; then
  annotate warning "Renovate audit" "unknown: the debug log names no repository with Renovate enabled"
  exit 0
fi

# 204 when alerts are on, 404 when they are off. A token without access also
# gets a 404, so "off" is only reported for a repository the token can read.
alerts() {
  local out
  if out=$(gh api "repos/$1/vulnerability-alerts" 2>&1); then
    echo on
  elif [[ $out == *"alerts are disabled"* ]]; then
    echo off
  else
    echo unknown
  fi
}

fix_prs() {
  local out
  out=$(gh api "repos/$1/automated-security-fixes" --jq .enabled 2>/dev/null) || out=
  case $out in
    true) echo on ;;
    false) echo off ;;
    *) echo unknown ;;
  esac
}

level=notice
report=
while IFS= read -r repo; do
  a=$(alerts "$repo")
  f=$(fix_prs "$repo")
  held=$(jq -r --arg repo "$repo" '
    select(.repository == $repo and ((.msg // "") | test("do(es)? not have a releaseTimestamp")))
    | "\(.depName // .packageName // "unnamed") \((.versions // []) | join(", "))"' "$log" |
    tr -d '\r' | sort -u | paste -sd ';' -)
  [ "$a" = on ] && [ "$f" = off ] && [ -z "$held" ] || level=warning
  report+="$repo: Dependabot alerts $a, Dependabot fix PRs $f, held without a release date: ${held:-none}"$'\n'
done <<<"$repos"

annotate "$level" "Renovate audit" "${report%$'\n'}"
