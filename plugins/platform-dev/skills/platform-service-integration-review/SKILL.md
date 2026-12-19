---
name: "platform-service-integration-review"
description: >-
  Review an MR/PR or changed files for correct and secure itemis Platform Service
  integration, on both the end-user OIDC plane and the service-to-service plane. Flags
  deprecated x-api-key use, secrets reaching the client bundle, missing aud/scope
  binding, hand-rolled clients instead of the generated SDK, unsafe concurrent token
  refresh, logout that skips the IdP end_session endpoint, cached session state trusted
  without re-checking it, apps that mirror PS-owned identity or reimplement its
  permission engine, runtime code on the admin plane or admin keys in the app
  environment, permission catalogs no deploy step registers, subscriptions created from the
  request path, `active` mistaken for access, renewal switches that never reach billing,
  feature checks that bypass the PS or lack the bridge its stage still needs, broken
  plan/feature FQNs, MCP endpoints that run their own OAuth server, and Cloud Foundry
  transport misuse. Use when reviewing a merge request that adds or changes Platform
  Service integration.
metadata:
  requires: >-
    platform-service-integration-knowledge
  suggests: >-
    platform-service-integration-planning
    sovereign-deploy:transactional-email-knowledge
    sovereign-deploy:cloud-foundry-shared-service-consumer
---

# Platform Service Integration Review

## Setup

Start by reading the shared knowledge base:

```text
read: skills/platform-service-integration-knowledge/SKILL.md
```

The auth planes, the resource-server contract, the SDK, the transport topology, and
the deprecated `x-api-key` path are all defined there. Use them as the review rubric.
This skill is **IdP-agnostic** — apply the generic model; only invoke IdP-specific detail
(e.g. ZITADEL service users) when the code targets that IdP.

---

## Input

Accept one of the following:

- An **MR/PR** — fetch the diff (e.g. `glab mr diff <id>` / `gh pr diff <id>`) and review
  the changed files
- A **set of changed files** (paths or a local diff)
- An **app/repo path** — review its Platform Service integration end to end

If the scope is ambiguous, ask before proceeding. First **classify what the change
touches**: end-user auth (Plane A), service-to-service (Plane B), deployment/secrets
wiring, or several. Skip checklist groups that genuinely don't apply, but say so.

For each finding, report one of (same scale the summary review uses):

- ✅ **Pass** — compliant
- 🟡 **Minor** — small deviation or nit; note it, non-blocking
- 🟠 **Should fix** — works but redundant/sub-optimal (e.g. hand-rolled client); non-blocking
- 🔴 **Violation** — must be fixed before merge (security or correctness)

Anchor every finding to `file:line`. For security findings, state the concrete impact
(what an attacker/leak achieves), not just the rule.

When a finding is that a **claim is wrong** rather than that code is wrong, expect the claim to be
duplicated. The same sentence typically lives in the module doc comment, a schema or migration comment,
the commit message and the MR description — so a fix that addresses only the file you anchored to reads
as complete in the diff while leaving the wrong version in the other three. Verify the correction with a
grep for the phrase, not by re-reading the file you flagged.

---

## Review Checklist

### 1. Backend → Platform Service auth (Plane B: B1 user-token vs B2 service identity)

- [ ] **No `x-api-key` / `PLATFORM_SERVICE_API_KEY` on the request path.** The deprecated
  shared key is an anonymous, unrestricted, cross-org credential — flag any new use as 🔴.
  Existing use being *extended* (e.g. wired into a new deploy) is also 🔴; existing use
  left untouched is 🟠 with a migration recommendation.
- [ ] **Right sub-case chosen (B1 vs B2).** For calls made **while handling a user request**,
  the app should **forward the user's own access token** (B1 — user-token-first): least
  privilege, attributable, authorized by the user's org membership (e.g. `createOrganization`
  auto-owners the caller; owners invite). Flag **wholesale use of an app-wide admin token for
  user-scoped operations** as 🟠 (over-privileged; prefer B1) — and as part of a *new*
  integration, push for B1. A **dedicated service identity (B2)** is correct only for genuine
  **no-user** work (cron, webhook, bootstrap). If the app does only user-context calls, a
  provisioned-but-unused *service* identity is fine and **not** a finding — an unused *admin*
  key in the runtime environment still is (next item).
- [ ] **B2 uses the least-privilege plane for runtime work (PS ≥ 1.6.2).** Since 1.6.2 the
  machine side is **two** planes: `platform/service-account` (classifies only) whose authority
  comes from the per-org **`service`** role, and `platform/admin` (instance-wide). Flag 🟠 an app
  whose *runtime* still reads through `platform/admin` when the deployed PS offers `service` —
  that is every tenant's credentials reachable from a long-lived process serving untrusted input.
  Flag 🔴 an **admin key present in the app/worker environment** (CF `cf env`, a manifest, an app
  CI variable) when nothing in the request path needs it. Instance-wide work — registering a
  global permission catalog, rewriting built-in role bindings — legitimately stays admin, but
  belongs to out-of-band scripts.
- [ ] **One identity per plane, and they don't overlap.** A single IdP identity holding both
  roles stays on the admin plane with its org memberships inert, so the least-privilege model
  silently does nothing. Two identities, two env vars. If an existing env-var **name** was kept
  while the identity behind it was demoted, look for a guard that inspects the minted token and
  refuses an admin role — without it an unmigrated environment keeps full reach silently (🟠).
- [ ] **The planes are separated in code, not just in prose.** Flag 🟡 a single module exporting
  both the service-token and admin-token accessor: it puts an instance-wide credential one
  autocomplete away from every request path that imports it. One module per identity over a
  shared minting helper.
