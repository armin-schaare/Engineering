---
name: "platform-service-integration-scaffold"
description: >-
  Scaffold itemis Platform Service integration into an app — install the generated
  client SDK, wire the end-user OIDC plane (public PKCE client) and/or the machine plane
  (a least-privilege service identity for the runtime and a separate admin identity for
  ops scripts, both via private key JWT), automate identity provisioning via the IdP
  API, delegate Cloud Foundry CUPS/network policy to
  cloud-foundry-shared-service-consumer, optionally wire subscriptions (deploy-time
  feature and plan preconfiguration, subscription sync from billing on the service identity, owner seat
  management, a per-member feature check), and emit or extend the per-app decision ADRs,
  reusing any the planning skill produced. IdP-agnostic (ZITADEL automated). Use when
  adding Platform Service integration to a new app, migrating one off the deprecated
  x-api-key, or letting an app sell plans and let organization owners assign seats.
metadata:
  requires: >-
    platform-service-integration-knowledge
    sovereign-deploy:transactional-email-knowledge
    sovereign-deploy:zitadel-knowledge
  suggests: >-
    sovereign-deploy:cloud-foundry-shared-docker-service
    sovereign-deploy:stackit-vault
---

# Platform Service Integration Scaffold

## Setup

Start by reading the shared knowledge base:

```text
read: skills/platform-service-integration-knowledge/SKILL.md
```

The auth planes, the resource-server contract, the SDK config (a shared
`Configuration` with `basePath` + an `accessToken` resolver), the transport topology, and the IdP provisioning model are defined there. Apply
them throughout without re-stating. This skill is **IdP-agnostic**: the phases below are the
generic shape; per-IdP concrete steps live in the knowledge base's `references/idps/<idp>.md`
(ZITADEL: [`references/idps/zitadel.md`](../platform-service-integration-knowledge/references/idps/zitadel.md)).
For a new IdP, add its reference file plus a token-provider template.

---

## Prerequisites

Confirm with the user before generating anything:

- [ ] App name (short, kebab-case, e.g. `curaibo`)
- [ ] **Which plane(s)** to scaffold:
  - **A — end-user OIDC** (the app has human login)
  - **B — backend → Platform Service calls**, in one of two sub-modes (knowledge base):
    - **B1 — user-token-first (preferred default)**: backend forwards the logged-in user's
      own token; authz from the user's org membership. Use when PS calls happen in a user
      request context (most web apps).
    - **B2 — machine identities**: only for **no-user** work, as **two** identities — a
      least-privilege **service** identity for the app + worker runtime (e.g. secret reads),
      and an **admin** identity confined to out-of-band ops scripts (preconfiguration,
      subscriptions). An app with no user-less work provisions neither.
  - or both planes (typical: A + B1)
- [ ] App framework / language (SDK config shown for TypeScript/Next.js)
- [ ] IdP and its admin/management API access (ZITADEL: a management PAT or service user
  with org-owner rights; other IdP: equivalent)
- [ ] Platform Service: IdP **project id** (for the roles claim / audience), the machine
  **roles** (default `platform/service-account` and `platform/admin`), and **where the deployed instance's deploy config
  lives** — call this `<ps-instance-infra-repo>` (the repo/location holding its CI/CD vars and
  `--env` block). Gather it **once here** and reference it throughout; the rest of the skill
  uses the placeholder, never a hard-coded repo. Location varies per instance (steps 3c,
  3·B2-secrets). Example: itemis accelerator → `itemis/accelerator/itemis-accelerator-cf-infra`
  (GitLab project `83092744`).
- [ ] Deployment target: Cloud Foundry org + app spaces (live/preview), and the shared
  service's publisher coordinates (for the consumer skill)
- [ ] Whether this **replaces an existing `x-api-key` integration** (migration) or is new
- [ ] Whether the app **stores per-tenant credentials** to move into PS **organization
  secrets** (replacing app-side crypto) — if so, Phase 3·B2-secrets applies and needs an
  **active** B2 identity plus a PS secret-store backend (STACKIT: the `stackit-vault` skill)
- [ ] Whether the stack needs **production email** — if so, Phase 3·mail applies: SMTP relay
  credentials (e.g. a Lettermint project API token + authenticated sending domain), and **IAM-level** access on the ZITADEL
  MCP identity to set the instance SMTP provider (ORG_OWNER is not enough)
- [ ] Whether the app **sells plans or gates features on what an organization subscribed to** —
  if so, Phase 3·subscriptions applies. Gather: the features and plans with their FQNs, whether
  subscriptions are **seat-based** or **organization-wide**, **what creates and changes
  subscriptions** (billing webhook, sales ops script, trial grant), **how owners' renewal switches
  reach the billing system** (push from the backend, or a reconciler), and the one product
  decision the PS leaves open (whether a pending invitee may hold a seat)
- [ ] **Planning artifact from `platform-service-integration-planning`** — look in
  `docs/architecture/` for `platform-service-integration-plan.md` (and its tracking issue/MR). If it
  exists, this scaffold **extends** it rather than starting cold: its Mirror-Surface Inventory,
  refactor decisions, and footgun checklist are the ADR's Context/Decision (Phase 5), and its
  tracking issue/MR is the one to update — don't open a duplicate.
- [ ] ADR: target number (`adr-NNN`), file language (the worked example curaibo uses German)

---

## Instructions

### Phase 1 — Install the SDK

```bash
npm config set registry https://artifacts.itemis.cloud/repository/npm-private
npm login
npm i @itemis-solutions/platform-client-sdk
```

Add the registry line to the project's `.npmrc` (scoped to `@itemis-solutions:registry`)
so CI installs resolve too. Remove any hand-rolled `platform-client.ts` + hand-maintained
types once the SDK calls are wired (Phase 3) — do not leave both.

---

### Phase 2 — End-user OIDC (Plane A)

Skip if the app has no human login. Register a **public PKCE** client in the IdP (auth
method "none" — **no client secret**). Then, for Next.js + NextAuth:

```ts
// auth providers
{
  id: '{idp}', name: '{IdP}', type: 'oidc',
  issuer: process.env.OIDC_ISSUER!,
  clientId: process.env.OIDC_CLIENT_ID!,
  // Public PKCE client — no clientSecret (auth method: none)
}
// NextAuth({ ..., trustHost: true })  // required behind a reverse proxy
```

Validate env (e.g. `@t3-oss/env-nextjs`): `OIDC_ISSUER` (url), `OIDC_CLIENT_ID`
(non-empty), `NEXTAUTH_SECRET` (≥32). Do **not** add `OIDC_CLIENT_SECRET`. If the app
also needs a public base URL at runtime, validate it (`NEXTAUTH_URL`) in the same schema
rather than only requiring it in the deploy script.

#### 2a. Enable self-registration so PS invitations work

The Platform Service **invitations** feature (`createInvitation` / `acceptInvitation`) puts an
invited user through the IdP's **registration** step on accept. If the IdP doesn't allow
self-registration, accepting an invite dead-ends at the login screen — so **any** PS-integrated
app that uses invitations (i.e. has end users — a Plane-A concern) needs self-registration
enabled at the IdP.

Self-registration is an **IdP-level login-behavior policy, not a per-app setting** — enabling it
affects **every** app whose login resolves to the same scope (org / realm / tenant), so **warn
the user about that blast radius before flipping**, and prefer the **least-privileged scope** that
covers the app's users (per-org over instance-wide). Make it **idempotent**: read the current
policy first and only write when it isn't already on — the step is then safe on every scaffold
run (first run flips + warns, later runs no-op).

