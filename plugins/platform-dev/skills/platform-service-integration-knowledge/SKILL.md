---
name: "platform-service-integration-knowledge"
description: >-
  Shared knowledge base for integrating the itemis Platform Service into an app — its
  OAuth2 resource-server contract, the auth planes (end-user OIDC vs
  service-to-service), the deprecated x-api-key path, the generated client SDK, Cloud
  Foundry transport topology, IdP service-identity provisioning, and subscriptions
  (features, plans, subscriptions, seat assignments — FQN naming, who may write what, what the
  PS enforces and what the app still must; distinct from the LMX-based licensing of the desktop tools), and
  exposing an app's MCP endpoint to external clients through authsome-mcp-proxy. IdP-agnostic
  (ZITADEL/Keycloak as examples). Not invoked directly.
user-invocable: false
metadata:
  requires: >-
    sovereign-deploy:transactional-email-knowledge
    sovereign-deploy:zitadel-knowledge
  suggests: >-
    sovereign-deploy:cloud-foundry-shared-service-consumer
    dev-essentials:api-reference-lookup
    git-essentials:gitlab-knowledge
    sovereign-deploy:cloud-foundry-shared-docker-service
    sovereign-deploy:stackit-vault
---

# Platform Service Integration Knowledge Base

The itemis **Platform Service** manages cross-app tenancy: users, organizations,
memberships, invitations, and subscriptions (features, plans, subscriptions, seats).
Consuming apps (curaibo, vibemedic, …) talk to it
over HTTP. This file is the shared reference for *how* an app integrates with it
correctly and securely. The review and scaffold skills load this file first.

It is **IdP-agnostic**. Concrete mechanics are shown for ZITADEL (the IdP in use
today) as worked examples; Keycloak and others slot into the same model. Add
IdP-specific sections progressively as new IdPs are adopted — aim for extensibility,
not completeness.

---

## Mental model: the Platform Service is an OAuth2 resource server

The Platform Service does **not** mint tokens and does **not** run a login flow. It
**validates** bearer access tokens issued by an external OIDC/OAuth2 Authorization
Server (the IdP) and authorizes the call from the token's claims. Everything an
integrating app does flows from that fact.

What it validates on every authenticated request (stateless, against the IdP's JWKS):

| Claim | Config key (resource-server side) | Purpose |
| --- | --- | --- |
| `iss` | `issuer_urls` (or discovered from `openid_url`) | Token came from the trusted IdP |
| `aud` | `allowed_audiences` | Token was minted **for** the Platform Service. **Validated unconditionally:** empty `allowed_audiences` means "expect a token with **no** `aud`" — *not* "skip the check". So any IdP whose access tokens always carry an `aud` (ZITADEL, Keycloak) **must** set `allowed_audiences`; Cognito works empty only because its access tokens have no `aud`. |
| `client_id` / `azp` | `allowed_client_ids` | The calling client is known/allowed |
| `scope` / `scp` | `admin_scopes` (and user scopes) | Permission grant (scope model) |
| roles (see claim-shape note) | `admin_roles` (and user roles) | Permission grant (role model) |

A call is authorized if the token's scopes ∩ `admin_scopes` **or** its roles ∩ `admin_roles`
is non-empty — **either** model works, OR'd together.

`jwks_renewal_interval` controls JWKS cache refresh. Reference implementation:
the Platform Service's `config/oauth2.rs` (the `Oauth2`/`allowed_*` fields) and the
`admin_access_token.rs` extractor (`check_allowed_token(token, admin_scopes, admin_roles)`).

### Claim-shape contract (which model fits which IdP)

The resource server reads two **fixed** claim shapes, so pick the model that's idiomatic
for the IdP rather than forcing one:

- **`scope` / `scp`** — a space- or array-form list of strings. **Idiomatic for Cognito**,
  whose Resource-Server *custom scopes* (e.g. `platform/admin`) are granted to app clients
  and land in `scope` natively. This is the proven production path.
- **roles** — historically a **flat top-level `roles: ["platform/admin"]`** array. This
  matches Cognito but **not** ZITADEL or Keycloak, whose role claims are *nested/namespaced*:
  ZITADEL emits `urn:zitadel:iam:org:project:{id}:roles` as an **object** keyed by role
  (`{ "platform/admin": { "<orgId>": "<domain>" } }`); Keycloak uses `realm_access.roles` /
  `resource_access.{client}.roles` arrays. The resource server reads these nested shapes
  natively from PS 1.5.9 on (union of per-IdP extractors) — see the PS dependency note.

> **IdP fit:** Cognito → **scope** model (native). **ZITADEL / Keycloak → role** model
> (native): roles are their first-class authorization primitive; coercing a custom
> `platform/admin` *scope* onto them would require a per-IdP claim-shaping Action — a
> brute-force hack, avoided. Use roles there.

> **PS dependency:** native role-based ZITADEL/Keycloak integration requires a Platform
> Service version that reads the nested/namespaced role claims above — landed in
> **PS ≥ 1.5.9** (MR !354). Deploy at least that image. On an earlier
> version a ZITADEL project-role grant does **not** reach a PS-readable claim and admin calls
> 403.

**Consequence for integrators:** how a client *obtains* its token (which OAuth grant)
is **transparent** to the Platform Service — it only ever sees the resulting JWT. So
the integration choice "client secret vs private key JWT" is purely a client-side / IdP
config decision; the resource server needs no change for it.

---

## State ownership: the Platform Service owns identity, orgs & memberships

The PS is not merely an authorization checkpoint — it is the **system of record** for the
principal model. Keyed off the token's `subject_id` (the *only* identity the access token
carries by design), it owns:

- **Users / identity & profile.** PS resolves a user by `subject_id`
  (`business_logic/model/user.rs::by_subject_id`) and **enriches the profile from the IdP's
  OIDC userinfo endpoint** (`update_from_userinfo` / `UpdateUserFromUserInfoArgs`) — email,
  name, unique_name come from the IdP, *not* from the access token.
- **Organizations, memberships, and roles.** Membership and each member's role (`role_fqn`)
  live in PS: the creator of an org is auto-owned, owners invite, etc. (the same data the
  end-user UI reads).

**Consequence — don't mirror PS-owned state into the app.** An integrating app that keeps its
own users/orgs/roles table and reads identity or role *from that mirror* is duplicating the
authoritative model and will drift out of sync. The token hands you `subject_id`; get
everything else — profile, membership, role — **from PS** (`getCurrentUser`,
`getMembersOfOrganization`, `getOrganizationMember` → `role_fqn`).

The one legitimate reason to hold a local user row is a **purely app-internal need PS can't
serve** — e.g. an app running its own row-level-security (RLS) multi-tenant DB needs a stable key
to satisfy FK/RLS constraints. Even then, **the key should *be* the PS user id, not a local
surrogate**: the PS user UUID (`UserResponse.id`, `MemberResponse.member_id`) is stable and
already unique — use it directly as your FK target. For a multi-tenant DB use a **composite
`(tenant_id, ps_user_id)`** key (one user may belong to several tenants, so the PS id is only
unique *per tenant*). Minting your own user surrogate, storing `subject_id`, and translating
between them at every boundary is avoidable overhead. And do **not** store `role`/`email`/`name`
at all — not even as a "cache": source them live from PS when you need them. A local role/profile
cache forces defensive "don't clobber on a transient DB/PS error" guards that exist *only* because
of the redundant mirror.

**`tenant_id` (internal) vs `organization_id` (PS) — keep them as distinct keys.** The app's
internal tenant partition key (what RLS and FKs key on) and the PS **organization** identifier
are conceptually separate keys with separate lifecycles, even when an app starts with a 1:1
org↔tenant mapping. Model them as two columns from day one: the internal `tenant_id` never leaves
the app; the PS `organization_id` is resolved from PS and mapped at the boundary. Collapsing them
into one column silently couples the app's row partitioning to PS's org identity and is a **curaibo
#51** footgun — cheap to split up front, painful to unpick after data exists. (The secret-store
section's "org = tenant" is the *common runtime mapping*, not a license to use one column as both
keys.)

> **Why the PS user id and *never* the `subject_id` as your key — IdP durability.** The
> `subject_id` is the IdP's identifier for the user; it is **not stable across IdP lifecycle
> events**. If the IdP is replaced (e.g. ZITADEL → a self-hosted Keycloak) or its user pool is lost
> and restored, the *same* people come back with **different** `subject_id`s — and every app/PS row
> keyed on the old subject is silently orphaned. The PS user id survives all of that: PS owns it,
> and on a subject change it **re-aligns** a user by taking the new `sub` from the access token,
> resolving that user's email from the OIDC userinfo endpoint, matching the existing PS user record
> by email, and updating its `subject_id` in place. Key your app on the PS user id and you inherit
> that recovery for free; key on `subject_id` and an IdP migration or restore detaches all your
> data. (This is *the* reason the app-facing id is the PS user id, not the subject.)

> **Worked example — curaibo #51.** curaibo removed its identity mirror entirely: `curaibo_users`
> keys on `user_id` (the PS user UUID) as a **composite primary key `(tenant_id, user_id)`** — no
> surrogate id, no `subject_id` column, no `role`/`email`/`display_name`. All six user FKs are
> composite `(tenant_id, …) → curaibo_users(tenant_id, user_id)`, so the app speaks the PS user id
> everywhere and needs **no** internal-id↔UUID translation layer. At login the IdP `sub` is mapped
> to the PS UUID via `getCurrentUser` (the `subject_id` itself is never stored). Earlier iterations
> kept a surrogate id + a subject_id mirror + a "cache the role, guard against clobber" layer — all
> of which the composite-key model deletes.

> **PS ≥ 1.6.1: the users table is the single source of truth** for the principal lifecycle,
> with in-place invitation acceptance (§ *Invitations & memberships*). This strengthens the
> "PS owns the model, don't mirror" guidance.

### Display identity: name + `@handle`, never email (RGPD)

Show a person as **full name + a `@handle`**, not their email. This matches GitLab.com and the
`platform-web-components` member-management UIs, and it is a data-minimization (GDPR/RGPD) win —
an app has no business surfacing colleagues' emails just to identify them.

- The handle is PS's `unique_name`. In `MemberResponse` it is the **`identifier`** field
  (`unique_name` for USER members, the email for INVITATION members), so a member list from
  `getMembersOfOrganization` renders `name ?? '@'+identifier` + role (`role_fqn`) with **no extra
  per-user fetch**.
- `MemberResponse` deliberately carries **no email** for user members. Email lives on
  `UserResponse`/`ProfileResponse` and is gated by the user's **`email_public`** flag (name by
  `name_public`). Honor those flags; default to not showing email at all.
- Avatars: PS returns `picture` (the OIDC profile image). Use it as the default; only override it
  with an app-hosted avatar when the app offers one.

### Deriving the app role from PS (once per login, cached in the token)

RBAC needs the user's role on every request, but you must **not** hit PS on every request. Resolve
it **once at session build** and cache it in the session token:

1. In the OIDC `jwt` callback (Plane A), after the user is known, call PS with the **in-hand access
   token** — it isn't in the session cookie yet, so pass it explicitly (an AsyncLocalStorage
   `runWithUserToken(token.access_token, …)` that the SDK token resolver checks *before* the
   cookie resolver). `getCurrentUser()` → PS user id → `getOrganizationMember(org, id)` →
   `role_fqn` → your app role. Cache it on the token.
2. Per-request RBAC then reads the cached role from the token — **zero** PS calls.
3. Do **not** read the role from an IdP token claim, even if the login requests a roles scope: role
   semantics are IdP-specific, and sourcing them from the IdP pushes membership management into the
   IdP — the opposite of PS-as-source-of-truth. Ask PS.
4. Guard the resolution so a **transient PS error doesn't null a previously-good role** (keep the
   cached value; retry on next login/rotation).

