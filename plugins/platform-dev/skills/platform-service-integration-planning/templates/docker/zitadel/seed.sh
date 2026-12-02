#!/bin/sh
# ─────────────────────────────────────────────────────────────────────────────
# ZITADEL bootstrap seed — APP-AGNOSTIC TEMPLATE
#
# Part of the `platform-service-integration-planning` skill. Copy this file into
# your repo at docker/zitadel/seed.sh and rename the placeholders in the
# CONFIG block below (`myapp` → your app). It is referenced by
# templates/docker-compose.platform-service.yml (service `zitadel-init`).
#
# On first start it idempotently creates:
#   • Project      "myapp"            (= OIDC_APP_AUDIENCE — your app's own RS project)
#   • Project      "platform-service" (= OIDC_PLATFORM_AUDIENCE — downstream RS) incl.
#                  project role "platform/admin" (the PS expects it as admin_roles)
#   • Application   "myapp-app"       (OIDC, Web, auth-code with PKCE / public client)
#   • Human user    "dev" / password  (a PLAIN end-user — NO platform/admin grant, see §3)
#   • Service acct  "platform-svc"       (machine user) + JSON key -> PLATFORM_SVC_KEY_JSON.
#                  The LEAST-PRIVILEGE service identity (B2) the app and worker use. Carries
#                  platform/service-account, which CLASSIFIES it as a machine and authorizes
#                  nothing - its authority is the per-organization role each tenant grants it.
#   • Service acct  "platform-admin-svc" (machine user) + JSON key -> PLATFORM_ADMIN_KEY_JSON.
#                  The ONLY identity carrying platform/admin. For out-of-band ops scripts.
#                  NOTE both keys land in the SAME .env.local here, which the app and worker
#                  read — acceptable on a throwaway local stack, and sometimes required by a
#                  local start step. The rule "keep the admin key out of the app environment"
#                  is about DEPLOYED stages: set it for one ops run, then unset it.
#
# ── WHY THE HUMAN USER GETS NO platform/admin GRANT (the whole point) ─────────
# `platform/admin` is a GLOBAL Platform Service admin bypass (admin_roles) — strictly
# broader than an org Owner, and it does NOT represent how a real user is authorized.
# Real users are authorized by ORG MEMBERSHIP: the creator of an org automatically
# becomes its Owner via `createOrganization` (user-token-first). The PS accepts an
# aud-bound user token with NO roles claim (acceptance rests on the audience, which
# this seed wires), so the grant isn't even needed to log in. Granting it to a human
# is a god-mode antipattern. Beware the naming trap: an app's own `admin` app-role
# usually maps to the PS **`owner`** role — a different thing from `platform/admin`.
#
# So instead of granting the dev user platform/admin, this seed writes its email into
# your app's server-side org-creation founder allowlist (ORG_CREATION_ALLOWLIST_ENV
# below) — so at first login it can create an org and become Owner through the real
# flow. `platform/admin` is reserved for the separate ADMIN machine identity (§4), which the
# running app never uses.
#
# ── WHY TWO MACHINE IDENTITIES AND NOT ONE (PS >= 1.6.2) ─────────────────────
# The planes are mutually exclusive by construction: a token carrying BOTH platform/admin and
# platform/service-account stays on the ADMIN plane, and an admin token is never resolved to a
# user record - so its organization memberships never apply. An app that reads tenant data
# under a per-org role therefore cannot use the same identity for admin work, however
# convenient that would be. Listing the same claim under both settings makes the PS refuse to
# start, which is the config-level echo of the same rule.
#
# Granting a human platform/admin IS supported as a LAST-RESORT emergency escape hatch
# (§3b, commented out) — for extreme situations where nothing else can unblock you. It is
# not the normal path; leave it off for everyday use.
#
# Auth is via the PAT of the IAM_OWNER machine account auto-created at instance init
# (ZITADEL_FIRSTINSTANCE_PATPATH, written into the shared bootstrap volume by
# `zitadel start-from-init`).
#
# The script is idempotent at RESOURCE level: each step checks by search whether its
# object exists and only creates it if missing — a re-run after a partial failure heals
# the missing objects without a volume reset.
# ─────────────────────────────────────────────────────────────────────────────
set -eu

# ── CONFIG (rename these for your app) ───────────────────────────────────────
API="http://zitadel-api:8080"
HOST="zitadel.localtest.me:8080"
PAT_FILE="/zitadel/bootstrap/admin-sa.pat"

PROJECT_NAME="myapp"                     # your app's own RS project
PLATFORM_PROJECT_NAME="platform-service" # downstream RS project (defines platform/admin)
PLATFORM_ADMIN_ROLE="platform/admin"
PLATFORM_SERVICE_ACCOUNT_ROLE="platform/service-account"
APP_NAME="myapp-app"                     # the public PKCE OIDC app client

