# ZITADEL — Platform Service integration worked example

Concrete ZITADEL instantiation of the IdP-agnostic model in [`../SKILL.md`](../../SKILL.md).
ZITADEL is **role-native**, so the Platform Service is configured with `admin_roles` (not
`admin_scopes`): `platform/admin` is a ZITADEL **project role**, surfaced in the nested
`urn:zitadel:iam:org:project:{id}:roles` claim, which the PS reads in **build ≥ 1.5.9**
(platform-service MR !354). This file holds the full chain **and** the integration's
Console/Management-API steps; operating the instance itself is in the `zitadel-knowledge` skill
(`sovereign-deploy` plugin). The scaffold skill's Phase 3 is the IdP-agnostic skeleton that
points here.

## The full chain (three separate places — easy to under-specify)

1. **Resource-server registration (PS-deployment side, often missing).** Just a ZITADEL
   **project** defining the **`platform/admin` and `platform/service-account` roles** — nothing
   more. The PS validates tokens
   **locally against the issuer's JWKS** (it does not introspect and does not authenticate to
   ZITADEL), so it has **no client_id of its own and needs no API application**; the project
   id is the only handle the rest of the chain references. (The project-aud scope puts the
   **project id** into the token's `aud` — which the instance must allow-list, see step 4/5;
   still no app needed.)
   On a fresh org this project does **not** exist yet — and **creating it is a provisioning-time
   action owned by the PS deployment, not by app onboarding** (done once when the shared service
   is deployed to the instance, *before* the first consumer is onboarded — see *Creating the
   Platform Service project* below for the recipe). Onboarding (this file) only assumes the
   project already exists.
   This ownership split is the gap behind most "there's no Platform Service project" confusion.
   The role **Keys** must be **`platform/admin`** and **`platform/service-account`** — exact,
   case-sensitive — each the same string in three places: the project role, the resource
   server's `admin_roles` / `service_account_roles`, and the role you grant the matching service
   identity (step 3). The **Project ID** it returns is `PROJECT_ID` everywhere
   downstream.
2. **Service identity.** M2M is a **Service User** (Users → Service Users), **not** a project
   Application. Create the machine user; add a **JSON key** for private key JWT
   (`urn:ietf:params:oauth:grant-type:jwt-bearer`).
3. **Grant** each service identity its one project role: `platform/service-account` to the
   runtime identity (`svc-{app}-service`), `platform/admin` to the ops-script identity
   (`svc-{app}-admin`) — never both on one identity (knowledge base § *B2*).
4. **Make the role reach the token** — the fiddly ZITADEL-specific part; service-user JWTs are
   notoriously thorny here (see ZITADEL issue #8107). Request **two scopes together** (both
   verified required by isolation testing):
   1. `urn:zitadel:iam:org:project:id:{projectId}:aud` — puts the project in the token's
      **audience**. ZITADEL asserts a project's roles **only when that project is in `aud`**,
      so this is required *for the roles*, not just for audience enforcement (drop it and the
      roles claim is empty). The `:aud` scope adds the project **regardless of any role grant**
      on it (verified e2e) — so a token can carry **several** project auds (`aud = [a, b]`,
      multi-audience, ADR-pattern). **Without** any `:aud` scope the default `aud` is the
      **principal's own identity** (`client_id` / service-user name), **not** a project.
   2. `urn:zitadel:iam:org:projects:roles` — requests roles (project-agnostic, plural
      `projects`). **There is no `:id:{projectId}:roles` scope** — the id-specific form exists
      only for `:aud`; a `…:id:{id}:roles` string is silently ignored (empty roles).

   ZITADEL then emits `urn:zitadel:iam:org:project:{id}:roles` as an object
   `{ "platform/admin": { "<orgId>": "<domain>" } }`, which the PS reads via its nested-claim
   support. The project's **"Return user roles during authentication"** setting is **not**
   required when the scopes are explicit (verified: roles still appear with it off) — leave it
   as-is.