- [ ] **The `service` grant is part of `createOrganization`, under the creator's token.** The
  identity's authority is per-org, so each org must grant it. On PS ≥ 1.7.0 expect
  `serviceAccountSubjectId` (the identity's token `sub`) on the `createOrganization` call, which
  grants `service` in the same transaction; flag 🟡 a separate `updateOrganizationMembership` grant
  after creation on such a PS, since it is a second write that can fail after the organization
  exists. Where the separate grant remains (PS < 1.7.0), it must run before the app's own tenant
  insert and be fatal, so a tenant row implies a successful grant. Flag 🟠 a grant done *after*
  local provisioning, or one that swallows failure: both create tenants that look fine until the
  first secret read.
- [ ] **The browser never handles the service identity.** Expect the `createOrganization` call
  that carries `serviceAccountSubjectId` to come from the backend holding that identity, which
  forwards the creator's token and adds its own `sub`. Flag 🟠 a subject id (or a PS user id) of
  a service identity in frontend configuration, the client bundle or a browser-issued
  `createOrganization`: it moves backend topology into the client (platform-service#216).
- [ ] **No user-plane grant repair.** Flag 🟡 an "ensure" that grants the identity's role under
  a user's token after creation — on a key save, say: it needs an owner since PS 1.8.0, and the PS
  will refuse it for internal identities (platform-service#306). Expect the dependent action to
  refuse with an operator-facing message, and an admin-plane backfill as the repair.
- [ ] **Machine principals are filtered out of member listings.** The service identity is a
  member of every tenant org. Flag 🟠 a team view / member count / assignee picker that renders
  it as a person; the filter belongs at the single client facade, on `kind` **and** the role FQN.
  Once the PS hides `internal` identities itself (planned, platform-service#306), flag 🟡 a
  remaining filter on `kind`: it hides machine principals a customer added on purpose. Expect a
  "Service Account" / "Bot" tag instead.
- [ ] **B1 specifics (if used):** the **end-user OIDC `client_id`** must be allow-listed on
  the instance and the user token must carry `aud` = the PS project (login requests the
  audience/roles scopes). The token is captured/forwarded **server-side** and **not** placed
  in the client-visible session (see §2). No per-instance "user role" config is needed —
  user-scoped authz is membership-driven; `ADMIN_ROLES`/`ADMIN_SCOPES` gate only admin
  endpoints, so don't flag their absence for B1.
- [ ] **No *human* identity is granted `platform/admin` on the normal path — including dev/test
  seed users.** User authz is membership-driven (Owner via `createOrganization`, then invitations);
  a human holding `platform/admin` is a **global PS admin bypass**, strictly broader than an org
  Owner, and misrepresents the real access model. The grant isn't even needed to be let in — the PS
  accepts an aud-bound user token with no roles claim. Flag a human/end-user grant as 🟠 (dev seed —
  prefer seeding an Owner via the real flow, founder-allowlisted) → 🔴 (any non-dev/onboarding
  path). It is legitimate **only** as a last-resort emergency escape hatch (a blocking situation no
  other path can fix): it should be explicit, temporary, and off the default flow — not a standing
  grant. Watch the naming trap: an app's own `admin` app-role usually maps to the PS **`owner`**
  role, not `platform/admin`. `platform/admin` otherwise belongs only to the B2-admin machine
  identity used by out-of-band ops scripts — never to the runtime service identity
  (`platform/service-account`).
- [ ] **B2 specifics (if used):** a **bearer token from a dedicated per-app service identity**
  (not org-scoped), obtained via **private key JWT** (preferred) or client credentials, with a
  **server-side token provider** that **caches and refreshes** before expiry.
- [ ] **(B2)** Each machine token actually **carries** its role — `platform/service-account` for
  the runtime service identity, `platform/admin` only for the ops-script admin identity — in a
  claim the deployed instance reads, matching the IdP's idiomatic model (knowledge base claim
  contract): **Cognito → `scope`**; **ZITADEL/Keycloak → roles** (nested claim — ZITADEL
  `urn:zitadel:iam:org:project:{id}:roles`, Keycloak `realm_access`/`resource_access`). A *grant
  alone is not enough* on the role model — the token provider must **request the roles claim**
  (ZITADEL: `urn:zitadel:iam:org:projects:roles` together with `…:project:id:{id}:aud`; there is
  no `:id:{id}:roles` scope); flag a project-role grant with no roles-claim request as 🔴 (silent
  `403`). Flag **scope-on-ZITADEL** (coercing `platform/admin` into `scope` via a claim-shaping
  Action) as a 🟡 anti-pattern — use roles. Confirm the instance is configured for the matching
  check (`ADMIN_ROLES`/`SERVICE_ACCOUNT_ROLES` vs the `…_SCOPES` equivalents) and, for
  ZITADEL/Keycloak, runs a PS build that reads the nested roles claim.
- [ ] `aud` is handled correctly: the PS validates it **unconditionally** — an empty
  `allowed_audiences` means "token must have **no** `aud`", not "skip". So for any IdP whose
  access tokens carry an `aud` (ZITADEL, Keycloak), `ALLOWED_AUDIENCES` **must** be set to the
  carried audience (ZITADEL: the project id) — 🔴 if a ZITADEL/Keycloak integration leaves it
  empty (→ `403 InvalidAudience`). Only Cognito (no `aud`) leaves it empty.
- [ ] The client's `client_id` is added to the **deployed instance's** `allowed_client_ids`
  — a change in the instance's deployment config (location varies; e.g. accelerator's CF
  infra repo, **per stage**), not this app's repo. Cross-repo coordination check — easy to
  forget, and the top cause of `InvalidClientId`/`403`. List the **end-user OIDC `client_id`**
  for B1 and/or the **service-identity `client_id`** for B2. Where you have access, **verify it
  is actually present** in the instance's config (e.g. accelerator CF-infra: `glab variable
  list` for `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS_{LIVE,PREVIEW}`) rather than assuming.

### 2. Secret hygiene (the credential must never reach users/frontend)

- [ ] Plane-B code is server-only (`import 'server-only'` in Next.js, or equivalent) — 🔴
  if a service credential can reach a client component / the browser bundle.
- [ ] No secret is exposed via a public env prefix (`NEXT_PUBLIC_…`) — 🔴 if found.
- [ ] **No `itemis-on-behalf-of-user-id` in the app or worker runtime.** The PS honors it only
  on an admin token (knowledge base § *Delegation*), so runtime code sending it either holds the
  admin key — 🔴 by the admin-key item above — or sends it on a user/service token and gets
  `403` for every such call (🟠, dead path). If a user is present, forward their token (B1);
  otherwise use the service identity or move the work to an ops script. In an ops script it is
  legitimate, but must be derived only from the script's own trusted input — **never** relayed
  from an app endpoint (open passthrough = 🔴).
- [ ] Secrets are sourced from env/secret store, not committed; deploy wiring does not
  echo secret values into CI logs (and CI variables are Protected/Masked).
- [ ] **Service-identity keys are stored maskable.** A ZITADEL JSON key kept raw in a GitLab
  CI/CD variable (`PLATFORM_*_KEY_JSON` as the *stored* variable) cannot be masked, so any log
  line that prints it — a debug `echo`, `set -x`, a failing tool dumping its env — shows a private
  key in clear text; for the admin identity that is an instance-wide credential. Flag 🟡 and expect
  `PLATFORM_{SVC,ADMIN}_KEY_B64` (base64, one line, Protected + Masked) decoded into the
  `*_KEY_JSON` env var inside the job. A comment justifying "not maskable" is the tell.
- [ ] **Service-identity keys are scoped to the jobs that use them.** A CI/CD variable with
  environment scope `*` reaches every job on a protected branch, including build/test jobs running
  `npm ci` over a full dependency tree. Flag 🟠 an admin key left unscoped (🟡 a service key):
  expect the preconfiguration jobs on `environment: {preview,live}/platform-preconfiguration`
  (`action: prepare`) with the admin key scoped `{preview,live}/platform-preconfiguration` and the
  service key scoped to the deploy environments, one key per stage and identity (🟡 one key shared
  by every stage: a stage's key cannot then be revoked or rotated on its own). "Read ONLY by the … jobs" in a comment is intent, not
  enforcement.
- [ ] **CI/CD variables are self-documenting.** Every variable the integration creates
  (`PLATFORM__MAIL__*`, `PLATFORM__SECRET_STORE__AUTH__*`, service-identity keys, client-id lists)
  should carry a `--description` saying what env var it feeds, its stage/instance, and how to
  rotate it — a masked value shows only `••••••` in the UI, so the description is its sole
  human-readable label. Flag 🟡 a newly-added variable (or a `glab variable set` / provisioning
  script) with no description. Backfilling needs no plaintext: a description-only
  `glab api --method PUT …/variables/<KEY> --field description=…` preserves the value.
- [ ] **If the MR wires the PS instance's secret-store backend** (`PLATFORM__SECRET_STORE__*` in
  the PS infra repo), that stage's `PLATFORM_IMAGE_TAG_*` must be an immutable **`-prod`** tag at
  **PS ≥ 1.6.1** (🔴 if the MR wires the backend without the pin to match). Two floors stack:
  `vault-kv` was not compiled into the production image before **1.6.0**, so a lower pin makes
  `TYPE=vault-kv` an unknown config variant and the server **crash-loops on boot, taking the whole
  shared stage down**; and the camelCase `secret_value` tags landed in **1.6.1**, so on 1.6.0 an
  SDK secret read **silently returns an empty value** instead. A `-dev`/`-stage` tag on a deployed
  stage is 🟡 in its own right (non-prod-only features, drifts from the released build); `latest`
  is 🟡 (mutable → unreproducible).
- [ ] **Local/e2e compose stacks pin immutable image tags too.** The `-dev` channel is mandatory for a
  local PS (the `local-file` secret store and `TLS=none` sink live behind `local-dev`), but the *moving*
  `latest-dev` is 🟡: it makes a local repro irreproducible across machines and lets an upstream push
  break a dev stack or an e2e job on a day nobody changed anything — and the same applies to every other
  `:latest` in the file (object store, OnlyOffice, …). A pinned `minio/minio` or `minio/mc` is 🔴
  regardless: MinIO withdrew anonymous pulls, so the pinned tag fails on any machine without it cached
  (replacement and its traps: knowledge skill, *pinning*). When an MR pins or bumps them, check the two
  mechanical traps: the tag must live **only in the `${PLATFORM_TAG:-…}` fallback inside the two
  `image:` lines**, and the **migrator and server must share one `pull_policy`** since they share one
  tag — one carrying `pull_policy: always` while the other does not lets a stale image migrate the
  schema with one build and serve it with another. Flag any other copy of the tag as 🟡, whether or not
  the MR moved it: a `PLATFORM_TAG=` in an e2e env template read via `--env-file` silently overrides the
  fallback, one in `.env.example` lands in `.env.local` and has no effect at all, and a literal in the
  developer docs drifts. Each is a place the next bump has to find. A stack setup that does not print
  the PS build it brought up (`GET /about`, knowledge skill, *Confirm the serving build*) is 🟡 too: its
  e2e log cannot say which PS a result came from. (curaibo MR !122, !391.)
- [ ] **B2 key enforcement matches its actual use.** If the MR moves the service identity from
  dormant to **active** (the backend now reads data via B2 — e.g. an org-secret store), the
  service-key var must be **mandatory** in the deploy script: a missing key fails the first PS
  call and bricks the app, so the script must `exit 1` when it's unset, not set-it-if-present.
  A deploy script that still treats an now-required key as optional is 🟠; a header docstring
  that documents the key as optional while the script enforces it as required is 🟡 (doc drift).

### 3. End-user OIDC (Plane A)

- [ ] Public **PKCE** client (auth method "none"); **no** `OIDC_CLIENT_SECRET` — its
  absence is correct, not a gap. Flag a client secret on a public client as 🟡.
- [ ] `issuer` / `clientId` sourced from validated env (e.g. `OIDC_ISSUER` url,
  `OIDC_CLIENT_ID` non-empty, `NEXTAUTH_SECRET` ≥ 32).
- [ ] Behind a reverse proxy: `trustHost: true` (or equivalent) set.
- [ ] Required runtime vars are actually validated by the env schema; a var the deploy
  marks **required** but the schema omits (or vice versa) is 🟡 (drift).
- [ ] **ZITADEL: the app type matches where the client runs.** Flag 🟠 a desktop app or CLI registered
  as a Web app without a secret ("Web + PKCE"): it must be Native. Flag 🟠 a single-page app
  registered as Web. The table in `references/idps/zitadel.md` (knowledge base) gives the rule.
- [ ] **ZITADEL, native clients:** a desktop or CLI login with a loopback redirect does **not** need the
  app's Development Mode; ZITADEL accepts any loopback port for a native app. Flag 🟡 Development
  Mode switched on for that reason. It is needed only for a plain-`http` redirect on a web or
  user-agent app (local development); flag 🟠 it on an app a stage's users sign in through.
- [ ] **Native clients: the stored refresh token is bound to its issuer and client id.** Flag 🟠 a
  desktop or CLI app that keeps a refresh token without the issuer and client id it was issued
  for, and so finds out about a build switch (preview build vs signed release: different per-stage
  clients) or an instance move (itemis-accelerator-cf-infra#5) only from the refresh grant's
  refusal. The refusal code varies (prism.app!657: ZITADEL answered `invalid_request`, the app
  handled only `invalid_grant`), so a handler keyed on one code leaves the stale token in the store
  and every check fails. Expect the binding checked locally before any refresh, the token dropped on a
  mismatch, and the refusal's `error_description` logged with its code. Flag 🔴 an issuer or client
  id hard-coded in source: both change per stage and per instance move. Knowledge base § *Native
  clients*.
- [ ] **Native clients: refreshes are serialized across processes.** With rotation, two processes
  on one token store (app, local server, MCP server) that refresh at once spend the same
  single-use token. Flag 🟠 a refresh with no cross-process lock, or one whose lock is taken over
  sooner than a refresh can take. Flag 🟡 a sign-out that waits for that lock as long as a refresh
  does.
- [ ] **ZITADEL:** the login app's **Access Token Type is JWT**, not Bearer/opaque — the PS does
  stateless JWKS validation and can't decode an opaque token (→ `403`/`Invalid token`). Flag
  Bearer/opaque as 🔴.
- [ ] **ZITADEL:** no reliance on a token **`scope`** claim for user-plane authz — ZITADEL access
  tokens carry **no `scope`**, so user-scoped calls must authorize from **org membership**, not a
  `user_scopes` gate. Flag a design that expects `openid`/scopes to gate ZITADEL user tokens as 🟠
  (will `403 NoValidScopeOrRole`).
- [ ] **ZITADEL:** `allowed_audiences` is understood as **load-bearing**, not as one gate among
  several. Because no ZITADEL token can satisfy `user_scopes`/`user_roles`, the enforced `aud` is
  the *whole* user-plane gate — removing it `403`s every user-plane call at once, machine and human
  alike. Flag a deployment that enforces an audience without saying anywhere that it is the only
  gate as 🟠 (invites a later "cleanup"). A machine token's `openid` scope is **not** a second leg:
  it only decides whether an `id_token` comes back and never reaches the access token, so requesting
  it or not is invisible to the PS.
- [ ] **ZITADEL:** if the app reads `email`/`name` off the **ID token** directly (NextAuth
  `jwt`/`session` callback, an invite/login guard, etc.), the login app enables **ID Token Userinfo
  Assertion** (`idTokenUserinfoAssertion: true`) — ZITADEL omits profile/email from the ID token by
  default and serves them only from the userInfo endpoint. Flag an ID-token email/name consumer with
  the assertion off as 🟠 (silently empty identity; not a `403`).
- [ ] **Refresh under concurrency is de-duped.** With refresh-token **rotation** (ZITADEL,
  and any IdP that rotates), the first `refresh_token` grant invalidates the old token — so
  parallel callers racing on the **same** token (multiple RSCs / server actions in one
  navigation) all but one get a `400`. Flag a refresh helper with **no in-flight de-dup**
  (e.g. `Map<refreshToken, Promise>`) as 🟠 — it surfaces as console errors / failed loads on
  any page that fires several PS calls right as the token expires.
- [ ] **Failed refresh short-circuits.** Once the `jwt` callback sets
  `token.error === 'RefreshTokenError'`, the next call must **not** retry the (now dead)
  refresh token — guard the refresh branch with `token.error !== 'RefreshTokenError'`. Flag an
  unguarded retry as 🟠 (hammers ZITADEL every request, never recovers). Callers should treat
  the error as "re-authenticate" (redirect to sign-in), not throw an unhandled server error.
- [ ] **A dead session is treated as logged-out at *every* site that reads the session — not just the
  middleware.** A `RefreshTokenError` session is **still a truthy object** (`session.user` populated,
  only `session.error` set). Surfacing the error and checking it in the middleware is necessary but not
  sufficient: **every** other place that branches on the session must apply the same
  `session.error !== 'RefreshTokenError'` predicate, or two guards disagree and the failure gets worse
  than the original 403. Concretely, flag as 🔴 if either exists:
  - a **redirect-on-session** layout/page (e.g. "already logged in → `/dashboard`") that tests only
    truthiness → it ping-pongs against the middleware's sign-in redirect → `ERR_TOO_MANY_REDIRECTS`;
  - a **jwt-callback identity-resolution** block (`getCurrentUser` etc. with the in-hand token) with no
    `RefreshTokenError` guard → it calls PS with the expired token on every `auth()`, and each redirect
    hop is another `auth()` → a PS `403` storm at request rate;
  - a **client component branching on the session hook's `status`** (`next-auth/react`'s
    `useSession()`) with no `data?.error` test → `status` is derived from the session **object** alone
    (`session ? 'authenticated' : …`) and never consults `error`, so a dead session reads as
    `'authenticated'` in the browser. Check this **hardest when the app got the first sub-bullet
    right**: a sign-in layout that correctly declines to redirect a dead session away is precisely what
    puts that session in front of client components written on the assumption that an authenticated
    visitor never renders the sign-in page. The tell is a component whose doc argues it is safe on
    `/sign-in` "because there is no session there". (curaibo #167 / MR !153.)
  The fix is one predicate for "is this session alive?" applied uniformly. A design that only stops
  retrying but keeps serving the request forwards the same expired token on every request → permanent
  `403` with **no way to log out** short of clearing cookies.
- [ ] **Cached session claims are validated for *existence*, not just shape — at one boundary, and on
  every entry surface.** The token caches `tenant_id`/`organization_id`/PS-user-id/`app_role` by design
  (§7), which makes it a snapshot of a store that can move under it: a deleted tenant, an org removed at
  PS, or a **dev DB reset under a live cookie**. Flag 🟠 a tenant/org guard that only checks the claim's
  **format** (a UUID regex, a non-empty string) and then hands it to a tenant-scoped write: the write
  fails deep in the handler with the ORM's "record not found" (Prisma `P2025`) and surfaces as an opaque
  500 / crashed SSR render rather than "sign in again". Expect three things and flag each miss:
  (a) an existence check at the **trust boundary** — one PK lookup in the tenant middleware — rather
  than per-write patches; (b) writes that treat "no row" as a **branch**, not an exception
  (`updateMany` → `count === 0`, not `update` → `P2025`) — note that under RLS the same error also
  means "another tenant's row"; (c) the **other entry surfaces covered**: a middleware protects oRPC/API
  procedures but **not server actions and not SSR page/layout renders**, which read the session with no
  middleware in front — flag a fix applied only in the middleware as 🟠 (incomplete). And check the
  **error code agrees across sites**: a middleware rejecting a vanished tenant as `UNAUTHORIZED` while a
  handler answers `NOT_FOUND` for the same cause is 🟡 — two client behaviors (re-login vs. "not
  found") off one condition, and once the middleware runs first the handler branch is dead code except
  for the TOCTOU sliver, so nothing will surface the disagreement. Same rule as the `RefreshTokenError`
  item above: one predicate, one code, everywhere. (curaibo #140 / MR !122.)
- [ ] **A change that unifies two error codes carries two follow-on obligations — check both.** Don't
  offer these as alternatives to the unification; they are consequences of it, and a reviewer who
  treats them as optional gets a clean-looking change that breaks later.
  (a) **The now-redundant branch says why it survives.** Once both sites throw the same error, the
  handler branch reads as dead code, and the next reader may delete it (removing the only guard on the
  race) or wire client behavior to it. Expect a comment naming it the TOCTOU sliver; flag its absence
  🟡. (b) **The shared error factory lives in a dependency-free module.** Flag 🟡 a pure error factory
  exported from the *middleware* file: that module also imports the auth runtime and DB client, so
  every consumer wanting just the factory inherits the whole graph. The tell is in the diff — unit
  tests that already mocked the procedure builder suddenly need a fresh `vi.mock('@/auth')` (or
  equivalent) to import at all. That mock is load-bearing, not incidental, and each future adopter
  pays it again. The factory returns an object and needs nothing at runtime, so it belongs in a leaf
  module the middleware imports like everyone else.
- [ ] **Recovery from a broken session is local-only — it must not go through `end_session`.** The
  RP-initiated-logout item below is about the sign-out a *user* asks for. When the **app** invalidates a
  session it has just proven broken (stale tenant, dead refresh), routing that through the IdP is wrong
  in both directions: the identity is fine, so ending SSO destroys a silent re-login for no gain — and
  it can **fail outright**, because after an environment reset (DB *and* IdP) the `id_token` was signed
  by a WebKey the IdP no longer holds, so ZITADEL rejects the `id_token_hint` (`Errors.WebKey.NotFound`)
  and strands the user on a raw IdP error page — a worse dead end than the crash being fixed. Flag 🟠 a
  system-initiated invalidation that redirects to the full logout route; expect a **dedicated
  local-only route** that clears the cookies and redirects to sign-in. It must still return a
  `NextResponse` and clear every session cookie the browser sent (chunks, `secure` matching
  `__Secure-`) — the same block as the logout route, which is the natural thing to share. Do **not**
  flag the inverse: the invite-only-notice exit (below) genuinely needs `end_session`, because there the
  user must return as a *different* subject. (knowledge base § *Two sign-out paths*.)
- [ ] **A session-revocation denylist is not keyed on `jti`.** With `session.strategy: 'jwt'` a logout
  only deletes a cookie, so the correct fix for post-logout **cookie resurrection** is a server-side
  denylist the `jwt` callback consults. Flag 🔴 when the handle is `jti`: `@auth/core`'s `encode()` ends
  with `.setJti(crypto.randomUUID())` unconditionally, so the id minted in the callback never reaches the
  cookie and rotates on **every** re-encode — the resurrected token therefore carries a `jti` nobody
  revoked, and the mechanism fails in exactly the scenario it was built for. Expect a **non-reserved**
  claim (`sid`), minted in the `account` branch, with `account` exempt from the check. Two tells that the
  bug is present and unnoticed: the design comments assert the handle is "stable across re-encodes", and
  the tests call the `jwt` callback directly with a hand-built token literal plus a mocked denylist —
  which asserts the premise it also supplies. Ask for one round-trip test through the library's real
  `encode`/`decode`. Do **not** accept an `iat`-based logout marker as the fix on its own: a re-encoded
  token carries a fresh `iat`, so the marker cannot close this race in principle (it is fine as a second
  line of defense). (knowledge base § *Deleting the cookie is not revoking the session*.)
- [ ] **Work added to the `jwt` callback is priced per request, not per session read.** `auth()` runs
  the `jwt` callback, and a Next.js middleware/proxy that calls `auth()` to gate protected routes runs it
  on **every** gated request — API routes included. Flag 🟡 a DB/PS call newly introduced there whose
  comment or MR description claims it costs nothing in steady state ("only on session reads", "never per
  API request"); the claim is usually inverted. An indexed primary-key lookup is normally acceptable —
  the defect is the unexamined claim, so ask for the call site of `auth()` to be checked rather than for
  the lookup to be removed.
- [ ] **After provisioning, the session is updated directly — not via a bare `update({})`.** A
  signup / accept-invite action that creates the local user should set the new session fields directly
  from the provisioning result (`update({ user: {…} })`). Flag `update({})` (which re-runs the
  jwt-callback PS resolution) as 🟡 — a second PS round-trip on a marginal token can hang and stall the
  post-signup redirect, leaving the org created but the session half-set.
- [ ] **Nothing reads the session cookie by its exact name.** Auth.js splits a session over
  about 4 KB into `authjs.session-token.0`, `.1`, … (and `__Secure-` in production), and a session
  crosses that size as soon as the IdP project gains an application, such as the MCP proxy's.
  Flag 🟠 a middleware, edge guard or test that checks `authjs.session-token` (or
  `next-auth.session-token`) literally instead of the base name plus its `.N` chunks. (knowledge
  base § *MCP clients — a second frontend*.)
- [ ] **Server-action PS calls read the token from the mutable `cookies()` store, not request
  `headers()`.** NextAuth persists a refreshed access token to the cookie only on the **response**, so
  a read within the same server action via immutable `headers()` still sees the **expired** token
  (→ PS `403 ExpiredSignature`). Flag a token resolver that reads the original request headers as 🟠.
- [ ] **Logout is RP-initiated (`end_session`).** Clearing the NextAuth/session cookie alone
  leaves the IdP SSO session alive → the next login silently re-issues tokens with no prompt.
  Flag a logout that only drops the local cookie as 🟠; it must also redirect to the IdP
  `end_session` endpoint, and be triggered by a **full-page navigation** (not a client-side
  `signOut()`/`<Link>`, which skips the GET to the route handler + the cross-origin redirect).
  Two failure modes that make the redirect die silently: (1) the `post_logout_redirect_uri`
  must be **registered** on the IdP client for **every** environment; flag a missing
  registration as a deploy prerequisite. Registration is an **exact string match** (unlike the
  looser callback redirect_uri matching), and `URL.origin` is always slash-free — so the
  registered value must have **no trailing slash** (`https://app`, not `https://app/`); a
  mismatch silently fails the logout. (2) The route must **not** derive that URI from
  `new URL(request.url).origin` — `/api/auth/*` is usually excluded from the host-normalizing
  middleware, so behind CF's Go Router `request.url` carries the internal `:8080` and the
  emitted origin matches no registered URI; flag it as 🟠 and recommend the app's **canonical
  public-origin var via a shared helper** (the same value metadata/sitemap/links use). (3) Pick
  the right var: it's conventionally a `NEXT_PUBLIC_*_URL`, **not** `NEXTAUTH_URL`/`AUTH_URL`
  (auth-specific, mostly optional with `trustHost`). But `NEXT_PUBLIC_*` is **inlined at build
  time** — flag 🟠 if it's only set in the runtime manifest/env (undefined server-side → origin
  falls back to localhost); on a CI-built, non-Vercel host it must be set in the **build** step,
  per environment. (4) The route reads it via `process.env`/the helper, **not** a whole-schema
  env validator (`@t3-oss/env-nextjs` & co.): such a wrapper validates the **entire** env at
  import, so a narrow route that is its only runtime consumer 500s (`Invalid environment
  variables`) when any unrelated required var is absent — flag a validating-env import in a
  logout/auth route as 🟠.
- [ ] **The `id_token_hint` is actually populated — the three-part plumbing.** `end_session` only
  terminates the IdP SSO session if it receives the user's `id_token` as `id_token_hint`; without it
  the IdP keeps the SSO session (or shows a confirm prompt that never fires in a redirect flow) → the
  next login is waved through silently. Three places this breaks, each 🟠: **(a) not persisted** —
  NextAuth drops the `id_token` by default, so it must be saved in the `jwt` callback
  (`token.id_token = account.id_token`) and typed on the `JWT`; keeping only `access`/`refresh` (for
  Plane B) is not enough. **(b) read after `signOut()`** — `signOut()` deletes the session cookie, so
  the route must read the `id_token` **before** calling it (afterwards `getToken()` returns null and
  the hint is silently absent). **(c) `secureCookie` guessed from an env var** — on CF the router
  terminates TLS, so the session cookie is `__Secure-`prefixed and `getToken({ secureCookie })` must be
  told so, or it reads the wrong cookie name and returns null → no hint. Flag
  `secureCookie: (process.env.NEXTAUTH_URL ?? '').startsWith('https://')` as 🟠 **even though it looks
  like the fix**: Auth.js v5 reads `AUTH_URL`/`trustHost`/`X-Forwarded-*`, so `NEXTAUTH_URL` is often
  unset or divergent behind the proxy and the guess flips to `false` on a TLS deployment. It must be
  **derived from the request** —
  `allCookies.some(c => c.name.startsWith('__Secure-authjs.session-token'))` — which is
  env-independent and also matches Auth.js **chunked** cookies (`…session-token.0`, `.1`, … for large
  tokens), which a fixed base-name comparison misses. The same derivation belongs in the Plane-B1
  token resolver (`getPlatformUserToken()`), where the env guess costs more than a failed logout:
  `getToken()` → null → PS calls go out unauthenticated → 401/403 across the app. Keep `client_id` as a
  fallback param for the mock-login case where there is no id_token.
- [ ] **The logout route returns a `NextResponse`, and clears the session cookies explicitly.** In an
  App Router route handler, the cookie mutations `signOut()` queues through `next/headers` are flushed
  **only onto a `NextResponse`**; a hand-built `Response.redirect(...)` drops the `Set-Cookie` headers
  → the session cookie survives → the user is still logged in even after the IdP SSO session was
  terminated. Flag `return Response.redirect(…)` in a logout handler as 🟠. As a safeguard the route
  should also clear the session cookies on the response itself, and two details decide whether that
  clear actually lands: iterate the cookies the browser **actually sent** (a fixed base-name list
  misses the `.0`/`.1` **chunks**), and set `secure` to match the `__Secure-` prefix — a browser
  **rejects** a `Set-Cookie` that clears a `__Secure-` cookie without the `Secure` attribute, so the
  cookie silently survives behind TLS. (curaibo `src/app/api/auth/logout/route.ts` + `auth.config.ts`
  is the worked example; MR !100 / #99 is the incident.)
- [ ] **The host-normalizing middleware fixes the forwarded *headers* and never rewrites
  `req.url`.** Non-auth routes behind CF's Go Router rely on a middleware helper (e.g.
  `withPublicUrl`) that sanitizes `x-forwarded-host`/`-port` so next-intl's redirect `Location`s
  (the sign-in redirect / `callbackUrl` of the end-user plane) carry the public host, plus a
  companion (e.g. `getPublicOrigin`) that hands `proxy.ts` a clean origin. Bugs to flag as 🟠:
  (1) **`req.url` gets rewritten to the public host.** The internal socket is `0.0.0.0:8080`;
  rewriting `req.url` makes next-intl's internal rewrites (e.g. `/sign-in` → `/de/sign-in`) look
  cross-origin, so Next turns them into redirects → `ERR_TOO_MANY_REDIRECTS`. The helper must
  correct **only the headers**. (2) **next-intl builds redirect `Location` hosts from the
  `x-forwarded-host` *header*, not `req.url`** — so computing a clean host isn't enough; the helper
  must `headers.set('x-forwarded-host', cleanHost)` **and** `headers.delete('x-forwarded-port')`
  (CF sends `x-forwarded-port: 8080`, which next-intl uses as a port fallback and would re-leak).
  (3) **Host validation uses the wrong trust anchor.** The internal host is `0.0.0.0`, so it is
  **useless** as a compare base — validate the forwarded **hostname** against an **allowlist** of
  known public hosts (the CF routes from `manifest-*.yml`) plus the canonical env hostname
  (`NEXTAUTH_URL`/`NEXT_PUBLIC_*_URL`); a non-listed host is replaced by the canonical host, never
  reflected. **Port handling (open-redirect hardening + local dev — get this rule right, don't
  over-strip):** the only trusted port is the canonical env port, applied **only** when the
  resolved host *is* the canonical host — so the local Docker-Compose / dev-container host keeps
  its port (`localhost:3000`, required for the Next.js Server-Action CSRF check), while a
  client-injected port on a static prod host (`preview.curaibo.app:6666`) or CF's internal `:8080`
  is dropped. Do **not** flag preserving the canonical dev port as a bug — that is intended.
  (4) **Proto handling — the same client-influence + open-redirect rules apply to
  `x-forwarded-proto`.** Two bugs, both 🟠: **(a)** the forwarded proto is fed **raw** into a
  `new URL(`${proto}://…`)` — a malformed value (e.g. `x-forwarded-proto: "ht tp"`) throws
  `ERR_INVALID_URL`, and because the helper runs at the top of the middleware with no try/catch it
  then **500s every request**; accept the forwarded proto **only** when it is exactly `http`/`https`,
  else fall back to the env scheme. **(b)** the forwarded proto is allowed to override the scheme of
  the **canonical host** — a client `x-forwarded-proto: http` then **downgrades** the prod origin
  (`https://…` → `http://…`) that `proxy.ts` builds its redirects/`callbackUrl` on; anchor the
  canonical host to its **env** scheme and never let the client override it. Both are easy to
  reintroduce when a refactor collapses separate proto/host helpers into one `new URL()` call.
  Curaibo `src/lib/public-url.ts` is the worked example (a single `resolvePublicUrl` resolver
  feeds both `withPublicUrl` and `getPublicOrigin`, covering host, port, and proto).
- [ ] **On an invite-only app, the anonymous surface offers no register path.** Self-registration is
  **on** at the IdP (invitation-accept needs it) and is org-wide, so the rule can only be enforced
  app-side — and reviewers check the server guard while the **navbar / `/sign-up` / sign-in CTA** go
  unread. Flag a public "Register" CTA as 🟠 even when it merely redirects to sign-in: it advertises
  what the product deliberately does not offer, and every path it does reach is an
  **unauthenticated write into the shared IdP org** (spam accounts, GDPR records). The register CTA
  belongs **only** on the invitation entry, gated on the `callbackUrl` pointing at the invitation claim route.
- [ ] **Intent is passed to the IdP with `prompt` — and only where it is earned.** With NextAuth,
  `signIn()`'s **third** argument goes verbatim into the authorize request. Expect `prompt=login` on
  the invitation entry (an invitee who already has an account must not slip into registration),
  `prompt=create` on the register CTA, and **no `prompt` at all** on the everyday path. Flag a
  blanket `prompt=login` on ordinary sign-in as 🟠 — it silently kills SSO across the IdP's other
  apps — and a `prompt=create` reachable without an invitation as 🟠.
- [ ] **A sign-in page that forwards to the IdP by itself keeps an escape hatch.** Skipping the
  one-button interstitial is fine (GitLab's `omniauth.auto_sign_in_with_provider` is the precedent),
  but flag 🟠 if the page becomes unreachable: it still hosts the **error banner** (`pages.error`
  usually points at it), the **invitation branch**, and the **dev-mock login**, and the E2E helper
  needs the button. Expect a documented bypass (`?auto=false`). Check the forward **replaces** its
  history entry — where a canceled login lands is decided by browser history, not by app routing
  (ZITADEL Login v2's "Back" is a plain history step; no OIDC error reaches the app), so a forward
  that pushes leaves Back cycling into the app's own gate.
- [ ] **A login that outlives the PKCE cookie is recovered without keying on a library internal.**
  Auth.js's verifier cookie lives 15 minutes, while an invitee's registration plus e-mail
  verification takes longer, so the callback arrives with a valid `code`, no verifier and
  `error=Configuration` (knowledge base § *The app's half of a login expires after 15 minutes*). Flag
  🟡 a sign-in page that can only show a generic technical error for this case. When the MR adds the
  recovery, flag 🟠 a preemptive check in front of Auth.js that treats the **absence** of a
  hard-coded `authjs.pkce.code_verifier` name as "expired". If that name stops matching (a beta
  bump, a `cookies` override), every callback is treated as expired and no login can complete.
  The unit tests construct the cookie by the same constant and mock `handlers`, so they cannot see
  this. Expect the rewrite to run **after** Auth.js, on a response that is already the
  `error=Configuration` redirect, keeping Auth.js's `Set-Cookie` headers. Otherwise expect a
  contract test that reads the cookie name from an unmocked sign-in POST. Also flag 🟡 sign-in
  buttons that stay enabled while `signIn()` is in flight: a double click starts two authorization
  requests, and the second verifier cookie overwrites the first. (curaibo !294.)
- [ ] **`end_session` without an `id_token_hint` has a defined outcome.** The previous item covers
  the hint being *populated*; this one covers the case where there genuinely is none (mock login, a
  session that predates the capture fix). Flag `if (idToken)`-style logic that simply omits the
  parameter and redirects anyway as 🟠: ZITADEL then renders its account picker — "No accounts
  found", a screen with no way back — instead of honoring `post_logout_redirect_uri`. The route must
  end the local session and land on the public page itself, and log a warning.
- [ ] **The invite-only / onboarding notice can be left.** Every route a tenant-less user reaches
  redirects back to it, and re-login does not help: the IdP SSO session is still valid, so a fresh
  authorize returns the **same** subject without prompting. Flag a notice whose only exit is the
  browser's Back button as 🟠 — it needs a first-class sign-out that ends **both** sessions, as a
  **full-page** navigation (not `next/link`, which won't follow the app → IdP → `post_logout_redirect_uri`
  chain). A dashboard-header logout does not count: this user has never reached the dashboard.
- [ ] **The invite `app_url` is the claim-page URL with `{orgslug}` (PS ≥ 1.8.0).** Flag 🔴 an
  `app_url` carrying `{invitationid}` or any other placeholder, or lacking `{orgslug}`, against a
  1.8.0 PS: every `createInvitation` / `renewInvitation` fails with `400 INVALID_APP_URL_TEMPLATE`.
  Flag 🔴 the reverse too — a claim-page `app_url` on a stage whose PS is below 1.8.0, where
  `{orgslug}` is mailed unsubstituted. Expect the claim page to sign the visitor in, match
  `getInvitations` on `organization_slug`, and accept by invitation id; flag 🟠 a claim page with no
  answer for "no invitation for this organization" (the visitor signed in with another address).
- [ ] **The invitation deep link is pinned by a test that can actually see it.** The PS mails
  the claim link (`…/invitation/<orgslug>/claim`), the app carries it through sign-in as its own `?callbackUrl=` query
  parameter, and NextAuth carries it to the IdP as the `redirectTo` **option** — which the client
  renames to `callbackUrl` in the POST body. That last hop is an *unreleased internal* on
  `next-auth@5.0.0-beta.*`: a beta bump changing it would land every invitee on `/dashboard` instead
  of the claim route. A unit suite that does `vi.mock('next-auth/react')` cannot see it — it
  compares the object handed to a `vi.fn()`, never a request — and an E2E assertion on the
  *incoming* `?callbackUrl=` is testing the app's own parameter, not the wire. Flag as 🟡 when the
  only coverage is mocked: what is missing is one contract test running the **unmocked** client
  against a stubbed `fetch`, asserting the posted field. Verify such a test by mutation — patch the
  library to post the other name and watch it fail; a green run proves nothing about what it catches.

### 4. Client implementation

- [ ] Uses the generated **`@itemis-solutions/platform-client-sdk`**, not a hand-rolled
  `fetch` client or hand-maintained types — flag a bespoke client as 🟠 (redundant,
  drift-prone) with a recommendation to adopt the SDK.
- [ ] Auth injected via `Configuration.accessToken` (resolver) for bearer, not a
  `Configuration.headers` entry with `x-api-key`.
- [ ] `Configuration.basePath` comes from configuration/`VCAP_SERVICES`, not a hardcoded URL.
- [ ] Per-request `on-behalf-of` is passed **per call** (`onBehalfOfUserId` is a declared
  parameter on every operation) — not baked into the shared `Configuration.headers`, where
  one user's delegation would leak into every other request in the process.
- [ ] **No leftovers from the retired generator.** `OpenAPI.BASE` / `OpenAPI.TOKEN` /
  `OpenAPI.HEADERS` and static `XService.method()` namespaces come from
  `openapi-typescript-codegen` and no longer exist — the SDK exports `Configuration` plus
  `*Api` classes. Such code doesn't compile against a current SDK; flag 🔴 with the
  `Configuration` form (knowledge base § *The generated client SDK*).
- [ ] **The `{ data }` envelope is unwrapped once, in the facade** — not re-unwrapped (or
  forgotten) at each call site.
- [ ] **`ResponseError` handling clones the response before reading it.** The body is unread
  and single-use; `await err.response.json()` in one branch leaves nothing for another.
  Status must be preserved — call sites branch on it (409 conflict, 404 vs 410).
- [ ] **No bare `catch {}` around a PS call.** A swallowed error hides contract drift
  indefinitely: a revoke that 404s because the key changed underneath looks exactly like a
  successful revoke. Graceful degradation is fine — silent degradation is not; require at
  least a log line. Flag 🟠 when the swallowed call has a side effect the app then reports as
  done.

### 5. Cloud Foundry transport

- [ ] Backend s2s calls use the **internal** `VCAP_SERVICES.<svc>.credentials.url`
  (`apps.internal`); `public_url` only when a call must escape CF — flag s2s over
  `public_url`/hardcoded host as 🟡.
- [ ] The CUPS + network policy are provisioned via `cloud-foundry-shared-service-consumer`
  (not reinvented here); if missing, note it as a prerequisite.

### 6. Decision record

- [ ] **Each adopted PS-owned concern is backed by a decision ADR** (Status: Proposed until the
  migration ships) — one per concern the change introduces or modifies:
  - **auth** (any non-trivial Plane-B choice) → `adr-NNN-platform-service-auth-<idp>`
  - **secret management** (if the app holds per-tenant secrets — §2) → `adr-NNN-secret-management`
  - **RBAC** (if the app adds fine-grained authz — §8) → `adr-NNN-rbac-on-platform-service`
  - **subscriptions** (if the app sells plans — §10) → `adr-NNN-subscriptions-on-platform-service`

  If a **relevant** ADR is absent, flag 🟡 and recommend creating it: the `platform-service-integration-planning`
  skill emits these as the primary trigger-point, and `platform-service-integration-scaffold` ships a
  template for each (`templates/adr-*.md`). Don't flag an ADR for a concern the app doesn't touch —
  an app with no secrets and no fine-grained authz needs only the auth ADR.

### 7. State ownership (don't mirror PS-owned identity, membership & role)

The Platform Service is the system of record for the principal model: it owns users/identity
and **profile** (keyed by `subject_id`, enriched from the IdP userinfo endpoint), and it owns
organizations, memberships and each member's **role** (`role_fqn`). See the knowledge base
§ *State ownership*.

- [ ] **The app doesn't treat a local mirror of PS-owned state as the source of truth.** An app
  that keeps its own users/orgs/roles table and reads **identity/profile** (email, name) or
  **role/membership** from that mirror — instead of from PS (`getCurrentUser`,
  `getMembersOfOrganization`, `getOrganizationMember` → `role_fqn`) — drifts out of sync. Flag
  reading **role/membership** from a local mirror as 🟠 (drift-prone; authz decided on stale
  data); re-storing **profile** (email/name) PS already enriches as 🟡 (redundant).
- [ ] **A local user row is legitimate only as an RLS/FK key — and that key should *be* the PS
  user id.** An app running its own row-level-security multi-tenant DB legitimately needs a stable
  user key. Prefer using the **PS user UUID directly** (composite `(tenant_id, ps_user_id)` for
  multi-tenant), *not* a minted local surrogate + a stored `subject_id` + a translation layer. A
  local `role`/`email`/`name` copy is a finding even when framed as a "cache" (🟠 role, 🟡
  profile); caching those in the session/JWT then forces defensive "don't clobber on a transient
  error" guards that exist *only* because of the redundant mirror — the guard is a symptom, not the
  fix. (curaibo #51 is the reference: composite PK `(tenant_id, user_id)` = PS UUID, no surrogate,
  no subject_id column, no role/email/name.)
- [ ] **Identity is displayed as name + `@handle`, never email (RGPD).** Flag UI that surfaces a
  member's email to identify them 🟡 — use `name` + `@`+`MemberResponse.identifier` (the handle);
  honor `email_public`/`name_public`. Avatars should default to the PS `picture` (OIDC image).
- [ ] **`app_role` is resolved from PS once per login and cached in the token — not per request,
  not from an IdP claim.** Flag per-request `getOrganizationMember`/role calls on the RBAC hot path
  🟠 (latency/coupling), and reading the role from an IdP roles claim 🟠 (wrong source of truth).
  The resolution must not null a previously-good cached role on a transient PS error.
- [ ] **A persisted PS handle is named after what it is, and every join uses that same key.**
  The legitimate exception to "don't mirror" is a *handle* — one PS id the app stores to address
  a PS object later. It carries two obligations. **(a) The column name must match the id.**
  `createInvitation` returns a `MemberResponse`, so a column fed from it holds a `member_id`; if
  it is called `platform_invitation_id`, the next reader will join the accept-link token against
  it. **(b) Every code path must key on the same value.** Flag 🔴 a comparison between two
  *different* PS identifiers (accept-link token vs stored `member_id` is the worked example):
  such a join never matches, and because "no row" is a legal outcome, nothing throws — a
  revocation check silently passes and a status column is silently never written. Grep for
  every read of the column and check they agree; a type checker cannot, since both are `string`.
- [ ] **Recovery from PS/local drift re-resolves from PS — it must not trust the stored handle.**
  When the app reconciles a divergence between its local row and a PS-owned object — the worked case
  is `createInvitation` returning **`409`** because an earlier revoke never completed at the PS, so a
  pending invitation lingers there while the local row reads "revoked" — flag 🟠 a recovery that looks
  the object up by the **stored** `platform_member_id`. The premise of the recovery is that local
  state is untrustworthy, so keying on it is circular: it silently finds nothing in exactly the case
  it exists to handle. Expect a re-resolve from PS (`getMembersOfOrganization` → filter
  `type === INVITATION` → match `identifier`, which is the invitee's **email** for invitation
  members), a **case-insensitive** comparison (the PS treats `Foo@x.de` and `foo@x.de` as one
  invitee), and a retry **bounded to one attempt** — an unbounded retry against a `409` loops. Check
  two follow-through items in the same change: the **local mirror is reconciled** (a replaced PS
  invitation must not leave a stale row beside the fresh one), and any **optimistic client cache**
  matches the new semantics — a cache update that *prepends* encodes append-only, so against a
  replace-semantics action it renders two entries for one invitee until a refetch (🟡, no server-side
  symptom). (curaibo #123 / MR !124.)
- [ ] **On PS ≥ 1.6.1 the authenticated user's PS id *is* the `member_id` of their pending
  invitation** (PS adopts the pending user row by email and keeps its UUID), so an app that
  reconciles an invitation on the accept path already has the key and must not persist a second
  one.
- [ ] **A dev/mock double must not merge two distinct PS identifiers into one value.** Apps keep
  an offline mock of the PS; when that mock reuses a single UUID for what PS models as two ids
  (invitation token *and* `member_id`; user id *and* member id), both the right and the wrong
  key work locally, so a mis-keyed call passes every local test and every mock-based unit test
  and only fails in an environment with a real PS. Flag 🟠 — and note that mock fidelity is
  worth a test of its own (assert the two ids differ), because the whole point is that no other
  test can see the difference.
- [ ] **Query/RLS changes ship with at least a thin real-DB integration test — mocks don't count.**
  The changes this section drives (composite `(tenant_id, ps_user_id)` keys, RLS policies keyed on
  the PS UUID, queries filtering/joining on it) fail in ways a **mock-based unit test and `tsc`
  both pass**: wrong Prisma relation/model names, invalid relation filters, and GUC-based-RLS
  cast footguns are DB-behavior and query-construction bugs, invisible to a suite that stubs the DB
  client. Flag 🟠 an MR that adds/rewrites such queries or policies with **only** mock-based tests —
  require a thin integration test against a migrated throwaway DB (`prisma migrate deploy`, gated on
  a `DATABASE_URL_TEST` env so it skips locally / runs in CI) that executes the *real* queries. For
  RLS specifically, connect as a **non-superuser** role (a superuser bypasses RLS, so a superuser
  connection makes the test green regardless). (curaibo #51 aftershock is the reference: the
  `task_assignees`→`curaibo_task_assignees` rename, an invalid `entity_tags` relation filter, and an
  unguarded `current_setting(...)::uuid` RLS cast all passed mocks + type-check and only a real-DB
  test caught them.)

---

### 8. Authorization model (don't reinvent PS's permission/role engine)

Only when the change adds/modifies **authorization** beyond the coarse role gate. The PS is a
full RBAC engine — organization/resource **permissions**, organization/resource **roles**,
**preconfiguration** (apps register their own catalog), and **check endpoints** — see the
knowledge base § *Authorization model*.

- [ ] **The app doesn't ship a parallel permission stack.** Flag 🟠 an app that introduces its own
  permission **catalog constant** + a **role→permission table** + **local check logic**, using PS
  only for the coarse `role_fqn`, when those capabilities map onto PS **organization/resource
  permissions + roles** (registered via `/preconfiguration/*`) and the PS **check endpoints**
  (`check_for_user_in_organization` / `_on_resource`). It's a second authorization source of truth —
  drift-prone, and invisible to other PS-integrated apps and the PS's own UIs. (curaibo #21/!47 is
  the reference anti-pattern; #66 / MR !50 / ADR-005 the fix.)
- [ ] **The permission catalog is actually registered somewhere that runs.** A preconfiguration
  script that exists, is tested, and is wired into no deploy step registers nothing — and because
  a fail-closed authority denies on *"FQN unknown"* exactly as on *"not granted"*, nothing fails
  visibly. Flag 🔴 when the change adds catalog entries without a deploy step (or a documented,
  owned ops run) that applies them, and 🟠 for a mock-mode early return that exits `0` on any
  invocation other than the dev chain — a command that prints "skipping" and succeeds is
  indistinguishable from one that worked. Verify by reading `/preconfiguration/*` for the app's
  namespace, not by re-running the script.
- [ ] **No local branch short-circuits the PS check.** `if (role === 'admin') return true`, a
  per-tenant override consulted first, a "we know this is allowed" cache — each splits the
  decision point and is invisible. Worst when it covers the *most privileged* role, which then
  never exercises the PS path and so cannot report a PS-side failure. Flag 🟠 unless the PS
  demonstrably cannot express the concept yet **and** the code names the issue that retires it.
- [ ] **Binding onto the built-in org roles is a deliberate choice, not a default.** Registering
  `app:*` FQNs onto `owner`/`maintainer`/`member` grants them to **every** org on the instance,
  including ones unrelated to the app. Namespace-safe reconcile prevents destroying *other*
  consumers' grants but not this. Flag 🟡 and ask whether the app should own its own roles
  (supported and intended, `pltf:*` permissions included) — noting the real cost is migrating
  existing memberships, which is cheapest at low tenant counts.
- [ ] **An app that owns its roles puts the creator on its role at creation.** Expect `roleFqn`
  (the app's admin role) on `createOrganization`, which needs PS ≥ 1.7.0. Flag 🔴 a switch from
  `owner` to the app's role *after* creation: from PS 1.8.0 on, changing a role needs every
  permission of both roles, `owner` holds none of the app's, and the switch answers `403
  ORGANIZATION_PERMISSION_DENIED` on every attempt — every new tenant fails provisioning, and a
  retry loop only delays it. Check the same for the other implicit-role levers the app uses:
  organization domains (`role_fqn`, `first_member_role_fqn`) and resource invitations of
  non-members (`organization_role_fqn`). Check the deploy order as well: the change must be live on
  a stage before that stage's PS moves to 1.8.0, and its own dev/e2e PS pin must be ≥ 1.7.0, or the
  tests run against a PS that ignores `roleFqn`.
- [ ] **The creator's role makes the creator an owner (PS ≥ 1.10.0).** Flag 🔴 a `roleFqn` whose
  role lacks `pltf:organizations:delete` once a stage runs 1.10.0: every organization creation
  answers `400 CREATOR_ROLE_GRANTS_NO_OWNERSHIP` and creates nothing. The permission goes into the
  role's preconfiguration before the stage's PS moves.
- [ ] **Member removal and role changes handle the last owner (PS ≥ 1.10.0).** Flag 🟠 a
  member-management UI or flow that treats `409 MEMBER_IS_LAST_OWNER` from
  `removeOrganizationMember` / `updateOrganizationMembership` as an unexpected error rather than
  offering to make another member an owner first, or to delete the organization. An owner is an
  active human member whose role holds `pltf:organizations:delete`, whatever the role is called.
- [ ] **The app's admin role holds every permission of the roles it assigns (PS ≥ 1.8.0).**
  Granting, changing, revoking and inviting need every permission of the roles involved. Flag 🟠 an
  admin role missing `pltf:*` permissions that a role it hands out carries — typically
  `pltf:resources:secrets:read` / `write`, which the built-in `owner` holds organization-wide since
  1.8.0 and the `service` roles carry. Flag 🟡 a member-management UI that renders the resulting
  `403 ORGANIZATION_PERMISSION_DENIED` / `RESOURCE_PERMISSION_DENIED` as a generic error.
- [ ] **Per-record ACLs use PS resources, not an app-side visibility heuristic.** If the change gates
  access to individual records (a case, a document) with an in-app `own/assigned/all`-style filter,
  flag 🟡 and recommend modeling the record as a PS **resource** with resource memberships/roles
  ("assigned" = a resource membership); the check then goes through `check_for_user_on_resource`.
- [ ] **A local authorization table is justified only by the per-tenant-configurability gap — and is
  thin.** PS org-roles are **global to the instance** (no per-org override *today*), so a
  **per-tenant, customer-admin-configurable** role→permission override is a legitimate local concern.
  But it must be a thin override keyed on **PS-registered permission FQNs**, not a private catalog;
  flag 🟠 a local table that also **redefines the capability catalog** PS should own. Note
  [platform-service#93](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/93)
  (custom org/resource roles per org) as the roadmap item that removes even the thin override.
- [ ] **New capabilities are registered with PS, not only declared in code.** Capability flags the
  app adds should be preconfigured as PS org/resource-permission FQNs (deploy-time, instance-level —
  like the secret-store/mail wiring) so the check endpoints and other apps can see them. A capability
  that exists only as an app-side constant is 🟡 (not PS-visible).
- [ ] **Registering a permission is not binding it — check the role wiring.** `preconfigureOrganizationPermission`
  registers an FQN but grants it to **no one**: the check endpoint authorizes off *roles*, so a
  permission bound to no role is **denied for every user**. Flag 🔴 preconfiguration that registers
  FQNs without also **binding** them to the org roles that should hold them — normally the app's
  **own** roles, registered with their complete permission set via `preconfigureOrganizationRole`
  (see the item above before accepting a binding onto the built-ins instead). A "behavior-preserving"
  claim that rests on the missing binding is false — post-deploy, the roles that mapped to those
  capabilities start getting 403-denied. (curaibo !58 is the reference: registered the three
  `curaibo:*` FQNs, bound none.)
- [ ] **Routing checks through PS fails closed, not back to a local decision.** When a check goes to
  PS, on PS-unreachable/5xx it must **deny** (fail closed), like the secret-store port — flag 🟠 a
  silent fall-back to a local authority. The fallback re-creates the parallel authority §8 exists to
  remove *and* masks a missing binding/registration (a deny/404 then reads as "allowed by local
  default"). Corollary: don't build a separate local/mock permission **authority** at all when dev
  runs a real PS — one production implementation, tests mock the SDK; a parallel local authority is
  itself the second source of truth to avoid.
- [ ] **A PS-check test round-trips a real/local PS — a mock proves nothing (see §7).** A unit test
  that stubs `check_for_user_in_organization` to succeed is green regardless of whether any role
  actually grants the FQN, so it cannot catch the register-≠-bind gap above. Flag 🟠 an authorization
  change covered **only** by mocks; require a thin check round-trip against the compose/CI PS.

---

### 9. Email/SMTP configuration

Only when the change touches outbound mail. Two **instance-level** surfaces plus an optional
app-level default — see the knowledge base *Email / SMTP* section.

- **PS `[mail]` is all-or-nothing.** If `PLATFORM__MAIL__*` is set in the PS deploy config
  (`<ps-instance-infra-repo>`), flag 🔴 a **partial** section — missing `RELAY_DOMAIN` or `FROM`,
  or a **half-set** `USERNAME`/`PASSWORD` pair (both or neither; omitting both is valid against a
  relay that takes unauthenticated SMTP) — the PS fails config deserialization and crash-loops on
  boot.
  Flag 🟠 an app that relies on **PS invitations** while the PS has **no** `[mail]` configured on
  a stage — the `NoopMailer` silently drops every invite (verify per stage; the mail lives in the
  PS repo, not the app's).
- **SMTP secrets are CI/CD vars, never code.** `PLATFORM__MAIL__USERNAME` / `PASSWORD` (and any
  app-level default password) must be **Protected/Masked CI/CD variables** referenced per stage —
  🔴 if a value is inlined in the deploy job, committed to the repo, or echoed in logs. The
  non-secret keys (`RELAY_DOMAIN`/`RELAY_PORT`/`FROM`) inline is fine.
- **The key must not reach the transcript.** The relay creds belong in a per-provider folder
  `~/.secrets/<provider>/.env[.<profile>]` (convention: the `transactional-email-knowledge` skill, `sovereign-deploy` plugin) and reach each
  tool leak-safely — 🔴 any place the plaintext key would be captured by the agent: a literal
  password in a shown `glab variable set` / `cf set-env` command (must be `"$SMTP_PASSWORD"` after
  `source`-ing the file), or a password passed as the `zitadel_set_smtp_config` `password` arg
  instead of `credsProfile`/`credsDir`.
- **ZITADEL SMTP set idempotently, activated, and tested.** If the change configures the IdP
  provider, it should go through the MCP tools (`zitadel_set_smtp_config` + activation), not a
  hand-rolled Admin-API call, and read back as `[ACTIVE]`. 🟠 if the change claims mail works from
  `[ACTIVE]` alone with no `zitadel_test_smtp_config` send confirming delivery — active ≠ working
  (a wrong SMTP key stays ACTIVE but bounces every mail). Note the **instance-level** blast radius
  (every org) and that it needs an **IAM-level** grant — flag 🟡 if the change assumes ORG_OWNER
  suffices.
- **App-level default SMTP keeps the override.** For an app that sends its own mail with a
  **default** (e.g. Curaibo's 2FA codes): 🔴 a committed/plaintext default password or one logged;
  🟠 a default that **overrides** an existing per-tenant config instead of only filling in when the
  tenant has none; ✅ default from env/secret, per-tenant row authoritative when present, password
  never returned by read APIs, loopback guard retained on any "test connection" send.
- **An unconfigured sender must not resolve successfully.** 🔴 a send path that logs and returns
  `void` when no provider resolves, in **every** environment — the caller sees a resolved promise
  and reports success, so the mail is not merely undelivered, nothing records it was meant to
  exist (Curaibo #159: 2FA approval codes discarded in production, no trace). This is the PS
  `NoopMailer` pathology in the one place the app controls. ✅ the log fallback is gated on the
  environment (dev-log or a local sink when `NODE_ENV !== 'production'`) and a **typed** error is
  thrown otherwise.
- **The error survives the transport, and the test proves it.** Throwing is only half — most RPC
  layers rewrite unrecognized errors into a generic 500 (oRPC `toORPCError` →
  `INTERNAL_SERVER_ERROR` / "Internal server error"; tRPC `getErrorShape`; GraphQL
  `formatError`). 🟠 a `new Error('configure SMTP…')` at a procedure boundary — the operator gets
  "Internal server error" and the actionable text is lost; ✅ the transport's own error type with
  an actionable status (`ORPCError('PRECONDITION_FAILED')` — 412, not 500: an unchanged retry
  cannot succeed) naming where to fix it. 🟡 an error class that pulls `server-only`/the SMTP
  client/the DB client into any caller that narrows on it — keep it in a side-effect-free module.
  🟠 a handler test asserting only `rejects.toThrow('…text…')`: it calls the procedure below the
  normalizer, so it passes for a plain `Error` whose text the user never sees — assert the error
  **type and code**, and any message after `toORPCError(err)`.
- **The sender domain matches the link domain.** Mails whose `From` is on one domain and whose
  links point to the product's domain get quarantined after a relay-side "Delivered" (curaibo#247).
  🟡 an app default sender, or invitations without `sender_address`, on a domain other than the one
  the mails link to. For `sender_address` (PS ≥ 1.9.0): 🔴 an address sent unconditionally or
  hardcoded — every stage whose instance does not list it in `PLATFORM__MAIL__ALLOWED_SENDER_ADDRESSES`
  refuses every invitation with `400 INVALID_MAIL_ADDRESS`; ✅ an opt-in env var, set per stage only
  once the relay has verified the domain and that stage's PS instance allows the address. 🟡 a
  domain entry in the allow-list where an address would do. 🟠 a tenant's own address passed as
  `sender_address` to make invitations look like they come from the tenant; ✅ the tenant in
  `sender_name` (`<tenant> via <PRODUCT>`), shortened to 64 characters with a fallback, and the
  product's address kept. ⚪ app mails sent HTML-only, without a
  plain-text part (curaibo#309).
- **App default activates on the full credential shape, and its secret var is optional.**
  Unlike the PS `[mail]` hard-fail, the app default must **stay inactive on a partial config**
  rather than crash — on CF the non-secret `*_DEFAULT_*` sit in the committed manifest `env:`
  (always present) while the password is an **optional** masked CI var, so the app normally sees a
  *partial* env. Flag 🟠 a gate on `if (host)` (or any subset) — a half-activated default fires
  unauthenticated/misconfigured sends; and 🟠 a deploy that makes the app-default password
  **mandatory** (`exit 1` when unset), which bricks the deploy for a purely additive fallback (it
  should be optional → default simply inactive). The shape to require is **host + from, plus
  username/password as a pair (both or neither)** — the same rule the PS enforces at startup.
  Flag 🟡 a gate hard-wired to all four (Curaibo's `loadDefaultSmtpConfig`, #61) *only when the
  change is meant to reach a credential-less relay or local sink*, which such a gate cannot do
  (#145, #148); it is otherwise correct-but-narrow, not a defect.
- **`tls = none` is never combined with credentials.** 🔴 a config or settings UI that lets the
  two coexist: neither transport library gates auth on transport security (lettre attaches `AUTH`
  regardless; nodemailer authenticates whenever `auth` carries user+pass), so the relay password
  crosses the wire in base64 over plain TCP. The PS refuses it at boot; an app offering the mode
  in a tenant-facing UI must refuse it **on save and on "test connection"** — reachable by
  configuration alone, no misdeployment required (Curaibo #145). ✅ `auth` **omitted** when there
  is no username (a present-but-empty `auth` makes nodemailer fail with `Missing credentials for
  "PLAIN"`). 🟡 a new/renamed TLS-on-connect value called `ssl` rather than `implicit` — RFC 8314
  vocabulary, and the PS already uses `none | starttls | implicit`.

---

### 10. Subscriptions (plans, features & seats)

Only when the change touches plans, features, subscriptions, seats or feature access checks. The
rubric is the knowledge base § *Subscriptions*, and its enforcement table above all. It describes
PS 1.10.0: the PS answers feature access per member, honoring subscription expiry and seats
(platform-service#281, #283); seats and expiry are set only by a sync from the billing system on
the app's service identity as owner of the plan's namespace (#284), and owners switch renewal (#282); `active`
is the renewal flag, not access. Review against that, and check that the app carries the *bridge*
the table names on every stage still below 1.10.0 — and nothing more on the stages at or above it.

**Feature and plan definitions**

- [ ] **The FQNs follow the naming conventions** (knowledge base § *Naming plan and feature
  FQNs*). They cannot be renamed later, so this is the one review that counts. Flag 🟠 an FQN
  outside the app's namespace, with a misspelled namespace, or with more than two segments; a
  plan FQN that carries a price, seat count, period or year; a feature named after a plan or a
  screen rather than what it lets a member do; and a string used as both a plan and a feature
  FQN. Flag 🟡 a `name` that is the FQN in another spelling rather than a readable label.
- [ ] **The definitions are applied by a declarative, re-runnable sync.** Flag 🟠 an imperative migration chain
  of create-only `preconfigureFeature` / `preconfigurePlan` calls. The POSTs answer `409` for an
  existing FQN, so a run that failed after its first write can never be re-run, and the deploy
  stays stuck. Flag 🟡 a version marker stored as a fake feature (`<app>:migrations:<v>`): it
  pollutes the instance's features. (create-web-backend `platform-migrations` is the reference.)
  Expect `POST`, then `PATCH` on `409`, with features before plans.
- [ ] **The sync never deletes a plan.** Flag 🔴 any automated `deletePreconfiguredPlan`: it
  cascade-deletes every subscription to the plan and every seat, with no guard. Deleting a feature
  (🟠) silently removes it from every plan.
- [ ] **Feature removals from a plan are deliberate.** `updatePreconfiguredPlan` replaces the whole
  set and downgrades every subscriber at once. Flag 🟠 a change that drops a feature from a plan
  without saying so in the MR description; the sync should print its diff.
- [ ] **The sync validates the namespace and runs somewhere.** Flag 🟡 a sync that writes FQNs
  without checking the namespace first (the syntax check cannot catch a typo that is itself
  valid). Flag 🔴 a change to the definitions that no deploy step applies (the same rule as the permission catalog in
  §8), including one whose only application is a manual step on a go-live checklist while CI deploys the code that
  uses it. Flag 🟠 an app deploy job that does not wait for the sync job of its stage (a later stage, or `needs:`):
  the code then reaches the stage ahead of its plans, and the first purchase fails with `404 NO_SUCH_PLAN`.

**Creating and changing subscriptions**

- [ ] **Subscriptions are synced from billing, on the service identity.** `createSubscription` /
  `removeSubscription`, and any change to seats or expiry, run on the app's B2-service identity,
  registered as owner of the app's plan namespace (#284), with terms taken from the billing record.
  Flag 🔴 a subscription created on the checkout *redirect* rather than on the billing provider's
  webhook: the redirect is user-controlled. Flag 🔴 any path that passes seats, expiry or plan
  from a user request to the service identity — including "self-booking" while no billing system
  exists: expect a billing stub modeled on the real provider, whose signed webhook is the only
  writer (knowledge base § *Creating and changing subscriptions*). Flag 🟠 a trial grant whose terms the request
  carries. Flag 🔴 an admin key added to the web app or worker environment for this, as for §1: on
  a stage below PS 1.10.0 the admin-plane bridge belongs in a separate process. Flag 🟠 a sync that
  addresses organizations it is not a member of by slug: there the namespace owner is answered by
  organization id only, and a slug reads as `404`. Flag 🟡 a namespace-owner registration script that
  sends only the identity it adds: `registerNamespaceOwners` replaces the whole list.
- [ ] **No `service` role grant to reach subscriptions.** Flag 🟠 a script, CI job or runbook step
  that grants the app's identity the `service` role in organizations so that it can write
  subscriptions: the role carries read access to every organization and resource secret there, and
  needs a re-grant in every new organization. Subscriptions go through namespace ownership (#284),
  not an organization role. (graphban!98.)
- [ ] **Cancel is renewal off, not remove.** Flag 🟠 a "cancel" that calls `removeSubscription`: it
  ends paid-for access at once and cascade-deletes every seat. Expect `active: false`, with access
  running until `expirationDate`. Flag 🟠 a cancellable subscription created without
  `expirationDate` whose cancel path never sets one: `active: false` alone leaves it granting
  access forever.
- [ ] **The machine identity's role is granted at creation.** Owners can grant `service` (they hold
  every permission it carries), but an owner-facing UI that grants or removes it puts the app's
  access to tenant secrets in a click. Flag 🟡 such a path where `createOrganization`
  (`serviceAccountSubjectId`, plus `serviceAccountRoleFqn` for an app-composed role, PS ≥ 1.10.0)
  would do, with a one-off ops backfill for older organizations. Flag 🟡 a second membership write
  after creation that swaps `service` for an app role on PS ≥ 1.10.0, where
  `serviceAccountRoleFqn` does it in the same transaction.
- [ ] **The owner's renewal switch is narrow and reaches billing.** Expect `updateSubscription` with
  `active` alone, on the owner's token (#282, PS ≥ 1.10.0), and `pltf:organizations:manage-renewals`
  in an app-owned owner role. Flag 🟠 a request that also carries `numSeats` or `expirationDate`,
  even as `null`: it is refused with `403 SUBSCRIPTION_FIELD_NOT_WRITABLE`. Flag 🔴 a user-facing path that lets the request set `numSeats` or
  `expirationDate` through an admin or service token. Flag 🟠 a switch with no path to the payment
  provider (neither a push from the backend nor a reconciler against `getSubscriptions`): the PS
  notifies nobody, and the customer keeps being charged after cancelling. On a stage below PS
  1.10.0, expect the switch to go through the provisioning process instead.
- [ ] **Changing an existing subscription preserves its seats.** On PS ≥ 1.8.0 expect
  `updateSubscription`, which changes seat count, expiry and `active` in place; flag 🟠 a delete +
  recreate there, and 🟡 a seat-count decrease that does not handle
  `409 NUM_SEATS_BELOW_ASSIGNED_SEATS` by removing chosen seats first. Below 1.8.0
  `removeSubscription` cascade-deletes the seats: flag 🔴 a delete + recreate that does not snapshot
  and re-apply them, and 🟠 one whose re-apply failures are only logged, or which is not an
  idempotent sync.
- [ ] **PS errors are not read as "not subscribed".** Flag 🟠 a catch-all that maps any
  `ResponseError` from `getSubscription` to "inactive". Only `404 NO_SUBSCRIPTION_FOR_PLAN` means
  that. Flag 🟡 a `409` from `createSubscription` treated as a hard failure; it means "already
  subscribed".
- [ ] **The organization is named explicitly.** Flag 🟠 a subscription or feature access call that relies
  on the user's *default* organization (no `organizationId` / `organizationIdOrSlug`), or resolves
  it separately on two paths. Subscriptions then split across organizations when the user switches.
- [ ] **A trial picks its organization by role, never by name.** Flag 🟠 code that finds the user's
  organization by `name === 'Personal'` or otherwise treats the organization created at first login
  as special: the PS stores no marker, and users rename it into a company organization. Expect the
  current organization (`getDefaultOrganization`), owned by the user (`role_fqn === 'owner'`),
  resolved once and then named by id; subscription as namespace owner, seat on the user's token
  (knowledge base, § *A trial at first login*).
- [ ] **The app reads a refused trial as "no trial", not as an outage.** Flag 🔴 code that turns
  every non-2xx answer of the trial backend into "could not check": a `4xx` with a code
  (`NOT_OWNER`, `TRIAL_USED`, `NO_DEFAULT_ORGANIZATION`) must lead to the no-subscription state
  with the upgrade offer, and must not be asked again on every check; only `5xx` and network
  failures are retried. Expect a test with a refusal, not only with a `502`.
- [ ] **A trial is limited per person, or the gap is recorded.** Flag 🟡 a trial path that checks only
  the target organization: a user who creates another organization gets a second trial. Expect a
  check of the user's other organizations, and the remaining gap (leaving the organization, races)
  in the security notes.

**Billing provider (Stripe)**

Only when the change touches the checkout, the customer portal or the provider's webhook. The
rubric is the knowledge base's
[`references/billing-providers/stripe.md`](../platform-service-integration-knowledge/references/billing-providers/stripe.md) (provider-neutral rules: [`index.md`](../platform-service-integration-knowledge/references/billing-providers/index.md)).

- [ ] **The payment is tied to the organization on the subscription.** Expect the PS organization id
  in `subscription_data[metadata]`, not only in the session's `metadata` (which the subscription
  does not inherit), taken from the PS's answer to the owner's token. Flag 🔴 an organization id
  taken from the request body or the user's input, and 🔴 an organization resolved at reconcile time
  from the buyer's *current* default organization (CREATE): after the buyer switches, a renewal or
  cancel hits another organization's subscription. Flag 🟠 an id only on the session, which leaves
  every later event without an organization, and 🟡 a Stripe customer kept per user rather than
  per organization.
- [ ] **The webhook verifies, then refetches, then reconciles the organization.** Flag 🔴 a webhook
  that writes before checking `Stripe-Signature` over the raw body (constant-time, with a timestamp
  tolerance). Flag 🟠 one that takes terms from the event payload instead of fetching the
  subscription again (out-of-order and redelivered events then write stale terms), one that writes
  per event instead of the best terms of all the organization's subscriptions, and reconciles of one
  organization that can run concurrently. Flag 🔴 a `2xx` answer to a failed PS write, including a
  catch-all that answers `200` "to prevent Stripe from retrying": the paid subscription stays
  unprovisioned until another event happens to arrive, a year later on an annual plan. Where events
  are applied rather than refetched, expect an idempotency table on the event id, written after the
  PS write (billing-providers `index.md`, § *Two ways to process an event*).
- [ ] **Only your own subscriptions count.** In a Stripe account shared with other products, flag 🟠
  a reconcile that counts a subscription by metadata alone: expect a check that every item carries
  one of the product's price lookup keys.
- [ ] **Stripe's state maps onto the PS subscription as the reference says.** `active` =
  `!cancel_at_period_end`; end = the current period end plus a short grace while `active`/`trialing`;
  `past_due`/`unpaid`/`paused` end access at the period start; cancel never removes. Flag 🔴 a
  mapping that reads `current_period_end` from the subscription object under API version
  `2025-03-31.basil` or later, where it moved to the subscription items: the end comes back
  undefined, and a subscription written without an end never expires. Flag 🟡 an unpinned
  `Stripe-Version`.
- [ ] **Checkout refuses a second purchase and expires soon.** Flag 🟠 a checkout offered while the
  organization has any Stripe subscription that is not `canceled` or `incomplete_expired` (a
  failed renewal included): the customer is charged twice. Flag 🟡 a session left at Stripe's
  24-hour default, and no alert for an organization with two unfinished subscriptions.
- [ ] **A deleted customer does not block the next purchase.** Flag 🟠 a checkout or portal call that
  reuses the organization's stored or newest customer without handling `400 resource_missing` for
  a customer deleted in Stripe (the organization can never buy again), and 🟠 a recovery that falls
  back to an *older* customer of the organization. Flag 🟡 a recency-ordered customer cache that a
  late webhook of the deleted customer can reorder (prism.app!513).
- [ ] **Subscription search is used within its limits.** Where the backend finds customers through
  the Search API, flag 🟠 a cached *empty* result on a path a purchase can follow (search lags up to
  about a minute behind writes), and 🟡 search routes without a per-user limit (20 reads per second
  per account, shared by every product in it).
- [ ] **A B2B product grants access on a verified tax id, not a collected one.** Flag 🟠 access
  granted when the checkout merely collected a VAT id: expect a tax id of the billing country that
  Stripe verified (EU, UK, Australia), `customer.tax_id.*` events reconciling again, and an alert
  for a customer who paid without access.
- [ ] **Consent and portal are the product's own.** Flag 🟠 a portal session without the product's
  own `configuration` in a shared account (the default may offer another product's prices). Where
  the checkout requires consent, flag 🟡 a setup that does not name the account-wide *Terms of
  service* URL: without it Stripe refuses every session with an unexplained `400`.
- [ ] **The webhook does no unauthenticated work it need not.** Flag 🟡 a body read before the cheap
  refusals (secrets missing, header malformed or stale, `Content-Length` above a cap), and reads
  without a size cap, a deadline or a bound on concurrent bodies.
- [ ] **Stripe is tested at the HTTP level.** Flag 🟠 billing logic covered only by a mocked Stripe
  client: expect a fake Stripe server and signed events posted to the real webhook route, with the
  Stripe behaviors the fix relies on added to the fake.
- [ ] **A misconfigured service identity reads as such.** Flag 🟡 a sync that reports
  `404 NO_SUCH_ORGANIZATION` from its read and `403 NAMESPACE_PERMISSION_DENIED` from its write as
  "unknown organization or plan": both mean the identity is not registered as namespace owner. Flag
  🟡 a checkout that can start while the backend could not apply the purchase (service identity not
  configured), and 🟠 a release switch that also blocks applying events already paid.

**Seats**

- [ ] **Seat writes fill the PS gaps.** Before `updateSeatAssignment`, expect a count against
  `num_seats` and a check that the target is a current `MemberType.User` member. Flag 🟠 either one
  missing: the PS accepts both over-assignment and non-members. Flag 🟡 code that reads
  `numSeats: null` as anything but "unlimited, every member has access", and a `PUT` that omits
  `expirationDate`, which silently clears an existing expiry.
- [ ] **Removing a member releases their seats.** Flag 🟠 a member-removal path that does not remove
  the member's seats first: the PS keeps them.
- [ ] **Upgrade and downgrade are make-before-break.** Flag 🟡 a move that removes the old seat
  before assigning the new one: a failure between the calls leaves the member without access.
- [ ] **Seat calls run on the owner's token, and the owner's role can make them.** Flag 🟠 seat
  management routed through a service or admin token when an owner is present (§1, B1). For an app
  that owns its roles, check that they carry `pltf:organizations:manage-members` /
  `list-members`; otherwise the calls return `403`.

**Feature access check**

- [ ] **Plan→feature is read from the PS.** Flag 🟠 a hard-coded mapping table in the app
  (`FREE_PLAN_FEATURES = [...]`, create-web-backend's `PlatformPlanAdapter`). It is a second source
  of truth that silently disagrees with the next plan change.
- [ ] **The PS answers, and the bridge matches the stage.** Expect the check to ask
  `getAvailableFeature*` on the user's token. Then check it against the PS each stage runs:
  - **Below PS 1.10.0 (#281 / #283).** Flag 🔴 a check built on `getAvailableFeature*` alone with no bridge:
    expired subscriptions keep granting access, and in a seat-based product every member gets
    every feature. Expect the composed per-member check, in one module, behind a switch such as
    `PS_ENFORCES_FEATURE_ACCESS`.
  - **PS 1.10.0 or later.** Flag 🟡 a bridge still in place: it duplicates the PS and drifts from it.
- [ ] **`active` is not access.** Flag 🔴 a check that denies access because `active` is `false`: an
  owner who cancels loses what they paid for on the spot. Access ends at `expirationDate`.
- [ ] **Feature access is checked on the user's token.** Flag 🟠 a check made with a service
  identity on behalf of a user: a B2 caller gets the organization-level answer, seats not
  considered (#283), so in a seat-based product it grants every member what only seat holders may use.
- [ ] **It fails closed, is resolved per session, and stays apart from RBAC.**
  - Flag 🔴 a PS error mapped to "allowed".
  - Flag 🟡 a per-request `getSubscriptions` on the hot path (platform-service#146 timeouts); cache
    the resolved set per session, like `app_role`.
  - Flag 🟡 a plan encoded as a role or permission: features are not permissions.
- [ ] **Tests round-trip a real PS.** Flag 🟠 subscription logic covered only by mocks. The gaps above
  are PS *behavior*, and a stub agrees with whatever the test author assumed.

### 11. MCP connector (an MCP endpoint for external clients)

Applies only when the change adds or touches an MCP endpoint that external clients reach. Baseline:
knowledge base § *MCP clients* and
[`references/mcp-connector.md`](../platform-service-integration-knowledge/references/mcp-connector.md).

- [ ] **No OAuth authorization server in the app.** Flag 🔴 hand-written discovery, registration,
  authorize or token endpoints for MCP, and 🔴 an app-issued connector token that replaces the
  user's IdP token. The app's endpoint is a resource server behind authsome-mcp-proxy.
- [ ] **The endpoint validates the forwarded token itself** — signature, issuer, expiry, and the
  product's own audience — and resolves the user through the PS with that token. Flag 🔴 an
  endpoint that trusts a header from the proxy, and 🔴 one that switches to a service identity to
  look the user up.
- [ ] **Outages answer `503`, not `401` or `403`.** Flag 🟠 a JWKS, discovery or PS failure mapped to
  `401` (clients re-authenticate in a loop) or to `403` (reads as a refusal).
- [ ] **Refusals after authentication carry a JSON-RPC error body.** Flag 🟡 a `403`/`503` whose body
  is anything else (an OAuth-style `{error, error_description}`, plain text, empty): the proxy's MCP
  SDK replaces it with "Server returned an error response", so the user never sees the reason.
  `references/mcp-connector.md` in the knowledge skill has the shape.
- [ ] **Tool calls run the web UI's authorization.** Flag 🔴 a tool with its own query that skips
  tenant isolation or record visibility.
- [ ] **The proxy's `client_id` is in the PS instance's `allowed_client_ids`**, per stage, and its
  IdP application issues JWT access tokens and sits in the product's project. Verify where you
  have access; these are the two causes of "sign-in works, every call fails".
- [ ] **One proxy instance per product and stage.** Flag 🔴 a proxy shared by products or stages,
  and 🟠 a proxy on the app's own host name.
- [ ] **Do not ask for token exchange or a dedicated audience** on this path; the knowledge base
  says why. Flag it 🟡 as unneeded ceremony when a change adds it.
- [ ] Audit entries carry the channel and the token's `azp`, and no tool arguments or results.
  Flag 🟠 a rate limit keyed by token: forwarded tokens rotate on refresh.

---

## Report Format

Group findings by checklist section; omit sections with only passes. End with a summary
line and a clear merge recommendation. Mirror the severity emojis.

```text
## Platform Service Integration Review: {app / MR}

### Verdict
{one-paragraph bottom line + merge recommendation}

### 1. Service-to-service auth
🔴 `PLATFORM_SERVICE_API_KEY` wired into the runtime (scripts/cf-deploy.sh:77) — the
   deprecated shared key grants unrestricted cross-org access. Migrate to a per-app
   service identity (bearer); see ADR.

### 2. Secret hygiene
✅ `platform-client.ts` is `import 'server-only'`, no `NEXT_PUBLIC_` prefix.

### 4. Client implementation
🟠 Hand-rolled fetch client (src/lib/platform/platform-client.ts) with types pinned to
   "API v1.5.9" — replace with @itemis-solutions/platform-client-sdk.

---
**Summary:** 1 violation (must fix), 1 cleanup. Approve after the violation is resolved.
```

When the integration is fully compliant, say so and state it's ready to merge. For
posting to a GitLab MR, keep the canonical detail in one summary comment and use short,
line-anchored, resolvable threads that point back to it (don't duplicate the full text).