# Least-privilege machine identity (B2) for no-user work such as tenant-scoped secret reads.
# Carries platform/service-account only - see the two-identity note in the header.
SVC_USER_NAME="platform-svc"
SVC_USER_DISPLAY="Platform Service Account"

# Separate ADMIN machine identity, for out-of-band ops scripts ONLY (on DEPLOYED stages;
# locally its key shares this .env.local with the service key — see the header note). Its key lands in PLATFORM_ADMIN_KEY_JSON. The two MUST be separate:
# from PS 1.6.2 the planes are mutually exclusive - a token holding both platform/admin and
# platform/service-account stays on the ADMIN plane, and an admin token is never resolved to
# a user record, so its org memberships never apply.
ADMIN_SVC_USER_NAME="platform-admin-svc"
ADMIN_SVC_USER_DISPLAY="Platform Admin Service Account"

# The PS config file (mounted into this container, see docker-compose). The seed writes
# the generated clientId + audience into its allow-lists. ZITADEL assigns its own numeric
# clientId (a fixed value is not possible), so the real id must land in the PS allow-list.
PLATFORM_TOML="/platform-service.toml"

# Human end-user dev account — a PLAIN user, authorized by org membership (NOT platform/admin).
DEV_USER_NAME="dev"
DEV_USER_EMAIL="dev@myapp.localtest.me"
USER_PASSWORD="Test123!"

# The env var your app's server-side, deny-by-default org-creation guard reads (the founder
# allowlist). The seed writes DEV_USER_EMAIL into it so first login → createOrganization →
# Owner works locally. Rename to your app's actual var (e.g. curaibo: LAW_FIRM_CREATION_ALLOWLIST).
# Leave empty ("") to skip writing it (e.g. if your app has no such guard yet).
ORG_CREATION_ALLOWLIST_ENV="ORG_CREATION_ALLOWLIST"

REDIRECT_URI="http://localhost:3000/api/auth/callback/zitadel"
POST_LOGOUT_URI="http://localhost:3000"

# ── Wait for the PAT (written at instance init) ──────────────────────────────
echo "Waiting for admin PAT at ${PAT_FILE} ..."
i=0
while [ ! -s "${PAT_FILE}" ]; do
  i=$((i + 1))
  if [ "${i}" -gt 60 ]; then
    echo "ERROR: PAT file ${PAT_FILE} not found (timeout)." >&2
    exit 1
  fi
  sleep 2
done
TOKEN="$(tr -d '\n\r' < "${PAT_FILE}")"
echo "Admin PAT found."

# ── Helper: authenticated API call ───────────────────────────────────────────
# usage: api METHOD PATH [JSON-BODY]
api() {
  _method="$1"
  _path="$2"
  _body="${3:-}"
  if [ -n "${_body}" ]; then
    curl -sS -X "${_method}" "${API}${_path}" \
      -H "Host: ${HOST}" \
      -H "Authorization: Bearer ${TOKEN}" \
      -H "Content-Type: application/json" \
      -d "${_body}"
  else
    curl -sS -X "${_method}" "${API}${_path}" \
      -H "Host: ${HOST}" \
      -H "Authorization: Bearer ${TOKEN}" \
      -H "Content-Type: application/json"
  fi
}

# ── Helper: write/update a variable in /env.local ────────────────────────────
# usage: write_env KEY VALUE
write_env() {
  _key="$1"
  _val="$2"
  [ -f "/env.local" ] || return 0
  if grep -q "^${_key}=" /env.local; then
    _new="$(sed "s|^${_key}=.*|${_key}=${_val}|" /env.local)"
    printf '%s\n' "${_new}" > /env.local
  else
    printf '\n%s=%s\n' "${_key}" "${_val}" >> /env.local
  fi
  echo "  → ${_key} updated in /env.local"
}

# ── Helper: write a variable LITERALLY into /env.local ───────────────────────
# Like write_env but without sed (the value is not treated as a sed replacement).
# Required for values with special chars like &, \, / or \n — e.g. the JSON service
# key (PLATFORM_SVC_KEY_JSON), whose RSA key holds base64 +/= and escaped \n.
# usage: write_env_literal KEY VALUE
write_env_literal() {
  _key="$1"
  _val="$2"
  [ -f "/env.local" ] || return 0
  _rest="$(grep -v "^${_key}=" /env.local || true)"
  { printf '%s\n' "${_rest}"; printf '%s=%s\n' "${_key}" "${_val}"; } > /env.local
  echo "  → ${_key} updated in /env.local"
}