5. **Allow-list** at the instance (deployment config, **not** IdP config): both
   - the service identity's `client_id` in `allowed_client_ids` — for a ZITADEL machine user
     the token's `client_id`/`azp` is its **User Name** (e.g. `svc-{app}`), **not** the numeric
     user id the Management API returns (decode a minted token to confirm); **and**
   - the **project id** in `allowed_audiences` — **mandatory**: step 4's `:aud` scope makes the
     token carry the project id as `aud`, and the PS validates `aud` unconditionally (empty
     `allowed_audiences` means "expect *no* `aud`" → `InvalidAudience`). This is the #1
     surprise; an empty `allowed_audiences` is **not** "skip aud".

---

## Console orientation (where things live)

The actions happen in the **instance Console** of the app's ZITADEL instance (same host as
`ZITADEL_API`); how to get there from the Customer Portal, and where `ORG_ID` is, is in the
`zitadel-knowledge` skill's *Where things live*. The id specific to this integration is
**`PROJECT_ID`**, from **Projects → the Platform Service project**.

### Finding the project id and client_id in the Console

Two different ids, easy to mix up — read them from the right place:

- **`PROJECT_ID`** (= the token **audience** the PS allow-lists, and the consumer's
  `OIDC_PLATFORM_AUDIENCE`): **top-nav Projects** lists the org's projects (e.g. `ZITADEL`,
  your app `curaibo`, and **`platform-service`**). Open the one named **`platform-service`**
  (the project that defines the `platform/admin` role and *represents the Platform Service*) —
  its **Project ID** (also called *Resource Id*) is shown in the project detail / page header.
  ⚠️ **Not** your app's own project (e.g. `curaibo`), **not** a GitLab project. For the
  accelerator instance this id is `378132272475277544`.
- **`client_id` to allow-list** depends on the plane:
  - **B1 (end-user OIDC client):** open your **app's** project → **Applications** → the web
    app (the OIDC/PKCE client used for login) → **Client ID** (a numeric resource id). This is
    the id whose tokens your users present to the PS.
  - **B2 (service identity):** the machine user's **User Name** (`svc-{app}`), **not** the
    numeric user id the Management API returns — confirm by decoding a minted token's
    `client_id`/`azp` (see chain step 5).

> The PS needs **no** application/client of its own — the `platform-service` project *is* the
> registration (JWKS-validated). You only ever read its **Project ID**, never create an app in it.

---

## End-user OIDC client (Plane A) — token type & claims

The login client (the public PKCE app users sign in through) feeds the PS the user's **own**
access token (Plane B1). Three ZITADEL-specific traps bite an otherwise-correct setup — the first
two `403` the PS; the third leaves the **app's own** session without an email/name:

1. **Access Token Type must be JWT, not Bearer (opaque).** A ZITADEL Application defaults to
   *Bearer Token* (opaque, introspection-only). The PS validates **stateless against JWKS** and
   expects a **JWT**; an opaque token fails to decode — `Invalid token` with a base64 error like
   `Base64(InvalidByte(…, 46))` (the `.` of a non-JWT reaching the base64 decoder). Fix: the app's
   **Token Settings → Auth Token Type → JWT**, then re-login (the stored token is reissued in the
   new format). Same setting as the service user (`accessTokenType: ACCESS_TOKEN_TYPE_JWT`), but on
   the **login app**, not the machine user.

