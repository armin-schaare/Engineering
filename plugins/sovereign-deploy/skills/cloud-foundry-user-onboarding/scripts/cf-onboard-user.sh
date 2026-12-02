#!/usr/bin/env bash
# Grants a person one of the three Cloud Foundry role profiles in a CF org.
#
#   org-manager     - platform operator: OrgManager on the org, plus SpaceDeveloper +
#                     SpaceManager on the infra space and on every listed space. The org
#                     role alone grants NO space access in CF, which is why the space
#                     grants are part of the profile rather than assumed.
#   space-developer - app developer: SpaceDeveloper on the app's live/preview spaces, plus
#                     SpaceDeveloper on the shared-services spaces so they can read the
#                     LogMe service key that the OpenSearch Dashboards login requires.
#                     --with-space-manager adds SpaceManager on the app spaces only, for a
#                     team lead - that is the legitimate need that otherwise gets met by
#                     promoting an app developer to OrgManager.
#   auditor         - read-only: OrgAuditor on the org, plus SpaceAuditor on every space of
#                     the org (or only on --spaces/--services-spaces when given). Sees apps,
#                     services, events and `cf logs`; cannot change anything and cannot read
#                     credentials (CUPS, service keys, app env) - so no LogMe Dashboards login
#                     either. Spaces created later are not covered; re-run to pick them up.
#
# Corporate SSO identities do not live in CF's built-in 'uaa' directory, so --origin is
# required. The person must have run `cf login --sso` against this foundation at least
# once - CF can only bind a role to an identity UAA already knows. That login in turn needs
# a platform account (on STACKIT: a STACKIT account, self-registered at
# https://portal.stackit.cloud/ unless the email domain is federated). Without it every
# grant below fails with "No user exists with the username ...", which names the user and
# says nothing about the missing account.
#
# `cf set-org-role` / `cf set-space-role` are idempotent, so re-running after adding a
# space is safe.
#
# Prerequisites:
#   - cf CLI v8 installed, and you are logged in as an OrgManager of the target org
#   - jq installed (profile auditor without an explicit space list)
#
# Usage:
#   ./cf-onboard-user.sh \
#     --profile          <org-manager|space-developer|auditor> \
#     --user             <username-as-stored-in-uaa>   \
#     --org              <CF_ORG>                      \
#     --origin           <SSO_ORIGIN>                    (e.g. central-uaa)
#    [--spaces           <SPACE,SPACE,...>]              app spaces (auditor: default = all)
#    [--services-spaces  <SPACE,SPACE,...>]              shared-services spaces (log access)
#    [--infra-space      <SPACE>]                        org-manager only (default: services)
#    [--with-space-manager]                              space-developer only: also grant
#                                                        SpaceManager on the --spaces app
#                                                        spaces (a team lead who manages
#                                                        their own team's membership).
#                                                        Never applied to --services-spaces.
#    [--api              <CF_API>]                       run `cf api` first
#    [--dry-run]                                         print the grants, change nothing

set -euo pipefail

PROFILE=""
CF_USER=""
CF_ORG=""
ORIGIN=""
SPACES=""
SERVICES_SPACES=""
INFRA_SPACE="services"
CF_API=""
DRY_RUN="false"
WITH_SPACE_MANAGER="false"

while [ $# -gt 0 ]; do
  case "$1" in
    --profile)         PROFILE="$2"; shift 2 ;;
    --user)            CF_USER="$2"; shift 2 ;;
    --org)             CF_ORG="$2"; shift 2 ;;
    --origin)          ORIGIN="$2"; shift 2 ;;
    --spaces)          SPACES="$2"; shift 2 ;;
    --services-spaces) SERVICES_SPACES="$2"; shift 2 ;;
    --infra-space)     INFRA_SPACE="$2"; shift 2 ;;
    --api)             CF_API="$2"; shift 2 ;;
    --with-space-manager) WITH_SPACE_MANAGER="true"; shift ;;
    --dry-run)         DRY_RUN="true"; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -n "$PROFILE" ] || { echo "ERROR: --profile is required" >&2; exit 2; }
[ -n "$CF_USER" ] || { echo "ERROR: --user is required" >&2; exit 2; }
[ -n "$CF_ORG" ]  || { echo "ERROR: --org is required" >&2; exit 2; }
[ -n "$ORIGIN" ]  || { echo "ERROR: --origin is required" >&2; exit 2; }
if [ "$PROFILE" = "space-developer" ] && [ -z "${SPACES}${SERVICES_SPACES}" ]; then
  echo "ERROR: --spaces and/or --services-spaces is required for profile space-developer" >&2
  exit 2
fi

case "$PROFILE" in
  org-manager|space-developer|auditor) ;;
  *) echo "ERROR: --profile must be org-manager, space-developer or auditor" >&2; exit 2 ;;
esac

if [ "$PROFILE" = "auditor" ] && [ "$WITH_SPACE_MANAGER" = "true" ]; then
  echo "ERROR: --with-space-manager contradicts profile auditor (read-only)" >&2
  exit 2
fi