# ── Helper: ensure a value is present in a comma-separated list ──────────────
# ADDS the value; never replaces what is already there.
#
# For keys the seed must guarantee a value in but does NOT own. The founder allowlist is the
# case: the seed has to keep the dev user able to create an org, yet a developer may
# legitimately add their own address to test onboarding with a self-registered account.
#
# write_env cannot do that — it is an unconditional sed, and the seed runs on EVERY `up`. A
# hand-added address therefore survived until the next start, then vanished with nothing
# reporting it; the only visible effect was the org-creation guard refusing the account again,
# which reads as the guard being broken rather than as the value having been rewritten
# underneath it. Worse, the obvious workaround made it certain: applying the edit means
# recreating the app container, recreating walks the dependency chain, and that re-runs this
# seed — so the edit was reverted before the new container ever read it (hence `--no-deps`).
#
# Membership is tested the way an app-side allowlist guard tests it: case-insensitive,
# surrounding whitespace ignored.
# usage: ensure_env_list_contains KEY VALUE
ensure_env_list_contains() {
  _key="$1"
  _val="$2"
  [ -f "/env.local" ] || return 0

  _line="$(grep "^${_key}=" /env.local | head -n 1)"
  if [ -z "${_line}" ]; then
    printf '\n%s=%s\n' "${_key}" "${_val}" >> /env.local
    echo "  → ${_key}=${_val} created in /env.local"
    return 0
  fi

  _cur="${_line#${_key}=}"
  if [ -z "${_cur}" ]; then
    write_env "${_key}" "${_val}"
    return 0
  fi

  _needle="$(printf '%s' "${_val}" | tr '[:upper:]' '[:lower:]')"
  _found=0
  _rest="${_cur}"
  while [ -n "${_rest}" ]; do
    case "${_rest}" in
      *,*) _item="${_rest%%,*}"; _rest="${_rest#*,}" ;;
      *)   _item="${_rest}";     _rest="" ;;
    esac
    _item="$(printf '%s' "${_item}" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
    [ "${_item}" = "${_needle}" ] && _found=1
  done

  if [ "${_found}" = "1" ]; then
    echo "  → ${_key} already contains ${_val} — left unchanged (${_cur})"
  else
    write_env "${_key}" "${_cur},${_val}"
    echo "  → appended ${_val} to ${_key} — existing entries kept"
  fi
}

# ── Wait for a reachable Management API ──────────────────────────────────────
echo "Waiting for a reachable ZITADEL Management API ..."
i=0
# Success shape is {"details":{...},"result":[...]} — match only that (a transient error
# body must not read as "ready" and end the loop early).
until api GET /management/v1/projects/_search '{}' | grep -q '"result"\|"details"'; do
  i=$((i + 1))
  if [ "${i}" -gt 60 ]; then
    echo "ERROR: Management API not reachable (timeout)." >&2
    api GET /management/v1/projects/_search '{}' >&2 || true
    exit 1
  fi
  sleep 2
done

# ── Helper: find a ZITADEL project id by name ────────────────────────────────
find_project_id() {
  api POST /management/v1/projects/_search \
    "{\"queries\":[{\"nameQuery\":{\"name\":\"$1\",\"method\":\"TEXT_QUERY_METHOD_EQUALS\"}}]}" \
    | jq -r '.result[0].id // empty'
}

# ── Helper: find an app's OIDC client id by name within a project ────────────
find_app_client_id() {
  api POST "/management/v1/projects/$1/apps/_search" \
    "{\"queries\":[{\"nameQuery\":{\"name\":\"$2\",\"method\":\"TEXT_QUERY_METHOD_EQUALS\"}}]}" \
    | jq -r '.result[0].oidcConfig.clientId // empty'
}

# ── Helper: find a user id by username ───────────────────────────────────────
find_user_id() {
  api POST "/management/v1/users/_search" \
    "{\"queries\":[{\"userNameQuery\":{\"userName\":\"$1\",\"method\":\"TEXT_QUERY_METHOD_EQUALS\"}}]}" \
    | jq -r '.result[0].id // empty'
}

# ── Helper: create a human user (find-or-create, User API v2) ────────────────
# usage: ensure_human_user USERNAME GIVENNAME FAMILYNAME EMAIL
# Creates a human user with password ${USER_PASSWORD} (verified email, no password
# change required). Idempotent: if the username already exists, nothing is created.
# Call it again to seed extra users for manual role testing (all plain, no grant).
ensure_human_user() {
  _uname="$1"
  _given="$2"
  _family="$3"
  _email="$4"
  _uid="$(find_user_id "${_uname}")"
  if [ -n "${_uid}" ]; then
    echo "User '${_uname}' already exists (${_uid})."
    return 0
  fi
  echo "Creating user '${_uname}' ..."
  _resp="$(api POST /v2/users/human "$(cat <<JSON
{
  "username": "${_uname}",
  "profile": {
    "givenName": "${_given}",
    "familyName": "${_family}",
    "displayName": "${_given} ${_family}",
    "preferredLanguage": "en"
  },
  "email": {
    "email": "${_email}",
    "isVerified": true
  },
  "password": {
    "password": "${USER_PASSWORD}",
    "changeRequired": false
  }
}
JSON
)")"
  _uid="$(echo "${_resp}" | jq -r '.userId // empty')"
  if [ -z "${_uid}" ]; then
    echo "ERROR creating user '${_uname}': ${_resp}" >&2
    exit 1
  fi
  echo "  → user id: ${_uid}"
}