2. **ZITADEL access tokens carry NO `scope` claim.** A decoded ZITADEL user access token holds only
   `aud`, `client_id`/`azp`, `iss`, `sub`, `exp/iat/nbf`, `jti` — **no `scope`** (confirmed at
   source level: ZITADEL's `createJWT` never serializes scope; the
   [claims matrix](https://zitadel.com/docs/apis/openidoauth/claims) shows no `scope` row for
   access tokens). The `openid` scope you requested *is* authorized — ZITADEL just doesn't put it
   in the JWT. This bites a Cognito-shaped PS in **two** places, both keyed on "see `openid` as a
   claim in the access token":
   - **Authz gate** — `user_scopes` default `["openid"]` never matches → every roleless end-user
     `403`s with `NoValidScopeOrRole { token_scopes: [], token_roles: [] }`.
   - **userInfo enrichment** — the PS skips the userInfo call when it can't see `openid` → the user
     is left **anonymous** (sub only, no name/email).

   **No reserved scope or token/project toggle adds a `scope` claim** (those only emit `aud`/roles).
   The *only* way to inject one is a [Complement-Token Action](https://zitadel.com/docs/apis/actions/complement-token)
   (`setClaim('scope', …)`) — a discouraged claim-shaping hack. The correct fix is **PS-side and
   IdP-aware**: when `aud` **is** enforced (ZITADEL), a token that passes signature + issuer + `aud`
   + allow-listed `client_id` *is* an authenticated user — accept it on the user plane **without** a
   scope/role; and attempt userInfo whenever an endpoint is configured. (Distinct from the **admin**
   plane, where a granted `platform/admin` role *does* reach the token — see the chain above.)

   **Corollary for the machine plane: `openid` is inert there.** On a `jwt-bearer` or
   client-credentials mint, the `openid` scope decides only whether the token *response* carries an
   `id_token`; it never reaches the access token. Measured against a service identity holding
   `platform/service-account`: requesting `openid …:aud …:roles` and requesting `…:aud …:roles`
   produced access tokens that were claim-for-claim identical — same claim names, same `aud`, same
   nested roles claim — and differed only in `id_token` present vs absent. A machine consumer that
   discards `id_token` (they all do here) can drop `openid` with no effect on what the PS
   authenticates on. **Do not carry that over to the human login path**, where `openid` *is*
   required: it is what makes the authorization-code request an OIDC one and mints the ID token the
   session layer consumes.

   **Corollary for operations: the enforced `aud` is the *entire* user-plane gate.** Since no
   ZITADEL token can ever satisfy `user_scopes`/`user_roles`, those two settings are dead config on
   a ZITADEL deployment — for machine and human callers alike. Removing `allowed_audiences`
   therefore does not loosen the gate, it *is* the gate: every user-plane call starts failing at
   once. Treat `PLATFORM__OAUTH2__ALLOWED_AUDIENCES` as load-bearing and say so where it is set,
   or someone will eventually tidy it away believing `user_scopes` still backs it up.

3. **ZITADEL puts profile/email in the userInfo response, NOT the ID token — by default.** A
   ZITADEL Application defaults to **not** asserting userInfo claims into the ID token, so an app
   that reads `email`/`name`/etc. straight off the decoded `id_token` (rather than calling the
   `/oidc/v1/userinfo` endpoint) sees them **absent** even with `openid profile email` authorized —
   the claims *were* granted, ZITADEL just serves them only from userInfo. This is distinct from the
   PS's own enrichment (trap 2, which *does* call userInfo): it hits the **app's** session/login
   layer (e.g. a NextAuth `jwt`/`session` callback, or an invite-guard that keys on the ID-token
   email). Fix: enable **ID Token Userinfo Assertion** on the app — Console **Token Settings → User
   Info inside ID Token**, or on the OIDC app config `"idTokenUserinfoAssertion": true`
   (`zitadel_create_oidc_app` / seed JSON, sibling of `accessTokenType`). Then re-login so a fresh
   ID token is minted. (If the app instead resolves identity via a userInfo call — or defers all
   profile to the PS — you don't need this; it's only for consumers that trust the ID token
   directly.)

**Pick the application type by where the client runs.** The Console's *New Application* wizard
offers Web, Native, User Agent, API and SAML; the first three are the OIDC login clients, and the
type decides which redirects ZITADEL accepts. "PKCE" is not a type: the Console shows it as a
green banner for the authentication method *None* (a public client without a secret), which all
three login types can use, so a Native app with PKCE and a Web app with PKCE look alike at first
glance. The type is under the app's name and in *OIDC Settings → Application Type*.

| Type | Runs where | Client secret | Redirects allowed without Development Mode |
| --- | --- | --- | --- |
| **Web** | on a server you control (Next.js, .NET, Java, PHP) | optional: secret, private key JWT, or none (PKCE) | `https` only |
| **User Agent** | in the browser (single-page app) | none (PKCE) | `https` only |
| **Native** | on the user's device (desktop app, CLI, mobile, smart device) | none (PKCE) | custom schemes (`com.example.app:/callback`) and loopback `http://127.0.0.1:<any port>/…` |

API apps are for resource servers that introspect tokens and never sign anyone in; SAML apps are
the SAML counterpart of Web. A client that cannot keep a secret on the user's machine (the PRISM
desktop app) is Native, never Web without a secret: a public Web client is still treated as
server-side, so its loopback redirect would need Development Mode and an exact port.

**Native (desktop, CLI) login clients need no Development Mode for a loopback redirect.** A
native app (`OIDC_APP_TYPE_NATIVE`, PKCE, no secret) registered with
`http://127.0.0.1:<port>/<path>` accepts that redirect on **any** loopback port, as RFC 8252 §7.3
requires, so a client that falls back to another port when its usual one is taken still signs in.
The path must match exactly. Keep Development Mode off: it loosens redirect checking for the app
altogether.

**When Development Mode is needed:** for a redirect (or post-logout redirect) URI that ZITADEL's
compliance check refuses for the app type, which in practice means plain `http` on a **web** or
**user-agent** app: a local web app at `http://localhost:3000/api/auth/callback`, or a preview
behind a host without TLS. Web apps must otherwise use `https`. A native app needs it only for an
`http` redirect to a host that is not loopback; a custom scheme (`com.example.app:/callback`) and
loopback `http` pass without it. Switch it on only on a dev-only app, never on the app a stage's
users sign in through; the Console marks a URI that needs it as not compliant before saving.

| App type | Redirect URI | Development Mode |
| --- | --- | --- |
| Native (desktop app, CLI) | `http://127.0.0.1:7331/account/callback`, also answered on another port | not needed (verified, see above) |
| Native | `com.example.prism:/oauth/callback` (custom scheme, mobile or desktop) | not needed |
| Native | `http://devbox.local:7331/callback` (`http`, not loopback) | needed: avoid, use loopback |
| Web (Next.js, server-side) | `https://preview.app.example.com/api/auth/callback/zitadel` | not needed |
| Web | `http://localhost:3000/api/auth/callback/zitadel` (local `next dev`) | needed: a separate dev-only app |
| User agent (SPA) | `http://localhost:5173/callback` (local Vite) | needed: a separate dev-only app |
| Web | `http://preview.internal.example.com/…` (stage without TLS) | needed: give the stage TLS instead |

Only the first row was probed against `accelerator-gagb8n`; the others follow ZITADEL's
compliance rules for the app types; probe a row before relying on it. Checked against `accelerator-gagb8n` (2026-11-13) without signing in: an
`/oauth/v2/authorize` request with `redirect_uri` on ports 7331, 7332 and 51234 answers `302` to
the login UI, one with a different path answers `400`. Run the same probe for another app rather
than assuming either way.

Redirect URIs and the `client_id` are **per stage** (a separate OIDC app per stage): register each
stage's `…/api/auth/callback/<provider>` redirect on **that stage's** app, and allow-list **that
stage's** numeric **Client Id** (not the Application ID, not the username) in the stage's
`allowed_client_ids`. A swapped per-stage client id surfaces as ZITADEL's
`The requested redirect_uri is missing in the client configuration` at `/authorize`.

---

## Instance operation — the `zitadel-knowledge` skill

Everything about running the instance itself, shared by every app on it, lives in the
`zitadel-knowledge` skill (`sovereign-deploy` plugin):

- **Self-registration** (`allowRegister`) — which PS invitations need, since the invitee completes
  the IdP registration step on accept: its `references/self-registration.md`. Scaffold Phase 2a
  runs it.
- **Login V2 texts**, **SMTP provider**, **identity mail texts** and **branding**: its
  `references/login-texts.md`, `smtp.md`, `message-texts.md`, `branding.md`, and the text
  templates under its `templates/`.
- **The ZITADEL MCP** — the standing `svc-zitadel-mcp`, its IAM grant, the preflight, and several
  instances through the `instance` argument: its *The ZITADEL MCP* section.
- **Customer Portal vs. Console**, custom domains vs. organization domains, instance vs. org
  level: its *Where things live* and *Instance level vs. org level*.

---

## Creating the Platform Service project (deployment-time)

Chain step 1, concretely. This is a **deployment-time** action — done **once when the PS is
deployed to the instance**, by whoever operates that deployment (on Cloud Foundry that is
`cloud-foundry-shared-docker-service`; on EKS or a self-hosted instance, wherever the PS is
deployed), and **before the first consumer is onboarded**. It is **not** part of per-app
onboarding. On a fresh org the `platform-service` project does not exist yet; create it and its
`platform/admin` and `platform/service-account` roles, then feed the resulting **Project ID** into the instance's
`PLATFORM__OAUTH2__ALLOWED_AUDIENCES` (and hand it to each consumer as `OIDC_PLATFORM_AUDIENCE`).

### Create the project — Console

- **Projects → Create** (name e.g. `platform-service`); note its **Project ID** (Resource Id).
- **Roles → New** twice, with **Key** = `platform/admin` and **Key** = `platform/service-account`
  (exact, case-sensitive — each the same string in the three places of chain step 1). Display
  Name/Group are cosmetic. If ZITADEL rejects the `/` on save, use a slash-free key (e.g.
  `platform.admin`) and keep all three in lockstep.

The PS needs **no** application/client in this project — it validates against JWKS (chain
step 1). You only ever read the Project ID.

### Create the project — Management API + PAT

Uses the same `ZITADEL_PAT` as the service-identity scripting below (see *Obtaining
`ZITADEL_PAT`*):

```bash
# Inputs: ZITADEL_API (issuer base), ZITADEL_PAT, ORG_ID
PROJECT_ID=$(curl -s -X POST "$ZITADEL_API/management/v1/projects" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID" \
  -d '{"name":"platform-service"}' | jq -r '.id')
curl -s -X POST "$ZITADEL_API/management/v1/projects/$PROJECT_ID/roles" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID" \
  -d '{"roleKey":"platform/admin","displayName":"Platform admin"}'
curl -s -X POST "$ZITADEL_API/management/v1/projects/$PROJECT_ID/roles" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID" \
  -d '{"roleKey":"platform/service-account","displayName":"Platform service account"}'
echo "PROJECT_ID=$PROJECT_ID  # → PLATFORM__OAUTH2__ALLOWED_AUDIENCES, and consumers' OIDC_PLATFORM_AUDIENCE"
```

Endpoints/fields verified against the ZITADEL Management API (June 2026): `POST
/management/v1/projects` takes `{ "name" }` and returns `{ "id", "details" }`; `POST
/management/v1/projects/{projectId}/roles` takes `{ "roleKey", "displayName", "group"? }`;
the **`x-zitadel-orgid`** header sets the org context (falls back to the caller's own org).
Note: the v1 management `AddProjectRole` is **deprecated** in favor of the **project-v2**
service's `AddProjectRole` — the v1 form above still works and matches the rest of this file's
v1 scripting; switch to v2 when migrating the whole file.

---

## Provision the service identity

Three ways to do chain steps 2–3 for each identity (`svc-{app}-service` → `platform/service-account`,
`svc-{app}-admin` → `platform/admin`): create it, add a JSON key, grant its role.
**Manual** is simplest for a one-off, the **zitadel MCP** suits an agent session, and
**scripted** is for repeatable/CI.

Name each identity twice. The **User Name** is the machine handle: `svc-{app}-service` /
`svc-{app}-admin`, lowercase, and it becomes the token's `client_id`. The **Display Name** is what
the Console's *Service Accounts* list shows, so make it readable: `{App} Service Identity` /
`{App} Admin Identity` (e.g. `Curaibo Admin Identity`, `GraphBan Admin Identity`), with the app's
own capitalization. Write the **description** for the identity's role in the app, not for its first
caller: a service identity outlives the one small service it was created for (`svc-prism-service`
started as the trial service's identity and is meant for every PRISM backend). Name the app, the
PS, the one role it holds, and the role it must never hold. A display name that just repeats the user name makes the list read
inconsistently next to identities named properly. Renaming the user name later breaks the
identity, because it changes the `client_id` the PS allow-lists. The display name can be changed,
with one trap: `PUT /management/v1/users/{userId}/machine` **replaces** the machine fields, and
an omitted `accessTokenType` silently falls back to the default **Bearer** — an opaque token the
PS cannot validate (`403`, see § *Known pitfalls* in the knowledge base). Always resend
`"accessTokenType": "ACCESS_TOKEN_TYPE_JWT"` together with `name` and `description`, and read the
user back to confirm. (Renaming `svc-graphban-admin`'s display name hit exactly this.)

### Manual (Console — no provisioner, no PAT)

Acting as a human **Org Owner**:

- **Users → Service Users → New** → create the identity (User Name `svc-{app}-service` or
  `svc-{app}-admin`, Name `{App} Service Identity` or `{App} Admin Identity`; Access Token Type
  **JWT**).
- On that user → **Keys → New → type JSON** → download it (**shown once**) — the credential
  the app signs its assertion with.
- **Role Assignments → New** → the **Platform Service project** → that identity's one role
  (**`platform/service-account`** or **`platform/admin`**, never both).

No provisioner user, no PAT. (Don't confuse the user's *Role Assignments* tab — project-role
grants — with *Administrator Roles* — ZITADEL manager roles like Org Owner.)

### From an agent session (zitadel MCP)

The `zitadel` MCP server covers the create and the grant. Two traps:

- **`zitadel_create_service_user` takes `userName` and `name`, and `name` is the display
  name:** pass `userName: "svc-{app}-service"`, `name: "{App} Service Identity"`,
  `accessTokenType: "ACCESS_TOKEN_TYPE_JWT"`. Passing the user name twice is what produced a
  `svc-graphban-service` entry among properly named identities. The server has no tool that
  renames a user, so a wrong display name is fixed through the `PUT …/machine` call above.
- **Don't mint keys with `zitadel_create_service_user_key`.** It returns the private key in its
  tool output, which puts it in the transcript. Use the scripted key call below with the server's
  own credentials (`~/.secrets/zitadel/.env`), writing the key straight to a file and printing only
  its `keyId`.

`zitadel_create_user_grant` with `projectId` set to the Platform Service project and the one role
key is fine; its "drift" warning about the `admin | standard` vocabulary is meant for the SSO
apps and doesn't apply to PS roles.

### Scripted (Management API + PAT)

Create the machine user, JSON key, and grant via the Management API. There is **no official
ZITADEL management CLI** for these (the `zitadel` binary is the self-hosting *server*), so use
the REST API directly. Verify endpoints/fields against the current ZITADEL API (the `api-reference-lookup`
skill fetches live reference) — the shapes below are indicative.

```bash
# Inputs: ZITADEL_API (issuer base), ZITADEL_PAT (management token),
#         ORG_ID, PROJECT_ID, and per identity (run once for each):
#         IDENTITY=svc-{app}-service DISPLAY_NAME="{App} Service Identity" ROLE_KEY=platform/service-account
#         IDENTITY=svc-{app}-admin   DISPLAY_NAME="{App} Admin Identity"   ROLE_KEY=platform/admin
# 1) machine user
USER_ID=$(curl -s -X POST "$ZITADEL_API/management/v1/users/machine" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID" \
  -d "{\"userName\":\"$IDENTITY\",\"name\":\"$DISPLAY_NAME\",\"accessTokenType\":\"ACCESS_TOKEN_TYPE_JWT\"}" \
  | jq -r '.userId')
# 2) JSON private key — shown ONCE. Prove the destination is writable BEFORE the call (see the
#    gotcha below), and unwrap keyDetails: the response is {keyId, keyDetails: base64(<key JSON>)},
#    not the key JSON the token providers read.
KEY_DIR="$HOME/.secrets/{app}"; KEY_FILE="$KEY_DIR/$IDENTITY.$STAGE.key.json"   # run step 2 once per STAGE
mkdir -p "$KEY_DIR" && touch "$KEY_FILE" && chmod 600 "$KEY_FILE" || exit 1
curl -sf -X POST "$ZITADEL_API/management/v1/users/$USER_ID/keys" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID" \
  -d '{"type":"KEY_TYPE_JSON"}' | jq -r '.keyDetails' | base64 -d > "$KEY_FILE"
jq -e '.keyId and .key and .userId' "$KEY_FILE" >/dev/null || echo "KEY NOT SAVED — delete it (see gotcha)"
# 3) grant the project role
curl -s -X POST "$ZITADEL_API/management/v1/users/$USER_ID/grants" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "x-zitadel-orgid: $ORG_ID" \
  -d "{\"projectId\":\"$PROJECT_ID\",\"roleKeys\":[\"$ROLE_KEY\"]}"
```

Keep the local copies at `~/.secrets/{app}/svc-{app}-{service|admin}.{stage}.key.json` — one
folder per app, the User Name, the stage and `.key.json` — so every app's keys are found the same
way.

> **Gotcha — a key whose response is lost is an orphan; delete it, don't leave it.** ZITADEL
> returns the private half **only in the create response** and keeps just the public half. If
> writing that response fails, the key still exists server-side, valid until its expiry, with no
> private half anywhere — harmless to use, but it clutters the user's *Keys* list, and the next
> reader can't tell it from a key someone still holds. Hence the writable-path check *before* the
> call. If it happens anyway: `POST …/users/$USER_ID/keys/_search`, then
> `DELETE …/users/$USER_ID/keys/{keyId}` for the orphan (identify it by its creation time), then
> create a new key. **Git Bash on Windows** is the usual way to get there: with
> `MSYS_NO_PATHCONV=1` (needed so an API path like `/management/v1/…` is not rewritten into
> `C:/Program Files/Git/management/v1/…`), `$HOME` is passed to a native program as `/c/Users/…`,
> which Node or Python resolve to `C:\c\Users\…` and fail to open — **after** the key was created.
> Pass Windows-form paths (`C:/Users/…`, or `cygpath -m "$HOME"`) to native tools there.
> (Provisioning `svc-graphban-admin` hit exactly this.)

Store the JSON key as a deploy secret and never commit it. A raw JSON key is **not maskable** in
GitLab (its quotes, braces and `\n` escapes are outside the mask alphabet), so a CI/CD variable that
holds it shows in clear text in any log line that prints it. Store it **base64-encoded instead** —
`*_KEY_B64`, as one line (`base64 -w0`), **Protected + Masked** — and decode it in the
job into the `*_KEY_JSON` env var the code reads:

```bash
# CI job: the code keeps reading PLATFORM_ADMIN_KEY_JSON; only the CI storage is base64
export PLATFORM_ADMIN_KEY_JSON="$(printf '%s' "$PLATFORM_ADMIN_KEY_B64" | base64 -d)"
```

The service key that reaches the app through `cf set-env` is decoded **in the deploy script**
(`scripts/cf-deploy.sh`), not in the job, so both deploy jobs and a run by hand are treated alike;
the script keeps an already set `*_KEY_JSON` when no `*_KEY_B64` is given:

```sh
# scripts/cf-deploy.sh, before the required-secrets check. Never echo the value.
if [ -n "${PLATFORM_SVC_KEY_B64:-}" ]; then
  PLATFORM_SVC_KEY_JSON="$(printf '%s' "${PLATFORM_SVC_KEY_B64}" | base64 -d)"
fi
```

The admin key never reaches a deploy script, so its decode stays in the preconfiguration job
template, as above.

**Scope each key to the jobs that use it.** A variable with environment scope `*` reaches every job
on a protected branch — build and test jobs that run `npm ci` over a whole dependency tree
included — whatever a "read only by …" comment says. Give the jobs that need a key an
`environment:` and scope the variable to it. Each identity gets **one key per stage**, minted
under its one user: separate keys let one stage's key be revoked or rotated without touching the
other. Both entries of a variable share its name and the scope picks the key, so no job maps a
suffixed variable:

- admin key → the preconfiguration jobs, environment
  `{preview,live}/platform-preconfiguration` with `action: prepare` (uses the environment without
  recording a deployment); `PLATFORM_ADMIN_KEY_B64` scoped `preview/platform-preconfiguration` and
  `live/platform-preconfiguration`;
- service key → the deploy jobs; `PLATFORM_SVC_KEY_B64` scoped to each stage's deploy environment
  (`preview/app` and `live/app`, or `preview/api` and `live/api` for an app with a separate UI).

Keep the deploy environments stable and named by stage. An environment named after the branch
(`preview/$CI_COMMIT_REF_SLUG`) forces a wildcard scope and leaves one environment per branch
behind.

A scoped variable only reaches jobs that declare a matching environment, so add the `environment:`
in the same change. The GitLab mechanics — masking, scoping, wildcard scopes, environment naming —
are in the `gitlab-knowledge` skill (§ *CI/CD variables*). **Record the `client_id` to allow-list** (chain step 5): for
a ZITADEL machine user it's the **User Name** (`svc-{app}-service` / `svc-{app}-admin`), not the numeric `userId` the create
call returns — confirm by decoding a minted token's `client_id`/`azp`.

#### Obtaining `ZITADEL_PAT` (the management token the calls authenticate with)

PATs are issued **only to service (machine) users**, never to human accounts — so a human Org
Owner can't mint one; a throwaway **provisioner** service user gives the automation its
non-interactive credential. One-time setup in the Console (see *Console orientation* above):

1. **Create the provisioning service user** — **Users → Service Users → New**. This is the
   *provisioning* identity that holds the PAT, **not** the runtime `svc-{app}` the script
   creates. Keep it app-scoped so it's auditable and safe to delete afterwards:
   - **User Name** (unique, lowercase, no spaces): `svc-{app}-provisioner`.
   - **Name**: `{app} — Platform provisioner`.
   - **Description**: `Holds the management PAT to provision the Platform Service Plane-B
     identity for {app}. Owner: <team>. Delete after provisioning. See adr-{NNN}.`
   - **Access Token Type**: leave **Bearer** — a PAT is an opaque bearer token regardless; the
     `JWT` type only matters for the runtime `svc-{app}` (the script sets it).
2. **Grant it `ORG_OWNER`** so it can create users/keys/grants — a ZITADEL **manager role**,
   added from the **org**, not the user page: top-nav **Organization** → page header
   (top-right, next to **Actions**) the manager **avatar row** has a **`+`** → in the
   **Add an Administrator** dialog, select `svc-{app}-provisioner`, role **Org Owner**, confirm. It then shows under the user's
   *Administrator Roles* tab (which only lists, no inline add). **Org Owner is required** — the
   provisioner *creates a machine user and key*, which are **org-level** operations a
   project-scoped role can't perform (a narrower org role like Org User Manager also works).
3. **Create the token** — on the provisioner's detail page, **left sub-nav → Personal Access
   Tokens → New**. Copy it immediately into `ZITADEL_PAT` (env/secret) — it's shown **once**.

The PAT is a **long-lived bearer token**: set the shortest viable expiry and revoke it after
provisioning — or skip the standing PAT and have the script mint a short-lived token from the
provisioner's own JSON key via private key JWT (the same jwt-bearer flow Plane B uses).

---

## Token provider (role model)

A token provider mints the machine tokens for the app's two identities, the service identity
and the admin identity. ZITADEL-specific bits:
the JSON-key shape, `iss=sub=userId`, the `/oauth/v2/token` endpoint, and the **two** scopes from
chain step 4 — `urn:zitadel:iam:org:project:id:${OIDC_PLATFORM_AUDIENCE}:aud` **and**
`urn:zitadel:iam:org:projects:roles` — together they land the identity's granted role
(`platform/service-account` or `platform/admin`) in the token's nested roles claim. **Both are
unconditional** (the `:aud` scope is required for the roles, and the instance must allow-list
that `aud`). Set `OIDC_ISSUER` (the ZITADEL issuer) and `OIDC_PLATFORM_AUDIENCE` wherever a
machine token is minted; `PLATFORM_SVC_KEY_JSON` (service identity) in the app + worker env, and
`PLATFORM_ADMIN_KEY_JSON` (admin identity) only in the ops secret store — both JSON keys are
secrets.