if [ "$PROFILE" = "org-manager" ] && [ "$WITH_SPACE_MANAGER" = "true" ]; then
  echo "NOTE: --with-space-manager is implied by profile org-manager; ignoring it." >&2
fi

if [ -n "$CF_API" ]; then
  cf api "$CF_API"
fi

run() {
  if [ "$DRY_RUN" = "true" ]; then
    echo "DRY-RUN: $*"
  else
    "$@"
  fi
}

split_csv() { echo "$1" | tr ',' '\n' | sed '/^[[:space:]]*$/d' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }

grant_space() {
  # grant_space <space> <role...>
  local space="$1"; shift
  for role in "$@"; do
    printf '  %-22s %s\n' "$space" "$role"
    run cf set-space-role "$CF_USER" "$CF_ORG" "$space" "$role" --origin "$ORIGIN" > /dev/null
  done
}

echo "==> Onboarding ${CF_USER} to ${CF_ORG} as profile '${PROFILE}' (origin ${ORIGIN})"

if [ "$PROFILE" = "org-manager" ]; then
  echo "  org:${CF_ORG}         OrgManager"
  run cf set-org-role "$CF_USER" "$CF_ORG" OrgManager --origin "$ORIGIN" > /dev/null

  # The infra space holds the Postgres Flex admin CUPS. Reading a CUPS's credentials
  # requires SpaceDeveloper in the space holding it, so without this the DB-provisioning
  # skill cannot resolve the admin coordinates.
  grant_space "$INFRA_SPACE" SpaceDeveloper SpaceManager

  while read -r space; do
    grant_space "$space" SpaceDeveloper SpaceManager
  done < <(split_csv "${SPACES},${SERVICES_SPACES}" | sort -u)
elif [ "$PROFILE" = "auditor" ]; then
  echo "  org:${CF_ORG}         OrgAuditor"
  run cf set-org-role "$CF_USER" "$CF_ORG" OrgAuditor --origin "$ORIGIN" > /dev/null

  # OrgAuditor grants no space visibility, exactly like OrgManager - every space needs
  # its own SpaceAuditor. Without an explicit list, cover the whole org as it is now.
  if [ -n "${SPACES}${SERVICES_SPACES}" ]; then
    AUDIT_SPACES="$(split_csv "${SPACES},${SERVICES_SPACES}" | sort -u)"
  else
    ORG_GUID="$(cf org "$CF_ORG" --guid)"
    AUDIT_SPACES="$(cf curl "/v3/spaces?organization_guids=${ORG_GUID}&per_page=5000" \
      | jq -r '.resources[].name' | sort -u)"
  fi
  while read -r space; do
    [ -n "$space" ] && grant_space "$space" SpaceAuditor
  done <<< "$AUDIT_SPACES"
else
  while read -r space; do
    if [ "$WITH_SPACE_MANAGER" = "true" ]; then
      grant_space "$space" SpaceDeveloper SpaceManager
    else
      grant_space "$space" SpaceDeveloper
    fi
  done < <(split_csv "$SPACES" | sort -u)

  # Shared-services spaces get SpaceDeveloper only - never SpaceManager, even with
  # --with-space-manager. Membership of services-<stage> is the boundary the log-access
  # grant rests on; letting an app team manage it would hand them the means to widen it.
  while read -r space; do
    grant_space "$space" SpaceDeveloper
  done < <(split_csv "$SERVICES_SPACES" | sort -u)
fi

echo
if [ "$PROFILE" = "org-manager" ]; then
  cat <<'REMINDER'
==> Not scripted - grant the STACKIT plane separately, org first then PROJECT:
    stackit organization member add <email> \
      --organization-id <STACKIT_ORG_ID> --role organization.viewer
    stackit project member add <email> \
      --project-id <STACKIT_PROJECT_ID> --role editor

    The org call is a prerequisite, not a nicety: a project role cannot be
    granted to a non-member of the organization ("subject must be part of the
    same organization as the resource"). organization.viewer is enough - every
    provisioning permission rides on the project role.

    Project 'editor' is what carries postgres-flex.*, object-storage.* and
    secrets-manager.* - i.e. what the provisioning skills need. An ORG-scope
    "Editor" (organization.member) is a different role with ~28 org-object
    permissions and NO service permissions: it looks right in the portal and
    provisions nothing. An org role is optional; add organization.viewer only
    if the org should show up in their portal. The CF grants above imply none
    of this.
REMINDER
elif [ "$PROFILE" = "auditor" ]; then
  cat <<'REMINDER'
==> Not scripted - grant the STACKIT plane separately, org first then PROJECT:
    stackit organization member add <email> \
      --organization-id <STACKIT_ORG_ID> --role organization.viewer
    stackit project member add <email> \
      --project-id <STACKIT_PROJECT_ID> --role reader

    Project 'reader' is the read-only role, with one exception the approver should
    know: it carries postgres-flex.backup.restore, a write. STACKIT auto-attaches
    the legacy companion 'project.auditor' - leave it; removing it removes 'reader'.
REMINDER
fi

echo "==> Verify:  bash cf-show-access.sh --org \"${CF_ORG}\" --user \"${CF_USER}\""