# ── Helper: add "VALUE" to a PS toml array, idempotently ─────────────────────
# usage: toml_add_to_array ARRAY_KEY VALUE MARKER_COMMENT
# Inserts   "VALUE", # MARKER_COMMENT   right after the `ARRAY_KEY = [` line.
# Normalizes the single-line empty form `KEY = []` to the multi-line form first, so the
# closing `]` doesn't end up on the inserted comment line (which would be invalid TOML).
toml_add_to_array() {
  _key="$1"; _val="$2"; _marker="$3"
  if grep -q "\"${_val}\"" "${PLATFORM_TOML}"; then
    echo "  → ${_val} already listed in ${PLATFORM_TOML##*/} (${_key})"
    return 0
  fi
  _toml="$(grep -v "# ${_marker}" "${PLATFORM_TOML}")"
  _toml="$(printf '%s\n' "${_toml}" | sed "s|^${_key} = \[\]\$|${_key} = [\n]|")"
  _toml="$(printf '%s\n' "${_toml}" | sed "s|^\(${_key} = \[\)\$|\1\n  \"${_val}\", # ${_marker} (generated, written by the seed)|")"
  printf '%s\n' "${_toml}" > "${PLATFORM_TOML}"
  echo "  → ${_val} written into ${PLATFORM_TOML##*/} (${_key})"
  echo "  ⚠ restart the 'platform' container so the new list is loaded: docker compose restart platform"
}

# ── 1) App RS project (find-or-create) ───────────────────────────────────────
PROJECT_ID="$(find_project_id "${PROJECT_NAME}")"
if [ -n "${PROJECT_ID}" ]; then
  echo "Project '${PROJECT_NAME}' already exists (${PROJECT_ID})."
else
  echo "Creating project '${PROJECT_NAME}' ..."
  PROJECT_RESP="$(api POST /management/v1/projects "{\"name\":\"${PROJECT_NAME}\"}")"
  PROJECT_ID="$(echo "${PROJECT_RESP}" | jq -r '.id // empty')"
  if [ -z "${PROJECT_ID}" ]; then
    echo "ERROR creating project: ${PROJECT_RESP}" >&2
    exit 1
  fi
  echo "  → project id: ${PROJECT_ID}"
fi

# ── 1b) platform-service RS project (downstream audience) ────────────────────
# Its id is placed into the token `aud` at login via the scope
#   urn:zitadel:iam:org:project:id:${PLATFORM_PROJECT_ID}:aud
# (OIDC_PLATFORM_AUDIENCE). It also defines the platform/admin role the PS expects as
# admin_roles. projectRoleAssertion=true → roles are asserted into the claims at auth;
# projectRoleCheck=false → login does not require a role grant.
PLATFORM_PROJECT_ID="$(find_project_id "${PLATFORM_PROJECT_NAME}")"
if [ -n "${PLATFORM_PROJECT_ID}" ]; then
  echo "Project '${PLATFORM_PROJECT_NAME}' already exists (${PLATFORM_PROJECT_ID})."
else
  echo "Creating project '${PLATFORM_PROJECT_NAME}' ..."
  PLATFORM_PROJECT_RESP="$(api POST /management/v1/projects "{\"name\":\"${PLATFORM_PROJECT_NAME}\",\"projectRoleAssertion\":true,\"projectRoleCheck\":false}")"
  PLATFORM_PROJECT_ID="$(echo "${PLATFORM_PROJECT_RESP}" | jq -r '.id // empty')"
  if [ -z "${PLATFORM_PROJECT_ID}" ]; then
    echo "ERROR creating platform-service project: ${PLATFORM_PROJECT_RESP}" >&2
    exit 1
  fi
  echo "  → platform-service project id: ${PLATFORM_PROJECT_ID}"
fi

# Project roles (idempotent — a re-run returns AlreadyExists, tolerated here).
echo "Ensuring project role '${PLATFORM_ADMIN_ROLE}' ..."
ROLE_RESP="$(api POST "/management/v1/projects/${PLATFORM_PROJECT_ID}/roles" \
  "{\"roleKey\":\"${PLATFORM_ADMIN_ROLE}\",\"displayName\":\"Platform Admin\",\"group\":\"platform\"}")"
echo "  → role: ${ROLE_RESP}"