Concrete per-IdP steps — the flag's name, the API/Console path, and the MCP tool (if any) — live
in the IdP reference. **ZITADEL:** the login-policy `allowRegister` flag, the
`zitadel_set_self_registration` MCP tool, and the raw Management-API recipe are in the
`zitadel-knowledge` skill's `references/self-registration.md` (`sovereign-deploy` plugin) — which
also covers how to **confirm it took** (Console shows the org's
custom policy with *User Registration allowed* on; the org's login screen shows a *Register* link).

> **Guard org creation before you flip this.** Enabling self-registration also lets *any*
> self-registered subject reach the app's org-provisioning path (`provisionNewAdmin` → PS
> `createOrganization`) and spin up a fresh org + tenant. Add a **server-side, deny-by-default
> founder allowlist** on org creation (empty ⇒ pure invite-only; everyone else joins via
> invitation) — don't mirror org creation in the app. Full rationale:
> `platform-service-integration-planning` Phase 4 (*Self-registration ≠ self-serve org creation*).
>
> The org's login screen now shows a *Register* link, and it stays: the policy is org-wide and
> can't be hidden per app or per request. So the **app's own** entry points have to carry the
> invite-only rule — no anonymous register CTA in the navbar or on the sign-in page, register
> offered only on the invitation entry, and a way back out of the invite-only notice for whoever
> registers anyway. See the *knowledge* skill, § *The public entry points of an invite-only app
> must agree with it*.

#### 2b. Clear up the hosted-login error texts (recommended for invite-based apps)

Same audience as 2a (invited users), same "never reaches the app" property: modern IdP hosted
logins ship generic error strings that confuse invitees — most notably a **wrong password** that
reads like a system fault rather than "username or password wrong", and a **register-with-existing-
email** dead-end. These are fixable **only** at the IdP, by overriding the login UI's i18n keys —
so do it here while you're provisioning the IdP, once per language the app serves. Idempotent:
read the level's existing overrides, merge, write.

Mind the IdP's **two** text mechanisms — the legacy per-screen "custom login texts" often feed only
the *old* login UI, while the *current* login reads a separate translation-override API; picking the
wrong one is a silent no-op. Concrete per-IdP steps live in the IdP reference. **ZITADEL:** it runs
**Login V2**, so use the **Settings v2 Hosted Login Translation API** (the
`zitadel_set_hosted_login_translation` MCP tool, org-level) — **not** the legacy `text/login` Custom
Login Texts, which Login V2 ignores. The exact keys
(`password.errors.couldNotCreateSessionForUser`, `loginname.errors.couldNotCreateSession`,
`register.errors.couldNotCreateUser`), the raw Management-API recipe, and how to **confirm it took**
are in the
`zitadel-knowledge` skill's `references/login-texts.md`.

While there, replace the IdP's own name where the login shows it to the user — ZITADEL's register
screen says *"Erstellen Sie Ihr Zitadel-Konto."*. **ZITADEL:** apply the
`zitadel-knowledge` skill's `templates/login-texts.json` — error texts, the
"Zitadel" keys and formal German, `de` and `en` — with `${ACCOUNT_BRAND}` replaced by the
operator's brand, one `zitadel_set_hosted_login_translation` call per locale **at both levels**
(`level: "instance"` and the default org): the login-name and register pages render the
instance-level texts, the steps after them the org's.

> The IdP-side rewrite is only half the fix. Steering an invitee to "sign in first" from the **app**
> side (invitation email copy + a landing page that defaults to sign-in, not register) is a separate
> app change — keep the two concerns distinct and don't try to solve the app problem in the IdP.

#### 2c. Rewrite the IdP's identity-mail texts (recommended for invite-based apps)

Every invitee who registers gets the IdP's **email-verification mail** right after the PS
invitation. The shipped IdP texts are generic and phishing-shaped (an English "Verify email"
subject, a button to the IdP's domain), so corporate filters quarantine them while the relay
reports *Delivered* — and the invitee is stuck at the code prompt. The other identity mails
(password reset and change, account setup, sign-in codes) carry the same generic, IdP-branded
wording. Override all of them while provisioning the IdP, once per language: code in the subject,
the operator's account name ("itemis-Konto") instead of the IdP's, product-neutral (the texts are
per IdP org, shared by every app there). **ZITADEL:** apply the
`zitadel-knowledge` skill's `templates/message-texts.json` with
`${ACCOUNT_BRAND}` replaced by the operator's brand (ask if it is not evident; `itemis` for the
itemis instances) — one `zitadel_set_message_text` call per entry, at instance and org level, in batches of
at most 10 per minute. The rules behind the wording and the raw API recipe are in the
`zitadel-knowledge` skill's `references/message-texts.md`.

---

### Phase 3 — Backend → Platform Service calls (Plane B)

**First decide B1 vs B2** (knowledge base). If the backend's PS calls happen **while handling
a user request**, do **B1 (user-token-first)** — it's the preferred default and needs no
service credential. Reserve **B2 (machine identities)** for genuinely **user-less** work; an app
with only user-context calls provisions no machine identity at all.

#### 3·B1. User-token-first wiring (preferred)

Forward the logged-in user's own access token to the PS — no service identity, no
`itemis-on-behalf-of-user-id`. For Next.js + NextAuth, copy the templates:

