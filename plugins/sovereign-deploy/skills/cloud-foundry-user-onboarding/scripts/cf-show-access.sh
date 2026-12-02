#!/usr/bin/env bash
# Prints the full CF access matrix for an org - every user, every org and space role - in
# one API call.
#
# Why not `cf org-users` + `cf space-users`: those need one call per space, they omit
# users who hold no role yet, and neither shows org and space roles side by side. A single
# /v3/roles read with ?include=user,organization,space renders the whole picture, which is
# what you need to answer "what does this person actually have?" and to spot the classic
# gap - an OrgManager with no space roles, who can grant themselves anything but sees
# nothing.
#
# Prerequisites:
#   - cf CLI v8 installed and logged in with visibility on the org
#   - jq installed
#
# Usage:
#   ./cf-show-access.sh --org <CF_ORG> [--user <username>] [--api <CF_API>]

set -euo pipefail

CF_ORG=""
CF_USER=""
CF_API=""

while [ $# -gt 0 ]; do
  case "$1" in
    --org)  CF_ORG="$2"; shift 2 ;;
    --user) CF_USER="$2"; shift 2 ;;
    --api)  CF_API="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -n "$CF_ORG" ] || { echo "ERROR: --org is required" >&2; exit 2; }

if [ -n "$CF_API" ]; then
  cf api "$CF_API"
fi

ROLES_JSON="$(cf curl "/v3/roles?per_page=1000&include=user,organization,space")"

# An expired session makes `cf curl` print a CF error document instead of a role list;
# without this check it surfaces as a bash integer error further down.
if ! echo "$ROLES_JSON" | jq -e '.pagination.total_results | numbers' > /dev/null 2>&1; then
  echo "ERROR: /v3/roles did not return a role list - is the cf session still valid? (cf login --sso)" >&2
  echo "$ROLES_JSON" | jq -r '.errors[]?.detail // empty' 2>/dev/null >&2 || true
  exit 1
fi

TOTAL="$(echo "$ROLES_JSON" | jq -r '.pagination.total_results')"
FETCHED="$(echo "$ROLES_JSON" | jq -r '.resources | length')"
if [ "$TOTAL" -gt "$FETCHED" ]; then
  echo "WARNING: ${TOTAL} role assignments exist but only ${FETCHED} were fetched - output is incomplete." >&2
fi

echo "$ROLES_JSON" | jq -r --arg org "$CF_ORG" --arg user "${CF_USER}" '
    (.included.users         // [] | map({key: .guid, value: .username}) | from_entries) as $u
  | (.included.organizations // [] | map({key: .guid, value: .name})     | from_entries) as $o
  | (.included.spaces        // [] | map({key: .guid, value: {name: .name, org: .relationships.organization.data.guid}}) | from_entries) as $s
  | [ .resources[]
      | (.relationships.user.data.guid)          as $ug
      | (.relationships.organization.data.guid)  as $og
      | (.relationships.space.data.guid)         as $sg
      | { user:  ($u[$ug] // $ug),
          scope: (if $og then "org:" + ($o[$og] // $og) else ($s[$sg].name // $sg) end),
          owner: (if $og then ($o[$og] // "") else ($o[$s[$sg].org] // "") end),
          role:  .type }
    ]
  | map(select(.owner == $org))
  | map(select($user == "" or .user == $user))
  | sort_by(.user, .scope, .role)
  | .[] | [.user, .scope, .role] | @tsv
' | awk -F'\t' '
    { if ($1 != last) { if (NR > 1) print ""; print "== " $1; last = $1 }
      printf "   %-24s %s\n", $2, $3 }
    END { if (NR == 0) print "(no role assignments matched)" }
  '

cat <<'HINT'

Roles: organization_manager / organization_user / organization_auditor (org scope),
space_developer / space_manager / space_auditor (space scope). An org row without matching space rows means the person
can grant themselves access but currently sees nothing in any space.
HINT