# Counterpart to the admin role: CLASSIFIES a caller as a machine principal
# (service_account_roles in platform-service.toml, PS >= 1.6.2) and authorizes nothing — the
# authority comes solely from the identity's org memberships. Suppresses userInfo enrichment,
# personal orgs and, above all, domain auto-join.
echo "Ensuring project role '${PLATFORM_SERVICE_ACCOUNT_ROLE}' ..."
SVC_ROLE_RESP="$(api POST "/management/v1/projects/${PLATFORM_PROJECT_ID}/roles" \
  "{\"roleKey\":\"${PLATFORM_SERVICE_ACCOUNT_ROLE}\",\"displayName\":\"Platform Service Account\",\"group\":\"platform\"}")"
echo "  → role: ${SVC_ROLE_RESP}"

# ── [api] keys in the local platform-service.toml ────────────────────────────
# The REAL platform-service.toml is git-ignored (only the .example is versioned) and lives in
# the WORKING TREE, not in a volume — so a "freshly rebuilt" Compose setup leaves it untouched,
# and a change to the template never reaches an existing installation on its own. That is how a
# whole team can end up without `service_account_roles`, whose absence makes the PS take the
# human path for a machine token and refuse it with a bare 403.
#
# This seed already writes into the file (allowed_client_ids / allowed_audiences), so it also
# keeps the [api] keys that belong to the roles it just created in sync. Template changes to
# these values are thereby self-healing instead of silently inert.
#
# usage: ensure_api_setting KEY VALUE
ensure_api_setting() {
  _key="$1"
  _val="$2"
  _line="${_key} = ${_val}"
  if [ ! -f "${PLATFORM_TOML}" ]; then
    echo "  ⚠ ${PLATFORM_TOML} not mounted — add '${_line}' to the [api] section by hand."
    return 0
  fi
  _current="$(grep -m1 "^[[:space:]]*${_key}[[:space:]]*=" "${PLATFORM_TOML}" || true)"
  if [ "${_current}" = "${_line}" ]; then
    echo "  → ${_line} already set"
    return 0
  fi
  if [ -n "${_current}" ]; then
    _toml="$(sed "s|^[[:space:]]*${_key}[[:space:]]*=.*$|${_line}|" "${PLATFORM_TOML}")"
    echo "  → corrected: '${_current}' → '${_line}'"
  elif grep -q '^\[api\]$' "${PLATFORM_TOML}"; then
    # Straight after the [api] header — these keys belong to that table, and appending at EOF
    # would land in whatever section comes last and be silently inert.
    _toml="$(sed "s|^\[api\]$|[api]\n${_line}|" "${PLATFORM_TOML}")"
    echo "  → added '${_line}' to [api]"
  else
    echo "  ⚠ no [api] section in ${PLATFORM_TOML} — add '${_line}' by hand." >&2
    return 0
  fi
  printf '%s\n' "${_toml}" > "${PLATFORM_TOML}"
  echo "  ⚠ restart the 'platform' container so it reloads the change:"
  echo "      docker compose restart platform"
}

echo "Ensuring [api] keys in ${PLATFORM_TOML} ..."
ensure_api_setting service_account_roles "[ \"${PLATFORM_SERVICE_ACCOUNT_ROLE}\" ]"
ensure_api_setting admin_roles "[ \"${PLATFORM_ADMIN_ROLE}\" ]"
# `false` (the PS default) also stops the userInfo-FREE service-account path — the PS refuses
# creation with 403 and 'Unknown user with subject id', though it never uses userInfo there
# (platform-service#206).
ensure_api_setting create_users_by_userinfo "true"

# Write both audiences to /env.local (multi-aud = [myapp, platform-service]).
write_env OIDC_PLATFORM_AUDIENCE "${PLATFORM_PROJECT_ID}"
write_env OIDC_APP_AUDIENCE "${PROJECT_ID}"

# ── 2) OIDC application (find-or-create, Application API v2) ──────────────────
CLIENT_ID="$(find_app_client_id "${PROJECT_ID}" "${APP_NAME}")"
if [ -n "${CLIENT_ID}" ]; then
  echo "Application '${APP_NAME}' already exists (client id ${CLIENT_ID})."
else
  echo "Creating application '${APP_NAME}' ..."
  APP_RESP="$(api POST "/zitadel.application.v2.ApplicationService/CreateApplication" "$(cat <<JSON
{
  "projectId": "${PROJECT_ID}",
  "name": "${APP_NAME}",
  "oidcConfiguration": {
    "redirectUris": ["${REDIRECT_URI}"],
    "postLogoutRedirectUris": ["${POST_LOGOUT_URI}"],
    "responseTypes": ["OIDC_RESPONSE_TYPE_CODE"],
    "grantTypes": ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"],
    "appType": "OIDC_APP_TYPE_WEB",
    "authMethodType": "OIDC_AUTH_METHOD_TYPE_NONE",
    "version": "OIDC_VERSION_1_0",
    "developmentMode": true,
    "accessTokenType": "OIDC_TOKEN_TYPE_JWT"
  }
}
JSON
)")"
  CLIENT_ID="$(echo "${APP_RESP}" | jq -r '.oidcConfiguration.clientId // empty')"
  if [ -z "${CLIENT_ID}" ]; then
    echo "ERROR creating application: ${APP_RESP}" >&2
    exit 1
  fi
  echo "  → client id: ${CLIENT_ID}"
  echo "  → auth method: PKCE (public client, no client secret)"