- [`templates/platform-token.ts`](templates/platform-token.ts) — exports the shared
  `platformConfig` (`basePath` from `VCAP_SERVICES`, `accessToken` a resolver returning the **current user's**
  access token: an **in-hand override** (`runWithUserToken`, for the `jwt` callback where the
  token isn't cookie-readable yet) checked first, else read server-side from the mutable
  `cookies()` store via `getToken()`. **User plane only** — the machine identities are separate
  modules with their own `Configuration` (3b), never a flag on this one. The base URL comes from
  [`templates/platform-url.ts`](templates/platform-url.ts), shared with the service identity.
- [`templates/platform-client.ts`](templates/platform-client.ts) — a thin facade over the
  generated SDK services (keeps an optional local-dev mock), so app code is decoupled from SDK
  method names.
- [`templates/nextauth-token-capture.zitadel.ts`](templates/nextauth-token-capture.zitadel.ts)
  — the NextAuth wiring (ZITADEL-specific; copy as `…{idp}.ts` for another IdP): the
  `jwt`-callback fields + refresh rotation, the login `scope` (PS audience + roles), and the
  server-only `getPlatformUserToken()` accessor. **Keep the access token out of the
  client-visible session.** The refresh helper **de-dups concurrent refreshes** (ZITADEL
  rotates the refresh token → parallel callers racing on the same token get a `400`), the
  `jwt` callback **stops retrying after `RefreshTokenError`** (a dead token won't recover), and
  section 5 wires **RP-initiated logout** via the IdP `end_session` endpoint (clearing the
  NextAuth cookie alone leaves the SSO session alive) — copy that handler wholesale, including
  its `NextResponse` return and request-derived `secureCookie`, both of which fail silently when
  simplified.
- **Harden the session round-trip** (knowledge base § *Session robustness*): (1) surface
  `RefreshTokenError` into `session.error` and treat a dead session as logged-out **at every site that
  reads the session** — a dead session is still truthy (`session.user` set), so the middleware guard
  alone isn't enough: apply the **same** `session.error !== 'RefreshTokenError'` test in every
  redirect-on-session layout/page (else it ping-pongs the middleware → `ERR_TOO_MANY_REDIRECTS`),
  skip the jwt-callback PS resolution on a dead session (else `getCurrentUser` fires with the expired
  token on every `auth()` → a PS `403` storm), **and** gate every client component that branches on
  `useSession()`'s `status` on `data?.error !== 'RefreshTokenError'` too — `status` comes from the
  session object alone and never sees `error`, so a dead session reads as `'authenticated'` in the
  browser, and the layout fix just above is what puts it in front of those components; (2) after
  provisioning, `update({ user: {…} })` directly from the result, **not** a bare `update({})` that
  re-runs PS resolution (a second round-trip on a marginal token stalls the post-signup redirect);
  (3) resolve the user token from the mutable
  `cookies()` store, **not** request `headers()`, so a same-request refresh is visible (else PS
  `403 ExpiredSignature` in server actions); (4) treat the session's **cached tenant/org/user claims as
  a snapshot that can go stale** — check the tenant still *exists* (a PK lookup) at the trust boundary
  rather than checking the claim's UUID *format*, write with the API that reports "no row"
  (`updateMany` → `count === 0`, not `update` → Prisma `P2025`), and repeat the guard in **server
  actions and SSR renders**, where no middleware runs. Wire the rejection to the **stale-session route**
  (template section 6), not to the logout route — see below.
- **Wire the second sign-out route.** `templates/nextauth-token-capture.zitadel.ts` section 5 is the
  *user-initiated* logout (RP-initiated, `end_session` + `id_token_hint`); section 6 is its sibling for
  the sign-out the **app** performs on a session it has proven broken — local cookie clear, redirect to
  sign-in, **no** `end_session`. Both are needed, and they share the cookie-clearing block. Routing a
  system-initiated recovery through `end_session` destroys a silent re-login for no gain and can fail
  outright after an environment reset (`Errors.WebKey.NotFound`), stranding the user on a raw IdP error
  page (knowledge base § *Two sign-out paths*).

For B1 the **end-user OIDC `client_id`** is what must be allow-listed on the instance (3c),
and the user token must carry `aud` = the PS project (the login scope requests it). **No**
per-app `platform/admin` grant is needed — user-scoped authz is membership-driven. Skip 3a/3b
unless you also need B2.

> **Don't grant a *human* identity `platform/admin` as a matter of course — including local
> dev/test seed users.** That role is a **global PS admin bypass** (strictly broader than an org
> Owner) and misrepresents how real users are authorized. A seeded dev user should become an
> **Owner** through the real `createOrganization` flow (add its email to the founder allowlist,
> § *Guard org creation*); the PS accepts an aud-bound user token with **no** roles claim, so no
> grant is needed to be let in. `platform/admin` belongs **only** to the B2-admin machine
> identity used by out-of-band ops scripts (3a) — never to the runtime service identity
> (`platform/service-account`). Beware the naming trap: an app's own `admin` app-role usually
> maps to the PS **`owner`** role — a different thing from `platform/admin`.
>
> **Emergency escape hatch.** A human `platform/admin` grant *is* supported and can be the only
> way to unblock an extreme situation (e.g. the org-creation path itself is broken and you must
> reach an admin endpoint to repair it). Treat it as a **last resort, not everyday use** — keep it
> out of the normal seed/onboarding path and remove it once the blocking issue is fixed.

#### 3·B1-identity. Model identity & role the PS way (don't mirror)

If the app has members, roles, or shows people, model that on PS from the start — retrofitting a
de-mirror later is far more work (see the knowledge base § *State ownership*). Concretely:

- **Key local rows by the PS user id, not a surrogate.** If an RLS/FK key is genuinely needed, use
  the PS user UUID directly — a composite `(tenant_id, ps_user_id)` primary key for a multi-tenant
  DB. Don't mint a local user surrogate, don't store `subject_id`, don't add a role/email/name
  column. At login, map the IdP `sub` → PS UUID via `getCurrentUser`.
- **Resolve `app_role` from PS once per login, cache it in the JWT.** In the `jwt` callback call PS
  with the in-hand access token (a `runWithUserToken(token.access_token, …)` the resolver checks
  before the cookie), `getCurrentUser` → `getOrganizationMember` → `role_fqn` → app role; cache on
  the token so per-request RBAC makes **no** PS call. Don't null a good cached role on a transient
  PS error. Don't read the role from an IdP claim.
- **One directory helper** is the single place PS members meet local rows (join
  `member_id === ps_user_id`): it powers the roster, pickers, and name-attribution.
- **Display name + `@handle`, never email (RGPD).** Use `name ?? '@'+MemberResponse.identifier` +
  `role_fqn`; honor `email_public`/`name_public`; default avatars to the PS `picture`.

#### 3·B1-authz. Model authorization the PS way (don't reinvent the engine)

If the app needs authorization **beyond the coarse role gate** — fine-grained capabilities,
per-record ACLs, or per-tenant-configurable permissions — build it on the PS **RBAC engine**
(org/resource permissions, roles, preconfiguration, check endpoints; knowledge base § *Authorization
model*). Don't ship a parallel in-app stack (a permission **catalog** constant + a **role→permission**
table + **local checks**) that uses PS only for `role_fqn`.

- **Register the capability catalog with PS** — don't declare it only in app code. Preconfigure the
  app's **org/resource-permission FQNs** (`POST /preconfiguration/{organization,resource}-permissions`)
  at deploy time — instance-level, the same shape as the secret-store / mail wiring (Phase 3·B2-secrets /
  3·mail). Bundle them into **roles**; enforce via `check_for_user_in_organization` /
  `check_for_user_on_resource`.
- **Model per-record access as PS resources** (a case, a document = a resource with `applies_to`), so
  "who can see this record" is a **resource membership**, not an app-side `own/assigned/all` filter.
- **Keep local only a thin per-tenant override.** PS org-roles are **global to the instance today**, so
  a per-tenant, customer-admin-configurable role→permission override is the one legitimate local piece —
  keyed on **PS-registered FQNs**, not a private catalog.
  [platform-service#93](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/93)
  (per-org custom roles) will remove even that; track it. (curaibo #21 / MR !47 is the anti-pattern; #66 / MR !50 / ADR-005 the fix —
  a worked example alongside `adr-004`'s secret-store port.)

#### 3·B2 — service-identity path (no-user work). 3a. Provision the service identity

This is **app-team-owned** — no platform-team ticket. Generic 5 steps per identity (knowledge
base): create a dedicated machine identity → attach a private key → grant its role
(`platform/service-account` or `platform/admin`, table below) → make the token **carry** that
role (request the IdP's roles claim) → record the `client_id`.

> **Prerequisite (resource-server registration — verify it exists first).** A project/realm
> in the IdP must already define the **`platform/service-account` and `platform/admin` roles**,
> and `PROJECT_ID` refers to it.
> That project **is** the whole registration — the PS validates tokens locally via JWKS, so it
> needs **no API application / client_id of its own** (don't create one). On a fresh IdP org it
> does **not** exist — creating it belongs to **deploying the PS to that instance**
> (PS-deployment side, upstream of this app integration): run
> **`cloud-foundry-shared-docker-service`** (its Phase 0.12a), then come back. If it's absent,
> the grant in step 3 has nothing to target. **Also:** native role-based ZITADEL/Keycloak
> needs a PS that reads the IdP's nested roles claim (**PS ≥ 1.5.9**, MR !354) with the stage
> configured `admin_roles=["platform/admin"]` (not `admin_scopes`) — see Phase 3c.

> **PS ≥ 1.6.2 — provision TWO identities, one per machine plane.** The machine side is two
> identities, and the two planes are mutually exclusive (a token holding both
> roles stays admin, its org memberships inert). See the knowledge base § *B2* for the full model.
>
> | Identity (User Name) | Display Name | IdP role | Key env var | Used by |
> | --- | --- | --- | --- | --- |
> | `svc-{app}-service` | `{App} Service Identity` | `platform/service-account` | `PLATFORM_SVC_KEY_JSON` | app + worker runtime |
> | `svc-{app}-admin` | `{App} Admin Identity` | `platform/admin` | `PLATFORM_ADMIN_KEY_JSON` | out-of-band ops scripts only |
>
> The User Name becomes the token's `client_id`; the Display Name is only the Console label
> (ZITADEL reference § *Provision the service identity*). The key env var is what the code reads;
> in GitLab CI/CD, store each key as `PLATFORM_{SVC,ADMIN}_KEY_B64` (base64, one line,
> Protected + Masked) and decode it into the `*_KEY_JSON` var — the service key in the deploy script, the
> admin key in the preconfiguration job; raw JSON cannot be
> masked. Each identity gets **one key per stage**, each scoped to the environment of the jobs
> that use it (ZITADEL reference § *Provision the service identity*). Keep the local copies at
> `~/.secrets/{app}/svc-{app}-{service,admin}.{stage}.key.json`.
>
> The service identity's authority comes from the per-org **`service`** role, not from its IdP
> role — grant it in the same `createOrganization` call, by passing the identity's subject id as
> `serviceAccountSubjectId` (PS ≥ 1.7.0), under the creator's own token (knowledge base § *B2*).
> Send that call from the backend holding the identity, forwarding the creator's token; a browser
> app routes organization creation through it, so the subject id never reaches the client.
> When the backend needs other rights than `service` carries, register a role of the app's own and
> pass it as `serviceAccountRoleFqn` in the same call (PS ≥ 1.10.0; any role but `owner`).
> On an older PS, grant it separately right after creation, **before** the app writes its tenant
> row, and let failure abort provisioning.
>
> **Name the two env vars distinctly.** Reusing an existing name for the demoted identity avoids
> touching deployments but makes an unmigrated environment keep instance-wide access *silently*;
> if you do it anyway, add a guard that refuses a minted token still carrying the admin role.
> Both `client_id`s must be allow-listed on the instance, **per stage** — updating preview and
> forgetting live is the common miss.
>
> **Order matters:** configure the instance's `service_account_roles` **before** the service
> identity ever authenticates, or the PS records it as `human` and it may domain-auto-join a
> customer organization; the kind heals later, the membership does not.

**Concrete steps — per IdP.** Provision via the IdP's **Console** (manual, one-off) or its
**management API** (scripted, repeatable/CI); either way create the identities above, attach a
private key to each, and grant each its role. Then store the keys as deploy secrets (CF
`cf set-env` / CI Protected+Masked for the **service** key; the **admin** key belongs in the ops
secret store, not the app environment) — never commit them — and **record both `client_id`s**
for 3c.

> **The service key is mandatory wherever the runtime reads through it; the admin key is never
> in the runtime at all.** Once the app or worker actually calls the PS as the service identity
> (e.g. secret reads), a missing `PLATFORM_SVC_KEY_JSON` makes the first call fail and the app
> non-functional, so the deploy script must **fail fast** (`exit 1`) when it is unset — put it in
> the required, deploy-aborting group, not the optional set-if-present one, and keep the script's
> header docstring in step. `PLATFORM_ADMIN_KEY_JSON` belongs in no `cf set-env` group: it lives
> in the ops secret store (e.g. a protected CI variable scoped to the job that runs the
> preconfiguration script) and is supplied for that script run only.

- **ZITADEL** — full walkthrough (Console orientation, manual + scripted incl. the PAT and the
  Management-API script):
  [`…/references/idps/zitadel.md`](../platform-service-integration-knowledge/references/idps/zitadel.md).
- **Other IdPs** — add `references/idps/<idp>.md`. *Keycloak* sketch: *Service Accounts* on a
  confidential client per identity, signed-JWT/client-credentials auth, a client/realm role
  mapped to `platform/service-account` or `platform/admin`, plus an audience mapper so the token's `aud` matches the instance's
  `ALLOWED_AUDIENCES` (required — Keycloak tokens carry an `aud`).

#### 3b. Token modules + SDK wiring

One shared mint and one module per identity — the split is the point, so that reaching for the
admin plane is a visible import and never an accident of which export a request path picked:

- [`templates/platform-token-provider.zitadel.ts`](templates/platform-token-provider.zitadel.ts)
  — the IdP-specific **mint**: signs a **private key JWT** assertion from an identity's JSON
  key, exchanges it (`urn:ietf:params:oauth:grant-type:jwt-bearer`), **caches** the token per
  key env var and de-dups concurrent mints. Worker-safe (no `server-only`). For another IdP,
  copy it as `platform-token-provider.{idp}.ts` and adapt the JSON-key shape, JWT profile, token
  endpoint, scope and role-claim parsing; the identity modules stay unchanged.
- [`templates/platform-service-token.ts`](templates/platform-service-token.ts) — the
  **service** identity for the app + worker runtime: `getServiceToken()` and
  `serviceConfiguration()`, a `Configuration` of its own. It **refuses a key whose minted token
  carries `platform/admin`**, so an environment still holding an older single-identity key fails
  loudly instead of keeping instance-wide access silently (and with its org grants inert).
- [`templates/platform-admin-token.ts`](templates/platform-admin-token.ts) — the **admin**
  identity, **for ops scripts only**: `getAdminToken()` and `adminConfiguration(basePath)`, the
  base URL passed in because an ops script usually runs outside the container against the public
  route. Nothing under the app's request paths or the worker imports it — check with
  `grep -rn platform-admin-token src/ worker/`.

Notes:

- **Make each token carry its role** by requesting the IdP's roles claim. For ZITADEL this needs
  **two** scopes — `…:project:id:{PROJECT_ID}:aud` **and** the project-agnostic
  `urn:zitadel:iam:org:projects:roles` (there is **no** `:id:{id}:roles` scope) — see the IdP
  reference. The `:aud` scope is **not optional**: it's required both for the roles to assert
  *and* because the instance validates `aud` (step 3c → `ALLOWED_AUDIENCES` must list it).
- **No `itemis-on-behalf-of-user-id` from the runtime.** The PS honors that header only on an
  admin token and refuses it on any other with `403` (knowledge base § *Delegation*), and the
  runtime holds no admin token. If a user is present, forward their token (B1); if a user-less
  job needs a user's rights, it is either a read the service identity's `service` role covers,
  or work to defer until that user is present.
- **Migration:** delete the `x-api-key` entry from the client configuration and the
  `PLATFORM_SERVICE_API_KEY` env wiring. If the app still assigns `OpenAPI.BASE`/`TOKEN`, it
  predates the SDK's move to openapi-generator `typescript-fetch` — that global object is
  gone; port it to a `Configuration` handed to each `*Api` instance. If the app still has a
  `runWithAdminToken`-style flag switching a shared `Configuration` to an admin token, replace it
  with `serviceConfiguration()` for runtime reads and move every genuinely admin call into an
  ops script.

#### 3c. Configure the deployed Platform Service instance to accept the client

The token only gets in if the **deployed instance** allow-lists the client. This is a
change wherever that instance is deployed/managed — **not** in this app's repo, and the
location is **not** fixed: find the instance's deployment config and add the `client_id`
there. The instance reads `PLATFORM__<SECTION>__<KEY>` env vars (space-separated lists):

- Add the `client_id` (from 3a; and the end-user OIDC client_id if Plane A also calls the
  service) to `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS` — **per stage** if the instance is
  staged.
- Confirm the grants the instance checks, matching the IdP model (knowledge base claim
  contract): **role model** (ZITADEL/Keycloak) → `PLATFORM__API__ADMIN_ROLES=platform/admin` and
  `PLATFORM__API__SERVICE_ACCOUNT_ROLES=platform/service-account`; **scope model** (Cognito) →
  the `…_SCOPES` equivalents. `SERVICE_ACCOUNT_ROLES` must be live **before** the service
  identity first authenticates (3a). A ZITADEL stage
  also requires a PS build that reads ZITADEL's nested roles claim (**PS ≥ 1.5.9**, MR !354).
- Audience: the PS validates `aud` **unconditionally** — an empty `PLATFORM__OAUTH2__ALLOWED_AUDIENCES`
  means "expect a token with **no** `aud`", **not** "skip". So for **ZITADEL/Keycloak** (tokens
  always carry an `aud`) it is **required**: set it to the audience the token carries — for
  ZITADEL the **project id** (which the token provider's `:aud` scope puts there). Leave it empty
  only for Cognito (no `aud` in its access tokens). Mismatch → `403 InvalidAudience`.

> **Example — itemis accelerator:** set in the accelerator's CF infra repo via CI/CD variables
> `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS_LIVE` / `…_PREVIEW` (space-separated),
> `ADMIN_ROLES=platform/admin` (role model — ZITADEL), and `ALLOWED_AUDIENCES` set to the
> ZITADEL **project id** (required). A differently-managed instance puts the same vars wherever
> its deploy config lives — adapt, don't assume this repo.

**Onboarding is a CI/CD-variable change only** (knowledge base *Rule of thumb: code vs. CI/CD
variable*): the app-specific value is the `client_id` in `ALLOWED_CLIENT_IDS`. Instance-level
constants (`ALLOWED_AUDIENCES` = the PS project id, `OPENID_URL`, `ADMIN_ROLES`, `API__*`) stay
in the instance's deploy **code** and need **no** change to onboard an app. If adding an app
forces an instance code edit, something app-specific leaked into code.

**Verify (don't assume) the ids landed.** Check the per-stage CI/CD variables in
`<ps-instance-infra-repo>` (Prerequisites) with `glab`:

```bash
glab variable list -R <ps-instance-infra-repo> \
  | grep -E 'ALLOWED_CLIENT_IDS'   # confirm your client_id is in _LIVE / _PREVIEW
# e.g. itemis accelerator: -R itemis/accelerator/itemis-accelerator-cf-infra (project 83092744)
```

Look up the ids you need to add in the IdP — for ZITADEL, the **PS project id** and the app's
**`client_id`**: see [`…/references/idps/zitadel.md`](../platform-service-integration-knowledge/references/idps/zitadel.md)
(*Finding the project id and client_id in the Console*). The **`client_id`** to allow-list is
the **end-user OIDC client** (B1) and/or the **service user's User Name** (B2) — not a numeric
user id; the **`aud`/project id** is the `platform-service` project's id (not the app's own
project, not a GitLab project).

---

### Phase 3·B2-secrets — consuming Platform Service secrets (optional)

Only if the app stores **per-tenant credentials** (LLM/OCR keys, IMAP passwords, storage
secrets) — replacing app-side encryption with PS **organization secrets**. Read the knowledge
base's *Secret store* section first; it defines the auth-plane split and the authz caveat.
This is a **B2 consumer** feature and needs the B2 service identity (3a/3b) provisioned and
in place — the read path uses it.

1. **Introduce a thin `SecretStore` seam** (`get`/`set`/`delete`/`list`) so call-sites don't
   know the store, backed by a `PlatformSecretStore` over `SecretsService` (resolve tenant →
   `platform_org_id`, base64 values). **No dev mock:** dev reads secrets from the docker-compose
   PS like everything else — don't add a file-based `LocalSecretStore` (a redundant second store;
   knowledge base § *Secret store*). With one implementation the seam needs no port — plain
   functions suffice unless a second backend is actually anticipated.
2. **Split the auth plane by operation, not context:** wrap **reads** (`get`/`list`) in the
   **service identity** (`serviceConfiguration()`, 3b) — *even for user-triggered reads* — so
   secret visibility is decoupled from the too-broad end-user `secrets:read` grant (knowledge
   base). Do **writes** (`set`/`delete`) **as the user** from owner-only settings actions.
3. **Name** secrets by cardinality: constant for 1:1-with-tenant configs (`app.llm.api-key`),
   id-encoded for 1:N (`app.imap.<mailboxId>.password`). **Fail closed** on PS-unreachable (typed
   error, no empty-value fallback). Add a short-TTL `(tenantId, name)` cache (invalidated on write)
   **only if a hot path proves it** — a PS read is comparable to the managed-DB read it replaced,
   so don't cache on spec (knowledge base § *Hot-path reality*).
4. **Give the PS a backend (orchestrate: provision → wire, once per stage).** The PS needs a
   secret-store backend or every op is a Noop/`403`-class failure. This is **instance-level**
   config (one backend per PS stage, shared by all apps) — do it **once per stage**, skipping
   if already configured; it isn't repeated per app onboarding. Two moves, kept separate
   (knowledge base § *Secret store → Instance-side backend wiring*):
   - **Provision (cloud provisioner's job).** Invoke the KV-store provisioner for the
     connection tuple. On STACKIT: **`stackit-vault`** (STACKIT Secrets Manager → `url`,
     `mount`, UserPass, written into the PS CF-infra repo's CI/CD vars). Self-hosted
     Vault/OpenBao/HCP: their own provisioning. The provisioner is PS-agnostic — it yields the
     tuple, nothing more.
   - **Wire (this integration's job).** Map the tuple onto `PLATFORM__SECRET_STORE__*` on the
     **PS instance** (its deploy config in `<ps-instance-infra-repo>`, per stage), following the
     env-contract table + code-vs-CI-var rule in the knowledge base. **Verify the PS-side
     prerequisite** owned here (not by the provisioner): the deployed image must carry the
     backend's feature, which for the itemis release means an immutable **`-prod`** tag at
     **PS ≥ 1.6.1** (knowledge base § *Image tags — release channels*). Two floors stack here —
     `vault-kv` reached the production image in 1.6.0 (below that, `TYPE=vault-kv` crash-loops
     the stage on boot), and the camelCase `secret_value` tags landed in 1.6.1 (below that, an
     SDK read silently returns an empty value). 1.6.1 is the lowest version clearing both.
     **Roll out preview first**, confirm `/health` + a round-trip, then live. The E2E in Phase 6
     only passes once the backend exists.
5. **Migrate off app-side crypto:** one-shot re-write of existing `*_encrypted` values into PS
   secrets (read with the old key → `createOrUpdate`), then drop the columns, delete the
   encrypt/decrypt module, and remove its key env + doc/`.env.example` refs (keep the old key
   only as a documented read-fallback until the migration runs; delete it and the script after).
6. **ADR it (in Phase 5).** The secret-management ADR is emitted/extended in Phase 5 — idempotent:
   it reuses the one planning produced, and instantiates `templates/adr-secret-management.md` only
   if planning wasn't used. Curaibo's `docs/architecture/adr-004-secret-management.md` is the
   canonical reference (Option E: PS secret store over app-side crypto).

---

### Phase 3·mail — Email/SMTP (optional)

Read the knowledge base's *Email / SMTP* section first; it defines the two independent surfaces
and the all-or-nothing `[mail]` rule. The production wiring below is **instance-level** (once per
PS stage / once per IdP instance), not per app or tenant — skip a surface that is already
configured, and skip the whole production track if the stack does not send production mail. The
**local mail sink** is the exception: it is per-stack, needs nothing from ops, and is worth doing
whether or not production mail is in scope. Keep the moves separate, same shape as
Phase 3·B2-secrets:

- **Local mail sink (do this one first — it costs nothing and it is the only coverage the invite
  flow gets).** Without it the PS in your compose stack runs `NoopMailer` and silently discards
  every invitation mail, so the accept path — the entry point for **every** new user of the app —
  is untestable below production. Add a mailpit (or mailhog) service and point the PS at it:

  ```yaml
  mailpit:
    image: axllent/mailpit:<pinned-version>   # pin it, like every image in the stack
    ports: ['8025:8025', '1025:1025']   # web UI, SMTP
  ```

  ```yaml
  # on the platform-service container
  - PLATFORM__MAIL__RELAY_DOMAIN=mailpit
  - PLATFORM__MAIL__RELAY_PORT=1025
  - PLATFORM__MAIL__TLS=none
  - PLATFORM__MAIL__FROM=no-reply@dev.local
  ```

  **No `USERNAME`/`PASSWORD`** — the sink has no accounts, and the PS refuses credentials on a
  plaintext connection at startup (lettre sends `AUTH` regardless of transport security). Needs a
  non-prod `PLATFORM_TAG`, which local stacks already pin for the `local-file` secret store. Then
  assert on it: mailpit has an HTTP API, so an e2e test can fetch the invitation message and follow
  its link instead of reconstructing the URL — which is what catches a claim route the app does
  not serve, or an `app_url` whose `{orgslug}` never got substituted, before a real invitee does.
  No provider, no credentials, no `~/.secrets` profile: nothing below depends on this step.
- **Provision (ops's job).** Obtain the SMTP relay credential once, **authenticate the sending
  domain**, put the creds in `~/.secrets/<provider>/.env.<profile>`, and **pre-flight them with
  `check-smtp-creds.py`** before wiring anything. All of that is relay-side and provider-neutral, owned
  by the `transactional-email-knowledge` skill (`sovereign-deploy` plugin): the `smtp.env`
  template, the per-relay notes under `references/email-providers/`, which profile scope each
  consumer gets (*Credential scope* — the PS and ZITADEL share one, only the app default below is
  per stage), and why the key must never enter the conversation (knowledge base § *One creds
  source…*).
- **Wire — Platform Service (this integration's job).** Set `PLATFORM__MAIL__*` on the **PS
  instance** (its deploy config in `<ps-instance-infra-repo>`, per stage), following the
  env-contract table + code-vs-CI-var rule in the knowledge base: `RELAY_DOMAIN`/`RELAY_PORT`/
  `FROM` inline in the deploy job, `USERNAME`/`PASSWORD` as Protected/Masked CI/CD vars per stage.
  Set the secret vars by **source-and-pipe** so the key isn't interpolated into the transcript,
  and give each a `--description` so the Settings → CI/CD → Variables list is self-documenting
  (what it feeds + how to rotate; GitLab caps descriptions at 255 chars — keep them terse):

  ```bash
  set -a; . ~/.secrets/<provider>/.env.<profile>; set +a
  glab variable set PLATFORM__MAIL__PASSWORD "$SMTP_PASSWORD" --masked -R <ps-instance-infra-repo> --scope live \
    --description "SMTP relay password (relay SMTP key/API token) for the PS [mail] section. Rotate at the relay provider."
  glab variable set PLATFORM__MAIL__USERNAME "$SMTP_USER"     --masked -R <ps-instance-infra-repo> --scope live \
    --description "SMTP relay login for the PS [mail] section."
  ```

  (Some relays make the username a public literal, not a secret — in which case keep it **inline** in
  the deploy job, not a masked var; only `PASSWORD` is secret. The provider note in
  `transactional-email-knowledge` says which.)
  **Every key the section needs, together, or none at all** — a partial `[mail]` crash-loops the
  PS; unset → invitations are silently dropped. `RELAY_DOMAIN` and `FROM` are required; `USERNAME`
  and `PASSWORD` are a **pair** (both or neither — a half-set pair is refused at startup).
  **Roll out preview first**,
  confirm an invitation mail
  actually arrives, then live. To keep the relay verified after the one-off check, add an
  **SMTP-relay smoke test** to the PS-instance-infra e2e suite — see *Phase 5* of the
  `cloud-foundry-shared-docker-service` skill (`sovereign-deploy` plugin):
  it reads the same `PLATFORM__MAIL__PASSWORD` var and self-skips without it.
- **Wire — IdP (this integration's job).** Point the IdP's notification provider at the relay so
  identity mails (verification, reset, OTP, invite-accept init) send. This is **instance-level** and
  needs an **instance/IAM-level** grant on the admin identity — a `403` means that grant is missing
  (stop and add it). Concrete steps live in the IdP reference. **ZITADEL:** call
  `zitadel_set_smtp_config({ credsProfile: "<profile>" })` (reads the same `~/.secrets/<provider>`
  file — the folder is auto-discovered; pass `credsDir` when two provider folders hold the same
  profile name — key never in the chat), then it activates. **Verify it actually delivers** with
  `zitadel_test_smtp_config({ receiverAddress: "you@…" })` — active ≠ working, and a bad SMTP key
  fails the test loudly instead of silently dropping identity mails; `zitadel_get_smtp_config` /
  `zitadel_activate_smtp_config` round it out
  (the `zitadel-knowledge` skill's `references/smtp.md`).
- **App-level default (only if this app sends its own mail).** If the app has its own mailer
  (not via the PS), give it a **default** SMTP so it works out of the box, keeping any per-tenant
  override authoritative; set the deploy-env password by the same source-and-pipe from
  `~/.secrets/<provider>`; never commit or log it. Orthogonal to the two instance surfaces above.
  On a **CF app**, split it the way a Cloud Foundry deployment splits any config: the non-secret
  `<APP>_DEFAULT_*` (host/port/username/from/tls) go in the committed `manifest-*.yml` `env:` block,
  and only the password is a **masked CI/CD var** injected via `cf-deploy.sh` `cf set-env`. Make
  that password var **optional** (not `exit 1` on absence) and have the app **gate on the full
  credential shape** — host + from, plus username/password as a pair (both or neither) — never
  `if (host)` — so a missing token
  leaves the default cleanly inactive instead of half-activating or bricking the deploy. This is
  all-or-nothing that **soft**-fails, the mirror of the PS `[mail]` hard-fail (knowledge base
  § *App-level default vs. per-tenant override*); curaibo `smtp-sender.ts` (#61) is the reference.

---

### Phase 3·subscriptions — Plans, features & seat assignments (optional)

Only if the app sells plans, or gates features on what an organization subscribed to. Read the
knowledge base's § *Subscriptions* first. It also explains why this is called "subscriptions" and
kept apart from the LMX-based licensing of the desktop tools. Its enforcement table decides most of
what follows: the PS answers feature access per member, honoring expiry and seats, and only admins
set seats and expiry, while owners switch renewal. Expiry, seats in the feature check, the
renewal switch and the namespace-owned subscription sync all ship with PS 1.10.0
(platform-service#281, #283, #282, #284). The table names the bridge each needs on a stage still
below that release; scaffold the target and, for such a stage, the bridge with it. The endpoint and error
details are in
[`references/plans-and-subscriptions.md`](../platform-service-integration-knowledge/references/plans-and-subscriptions.md).

The phase has five moves. Keep them in separate modules:

| Move | Plane | Runs in | Template |
| --- | --- | --- | --- |
| 1. Preconfigure features and plans | B2-admin | a deploy step | [`templates/platform-preconfigure-plans-and-features.ts`](templates/platform-preconfigure-plans-and-features.ts) |
| 2. Create and change subscriptions | B2-service as namespace owner (B2-admin below PS 1.10.0) | the subscription provisioning process, fed by the billing provider | — (app-specific) |
| 3. Manage seats | B1, owner's token | the app | [`templates/platform-seat-assignments.ts`](templates/platform-seat-assignments.ts) |
| 4. Switch renewal | B1, owner's token | the app, plus the billing sync | — (one `updateSubscription` call) |
| 5. Check feature access | B1, user's token | the app, once per session | [`templates/platform-feature-access.ts`](templates/platform-feature-access.ts) |

1. **Preconfigure features and plans.** Copy `platform-preconfigure-plans-and-features.ts`, then:
   - **Declare the definitions.** Fill `DESIRED_FEATURES` and `DESIRED_PLANS`, following the FQN
     naming conventions (knowledge base § *Naming plan and feature FQNs*):
     `<app>:<kebab-case-name>`, at most 36 characters. A feature names what a member can do; a plan
     names what a customer subscribes to, with no price, seat count or year in it. Choose
     carefully: an FQN can never be renamed.
   - **Authenticate as admin.** Build its `Configuration` from the **B2-admin** identity.
   - **Wire it into a real deploy step,** exactly like the permission catalog, and make the app's
     deploy of each stage wait for it, so code that uses a new plan never goes live before the plan
     (knowledge base § *Preconfiguration is a deploy step*, with the GitLab CI shape).
   - **Declare the namespace owner** (PS ≥ 1.10.0): set `PLATFORM_NAMESPACE_OWNER_SUBJECT_IDS` per
     stage to the `sub` of the app's B2-service identity (step 2), and the script registers it as
     owner of the `<app>` namespace whenever the list differs. The identity must have authenticated
     once against the instance first.

   The script already implements the rules:
   - namespace and shape are validated before any write;
   - POST, then PATCH on `409`, with features before plans;
   - a printed diff, and a refusal to drop a feature from a plan without `--allow-feature-removal`;
   - undeclared plans are reported and **never deleted**, since the delete cascades to every
     subscription and seat;
   - the namespace owners are compared and rewritten only on a difference, and left alone when
     none are passed;
   - a non-zero exit on any failure.

   Run it with `--dry-run` first on each stage. **Don't** build a timestamped migration chain with
   a version marker stored as a fake feature: it cannot be re-run after a partial failure
   (create-web-backend `platform-migrations` is the anti-pattern). An app already on
   `secure-platform-migrator` can keep its YAML definitions, but should add a namespace check for
   features and plans there.
2. **Subscription provisioning process.** This is whatever creates subscriptions and changes
   existing ones: a billing-webhook worker, a sync job, or an ops script. An owner's purchase runs
   app → billing provider's checkout → the provider's webhook → this process, which creates the
   subscription with the paid-for `numSeats` and `expirationDate`. The PS mirrors the billing
   record. `createSubscription` / `removeSubscription`, and any change to seats or expiry, are
   allowed to the owner of the plan's namespace (platform-service#284, PS ≥ 1.10.0): run the
   process on the app's **B2-service** identity, registered as owner of the `<app>` namespace on
   each stage by the step-1 script (`registerNamespaceOwners`, `PUT /preconfiguration/namespaces/<app>`,
   once the identity has authenticated; the list replaces the previous owners). It then reaches
   every organization, personal ones included, with no membership; **don't** grant it the
   `service` role for this. Outside its memberships it addresses organizations by **id**, so store
   the organization id on the billing record at checkout. The process
   may live in the app's backend (a webhook route), but it writes only terms taken from the billing
   record, never from a user request; a trial at signup is created at the provider or enqueued
   with terms the app fixes. With no billing provider yet, put a billing stub in its place
   (knowledge base § *Creating and changing subscriptions*). Build the provider side from
   [`references/billing-providers/`](../platform-service-integration-knowledge/references/billing-providers/index.md)
   ([`stripe.md`](../platform-service-integration-knowledge/references/billing-providers/stripe.md) for Stripe). *Bridge below PS 1.10.0:* the PS takes only the
   admin plane here, so run the process separately with the B2-admin key, kept **out** of the web
   app and worker.
   Requirements:
   - **Explicit organization.** Name it in every call (`organizationIdOrSlug`), taken from state the
     billing side stored, never from the user's default organization.
   - **Cancel is not remove.** A cancellation sets `active: false` and leaves the subscription to
     expire; ending access early moves `expirationDate`. `removeSubscription` cascade-deletes every
     seat and is for ops clean-up only.
   - **Changes in place.** Change an existing subscription — a new seat count, a new expiry, a
     flipped `active` — with `updateSubscription` (PS ≥ 1.8.0), which keeps its `id` and seats. A
     decrease below the assigned seats answers `409 NUM_SEATS_BELOW_ASSIGNED_SEATS`: remove the
     chosen seats first. On an older PS the only way is snapshot `getSeatAssignments`,
     `removeSubscription`, `createSubscription`, re-apply the seats, as one idempotent sequence,
     because the delete **cascade-deletes the seats**. Fail loudly; never warn and continue.
   - **Status codes.** `409` on create means "already subscribed". Only
     `404 NO_SUBSCRIPTION_FOR_PLAN` means "not subscribed"; retry everything else.
3. **Seat management.** Copy `platform-seat-assignments.ts`, which imports its helpers from
   `platform-feature-access.ts`. Set the one product decision, `PENDING_INVITEES_MAY_HOLD_SEATS`, in
   the feature access file; `numSeats: null` is fixed by the PS as "every member, no seat needed".
   The module runs under the **owner's own token** and fills the PS gaps in one place, marked
   `PS-GAP`:
   - **`assignSeat`** checks membership and personhood, the subscription's validity, and the seat
     limit before the upsert. It always sends `expirationDate`, since a `PUT` without it clears the
     expiry.
   - **`moveSeat`** is the upgrade/downgrade, make-before-break.
   - **`releaseAllSeats`** must run **before** `removeOrganizationMember`, in the same action,
     because the PS keeps a leaving member's seats.

   Build the owner UI on these calls; `platform-web-components` has no seat UI yet.
   - **Seat picker.** Filter the member list to `type === MemberType.User` and
     `kind === UserKind.Human`.
   - **App-owned roles.** If the app owns its organization roles, add
     `pltf:organizations:manage-members` (writes) and `pltf:organizations:list-members` (reads) to
     them, or seat calls fail `403 ORGANIZATION_PERMISSION_DENIED`.
4. **Renewal switch.** The owner's "cancel" / "resume" is `updateSubscription({
   organizationIdOrSlug, planFqn, updateSubscriptionRequest: { active } })` under the **owner's own
   token**, sending `active` and nothing else (platform-service#282, PS ≥ 1.10.0); a request that
   carries `numSeats` or `expirationDate`, even as `null`, is refused with
   `403 SUBSCRIPTION_FIELD_NOT_WRITABLE`. If the app owns its roles, add
   `pltf:organizations:manage-renewals` to its owner role. Then wire the billing sync the
   knowledge base describes (§ *Switching renewal is owner work*): the backend updates the payment
   provider after the PS call, backed by a reconciler that compares `getSubscriptions` with the
   billing system. *Bridge below PS 1.10.0:* the backend enqueues the switch to the provisioning
   process instead, since the PS refuses user tokens there.
5. **Feature access check.** Copy `platform-feature-access.ts`.
   `getAccessibleFeatures(organizationId, memberId)` returns the feature FQNs the member may use:
   - **What it asks.** `getAvailableFeaturesWithDetails` on the user's token, which counts only
     unexpired subscriptions and, under a seat limit, the member's unexpired seats. `active` plays
     no part.
   - **Bridge.** Until every stage runs PS 1.10.0 or later (which ships platform-service#281 and
     #283), leave `PS_ENFORCES_FEATURE_ACCESS = false`: the function then composes the same answer
     from subscriptions, seats and membership. Flip it, and delete the bridge, once every stage runs
     1.10.0. Either way, call it on the member's own token: a service identity gets the
     organization-level answer, seats not considered.
   - **When to call it.** Once per session, in the same place `app_role` is resolved
     (3·B1-identity), with the result cached on the token. Per-request code reads the cache.
   - **Failure.** It fails closed with a typed `PLATFORM_UNAVAILABLE`.

   Gate a feature on **both** the feature access check and the RBAC permission: features are not
   permissions. Never keep a plan→feature table in the app.

---

### Phase 4 — Cloud Foundry transport

Do **not** hand-build CUPS or network policy here. Run the consumer skill once per app
space to create the per-space CUPS + cross-space policy:

```text
skill: cloud-foundry-shared-service-consumer
```

The base URL then comes from `VCAP_SERVICES` (internal for backend calls; public only to
escape CF) — the `platformServiceUrl()` helper in [`templates/platform-url.ts`](templates/platform-url.ts),
shared by the user plane (B1) and the service identity (B2), reads it into
`Configuration.basePath`. Ops scripts pass the public route instead. The IdP token endpoint (B2) and the IdP login (B1) are
always external — keep `OIDC_ISSUER` reachable from the app.

---

### Phase 5 — Emit or extend the ADRs

**First look for what planning already produced** — don't emit a fresh ADR blind. Check the
project's `docs/architecture/` for the `platform-service-integration-plan.md` **and the decision
ADRs** `platform-service-integration-planning` emits (the prerequisites captured this). Planning is
the **primary** trigger-point for these; this phase is the **idempotent fallback** — it adds nothing
an existing ADR already covers, and only instantiates a template when planning wasn't used.

There is **one ADR per PS-owned concern the app adopts** — **auth** (always), plus **secret
management** (if Phase 3·B2-secrets ran), **RBAC** (if the app has fine-grained authz) and
**subscriptions** (if Phase 3·subscriptions ran). For
**each** relevant concern:

- **If planning already produced its ADR, promote/extend — don't duplicate.** Fold its decisions
  (for auth: composite PS-id keys, `tenant_id` vs `organization_id` split, bare `role_fqn`, the
  single session-alive predicate, the footguns) into the ADR's **Context** and **Decision** rather
  than re-deriving them, and **reuse the plan's tracking issue/MR** — update and link, do **not**
  open a duplicate tracker.
- **Only if it is absent** (planning wasn't used), instantiate the matching template fresh into the
  ADR directory, filling the placeholders:
  - `templates/adr-platform-service-auth.md` → `adr-{NNN}-platform-service-auth-{idp}.md`
  - `templates/adr-secret-management.md` → `adr-{NNN}-secret-management.md` — **only if** the app
    holds per-tenant secrets (Phase 3·B2-secrets)
  - `templates/adr-rbac-on-platform-service.md` → `adr-{NNN}-rbac-on-platform-service.md` — **only
    if** the app needs fine-grained authz
  - `templates/adr-subscriptions-on-platform-service.md` → `adr-{NNN}-subscriptions-on-platform-service.md`
    — **only if** the app sells plans (Phase 3·subscriptions)

Either way: set **Status: Proposed** until the migration ships, and translate to the project's ADR
language if needed (curaibo's are German). Curaibo's instances are the canonical references:
`adr-002-platform-service-auth-zitadel.md`, `adr-004-secret-management.md`,
`adr-005-rbac-auf-platform-service-permissions.md`.

---

### Phase 6 — Validate

1. `npm run build` / typecheck — the SDK import and token wiring compile.
2. Decode a minted token and assert its claims:
   - **B1:** log in, then decode the **user's** access token — `aud` contains the PS project id
     (and the user's roles claim is present). The user is authorized by org membership.
   - **B2:** mint the **service** token and assert it carries `platform/service-account` — and
     **not** `platform/admin` — in the expected claim, with the right `aud`. Mint the **admin**
     token only from the ops script's environment and assert `platform/admin` there. Confirm
     `PLATFORM_ADMIN_KEY_JSON` is absent from the app and worker env (`cf env <app>` names only).
3. Confirm step 3c landed (verify, don't assume): the relevant `client_id` (B1: end-user OIDC
   client; B2: service identity) is in the deployed instance's `allowed_client_ids` per stage
   (e.g. `glab variable list` on the CF-infra project).
4. One real SDK call (e.g. list/get) succeeds against the Platform Service via the internal URL
   — B1 in a logged-in request; B2 via `serviceConfiguration()` against an organization that
   granted the service identity the `service` role.
5. **Subscriptions (if Phase 3·subscriptions ran)** — against the local compose PS, not a mock:
   - **Features and plans.** Run the preconfiguration script twice; the second run prints only
     `unchanged`. A misspelled namespace is refused before any write. Read
     `/preconfiguration/plans` back and find your namespace.
   - **Seat limit.** Create a subscription with 2 seats through the provisioning process. Assign 2 members
     as the owner; the 3rd is refused `SEAT_LIMIT_REACHED`, and a service account is refused.
   - **Upgrades.** Move a member to a second plan; they hold a seat throughout.
   - **Changing a subscription.** Change its seat count; the seats survive.
   - **Member removal.** Remove a member; their seats are gone.
   - **Expiry.** Set the subscription's `expiration_date` in the past; the feature access check
     returns no features.
6. Run **`platform-service-integration-review`** over the change — expect zero 🔴.
7. Confirm no `x-api-key` / `PLATFORM_SERVICE_API_KEY` remains on the request path; the user
   token is **not** in the client-visible session; no JSON key / secret is committed.

---

## Loop Exit Conditions

- ✅ SDK installed; hand-rolled client removed
- ✅ Plane A (if needed): public PKCE provider wired, env validated, no client secret
- ✅ B1 (preferred, if user-context calls): NextAuth captures + refreshes the user token,
  login requests the PS audience/roles scopes, the `accessToken` resolver returns the user token
  server-side, token **not** in the client session; refresh **de-dups concurrent calls** and
  **short-circuits on `RefreshTokenError`**; logout hits the IdP `end_session` endpoint with a
  populated `id_token_hint` **and** verifiably drops the session cookie (route returns a
  `NextResponse`, `secureCookie` derived from the request — template §5 gotchas (e)–(g)); a
  **second, local-only stale-session route** (template §6) handles app-initiated invalidation
  without `end_session`, and the cached tenant/org claims are checked for **existence** at the
  trust boundary — in the middleware *and* in server actions and SSR renders, which it never sees
- ✅ B2 (only if no-user work): **two** identities — the service identity's key in the app +
  worker env (deploy fails fast without it), the admin identity's key only in the ops secret
  store; shared mint caches/refreshes; `platform-admin-token` imported by ops scripts only
- ✅ correct `client_id` added to the deployed instance's `allowed_client_ids` (3c, per stage,
  **verified**) — end-user OIDC client (B1) and/or service identity (B2); `aud` = PS project id
  listed in `allowed_audiences` (required for ZITADEL/Keycloak)
- ✅ B2-secrets (only if the app stores per-tenant credentials): a `SecretStore` seam (plain
  functions, no dev mock) in place, **reads** via the service identity (even user-triggered) and
  **writes** as the user; PS secret-store backend provisioned (STACKIT: `stackit-vault`) on an
  immutable `-prod` PS tag ≥ 1.6.1; app-side crypto + its key env removed after the one-shot migration; a real read round-trip
  verified (not just a compile)
- ✅ mail (only if the stack sends production email): PS `PLATFORM__MAIL__*` set **all-or-nothing**
  per stage (secrets Masked, non-secret inline) and an invitation mail actually delivered on
  preview; ZITADEL SMTP provider set + **activated** via the MCP tools and a real identity mail
  delivered; any app-level default SMTP sourced from env/secret (not committed) with the
  per-tenant override preserved
- ✅ subscriptions (only if the app sells plans): feature and plan FQNs follow the naming
  conventions; the preconfiguration script is idempotent, namespace-checked, never deletes a plan,
  refuses unannounced feature removal, and runs in a named deploy step under the admin identity.
  Subscriptions are synced from the billing record by the provisioning process on the app's
  service identity as owner of the app's namespace (below PS 1.10.0: a separate process holding
  the admin key), never
  with terms from a user request; changes use `updateSubscription` (PS ≥ 1.8.0), or snapshot and
  re-apply the seats on an older PS. Owners switch renewal on their own token, and the switch
  reaches the billing provider. Seat writes run on the owner's token, with limit, membership and
  personhood checked in one `PS-GAP` module, and seats released before membership removal. Feature
  access is resolved once per session from the PS (no local plan→feature table), never denied for
  `active: false`, bridged where the stage's PS is below 1.10.0 (#281/#283), asked on the member's
  own token, and fails closed. The Phase 6
  subscription loop is green
- ✅ `Configuration.basePath` from `VCAP_SERVICES`; consumer skill run for each app space
- ✅ ADRs emitted (Status: Proposed) — one per adopted concern (auth always; secret-management /
  RBAC / subscriptions where the app adopts them). **Idempotent:** reuse/extend the ones planning produced (plan
  decisions folded into Context/Decision, tracking issue/MR reused, not duplicated); instantiate a
  template fresh only when planning wasn't used and the ADR is absent
- ✅ `platform-service-integration-review` reports zero 🔴
- ❌ `x-api-key` still on the request path → migration incomplete
- ❌ user access token placed in the client-visible session, or any secret committed / exposed
  via `NEXT_PUBLIC_` → stop and rotate
- ❌ app-wide admin token (+ on-behalf) used for user-context calls → switch to B1
- ❌ `itemis-on-behalf-of-user-id` sent from the app or worker runtime, or set on a shared SDK `Configuration` → remove it; it belongs only to ops scripts, per call (knowledge base § *Delegation*)
- ❌ `createSubscription` / `updateSubscription` with terms taken from a user request (checkout
  redirect, form field), or the admin key in the app environment to make it possible → sync from
  the billing record on the service identity (below PS 1.10.0: in a process of its own)
- ❌ a plan→feature table in app code, or a feature access check that ignores seats, `active` or
  expiry → resolve from the PS and fill the gaps in the `PS-GAP` module
