# Enable self-registration (org login policy)

PS **invitations** need the invited user to complete the IdP **registration** step on accept;
ZITADEL gates that behind the org **login policy** flag `allowRegister` (ZITADEL [#11138](https://github.com/zitadel/zitadel/issues/11138)). It is an **org-level**
setting (`/management/v1/policies/login`, **ORG_OWNER** — *not* the instance default at
`/admin/v1/policies/login`, which would need IAM-admin), so flipping it affects **every** app
whose login resolves to that org. **Warn the user before flipping.**

The org may currently **inherit the instance default** (`policy.isDefault: true` → no custom
policy yet). Enabling then **creates** an org custom policy (`POST`) seeded from the effective
settings; if a custom policy already exists, **update** it (`PUT`). Either way, change **only**
`allowRegister` and pass every other field back verbatim — otherwise a created policy silently
drops to zero-value lifetimes/flags. Read first so it's **idempotent** (already-true → no-op).

## MCP path (preferred)

The forked ZITADEL MCP adds two org-scoped tools (Management API only, ORG_OWNER — consistent
with the server's least-privilege stance):

- `zitadel_get_login_policy` — report `allowRegister` + whether it's inherited or custom.
- `zitadel_set_self_registration` — `{ enabled = true }`; reads, no-ops if already set, else
  `POST` (if inheriting default) or `PUT` the policy with `allowRegister` flipped, preserving
  all other fields. The MCP runs it as its own standing `svc-zitadel-mcp` identity (Org Owner;
  see the skill's *The ZITADEL MCP*) — never as an app's runtime service identity, which holds only
  `platform/service-account`.

> [!IMPORTANT]
> `zitadel_set_self_registration` is **opt-in**: it is registered only when
> `ZITADEL_ENABLE_LOGIN_POLICY_WRITE=true` is set in `~/.secrets/zitadel/.env` (see
> the plugin's `CONNECTORS.md`). If the tool is missing from the `zitadel` server's
> tool list, that flag is why — the write is gated because it opens the org to public signup and
> leaves no object behind to audit. `zitadel_get_login_policy` is always registered, so use it to
> confirm the current state either way, and fall back to the Management API recipe below when the
> flag cannot be set.

## Management API + PAT (no MCP)

Same GET-then-POST/PUT, scriptable for CI:

```bash
# Inputs: ZITADEL_API (issuer base), ZITADEL_PAT (provisioner token), ORG_ID
# 1) read the org's *effective* policy (returned even while inheriting the instance default)
POLICY=$(curl -s "$ZITADEL_API/management/v1/policies/login" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID")
echo "$POLICY" | jq '{allowRegister: .policy.allowRegister, isDefault: .policy.isDefault}'
# 2) already enabled? stop — this is the idempotent no-op. Else flip allowRegister, preserving
#    every other field; drop read-only/separately-managed fields the add/update body rejects.
BODY=$(echo "$POLICY" | jq '.policy | .allowRegister = true
  | del(.isDefault, .details, .secondFactors, .multiFactors, .idps)')
# 3) POST creates the org custom policy when it was inheriting the default; PUT updates an existing one
METHOD=$(echo "$POLICY" | jq -r 'if .policy.isDefault then "POST" else "PUT" end')
curl -s -X "$METHOD" "$ZITADEL_API/management/v1/policies/login" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID" \
  -H "Content-Type: application/json" -d "$BODY"
```

Console equivalent (one-off): **Organization → Settings → Login Behavior and Security → "User
Registration allowed"** (the checkbox in the *Login Form* section). Do not confuse it with
"Organization Registration allowed" directly below it: that one lets anyone create a whole
organization and belongs **off** ([`instance-hardening.md`](instance-hardening.md)). Endpoints verified against the
ZITADEL Management API (June 2026): `GET /management/v1/policies/login` returns
`{ policy: { allowRegister, isDefault, … } }`; `POST` is `AddCustomLoginPolicy`, `PUT` is
`UpdateCustomLoginPolicy` (both take the full policy body). `secondFactors`/`multiFactors`/`idps`
are managed by separate endpoints and must be omitted from this body.

## Confirm it took (manual verification)

The API/MCP read-back (`get_login_policy` → `allowRegister: ENABLED`, source **custom org policy**)
is authoritative, but to eyeball it in the UI:

- **Console — the org policy is now custom & on.** With the org switcher set to the *target* org,
  go to **Settings → Login Behavior and Security**; in the *Login Form* section, **"User
  Registration allowed"** is checked. A **"Reset to Instance default"** button appears for the
  section — it shows up *only* once the org has its own custom policy, so its presence confirms the
  `POST` created one (an org still inheriting the default shows no reset button). Watch the org
  switcher: the instance-default page will still read "off" and mislead you if you're in the wrong
  scope.
- **Instance contrast (optional).** Instance → **Settings → Login Behavior and Security** still
  shows registration **off** — proof the change is org-scoped, not instance-wide.
- **Login screen (end-user-visible).** The org's hosted login page now shows a **"Register"** link
  under the login form.
- **End to end.** Run a PS invitation through **accept**: the IdP **registration** step now
  completes instead of dead-ending at the login screen — the whole reason for the flag.