fi

write_env OIDC_CLIENT_ID "${CLIENT_ID}"

# Wire the app client id + the platform audience into the PS allow-lists (else 403).
if [ -f "${PLATFORM_TOML}" ]; then
  toml_add_to_array allowed_client_ids "${CLIENT_ID}" "app end-user"
  # ZITADEL tokens always carry an `aud`; if allowed_audiences is empty the PS expects a
  # token WITHOUT aud ⇒ 403 InvalidAudience. Value = the platform-service project id.
  toml_add_to_array allowed_audiences "${PLATFORM_PROJECT_ID}" "platform-service audience"
else
  echo "  ⚠ ${PLATFORM_TOML} not mounted — add client id ${CLIENT_ID} and audience"
  echo "    ${PLATFORM_PROJECT_ID} to docker/platform/platform-service.toml manually."
fi

# ── 3) Human dev user — a PLAIN end-user, NO platform/admin grant ────────────
# See the header: authorized by org membership (Owner via createOrganization), not by a
# platform/admin grant. Add more plain users here (ensure_human_user ...) to exercise
# different app roles — they get their role by being invited into an org, never a grant.
ensure_human_user "${DEV_USER_NAME}" "Dev" "User" "${DEV_USER_EMAIL}"

# Let the dev user found an org (→ Owner) at first login: put its email in the app's
# server-side founder allowlist. This is the correct substitute for a platform/admin grant.
# Ensured, not overwritten: the seed guarantees the dev user is on the list, but the list itself
# belongs to the developer — an address added by hand must survive the next `up`.
if [ -n "${ORG_CREATION_ALLOWLIST_ENV}" ]; then
  ensure_env_list_contains "${ORG_CREATION_ALLOWLIST_ENV}" "${DEV_USER_EMAIL}"
  echo "  → '${DEV_USER_NAME}' can create an org (→ Owner) at first login via createOrganization."
  echo "    (Your app must read ${ORG_CREATION_ALLOWLIST_ENV} in its org-creation guard.)"
fi

# ── 3b) EMERGENCY ESCAPE HATCH — grant the human dev user platform/admin ─────
# ⚠ LAST RESORT, NOT FOR EVERYDAY USE. A human platform/admin is a global PS admin
# bypass (see the header). It IS supported and occasionally the only way to unblock an
# extreme situation — e.g. the org-creation path itself is broken and you must reach an
# admin endpoint to fix it. Outside such emergencies, leave this commented out: the
# default path above (Owner via createOrganization) is how humans should be authorized.
# To use it, uncomment this block.
# DEV_USER_ID="$(find_user_id "${DEV_USER_NAME}")"
# EXISTING_GRANT_ID="$(api POST "/management/v1/users/grants/_search" \
#   "{\"queries\":[{\"userIdQuery\":{\"userId\":\"${DEV_USER_ID}\"}},{\"projectIdQuery\":{\"projectId\":\"${PLATFORM_PROJECT_ID}\"}}]}" \
#   | jq -r '.result[0].id // empty')"
# if [ -z "${EXISTING_GRANT_ID}" ]; then
#   echo "⚠ EMERGENCY: granting human '${DEV_USER_NAME}' ${PLATFORM_ADMIN_ROLE} (last resort) ..."
#   api POST "/management/v1/users/${DEV_USER_ID}/grants" \
#     "{\"projectId\":\"${PLATFORM_PROJECT_ID}\",\"roleKeys\":[\"${PLATFORM_ADMIN_ROLE}\"]}"
# fi

# ── 4) Dedicated service account + JSON key (find-or-create) ─────────────────
# Machine user whose JSON key is the PS service identity (B2) for genuine no-user work.
#
# ── Does /env.local hold a REAL key under this name? ────────────────────────
# Mere presence of the line is not enough: the .env template ships PLATFORM_SVC_KEY_JSON as a
# fully formed placeholder ({"keyId":"...", …}) that passes any naive grep. Parse the value —
# a placeholder keyId ("..." or empty) counts as ABSENT.
# usage: has_service_key ENV_KEY
has_service_key() {
  [ -f "/env.local" ] || return 1
  _val="$(grep -m1 "^$1=" /env.local | cut -d= -f2- || true)"
  [ -n "${_val}" ] || return 1
  _kid="$(printf '%s' "${_val}" | jq -r '.keyId // empty' 2>/dev/null || true)"
  case "${_kid}" in
    '' | '...') return 1 ;;
    *) return 0 ;;
  esac
}