> **Consequence to accept:** sourcing identity live means an app can't sort its own paginated lists
> by a PS-held name at the DB layer (the name isn't local). Sort the current page after resolving
> names, and push for PS-side sorted responses
> ([pltf/platform-service#177](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/177))
> rather than re-introducing a local name mirror.

### Session robustness (dead refresh, stale tenant, provisioning, server-action token freshness)

Forwarding the user's own token to PS puts three sharp edges on the OIDC session that every
integrating app must handle:

- **A dead refresh must force re-login — and be honored at *every* point the session is read.**
  ZITADEL rotates refresh tokens, so a refresh can permanently fail (rotation conflict). The `jwt`
  callback marks that (`error: 'RefreshTokenError'`) and stops retrying, and it's surfaced into the
  session (`session.error`). The trap: a dead session is **still a truthy object** — `session.user`
  stays populated, only `session.error` is set. So "check it in the middleware" is necessary but **not
  sufficient**: any *other* code that reads the session and branches on it must apply the **same**
  `session.error !== 'RefreshTokenError'` test, or the two disagree and you get worse failures than the
  original 403. Three we hit in production, all from honoring the error in one place but not another:
  - **Redirect loop (`ERR_TOO_MANY_REDIRECTS`).** The middleware sends a dead session to `/sign-in`,
    but the sign-in page's layout redirects "already-logged-in" users (truthy session) to `/dashboard`
    — ping-pong forever. Fix: gate that redirect on `session.error !== 'RefreshTokenError'` too.
  - **PS 403 storm.** The `jwt` callback's identity-resolution block (`getCurrentUser` with the in-hand
    access token, run when a cached field is missing) had **no error guard**, so on a dead session it
    called PS with the expired token every time — and *each hop of the redirect loop* is another
    `auth()`, so the PS gets hammered at request rate. Fix: skip resolution entirely when
    `token.error === 'RefreshTokenError'` (the user is being sent to re-login anyway).
  - **The client reads a different liveness signal, and that one never sees `error`.** The client
    session hook — `next-auth/react`'s `useSession()`, and its equivalents — derives `status` from the
    session **object** alone (`loading ? 'loading' : session ? 'authenticated' : 'unauthenticated'`).
    It never consults `session.error`, so a dead session reads as `'authenticated'` in the browser.
    What makes this one hard to see is that the fix for the redirect loop above is what *creates* it:
    once the sign-in layout deliberately stops redirecting a dead session away, that session becomes
    the one visitor who renders the sign-in page while every client component mounted there reports
    `'authenticated'`. Anything branching on `status` — a forward-loop guard, an "already signed in"
    banner, a prefetch — then fires for exactly the user it was written to exclude. Fix:
    `status === 'authenticated' && data?.error !== 'RefreshTokenError'`, the same predicate as the
    server sites.

  The rule: **decide "is this session alive?" in exactly one predicate and apply it everywhere** —
  middleware, every redirect-on-session layout/page, the token-resolution path, and every client
  component that branches on the session hook's `status`. Otherwise a dead session forwards the same
  expired token → PS 403, and the user is stuck with **no way to log out** except clearing cookies.
- **A session outlives the state it caches — validate existence, not just shape.** The whole point of
  caching derived state in the token (`tenant_id`, `organization_id`, the PS user id, `app_role` — the
  section above prescribes exactly this) is that per-request work needs no PS or DB call. But that cache
  is a **snapshot of another store**, and that store can move under it: a tenant deleted, an org removed
  at PS, or — the everyday trigger — a **local dev DB reset while the browser still holds a logged-in
  cookie**. The claim is then well-formed and wrong, and a *format* guard (a `isValidTenantId` UUID
  check) waves it straight through. Every tenant-scoped write downstream then fails deep inside a
  handler with the ORM's "record to update not found" (Prisma `P2025`) and surfaces as an opaque 500 or
  a crashed SSR render instead of "your session is stale". Three parts to the fix, and the third is the
  one that gets missed:
  1. **Verify existence once, at the trust boundary.** A single primary-key lookup in the tenant
     middleware, rejecting a vanished tenant *before* any handler runs, protects every router at once
     instead of patching each write. It is a local-DB PK read on a table that normally carries no RLS
     (the tenant table is the partition root, not a partitioned table), so it costs far less than the
     class of crashes it removes.
  2. **Make "no row" a branch, not an exception.** For a write keyed on a *cached* claim, "no matching
     row" is a reachable state, not an invariant violation — so use the API that reports it. Prisma
     `updateMany` returns `{ count: 0 }` where `update` throws `P2025`, which turns the case into a
     branch you can test. (Under RLS that same `P2025` also means "the row belongs to another tenant",
     which is one more reason not to let it escape as an exception.)
  3. **A middleware covers one entry surface.** A Next.js app reads the session from at least three:
     oRPC/API procedures (where the middleware runs), **server actions** (where it does not), and
     **SSR page/layout renders** (likewise). Each needs its own stale-session handling — the central
     check is necessary, not sufficient.

  And decide the outcome in **one** predicate with **one** error code, exactly as for
  `RefreshTokenError` above. A middleware that rejects a vanished tenant as `UNAUTHORIZED` while a
  handler answers `NOT_FOUND` for the identical condition drives two different client behaviors
  (re-login vs. a "not found" toast) off one cause — and once the middleware runs first, the handler's
  branch is dead code except for the TOCTOU sliver, so the disagreement is invisible in testing.
  (curaibo #140 / MR !122 is the worked example: middleware check + `updateMany` + a guard on the SSR
  wizard page + `invalidateStaleSession()` in the server actions.)

  **Unifying the code is not the whole job — it creates two follow-on obligations.** Both are easy to
  miss because the unification itself looks complete and the tests go green:
  - **Say why the now-redundant branch still exists.** After both sites throw the same error, the
    handler's branch reads as dead code — and the next reader has two wrong moves available: delete it
    (removing the only guard on the race) or treat it as live and wire client behavior to it. A
    comment naming it the TOCTOU sliver closes both. Documenting the branch is a *consequence* of
    unifying, not an alternative to it.
  - **Put the shared error factory in a dependency-free module.** The natural home looks like the
    middleware file — the error lives beside the check that raises it. But that file also imports the
    auth runtime and the DB client, so every consumer that wants only the pure factory inherits the
    whole graph. Unit tests that deliberately mocked the *procedure builder* to stay off that runtime
    then fail at import time on something unrelated to the change, and need a fresh mock each. The
    factory is pure — a function returning an error object — so it belongs somewhere with no runtime
    imports, and the middleware imports it like everyone else. Otherwise "one cause, one code" quietly
    taxes the import graph and test setup of every router that adopts it.
- **After provisioning, update the session *directly* — don't re-resolve.** When a signup /
  accept-invite action creates the local user, set the new session fields (tenant/org/user/role)
  **directly** from the provisioning result (`update({ user: {…} })`). A bare `update({})` that re-runs
  the jwt-callback PS resolution adds a second PS round-trip that can hang or fail on a marginal token
  — leaving the org created but the session half-set, so the post-signup redirect stalls.
- **Server-action PS calls need the token from the right place.** The token forwarded to PS is read
  from the **session cookie**. NextAuth refreshes it in the `jwt` callback, but that write lands on the
  cookie only on the *response* — so a read within the **same** server action can still see the expired
  token (→ PS 403 `ExpiredSignature`). Read the token from the **mutable `cookies()` store** (which
  reflects a refresh `auth()` already persisted this request), not the immutable request `headers()`.
  If that is still not enough, refresh-and-persist in the resolver (re-encode the session cookie) — but
  the session cookie is often **chunked** (it carries two JWTs), so a naïve single-cookie write corrupts
  it; do that step deliberately and test the login round-trip.

#### Two sign-out paths — and recovery must not go through the IdP

"Logout must be RP-initiated" is stated firmly elsewhere in these skills, and it is right — for the
sign-out a **user** asks for. It is the wrong recipe for the sign-out the **app** performs on a session
it has just proven broken (the stale-tenant case above, or any dead-session redirect). An integrating
app needs **two** routes, sharing one cookie-clearing block:

| | **Full logout** (`/api/auth/logout`) | **Stale-session invalidation** (`/api/auth/stale-session`) |
| --- | --- | --- |
| Triggered by | the user | the app, on a session it knows is broken |
| What is actually wrong | nothing — the user is done | app-side state the token points at |
| Local session cookie | cleared (chunks + `__Secure-`) | cleared — **identically** |
| IdP `end_session` + `id_token_hint` | **yes** | **no** |
| Resulting IdP SSO session | ended | **preserved** |

The rule: **end the IdP session only when the IdP session is the thing that has to change.**

- **It has to change** when the user must come back as a *different* subject — the invite-only-notice
  dead end (§ *The public entry points…*, curaibo #138). A fresh authorize over a live SSO session
  returns the *same* subject without prompting, so anything short of `end_session` leaves an absorbing
  state.
- **It must not change** when the identity is fine and only the app-side row is gone. Re-login against
  the current database is exactly the recovery wanted, and it should be **silent** — preserving SSO is a
  feature here, not a leak. Routing this case through `end_session` is not merely unnecessary, it can
  **fail**: after a local environment reset (the DB **and** the IdP), the `id_token` was signed by a
  WebKey the IdP no longer holds, so ZITADEL rejects the `id_token_hint` — observed as
  `Errors.WebKey.NotFound` — and strands the user on a raw IdP error page. That is a *worse* dead end
  than the crash being fixed, and the "omit the hint" fallback is no escape either (it lands on the
  account picker, § *Known pitfalls*). curaibo MR !122 is the worked example.

A useful side effect: the local-only route never reads the `id_token`, so it sidesteps the whole
`id_token_hint` / `secureCookie` plumbing that makes the full-logout route fragile. It still needs the
two mechanics that make *any* Next.js sign-out land — return a `NextResponse` (a bare
`Response.redirect` drops the queued `Set-Cookie`), and clear every session cookie the browser actually
sent, chunk suffixes included, with `secure` matching the `__Secure-` prefix.

#### Deleting the cookie is not revoking the session — and `jti` is not a handle

Both routes above only **delete a cookie**. With `session.strategy: 'jwt'` there is no server-side
session store, so the JWT they leave behind stays cryptographically valid until its own `exp`. That gap
has a name — **cookie resurrection**: during the multi-hop logout chain (app → IdP `end_session` → app
origin) an in-flight `GET /api/auth/session` decodes the still-valid token, runs the `jwt` callback and
**re-issues** the cookie the logout just deleted. The user appears logged out, comes back, and is
silently logged in.

The reflex fix is a **logout marker** — record the logout timestamp in a separate cookie and reject any
token with `iat <= markedAt`. It is cheap and stateless, and it **cannot close this race in principle**:
the resurrected token is *re-encoded*, so it carries a **fresh `iat`** and compares as newer than the
marker. Keep the marker as a second line of defense; it is not the fix.

The fix is to make the session **hybrid** — keep the stateless fast path, add one server-side revocation
point. Logout writes the session's id to a denylist table; the `jwt` callback returns `null` for any
token whose id is listed. The state lives in Postgres, so it is correct across replicas, and it is one
indexed primary-key lookup. Bound each row by the revoked token's own `exp` so it can be swept once the
token is cryptographically dead anyway.

**The trap that makes an otherwise correct design silently useless: do not key it on `jti`.** `jti` is a
*registered* JWT claim and `@auth/core` owns it — its `encode()` ends with
`.setJti(crypto.randomUUID())`, unconditionally, on **every** encode (verified in `@auth/core@0.41.3`).
Whatever `jti` the `jwt` callback puts on the token is overwritten on the way into the cookie, and
regenerated again on every subsequent re-encode:

```text
minted jti      : MY-STABLE-JTI-0001
after encode/dec: 89be4214-…      preserved? false
after re-encode : b36698a7-…      ← different again
```

So a `jti`-keyed denylist revokes only the exact cookie that existed at logout — while the resurrected
cookie, *being a re-encode*, carries a fresh `jti` that was never revoked. It passes the check, and can
never be revoked afterwards. The mechanism fails precisely in the scenario it was built for, and the
failure is invisible: the design reads correctly and the unit tests are green.

Use a **non-reserved** claim instead — `sid` — which is passed through verbatim:

```text
re-encode 1 sid= STABLE-SID-0001   jti= bdba4a3c-…
re-encode 2 sid= STABLE-SID-0001   jti= 8006a465-…
re-encode 3 sid= STABLE-SID-0001   jti= 3f2335af-…
```

Mint it in the `account` branch and exempt `account` from the denylist check: a fresh sign-in always
lands there and gets a new `sid`, so an immediate re-login can never be self-locked out by its
predecessor's revocation.

Two obligations come with this design, both easy to miss:

- **Test the handle through a real `encode`/`decode` round trip.** A unit test that calls the `jwt`
  callback directly with a hand-built token literal and a mocked denylist asserts the premise it also
  supplies — it stays green with a handle that never survives encoding. One round-trip test through the
  library's own `encode`/`decode` is what turns this from a class of bug into a caught regression.
- **Choose fail-open vs. fail-closed deliberately, and instrument it.** A DB error on the lookup should
  not turn every session read into a 500, so fail-open is usually right — but it silently degrades
  revocation to the marker-only path, which is the path that provably does not work. Emit a metric, not
  just a `console.error`.

One sizing note: the lookup is **not** free per request. `auth()` runs the `jwt` callback, and a Next.js
middleware that calls `auth()` to gate protected routes therefore performs the denylist read on **every**
gated request, API routes included — not only on session reads. One indexed PK lookup is usually fine;
just don't document it as costless without checking where `auth()` is called.

A second note on the same module: whatever it imports lands in the `auth.config.ts` import graph, and so
in the middleware/proxy bundle. When a logger or similar creeps in, the reflex is to defer it behind a
dynamic `await import()` — reasonable, but do not *record* that as a fix without measuring. Next inlines
dynamic imports under the **Edge** runtime (there is no runtime chunk loading there), so the lazy form
reliably defers only under the Node runtime; and a denylist module that already imports the ORM client at
top level is dominated by that regardless. Either measure the emitted bundle or state plainly that the
benefit is unverified — an unmeasured "this keeps X out of the bundle" is the same species of
confident-but-unchecked claim as the `jti` premise above.

(curaibo #153 / MR !135 is the worked example — the `jti` version reached review with green tests.)

---

## Authorization model: the Platform Service is the authorization engine, not just an identity store

The state-ownership rule has a second half that is easy to miss: the PS doesn't only own the
**principals** (users, orgs, memberships, roles) — it owns a full **RBAC engine**, and the
generated SDK ships all of it. An app that needs fine-grained authorization should **build on
that engine**, not reinvent a parallel permission system inside the app. Reinventing it is the
authorization analog of mirroring PS-owned state: a second source of truth that drifts, and that
no other PS-integrated app or the PS's own UIs can see.

**What the PS provides (SDK services already bundled):**

- **Organization permissions** — FQN-identified capabilities (`pltf:organizations:read`,
  `pltf:organizations:secrets:read`, …), each with an `internal` flag for immutable built-ins.
  Apps may register their **own** non-internal ones.
- **Organization roles** — each binds a **set of permission FQNs**. `owner` / `maintainer` /
  `member` / `service` are just the built-in defaults, not the whole model.
- **Resource permissions + resource roles** — authorization **per resource**, where a "resource"
  is an app-defined sub-entity of an org (`applies_to = {application_id, type_id}`) with its own
  per-resource memberships. This is how the PS models **per-record ACLs** (e.g. "who can see *this*
  case/document"), not just org-wide capabilities.
- **Preconfiguration endpoints** — `POST/PATCH/DELETE /preconfiguration/{organization,resource}-{permissions,roles}`
  (also features/plans/account-types — the subscription model, § *Subscriptions*).
  This is the **intended mechanism for an app to register its
  own permission/role catalog** at deploy/startup time (globally, instance-level — same shape as the
  `PLATFORM__SECRET_STORE__*` / `PLATFORM__MAIL__*` instance wiring).
- **Check endpoints** — `check_for_user_in_organization(permission_fqn, user, org)` and
  `check_for_user_on_resource(permission_fqn, user, resource)`, plus the `getAvailable*` reads. Route
  the app's authorization decisions through these instead of a hand-rolled check.

**Consequence — don't build a parallel in-app authorization stack.** An app that ships its own
permission *catalog constant*, its own *role→permission table*, and its own *check logic* — using
the PS only for the coarse `role_fqn` — is duplicating the PS engine. Source the catalog, the
role→permission bindings, and the checks from PS (register via preconfiguration; enforce via the
check endpoints; model per-record access as PS **resources**).

> **Register ≠ authorize — bind the FQN to a role, and fail closed.** Registering an org-permission
> FQN (`preconfigureOrganizationPermission`) does **not** grant it to anyone: the check endpoint
> authorizes off *roles*, so a permission bound to no role is denied for **every** user. Deploy-time
> preconfiguration must do **both** — register the FQN **and** bind it to the org roles that should
> hold it (`preconfigureOrganizationRole` → the app's **own** roles with their complete permission
> set, or `updatePreconfiguredOrganizationRole` → `permission_fqns` to extend the built-ins, with
> the instance-wide consequence described in § *Your permissions on their roles*). The binding,
> not the registration, is what makes PS authoritative. **Run the check under the *caller's* user
> token (B1), not the service/admin token** — `check_for_user_in_organization` is subject-scoped, so
> under the service identity it evaluates the *service account* and silently loses the caller; the
> admin token belongs only to the deploy-time preconfiguration. On a check where PS is unreachable,
> **fail closed** (deny) — a silent fall-back to a local decision re-creates the parallel authority
> you just removed and masks a missing binding (a deny/404 then reads as "allowed by local default").
> **One impl ⇒ no port, no mock:** since there is exactly one PS-backed authority and — unlike the
> SecretStore's dev mock — no local/dev alternative (dev runs the **full docker-compose PS** from the
> Phase-3 stack; its RBAC engine is present natively — no backend to enable, unlike the secret store's
> `local-file` — and `npm run dev` preconfigures the catalog + bindings against it), there is nothing
> to abstract: the authority is **plain functions**, not a `PermissionAuthority` port. The test seam lives at the functions and the
> app's service facade; a real port is re-introduced only if a second impl (e.g. the #93 rework)
> actually appears. Prove it with a real check round-trip against a local/real PS; a test that stubs
> `check_for_user_in_organization` to succeed is green regardless of whether any role grants the FQN.

> **A per-check network call is *not* a new cost that mandates a cache.** The PS check *replaces a
> local DB read* — but in a real deployment (managed cloud Postgres) that read is a network hop too,
> so a PS check and a DB query are comparable in cost; and in **dev** the check hits the full
> docker-compose PS on **localhost** (cheap, and the uncached path is exercised for real in the
> Phase-3 loop) — so there is no caching case in *either* environment. Keep checks **cache-free and simple by
> default**; observe the hot-path call volume (especially once per-record **resource** checks land —
> they multiply per-request checks) and add a short-TTL cache only on **evidence, not on spec**. Secret
> reads are **structurally identical** (app → PS → a managed backing store: PS's own Postgres for
> checks, an external secret store for secrets), so whether either warrants a cache is the same
> empirical, observe-and-add question — not a structural difference (§ *Secret store* → *Hot-path
> reality*).

> **Adopting PS *resources* is a lifecycle + preconfiguration obligation, not just a modeling
> choice.** Replacing an app-side `own/assigned/all` filter with PS resources means the app now
> (1) **creates and deletes a PS resource in step with the domain entity** (case created → resource
> created; case deleted → resource deleted), (2) **adds/removes resource memberships on
> (re)assignment** ("assigned" = a membership), and (3) **preconfigures the resource-permission FQNs +
> resource-roles at deploy time** — the resource analog of the org-permission preconfiguration above
> (`/preconfiguration/resource-*`). Plan the failure modes up front: a failed resource-create must not
> orphan the domain entity or silently drop all access, and the check moves to
> `check_for_user_on_resource`. This is a larger, hotter surface than org-level checks (a per-record
> check on every list/guard path — the caching note above applies most here), which is why it is
> usually its own milestone. curaibo tracks it as
> [#85](https://gitlab.com/itemis/accelerator/insolvency/curaibo/-/work_items/85).

### Preconfiguration is a deploy step — or it silently never happens

Registering the permission catalog and binding it to roles is an **instance-wide, admin-plane**
operation, so it lives in a script rather than the request path. That makes it the easiest part
of the whole integration to leave un-wired: nothing fails, nothing warns, and the app keeps
running. Three failure modes, all observed:

- **It runs nowhere.** The script exists, is tested, and is chained into `npm run dev` — but no
  deploy step ever executes it. Because a fail-closed authority denies on *"FQN not registered"*
  exactly as it denies on *"not granted"*, the result is invisible: capability checks simply
  return `false` for every non-privileged role, for months. Wire it into the deploy pipeline. A
  documented ops run with a named owner is a fallback only for definitions that do **not** ship
  with the app's code; when they do, see the third failure mode.
- **It runs and does nothing.** A mock-mode early return that exits `0` (so a mocked dev start
  does not fail) turns every other invocation into a no-op that *reports success*. Make the skip
  conditional on an explicit flag that only the dev chain passes; without it, mock mode should be
  a loud error. A command that prints "skipping" and exits 0 is indistinguishable from one that
  worked.
- **It runs after the code that needs it.** The definitions live in the app's repository, next to
  the code that uses them, and CI deploys that code on every push, while the sync is a manual
  go-live checkbox. The next change that adds a plan or feature reaches the stage without it: a
  billing sync's `createSubscription` answers `404 NO_SUCH_PLAN`, the provider's webhook keeps being
  redelivered, and a customer who paid stays on the trial. (PRISM: `prism:subscription` was missing
  on preview after the Stripe merge request, whose go-live list carried the run as a checkbox.) Make
  the deploy of the app **depend on** the sync of the same stage, so a failed or skipped sync stops
  the deploy instead of shipping code ahead of its definitions.

On GitLab CI the shape that holds up (GraphBan and PRISM run it):

- one job per stage, `preconfigure-platform-{preview,live}`, on the push pipelines of the branch
  that deploys the stage, never in merge request pipelines (the protected admin key would not
  reach them, and must not);
- `environment: { name: <stage>/platform-preconfiguration, action: prepare }`, with
  `PLATFORM_ADMIN_KEY_B64` scoped to exactly that environment (`references/idps/zitadel.md`
  § *Scope each key to the jobs that use it*); `action: prepare` hands the job the scoped key
  without recording a deployment;
- a `resource_group` per stage: plan updates are read-modify-write on instance-wide state;
- the dry run first, then the sync, so a refused feature removal fails before any write and the
  log shows the diff; never the removal override in CI;
- the app's deploy job of the stage after it: a stage of its own between the tests and the deploy
  (the deploy jobs keep waiting for every earlier stage), or `needs:` on the sync job when the
  deploy already lists its `needs:`. A sync with `needs: []` that runs beside the build, as
  GraphBan's does, is fine on its own, but then the deploy must name it in `needs:`;
- the public URL of the PS: the runner is outside the platform, so an internal route of the app's
  service binding does not reach it.

A useful property to lean on when you do run it: the reconcile should be **namespace-safe** —
read the role's current permission set, preserve every foreign FQN, replace only your own subset.
That makes re-runs idempotent, propagates added capabilities, removes demoted ones, and lets you
back the whole thing out later by emptying your own binding list.

### Your permissions on *their* roles — the leak nobody notices

Binding your `app:*` FQNs onto the PS built-in organization roles (`owner`/`maintainer`/`member`)
is the path of least resistance and what the preconfiguration API makes easy. Understand what it
means: those roles and their bindings are **instance-wide**. Binding `app:audit-log:view` onto
`maintainer` grants it to **every** maintainer of **every** organization on that instance,
including organizations that have nothing to do with your app. Namespace-safe reconcile stops you
*destroying* other consumers' grants; it does nothing about this direction.

It is harmless exactly as long as nobody else asks the PS about your FQNs — safety by
nobody-looks, not by construction — and it becomes symmetric the moment a second consumer
registers organization permissions on the same instance.

**Downstream apps owning their own roles is supported and intended**, including listing
PS-intrinsic `pltf:*` permissions in them (`preconfigureOrganizationRole` /
`preconfigureResourceRole`). The drift worry is bounded: PS permissions are API, they do not
change every release, and when they do it is a breaking change that announces itself.
`secure-platform-migrator` is the reference implementation — it declares its own **resource**
roles (`secure:tara:author`, …), each bundling `secure:*` with `pltf:resources:*`, while leaving
the **organization** roles as the built-ins it merges into. So the established shape is *own the
resource roles, extend the org built-ins*, which fits an app whose authorization is per-resource.

Decide this **early**. The cost is not the roles — it is migrating every existing membership's
`roleFqn`, plus invitations in flight. That cost is near zero at one tenant and grows with every
customer onboarded.

#### Put the creator on your role at creation, never afterwards

`createOrganization` takes `role_fqn` (SDK `roleFqn`, PS ≥ 1.7.0): the creator's membership is
created on that role in the same transaction; without it the creator gets the built-in `owner`.
**Pass it.** Do not create the organization and then switch the creator from `owner` to your role
— from PS 1.8.0 on, changing a role requires the caller to hold every permission of both the old
and the new role, and `owner` holds none of your `app:*` FQNs, so that switch answers
`403 ORGANIZATION_PERMISSION_DENIED` on every attempt and every new tenant fails provisioning. A
retry loop does not help; it is not a transient failure. Curaibo removed exactly that switch
(`adoptCuraiboAdminRole`) with no fallback in curaibo!256.

**The role must make the creator an owner (PS ≥ 1.10.0).** An owner, to the PS, is an active, human
member whose role holds `pltf:organizations:delete`, whatever the role is called: the built-in
`owner` holds it, and so does Curaibo's `curaibo:firm-admin`. A `role_fqn` whose role lacks it,
such as the built-in `member`, is refused with `400 CREATOR_ROLE_GRANTS_NO_OWNERSHIP` (arguments:
`role_fqn`, the missing `permission_fqn`), and nothing is created. So put
`pltf:organizations:delete` into the app's admin role before the stage's PS moves to 1.10.0.

**An organization never loses its last owner (PS ≥ 1.10.0).** `removeOrganizationMember` and
`updateOrganizationMembership` refuse with `409 MEMBER_IS_LAST_OWNER` (arguments:
`organization_id`, `organization_slug`, `member_id`) when the change would leave no owner: removing
the last owner, or giving them a role without `pltf:organizations:delete`, on either plane and for
the owner themselves. Pending invitations and service accounts never count as owners. The UI makes
another member an owner first, or offers deleting the organization, and then repeats the call;
treat the `409` as an expected answer, not an error page.

The same change sets a **deploy order**: the consumer that starts passing `role_fqn` needs PS ≥
1.7.0 on every stage it reaches (an older PS ignores the field, and the creator silently stays
`owner`), and it must be deployed before that stage's PS moves to 1.8.0 (otherwise the old switch
starts failing). See [Version floors and deploy order](#version-floors-and-deploy-order).

#### Owning your roles does not mean ignoring the built-ins

The PS still hands built-in roles out where the consumer does not name one: `createOrganization`
without `role_fqn` gives the creator `owner`, domain auto-join gives `member` (`owner` for the
first member) unless the domain is created with `role_fqn` / `first_member_role_fqn`, and a
resource invitation for a non-member creates the org membership as `member` unless it names
`organization_role_fqn`. So an app that owns its roles **assigns** only its own — passing the role on every one
of those levers it uses — and **reads** both vocabularies.

#### Your admin role must hold every permission it hands out (PS ≥ 1.8.0)

A user may grant, change or revoke an organization or resource role only if they hold every
permission that role carries; a change needs both the old and the new role's permissions, also for
one's own membership. It applies to `updateOrganizationMembership` / `updateResourceMembership`,
to removing a member (including the resource roles an organization removal withdraws), and to
creating, renewing and withdrawing an invitation. The rule compares permission sets, never role
names, so your own roles are covered like the built-ins. Refusals answer `403
ORGANIZATION_PERMISSION_DENIED` / `RESOURCE_PERMISSION_DENIED`, whose `permission_fqn` names the
first missing permission. Consequences for a consumer:

- **Your admin role must be a superset of every role it assigns**, `pltf:*` permissions included.
  1.8.0 gives the built-in organization `owner` `pltf:resources:secrets:read` and
  `pltf:resources:secrets:write` organization-wide; an app admin role that grants roles carrying
  them (the org `service` role carries `secrets:read`, resource `owner`/`service` carry both) needs
  them too. Curaibo's `firm-admin` gained both for this reason.
- A maintainer-like role can no longer promote to, demote from, remove or invite as a role richer
  than itself. Surface the `403` in the member-management UI as "you cannot assign this role"
  rather than as a generic failure, and offer only assignable roles where you can compute them.

Keep those two apart — they look alike and do opposite things:

| | What it is | Blast radius |
| --- | --- | --- |
| **Mapping** `owner` → your admin role, inbound | naming, for your app, a role the PS gave to one of **your** users | none outside your app |
| **Binding** `app:audit-log:view` onto `owner` | granting your capability to every `owner` on the instance | every organization, including strangers' |

Dropping the inbound **mapping** resolves every PS-assigned membership to `app_role = null`, i.e.
authorization "none" — so keep it. Dropping the **binding** is the point of owning your roles.

#### Removing an existing binding is a revocation, not a cleanup

The binding lives in the PS instance, not in your code, so deleting the binding step only stops
*re-writing* it — the FQNs stay on the built-ins forever. Invert the step instead: run the same
namespace-safe reconcile with an **empty** desired set, which removes exactly your FQNs and leaves
every foreign one untouched. Keep it running afterwards rather than deleting it; the PS goes on
handing built-in roles out, and a stray re-bind would otherwise leak unnoticed. Against a clean
instance it writes nothing.

Before the first such run on a stage, check the precondition: **no membership of yours may still
carry a built-in role**, or you take exactly those users' capabilities away. The authoritative
list of *your* organizations is your own tenant table — not the PS organization list, which also
holds organizations that are none of your business. Per instance, not per repo: preview and live
are separate checks with separate timing.

### Every local branch ahead of the PS check is a hole in the audit

A fail-closed PS authority is only authoritative for the calls that reach it. Short-circuits that
answer locally — `if (role === 'admin') return true`, a per-tenant override table, a cached
"everyone can do this" — split the decision point in two, and the split is invisible.

The concrete harm is not purity. A short-circuit for the *most privileged* role means that role
never exercises the PS path, so a PS-side failure (unregistered catalog, revoked binding,
unreachable instance) is masked for exactly the person most likely to notice it. That is how an
unregistered catalog survives months in production. If a role is genuinely non-reducible, express
that as a **role binding at the PS** — where the reconcile already derives it from your catalog —
not as an `if` in front of the call. Keep a local branch only where the PS demonstrably cannot
express the concept yet, and say so in the code with the issue that will retire it.

**Retire the short-circuit in the right order.** It is load-bearing while any of your admins can
be sitting on a role that carries none of your FQNs — the built-in `owner` of a tenant created
without `role_fqn` is exactly that case. So pass `role_fqn` on creation first and move every
existing creator off `owner`, then remove the `if`; the other order turns a cosmetic failure path
into a locked-out administrator.

**Two branches that are *not* this mistake.** A per-tenant override the PS cannot express yet is
the documented gap above — keep it thin, keyed on PS-registered FQNs, and exempt from it any role
your own settings UI refuses to reduce, so the decision cannot disagree with the matrix you
render. And **mock mode** — a dev setup with no Platform Service at all — is not a fallback: there
is no authority to consult, so answering from your catalog defaults is the honest behavior, and it
is what keeps admin-only screens usable locally once the short-circuit is gone. "Fail closed"
governs a PS that exists and did not answer. State which of the two a branch is, in the branch.

### The one thing the PS engine can't (yet) do per-tenant — and the bridge

PS org-roles and their permission sets are **global to the instance**: a role is resolved by FQN
with **no org scoping**, and preconfiguration is *"globally preconfigured."* So if an app needs
**per-tenant, runtime, customer-admin-configurable** role permissions (e.g. "in *this* firm, role
X may view the audit log; in another firm it may not"), the global org-role model **cannot express
it today** — this is the *one* legitimate reason to hold local authorization state.

- **On the roadmap:** [platform-service#93](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/93)
  *"Introduce API for managing organization-specific custom roles"* (in refinement) adds per-org
  **custom org- and resource-roles** (`create/update/deleteCustomOrganizationRole` with
  `itemis_organization_id`), bound to `permission_fqns`, gated by a new
  `platform:organization:manage-custom-roles`; `getAvailable*` will consult custom roles alongside
  preconfigured ones. Once it ships, the per-tenant role→permission binding lives **in PS** and the
  local state can be dropped.
- **Bridge until then:** keep only a **thin per-tenant override**, and key it on **PS-registered
  permission FQNs** (registered via preconfiguration) — not a wholly private catalog + table +
  enforcement. Model per-record access (case/document visibility) as PS **resources** from the
  start, so only the per-tenant *capability toggle* is local.

> **Worked example — curaibo #21 / MR !47 (anti-pattern), #66 / MR !50 (fix).** curaibo's
> fine-grained RBAC built a fully self-contained stack: a `PERMISSION_CATALOG` constant, a
> `curaibo_role_permissions` table for role→permission bindings, local `hasPermission`/`requirePermission`
> checks, and an app-side `own/assigned/all` case-visibility filter over task-assignee joins — using
> PS only for `owner/maintainer/member → admin/verwalter/sachbearbeiter`. It touched **none** of the
> PS permission/role SDK services. ADR-005 is the fix and landed **spec-only in MR !50 (merged)**:
> register the catalog as PS org-permission FQNs **and bind them to the built-in roles**, route checks
> through PS (**fail-closed**, as plain functions — one impl, so no port and no local/mock adapter to
> abstract), model cases as PS resources, and keep locally **only** the per-tenant override. **Only that override waits on
> platform-service#93** (org-specific custom roles); steps 1–3 are #93-independent. The first
> implementation attempt (MR !58) registered the FQNs but **never bound them to a role** — the exact
> register-≠-authorize footgun above, which its mock-only tests hid.

---

## Subscriptions — plans, features and seats on the Platform Service

The PS also owns the **commercial** model: what an organization has subscribed to, and which of
its members may use it. There are four objects, and they form one chain:

| Object | What it is | Scope | Who writes it |
| --- | --- | --- | --- |
| **Feature** | an FQN-identified capability an app gates on (`create:simulation`) | instance-wide | admin plane — `/preconfiguration/features` |
| **Plan** | a named bundle of feature FQNs (`create:standard`), with a customer-facing `description` (PS ≥ 1.10.0) | instance-wide | admin plane — `/preconfiguration/plans` |
| **Subscription** | one organization's terms for one plan: `num_seats`, `expiration_date`, and `active` (auto-renewal) | per org, **at most one per plan** | the app's service identity as owner of the plan's namespace (platform-service#284, PS ≥ 1.10.0), or admin — `createSubscription` / `updateSubscription` (PS ≥ 1.8.0) / `removeSubscription`; owners may also switch `active` (platform-service#282, PS ≥ 1.10.0) |
| **Seat assignment** | one member's claim on one subscription, with its own optional `expiration_date` | per (subscription, member) | members holding `pltf:organizations:manage-members` (built-in `owner`, `maintainer`), or admin |

**A plan is static; a subscription is individual.** A plan is the same for every organization on
the instance: a name and a feature set. Everything specific to one organization — how many seats,
until when, whether it renews — lives on that organization's subscription, never on the plan.

In practice the chain runs in four steps:

1. **An operator preconfigures the features and plans.** This is a deploy step.
2. **An owner buys; a subscription provisioning process records the purchase.** The owner picks a
   plan in the app and pays through the app's billing provider (Stripe, say, or the HubSpot
   backoffice). Only then does the provisioning process — a billing webhook, a sync job, a sales
   ops script, a trial grant — create the subscription with the `num_seats` and `expiration_date`
   that were paid for, and later renew, resize or remove it. The PS mirrors the billing record;
   the billing system stays the source of truth. This is the app's least-privilege machine
   identity (B2-service). Owners never set seats or expiry themselves: those are what the
   customer pays for.
3. **The organization's owners manage the seats and the renewal.** They hand a subscription's seats
   to members, take them back, and upgrade or downgrade a member by moving them to another
   subscription when the organization holds more than one. They cancel by switching auto-renewal
   (`active`) off, and may switch it back on. This is the user plane (B1).
4. **The PS answers who may use what.** `getAvailableFeature*` grants a feature to a member only
   through a subscription that has not expired and — if the subscription has a seat limit —
   through a seat of that member that has not expired either.

The endpoint, SDK-method, permission and error-code tables, and the full cascade matrix, are in
[`references/plans-and-subscriptions.md`](references/plans-and-subscriptions.md).

> [!IMPORTANT]
> **Call it "subscriptions", and keep it apart from LMX licensing.** At itemis, "licensing" also
> names the older, **LMX-based** licensing machinery of the RCP/desktop tools. That machinery is
> independent of the Platform Service, and nothing in this section reads, issues or replaces LMX
> licenses. Use "subscriptions" for the PS-driven model: in code, in ADRs, and in issues. Where
> "license" is unavoidable, for instance when a product sells both, say which one is meant, every
> time. An integrator who reads "licensing" in a PS context and reaches for the desktop tools'
> licensing concepts is designing the wrong system.

**Features are not permissions.** Keep the two apart. A *permission* says what a member's **role**
allows (§ *Authorization model*); a *feature* says what the **organization subscribed to**. Using
a paid feature usually needs both checks. Folding one into the other couples billing to RBAC: with
a "premium" role, or a permission per plan, a downgrade turns into a role migration.

### What the PS enforces — and what it only stores

This table decides the design. It describes PS **1.10.0**, which completed the model with four
changes:
[platform-service#281](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/281)
(expired subscriptions grant nothing),
[#282](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/282) (owners switch
renewal), [#283](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/283)
(feature access honors seats) and
[#284](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/284) (a service
identity syncs the subscriptions to its own plans). **All four ship with PS 1.10.0.** Design for
1.10.0, and on a stage still below it fill each gap with the *bridge* the last column names: it
lives in one module and is deleted once every stage runs 1.10.0 or later.

| Rule | Enforced by the PS? | So the app must… |
| --- | --- | --- |
| Subscription `expiration_date` | **Yes** (#281, PS ≥ 1.10.0): an expired subscription contributes no plan and no feature to `getAvailablePlan*` / `getAvailableFeature*` | rely on it. *Bridge below 1.10.0:* drop expired subscriptions in the app's check |
| Subscription `active` | **Not an access rule.** `active` is the auto-renewal flag: `false` means "does not renew", and the subscription keeps granting access until its `expiration_date` — and, without one, indefinitely: switching renewal off never ends access by itself | never deny access because `active` is `false`. To end access, the provisioning process sets `expiration_date`; owners cannot |
| Seats count in the feature check | **Yes** (#283, PS ≥ 1.10.0): under a seat limit only members holding a seat get the plan's features; with `num_seats: null` every member does. A service identity or admin token gets the organization-level answer, seats not considered | rely on it, and ask on the member's own token. *Bridge below 1.10.0:* compose the per-member check in the app (§ *Checking feature access at runtime*) |
| Seat `expiration_date` | **Yes** (#283, PS ≥ 1.10.0): an expired seat counts as no seat | rely on it. *Bridge below 1.10.0:* evaluate it in that same check |
| Who changes what on a subscription | **Yes** (PS ≥ 1.10.0): creating and removing it, `num_seats` and `expiration_date` only by a service account that owns the plan's namespace — in every organization, no membership needed, no other namespace's plans ([#284](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/284)) — or the admin plane; `active` also by holders of `pltf:organizations:manage-renewals`, which the built-in `owner` carries (#282) | provision on the app's service identity, registered as owner of the app's namespace; put the owner's renewal switch on the owner's token. *Bridge below 1.10.0:* provisioning needs the admin plane, in a process of its own outside the app runtime, and the switch goes through that process |
| Seat count ≤ `num_seats` | **No** on assignment: the count is never compared with the assigned seats when a seat is added. Since 1.8.0 `updateSubscription` refuses to lower it below the assigned count (`409 NUM_SEATS_BELOW_ASSIGNED_SEATS`), and a negative count is refused (`422 INVALID_NUM_SEATS`) | enforce the limit before assigning |
| Seat holder is an org member | **No.** Any existing user id is accepted, pending invitees included. The `updateSeatAssignment` description says it adds the user to the organization; **it does not** | check membership before assigning |
| Seat holder is a person | **Yes**, since 1.6.2: `422 MEMBER_IS_NOT_HUMAN` | filter machine principals out of seat pickers |
| Seats released when a member leaves the org | **No.** The seats stay (source TODO) | remove them as part of removing the member |
| One subscription per plan per org | **Yes**: `409 ALREADY_EXISTS` | read a 409 as "already subscribed" |
| Changing an existing subscription (seat count, expiry, `active`) | **Yes** since 1.8.0: `updateSubscription` changes it in place and keeps its `id` and seats. Below 1.8.0 there is no update endpoint | call `updateSubscription`; on an older PS, delete + recreate, which **cascades every seat away** (below) |

[platform-service#104](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/104)
("Plans / subscriptions with seats") is where seat-limit enforcement on assignment and automatic
assignment are planned; none of it is implemented yet. The change runs in one direction: the PS
taking enforcement over. So write every app-side check — the bridges and the rows still marked
**No** — so that it can be removed later. Keep them in one module, in the style of the thin
per-tenant override in § *The one thing the PS engine can't (yet) do*, not spread across call
sites, and re-check this table against the PS version each stage runs.

### Naming plan and feature FQNs

Features and plans are **instance-wide**, like roles and permissions: every app on the instance
sees them, and an FQN **cannot be renamed** afterwards. The PS enforces only the syntax: at most
**36 characters**, matching `^[a-z0-9-]+(:[a-z0-9-]+)*$` (anything else is `422`). The conventions
below come from the consumers in production (CREATE's `create:*`, ANALYZE's `analyze:*`) and from
the permission and role FQNs they sit beside:

- **Shape: `<namespace>:<name>`, exactly two segments.**
  - **Namespace.** The app's short product name, the same one its permissions and roles use
    (`create`, `analyze`, `secure`).
  - **Name.** Lowercase kebab-case.
  - **Why two segments.** Permission FQNs carry a resource segment (`pltf:organizations:read`); a
    feature does not need one, and 36 characters leave little room for a third.
- **`pltf:` is reserved** for the Platform Service's own FQNs. Never define features or plans in
  another app's namespace.
- **A feature names what a member can *do*,** not the plan or the screen that offers it:
  `create:simulation`, `create:generate-code`, `analyze:global-filter`. Prefer a verb-object
  phrase where a bare noun is ambiguous (`create:read-models`, not `create:models`).
- **A plan names what a customer *subscribes to*:** the tier or offering, such as `create:free`,
  `create:standard` or `analyze:developer`.
  - **Keep changing values out of the FQN.** Price, seat count, billing period and year are
    subscription properties or billing details. Put into an immutable FQN, they are wrong the day
    they change: not `create:standard-5-seats`, not `create:pro-2026`.
  - **Keep plan and feature FQNs distinct.** The PS keeps them in separate tables, so
    `analyze:dashboard` could be both, but every log line and review would then be ambiguous.
- **`name` is a human-readable label**, and `description` says what the feature enables:
  `Dashboard` / `Show the ANALYZE dashboard`. Don't copy the FQN into `name` in another spelling
  (`CREATE_READ_MODELS` is the existing counter-example).
- **A plan's `description` is customer-facing** (PS ≥ 1.10.0): the short sentence an upgrade
  prompt or a pricing page shows next to the plan's `name`, saying what the plan is for. Keep it in
  the sync's declaration rather than in the frontend next to the plan FQN. Every plan response
  carries it; a plan never given one reads back as the empty string. An older SDK silently drops
  the field, since the generated models map named fields only, so read it only after the SDK moves
  to 1.10.0.
- **Never use the feature set for bookkeeping.** A migration-version marker stored as a feature
  (`create:migrations:<version>`) shows up in every consumer's view of the instance's features.
- **Validate the namespace in the script that writes them, before writing.** The syntax check
  cannot catch a typo that is itself valid. ANALYZE's definitions carry `anaylze:custom-metrics`,
  a transposition that passed the syntax check and cannot be renamed, so it lives on, labeled
  "Deprecated". The `secure-platform-migrator`'s `owned_namespaces` guard covers only the
  permissions inside organization roles, which is how the typo got through ([secure-platform-migrator#22](https://gitlab.com/itemis/solutions/sec/secure-platform-migrator/-/work_items/22)).

### Preconfiguring plans and features: a declarative sync, not a migration chain

The preconfiguration writes are **create-only**: `preconfigureFeature` and `preconfigurePlan`
answer `409 ALREADY_EXISTS` for an FQN that already exists. So make the deploy step a
**declarative sync**:

- **Keep the desired features and plans in code or configuration.** For each entry, `POST`; on
  `409`, `PATCH` (`updatePreconfiguredFeature` / `updatePreconfiguredPlan`). An existence check
  with `GET` first works too, but only if it treats **`404` alone** as "absent": a check that reads
  every error as absent turns an outage into a wave of doomed `POST`s.
- **Write features before plans.** A plan naming an unknown feature fails
  `406 INVALID_FEATURE_SET`.
- **Rely on it converging.** A re-run changes nothing, and a run that died halfway is completed by
  the next one.

Everything in § *Preconfiguration is a deploy step* applies unchanged. The step can run nowhere, or
run and do nothing, and a fail-closed feature access check hides both failures. Verify by reading
`/preconfiguration/plans` back.

Two write semantics are traps:

- **`updatePreconfiguredPlan` replaces the plan's whole feature set, at once, for every
  subscriber.** Removing a feature from a plan takes it away from every organization on that plan
  at its next check, with no migration and no notice. Treat a feature removal as a breaking change,
  and have the script print the diff it is about to apply.
- **`deletePreconfiguredPlan` cascades.** It deletes every subscription to the plan, and every seat
  assignment with them, with no `409` and no guard. So the script must **never delete a plan**
  merely because the plan is no longer declared. Retiring a plan is a data migration: move the
  subscribers first, then delete, by hand. Deleting a feature silently removes it from every plan.

> **Closer to the target: `secure-platform-migrator`.** The migrator used by SECURE and ANALYZE
> declares features and plans in YAML (`migrations/analyze.setup.yaml`) and applies them with a
> get-then-create-or-update sync. Two gaps remain in it, both tracked in [secure-platform-migrator#22](https://gitlab.com/itemis/solutions/sec/secure-platform-migrator/-/work_items/22): the existence check reads *any* error as
> "absent", and its namespace guard skips features and plans (above). Its subscription seeding
> (`test-fixtures.yaml`) also removes and recreates each listed subscription on every run, which
> deletes that subscription's seats every time. That is harmless for fixtures, but the pattern
> must not be copied to real organizations.

> **Worked example (anti-pattern): create-web-backend `platform-migrations`.** CREATE, itemis's
> statechart-modeling product, defines its plans in a chain of timestamped migrations. Each one
> calls `preconfigureFeature` / `preconfigurePlan` imperatively, and the chain records the applied
> version as a fake feature named `create:migrations:<version>`. Three consequences follow:
>
> - A migration that fails after its first write can never be re-run: the next run hits `409` on
>   the write that already succeeded, and the version marker was never written.
> - The marker shows up in the instance's features.
> - A migration merged later but carrying an older timestamp is skipped without a word.
>
> Its `20250407110000_define_production_plans.ts` shows the replace semantics too: it cut
> `create:free` down to a single feature, retroactively, for every free organization. A declarative
> sync has none of these failure modes.

### Creating and changing subscriptions is a sync from billing, on the service identity

A PS subscription **mirrors** a record whose source of truth is the billing system: a Stripe
subscription, a HubSpot deal. Whatever keeps the two in step — a billing webhook handler, a CRM
sync (platform-crm-sync-service for HubSpot), an ops script — is the **subscription provisioning
process**. It runs on the app's least-privilege machine identity (§ *B2*, B2-service), and its
authority comes from **owning the app's namespace**, not from an organization role
([platform-service#284](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/284),
PS ≥ 1.10.0):

- **The preconfiguration deploy step registers the identity** as owner of the namespace, the
  first segment of the app's plan FQNs: `registerNamespaceOwners` (`PUT
  /preconfiguration/namespaces/<app>`, body `{ service_account_subject_ids: [...] }`, admin
  plane), declared per stage like the plans. The list **replaces** the previous
  owners, so a script that adds one identity must send the others too; `getNamespaceOwners` reads
  it back. The identity must have authenticated once, so that its service-account record exists.
  A namespace can be registered before any plan exists in it. `pltf` is refused, and so is
  anything that is not an FQN segment.
- **It may then create, change and remove the subscriptions to the app's plans in every
  organization**, and read them, with no membership there. That is the shape a billing sync needs:
  a customer can be any organization on the instance, including the personal organizations the PS
  creates at first login, which no app is ever a member of.
- **It names those organizations by id, never by slug**, outside the organizations it is a member
  of. There, `getSubscriptions` lists the subscriptions to its plans (an empty list when there are
  none), and `getSubscription` answers `404 NO_SUBSCRIPTION_FOR_PLAN` for anything it cannot read,
  whatever the id, so the answer never reveals whether the organization exists. Store the
  organization id on the billing record at checkout.
- **It cannot touch another app's plans** (`403 NAMESPACE_PERMISSION_DENIED`), and it gains no
  access to the organization's data: secrets, resources and members stay behind membership roles.
  Ownership is checked on every request and honored for service accounts only: a person's token
  never qualifies, whatever the registry says. Removing an owner stops its future writes and leaves
  the subscriptions it wrote alone.

The `owner` role holds none of this. The admin plane can still make the subscription calls, but an
app has no reason to. The one write owners make themselves is the renewal switch (§ *Switching
renewal is owner work* below).

> [!WARNING]
> **Do not grant the `service` role to reach subscriptions.** `service` carries read access to
> every organization and resource secret (§ *B2*), so granting it in the organizations an app bills
> — personal organizations included, which every itemis product shares — hands the app every other
> product's secrets there, and still needs a fresh ops grant for every new organization.
> graphban!98 built exactly that before #284 was redesigned.

*Bridge below PS 1.10.0:* the PS takes only the admin plane for these calls. On such a stage, run
the provisioning process as a separate process holding the B2-admin credential, never in the web
app or worker, and move it onto the service identity once every stage runs 1.10.0. The deploy
order per stage is: PS 1.10.0 → the preconfiguration step registers the namespace owner → the
process switches credentials.

**A purchase reaches the PS last.** The owner chooses a plan in the app, the app hands them to the
billing provider's checkout, and the provider's confirmation (a webhook) reaches the provisioning
process, which creates the subscription with the paid-for seats and period. The app's request
path never creates a subscription, not even after a successful checkout redirect: the redirect is
user-controlled, the webhook is not.

**How the billing provider's side is built** — tying the payment to the organization, refetching
versus applying events, the provider state → `active` / end / seats mapping, checkout and portal,
the open webhook, setup and tests — is in
[`references/billing-providers/index.md`](references/billing-providers/index.md), with one file per
provider: [`stripe.md`](references/billing-providers/stripe.md) for Stripe.

**No billing system yet? Build a stub, not a shortcut.** The tempting shortcut is an owner-facing
"book" button whose handler writes the plan straight to the PS through the service identity. That
lets owners grant themselves entitlements, with the app's own role check as the only gate, since
the PS cannot tell which user a service-identity call is made for. Establish the final flow from
day one instead, with a stub standing in for the billing provider:

**owner request → billing stub (checkout) → signed webhook → backend → service identity → PS**

- **Model the stub on the provider you expect** (for Stripe: a checkout session, then
  `checkout.session.completed`, `customer.subscription.updated`, `customer.subscription.deleted`),
  so replacing it swaps an adapter, not the flow.
- **The stub owns the terms.** It decides plan, seats and period end, and the webhook carries them;
  the app's request only starts a checkout for *(organization, plan)*.
- **Only a webhook whose signature verifies writes** (an HMAC secret shared with the stub), and it
  is idempotent on the stub's event id, since providers re-deliver.
- **Cancel goes through the stub too**: "cancel at period end" → webhook → `active: false`; at the
  period end a second webhook sets `expiration_date`.
- **Treat the stub as an external party**, whether it is a small separate app or a module behind a
  profile: the app never trusts it beyond the signed webhook.

**"Changing a subscription" means changing a property of one that already exists**: its seat count
(the customer buys three more seats), its `expiration_date` (a renewal moves the period end; a
refund or a failed payment pulls it in), or its `active` flag (auto-renewal). Moving a *member*
between plans is not in this group: that is a seat operation (below), done by the owners.

**Cancel is not remove.** Cancelling is `active: false`: the organization keeps what it paid for
until `expiration_date`, then loses access.

**A subscription without `expiration_date` never ends.** Neither `active: false` nor anything else
takes access away from it — it is what the LMX licensing of the desktop tools calls a *perpetual*
license. That suits a grant that really is meant to last. For anything that can be cancelled —
an interim booking, a trial, a manual grant — the app's sync has to set `expiration_date` when the
cancellation is processed (to the end of the paid period, or to now), since owners cannot set it
themselves. `removeSubscription` is irreversible — it
cascade-deletes every seat assignment — and is an ops clean-up step for subscriptions that are
long expired or were created by mistake, never the "cancel" button.

Five rules follow:

- **Write only what the billing system says.** The sync takes seats, period and plan from the
  billing record (the verified webhook payload, or a fetch from the provider's API), never from a
  user request: the service identity can write any terms, so a request path that passes
  user-supplied terms to it hands users the seats and expiry they are not allowed to set. A trial
  at signup is a billing decision too: create it at the provider, or enqueue it for the sync with
  terms the app fixes, never ones the request carries.
- **Name the organization explicitly** (`organizationIdOrSlug`). Take it from state the billing
  side owns, such as the organization id stored on the customer record at checkout. Never derive it
  from the user's *current default organization*: that changes when the user switches, and the
  subscriptions then split across organizations.
- **Change a subscription with `updateSubscription` (PS ≥ 1.8.0).** `PATCH
  /organizations/{organizationIdOrSlug}/subscriptions/{planFqn}` changes `num_seats`, `active` and
  `expiration_date` in place: a field left out stays, an explicit `null` clears `num_seats`
  (unlimited) or `expiration_date` (no expiry). The subscription keeps its `id` and every seat
  assignment. Lowering `num_seats` below the seats already assigned is refused with
  `409 NUM_SEATS_BELOW_ASSIGNED_SEATS` (its arguments carry both counts) and nothing changes: decide
  *which* members lose their seat, tell the owners, remove those seats, then lower the count. The
  plan itself cannot be changed; that is a new subscription. Unknown subscription or organization
  answer `404 NO_SUBSCRIPTION_FOR_PLAN` / `404 NO_SUCH_ORGANIZATION_SLUG`.
- **Below 1.8.0, changing a subscription is delete + recreate, and the delete takes the seats with
  it.** `removeSubscription` → `createSubscription` cascade-deletes every seat assignment and gives
  the subscription a new `id`. The safe sequence there: snapshot `getSeatAssignments`, recreate,
  re-apply the snapshot with `updateSeatAssignment` (an upsert), as **one idempotent sync** that
  fails loudly — a failure between the delete and the create leaves the organization with no
  subscription and no seats. Drop this workaround once every stage runs 1.8.0.
- **Don't read a PS error as "not subscribed".** A sync that maps any `ResponseError` from
  `getSubscription` to "inactive" makes a transient outage look like a cancellation. The cancel
  path then does nothing, and the activate path writes for no reason. Branch on
  `404 NO_SUBSCRIPTION_FOR_PLAN` only; retry everything else.
- **Read `409 ALREADY_EXISTS` from `createSubscription` as "already subscribed"**, not as a
  failure. Otherwise a check-then-create race, such as two concurrent signups, throws.

### A trial at first login: the app is the trigger, a small backend holds the identity

The PS emits no event when a new user appears. It creates the user's first organization at the
first login, so the first place that sees a new account is the app, when its subscription check
finds nothing in the app's namespace. A desktop or other public client cannot hold the namespace
owner's key, so the app asks a small backend of its own that does (prism.app#380,
`packages/trial-service`). The rules that held up there:

- **The terms are the backend's, never the request's.** Plan, `active: false` (no renewal), one
  seat, the end date. The request carries only the user's own access token, forwarded as is.
- **Check the forwarded token before acting on it.** Its `azp`/`client_id` must be one of the
  app's own login clients (not any client the PS accepts), and `getCurrentUser` must return
  `kind: 'human'`. The PS validates the rest on the first call.
- **The trial goes into the user's current organization, which the user must own.**
  `getDefaultOrganization` with the user's token returns it with the caller's `role_fqn`; refuse
  anything but `owner` (the owners decide what their organization subscribes to). In PS 1.10.0 it
  answers `409 MISSING_DEFAULT_ORGANIZATION` when no default is set: refuse, do not pick one.
  Resolve the organization once and name it by id in every later call.
- **Never select the organization by its name or kind.** The organization the PS creates at first
  login is called "Personal", but the PS stores no marker that sets it apart, and nothing else
  should either: a user turns it into a company organization by inviting others and renaming it,
  and a domain organization can become the default instead. "Default" only means *current*, the
  organization used when none is named. Code that looks for `name === 'Personal'`, or treats
  personal and company organizations differently, breaks on the first rename.
- **Subscription on the service identity, seat on the user's token.** The namespace owner may
  create and read the subscription in any organization by id, but not write seats; the owner may
  (`pltf:organizations:manage-members`). So: `createSubscription` as namespace owner, then
  `updateSeatAssignment` for `user.id` with the forwarded token, with the subscription's end date.
- **Make it idempotent, and keep an ended trial ended.** Read the subscription first, create on
  `404`, read again on `409`. A repeat call after a failed seat write only repeats the seat
  write; an expired trial gets no seat and no new terms.
- **In the app, a refusal is an answer, not an outage.** The backend refuses on purpose in
  ordinary cases (`403 NOT_OWNER` for a member of a team organization, `403 TRIAL_USED`,
  `409 NO_DEFAULT_ORGANIZATION`). The app must read a `4xx` with an error code as "no trial":
  show the state without a subscription, with the upgrade offer, and stop asking until the next
  sign-in. Only a `5xx` or a network failure is "could not check", retried on the next check.
  Treating every non-2xx as a failure leaves those users on "could not check your subscription"
  for good, hides the upgrade link, and posts to the backend on every check (prism.app!254 review).
  Test a refusal, not only a `502`.
- **The app's check must read the same organization.** If both the app and the backend follow the
  default organization, they agree only while the user does not switch (§ *Name the organization
  explicitly* above). Fine for a first-login trial; once the app lets users switch organizations,
  pass the organization id explicitly on both sides.
- **One trial per organization is not one per person.** A user who creates another organization
  owns it and could start a second trial there. A cheap check closes most of that: before
  creating, list the user's organizations (`getOrganizations`, user token) and refuse
  (`403 TRIAL_USED`) when another of them has a subscription to the trial plan (`getSubscription`
  as namespace owner, `404` = none). It is not complete: it sees only current memberships (leave
  the organization, get a new trial) and is not atomic with the creation. Closing it needs the PS:
  a per-person record of trials, or refusing organization creation to a user who holds a trial
  seat. Record what remains as a residual risk.

### Switching renewal is owner work — and the app keeps billing in step

Owners cancel a subscription, or take the cancellation back, by switching its auto-renewal:
`updateSubscription({ organizationIdOrSlug, planFqn, updateSubscriptionRequest: { active } })`
under the owner's **own** token (B1). It needs `pltf:organizations:manage-renewals` in that
organization, which the built-in `owner` role holds; an app that owns its roles puts it into its
owner role. A user without it gets `403 ORGANIZATION_PERMISSION_DENIED`. A user request that also
carries `numSeats` or `expirationDate`, even as `null`, is refused with
`403 SUBSCRIPTION_FIELD_NOT_WRITABLE`, and nothing changes in either case
([platform-service#282](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/282),
PS ≥ 1.10.0). So send `{ active }` alone, and check that the client does not serialize unset
fields as `null`, which the PS reads as an attempt to clear them. *Bridge below 1.10.0:* the PS refuses every user token here, so the app's
backend forwards the switch to the provisioning process.

**The PS tells nobody about the switch.** It has no webhook or event for subscription changes, so
the billing provider keeps renewing and charging until the app tells it otherwise. `active` is the
one field both sides may change, so the app keeps them in step itself, in one of two shapes:

- **Push.** The app's backend makes the PS call and then cancels (or resumes) the renewal at the
  billing provider. Back it with the reconciler below, since the second call can fail after the
  first has succeeded.
- **Reconcile.** A sync job polls `getSubscriptions` per organization, compares with the billing
  system and applies the differences. This is the design of
  [platform-crm-sync-service](https://gitlab.com/itemis/solutions/pltf/platform-crm-sync-service),
  whose adapter polls the PS and whose sync service diffs against HubSpot.

Either way, ownership per field is fixed: `num_seats` and `expiration_date` flow from billing to
the PS only; `active` may change on either side, and a change on one side is copied to the other.

### Seat management is owner work, on the owner's own token

Assigning and revoking seats are ordinary B1 calls:

- `updateSeatAssignment` / `removeSeatAssignment` need `pltf:organizations:manage-members` in that
  organization, which the built-in `owner` and `maintainer` roles hold.
- `getSeatAssignments` / `getSeatAssignment` need `pltf:organizations:list-members`, which
  `member` and above hold.
- An app that owns its roles (§ *Your permissions on their roles*) must put both `pltf:*`
  permissions into them, or its admins get `403 ORGANIZATION_PERMISSION_DENIED`.
- The `service` role holds neither, so a B2-service process can read subscriptions, plans and
  features, but **not** seats.

The app-side rules that fill the enforcement gaps above:

- **Enforce the limit before the `PUT`.** Count `getSeatAssignments` against `num_seats`.
  - **Unlimited is `null`.** Since PS 1.8.0 that is the only spelling: `createSubscription` and
    `updateSubscription` refuse a negative `num_seats` with `422 INVALID_NUM_SEATS`, and `0` is a
    valid, finite count. Subscriptions stored earlier with a negative count (the PS's own old
    tests used `-1`) are left as they are, so an app reading existing data should still treat a
    negative stored count as unlimited or flag it.
  - **Mind the race.** Count-then-assign races when two owners act at once. For small organizations
    that is usually acceptable; otherwise serialize per (organization, plan) in the app.
- **Assign seats only to members.** Check that the target is a `MemberType.User` (`'user'`) member
  of the organization. Decide explicitly whether a pending `MemberType.Invitation` member may hold
  a seat, since the PS allows it.
- **Upgrade and downgrade are moves between subscriptions: make before break.** First call
  `updateSeatAssignment` on the target plan, then `removeSeatAssignment` on the source, so the
  member is never without a seat mid-move. There is no atomic move:
  - **A failure between the two calls leaves a double seat**, not a member without access. The next
    move cleans it up.
  - **The PS enforces no limit**, so the transient extra seat does no harm there. Count it
    correctly in your own limit check.
- **Release seats when a member leaves.** Removing an organization membership leaves that member's
  seats in place. So remove the member's seat in every subscription of the organization **before**
  removing the membership. In that order, a failure halfway leaves a member who still holds a seat
  and is still listed; in the other order it leaves a seat nobody's member list shows.
- **Machine principals cannot hold seats** (`422 MEMBER_IS_NOT_HUMAN`). Filter them from the seat
  picker the same way as from member lists.
- **`PUT` with `{}` clears a seat's `expiration_date`.** Send the value you want on every call.

### Checking feature access at runtime

Nothing about plans or features is in the access token. **The PS is the feature access check**:
under the user's own token (B1), `getAvailableFeaturesWithDetails({ organizationId })` returns the
features this member may use in this organization, and `getAvailableFeatureWithDetails({
featureFqn, organizationId })` answers `200` or `403 FEATURE_NOT_AVAILABLE` for one of them. Both
count only subscriptions that have not expired (platform-service#281) and, under a seat limit, only
plans in which the member holds a seat that has not expired (#283). `active` plays no part. The
same holds for organization-wide and seat-based products alike: a subscription with
`num_seats: null` simply grants every member. The `403` also comes back for an FQN that does not
exist, so a typo reads as "not subscribed".

**Calling as a service identity.** These endpoints take the member from the token. A B2 identity
(service account) or the admin plane has no seat of its own, so it gets the organization-level
answer: the features of every subscription that has not expired, seats not considered (#283,
PS ≥ 1.10.0). There is no parameter naming a user, and `itemis-on-behalf-of-user-id` stays reserved
for admin tokens. So check a member's access on the member's own token; a backend that needs one
user's answer forwards the user-plane token it already holds for that user. Use the B2 answer only
for what it is: "does this organization subscribe to anything granting this feature at all".

**Bridge below PS 1.10.0.** #281 and #283 both ship with 1.10.0. Below it the PS returns every
subscribed plan's features to every member, even after the subscription expired and with or without
a seat. On a stage still below 1.10.0 the app composes the per-member check from four calls, in the
one module that holds its other PS gap-fillers, and deletes it once every stage runs 1.10.0 or later:

1. `getSubscriptions({ organizationId })`, keeping those that have not expired. Do **not** filter
   on `active`: an organization that switched renewal off keeps its access until
   `expiration_date`.
2. For each subscription with a seat limit, `getSeatAssignment({ planFqn, memberId })`. A `404`
   means no seat; otherwise check the seat's own expiry. A subscription with `num_seats: null`
   grants every member without a seat lookup.
3. `getAvailablePlansWithDetails({ organizationId })` for each plan's `featureFqns`.
4. The union of the features of the plans that passed.

Run it under the **user's** token (B1): members hold `list-members`, the `service` role does not.

The rules that apply to permission checks apply here too:

- **Take the plan → feature mapping from the PS, never from a table in the app.** The PS already
  holds the mapping. A hard-coded copy (`FREE_PLAN_FEATURES = […]`) is a second source of truth
  that silently disagrees from the day a plan changes. This is the mirror problem of
  § *State ownership*, applied to subscriptions.
- **Always pass the organization explicitly** (`organizationId`). Without it, an end user silently
  falls back to their *default* organization.
- **Fail closed.** A PS error means "no access right now" and is surfaced as an error the user
  can retry, never as a fallback to "allowed".
- **Resolve once per session, not per request.** Subscriptions change on a billing timescale, so
  cache the resolved feature set in the session, like `app_role` (§ *Deriving the app role*), and
  refresh it on token rotation. A downgrade then takes effect within one access-token lifetime.
  `GET /subscriptions` also has an open timeout issue
  ([platform-service#146](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/146)),
  which is one more reason not to call it on every request.
- **Compare timestamps in UTC.** `expiration_date` is stored without a timezone and serialized as
  UTC.

> **Worked example (anti-pattern): create-web-backend at runtime.** CREATE's feature check breaks
> most of these rules:
>
> - **Hard-coded mapping.** It maps plans to features through a hard-coded table
>   (`PlatformPlanAdapter.kt`, marked `TODO`), while the PS's `getAvailableFeaturesWithDetails`
>   goes unused.
> - **Seats ignored.** It computes features per organization, so every member of a STANDARD
>   organization gets every STANDARD feature, whatever `num_seats` says.
> - **No working cache.** Its per-request cache flag is never set, so every check queries the PS
>   again.
> - **Default organization.** It resolves the organization from the user's *default*.
> - **Errors swallowed.** Its Stripe sync reads any PS error as "inactive".
>
> The migrations and the runtime also carry the plan contents in three places that only a
> "keep in sync" comment ties together.

---

## The auth planes — keep them distinct

"Integrate the Platform Service" conflates mechanisms that differ in **who acts** and **when**.
Getting them separated is the single most important thing an integrating app does.

Since PS 1.6.2 there are **three actors**, and only two of them exist at runtime:

| | **User** | **Service** | **Admin** |
| --- | --- | --- | --- |
| Who is acting | A human via the browser | The app itself, no human present | An operator running a script |
| When | login + every user request | runtime, user-less work | **ops time only** (deploy steps, one-off repair) |
| IdP construct | Public **OIDC client** (PKCE, no secret) | Service identity, role `platform/service-account` | Service identity, role `platform/admin` |
| Credential | None (PKCE) | Private key JWT (preferred) | Private key JWT (preferred) |
| Authority comes from | the user's **org / resource membership** | its **org membership** — the per-org **`service`** role | the role itself — instance-wide |
| Reach if leaked | that one user's rights | the orgs that granted it, read-only | **every endpoint, every tenant** |
| Where the credential lives | the login flow; token held server-side | app + worker environment | ops secret store — *not* the app environment |

The older two-plane vocabulary (**Plane A** = end-user OIDC, **Plane B** = backend → PS) still
maps onto this and is used throughout these skills: Plane B splits into **B1** (forward the
user's token — the *User* actor) and **B2** (a machine identity), and B2 in turn into the
**Service** and **Admin** actors above.

The distinction that matters operationally is the **runtime / ops-time** split: a long-lived
process serving untrusted input should hold the *service* credential and nothing more. The admin
credential belongs to work that is genuinely instance-wide — registering a global permission
catalog, rewriting built-in role bindings — and is supplied for a single run.

A leaked end-user artifact is low-impact (public client, PKCE). A leaked *service* credential
reads secrets in the orgs that granted it. A leaked *admin* credential can act on **every**
organization. Never let a machine credential reach an end-user surface (the client bundle).

> **Audience vs. actor — a subtlety the table flattens.** The "Plane A audience = the app" cell is
> true for the **ID token** (`aud = the app's client_id`; it authenticates the user *to the app*).
> The **access token** is a *different* token: its `aud` is the **resource server(s) that consume
> it** (RFC 9068), never the calling app — the app is the **client** (`azp`/`client_id`). So the
> plane distinction is **actor, not audience**: a service identity (B2) vs. the end-user via the
> app's OIDC client (B1).
>
> Once the chain holds more than one resource server (the app's own backend validating tokens, a
> service behind it, the PS), the access-token `aud` is a real design choice on a spectrum:
> **per-hop token exchange** (RFC 8693 — each token a single `aud`, narrowest blast radius, most
> ceremony) ↔ **trust-domain audience** (one multi-`aud` token; every RS in the chain accepts its
> own audience — minimal config, but the token is replayable across all of them). Under
> user-token-first you request **one `:aud` scope per target** so the AT carries every audience it
> must satisfy (e.g. `aud = [app, platform-service]`). The shared-audience shortcut is fine within
> **one trust tier**, with **distinct per-product audiences** (so app-X tokens ≠ app-Y tokens at
> the PS) and short TTLs; switch a hop to token exchange the moment it crosses a trust boundary. A
> resource server's `allowed_audiences` is a **list** — the downstream enumerates the upstream
> domains it accepts. And the user-plane authz relaxation is **audience-strategy-agnostic**: it
> keys on whether `aud` is enforced *at all*, not on which audience.

### MCP clients — a second frontend, through authsome-mcp-proxy

An app that lets an external MCP client (Claude Code, claude.ai) call it as the signed-in user
does **not** build an OAuth server and does **not** add a new plane. It puts
[authsome-mcp-proxy](https://github.com/stephaneberle9/authsome-mcp-proxy) in front of its MCP
endpoint. The proxy is the authorization server toward the MCP client, an ordinary OIDC
application toward the IdP, and forwards the **user's IdP access token unchanged** to the app. The
endpoint is a pure resource server and calls the PS with that token — Plane B1, exactly like a
browser request.

Five things are settled and easy to get wrong:

- **No token exchange and no dedicated audience.** The MCP path is a second frontend to the same
  backend, and the web UI already shares audience and token with it. The IdP token stays between
  proxy, app and PS; the MCP client only holds the proxy's own token. Condition: the proxy's OIDC
  application is dedicated to the product and lives in the product's IdP project.
- **The proxy's `client_id` goes into the PS instance's `allowed_client_ids`**, per stage. The
  forwarded token's `azp` names the proxy, not the web app. Forgetting it yields `403` for every
  user, with a message that blames the user.
- **The proxy's ZITADEL application must issue JWT access tokens.** With the default opaque
  tokens sign-in succeeds and every tool call gets `401`.
- **One proxy instance per product and per stage**, each with its own host name, IdP application,
  signing key and token store. Which MCP clients may connect is enforced in the proxy
  (`ALLOWED_CLIENT_IDS`), because the app cannot tell clients apart.
- **Adding the proxy's application makes the web app's session cookie chunked.** ZITADEL lists
  every application of the project in the tokens' `aud`, so one more application in the
  product's project lengthens every token the web app receives. The session JWT embeds those
  tokens; once it passes about 4 KB, Auth.js splits the cookie into `authjs.session-token.0`,
  `.1`, … and sets no cookie under the bare name. The app's own session handling copes, but
  anything that looks the cookie up **by its exact name** breaks without an error of its own:
  a middleware check, an edge guard, an e2e test. In curaibo, seeding the proxy's application
  in CI (`curaibo@bf017695`) turned `develop` red in the logout e2e test, which expected
  `authjs.session-token` after login (fixed by curaibo!426, which treats the base name and its
  `.N` chunks as one cookie). Before adding the proxy, search the app and its tests for the
  cookie's literal name. *(2026-11-16.)*

Everything else — the IdP application's settings, the proxy's configuration, what the endpoint
must answer on an outage, known limits, rollout order and a symptom table — is in
[`references/mcp-connector.md`](references/mcp-connector.md).

### Plane A — end-user OIDC (example: Next.js + NextAuth)

- Register a **public** client in the IdP using **PKCE** (auth method "none"); no
  client secret in app code.
- Configure the provider with `issuer` + `clientId` from env; behind a reverse proxy
  set `trustHost: true` (NextAuth) so forwarded-host validation passes.
- Validate env with a schema (e.g. `@t3-oss/env-nextjs`): `OIDC_ISSUER` (url),
  `OIDC_CLIENT_ID` (non-empty), `NEXTAUTH_SECRET` (≥32). There is **no**
  `OIDC_CLIENT_SECRET` for a PKCE public client — its absence is correct, not a gap.

#### The public entry points of an invite-only app must agree with it

An app whose accounts come from **PS invitations** still runs on an IdP where **self-registration
is on** — it has to be, or invitation-accept dead-ends (*scaffold* skill, Phase 2a). That policy is
**org-wide on the IdP**, shared with every co-tenant app, and cannot be turned off per app or per
request. So the invite-only rule lives entirely on the app side, and it has to be stated **three**
times: in the server guard on org creation (*planning*, Phase 4), in the onboarding UX, and — the
one that gets forgotten — on the **anonymous surface**: the marketing navbar, the `/sign-up` route,
whatever CTA the sign-in page renders. A public "Register" button in front of an invite-only
product is not merely a broken promise; it is an **unauthenticated write path into the shared IdP
org** (spam accounts, GDPR records you now hold). Drop it. GitLab is the boring precedent — it
hides the Register tab when sign-up is disabled rather than letting the button fail one screen
later.

**Pass the intent to the IdP with `prompt`, and only where it is earned.** The OIDC `prompt`
parameter is how the app tells the IdP which screen to open; in NextAuth it is the **third**
`signIn()` argument (`authorizationParams`, appended verbatim to the authorize request):

| Entry point | `prompt` | Why |
| --- | --- | --- |
| Everyday login | **none** | Preserves SSO across the IdP's other apps — the most valuable thing a stray `prompt` throws away. |
| Invitation entry (`callbackUrl` → the claim route) | `login` | Forces the login screen, so an invitee who **already** has an account can't slip into registration and mint a second identity. |
| "Create an account" — offered **only** on the invitation entry | `create` | Opens the registration form directly (OIDC prompt-create), skipping the IdP's login/register choice. |

The condition on the last two rows is the whole mechanism: an invitation in the `callbackUrl` is
the app's only evidence that this visitor is *supposed* to register. Gate the register CTA on it
and the anonymous surface has no register path at all — without disabling anything on the IdP.

> [!WARNING]
> **`callbackUrl` names three different things, and only one of them is yours.** (1) The app's own
> `/sign-in?callbackUrl=…` **query parameter**, written by the middleware and the invitation claim
> route and read only by the sign-in page — that is what the table above means, and what carries
> the evidence that this visitor was invited. (2) The **wire field** NextAuth posts to
> `/api/auth/signin/<provider>`. (3) The pre-v5 name of the `signIn()`/`signOut()` **option**, which
> since Auth.js v5 is `redirectTo` on server and client alike; the client still renames it to
> `callbackUrl` on the wire, and the server API silently **ignores** an option passed under the old
> name. The three are independent — Auth.js never reads your query string — so renaming the query
> parameter to match the option, or "correcting" a server-side `redirectTo` back to `callbackUrl`,
> breaks the invitation round trip while every test stays green.

**Consider forwarding straight to the IdP — with an escape hatch.** With exactly one IdP, the app's
own sign-in page is an interstitial with a single button on it; forwarding on load removes a
pointless click. Copy the shape of GitLab's `omniauth.auto_sign_in_with_provider`, **including** its
`?auto_sign_in=false` bypass: the page must stay reachable, because it still carries what the
forward cannot — the **error banner** (auth errors come back to it), the **invitation branch**
above, and the **local dev mock login**. A page you can never reach is a page you can never debug,
and your own E2E suite is the first consumer of the bypass (the helper drives the button).

**Where a canceled login lands is decided by browser history, not by your routing.** Measured
against ZITADEL Login v2: its "Back" is a plain history step — no OIDC error, no redirect,
**nothing reaches the app**. An app-side fix ("route a canceled login to the landing page") has
nothing to hook onto; make the forward **replace** its history entry instead, and Back returns to
wherever the login started. Handle a provider-side `error=access_denied` on the callback too, but
as a safety net — Back never gets there.

**Don't let the invite-only notice become an absorbing state.** Every route a tenant-less user can
reach redirects back to it, and signing in again does not help: the IdP's SSO session is still
valid, so a fresh authorize returns the **same** subject without ever prompting. The only exit is
ending **both** sessions — local sign-out **plus** IdP `end_session` with the `id_token_hint` — so
the notice needs that as a first-class action, not just the dashboard header this user has never
seen. Give the missing-hint case a defined outcome as well: without the hint ZITADEL renders its
account picker ("No accounts found") instead of honoring `post_logout_redirect_uri`, stranding the
user outside the app entirely. (curaibo #138 is the worked example: the walk-through, the four
fixes, and the measurements behind them.)

**The app's half of a login expires after 15 minutes; the IdP's half does not.** Auth.js seals the
PKCE verifier (and the `state`) into a cookie with a hard-coded `COOKIE_TTL = 15 min`
(`@auth/core/lib/actions/callback/oauth/checks.js`), and the same TTL is baked into the encrypted
value, so raising the cookie lifetime in the app's config changes nothing. ZITADEL keeps the
authorization request open for hours. Registration plus e-mail verification routinely outlasts 15
minutes, and a verification link opened in another browser returns to a browser that never had the
cookie. Either way the callback carries a **valid `code`** and no verifier, and Auth.js logs
`InvalidCheck: pkceCodeVerifier value could not be parsed` — the wording covers a **missing**
cookie too — and redirects with `error=Configuration`, which a sign-in page can only render as a
generic technical fault. The user's IdP session and newly created account are fine; a fresh
authorize completes without a prompt. So the sign-in page should say "took too long, sign in
again" and retry, and the invitation entry must keep the claim page as the target. (curaibo !294 is
the worked example.) Two traps when building that recovery:

- **Reinterpret Auth.js's failure; don't preempt it.** A route wrapper that checks for the
  *absence* of the verifier cookie **before** Auth.js runs keys on a library-internal cookie name
  (`[__Secure-]authjs.pkce.code_verifier`, of a `5.0.0-beta`). If that name ever stops matching —
  a beta renaming it, a `cookies` override in the auth config — every callback looks expired:
  every login is redirected to the "took too long" message, the retry comes back the same way, and
  nobody can sign in. Tests that build the cookie by its hard-coded name and mock `handlers` stay
  green throughout. Let Auth.js handle the callback first and rewrite only a response that is
  already the `error=Configuration` redirect for a callback with a `code` and no verifier cookie.
  A wrong name then only mislabels a failure that has already happened, and never blocks a login
  that would have succeeded. Copy Auth.js's `Set-Cookie` headers onto the rewritten response.
- **Disable the sign-in buttons while a hand-off is in flight.** Each `signIn()` starts its own
  authorization request and writes its own verifier cookie. A double click (measured: two POSTs
  2 ms apart) lets the second cookie overwrite the first. ZITADEL then completes whichever request
  the browser followed, and the callback fails the same check. Re-enable the buttons if
  `signIn()` throws.

#### Native clients (desktop app, CLI): the refresh token lives on the device

A native app keeps the user's refresh token in a local store (keychain, an encrypted file). That
token belongs to one **issuer** and one **client id**, and both of them change: each stage has its
own OIDC app, so builds for different stages (a preview build and a signed release) have different
client ids, and the issuer moves when the instance moves (itemis-accelerator-cf-infra#5 moves preview
and live onto new ZITADEL instances, with new client ids). Four rules follow.

- **Issuer and client id are build or runtime settings, never constants in code.** They change per
  stage and per instance move. Fail a release build when either is empty.
- **Store the issuer and client id with the refresh token, and drop the token locally when they
  differ from the running build's.** A token from another client or issuer is useless. Without this
  binding the app only notices when the refresh grant is refused, and the refusal code depends on
  the IdP and the case. prism.app!657 got `400 invalid_request` from ZITADEL for a token kept from
  before an update, while the code it handled was `invalid_grant`, so the stale token stayed in the
  store and every check failed. With the binding, a build switch or an instance move leads to the
  sign-in prompt every time, whatever the refresh grant would answer. Log the refusal's
  `error_description` along with the code (never the token), so the next unexpected refusal names
  its cause.
- **Serialize refreshes across processes, not only within one.** ZITADEL rotates the refresh
  token on every use. A desktop app often runs several processes on one store (the app, a local
  server, an MCP server the AI client starts), and two of them refreshing at once spend the same
  single-use token: one wins, the other is refused. Use a file lock around the refresh that waits
  longer than a refresh can take. A lock that is only *taken over* after a short wait does not count:
  prism.app's earlier lock gave up after 5 s although a refresh could take 30 s. Write the holder's
  process id into the lock, so a lock left by a dead process is taken over at once. Read the store
  again under the lock and use the newest token. Sign-out must not wait long for that lock.
- **Installed builds pin the issuer, and the PS accepts only one.** A build bakes in the instance
  it signs in against, while a PS instance validates exactly one issuer (`openid_url`). When a
  stage's PS switches issuer, every installed copy built for the old one loses access at that
  moment. Keeping the old IdP instance running does not help: its tokens are no longer accepted.
  Either the app resolves issuer and client id at runtime from a source the operator controls, so
  the cutover reaches installed copies, or the cutover is announced together with the release users
  must install. List every installed native app among the relying parties in an instance-move plan.

### Plane B — backend → Platform Service calls

When the app's **backend** calls the PS, there are two sub-cases. **Pick by whether a user
is present in the request, and prefer the user's own token.**

#### B1 — in a user request context (preferred default for typical web apps)

When the backend call happens while handling an **authenticated user request**, forward
**that user's own access token** (*user-token-first*) instead of minting a service token.
The PS authorizes from the **user's own org membership** — e.g. the creator of an
organization becomes a member on the role it names at creation (the built-in `owner` by
default), that role's holders may invite, etc. (the same data model the end-user UI relies on).

- **Least privilege + attributable.** Each call carries exactly that user's rights in their
  org — not an app-wide admin reach. No shared service credential is involved.
- **No `itemis-on-behalf-of-user-id`.** The call already *is* the user — don't simulate them.
- **The app must capture & forward the user's token server-side.** (NextAuth example:
  persist `access_token` + `refresh_token` + `expires_at` in the `jwt` callback with refresh
  rotation; request the PS audience + roles scopes at login; read the token server-side via
  `getToken()` — **never** put it in the client-visible session.) Two refresh-rotation
  pitfalls: (1) rotation makes a refresh token **single-use**, so concurrent callers racing on
  the same token get a `400` — de-dup in-flight refreshes and stop retrying once it fails
  (`RefreshTokenError` → re-authenticate, don't loop); (2) **logout** must hit the IdP
  `end_session` endpoint (RP-initiated), not just clear the local cookie, or the SSO session
  re-issues tokens silently — and it must clear the local cookie **for real**: in a Next.js App
  Router handler both halves have framework-level traps (the `Set-Cookie` headers are flushed only
  onto a `NextResponse`; `getToken({ secureCookie })` must derive the `__Secure-` prefix from the
  request, not from `NEXTAUTH_URL`), each of which fails silently — see the *review* skill's logout
  items. The token must satisfy the
  PS like any token: the **end-user OIDC `client_id`** allow-listed and `aud` = the PS project
  (see *Resource-server configuration*). **No per-instance "user role" config** — user-scoped
  authorization is data-driven from membership; `admin_roles`/`admin_scopes` gate only *admin*
  endpoints.
- This is the pattern itemis **ANALYZE** uses (`PlatformUserServiceImpl` forwards the request
  token; `PlatformAdminServiceImpl` is the exception) and **curaibo**'s chosen model.

> **Don't make a *human* a `platform/admin` on the normal path.** B1 authz is membership-driven: a
> human is authorized by being the org's creator (on the role passed to `createOrganization` as
> `role_fqn`, the built-in `owner` by default) or a member,
> never by holding `platform/admin`. That role is a **global admin bypass** (broader than any org
> Owner) and — because the PS accepts an aud-bound user token with **no** roles claim — isn't even
> needed to be let in, so a human grant only over-privileges and misrepresents the model. Applies to
> local dev/test seeds too: seed an Owner via the real flow (founder-allowlisted), not a granted
> human. It is supported strictly as a **last-resort emergency escape hatch** — a blocking situation
> no other path can fix (e.g. the org-creation path itself is broken and you must reach an admin
> endpoint to repair it): make it explicit, temporary, and off the default flow, then remove it.
> `platform/admin` otherwise belongs only to the B2-admin machine identity, used by ops scripts.
> **Naming trap:** an
> app's own `admin` app-role commonly maps to the PS **`owner`** role — a different thing from
> `platform/admin`.

#### B2 — machine identity (no user present): the *service* and *admin* actors

Only when there is **no** user in context (or an operation genuinely exceeds any single
user's rights) use a **machine identity**. Since PS **1.6.2** that is not one plane but **two**,
and they are **mutually exclusive by construction** — an app that needs both needs **two IdP
service identities**, one per plane.

| | **B2-service — least privilege** | **B2-admin — instance-wide** |
| --- | --- | --- |
| IdP role | `platform/service-account` (instance `service_account_roles`) | `platform/admin` (instance `admin_roles`) |
| What the role does | **Classifies** the caller as a machine. Authorizes **nothing** | **Authorizes** — every endpoint, every tenant |
| Authority comes from | the PS **organization role `service`**, granted per org | the role itself |
| Reach | exactly the orgs that granted it | the whole instance |
| Belongs in | the app + worker runtime | out-of-band ops scripts only — not the app/worker env |

- The identity authenticates with its own credential (private key JWT preferred) and exchanges
  it at the token endpoint for a short-lived access token (`Authorization: Bearer …`).
- **Per-app identity, not per-org** — scoped to the *app* (distinguishable via `client_id`/`azp`).
- **The deployed instance must accept it** — the token's `client_id` in `allowed_client_ids`,
  the role satisfying `admin_roles`/`service_account_roles`, and `aud` (always validated;
  ZITADEL/Keycloak tokens carry one ⇒ `allowed_audiences` must be set). Both identities need
  allow-listing, and the allow-list is **per stage** — an easy one to update for preview and
  forget for live.
- **No `itemis-on-behalf-of-user-id` from the runtime.** The PS honors it only on an admin
  token, which the runtime does not hold; if a user is present, that's B1 (forward their token).
  See *Delegation* below.

**Why two identities and not one holding both roles.** A token carrying both claims stays on the
admin plane, and an admin token is **never resolved to a user record** — so its org memberships
are inert and the least-privilege model silently does nothing. The PS enforces this at both ends:
a claim listed under both settings makes the service **refuse to start**, and a token carrying
both distinct claims stays admin while logging a warning.

**What the classification buys**, given it grants nothing: a machine principal gets **no userInfo
enrichment** (a round trip many IdPs reject for machine users, on every request), **no personal
organization**, and — the security-relevant one — **no domain-organization auto-join**, so a
service identity whose e-mail domain happens to match a customer organization can no longer
silently become a member of it.

**The `service` organization role** carries base read + secret read, at organization *and*
resource level: one org-level grant covers every resource secret in that org
(platform-service #201) — so an app-wide integration grants it **per organization** and is
done. (A resource-level `service` role also exists, for scoping one identity to a single
resource; rarely what an app-wide integration wants.) It is **read-only by construction**, so
it cannot be the write path — writes stay B1, on the owner's own token. Subscriptions are no
exception: the provisioning process writes them as owner of the app's **namespace**, not through
this role (platform-service#284, § *Creating and changing subscriptions*).

**Two mechanisms, one question — "is it the tenant's data, or my namespace?"** A PS membership
carries exactly one role, so meeting each new machine need with another built-in role
(`service`, `subscription-sync`, `service+subscriptions`, …) multiplies roles per combination.
The PS splits the need instead:

- **The tenant's data** (secrets, resources, members) is reached through a **membership role,
  granted per organization** — the tenant's consent. When `service` is too much or too little, the
  app registers a role of its own composed from `pltf:*` permissions
  (`preconfigureOrganizationRole`) and grants that one, at `createOrganization`
  ([platform-service#286](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/286),
  PS ≥ 1.10.0).
- **The app's own catalog and records** (its plans' subscriptions; later possibly its features,
  plans, permissions and roles) are reached through **namespace ownership**, instance-wide.
- **Neither** usually means an admin-plane operation for an ops script.

Never ask the PS for a new built-in role for one app's machine identity.

> **Ordering constraint — not flexible.** The PS must be running ≥ 1.6.2 **with
> `service_account_roles` configured** *before* the service identity authenticates for the first
> time. Authenticate earlier and the PS creates its user record as `human`. The kind heals on the
> next authentication (the upgrade is deliberately one-way), but a **domain auto-join membership
> acquired in the meantime does not** — and that is a real membership in someone's organization.

> **`create_users_by_userinfo` gates this too — check it before promising the model.** A
> service-account record is created by a path that never touches userInfo, yet that creation still
> sits behind `create_users_by_userinfo`, whose default is `false`. With it off, a *new* service
> identity is rejected `403` with a log line reading `Unknown user with subject id …`, and the
> least-privilege model cannot be adopted at all. The gate bites only the very first
> authentication, so it looks like a bad token rather than a policy setting
> ([platform-service#206](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/206)).

**Granting the `service` role — in `createOrganization` itself (PS ≥ 1.7.0).** The identity's
authority is per-organization, so each tenant org must grant it. Pass the identity's subject id —
the `sub` of the token it authenticates with, not its PS user id — as `service_account_subject_id`
(SDK `serviceAccountSubjectId`) on `createOrganization`, under the creator's own token: the PS
creates the organization, the creator's membership and the identity's `service` membership in one
transaction, with no admin token. The identity must have authenticated against the instance once
(that creates its user record); an identity the PS cannot resolve fails the whole request rather
than being skipped. Then there is no separate call that can fail after the organization exists,
and no orphaned organization.

**Send that request from the backend that holds the identity, never from the browser.** Only the
holder of an identity's credentials knows its subject id, and the field was added on the
understanding that the browser never handles a service identity in any form
([platform-service#216](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/216)).
A browser-based app therefore routes organization creation through that backend: it forwards the
creator's token unchanged, adds its own `sub` as `service_account_subject_id`, passes the PS's
answer through, and does not retry (a retry after a lost answer hits the slug the first attempt
took). A product that does not use the identity creates organizations at the PS directly. Do not
publish the subject id in frontend configuration instead: it moves backend topology into the
client, and the earlier frontend-configured *user id* went unset in every host and silently
granted nothing (secana-specs spec 026, itemis/solutions/secana-specs#311).

**No grant-repair path on the user plane.** An "ensure" that grants the role later under a
user's token — on the first provider-key save, say — needs an organization owner since PS 1.8.0
(§ *Your admin role must hold every permission it hands out*), and once the identity is marked
internal (planned, see *Machine principals appear in member lists* below) the PS refuses it
outright. Grant at creation, cover older organizations with an admin-plane backfill, and have the
dependent action refuse with an operator-facing message while the grant is missing.

**Give the identity a display name.** A service identity has no userInfo, so the PS names it
`N.N.` ("nomen nescio") wherever it shows. Set a name that says what the identity can do — read
every secret of its organizations, not just the one the app reads today — with the admin-plane
`updateUser` (`PATCH /users/{user_id}`, field `name`), from deploy-time provisioning rather than
from app code. `unique_name` stays the client id.

**Granting a role of the app's own instead (PS ≥ 1.10.0).** Pass it as `service_account_role_fqn`
(SDK `serviceAccountRoleFqn`) next to `service_account_subject_id`
([platform-service#286](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/286)),
on the user plane and the admin plane alike. It may be any existing organization role, typically
one the app registers with `preconfigureOrganizationRole` holding exactly the `pltf:*` and app
permissions its backend needs: less than `service` (no secrets) or more (listing members, say).
Unlike a later membership change, it is **not** bound to the creator's own permissions, since the
creator chooses both roles on a new, empty organization in the same call. The refusals all run
before anything is written, so a refused request creates nothing:

- the built-in `owner` → `400 OWNER_ROLE_NOT_ASSIGNABLE_TO_SERVICE_ACCOUNT`;
- an unknown role → `404 NO_SUCH_ORGANIZATION_ROLE`;
- the field without `service_account_subject_id` → `400 NO_SERVICE_ACCOUNT_FOR_ORGANIZATION_ROLE`.

Absent, the identity receives `service` as before. A membership carries one role, so this replaces
the second write after creation, which an owner often cannot make (§ *Your admin role must hold
every permission it hands out*) and which can fail once the organization exists.

**The PS never grants it on its own.** Personal organizations, created at a user's first login,
deliberately get no `service` membership (`Organization::create_as_user`): a membership there would
reach every user's organization, which all itemis products share. An app that needs tenant data in
organizations it did not create gets the role from the owner, through its own UI, or from an ops
grant — never a blanket grant over every organization on the instance.

*Fallback for PS < 1.7.0:* grant it with `updateOrganizationMembership`
(create-or-update, no invitation flow) **immediately after `createOrganization`**, under the
creator's token. From PS 1.8.0 on that call needs the creator to hold every permission of the
`service` role, which the built-in `owner` does. Order
it **before** the app writes its own tenant row, and make failure **fatal**. Then a tenant row
implies a grant that succeeded; a failed grant leaves an orphaned PS org and *no* tenant, so
there is no "tenant exists but cannot read its secrets" state. That single ordering choice is what
removes the need for a standing repair tool — a backfill script is then needed exactly **once**,
for organizations that predate the model, and can be deleted afterwards rather than shipped
forever into a production droplet whose only purpose would be to consume an admin credential.

**Keep the planes apart in code, not just in prose.** One module per identity (`service-token`,
`admin-token`, over a shared minting helper), so reaching for the admin plane is a visible import
rather than a different export from the module every request path already imports. If you demote
an existing identity but **keep its env-var name** — tempting, because it avoids touching every
deployment — add a guard that inspects the freshly minted token and refuses it if it still carries
the admin role. An unmigrated environment then fails loudly on first use instead of silently
retaining instance-wide access.

**Machine principals appear in member lists.** Once the service identity is a member of every
tenant org, `getMembersOfOrganization` returns it like anyone else. Filter at the single facade
the app already has rather than in each consumer — everything downstream (team view, member
counts, assignee pickers) renders members as **people**. Filter on `kind`
(`human` | `service_account` | `bot`, added in 1.6.2) **and** on the role FQN: `kind` is the
contract added for exactly this and covers any machine principal including the reserved `bot`,
while the role FQN still catches your own identity on a record the PS has not classified yet —
precisely the rollout window. The SDK maps an absent `kind` to `undefined` rather than throwing,
so that window is safe.

> **Planned: the PS hides app-provisioned identities itself
> ([platform-service#306](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/306)).**
> A user property `internal`, separate from `kind`, marks an identity an app provisions for its own
> operation. Listings and member counts leave it out, a read by id still returns it, and its
> memberships are created, changed and removed on the admin plane only, apart from the grant in
> `createOrganization`. The kinds are redefined GitLab-style: `service_account` is a standalone
> principal with any number of memberships, `bot` one bound to a single PS-issued access token.
> Once that release is out, drop the client filter and show a visible machine principal's kind as
> a tag ("Service Account" / "Bot"): filtering on `kind` would also hide the service accounts and
> bots a customer adds on purpose. Until then, the filter above stands.

> **Don't reach for B2 by default.** A common mistake is wiring every PS call through an
> app-wide admin token (+ on-behalf) — which today is doubly wrong, since the admin key does not
> belong in the runtime at all (*Delegation* below). For a typical web app, the *majority* of calls are B1.
> Reserve B2 for genuinely user-less work — and within B2, reserve **B2-admin** for operations
> that are genuinely instance-wide (registering a global permission catalog, rewriting built-in
> role bindings). Runtime work belongs to B2-service.

---

## Secret store — reading Platform Service secrets (a Plane-B2 consumer)

The Platform Service can hold **organization** and **resource secrets** (`SecretsService` in
the SDK) — per-tenant credentials an app would otherwise encrypt itself (LLM/OCR API keys,
IMAP passwords, storage-provider secrets). An **organization secret belongs to exactly one
PS organization**, which — where org = tenant (the common model) — makes it natively
tenant-scoped, no app-side crypto and no tenant key-derivation. The values leave the app's DB
entirely. Curaibo's ADR-004 is the canonical worked example (`src/lib/secrets/`).

**The store returns plaintext to any authorized caller — so authorization is the *only*
gate**, and which token you read with is a real security decision:

- **Read (`get`/`list`) via the app's service identity (B2), *not* the end-user token — even
  for user-triggered reads.** The auslösende user context does not change the read plane.
  Why: secret visibility on the end-user plane follows the tenant's roles — `owner` reads every
  secret (organization-wide, resource secrets included, since 1.8.0), so any role change on the
  tenant side would change who sees plaintext credentials. Reading via the service
  identity **decouples secret visibility from end-user roles**. This is a deliberate, narrow
  deviation from user-token-first (B1) — it applies to secret **reads only**; every other PS
  call stays B1.
- **Write (`set`/`delete`) as the user**, from owner-triggered settings actions (the PS checks
  `secrets:write`, which only the owner holds).

> **Read as B2-*service*, not B2-admin.** The least-privilege organization role **`service`**
> (base read + secret read) is the correct reader; since 1.6.2 an org-level grant also covers
> that org's *resource* secrets (#201). Reading with `platform/admin` works too, but puts
> instance-wide access to every tenant's credentials into a long-lived runtime process — which
> the least-privilege role exists to prevent. See *B2* for the two-identity model, the ordering
> constraint, and how each org grants the role at onboarding.
>
> **Verify the read, don't assume it.** A `403` on `getOrganizationSecret` with a valid,
> allow-listed token is an **authz** gap (the identity holds no `service` grant in *that* org),
> not a transport problem. Test a real read round-trip against the deployed instance; a green
> compile proves nothing here.

**Adapter (decouple call-sites from the store).** Put a small `SecretStore` seam
(`get`/`set`/`delete`/`list`) in front, and back it with a `PlatformSecretStore` that wraps
`SecretsService` (resolve tenantId → `platform_org_id`, base64 the value, wrap reads in the
service-identity context). **No local/dev mock:** once the Phase-3 local PS+ZITADEL stack is the dev
contract, dev reads secrets from the **docker-compose PS** like everything else — which serves them
from an **in-container file backend** (`PLATFORM__SECRET_STORE__TYPE=local-file` + `__PATH`,
volume-persisted so they survive restarts; needs a **non-prod PS image carrying the `local-dev`
feature** — `latest-dev` or a pinned `-dev` tag, § *Image tags — release channels* — else
`local-file` is an unknown variant and the server crash-loops on boot, same trap as
the prod backends). So dev gets working PS-backed secrets with **no external secret manager to
provision** — which is exactly why a file-based `LocalSecretStore` in the *app* is a redundant second
store (the same "use the real PS locally, fail closed" stance RBAC takes). (The Phase-3 compose template ships
these two lines ready to uncomment for the secret-testing loop.) That leaves **one** implementation, so — like the RBAC authority — the seam needs no port:
plain functions suffice unless a second backend is actually anticipated (a storage-provider-style
multi-adapter port is only warranted when there really are multiple backends).

**Wire shape — require ≥ 1.6.1.** `secret_value` is a tagged union whose variants are
`token` and `usernamePassword` (camelCase). Before 1.6.1 the tags were serialized verbatim
from the Rust enum (`Token` / `UsernamePassword`), which the generated typescript-fetch client
— it discriminates a `oneOf` by testing for the camelCased property on the raw wire object —
never matched: `getOrganizationSecret` deserialized **every** secret value to an empty object
and dropped the token, with no error anywhere. So an app whose `encode`/`decode` uses the
lowercase tags is correct but silently reads nothing against an older instance. This failure
is invisible to types, tests against a mock, and a green compile — pin the floor instead.

**Naming.** A config that is 1:1 with the tenant gets a **constant** secret name
(`app.llm.api-key`); a 1:N config encodes its id (`app.imap.<mailboxId>.password`).

**Hot-path reality.** Every read is a PS network call on hot paths (each LLM call, IMAP connect,
storage access) — but the read it replaced was **also** a network read from managed cloud infra (the
`*_encrypted` column lived in the app's cloud Postgres), so "it's now a network call" isn't a
brand-new cost *category*. It mirrors the RBAC check **structurally**: `app → PS → a managed backing
store` — for RBAC that store is PS's own (managed) Postgres, for secrets it's the **external managed
secret store** the PS forwards to (STACKIT SM / Vault / …; the PS holds no secrets itself). Same
topology, same hop count, same stance: **cache-free and simple by default.** Whether *either* warrants
a short-TTL `(tenantId, name)` cache is an **empirical** question — is that backing store slow enough
on your hot path to matter? Both the secret manager and PS's Postgres are managed remote reads;
*which is faster is measured, not assumed*. So add a cache only on **evidence, not on spec**
(invalidated on `set`/`delete`; secrets change rarely, so the cache is at least easy to keep
correct). Regardless of caching, on PS-unreachable **fail closed** with a typed "credential
unavailable" error — never silently fall back to an empty value (a correctness/security rule,
independent of caching).

### Instance-side backend wiring (where the values actually live)

The PS persists secrets in a **secret-store backend configured on the PS instance** via
`PLATFORM__SECRET_STORE__*` (default `Noop` = every op fails). This is **instance-level**
config — one backend **per PS stage, shared by all consuming apps** — so it is wired **once
per stage** (at PS-deploy time / on the first consuming app), not per app onboarding. An
**end-to-end read only works once the backend exists**; with no backend the PS returns a
Noop/`403`-class failure that reads exactly like the app-side authz gap above — so when a
secret read fails, check **both** the app's service-identity authz **and** whether the PS
instance even has a backend configured.

**The backend is provider-agnostic; the provisioning is not.** The env contract is the same
whichever KV v2 store backs it — the **provisioning** of that store (and its `url`/`mount`/
credentials) is the cloud provisioner's job (STACKIT Secrets Manager → `stackit-vault`;
self-hosted Vault/OpenBao/HCP → their own). The integration maps the provisioner's connection
tuple onto these keys (config read from `PLATFORM__<SECTION>__<KEY>`, double underscore):

| Env | Value | Notes |
| --- | --- | --- |
| `PLATFORM__SECRET_STORE__TYPE` | `vault-kv` \| `aws-ssm` \| `aws-secrets-manager` \| `azure-key-vault` | the backend variant |
| `PLATFORM__SECRET_STORE__URL` | tuple `url` | e.g. `https://prod.sm.<region>.stackit.cloud` (vault-kv) |
| `PLATFORM__SECRET_STORE__MOUNT` | tuple `mount` | KV v2 mount — for STACKIT SM, the **instance id** |
| `PLATFORM__SECRET_STORE__PATH_PREFIX` | `/pltf/<stage>` | operator convention; leading `/`, no trailing `/` |
| `PLATFORM__SECRET_STORE__AUTH__TYPE` | `user-pass` | STACKIT SM supports UserPass only |
| `PLATFORM__SECRET_STORE__AUTH__MOUNT` | `userpass` | default auth mount |
| `PLATFORM__SECRET_STORE__AUTH__USERNAME` / `__PASSWORD` | tuple `username`/`password` | **secret → Protected/Masked CI/CD var**, per stage |

Follow the **code-vs-CI/CD-variable rule** (below): `TYPE`/`URL`/`MOUNT`/`PATH_PREFIX`/
`AUTH__TYPE`/`AUTH__MOUNT` are non-secret instance constants → **deploy code**; the UserPass is
a **secret → Protected/Masked CI/CD var** per stage. `MOUNT`/`URL` are identifiers, not
secrets — inline is fine.

> **🔴 Backend prerequisite — the deployed PS image must include the backend's feature.** The
> `vault-kv` variant is `#[cfg(feature = "vault")]`-gated (as `aws`/`azure` are). If the
> **deployed** image was not built with it, `TYPE=vault-kv` is an **unknown config variant** →
> deserialization fails → the server **crash-loops on boot**, taking the shared stage down.
> For the itemis release this reduces to a **version floor on the `-prod` channel**: `vault-kv`
> is in the production image from **PS 1.6.0**; below that it is compiled only into non-prod
> images (§ *Image tags — release channels*). **Pin `-prod`
> at ≥ 1.6.1**, not 1.6.0: 1.6.0 clears *this* prerequisite, but the wire-shape floor above
> (camelCase `secret_value` tags) is what makes a read actually **return** the value — 1.6.1 is
> the lowest version that satisfies both, and the two fail in opposite ways (this one is a loud
> boot crash, that one a silent empty read). **Roll out preview first** and confirm `/health` +
> a secret round-trip before live, as the safety net.

**Migration off app-side crypto.** Re-write existing encrypted DB values into PS secrets with
a one-shot script (read with the old key → `SecretsService.createOrUpdate…`), then drop the
`*_encrypted` columns, delete the app's encrypt/decrypt module, and remove its key env var
(and any doc/`.env.example` references). Keep the old key only as a documented read-fallback
until the migration has run; delete it (and the script) when the store is live.

---

## Email / SMTP — the shared outbound-mail path

Two **independent** SMTP surfaces send mail in a PS-integrated stack. They are configured
separately, on different systems, and neither is on by default — an unconfigured surface
**silently drops** its mail (no error, no retry), so "it compiles / deploys" proves nothing;
verify a real send.

1. **IdP (ZITADEL) SMTP** — sends the **identity** mails: email verification, password reset,
   OTP/2FA setup, and PS **invitation-accept** initialization. Out of the box ZITADEL uses a
   built-in dev notification server (fine for dev, not for production). This is an
   **instance-level** provider **shared by every org on the instance** — configure it **once**
   (per ZITADEL instance), not per app or per tenant. Automate it with the ZITADEL MCP SMTP
   tools (`zitadel_get_smtp_config` / `zitadel_set_smtp_config` / `zitadel_activate_smtp_config` /
   `zitadel_test_smtp_config`); it needs an **IAM-level** grant, not ORG_OWNER, and **`[ACTIVE]` ≠
   working** — always confirm with a `zitadel_test_smtp_config` send (see
   the `zitadel-knowledge` skill's `references/smtp.md` (`sovereign-deploy` plugin), and for the
   relay side — credential, sender domain, per-provider notes — the `transactional-email-knowledge`
   skill (`sovereign-deploy` plugin)). A working provider is
   only half of it: ZITADEL's **shipped** verification text looks like phishing to corporate
   filters and gets quarantined after a relay-side "Delivered" — override it at instance and org
   level (`zitadel_set_message_text`, see the `zitadel-knowledge` skill's
   `references/message-texts.md`).
2. **Platform Service SMTP** — the PS sends the **invitation email** itself (see *Invitations &
   memberships* below) via its own `[mail]` config. On Cloud Foundry this is set through
   `PLATFORM__MAIL__*` env vars on the PS instance. It is **instance-level** — **one relay per PS
   stage, shared by all consuming apps** — so wire it **once per stage** at PS-deploy time, the
   same shape and repo as `PLATFORM__SECRET_STORE__*` and the client-id allow-list.

`mail` is `Option<Mail>` on the PS: **all-or-nothing.** If the section is present it must fully
deserialize (a *partial* `[mail]` fails config load → the server crash-loops on boot); if it is
absent the PS instantiates a `NoopMailer` that **silently discards** every invitation mail. So
either set **all** required keys or none. The credentials are a **pair** within that rule —
`USERNAME` and `PASSWORD` together, or neither (for a relay that accepts unauthenticated SMTP);
a half-set pair is refused at startup with a message saying so.

> **Both surfaces above are instance-level, so each gets one deliberately shared relay
> credential** — never an `<app>-preview`-scoped one, however finely the relay slices
> credentials; only the app-level default below is per stage. The rule and its Lettermint worked
> example are owned by the `transactional-email-knowledge` skill (`sovereign-deploy` plugin),
> *Credential scope*.

| Env (`PLATFORM__<SECTION>__<KEY>`, double underscore) | Required | Notes |
| --- | --- | --- |
| `PLATFORM__MAIL__RELAY_DOMAIN` | yes | SMTP relay host, e.g. `smtp.lettermint.co` |
| `PLATFORM__MAIL__RELAY_PORT` | no (default `587`) | Selects the transport **when `TLS` is omitted**: `465` → implicit TLS, anything else (587) → STARTTLS |
| `PLATFORM__MAIL__TLS` | no | `starttls` \| `implicit` — omit to derive from the port. `none` is plain SMTP and exists **only in dev images** (§ *A local mail sink*) |
| `PLATFORM__MAIL__FROM` | yes | e.g. `itemis Solutions <no-reply@itemis.com>` (verified sender at the relay) |
| `PLATFORM__MAIL__USERNAME` | pair | **secret → Protected/Masked CI/CD var**, per stage. Both credentials or neither |
| `PLATFORM__MAIL__PASSWORD` | pair | **secret → Protected/Masked CI/CD var**, per stage (the relay's SMTP key or API token). Omit both against a relay that takes unauthenticated SMTP |
| `PLATFORM__MAIL__ALLOWED_SENDER_ADDRESSES` | no (PS ≥ 1.9.0) | Space-separated `From` addresses callers may pass as `sender_address`, e.g. `no-reply@curaibo.legal`. An entry is an address or a domain (every address on it, no subdomains); prefer addresses, since invitations run on end-user tokens and a domain entry lets any inviter send as any address on it. **Empty or absent refuses every `sender_address`** (§ *Sending from the product's own domain*) |

Follow the **code-vs-CI/CD-variable rule** (below): `RELAY_DOMAIN`/`RELAY_PORT`/`FROM` are
non-secret instance constants → **deploy code** (inline in the deploy job); `USERNAME`/`PASSWORD`
are **secrets → Protected/Masked CI/CD vars** per stage. The EKS deployment is the reference
split (non-secret keys in `Settings.toml`, the credentials via External Secrets).

> [!NOTE]
> Two relay-specific adjustments to the table's "per stage" / "USERNAME secret" defaults:
>
> - **Literal username → inline, not a var.** Some relays make the SMTP username a fixed public
>   string (Lettermint's is the literal `lettermint`), not a per-account secret like Brevo's
>   `b<digits>@smtp-brevo.com`. Then `USERNAME` belongs **inline** in the deploy job (it isn't a
>   secret); only `PASSWORD` is a Masked var.
> - **One relay project → one shared credential, not per-stage.** A single-project relay plan
>   (e.g. Lettermint free tier) can't isolate live from preview — both stages authenticate through
>   the same token, so set **one unscoped** `PASSWORD` var, not a `--scope live` / `--scope preview`
>   pair. Split per stage only once the plan actually gives you a project per stage.

### Sending from the product's own domain (PS ≥ 1.9.0)

A mail from `no-reply@itemis.com` whose only button links to `app.<product-domain>` is the pattern
recipient-side gateways (NoSpamProxy, Microsoft Defender) quarantine as phishing, **after** the
relay has reported "Delivered", with SPF, DKIM and DMARC for the sender domain all passing. Curaibo
lost a pilot customer's invitations this way (curaibo#247). The fix is a sender on the domain the
links point to, for both senders: the app's own default (`*_DEFAULT_FROM_*`) and the invitation
mails the PS sends, via `sender_address` on `createInvitation` / `renewInvitation`
(platform-service#267).

`sender_address` is checked against the instance's `ALLOWED_SENDER_ADDRESSES` (table above) and
refused with `400 INVALID_MAIL_ADDRESS` when absent from it, with **no fallback** to `FROM`: the
invitation is not created and no mail goes out. So three systems must move, in this order, per
stage:

1. **The relay verifies the product domain** (DKIM, return path). Check the domain's DMARC policy
   first: with `p=reject` (Curaibo's), any mail from it that the relay does not sign is rejected
   outright, so nothing may send as the new address before this step.
2. **The PS instance runs ≥ 1.9.0 and lists the address** — one line in the PS deploy job, plus
   the image tag. The key does not exist before 1.9.0, so never roll the tag back below it while
   the line is in.
3. **The consumer sends the address.** Make it an **opt-in env var** (Curaibo:
   `PLATFORM_INVITATION_SENDER_ADDRESS`, omitted from the request when unset), so the code merges
   and deploys any time and each stage switches on in its own manifest once 1 and 2 hold there.
   A hardcoded address refuses every invitation on any stage, local dev included, whose instance
   does not allow it.

**A tenant's identity goes into the display name, never the address.** A multi-tenant product
whose tenants want invitations to come "from them" (a law firm inviting its staff) gets that with
`sender_name = "<tenant name> via <PRODUCT>"`, e.g. `Test-Kanzlei via CURAIBO`, while
`sender_address` stays the product's own (curaibo#308). The tempting alternative, the tenant's own
address as `sender_address`, does not route through the tenant's mail server (the PS has no
per-organization SMTP, only the `From` changes), needs each tenant's domain verified at the
platform's relay and listed in the instance-wide allow-list, and recreates the sender/link
mismatch above. Keep `sender_name` within its contract: shorten a long tenant name to 64
characters, strip control characters, and fall back to the product name when none is known, or
the invitation is refused with `400 INVALID_MAIL_BRANDING`.

Verify with a real mail per stage and per sender, from the headers: `From:` on the product domain,
`dkim=pass header.i=@<product-domain>`, `dmarc=pass`. A relay-side "Delivered" proves none of it.
Send the app's own test mail from a tenant **without** a per-tenant SMTP override, or it proves
only that tenant's server (Curaibo's first approval-code test went out through a firm's IONOS
account). Give tenant admins a way to remove their override and fall back to the default
(curaibo#308).

### A local mail sink — the dev counterpart to the relay above

Every local Docker-Compose stack runs the PS with **no `[mail]` section**, so `NoopMailer` swallows
the invitation mail. That is not an edge case — it is the default state of every consumer's dev
environment, and of the e2e stacks built on it. Point the PS at a plain SMTP sink (mailpit,
mailhog) instead:

```yaml
- PLATFORM__MAIL__RELAY_DOMAIN=mailpit
- PLATFORM__MAIL__RELAY_PORT=1025
- PLATFORM__MAIL__TLS=none
- PLATFORM__MAIL__FROM=no-reply@dev.local
# no USERNAME / PASSWORD — the sink has no accounts
```

**This buys coverage, not convenience — and of a path that cannot afford to go uncovered.** The
invitation mail is the entry point for every new user of a PS-integrated app: it carries the
claim link, and it is the only artifact an invitee ever sees *before* they have an account.
Under `NoopMailer` that step is not merely untested, it is **untestable** — so the first party to
exercise it end to end is a real person during onboarding, where a failure reads as "the product
doesn't work" rather than as a bug. A sink turns the mail into an assertable artifact: that it was
sent at all, to the right address, and that the `{orgslug}` expansion into the app's `app_url`
yields a claim route the app actually serves. A wrong route or slug surfaces only when a person
clicks the link — exactly the class of defect that survives to production when nothing below it
can see the mail. mailpit exposes an HTTP API, so a Playwright or
integration suite can fetch the message and follow the link rather than reconstructing it.

> Reading the id from `GET /invitations` under the invitee's own token is a viable alternative when
> a test only needs the **id** (§ *Invitations & memberships*) — CURAIBO resolves invitations that
> way. It tests the id, though, not the mail; the two are complementary, and only the sink covers
> the artifact the user actually receives.

Two constraints, both of which fail at **boot** rather than at send time:

- **Never combine credentials with `tls = "none"`.** The PS refuses it at startup, because lettre
  attaches `AUTH` regardless of transport security — the credentials would cross an unencrypted
  socket in the clear. A sink needs no credentials, so simply omit both. This is not a PS quirk;
  it holds for any sender, including the app's own — § *Credential shape* below.
- **It needs a non-prod image tag.** `tls = "none"` is compiled in behind the `local-dev` Cargo
  feature and is absent from the released image, so a prod build rejects it as an unknown variant
  and crash-loops (the same guardrail as the `local-file` secret store — § *Image tags*). Local
  stacks already pin `latest-dev` for that reason, so this costs them nothing.

Availability: `TLS=none` exists only in `-dev`-channel images (`latest-dev` or a pinned `-dev`
build); a `-prod` pin never carries it, by design.

**Point the app's own sender at the same sink.** The sink is not only for the PS. An app that
sends its own mail has the identical blind spot locally, and a second one that is worse: a
developer with the real `*_DEFAULT_*` values filled in sends **live mail through the production
relay from their laptop**. One sink serving both senders puts everything the product emits —
invitations from the PS, the app's own transactional mail — in a single inbox, and turns the
dev-log fallback of § *App-level default* into a real, assertable message.

The prerequisite is credential-less SMTP on the app side: an all-or-nothing gate that requires a
username cannot point at a sink that has no accounts (§ *Credential shape* below). Curaibo tracks
the sink as #148 and the credential-optional change as #145; until the latter lands, the app's
half of the inbox stays empty and the environment-gated dev log is what stands in for it.

**App-level default vs. per-tenant override (a consuming-app concern, not the PS).** An app that
sends its *own* mail (e.g. Curaibo's 2FA approval codes via `nodemailer`) may want a **default**
SMTP so it works out of the box **plus** a per-tenant override a tenant admin can set. Model the
default as **env/secret config** (never committed), resolved as a fallback only when the tenant
has no override row; keep the tenant override authoritative when present, and never log or return
the password. This is orthogonal to the two instance-level surfaces above — the app's default
does **not** replace the IdP or PS providers (invitations still flow through the PS relay).

> [!IMPORTANT]
> **The app default is all-or-nothing too — but it fails on a different clock than the PS
> `[mail]` above, and on neither clock does it fail *silently*.** Three distinct moments, and
> conflating them is how outgoing mail disappears:
>
> | Moment | PS `[mail]` | App default |
> | --- | --- | --- |
> | Partial config | 🔴 config-load failure → **crash-loop on boot** | stays **inactive**; deploy proceeds |
> | Nothing configured, at **deploy** | — | deploy stays green — the password var is deliberately **optional** |
> | Nothing configured, at **send** | `NoopMailer` **silently discards** (the defect § *A local mail sink* exists to make visible) | **throw** outside development; log/sink in development |
>
> The *inactive-on-partial* half is forced by Cloud Foundry, where a partial env is the **normal**
> case, not an edge case: the non-secret `*_DEFAULT_*` values live in the committed
> `manifest-*.yml` `env:` block (so they are *always* set), while the secret password is an
> **optional, masked CI/CD variable** wired via `cf-deploy.sh` (`cf set-env`, not `exit 1` on
> absence). So the running app routinely sees host/from set but the password unset — gate on the
> **whole credential shape**, never on `if (host)` alone, or a partial gate half-activates into
> unauthenticated/misconfigured send attempts. Keeping the password var optional is deliberate: a
> missing token leaves the default inactive instead of bricking the deploy.
>
> **What must *not* follow from "inactive" is a silent no-op at send time.** An unconfigured
> sender that resolves its promise and returns `void` reports success to its caller, so the mail
> is not merely undelivered — nothing anywhere records that it was ever supposed to exist. That is
> the same pathology as the PS `NoopMailer`, in the one place a consuming app fully controls.
> Curaibo shipped exactly this: `sendEmail()` warned to the console and returned, its only caller
> was the 2FA approval code, and administrators waited for codes that were never sent, in
> production, with no trace (#159). **Gate the log fallback on the environment** — dev-log (better:
> a local sink, below) when `NODE_ENV !== 'production'`, a typed error otherwise.

### Throwing is only half the fix — the caller has to surface it

An error the transport rewrites on the way out is no more visible than the no-op it replaced.
Most RPC layers **normalize** anything they do not recognize into a generic 500: oRPC's
`toORPCError` replaces every non-`ORPCError` with `INTERNAL_SERVER_ERROR` / *"Internal server
error"* before serialization, and tRPC (`getErrorShape`) and GraphQL (`formatError`) do the
equivalent. So `throw new Error('configure outgoing mail first')` reaches the operator as
*"Internal server error"* — the misconfiguration is now loud in the logs and still invisible to
the one person who can fix it.

Three things make the failure actually arrive:

- **Throw the transport's own error type at the boundary**, carrying a status the client can act
  on. Curaibo maps `EmailProviderNotConfiguredError` to `ORPCError('PRECONDITION_FAILED')` (412,
  not 500 — the tenant has to configure outgoing mail first, so an unchanged retry cannot
  succeed) with a message naming the settings page.
- **Keep the error class in a side-effect-free module.** A caller narrowing with `instanceof` has
  to import the class, so if it lives next to the sender it drags `server-only`, the SMTP client
  and the DB client into that caller's module graph — which in Next.js/RSC is a build error, not
  a nuisance. A bare `email-errors.ts` with no imports costs nothing and keeps the narrowing
  available everywhere.
- **Assert the type and code in tests, not the message.** A handler test that calls the procedure
  directly bypasses the normalizer, so `rejects.toThrow('…text…')` passes for a plain `Error`
  whose text the user will never see — a green test over an invisible failure, which is how the
  Curaibo defect survived review. Assert `toBeInstanceOf(ORPCError)` **and** `.code`, and if the
  message matters, assert it *after* pushing the error through the normalizer
  (`toORPCError(err).message`).

### Credential shape: a pair, not a tuple — and never in the clear

Both products converge on the same two rules, because both transport libraries behave the same
way:

- **Credentials are a pair — both or neither.** The PS enforces it at startup (§ *Email / SMTP*
  above); an app default should resolve to "no config" on a half-set pair for the same reason.
  Note this is *weaker* than "all four of host + username + password + from": once credential-less
  SMTP is supported, **host + from** are the required part and the credential pair is optional,
  which is what lets a relay that takes unauthenticated SMTP — or a local sink — work at all.
  Curaibo's `loadDefaultSmtpConfig` still requires all four and so cannot reach a sink; #145 moves
  it to the pair rule.
- **Never combine credentials with `tls = none`/`tlsMode = 'none'`.** Neither library gates
  authentication on transport security: lettre attaches `AUTH` regardless
  (`transport.rs`), and nodemailer selects `this._supportedAuth[0] || 'PLAIN'` whenever `auth`
  carries a user and pass, without consulting TLS state
  (`smtp-connection/index.js`). So the combination puts the relay password on the wire in
  base64 over plain TCP. The PS refuses it at boot; an app that *offers* the mode in a settings
  UI has to refuse it on save **and** on "test connection" (Curaibo #145 — reachable by
  configuration alone, no misdeployment needed). Omit `auth` entirely when there is no username —
  nodemailer errors with `Missing credentials for "PLAIN"` on a present-but-empty `auth`, so it
  must be an omission, not a blank.
- **Name the TLS-on-connect mode `implicit`, not `ssl`.** SSL has been prohibited since RFC 7568
  (2015) and nothing here speaks it; RFC 8314 names the two mechanisms *Implicit TLS* (port 465)
  and *STARTTLS* (port 587). The PS already uses `none | starttls | implicit`, so an app on the
  same vocabulary is one less mapping to get wrong. Label them for the reader, though — a
  law-firm admin is copying settings off a provider help page that says "SSL/TLS".

### One creds source, and keeping the secret out of the conversation

All three consumers (ZITADEL SMTP, PS `PLATFORM__MAIL__*`, an app default) need the **same relay
key**, so it lives in **one gitignored place**, `~/.secrets/<provider>/.env.<profile>`. The
convention, its `smtp.env` template, how the ZITADEL MCP discovers the folder, the pre-flight test
(`check-smtp-creds.py`) and the per-relay notes are owned by the `transactional-email-knowledge` skill
(`sovereign-deploy` plugin). What follows is how the PS-side consumers read it.

**The secret must never enter the agent conversation/transcript.** A password passed as a tool
argument or interpolated into a shell command is captured in the transcript — redaction of
*server-side logs* does not help. Two leak-safe patterns, one per consumer type:

- **MCP tool (ZITADEL):** pass a **non-secret `credsProfile`** (plus `credsDir` when two provider
  folders share the profile name) to `zitadel_set_smtp_config`; the MCP reads `SMTP_*` from
  `~/.secrets/<provider>/.env.<profile>` server-side. The model names the profile, never the key.
- **CLI (PS CI/CD vars, an app's deploy env):** **source-and-pipe** in a single command so the
  value goes file → tool without the model interpolating it:

  ```bash
  set -a; . ~/.secrets/<provider>/.env.<profile>; set +a
  glab variable set PLATFORM__MAIL__PASSWORD "$SMTP_PASSWORD" --masked -R <ps-instance-infra-repo> --scope live \
    --description "SMTP relay password (relay SMTP key/API token) for the PS [mail] section. Rotate at the relay provider (e.g. Lettermint → Project API token)."
  ```

  Only the variable name, repo, description, and file path appear in the transcript — `glab` doesn't
  echo the value. Always pass `--description` (see *Self-documenting CI/CD variables* below).

### Self-documenting CI/CD variables

Every CI/CD variable this integration creates (`PLATFORM__MAIL__*`, `PLATFORM__SECRET_STORE__AUTH__*`,
service-identity keys, client-id lists) must carry a **`--description`**. A maintainer reading
Settings → CI/CD → Variables should learn, without cross-referencing the pipeline: **what env var it
feeds**, **which stage/instance** it belongs to, and **how to rotate it**. A masked value shows as
`••••••` in the UI, so the description is the *only* human-readable label it has.

- Pass `--description "…"` on **every** `glab variable set` (and in provisioning scripts like
  `stackit-vault`). GitLab caps descriptions at **255 characters** — keep them terse or the API
  rejects the whole call (`description: is too long`).
- **Backfilling** an existing variable's description does **not** require its value: a description-only
  update preserves the value (and masked/protected flags) —
  `glab api --method PUT "projects/<url-enc-path>/variables/<KEY>" --field "description=…"`. Use this
  to annotate secrets you don't hold the plaintext for.

---

## Credential choice: private key JWT vs client secret

Both are valid OAuth2 service-identity credentials. Default to **private key JWT**
(`urn:ietf:params:oauth:grant-type:jwt-bearer`) over client secret + `client_credentials`:

| | Private key JWT (preferred) | Client secret |
| --- | --- | --- |
| Secret at token endpoint | Only a short-lived signed assertion crosses the wire | The long-lived shared secret itself |
| Who holds what | App holds private key; IdP holds only the public key | Both app and IdP hold the same secret |
| Rotation | Replace the key | Re-issue + redistribute the secret |
| Implementation cost | Sign a JWT assertion (tiny) | Post a secret (tinier) |

The marginal security win is real even when the granted scope stays broad — because the
fix for an over-privileged shared API key is **credential quality** (attributable,
ephemeral, independently revocable), not necessarily narrowing the scope.

---

## The deprecated `x-api-key` path — what to migrate away from

Legacy integrations authenticate with a static **`PLATFORM_SERVICE_API_KEY`** in an
`x-api-key` header. Avoid it for new work and migrate existing apps:

- It is an **anonymous, unrestricted, shared** secret. The resource server only checks
  it against a flat allow-list (`api_key.rs` — `config.api_keys.contains(&api_key)`),
  with **no org or app scope**. Any holder can act on any organization.
- It is **deprecated** in favor of OAuth2 s2s tokens — see the
  [Platform-Service wiki: Administrative and service-to-service access](https://gitlab.com/itemis/solutions/pltf/platform-service/-/wikis/Administrative-and-service-to-service-access#obtaining-a-service-to-service-access-token).

Migration is mechanically small with the SDK (below): swap the `x-api-key` header for a
bearer-token resolver.

### Delegation: the `itemis-on-behalf-of-user-id` header (admin plane only)

The Platform Service honors `itemis-on-behalf-of-user-id: <userId>` **only on an admin token**:
it proves admin authentication first and then acts as the named user. The same header on any
other token — a user token or a B2-service token — is refused `403 Forbidden`
(`platform-service@6baf8cab`, `src/router/utils/extractors/authenticated_user.rs`). And a
subscription write sent with it is refused `403 ADMIN_ACCESS_REQUIRED`, since the header moves
the request onto the user plane.

Because the admin identity belongs only in out-of-band ops scripts (*B2* above), **delegation is
not available to the app or worker runtime at all**. What a runtime does instead:

- **A user is present** → B1: forward their own token. The call already *is* the user.
- **No user, and the work is a read the `service` role covers** (base read + secret read in the
  organizations that granted it) → B2-service.
- **No user, and the work needs a specific user's rights** → defer it until that user is present,
  or move it into an ops script — never put the admin key into the runtime to reach it.

An ops script that does use the header carries the trust boundary with it: the admin token
authorizes setting it to *any* user, so derive the value only from trusted state (the script's
own arguments, never input relayed from an app endpoint) and keep the token short-lived.

---

## The generated client SDK

Do **not** hand-roll a `fetch` client. The Platform Service ships a generated SDK
(generated per language from the same OpenAPI contract in the `platform-client-sdks`
repo — TypeScript shown here; Java/Rust/… follow the same model):

- Package: **`@itemis-solutions/platform-client-sdk`**, from the itemis Nexus
  (`https://artifacts.itemis.cloud/repository/npm-private`, `npm login` required).
  - **Map only the scope**, so every other package keeps coming from npmjs: a committed `.npmrc`
    with `@itemis-solutions:registry=https://artifacts.itemis.cloud/repository/npm-private/`.
  - **CI logs in from the inherited group variables** `NEXUS_USER`/`NEXUS_PASS` (set on the
    top-level `itemis` GitLab group), written to the user-level `~/.npmrc` before the install,
    never into the repository: `printf '//artifacts.itemis.cloud/repository/npm-private/:_auth=%s\n'
    "$(printf '%s' "$NEXUS_USER:$NEXUS_PASS" | base64 | tr -d '\n')" >> ~/.npmrc`. pnpm reads it the
    same way. Developers use their own Nexus login. The consequence to accept: every
    `npm`/`pnpm install` now needs those credentials, so a missing `NEXUS_USER`/`NEXUS_PASS`
    breaks every job that installs, not only the ones that use the SDK. Say so in the merge
    request that adds the SDK.
  - **Write the lockfile with CI's package manager version.** Adding the SDK with a newer local
    pnpm or npm also rewrites unrelated entries (prism.app!254: a local pnpm 12 turned
    `ajv-formats`'s optional peer into a plain dependency where CI runs 11.3.0). Regenerate from
    the base's lockfile with the pinned version (`npx -y pnpm@<ci-version> install
    --lockfile-only`) and check that the diff holds only the SDK entries. When merging the base
    in later, resolve `pnpm-lock.yaml` as the base's file plus your own entries, then confirm with
    `install --frozen-lockfile`.
  - **Use the SDK from the first PS call**, even for two endpoints: hand-written `fetch` calls are
    quick at first and hard to replace once more endpoints have accreted.
  - Contract details that surprise: header parameters (`itemis-organization-id`) are request
    fields (`organizationId`); models are camelCase while the wire is snake_case; set-typed fields
    take a `Set` (`serviceAccountSubjectIds: new Set([id])`); errors are `ResponseError`, whose
    body you read from `e.response.clone()` (`{ message, error, args }`).
- Generated with **openapi-generator's `typescript-fetch`** generator
  (`useSingleRequestParameter=true`, `supportsES6=true`), configured per client instance.
- The OpenAPI contract declares **both** security schemes — `ApiKeyAuth` (`x-api-key`)
  and `BearerAuth` (`http`/`bearer`/JWT) — so the SDK supports both natively.

> **There is no global `OpenAPI` object any more.** The TypeScript SDK moved off the
> retired `openapi-typescript-codegen` (platform-client-sdks `329c26b`); `OpenAPI.BASE` /
> `OpenAPI.TOKEN` / `OpenAPI.HEADERS` and the static `XService.method()` namespaces are
> gone — `require(pkg).OpenAPI` is `undefined`. Config is a `Configuration` instance handed
> to each `*Api` class. Code or docs still assigning `OpenAPI.*` predate the migration and
> will not compile.

```ts
import { Configuration, UsersApi, OrganizationsApi } from '@itemis-solutions/platform-client-sdk';

export const platformConfig = new Configuration({
  basePath: platformServiceUrl,                    // from VCAP_SERVICES (see Transport)
  accessToken: async () => tokenProvider.getBearer(), // Plane-B: resolver, cache+refresh inside
});

const usersApi = new UsersApi(platformConfig);
const organizationsApi = new OrganizationsApi(platformConfig);
```

`accessToken` accepts a **string, a promise, or an async resolver**
`(name?, scopes?) => Promise<string>` — so a token provider that mints (private key JWT →
token endpoint) and caches/refreshes the bearer plugs straight in. Share **one**
`Configuration` per plane across all its `*Api` instances; the resolver runs per request. Give
each plane its **own** `Configuration` — the user token (B1), the service identity (B2-service)
and, in ops scripts only, the admin identity (B2-admin) — rather than one config whose resolver
switches planes on an `AsyncLocalStorage` flag: a flag makes the admin plane one missing
`run()` away from every request path, and keeps the admin key in the runtime environment.

**Three shape details the types don't announce:**

- **Responses are enveloped.** Every operation resolves to `ApiResponseFor<T>AndStatusOk`,
  i.e. `{ data: T }` — unwrap once in the facade (`(await p).data`), not at each call site.
- **Errors are `ResponseError`, carrying the raw *unread* `Response`.** Reading the body
  consumes it, so **clone before reading** (`await err.response.clone().json()`) and fall
  back to `statusText` for non-JSON. Keep `err.response.status` — call sites branch on it
  (409 conflicts, 404 vs 410). The old `ApiError` (with an eagerly parsed `.body`) no longer
  exists; `FetchError` and `RequiredError` are the other two error classes.
- **Header parameters appear as ordinary camelCase request fields.** The generator is run
  with `--parameter-name-mappings itemis-organization-id=organizationId,…`, so
  `{ organizationId }` in a request object may be a *header*, not a path segment. Consequence
  for review: you cannot tell from the call site which operations are org-scoped by header —
  read the operation's docstring (it names the header) rather than inferring from the shape.

**Per-request `on-behalf-of` (ops scripts only — see *Delegation*):** `itemis-on-behalf-of-user-id`
is a **declared parameter on every operation** (`onBehalfOfUserId?: string`), so pass it per call. Never bake it into the
shared `Configuration.headers` — that would make one user's delegation leak into every other
request in the process.

### Pinning a version floor is not the same as running it

This knowledge base prescribes **version floors** in several places (SDK/PS **≥ 1.6.1** for the
secret wire shape and for invitations, PS **≥ 1.5.9** for nested role claims, and the 1.7.0 and
1.8.0 floors in [Version floors and deploy order](#version-floors-and-deploy-order)). Every one of them
fixes a **silent** failure — an empty read, a uniform 404 — so the only proof a bump took effect
is a **real round-trip, per runtime**. Bumping `package.json` proves the *intent*, not the
loaded code.

**A stack that runs more than one PS-calling process holds more than one copy of the SDK.** A
Next.js app **and** a background worker (a separate container in dev, a separate CF process in
prod) resolve `@itemis-solutions/platform-client-sdk` independently, so a bump can land in one
and not the other — and nothing anywhere reports the skew. The usual dev-loop mechanism: the
compose service bind-mounts the repo at `/app` and masks `/app/node_modules` with an **anonymous
volume**, so `node_modules` comes from the **image**, not the host. *Source* edits hot-reload
through the bind mount (the container looks current); a `package.json` change does **nothing**
until the image is rebuilt.

- Recreate with `docker compose up -d --force-recreate --build` — `--build` is what makes the
  new dependency reach the container. Docker's layer cache keeps it cheap: `npm ci` only reruns
  when `package.json` / `package-lock.json` / `.npmrc` changed.
- Add `-V` / `--renew-anon-volumes` if the recreate reuses the previous container's anonymous
  volumes (Compose carries them over by default unless the containers were removed with their
  volumes first).
- Verify **inside each** container (`npm ls @itemis-solutions/platform-client-sdk`), not on the
  host.

> **Worked example — curaibo MR !85.** The SDK fix for the secret-value decode reached the web
> app but not the worker, whose container kept a stale `node_modules` from an unrebuilt image.
> Because the worker has its **own** code path for reaching secrets, the version skew presented
> as a defect in that code — the debugging went into the duplicated implementation instead of
> into "which SDK is this process actually running". Two diagnostic tells for next time: the
> failure is **per-process, not per-code-path**, and worker *source* edits took effect while the
> dependency fix did not.

### Version floors and deploy order

The floors a consumer's features need, and the order in which a consumer change and a PS upgrade
reach a stage:

| Consumer relies on | PS floor | Deploy order per stage |
| --- | --- | --- |
| camelCase `secret_value` tags, invitation lookup keyed as documented | ≥ 1.6.1 | PS first |
| `role_fqn` on `createOrganization` (creator on your role) | ≥ 1.7.0 | PS ≥ 1.7.0 → consumer passing `role_fqn` → PS 1.8.0. An older PS ignores the field and the creator silently stays `owner`; a consumer still switching the creator afterwards breaks on 1.8.0 |
| `service_account_subject_id` on `createOrganization` | ≥ 1.7.0 | PS first; an older PS ignores it and the identity gets no grant |
| Claim-page `app_url` with `{orgslug}` | ≥ 1.8.0, **lockstep** | consumer and PS move together: below 1.8.0 `{orgslug}` is not substituted, from 1.8.0 `{invitationid}` is refused |
| `updateSubscription`, `null`-only unlimited seats | ≥ 1.8.0 | PS first; keep delete + recreate until every stage runs it |
| `sender_address` on `createInvitation` / `renewInvitation` | ≥ 1.9.0 | relay verifies the domain → PS ≥ 1.9.0 allows the address → consumer sends it, switched on per stage (§ *Sending from the product's own domain*) |
| Feature access from `getAvailableFeature*` alone (expiry and seats enforced) | ≥ 1.10.0 | PS first; keep the bridge (`PS_ENFORCES_FEATURE_ACCESS = false`) until every stage runs it. Before the PS moves, assign seats to every member of a seat-limited subscription who should keep its features, or set `num_seats` to `null` |
| Subscription sync on the service identity (namespace ownership) | ≥ 1.10.0 | PS first → the preconfiguration step registers the namespace owner → the provisioning process leaves the admin credential |
| Owners switch renewal on their own token | ≥ 1.10.0 | PS first, then the app's role carries `pltf:organizations:manage-renewals` → consumer calls it; keep the provisioning-process bridge until then |
| `service_account_role_fqn` on `createOrganization` | ≥ 1.10.0 | PS first → the app registers its role → consumer sends the field |
| A creator role of the app's own on `createOrganization` | ≥ 1.10.0, **consumer first** | the role holds `pltf:organizations:delete` before the PS moves to 1.10.0; otherwise every organization creation answers `400 CREATOR_ROLE_GRANTS_NO_OWNERSHIP` |
| Plan `description` | ≥ 1.10.0 | PS → SDK 1.10.0 in the sync and in every reader. An older SDK drops the field on read |

**Move your own dev/e2e image pin with the feature.** A consumer change that starts relying on a
newer PS feature must also move the PS tag its local compose stack and e2e environment run: the
`${PLATFORM_TAG:-…}` fallback in the compose file's two `image:` lines, which should be the only copy
(see *Two mechanical traps when pinning a local stack* below). Otherwise the tests run against a PS
that ignores the new field, and the failure looks like a bug in the change. The same holds for an
SDK bump: an SDK that reaches for 1.10.0 endpoints against a 1.9.0 dev stack fails the same way. Curaibo's `role_fqn` MR (curaibo!256) lost a fix round to a dev stack still on 1.6.2, where
the new firm's creator stayed `owner` with no capabilities. Tell developers whose local env files
override the tag to move it as well.

#### Other 1.8.0 changes a consumer notices

- **`403 EMAIL_NOT_VERIFIED` on first sign-in** when the IdP's userInfo lacks
  `email_verified: true`. The address decides which account or invitation a first sign-in attaches
  to, so an unverified one is refused. Entra ID never sends the claim: its PS deployments must set
  `oauth2.email_verified_by_provider = true`. Elsewhere, check that the IdP's user records carry a
  verified address (seeded ZITADEL users need `isVerified: true`; Cognito users need the
  `email_verified` attribute) before the PS moves to 1.8.0.
- **Invitation mail branding.** `createInvitation` / `renewInvitation` accept optional
  `product_name`, `sender_name` and `locale` (`en` default, or `de`); a blank, over-64-character or
  control-character value is `400 INVALID_MAIL_BRANDING`. The mails also carry an HTML part next to
  the plain text. Regenerate the SDK to send the fields.
- **Default organization.** Removing a user's membership in their default organization clears the
  default; a request that relies on the default then answers `404 NO_DEFAULT_ORGANIZATION_SET`,
  which the app should handle by letting the user pick a new default.
- **Pending invitees see nothing.** `getResources` without an organization header and the resource
  bulk fetch no longer list a resource to a user whose organization membership is still pending.
- **Resource-role checks answer instead of failing.** `getAvailableResourceRoles*` answer `200` with
  an empty list, and `checkResourceRole` answers `403 ROLE_NOT_AVAILABLE`, for a caller without an
  active resource membership or with a pending organization membership, where both used to answer
  `404 NO_SUCH_RESOURCE_MEMBERSHIP`. Code branching on that `404` must move.

#### 1.9.0 changes a consumer notices

- **`deleteUser` can refuse with `409 USER_IS_SOLE_OWNER`** (the one breaking change): when the
  user is the only owner of an organization other humans belong to. Its arguments list the
  organizations by id and slug; hand ownership over or delete them, then repeat. Organizations
  the user owns as their only human member, `Personal` included, are now deleted with the user.
- **Pending invitees are hidden from callers without `manage-members`.** Member listings leave
  invitations out for them, and a single-member lookup of a pending invitee answers `404` instead
  of `403`. A listing that must see invitations needs a caller holding `manage-members`.
- **Profiles of unbound invitees answer `404 NO_SUCH_USER_PROFILE`** (single lookup) or are left
  out (bulk fetch, deprecated list), where they used to fail the whole request with `500`.
- **`sender_address`** on invitations (§ *Sending from the product's own domain*).

No response changes shape, so an SDK 1.8 consumer runs unchanged against a 1.9 server unless it
calls `deleteUser` or lists invitations as a caller without `manage-members`. Curaibo `main` on
SDK 1.8.0 was checked against all four before CF live moved to 1.9.0.

#### 1.10.0 changes a consumer notices

Breaking, each with what to do before the stage's PS moves:

- **Feature and plan availability answers per member** (§ *Checking feature access at runtime*). A
  seat-limited subscription without assigned seats, or with expired ones, takes its features away
  from the members concerned; an expired subscription grants nothing. Assign seats or set
  `num_seats` to `null` first. A service identity or admin token gets the organization-level
  answer.
- **`409 MEMBER_IS_LAST_OWNER`** from `removeOrganizationMember` and `updateOrganizationMembership`,
  and **`400 CREATOR_ROLE_GRANTS_NO_OWNERSHIP`** from `createOrganization` (§ *Put the creator on
  your role at creation*). An app creating organizations with a role of its own puts
  `pltf:organizations:delete` into it first.
- **`409 ORGANIZATION_HAS_UNSETTLED_ACCOUNTS`** from `deleteOrganization` and `deleteUser` for an
  organization holding an account with a non-zero balance and at least one transaction. Accounts
  that hold nothing are now deleted with the organization (they answered `500` before). An admin
  settles the balance with `createAccountTransaction` or removes the account with `deleteAccount`,
  then repeats the call.
- **`403 NAMESPACE_PERMISSION_DENIED` instead of `403 ADMIN_ACCESS_REQUIRED`** when a user token
  that owns no namespace calls `createSubscription` or `removeSubscription`.

Changed without a new code:

- **`deleteUser` decides every organization the user is an active member of by three rules**, with
  the same owner definition: the only owner of an organization other humans belong to is refused
  `409 USER_IS_SOLE_OWNER` as before; an organization left without an active human member is
  deleted with the user, whatever the user's role; anywhere else only the membership goes. So it
  now also deletes an organization a non-owner or a service account leaves empty of humans.

New:

- namespace-owned subscription sync (§ *Creating and changing subscriptions*), the owners' renewal
  switch (§ *Switching renewal is owner work*), `service_account_role_fqn` (§ *B2*) and plan
  `description` (§ *Naming plan and feature FQNs*);
- **`GET /about`**, without authentication or database: `{ version, commit_short_sha,
  pipeline_id, channel }`, the parts of the serving image tag, inside the configured CORS policy.
  Use it to confirm which build a stage serves instead of downloading `/openapi.json`, whose
  `info.version` now also carries the channel (`1.10.0-cefd23cd-3022402456-prod`). Behind an API
  gateway it is reachable only once the gateway passes it without authentication; on the AWS
  deployments that is platform-web-backend!229.

Every new code is an error-code string an older SDK still delivers in the response body, and no
existing response changes shape, so an SDK 1.9 consumer keeps working against a 1.10 server as long
as it matches error codes as strings and needs none of the new fields or operations. Regenerate the
SDK to send `service_account_role_fqn` or `description`, to read `description`, and to call the
namespace operations.

### Invitations & memberships — non-obvious SDK/contract points

A few invitation/membership details the generated types don't make obvious (each verified
against the current SDK and PS source):

- **`createInvitation` returns a `MemberResponse`, not an invitation object** — and the field
  you want is **`member_id`**, the invited principal (the pending user's UUID). `identifier`
  is the invitee's **email** for `type=INVITATION` (`member.rs`,
  `impl From<Invitation> for Member`: `.identifier(email.into())`); it is a display handle,
  never an id.
- **The invitation id is not in that response, and the inviter never sees it.**
  `From<Invitation> for Member` drops it (`id: _`) on purpose; it appears in no member listing
  and no response to the inviter. The only caller who can read it is the **invitee**, signed in
  with the invited address, through `getInvitations` (`GET /invitations`, user-scoped). **So the
  only handle an app can persist for a pending invitation on the inviting side is the
  `member_id`** — and it should be *named* that (`platform_member_id`), because a column called
  `platform_invitation_id` invites a later reader to join the invitation id against it, which
  silently never matches.
- **`getMembersOfOrganization` returns one mixed list discriminated by `type`
  (`MemberType.User` vs `MemberType.Invitation` — values `'user'` / `'invitation'`).** Real members and still-pending invites come
  back together — filter by `type`, and read `pending_until` (set only on invitations) for
  expiry. Since PS 1.8.0 invitations appear only for a caller that also holds
  `pltf:organizations:manage-members` (resp. `pltf:resources:manage-members`); anyone else gets
  the joined members alone, and the single-member lookup answers `404` for a pending invitee.
  An invitation row carries the invited address and nothing else — no name, no picture, `kind`
  `human` — whether or not that address already has an account. There is no separate "list pending invitations of an org" call: pending invites *are*
  members of type `INVITATION`.
- **The invite `app_url` is the URL of your claim page, with the literal `{orgslug}` as its only
  placeholder (PS ≥ 1.8.0).** PS replaces `{orgslug}` with the organization's slug and puts the
  result in the mail, e.g. `app_url: 'https://app.example.com/invitation/{orgslug}/claim'`. The link
  carries **no** invitation id, token or address: every invitee of an organization gets the same
  link from a given app, and which invitation a visitor claims follows from the address they sign
  in with. A value with any other `{…}` (including `{invitationid}` and a differently cased
  `{orgslug}`), an unmatched brace, no `{orgslug}`, or a scheme other than `http`/`https` is
  refused with `400 INVALID_APP_URL_TEMPLATE` and nothing is created or renewed. The claim page
  signs the visitor in (with `prompt=login`, below), calls `getInvitations`, picks the invitation
  whose `organization_slug` matches, and accepts it with `acceptInvitation`
  (`PATCH /invitations/{invitationId}`) or declines it with `rejectInvitation`
  (`DELETE /invitations/{invitationId}`); no invitation for that slug usually means the visitor signed
  in with another address than the one invited. The page cannot name the invited address, since
  the link does not carry it, so it should tell the visitor to sign in with the address the mail
  was sent to. **This is lockstep:** a PS below 1.8.0 does not substitute
  `{orgslug}`, and 1.8.0 refuses the old `{invitationid}` form, so the consumer's `app_url` and
  claim route move together with the PS version on each stage.
  **The mail only actually leaves if the PS `[mail]` relay is configured** (`PLATFORM__MAIL__*`;
  see *Email / SMTP* above) — otherwise the `NoopMailer` drops it and the invitee never hears.
- **Manage a pending invitation by `(member_id, organization)`, decide it by token.** Since
  **1.6.1** the two *management* operations are keyed on the member:
  `DELETE /invitations/members/{memberId}` and `POST /invitations/members/{memberId}/renew`,
  with the organization supplied **only** via the `itemis-organization-id` header — no slug, no
  `itemis-resource-id`, no default-org fallback (resolving those would leak an existence oracle
  through RLS), and a missing header is a `400`. The two *invitee* operations
  (`acceptInvitation`, `rejectInvitation`) take the invitation id, which the invitee reads from
  `getInvitations`. Since 1.8.0 they are `PATCH` / `DELETE /invitations/{invitationId}`; the old
  `POST …/accept` / `…/reject` routes are still served but undocumented, so a regenerated SDK
  calls the new verbs under the same method names. The
  `operationId`s were kept stable across this change, so **nothing looks renamed** — only the
  type checker catches the new signature.
- **`deleteInvitation`/`renewInvitation` answer a uniform `404 NO_SUCH_INVITATION`** — for a
  missing row, an unknown member, *and* a caller lacking `manage-members` in that organization
  (so a known `member_id` can't probe foreign orgs). Don't read a 404 here as "already gone";
  it may equally be "not allowed".
- **`acceptInvitation`/`rejectInvitation` answer `410 INVALID_LINK`** for an unknown or
  already-used invitation id, not `404`. An app that branched on `NO_SUCH_INVITATION` must handle 410.
- **Re-inviting an address the PS still holds an invitation for is a `409` — and the recovery must
  not use your stored `member_id`.** The local invitation row and the PS invitation are two records
  that drift: a revoke whose PS-side deletion never completed leaves the PS holding a pending
  invitation while the local row already reads "revoked", so the next `createInvitation` for that
  email conflicts — and the app's own roster shows nothing to explain why. Recovering via the stored
  `platform_member_id` is **circular**: the premise of the recovery is that local state is
  untrustworthy, so a lookup keyed on it silently finds nothing precisely when the handle is what
  drifted. Re-resolve from the PS instead — list the org's members, filter `type === INVITATION`, and
  match `identifier` against the email (that field *is* the invitee's email for invitation members,
  and this listing is the only way to enumerate an org's pending invitations at all). Since PS
  1.8.0 the listing includes invitations only for a caller holding `manage-members`, so run the
  recovery under such a token — the service identity's `service` role does not carry it. Then revoke
  what you find and retry the create **once**; an unbounded retry against a `409` is a loop.
  **Compare the email case-insensitively** — the PS treats `Foo@x.de` and `foo@x.de` as one invitee,
  a raw string comparison does not. (curaibo #123 / MR !124.)
- **A path that reconciles with PS must fix *both* sides — including the cache that shadows the
  local one.** Where a local row survives beside the PS object (audit, app-specific fields), a
  re-invite that *replaces* the PS invitation has to replace the local row too, or the roster renders
  a stale "revoked" entry next to the fresh pending one. The trap sits one level further out: an
  optimistic client cache that **prepends** the new invitation encodes an *append-only* assumption.
  The moment the server action gains replace semantics, prepending yields two rows for one invitee
  until the next refetch — a UI bug with no server-side symptom. Drop the entries the server replaced,
  under the same normalization (lowercased email), so the optimistic update mirrors what a refetch
  would return.
- **On first login PS adopts the pending user row by email and keeps its UUID**
  (`user_access_token.rs`: unknown `subject_id` → `User::by_email` → `set_subject_id`). So after
  the invitee signs in, **`getCurrentUser().id` *is* the `member_id` of their invitation.** That
  is what lets an app reconcile its local invitation row on the accept path without persisting
  anything extra — and it is the correct join key there, *not* the invitation id.

> **Version floor: require PS/SDK ≥ 1.6.1.** 1.6.0 shipped these four endpoints keyed on
> `member_id` where the contract said token, so *every* valid invitation link 404'd; 1.6.1 fixes
> the lookup, re-keys delete/renew off the token deliberately, and moves accept/reject to 410.
> An app pinned below that is either broken or accidentally right for the wrong reason. The
> claim-page `app_url` needs **PS ≥ 1.8.0**, in lockstep (above).

---

## Transport topology (Cloud Foundry)

An integrating app needs **both** routes to the Platform Service:

| Route | URL source | Use |
| --- | --- | --- |
| Internal `apps.internal` | `VCAP_SERVICES.<svc>.credentials.url` | **Service-to-service** backend calls inside CF (Plane B) |
| Public | `VCAP_SERVICES.<svc>.credentials.public_url` | User-scoped/external access that must escape the CF network |

Wiring the CUPS + cross-space network policy that expose these is **not** this
integration's job — delegate to the **`cloud-foundry-shared-service-consumer`** skill,
which closes its own documented gap ("for OAuth-authenticated services the consumer
additionally obtains a token from the IdP — outside the scope of this skill"). That token
acquisition is exactly Plane B above.

Read `Configuration.basePath` from `credentials.url` (internal) for backend calls; reserve
`public_url` for the rare case a call must leave CF. The token endpoint (IdP) is always
external regardless.

**Don't wire the PS base URL as a deploy/CI variable.** In CF it comes from `VCAP_SERVICES`
(the consumer CUPS); a `PLATFORM_URL`-style env var is a **local-dev fallback only**, not a
per-stage deploy secret. And **don't** keep a hardcoded URL default in the resolver — if
neither VCAP nor the local fallback is set, **fail fast** with a clear "URL not configured"
error rather than silently hitting a wrong host (do the check at first-call time, not at
module load, so the mock/dev path still imports cleanly).

---

## Operating the PS directly — ad-hoc diagnostics via the s2s admin token

When neither the app UI nor a purpose-built tool covers a read or one-off repair you need
(diagnosing a stuck login, inspecting/renewing an invitation, listing an org's members
including still-pending invitations), you can drive the **PS REST API directly** with the app's
**B2-admin identity** — the instance-wide one, since diagnostics typically cross organizations
(see *B2* and *The generated client SDK*). Note the runtime key in the app's environment is the
**least-privilege** one since PS 1.6.2 and deliberately cannot do this; supply the admin key for
the run instead of reaching for it from the app env.

Run it **from inside the consuming app's Cloud Foundry container** when the script needs
something only the container has (database CUPS credentials, or an instance without a public
route) — the credential then never leaves the container.

> **🔴 Keep the credential in the container.** Never pull the service key or a minted token
> into your local shell or the agent transcript. Grepping `cf env` for the key, or a local
> token-minting script, materializes the secret into the conversation (and is correctly blocked
> by the credential-materialization guard). Mint and call **in-container**; print only
> non-secret results, never the token.

> **The PS is usually reachable from outside too — check before assuming otherwise.** The app
> reads the internal `apps.internal` URL from `VCAP_SERVICES` because it is the shorter path, not
> because it is the only one; the deployed instance typically also has a public route
> (`https://<stage>.platform.<domain>/health`). If it does, an ops script needs **no** container
> at all — set the base URL and run it from a workstation or a CI job. Assuming
> apps.internal-only leads to rewriting scripts as container-runnable artifacts for no reason.
> A CF task is genuinely required only when the script needs something that exists **solely**
> inside the container — above all the database CUPS credentials.

Recipe (CF nodejs buildpack; ZITADEL jwt-bearer — adjust the mint for another IdP):

```bash
# node isn't on PATH in the ssh session; it lives under /home/vcap/deps/<N>/node/bin/node
cf ssh <app> -c "cd /home/vcap/app && /home/vcap/deps/1/node/bin/node" < script.cjs
```

The `script.cjs` is self-contained (no app imports needed): sign the RS256 jwt-bearer assertion
from `PLATFORM_SVC_KEY_JSON` with `node:crypto`, POST it to the IdP token endpoint
(`OIDC_ISSUER/oauth/v2/token`, grant `urn:ietf:params:oauth:grant-type:jwt-bearer`, scope
`openid urn:zitadel:iam:org:project:id:${OIDC_PLATFORM_AUDIENCE}:aud urn:zitadel:iam:org:projects:roles`),
then call PS REST with global `fetch`. Base URL = the `VCAP_SERVICES` `user-provided` service whose
name matches `/platform/i` → `credentials.url` (e.g. `http://platform-preview.apps.internal:3000`).

Useful endpoints for diagnosis (admin token; see *Invitations & memberships*):

- `GET /users/?email=<email>` — resolve a PS user (empty ⇒ the person has **no PS user row yet**,
  i.e. never completed a successful `getCurrentUser` — a strong signal their login never reached PS).
- `GET /organizations/{id}/members` — members **and** pending invitations in one list: an invitation
  is `type=invitation`, `member_id` = **the invited principal's user UUID** (not the invitation id —
  that stays private), `identifier` = invitee email, `pending_until` = expiry. **The only way to list
  an org's pending invitations** (there is no admin "list org invitations" endpoint; `GET /invitations/`
  is user-scoped and needs the invitee to already have a PS row, so it's useless for a
  not-yet-provisioned user). This listing is also where you read the `member_id` for the two calls
  below when the app didn't keep it.
- `POST /invitations/members/{member_id}/renew` (extend + resend) and
  `DELETE /invitations/members/{member_id}` — both need `itemis-organization-id` as a **header**
  (nothing else names the org here) and answer a uniform `404` for "no invitation", "unknown member"
  and "you may not manage this org" alike. Accepting (`PATCH /invitations/{invitationId}`) is the
  invitee's own call, under their own token; an operator cannot accept on someone's behalf. Since
  1.8.0 the mail link is the organization's claim page and carries no id, so it is the same for
  every invitee of that organization and can be read off `app_url`; renewing re-sends it.
  (Pre-1.6.1 all three were keyed on the token; a paste of an old runbook command will 404 against
  a current instance.)

> **Log-reading reality check.** Benign `NoValidScopeOrRole` **WARN** lines in the PS logs during
> user-plane calls are **normal**, not the failure: the PS tries the admin-tier check first (fails,
> logs the warn), then falls back to the user-tier check which passes `200`. Don't chase them.

> [!NOTE]
> **Stopgap — a dedicated Platform Service MCP server should be provided.** Driving PS ops through
> ad-hoc in-container scripts + `cf ssh` is a workaround, not the target state. A first-class **PS
> MCP server** — wrapping this admin/on-behalf REST surface as typed, auditable operations (resolve
> user by email, list/renew/revoke invitations, read org members, inspect memberships/roles, …), with
> the service credential held server-side — would give diagnostics and one-off repairs a safe,
> consistent interface instead of hand-rolled scripts and container SSH. Until it exists, use the
> in-container recipe above.

---

## End-to-end order (which skill, when)

Integrating an app touches three skills **in sequence** — don't start in the middle:

1. **Deploy + register the Platform Service** (resource-server side) — on Cloud Foundry,
   `cloud-foundry-shared-docker-service` (its Phase 0.12a) is the deploy mechanism: deploy the
   PS image (**≥ 1.5.9** for ZITADEL/Keycloak nested role claims), set
   `ADMIN_ROLES`/`SERVICE_ACCOUNT_ROLES` (or the `…_SCOPES` equivalents) to match the IdP model,
   and create the IdP **project + the `platform/admin` and `platform/service-account` roles** (concrete
   recipe: [`references/idps/zitadel.md`](references/idps/zitadel.md) → *Creating the Platform Service
   project*). Upstream of everything below; on a fresh IdP org this is the "missing project."
2. **Plan the app's refactor (existing apps)** — `platform-service-integration-planning`:
   inventory everywhere the app owns or mirrors a PS-owned concept (identity, orgs/tenants,
   memberships, roles, invitations, profile) and prove the de-mirror refactor against a **local**
   PS container **before** onboarding. App-side and independent of step 1's cloud deploy; skip
   for a greenfield app that mirrors nothing. This is the proactive form of the curaibo #51 cleanup.
3. **Onboard the consuming app** — `platform-service-integration-scaffold`: provision the
   app's service identity, wire the SDK + token provider, and allow-list its `client_id` on
   the instance from step 1.
4. **Wire CF transport** — `cloud-foundry-shared-service-consumer` (invoked from the
   scaffold's Phase 4): per-space CUPS + cross-space network policy.

5. **MCP connector (only if the app exposes an MCP endpoint to external clients)** — after the
   app works end to end: [`references/mcp-connector.md`](references/mcp-connector.md) →
   *Rollout order for a stage*.

Then **review** with `platform-service-integration-review`. Per-IdP worked examples for the
concrete steps live in `references/idps/<idp>.md` (see [`references/idps/zitadel.md`](references/idps/zitadel.md)).

---

## Service-identity provisioning (automate via the IdP API)

Provisioning the Plane-B service identity is **app-team-owned** — it does not require a
platform-team ticket. Automate it against the IdP's management API. The generic shape,
independent of IdP:

1. Create a **service identity** (machine/service user or service account) dedicated to
   the app.
2. Attach a **credential**: generate a **private key** (preferred) or a client secret.
3. Grant it the role for its plane — `platform/service-account` for the runtime service
   identity, `platform/admin` for the ops-script admin identity (§ *B2*); one identity per
   plane, never both roles on one.
4. Make the token actually **carry** that role — for
   the role model this means *requesting the IdP's roles claim* so the granted role lands in
   the token (not just granting it). Ensure the token's `aud` matches the instance's
   `allowed_audiences` — required whenever the IdP emits an `aud` (ZITADEL/Keycloak always do;
   see *Resource-server configuration*); for ZITADEL the roles claim itself requires the
   project in `aud`, so this is unavoidable.
5. Record the resulting `client_id` — it must be added to the **deployed Platform Service
   instance's** `allowed_client_ids` (a deployment-config step, **not** IdP config — see
   below). This is the step most often forgotten.

### Per-IdP worked examples

Concrete instantiations of the 5-step shape live in `references/idps/<idp>.md`, one file per IdP,
so this knowledge base stays IdP-agnostic:

- **ZITADEL (current IdP)** — [`references/idps/zitadel.md`](references/idps/zitadel.md). Role-native:
  configure the PS with `admin_roles=platform/admin` (the role is surfaced in ZITADEL's nested
  `urn:zitadel:iam:org:project:{id}:roles` claim, read by PS ≥ 1.5.9). The reference covers
  the full chain: project + `platform/admin` role → service user + JSON key → role grant →
  requesting the roles claim → allow-listing the `client_id`.
- **Keycloak** (not yet adopted; also role-native → `admin_roles`) — when added, gets its own
  `references/idps/keycloak.md`. Sketch: *Service Accounts* on a confidential client, signed-JWT or
  client-credentials auth, a client/realm role mapped to `platform/admin` (surfaces in
  `realm_access.roles` / `resource_access.{client}.roles`, read by the PS nested-claim
  support), and an **audience mapper** so the token's `aud` matches the instance's
  `ALLOWED_AUDIENCES` (required — Keycloak tokens carry an `aud`).

Keep the generic 5-step shape above as the contract; per-IdP files fill in the concrete steps.

---

## Resource-server configuration (the deployed instance)

A valid token only gets in if the **deployed Platform Service instance** is configured to
accept it. This config lives wherever that instance is deployed/managed — **not** in the
consuming app's repo — so onboarding a consumer is a change *there*. The instance
validates issuer + audience + `client_id` + scope/role against its config, and the token's
claims must match it. Config is read from `PLATFORM__<SECTION>__<KEY>` env vars (double
underscore; **space-separated** lists):

| Instance config | Env var | What it gates |
| --- | --- | --- |
| issuer / discovery | `PLATFORM__OAUTH2__OPENID_URL` | `iss` must match |
| allowed client IDs | `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS` | **`client_id`/`azp` must be listed — else `InvalidClientId`** |
| allowed audiences | `PLATFORM__OAUTH2__ALLOWED_AUDIENCES` | `aud` check, **always on**: empty means "**expect a token with no `aud`**" (not "skip"). Tokens that carry an `aud` (ZITADEL/Keycloak) → **required**; Cognito (no `aud`) → leave empty. Else `InvalidAudience`. |
| admin scope/role | `PLATFORM__API__ADMIN_SCOPES` / `…__ADMIN_ROLES` | scope/role grant (default `platform/admin`) |

So onboarding an app is **two changes in two places**: (1) provision the IdP service
identity (above), and (2) add its `client_id` to the *instance's* `ALLOWED_CLIENT_IDS`.
The `client_id` is whichever the token presents — the OIDC app's for the end-user plane,
the service identity's for s2s; list both if both planes call the service.

**Where step (2) happens depends on how the instance is operated** — don't assume a fixed
location. For example, **itemis accelerator** instances are configured in their CF infra
repo, **per stage**, via CI/CD variables `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS_LIVE` /
`…_PREVIEW`, with `ADMIN_ROLES=platform/admin` (role model — ZITADEL) and
`ALLOWED_AUDIENCES` set to the ZITADEL **project id** (required — ZITADEL tokens carry that
id as `aud`). A self-hosted or differently-managed instance puts the same env vars wherever
its deployment config lives.
Find the instance's deployment config and add the `client_id` there.

### Image tags — release channels

Released images
(`registry.gitlab.com/itemis/solutions/pltf/platform-service/{platform,platform-migrator}`) are
tagged `<version>-<short-sha>-<pipeline-id>-<channel>`, where the channel records the branch the
build came from: `dev` (develop), `stage` (staging), `sand` (sandbox), `prod` (main). There is no
plain `<version>` tag, so choosing a version means choosing one specific build. Four moving tags
track the newest build per channel: `latest` (which is **prod** — there is no `latest-prod`),
`latest-dev`, `latest-stage`, `latest-sand`.

- **Deployed stages — live *and* preview — pin an immutable `-prod` tag.** Never `latest`: a
  moving tag makes the running build unreproducible and shifts under the next redeploy. The
  same tag feeds both the server and the migrator, so it must exist in **both** repositories.
- **Local Docker-Compose dev stacks use a non-prod tag** — and should pin an **immutable `-dev`
  build**, not the moving `latest-dev`. The channel is forced by two dev-only capabilities behind the
  `local-dev` Cargo feature, deliberately absent from the prod image: the `local-file` secret store,
  and `PLATFORM__MAIL__TLS=none` for a plain SMTP mail sink (§ *A local mail sink*). Selecting either
  against a prod image is an unknown-variant config error and the PS crash-loops on boot — the
  guardrail working. The *pinning* is a separate argument, and it applies to every third-party image
  in the stack (object store, OnlyOffice, …) as much as to the PS: a moving tag makes a local repro
  irreproducible across machines and across time, and it lets an upstream push break a dev stack —
  or an e2e job — on a day nobody changed anything. The version floors this knowledge base
  prescribes are only meaningful against a tag that cannot drift off them.

  A pin protects against **drift, not withdrawal**. MinIO gated its community images:
  `minio/minio` and `minio/mc` answer 401 to an anonymous pull on both Docker Hub and quay.io,
  and curaibo's *pinned* `RELEASE.…` tags fail with `no such manifest`. The pin did not help,
  because the tag no longer exists. Machines with the image cached keep working and fresh ones
  fail, so it looks like a local problem. Prefer images whose license and publisher make that
  unlikely. For S3, curaibo and secana-e2e-tests both use `rustfs/rustfs` now, with
  `amazon/aws-cli` creating the buckets. Two traps make that swap fail silently:
  `RUSTFS_CORS_ALLOWED_ORIGINS` must be set, because unlike MinIO RustFS defaults to same-origin
  only, so browser access to presigned URLs fails without any error. And the data volume needs a
  new name, because RustFS runs as uid 10001 and exits with `Permission denied` on a volume
  holding MinIO's root-owned data (curaibo MR !225, secana-e2e-tests MR !96).

Channels therefore differ in **compiled-in features**, not only in recency — which is what makes
the backend prerequisite above a channel-and-version question rather than "is it recent enough".

**Confirm the serving build from the instance, not from the pin.** `GET /about` (PS ≥ 1.10.0, no
authentication) answers the tag's parts inside the usual envelope,
`{"data":{"version","commit_short_sha","pipeline_id","channel"}}` — read `.data`, or every field
comes out `undefined` (curaibo!391's first try did);
`info.version` of `/openapi.json` carries the whole tag (with the channel from 1.9.1 on). A
`-dev` or `-sand` answer on a deployed stage means the wrong image rolled.

The same holds for a local or e2e stack: have its setup script print `/about` once the PS is
healthy, with `info.version` as the fallback on PS < 1.10.0, and never let the print fail the
setup. Otherwise an e2e log records a pass or a failure without saying which PS produced it.
The compose default only says which tag was asked for, and a `PLATFORM_TAG` in the shell or `.env`
changes it unseen. curaibo's `create-test-env.ts` prints `Platform Service under test: <version>
(commit_short_sha …, pipeline_id …, channel …)`. Print the fields under their `/about` names, so
the log line and the endpoint read the same (curaibo MR !391).

> **Two mechanical traps when pinning a local stack.**
>
> - **Keep the tag in one place: the fallback inside `image: …:${PLATFORM_TAG:-…}`.** That
>   fallback decides what runs whenever the variable is unset, the normal case for a compose file
>   read without an `--env-file`. Every other copy is a liability. A `PLATFORM_TAG=` in an e2e env
>   template is read via `--env-file` and silently overrides the fallback, so e2e can test another
>   PS than the dev stack runs. One in `.env.example` lands in `.env.local`, which Compose never
>   interpolates, so it has no effect at all and only misleads. A literal in the developer docs drifts.
>   curaibo had all five copies (two of them live) until MR !391 cut them to the two `image:` lines;
>   the env files and docs now point at the compose file, and a per-stack override goes in the shell.
> - **The migrator and the server share one tag, so they must share one `pull_policy`.** They are two
>   services pointing at the same version of the same product; one of them carrying `pull_policy:
>   always` while the other does not means a stale local image can have the schema migrated by one
>   build and served by another. Set it on both (harmless once the tag is immutable) or on neither.
>
> (From curaibo MR !122, which pinned the PS, MinIO and OnlyOffice images and closed the
> `pull_policy` asymmetry, and MR !391, which reduced the PS tag to one place.)

### Rule of thumb: code vs. CI/CD variable (which config goes where)

When deciding whether a Platform-Service setting belongs in the instance's **deploy code**
(e.g. the CF-infra `.gitlab-ci.yml`) or in a **CI/CD variable**:

- **Decided once, at PS-deployment time** (`cloud-foundry-shared-docker-service`) → **code**,
  *except secrets*. These are instance-level constants that don't change when onboarding apps:
  `OPENID_URL`/issuer, `ALLOWED_AUDIENCES` (the PS's own project id — one per instance, not
  app-specific), `ADMIN_ROLES`/`ADMIN_SCOPES`, the `API__*` flags. Secrets (service-account
  passwords, the e2e key, etc.) always go in **Protected/Masked CI/CD variables**, never code.
- **Decided later, at app-onboarding time** (`platform-service-integration-scaffold`) →
  **CI/CD variable**, per stage. The app-specific value is the consuming app's `client_id`,
  added to `ALLOWED_CLIENT_IDS` — so onboarding an app needs *no code edit*, just setting the
  per-stage var (e.g. accelerator's `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS_{LIVE,PREVIEW}`).

Net: onboarding a new consumer app should be a **CI/CD-variable change only**. If onboarding
forces a code edit in the instance repo, something app-specific leaked into code — move it to
a variable. (`ALLOWED_AUDIENCES` staying in code is correct: it's instance-level, not
app-specific.)

**Single value vs. per-stage — match the artifact's scope, not the deploy's.** When one IdP
**instance/org serves all stages** (e.g. one ZITADEL instance + `itemis` org for live *and*
preview — the common accelerator setup), IdP artifacts at org/instance/project scope are
**shared across stages → one value, not `_LIVE`/`_PREVIEW`**:

- the **audience / project id** (e.g. the consuming app's `OIDC_PLATFORM_AUDIENCE`) — one PS project id;
- the **service and admin identities** — ZITADEL **service users are org-wide**, so there's
  one `svc-{app}-service` and one `svc-{app}-admin` for all stages. Their **keys are the
  exception: one JSON key per stage and identity**, so a stage's key can be revoked or rotated
  without touching the other. Each goes into a *Protected* CI/CD variable of the same name per
  stage, scoped to the environment of the jobs that use it, never hardcoded. Store it
  base64-encoded as `*_KEY_B64` (Protected + Masked) and decode it where it is used (the deploy
  script for the service key, the preconfiguration job for the admin key) — raw JSON cannot
  be masked (`references/idps/zitadel.md` § *Provision the service identity*).

Only genuinely per-stage things stay suffixed: each stage's own **app `client_id`** (different
OIDC client per stage), stage URLs, stage service-account credentials. Don't reflexively
duplicate an org-wide value `_LIVE`/`_PREVIEW` — it's misleading noise and drifts.

---

## Known pitfalls

| Symptom | Cause | Fix |
| --- | --- | --- |
| `401`/`403` from Platform Service with a valid-looking token | `client_id`/`azp` not in the deployed instance's `allowed_client_ids` (most common — `InvalidClientId`), wrong issuer, or an `aud` mismatch | Add the `client_id` to the **instance's** `ALLOWED_CLIENT_IDS` (per stage where staged); match `aud` (see next row) |
| `403` `InvalidAudience` with a token that *does* carry an `aud` (ZITADEL/Keycloak) | `allowed_audiences` is **empty**, which the PS reads as "expect a token with **no** `aud`" — it does not mean "skip" | Set `ALLOWED_AUDIENCES` to the audience the token carries (ZITADEL: the project id, via the consumer's `…:project:id:{id}:aud` scope) |
| ZITADEL admin token has **no roles claim** at all | Wrong roles scope, or project not in `aud` | Request **both** `…:project:id:{id}:aud` **and** `urn:zitadel:iam:org:projects:roles` (plural; there is no `:id:{id}:roles` scope) — see `references/idps/zitadel.md` |
| `403` / `Invalid token` with a base64 decode error (e.g. `Base64(InvalidByte(…, 46))`) | The IdP app issues an **opaque (Bearer)** access token; the PS does stateless **JWKS** validation and needs a **JWT** | ZITADEL: app **Token Settings → Auth Token Type → JWT** (service users: `accessTokenType: ACCESS_TOKEN_TYPE_JWT`), then re-login |
| ZITADEL **end-user** call `403 NoValidScopeOrRole` (empty `token_scopes` **and** `token_roles`), **and/or** every ZITADEL user ends up **anonymous** | ZITADEL access tokens carry **no `scope` claim** — which a Cognito-shaped PS keys on in **two** places: the user-plane authz gate (`user_scopes` default `openid` never matches → 403) **and** the userInfo-enrichment precheck (no visible `openid` → PS skips userInfo → anonymous user) | PS-side, IdP-aware: when `aud` **is** enforced, accept a valid token on the user plane **without** a scope/role; attempt userInfo whenever an endpoint is configured (the `openid` scope *was* authorized, ZITADEL just doesn't serialize it). The only way to *inject* a `scope` is a discouraged Complement-Token Action — see `references/idps/zitadel.md` |
| Service identity `403 NoValidScopeOrRole` with `token_scopes` holding **only** the service-account scope, on a **Cognito** (no-`aud`) instance | Where no audience is enforced the PS *also* runs the user-plane scope/role gate, and `service_account_scopes` **classifies without admitting** — so the very claim that marks the caller a machine is the only claim it carries, and that claim is not in `user_scopes`. Cognito's `client_credentials` grant cannot mint `openid` (it issues resource-server scopes only), so the identity has no second claim to offer | Fixed in PS 1.7.1, where a classifying claim admits on its own. Below 1.7.1 the only workaround is to list the same string under **both** `user_scopes` and `service_account_scopes`. Audience-enforcing instances (ZITADEL, Keycloak) never run this gate and are unaffected |
| Service identity gets `403` `Unknown user with subject id …` on its **first ever** call | The instance has `create_users_by_userinfo = false`; service-account records are created behind that gate even though their creation never uses userInfo | Set it `true` on the instance. Bites only the first authentication, so it reads like a bad token ([platform-service#206](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/206)) |
| Service identity is classified `human`, and/or turns up as a member of an organization nobody added it to | It authenticated **before** `service_account_roles` was configured, so the PS created it as a human — including **domain auto-join** if its e-mail domain matched an org | Configure the instance first, then let the identity authenticate. The `kind` heals on next auth (one-way); the auto-joined membership does **not** — remove it by hand |
| Least-privilege model configured, but the identity still has instance-wide reach | Its IdP grant carries **both** `platform/admin` and `platform/service-account`, so the token stays on the admin plane and its org memberships are inert | One role per identity, two identities. If you reused an env-var name for a demoted identity, add a guard that refuses a minted token carrying the admin role |
| Capability checks deny for every non-privileged role, in every tenant, with no error anywhere | The permission catalog was never registered at the PS — a fail-closed authority denies on *"FQN unknown"* exactly as on *"not granted"* | Wire the preconfiguration into a deploy step. Verify by reading `/preconfiguration/organization-permissions` and looking for your namespace, not by re-running the script |
| Purchases fail after a deploy with `404 NO_SUCH_PLAN` on `createSubscription`; the billing webhook keeps being redelivered, the customer stays on the trial | The code that uses the new plan was deployed, the preconfiguration that adds it was a manual step nobody ran on that stage | Run the sync in CI and make the stage's deploy wait for it (§ *Preconfiguration is a deploy step*); to recover, run it once and redeliver the provider's event |
| The preconfiguration script reports success but registers nothing | A mock-mode early return that exits `0` — the mock flag usually arrives unnoticed from a dev env file the npm script loads | Gate the skip on an explicit flag only the dev chain passes; without it, make mock mode a loud error |
| An outage in the PS authorization path stays invisible for months | The most privileged role short-circuits locally and never exercises the PS check, so the one person who would notice never hits the failing path | Express "non-reducible" as a **role binding at the PS**, not an `if` ahead of the call |
| An organization has more members holding seats than it subscribed to | The PS does not compare the assigned seats with `num_seats` when a seat is added | Enforce the seat limit before `updateSeatAssignment` (§ *What the PS enforces*) |
| Members keep features after the subscription expired, or without a seat | The stage runs a PS below 1.10.0 (without platform-service#281 / #283), and the app has no bridge — or the check runs on a service identity, which gets the organization-level answer | Upgrade the stage to PS ≥ 1.10.0, or add the bridge (`PS_ENFORCES_FEATURE_ACCESS = false` in the feature access module) until it upgrades; ask on the member's own token (§ *Checking feature access at runtime*) |
| An owner cancelled, and the members lost access at once | The app's check filters on `active`, which is the renewal flag | Drop the `active` filter: access ends at `expiration_date` (§ *What the PS enforces*) |
| An organization can never buy again; checkout and portal fail with "payment provider unreachable" | The backend reuses a Stripe customer deleted in the dashboard; Stripe answers `400 resource_missing` | Check `GET /v1/customers/<id>` for `deleted: true`, drop that customer and retry without one; never fall back to an older customer (`references/billing-providers/stripe.md`) |
| Every Stripe checkout fails with a bare `400` after enabling consent | `consent_collection[terms_of_service]` needs the account-wide *Terms of service* URL in the Stripe dashboard | Set it in *Settings → Public details*, in test and live mode (`references/billing-providers/stripe.md`) |
| A bought subscription never expires in the PS | The sync reads `current_period_end` from the Stripe subscription, which moved to the subscription items in API `2025-03-31.basil`, and writes no end | Read the period from `items.data[]`, pin `Stripe-Version` (`references/billing-providers/stripe.md`) |
| Every billing event of an organization fails with "unknown organization or plan" | The service identity is not registered as namespace owner; its read answers `404 NO_SUCH_ORGANIZATION`, its write `403 NAMESPACE_PERMISSION_DENIED` | Register it in the preconfiguration step; report both codes as "identity not registered" (`references/billing-providers/index.md`) |
| An owner cancelled, and the customer was still charged | The renewal switch never reached the billing provider; the PS notifies nobody | Push the switch to the provider from the backend and reconcile against `getSubscriptions` (§ *Switching renewal is owner work*) |
| Every member of a subscribed organization can use a seat-based feature | The stage runs a PS below 1.10.0, where `getAvailableFeature*` is per organization and ignores seats; or, from 1.10.0, the check runs on a service identity or admin token, which gets the organization-level answer | From PS 1.10.0, call `getAvailableFeature*` on the member's own token. Below it, compose a per-member check: valid subscriptions → `getSeatAssignment` → the plans' `featureFqns` |
| Every organization creation fails with `400 CREATOR_ROLE_GRANTS_NO_OWNERSHIP` after a PS upgrade | PS ≥ 1.10.0 requires the creator's `role_fqn` to hold `pltf:organizations:delete`, and the app's admin role lacks it | Add `pltf:organizations:delete` to the role in the preconfiguration, before the PS moves (§ *Put the creator on your role at creation*) |
| Removing a member or changing a role fails with `409 MEMBER_IS_LAST_OWNER` | PS ≥ 1.10.0 refuses to leave an organization without an owner: an active human member whose role holds `pltf:organizations:delete` | Expected answer: offer making another member an owner first, or deleting the organization |
| An owner's renewal switch fails with `403 SUBSCRIPTION_FIELD_NOT_WRITABLE` | The request carries `numSeats` or `expirationDate`, possibly as `null` from a client that serializes unset fields | Send `{ active }` alone (§ *Switching renewal is owner work*) |
| The subscription sync answers `404 NO_SUBSCRIPTION_FOR_PLAN` for a subscription that exists | The namespace owner named an organization it is not a member of by slug, or the plan is outside its namespace; outside its memberships it sees only its own plans' subscriptions, by organization id | Address organizations by id, stored on the billing record; check `getNamespaceOwners` for the namespace |
| All seats of an organization vanish after a renewal or seat-count change | The change was made as `removeSubscription` + `createSubscription`, and the remove cascade-deletes the seats | Use `updateSubscription` (PS ≥ 1.8.0), which keeps them; on an older PS, snapshot `getSeatAssignments`, recreate, re-apply, all in one idempotent sync that fails loudly |
| Every organization on a plan lost a feature at once, and no one changed a subscription | `updatePreconfiguredPlan` replaces the plan's whole feature set for every subscriber | Treat feature removal as a breaking change; have the preconfiguration script print its diff |
| Subscriptions and seats gone after a cleanup of plan definitions | `deletePreconfiguredPlan` cascades to every subscription to the plan | The preconfiguration script never deletes plans; retire one by hand after moving its subscribers |
| The plan/feature deploy step fails with `409 ALREADY_EXISTS` on every run after one partial failure | An imperative create-only migration chain; the write that succeeded is repeated, and the version marker was never written | A declarative sync: `POST`, and on `409` `PATCH` (create-web-backend `platform-migrations` is the anti-pattern) |
| A feature or plan FQN with a typo'd namespace (`anaylze:…`) is stuck on the instance | FQNs are immutable, and the PS checks only syntax | Validate the namespace in the preconfiguration script before writing (§ *Naming plan and feature FQNs*) |
| A former member still shows up as holding a seat | Removing a membership does not release that member's seats | Remove the seats in every subscription before removing the membership |
| Your app's users see a service account in the team list / member count | The service identity is a member of every tenant org and the PS returns it like any member | Filter machine principals at the single facade — on `kind` (1.6.2) **and** the role FQN, since `kind` is absent on records the PS has not classified yet. Planned: the PS leaves `internal` identities out itself (platform-service#306); then drop the filter |
| Admin credential reachable in browser dev tools | Plane-B secret leaked into the client bundle (e.g. `NEXT_PUBLIC_` prefix, imported into a client component) | Keep s2s code `import 'server-only'`; never prefix `NEXT_PUBLIC_`; audit the client bundle |
| Works locally, `403` in CF | Used `public_url` (or hardcoded URL) instead of internal `credentials.url`, or missing network policy | Read `Configuration.basePath` from `VCAP_SERVICES.credentials.url`; run `cloud-foundry-shared-service-consumer` |
| Every call attributed to "the API key", no audit trail | Shared anonymous `x-api-key` still in use | Migrate to a per-app service identity (bearer) |
| `on-behalf-of` lets a user impersonate others | App exposes/derives the header from untrusted input | Derive it only from the authenticated server-side session |
| `GET /users/current` answers `403 FORBIDDEN` for a freshly minted `platform/admin` token | Admin-plane tokens are not served on the user plane's "who am I" | Use the admin identity only for admin-plane calls (preconfiguration); probe or "authenticate once" with the service identity |
| `npm i @itemis-solutions/platform-client-sdk` 404 | Nexus registry/login not configured | `npm config set registry https://artifacts.itemis.cloud/repository/npm-private` + `npm login` |
| An SDK/PS floor was bumped in `package.json`, but the old (silent-failure) behavior persists — and **only in one process**, e.g. the worker while the web app is fixed | That container's `node_modules` comes from its **image**: compose masks the bind-mounted `/app/node_modules` with an anonymous volume, so a dependency bump needs an image rebuild. Source edits still hot-reload, hiding the skew — and if that process has its own PS/secret code path, the skew reads as a bug in *that* code | `docker compose up -d --force-recreate --build` (add `-V` if anonymous volumes are carried over); verify per container with `npm ls @itemis-solutions/platform-client-sdk`. See *Pinning a version floor is not the same as running it* (curaibo MR !85) |
| Re-inviting an address fails `409`, and the app's own roster lists no pending invitation for it | A revoke whose PS-side deletion never completed: the PS still holds the pending invitation while the local row reads "revoked" | Resolve the leftover from the **PS member list** by email (`type === INVITATION`, match `identifier`, case-insensitively), revoke it, retry the create **once**. Do **not** look it up by the stored `member_id` — that is the state that drifted (curaibo #123 / MR !124) |
| Opaque 500 / crashed SSR render on a tenant-scoped write, reproducible only after an environment reset | The session's cached `tenant_id` points at a row that no longer exists; a UUID **format** guard passes it, and the ORM's `update` throws `P2025` deep inside the handler | Verify existence once at the trust boundary (a PK lookup in the tenant middleware), and make "no row" a branch (`updateMany` → `count === 0`). Cover **server actions and SSR renders** too — no middleware runs there. One predicate, one error code (curaibo #140 / MR !122) |
| The recovery redirect for a broken session dies on a raw ZITADEL error page, `Errors.WebKey.NotFound` | The app sent it through RP-initiated `end_session`; after an environment reset the `id_token`'s signing WebKey is gone, so ZITADEL rejects the `id_token_hint` | Recovery from a session the app knows is broken is **local-only**: clear the cookies, redirect to sign-in, no `end_session`. Keep RP-initiated logout for the *user-initiated* logout (§ *Two sign-out paths*) |
| The logout "works" — right redirect, cookie gone — but the user is silently signed in again on the next page load | Stateless-JWT **cookie resurrection**: an in-flight `/api/auth/session` re-encodes the still-valid token and re-sets the cookie the logout just deleted. An `iat`-based logout marker cannot catch it, because the re-encode carries a fresh `iat` | Add one server-side revocation point: logout writes the session id to a denylist, the `jwt` callback returns `null` for a listed id. Keep the marker as backup (§ *Deleting the cookie is not revoking the session*) |
| A session denylist passes every unit test and still never blocks a resurrected session | It is keyed on **`jti`** — `@auth/core`'s `encode()` calls `.setJti(crypto.randomUUID())` on *every* encode, so the id the `jwt` callback minted never reaches the cookie and rotates on every re-encode | Key it on a **non-reserved** claim (`sid`), which is passed through verbatim — and test the handle through a real `encode`/`decode` round trip, not a hand-built token literal (curaibo #153 / MR !135) |
| Invited user sees confusing hosted-login errors — wrong password shows *"Sitzung … konnte nicht erstellt werden"*, or *Register* with an existing email dead-ends | ZITADEL **Login V2** i18n fallbacks (`password.errors.couldNotCreateSessionForUser`, `register.errors.couldNotCreateUser`); the legacy `text/login` Custom Login Texts don't apply to Login V2 | Override the keys via the **Settings v2 Hosted Login Translation API** (`zitadel_set_hosted_login_translation`, org-level) — **not** `text/login`, and don't downgrade to Login V1. See the `zitadel-knowledge` skill's `references/login-texts.md` |
| An invitee got the PS invitation but never the ZITADEL verification code; the relay log says **Delivered** (`250 Queued …`) for both | "Delivered" = the recipient's MX accepted it. Its filter then quarantined ZITADEL's **default** *Verify Email* text (HTML-only, generic English subject, "A new email has been added", button to `*.zitadel.cloud`). Same relay, sender and DKIM as the invitation, so authentication is not the cause | Recipient's IT releases it from quarantine (or the user types the code from the relay's message copy); then override the `verifyemail` texts per org — code in the subject, neutral two-path wording, both languages (`zitadel_set_message_text`). If it persists, the button pointing to another domain than the sender is the remaining signal — a custom domain on the sender's domain aligns them. See the `zitadel-knowledge` skill's `references/message-texts.md` and *Traps that cut across the API* |

---

## References

- Platform Service source: `config/oauth2.rs` (resource-server config),
  `router/utils/extractors/admin_access_token.rs` (bearer validation),
  `router/utils/extractors/api_key.rs` (deprecated path), `router/subscriptions.rs` +
  `router/seat_assignments.rs` + `business_logic/model/seat_assignment.rs` (subscriptions)
- [`references/plans-and-subscriptions.md`](references/plans-and-subscriptions.md) — subscription
  endpoints, SDK methods, permissions, error codes, cascade matrix
- [`references/billing-providers/index.md`](references/billing-providers/index.md) — the billing
  provider's side of the subscription sync; one file per provider ([`stripe.md`](references/billing-providers/stripe.md))
- [`references/mcp-connector.md`](references/mcp-connector.md) — an app's MCP endpoint behind
  authsome-mcp-proxy: settled decisions, IdP application, proxy configuration, rollout, symptoms
- create-web-backend `platform-migrations/` and `PlatformPlanAdapter.kt` — the subscription
  anti-patterns cited in § *Subscriptions*
- secure-platform-migrator `migrations/analyze.setup.yaml` — declarative feature/plan definitions (§ *Preconfiguring plans and features*)
- [Platform-Service wiki: Administrative and service-to-service access](https://gitlab.com/itemis/solutions/pltf/platform-service/-/wikis/Administrative-and-service-to-service-access#obtaining-a-service-to-service-access-token)
- [ZITADEL: Applications Overview](https://zitadel.com/docs/guides/manage/console/applications-overview)
- `cloud-foundry-shared-service-consumer` skill — CUPS + network policy for the transport
- Per-app ADR template: instantiated by `platform-service-integration-scaffold`
  (`adr-NNN-platform-service-auth-<idp>`); curaibo's instance is
  `docs/architecture/adr-002-platform-service-auth-zitadel.md`