# ── Generate a JSON key and write it to /env.local ──────────────────────────
# usage: mint_service_key USER_ID NAME ENV_KEY
mint_service_key() {
  _uid="$1"; _uname="$2"; _envk="$3"
  echo "Generating JSON key for '${_uname}' ..."
  _key_resp="$(api POST "/management/v1/users/${_uid}/keys" "{\"type\":\"KEY_TYPE_JSON\"}")"
  # keyDetails is the base64-encoded JSON key in the format
  #   {"type":"serviceaccount","keyId":...,"key":...,"userId":...}
  # — exactly the shape PLATFORM_SVC_KEY_JSON expects.
  _key_b64="$(echo "${_key_resp}" | jq -r '.keyDetails // empty')"
  if [ -z "${_key_b64}" ]; then
    echo "ERROR generating JSON key for '${_uname}': ${_key_resp}" >&2
    exit 1
  fi
  # base64 → JSON, then compact to a single line (\n inside the RSA key stay literal \n
  # so the value fits on one .env line).
  _key_json="$(echo "${_key_b64}" | base64 -d | jq -c '.')"
  if [ -z "${_key_json}" ]; then
    echo "ERROR decoding JSON key for '${_uname}'." >&2
    exit 1
  fi
  write_env_literal "${_envk}" "${_key_json}"
  echo "  → JSON key written to /env.local (${_envk})."
}

# usage: ensure_service_account USERNAME DISPLAY DESCRIPTION ENV_KEY
#        sets SVC_ACCOUNT_ID to the found-or-created user id.
ensure_service_account() {
  _name="$1"; _display="$2"; _desc="$3"; _env_key="$4"
  SVC_ACCOUNT_ID="$(find_user_id "${_name}")"
  if [ -n "${SVC_ACCOUNT_ID}" ]; then
    echo "Service account '${_name}' already exists (${SVC_ACCOUNT_ID})."
    # ZITADEL emits the private half of a PARTICULAR key once - but it issues ADDITIONAL keys
    # for an existing machine user on request. So a missing key in /env.local is recoverable,
    # and used to be manual work ("delete the account in ZITADEL and re-run"). It bites on the
    # most ordinary starting point there is: a compose 'down' keeps the ZITADEL volumes, so the
    # account outlives an env-file that does not.
    #
    # The superseded key is deliberately left valid rather than revoked, so a second env-file
    # against the same ZITADEL instance (an E2E stack) is not locked out by a heal-run.
    if has_service_key "${_env_key}"; then
      echo "  -> ${_env_key} already in .env.local - no new key needed."
    else
      echo "  -> ${_env_key} missing from .env.local - issuing an ADDITIONAL key."
      mint_service_key "${SVC_ACCOUNT_ID}" "${_name}" "${_env_key}"
    fi
    return 0
  fi

  echo "Creating service account '${_name}' ..."
  _resp="$(api POST /management/v1/users/machine "$(cat <<JSON
{
  "userName": "${_name}",
  "name": "${_display}",
  "description": "${_desc}",
  "accessTokenType": "ACCESS_TOKEN_TYPE_JWT"
}
JSON
)")"
  SVC_ACCOUNT_ID="$(echo "${_resp}" | jq -r '.userId // empty')"
  if [ -z "${SVC_ACCOUNT_ID}" ]; then
    echo "ERROR creating service account '${_name}': ${_resp}" >&2
    exit 1
  fi
  echo "  -> service account id: ${SVC_ACCOUNT_ID}"
  mint_service_key "${SVC_ACCOUNT_ID}" "${_name}" "${_env_key}"
}

# ZITADEL reads the role from the token claim urn:zitadel:iam:org:project:{id}:roles
# (admin_roles / service_account_roles in platform-service.toml). Without the grant the PS falls
# back to the USER path and tries to create the machine user via userInfo - which ends in 403.
#
# Idempotent AND corrective: ZITADEL keeps exactly ONE grant per (user, project), so an existing
# grant is PUT to the wanted roleKeys. That is what demotes an identity created under the old
# single-identity model from platform/admin to platform/service-account - without it, an existing
# installation would silently stay admin-capable.
#
# usage: ensure_project_role_grant USER_ID USERNAME ROLE_KEY
ensure_project_role_grant() {
  _user_id="$1"; _user_name="$2"; _role="$3"
  _grant="$(api POST "/management/v1/users/grants/_search" \
    "{\"queries\":[{\"userIdQuery\":{\"userId\":\"${_user_id}\"}},{\"projectIdQuery\":{\"projectId\":\"${PLATFORM_PROJECT_ID}\"}}]}")"
  _grant_id="$(echo "${_grant}" | jq -r '.result[0].id // empty')"
  _grant_roles="$(echo "${_grant}" | jq -r '.result[0].roleKeys // [] | join(",")')"

  if [ -z "${_grant_id}" ]; then
    echo "Granting '${_user_name}' the role '${_role}' in the platform-service project ..."
    _resp="$(api POST "/management/v1/users/${_user_id}/grants" \
      "{\"projectId\":\"${PLATFORM_PROJECT_ID}\",\"roleKeys\":[\"${_role}\"]}")"
    echo "  -> grant created: ${_resp}"
  elif [ "${_grant_roles}" = "${_role}" ]; then
    echo "'${_user_name}' already carries exactly '${_role}' (${_grant_id})."
  else
    echo "Correcting grant of '${_user_name}': '${_grant_roles}' -> '${_role}' ..."
    _resp="$(api PUT "/management/v1/users/${_user_id}/grants/${_grant_id}" \
      "{\"roleKeys\":[\"${_role}\"]}")"
    echo "  -> grant updated: ${_resp}"
  fi
}

# The LEAST-PRIVILEGE identity the app and worker use. platform/service-account CLASSIFIES it as
# a machine and authorizes nothing; its whole authority is the per-organization role each tenant
# grants it (typically 'service': read-only, secret read).
ensure_service_account "${SVC_USER_NAME}" "${SVC_USER_DISPLAY}" \
  "Least-privilege service identity for tenant-scoped reads" \
  "PLATFORM_SVC_KEY_JSON"
SVC_USER_ID="${SVC_ACCOUNT_ID}"
ensure_project_role_grant "${SVC_USER_ID}" "${SVC_USER_NAME}" "${PLATFORM_SERVICE_ACCOUNT_ROLE}"

# The ADMIN identity - ops scripts only. On deployed stages keep PLATFORM_ADMIN_KEY_JSON out of the app and worker
# environment; a runtime that can reach it has instance-wide access to every tenant's secrets.
ensure_service_account "${ADMIN_SVC_USER_NAME}" "${ADMIN_SVC_USER_DISPLAY}" \
  "Admin identity for out-of-band ops scripts" \
  "PLATFORM_ADMIN_KEY_JSON"
ADMIN_SVC_USER_ID="${SVC_ACCOUNT_ID}"
ensure_project_role_grant "${ADMIN_SVC_USER_ID}" "${ADMIN_SVC_USER_NAME}" "${PLATFORM_ADMIN_ROLE}"

# The service token's client_id is the machine userName — add it to allowed_client_ids
# (else 403 InvalidClientId). Idempotent.
if [ -f "${PLATFORM_TOML}" ]; then
  toml_add_to_array allowed_client_ids "${SVC_USER_NAME}" "service identity"
  toml_add_to_array allowed_client_ids "${ADMIN_SVC_USER_NAME}" "admin identity"
else
  echo "  ⚠ ${PLATFORM_TOML} not mounted - add ${SVC_USER_NAME} and ${ADMIN_SVC_USER_NAME} to allowed_client_ids manually."
fi

echo ""
echo "✅ ZITADEL seeding complete:"
echo "   Project:       ${PROJECT_NAME} (${PROJECT_ID})            → OIDC_APP_AUDIENCE"
echo "   Project:       ${PLATFORM_PROJECT_NAME} (${PLATFORM_PROJECT_ID})   → OIDC_PLATFORM_AUDIENCE"
echo "   Roles:         ${PLATFORM_ADMIN_ROLE}, ${PLATFORM_SERVICE_ACCOUNT_ROLE} (in the platform-service project)"
echo "   Application:   ${APP_NAME} (client id ${CLIENT_ID})"
echo "   Human user:    ${DEV_USER_NAME} / ${USER_PASSWORD} (PLAIN — Owner via createOrganization, NOT platform/admin)"
echo "   Service acct:  ${SVC_USER_NAME} (${SVC_USER_ID})       → PLATFORM_SVC_KEY_JSON (+ ${PLATFORM_SERVICE_ACCOUNT_ROLE})"
echo "   Admin acct:    ${ADMIN_SVC_USER_NAME} (${ADMIN_SVC_USER_ID}) → PLATFORM_ADMIN_KEY_JSON (+ ${PLATFORM_ADMIN_ROLE})"
echo ""
echo "   → token aud = [${PROJECT_NAME}, ${PLATFORM_PROJECT_NAME}] (multi-aud)"
echo "   → OIDC_CLIENT_ID / _PLATFORM_AUDIENCE / _APP_AUDIENCE written to .env.local"
echo "   → PLATFORM_SVC_KEY_JSON + PLATFORM_ADMIN_KEY_JSON (service account JSON keys) written to .env.local"
echo "   → client id + audience written into platform-service.toml"
echo "   → if 'platform' was already running: docker compose restart platform"
