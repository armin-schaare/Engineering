---
name: "platform-service-integration-planning"
description: >-
  Produce a pre-integration refactor plan that gets an app's architecture and database
  schema ready to adopt the itemis Platform Service, before any scaffolding or cloud
  provisioning. Inventories every place the app owns or mirrors a PS-owned concept
  (users, organizations, memberships, roles, invitations, profiles) and plans the
  refactor: local rows keyed by PS ids, the internal tenant id split from the PS
  organization id, roles as PS-registered FQNs, authorization on PS permissions instead
  of an in-app stack, and plan and seat state on PS subscriptions. Mandates a
  Docker-Compose'd PS test loop so RLS and session aftershocks surface on a laptop, not
  on preview, and emits the decision ADRs the scaffold step reuses. Use before
  platform-service-integration-scaffold when adopting the Platform Service into an
  existing app.
metadata:
  requires: >-
    platform-service-integration-knowledge
  suggests: >-
    sovereign-deploy:cloud-foundry-postgres-database
---

# Platform Service Integration Planning

## Setup

Start by reading the shared knowledge base — it is the **rubric** for every decision this
skill makes:

```text
read: skills/platform-service-integration-knowledge/SKILL.md
```

State ownership (PS owns identity/orgs/memberships/roles), the composite-key model, the
`tenant_id` vs `organization_id` distinction, the display-identity RGPD rule, the session-
robustness edges, and the resource-server contract are all defined there. This skill does
**not** restate those rules — it **operationalizes** them: it turns "don't mirror PS-owned
state" into a concrete inventory of *this* app's mirror surface and a tested refactor plan.
When a phase needs a rule, cite the knowledge base section rather than re-deriving it.

### Where this fits

Integrating an existing app into PS is a four-step sequence — this skill is the **second
step**, and it runs **weeks earlier** than the rest:

```text
knowledge  →  PLANNING (this skill)  →  scaffold  →  review
```

Knowledge → scaffold → review wire the SDK, planes, and CF transport, then check them — but
none of them gets the app's **architecture and schema ready** first. Skip
this step and you pay for it *reactively*: **curaibo #51** was a full day of aftershock cleanup
(RLS footguns, `tenant_id` vs `organization_id` confusion, `role_fqn` mismatches, auth-flow
bugs) after PS-owned identity had already been mirrored and had to be *de-mirrored* live. This
skill does the #51 refactor **proactively** — greenfield-cheap, on a feature branch, proven
against a local PS container — so the aftershocks never reach preview.

This is a **planning** skill: its deliverable is a reviewable **plan artifact** plus a **green
local test loop**, not merged integration code — and it emits the **decision ADRs** (auth always;
secret-management / RBAC / subscriptions where the app adopts them; Phase 5). The plan is **not a throwaway** — it
lands in the repo (`docs/architecture/…`) alongside those ADRs, which the scaffold step reuses
rather than re-emits; Phase 6 offers three dispositions for making it team-visible (draft MR +
tracking issue by default). Hand the plan to
`platform-service-integration-scaffold` only once the loop is green.

---

## Input

Accept one of:

- An **app repo path** — the target app to get PS-ready (the common case).
- An **MR/PR or feature branch** already starting the integration — plan the remaining refactor.
- A **schema + architecture description** when the code isn't reachable — plan from that.

Confirm before analyzing:

- [ ] **App name** and stack (framework, ORM/migration tool, DB). SDK/auth mechanics assume
  TypeScript/Next.js + Postgres; adapt for others.
- [ ] **The app's multi-tenancy model** — does it run **row-level security (RLS)**, a
  tenant column, or separate schemas/DBs? This decides whether a local user row is even
  legitimate (knowledge base § *State ownership*: the one valid reason is an app-internal
  RLS/FK key).
- [ ] **IdP** (ZITADEL today). The local loop runs the **same** IdP — a full local ZITADEL
  (Curaibo's `docker/` stack, extracted into the template) — so the auth shapes it proves are
  the ones production uses, not a stand-in's.
- [ ] **Scope** — plan the whole integration, or a bounded slice (just identity, just roles)?

If the scope is ambiguous, ask before inventorying.

---

## Phases

### Phase 1 — Inventory the mirror surface

Analyze the app's architecture **and DB schema** and produce an inventory of **every place it
owns or mirrors a PS-owned concept**. That inventory *is* the refactor surface — everything
downstream operates on it.

Walk the schema and the code for each PS-owned concept (knowledge base § *State ownership*):

| PS-owned concept | What to hunt for in the app | Verdict it drives |
| --- | --- | --- |
| **Users / identity** | a `users` table with a surrogate PK; a stored `subject_id`/`sub` column | Drop the surrogate; key on the PS user UUID |
| **Profile** (email, name, picture) | `email` / `name` / `display_name` / `avatar` columns; any "profile" table | Drop — source live from PS; never mirror |
| **Orgs / tenants** | a `tenants`/`organizations` table; a `tenant_id` **and/or** an `organization_id` | Split internal `tenant_id` from PS `organization_id` (see Phase 2) |
| **Memberships** | a `memberships`/`org_users` join table; owner/admin flags | Source from PS (`getMembersOfOrganization`) |
| **Roles** | a `role` column, a roles enum, `x:`-prefixed custom roles | Model as bare PS `role_fqn`; cache from PS once per login |
| **Permissions / authorization** | a permission **catalog** constant, a **role→permission** table, local `hasPermission`/`can*` checks, an app-side `own/assigned/all` record-visibility filter | Build on the PS RBAC engine — org/resource permissions + roles via `/preconfiguration/*`, enforced by the **check endpoints**; per-record ACLs as PS **resources**. Keep local **only** a thin per-tenant override (see Phase 2) |
| **Invitations** | an `invitations` table, invite tokens, pending-invite rows | Use PS invitations (`createInvitation`); invites are members of type `INVITATION`. If a local row survives (audit, app-specific fields), its **only** PS handle is the `member_id` — name the column `platform_member_id`. The acceptance token is not obtainable, so a column meant to hold "the invitation id" is a mis-modeling that will silently never join. Budget for the reconcile: keeping a local row means owning **two records that drift**, so every recovery path must re-resolve from PS by email rather than by the stored handle, and fix the local row *and* any optimistic UI cache (knowledge base § *Invitations*) |
| **Plans / subscriptions** | a `plan`/`tier`/`subscription_status` column on the tenant; a hard-coded plan→feature table or `isPremium` checks; seat counts or per-user access flags in the app DB; billing state (Stripe ids, period end) mirrored where the app decides access | Features and plans become PS definitions (preconfigured at deploy time, FQNs per the naming conventions), each organization's plan becomes a PS **subscription** carrying its seats, period and renewal (synced from the billing provider by a provisioning process on the app's service identity; owners only switch renewal), per-user access becomes **seat assignments**; feature access is asked from the PS. Keep locally only the billing system's own ids (the customer ↔ `organization_id` link). Budget for the bridges and gaps (knowledge base § *What the PS enforces*) |
| **Email/name display** | UI that renders a member's **email** to identify them | Replace with name + `@handle` (RGPD) |

For each hit, record: the table/column or code site (`file:line`), **who reads it as source of
truth**, and **every FK that points at it** (these become composite-key rewrites). Flag the
highest-risk items: anything the app makes an **authz decision** on from a local mirror (role,
membership) is the worst offender — stale data deciding access.

**Output of this phase:** the *Mirror Surface Inventory* table in the plan artifact (below).
An honest empty inventory ("this app is greenfield and owns none of these") is a valid, valuable
result — it means the plan is mostly Phase 3 (prove it) + Phase 4 (design out the footguns).

### Phase 2 — Draft the pre-integration refactor plan

Turn the inventory into a concrete refactor — the #51 approach, done proactively. For each PS-
owned concept the app currently owns/mirrors, specify the target state. The rules (all from the
knowledge base — cite, don't restate):

- **Key local rows by PS ids — no surrogate identity mirror.** Where an RLS/FK key is genuinely
  needed, use the **PS user UUID directly** as a **composite `(tenant_id, ps_user_id)`** primary
  key. No local surrogate id, no `subject_id` column, no translation layer. Rewrite every user FK
  to composite `(tenant_id, …) → app_users(tenant_id, user_id)`. Map the IdP `sub` → PS UUID once
  at login via `getCurrentUser` (never store the `sub`).
- **Drop mirrored identity columns.** Remove `email` / `name` / `display_name` / `avatar` /
  `role` from local tables — even framed as a "cache". A local role/profile cache forces the
  defensive "don't clobber on a transient error" guards that exist *only* because of the mirror.
- **Split internal `tenant_id` from PS `organization_id` from day one.** They are **not the same
  key** and conflating them is a #51 footgun. The app's internal tenant partition key is
  `tenant_id` (drives RLS, FKs); the PS org identifier is `organization_id` and lives beside it.
  Model both explicitly; map between them at the PS boundary, never assume equality.
- **Model roles as PS `role_fqn`** — either the built-ins (`owner` / `maintainer` / `member`)
  or roles the app registers and owns at the PS (`<app>:*`; Phase 4 decides which). Never a role
  FQN registered nowhere. Resolve `app_role` from
  PS **once per login**, cache in the token; per-request RBAC reads the cache (zero PS calls).
  **Renaming existing role values to the PS FQNs is a data migration, not a rename** — plan it as
  one. Legacy values persist in ordinary columns (per-tenant permission overrides, pending
  invitations), and those tables are usually **tenant-scoped and RLS-protected**. On a table with
  `FORCE ROW LEVEL SECURITY` the backfill silently updates **0 rows** — the policy applies to the
  migrator too, and `app.current_tenant_id` is unset during a migration — while any `CHECK`
  constraint enumerating the old values must be dropped *before* the backfill and re-added after.
  Both failures are **invisible on an empty database**, so CI passes and preview breaks. See
  `cloud-foundry-postgres-database` § *Known Gotchas* for the `NO FORCE` / `FORCE` bracket.
  (Curaibo #128: exactly this migration, `verwalter`/`sachbearbeiter` → `maintainer`/`member`.)
- **Don't reinvent PS's authorization engine.** Beyond the coarse role, if the app needs
  fine-grained authz, model it **on PS** (knowledge base § *Authorization model*): register
  capabilities as **org/resource-permission FQNs** via `/preconfiguration/*`, bundle them into
  **roles**, and enforce via the PS **check endpoints** — do **not** ship an in-app permission
  *catalog* + *role→permission table* + *local checks*. Model per-record access (a case, a document)
  as PS **resources** with resource memberships ("assigned" = a membership), not an app-side
  `own/assigned/all` filter — and plan for the **lifecycle** that implies (create/delete the PS
  resource with the entity, sync membership on (re)assignment, preconfigure resource-permissions/-roles;
  knowledge base § *Authorization model* → the resource-lifecycle note). The **only** authorization
  state that legitimately stays local is a
  **per-tenant, customer-admin-configurable** role→permission override — because PS org-roles are
  **global to the instance today** — and even that must be **thin and keyed on PS-registered FQNs**,
  not a private catalog. [platform-service#93](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/93)
  (per-org custom roles) will absorb it. (curaibo #21 / MR !47 built the parallel stack; #66 / MR !50 /
  ADR-005 is the de-duplication.)
- **Move plan state onto PS subscriptions — and plan the gaps the PS leaves** (knowledge base
  § *Subscriptions*).
  - **Mapping.** The app's plans and features become namespaced PS definitions, preconfigured at
    deploy time; name them per § *Naming plan and feature FQNs*, since FQNs cannot be renamed.
    Each organization's plan becomes a subscription, and per-user access becomes seat
    assignments. Drop the local plan column and any plan→feature table, and read both from PS.
  - **Features are not permissions.** Don't encode a plan as a role or a permission.
  - **Target, bridges and gaps** (knowledge base § *What the PS enforces*). The PS answers feature
    access per member, honoring subscription expiry and seats (platform-service#281, #283), and
    lets owners switch renewal (#282); all three ship with PS 1.10.0, so
    each needs a bridge only on a stage still below that release. Independently of those, the PS
    does not check `num_seats` on assignment, accepts seats for non-members and keeps a leaving
    member's seats. An existing subscription keeps its seats only when changed with
    `updateSubscription` (PS ≥ 1.8.0); below 1.8.0 a change is delete + recreate, which cascades
    the seats away. The target design therefore needs:
    - one app module that holds the bridges and fills the remaining gaps;
    - a **subscription provisioning process** fed by the billing provider's webhook, on the app's
      B2-service identity, registered as owner of the app's plan namespace (platform-service#284,
      PS ≥ 1.10.0; never by granting it the `service` role) — below 1.10.0, a separate process
      holding the B2-admin credential. It addresses organizations by id, which the billing record
      stores at checkout. With no billing provider yet, plan a billing stub modeled on the real
      one rather than letting owners book directly (knowledge base § *Creating and changing subscriptions*).
      The provider side — refetch or apply events, the state mapping, checkout, the open webhook —
      follows the knowledge base's `references/billing-providers/` (`stripe.md` for Stripe);
    - a **billing sync** for the owner's renewal switch, since the PS notifies nobody (push from
      the backend, or a reconciler in the style of platform-crm-sync-service);
    - on any stage below PS 1.8.0, a seat snapshot-and-reapply around every subscription change.
  - **Existing data is a migration.** Planned per organization: create the subscription, assign
    seats from the old per-user flags, verify, and only then drop the columns.
- **Display name + `@handle`, never email** (RGPD): `name ?? '@'+MemberResponse.identifier` +
  `role_fqn`; honor `email_public`/`name_public`; default avatars to the PS `picture`.
- **Source identity live from PS** — `getCurrentUser`, `getMembersOfOrganization`,
  `getOrganizationMember` → `role_fqn`. Accept the consequence (can't DB-sort by a PS-held name;
  sort the page after resolving) rather than reintroducing a mirror.

Produce, per concept: **current → target**, the **migration** (columns dropped, keys rewritten,
FKs re-pointed), and the **code sites** that switch from reading the mirror to calling PS.

### Phase 3 — Stand up a local PS and prove the refactor (the core de-risker)

**Before any scaffold or CF provisioning**, stand up a real PS locally and run the refactor +
integration against it on a feature branch. This is the whole point of the skill: the #51
aftershocks (RLS misfires, dead-session inconsistency, `403`s, tenant/org confusion) surface on
a **laptop**, not on preview.

> [!IMPORTANT]
> **The local loop only earns that claim if it is RLS-faithful.** A default local Postgres
> defeats the two conditions this class of bug needs to be visible. Connect as a
> **non-superuser role that owns the tables** — a superuser or `BYPASSRLS` role bypasses RLS
> outright, including `FORCE ROW LEVEL SECURITY`, so every policy misfire silently passes. And
> **seed rows before running the migration chain** — RLS `USING` clauses are evaluated per
> scanned row, and data backfills have nothing to touch, so an empty database hides both the
> placeholder-GUC cast footgun and silently-skipped backfills. Run migrations
> **statement-by-statement**, not under one wrapping transaction, so a partial failure leaves
> the same half-applied state it would on deploy. Without all three, the loop reproduces the
> happy path only and hands the aftershocks straight to preview — which is the outcome this
> phase exists to prevent.

1. **Bring up the stack** from [`templates/docker-compose.platform-service.yml`](templates/docker-compose.platform-service.yml).
   It assembles Postgres + the PS server + migrator images (GitLab registry) + a full local
   **ZITADEL** IdP (the same IdP as the cloud), TLS-terminated at `zitadel.localtest.me:8080`
   with a one-shot seed that creates the projects, both platform roles (`platform/admin` and
   `platform/service-account`), the PKCE app client, a plain human dev user (Owner via the real
   createOrganization flow — founder-allowlisted, **not** granted `platform/admin`), and **two
   separate machine identities**. The compose file's supporting files ship **with this skill** — copy them into your
   repo (adapt `myapp` → your app):
   [`templates/docker/zitadel/seed.sh`](templates/docker/zitadel/seed.sh),
   [`templates/docker/platform/platform-service.example.toml`](templates/docker/platform/platform-service.example.toml),
   [`templates/scripts/zitadel-gen-cert.sh`](templates/scripts/zitadel-gen-cert.sh), and
   [`templates/docker/zitadel/traefik-dynamic.yml`](templates/docker/zitadel/traefik-dynamic.yml).

   > [!IMPORTANT]
   > **Copy shell templates as LF, not with a plain copy.** They run on Linux (CF build
   > containers, CI runners), and a Windows checkout whose *worktree* drifted to CRLF
   > produces a script bash cannot parse — the shebang resolves to `…/env bash\r` and every
   > block fails with `syntax error near unexpected token $'do\r'`. `git status` will not warn
   > you: `.gitattributes` keeps the *index* LF, so only the working copy is wrong. Strip CR
   > on the way in, which is a no-op when the source is already correct:
   >
   > ```sh
   > tr -d '\r' < <skill-dir>/templates/<name>.sh > scripts/<name>.sh
   > ```

   The seed keeps a human `platform/admin` grant commented out as a **last-resort emergency escape
   hatch** only — the default seeds an Owner via `createOrganization`.

   > [!IMPORTANT]
   > **Two machine identities, not one** (PS >= 1.6.2). `platform-svc` carries
   > `platform/service-account` and is what the app and worker use; the role CLASSIFIES it as a
   > machine and authorizes **nothing**, so its whole authority is the per-organization role each
   > tenant grants it (typically `service`: read-only, secret read). `platform-admin-svc` carries
   > `platform/admin` and belongs to out-of-band ops scripts only.
   >
   > **"Not in the app environment" is a rule about DEPLOYED stages, not about this seed.**
   > Locally the seed writes BOTH keys into the same `.env.local` — the very file the app and
   > worker receive via `env_file:` — because a local start step may legitimately need the admin
   > key (registering a permission catalog, for instance). That is fine on a throwaway stack with
   > a throwaway ZITADEL. On preview/live it is not: set `PLATFORM_ADMIN_KEY_JSON` for the
   > duration of one ops run and unset it afterwards, and never bake it into the app's
   > environment. Reading the local layout as the deployed one is the mistake this note exists
   > to prevent — as is the reverse, hunting for a misconfiguration locally because the key is
   > "in the wrong place".
   >
   > Splitting them is not a preference. The planes are **mutually exclusive**: a token holding
   > both claims stays on the ADMIN plane, and an admin token is never resolved to a user record,
   > so its org memberships never apply. One identity therefore cannot do both jobs. The seed is
   > also *corrective* — ZITADEL keeps one grant per (user, project), so a re-run PUTs the wanted
   > role and demotes an identity created under the older single-identity model. Without that,
   > an existing installation would stay silently admin-capable.
   > **Finding baked into the template:** the PS repo ships **no compose** — it uses
   > `testcontainers` for its own tests and documents only native `cargo run` + a bare-Postgres
   > helper for local dev. The canonical local PS+ZITADEL stack was built by **curaibo** (the
   > reference integrator); these templates are an app-agnostic extraction of it (with the
   > human-user seed corrected to the Owner model). Read the compose header for the registry-login,
   > cert-generation, and supporting-file prerequisites — and note `zitadel.localtest.me` resolves
   > identically on the host and in-network, which dissolves the issuer-consistency trap by
   > construction.
   >
   > **Use a dedicated env-file so the seed doesn't clobber your `.env.local`.** The seed writes the
   > generated IDs (`OIDC_CLIENT_ID`, audiences, `PLATFORM_SVC_KEY_JSON`) back INTO the compose
   > env-file. For a one-off manual poke that's fine against `.env.local`, but the moment the loop is
   > repeatable or runs in CI, point it at a separate file so a run never rewrites the file you develop
   > against: commit a `.env.e2e.local.template`, `cp` it to a git-ignored `.env.e2e.local`, and bring
   > the stack up with `APP_ENV_FILE=.env.e2e.local docker compose … --env-file .env.e2e.local …` (the
   > template's `${APP_ENV_FILE:-.env.local}` override covers both the container env and the seed's
   > write-back mount). Extracted from **curaibo MR !70**.
   >
   > **A source edit propagates, a dependency bump does not — recreate with `--build`.** If your app
   > (and any sidecar worker) runs *inside* the stack with the repo bind-mounted and `node_modules`
   > masked by an anonymous volume, `node_modules` comes from the **image**: source edits hot-reload,
   > `package.json` changes don't. Bring the stack back up with `docker compose up -d
   > --force-recreate --build` (`-V` if anonymous volumes are carried over), or a PS/SDK version bump
   > silently applies only to the containers you happened to rebuild — leaving two processes of the
   > same repo on different SDK versions. Extracted from **curaibo MR !85**; see
   > `platform-service-integration-knowledge` → *Pinning a version floor is not the same as running it*.
2. **Cut a feature branch** and apply the Phase 2 refactor + a first pass of the integration
   (SDK client, login capturing the user token). You are not aiming for merge-ready — you are
   aiming to **exercise the flows**.
3. **Run the loop** against the local PS: log in through ZITADEL, create/join an org, invite a
   member, hit the RLS-guarded tables as different tenants, let a token expire. Watch for the
   footguns Phase 4 designs out. Iterate on the branch until the flows are green.

   **Codify the loop as automated integration tests — don't leave it a manual checklist.** Curaibo
   (MR !70) turned exactly this loop into a Playwright suite that drives the **real** ZITADEL OIDC
   flow (not a mock), gated to a "FULL" mode so the default mock suite ignores it (e.g. the config
   ignores `tests/e2e/full/**` unless `E2E_FULL=true`). Bring the stack up ONCE
   (`test:e2e:create-test-env`, app left stopped) and reuse it across runs; the test runner starts
   only the app (`webServer` + `reuseExistingServer`). Once the PS is healthy, the bootstrap prints
   the build it serves (`GET /about`; knowledge skill, *Confirm the serving build*), so every e2e
   log names the PS behind its result (curaibo!391). It also runs
   `scripts/zitadel-gen-cert.sh` whenever `ca.pem`, `cert.pem` or `key.pem` is missing, and the CI
   job that runs the suite installs `openssl` for it. The certs are generated and git-ignored, and
   the compose file bind-mounts `ca.pem` into the Platform Service, so a fresh checkout without
   that step leaves the platform container unhealthy (curaibo had committed its certs, which hid
   this until it untracked them and its full e2e job broke; curaibo!385). Each test asserts one Phase 4 guard, so the
   loop becomes a regression suite instead of a one-time poke:

   | Test | Phase 4 guard it proves |
   | --- | --- |
   | Founder (allow-listed) login → `createOrganization` → reaches setup wizard | self-registration ≠ self-serve org creation — the founder path works |
   | Non-founder logs in but **cannot** create an org (invite-only notice, form absent, dashboard stays gated) | the **server-side**, deny-by-default org-creation guard |
   | Session persists across navigation; after logout the **session cookie is gone from the browser context** and protected routes are re-gated; the request chain hits the ZITADEL `end_session` endpoint | logout must hit the IdP `end_session` endpoint, one session-alive predicate. Assert the **cookie**, not just the redirect: the failure mode (curaibo #99) is a logout that redirects perfectly while `authjs.session-token` survives, so the next "sign in" is waved through with no credential prompt — a "landed on the sign-in page" assertion stays green through it |
   | Anonymous: a protected **page** redirects to sign-in with a round-tripped `callbackUrl`; a protected **API** returns a bare **401** | "opaque redirects break the oRPC client" — API gets 401, not a redirect |
   | Sign in, then wipe and reseed the stack **under the live cookie**; the app rejects the stale session and lands on sign-in — from an API call, from a server action, **and** from an SSR page — with no `P2025`/500 anywhere, and without a round trip to the IdP's `end_session` | a session outliving the state it caches: existence checked at the boundary, "no row" as a branch, all three entry surfaces covered, local-only invalidation |

   The ZITADEL-flow driver itself (start on the app sign-in page → click the IdP button → fill the
   Login-v2 `username-text-input` / `password-text-input` / `submit-button` testids → land back on the
   app origin off `/sign-in`) is IdP-level, not app-specific — start from
   [`templates/tests/e2e/full/zitadel-signin.helper.ts`](templates/tests/e2e/full/zitadel-signin.helper.ts)
   and write the per-persona assertions above against your app's routes/labels.

   **Route every login click through that helper's `clickThroughToZitadel()`,** including tests that
   only assert the handoff itself (e.g. that the register CTA carries `prompt=create`). Auth.js v5 has
   a transient CSRF double-submit race — `signIn()` GETs `/api/auth/csrf`, then POSTs before the
   cookie settles, and Auth.js answers `?error=MissingCSRF` instead of redirecting to the IdP. It is
   not an auth defect (the product renders a "try again" button) but it randomly reds the whole
   full-stack login job; the helper retries by reloading the sign-in page for a fresh CSRF token. A
   bare `button.click()` + `waitForURL(<idp-host>)` instead runs into a bald 60 s timeout.
4. **Only after the loop is green** does the plan authorize moving on: hand off to
   `platform-service-integration-scaffold` (SDK/plane wiring) and the cloud/CF provisioning it
   delegates. Scaffold + cloud infra are **downstream of** a proven local refactor, never before it.

Capture what the loop *proved* (and any gap it surfaced) in the plan artifact — that evidence is
what makes the plan reviewable.

### Phase 4 — Design out the specific footguns up front

These are the concrete traps #51 paid for. Bake the fix into the Phase 2/3 design so they never
manifest — each is a plan line item, verified in the Phase 3 loop, ideally pinned by a FULL-mode
integration test (§3 mapping table) rather than a one-time manual check:

- **Decide the machine-identity split before the first tenant exists (PS ≥ 1.6.2).** The runtime
  needs a least-privilege identity (`platform/service-account` + the per-org `service` role);
  instance-wide work needs a separate admin identity. They cannot be one identity — see the
  knowledge base § *B2*. Plan for **two** IdP identities, two env vars, and the per-org `service`
  grant made inside `createOrganization` by passing `serviceAccountSubjectId` (PS ≥ 1.7.0), so it
  cannot fail after the organization exists. That call comes from the backend holding the
  identity, under the creator's forwarded token, so a browser app routes organization creation
  through it and the subject id never reaches the client. On an older PS, a separate grant step
  that runs **before** the app writes its tenant row and aborts provisioning on failure.
  Retrofitting this later is cheap only while the tenant count is near zero.
- **Decide whose organization roles you extend — also before the first tenant.** Binding your
  `app:*` FQNs onto the PS built-in `owner`/`maintainer`/`member` is the default path and grants
  them to every organization on the instance. Owning your own roles is supported and intended
  (`pltf:*` permissions included). Either is defensible; what is not defensible is discovering the
  question after onboarding customers, because the cost is migrating every membership's
  `roleFqn` and the invitations in flight. An app that owns its roles passes its admin role as
  `roleFqn` to `createOrganization` (PS ≥ 1.7.0) — never a switch from `owner` afterwards, which
  PS 1.8.0 refuses — and its admin role must hold every permission of the roles it hands out,
  `pltf:resources:secrets:read` / `write` included, and `pltf:organizations:delete`, without which
  PS 1.10.0 refuses the creation (`400 CREATOR_ROLE_GRANTS_NO_OWNERSHIP`). If the backend's service
  identity needs other rights than the built-in `service`, plan a role of its own, granted with
  `service_account_role_fqn` at creation (PS ≥ 1.10.0). Plan the deploy order per stage (PS ≥ 1.7.0,
  then the app change, then PS 1.8.0) and move the local/e2e PS pin with it.
- **If the app sells plans, decide the subscription design before the first paying organization.**
  Six questions, recorded in the subscriptions ADR:
  - **What are the feature and plan FQNs?** They are permanent, so settle them against the naming
    conventions before the first deploy writes them.
  - **How does a purchase reach the PS?** The owner pays through the billing provider; its webhook
    reaches a provisioning process on the app's service identity, which creates the subscription
    with the paid-for seats and period, taken from the billing record — never from a user request,
    never on the checkout redirect. A trial at signup gets created at the provider or enqueued
    there with terms the app fixes.
  - **How does the owner's renewal switch reach billing?** Owners cancel and resume with `active`
    on their own token (#282, PS ≥ 1.10.0; the app's owner role needs
    `pltf:organizations:manage-renewals`); the PS notifies nobody, so pick push from the backend, a
    reconciler, or both. Cancelling is never `removeSubscription`.
  - **Seat-based or organization-wide?** A subscription with a seat limit grants features only to
    members holding a seat that has not expired; `null` grants every member (#283, PS ≥ 1.10.0).
    On a stage below 1.10.0, the app's bridge composes that per-member check.
  - **May pending invitees hold seats?** The PS allows it, so decide. Unlimited seats are `null`,
    the only spelling since PS 1.8.0.
  - **How does a change to an existing subscription keep its seats?** With `updateSubscription`
    (PS ≥ 1.8.0), which changes seat count, expiry and `active` in place. On a stage below 1.8.0
    the delete cascades, so plan a snapshot → recreate → re-apply sync there until it upgrades.

  Then verify in the Phase 3 loop:
  - the seat limit refuses a third seat on a 2-seat subscription;
  - an expired subscription grants nothing, while one with `active: false` that has not expired
    still does;
  - a member without a seat in a seat-limited subscription gets none of its features;
  - an owner's renewal switch shows up at the billing provider;
  - a removed member's seats are gone.

  Preconfiguring features and plans is a deploy step exactly like the permission catalog below,
  and it must never delete a plan: that delete cascades to every subscription and seat.
- **Name the deploy step that registers the permission catalog.** Preconfiguration is admin-plane
  and therefore lives outside the request path, which makes it the easiest thing in the whole
  integration to leave un-wired — and a fail-closed authority denies identically whether an FQN is
  unregistered or merely ungranted, so nothing surfaces. Put the step in the plan as a CI job that
  the app's deploy of the same stage waits for, not as a go-live checkbox: the definitions ship
  with the code, and a manual run falls behind the first change that adds a plan. Plan to verify
  it by reading `/preconfiguration/*` back rather than by re-running the script.
- **GUC-based RLS must read the tenant with `NULLIF(..., '')` from the start.** Use
  `NULLIF(current_setting('app.current_tenant_id', true), '')::uuid` in every policy — not a bare
  `current_setting('app.current_tenant_id')::uuid`. The `true` makes a missing GUC return NULL
  instead of erroring; the `NULLIF(…, '')` turns the **empty-string** placeholder (what an unset
  session var actually reads as) into NULL so `::uuid` doesn't blow up. Getting this wrong is a
  silent "RLS lets everything through" or a hard cast error on the first unset-GUC request. (Same
  rule and rationale as the `cloud-foundry-postgres-database` pitfalls table — cite it.)
- **`tenant_id` ≠ `organization_id`.** The internal RLS/partition key and the PS org identifier
  are distinct columns with distinct lifecycles (knowledge base § *State ownership* → the
  `tenant_id` vs `organization_id` note). Every place the app sets the GUC, writes a row, or calls
  PS must use the right one. Assert this in the loop (a row created under tenant A must not be
  visible when the GUC is set to tenant B, even if their PS org ids differ).
- **One "is this session alive?" predicate, applied everywhere.** A dead session
  (`session.error === 'RefreshTokenError'`) is **still a truthy object** — `session.user` stays
  populated. Decide liveness in **exactly one** predicate and apply it in the middleware, **every**
  redirect-on-session layout/page, the jwt-callback PS-resolution path, **and** every client component
  that branches on the session hook's `status` (`useSession()` derives it from the session object alone
  and never sees `error`). Two sites disagreeing is what produced #51's `ERR_TOO_MANY_REDIRECTS` loop
  and its PS `403` storm; the client site being left out of that list is what produced curaibo #167
  (knowledge base § *Session robustness*). Plan the predicate as a shared helper **with a client-side
  form**, not per-site logic — a server-only helper leaves the browser silently opted out.
- **Plan for a session that outlives the state it caches — and give it a local-only exit.** The token
  caches `tenant_id`/`organization_id`/PS-user-id/`app_role` by design (Phase 2), which makes it a
  snapshot of a store that moves independently. The everyday trigger is the very loop this phase
  prescribes: **`docker compose down -v` and reseed while the browser still holds a logged-in cookie**,
  after which the cached `tenant_id` is a well-formed UUID pointing at nothing. So this footgun is not
  a production edge case you are guessing at — it is a *daily* event in the Phase-3 loop, and it is
  worth designing out precisely because that makes it cheap to reproduce. Three plan lines:
  1. an **existence check at the trust boundary** (a PK lookup in the tenant middleware) — not a
     format check, and not a patch per write;
  2. tenant-scoped writes that treat "no row" as a **branch** (`updateMany` → `count === 0`) rather
     than an ORM exception (`update` → Prisma `P2025`), which under RLS also covers "another tenant's
     row";
  3. the **other entry surfaces** — server actions and SSR page/layout renders read the session with
     **no middleware in front**, so each needs the same handling. Budget for all three; a fix that
     stops at the middleware looks complete and leaves the SSR crash in place.

  Then decide **where a rejected session lands**, and keep it off the IdP: a session broken by
  app-side state must be invalidated **locally** (clear the cookies, redirect to sign-in — SSO
  preserved, re-login silent), *not* through the RP-initiated logout route. After an environment reset
  the `id_token`'s signing WebKey is gone from ZITADEL, which rejects the `id_token_hint`
  (`Errors.WebKey.NotFound`) and strands the user on a raw IdP error page — a worse dead end than the
  crash. Plan **two** sign-out routes sharing one cookie-clearing block; the invite-only-notice exit
  is the case that genuinely needs `end_session` (knowledge base § *Two sign-out paths*).
  (curaibo #140 / MR !122.)
- **Pin `sslmode` per the cloud-foundry-postgres-database skill.** The app↔Postgres link is
  plaintext locally (fine — the loop tests DB *logic*, not TLS), but the plan must record that the **cloud**
  runtime pins `sslmode=require/prefer/verify-ca → verify-full` at the Node layer (per
  `cloud-foundry-postgres-database`, `cf-start.js`/`cf-migrate.js`) so the app doesn't silently
  downgrade TLS on a `pg` major upgrade. Flag it now so scaffold/deploy carries it.
- **Self-registration ≠ self-serve org creation — gate the "create org" path.** Enabling the IdP's
  self-registration (ZITADEL `allowRegister`) is **required** for the PS **invitation-accept** flow —
  but it also lets *any* freshly self-registered subject reach the app's org-provisioning action
  (e.g. `provisionNewAdmin` → PS `createOrganization`, where the creator gets the admin role) and spin up a
  fresh org + tenant. Plan an **authorization guard on org creation**, **server-side** (the action is
  directly callable, so hiding the UI button is not enough), keyed on an **ops-curated founder
  allowlist**, **deny-by-default** (empty ⇒ pure invite-only; everyone else joins via invitation). The
  app's existing "already provisioned" idempotency caps each founder at one org, so no per-entry
  consumption tracking is needed. Do **not** re-solve this by mirroring org creation in the app (a "PS
  org + local tenant + founder invite" layer) — org-creation semantics belong to the **PS**; the app
  only decides *who may trigger it*. Pair the server guard with onboarding UX that shows an invite-only
  notice (not the create form) to non-allowlisted users — but **don't dead-end an invited user**: new
  users routinely reach the onboarding page *before* opening their invite email, so detect a **pending
  PS invitation** (list-invitations, token-filtered to the current user) and surface a direct **accept**
  CTA into the existing accept flow, **falling back to the generic notice on any PS error** (never block
  onboarding). (Enabling `allowRegister` lives in `platform-service-integration-scaffold` Phase 2a —
  plan this guard alongside it.)
- **…and make the public entry points agree with it.** The guard above is *server-side correctness*;
  it says nothing about what the **anonymous surface** advertises, and that is where the
  contradiction actually reaches users. Plan the same rule into the **navbar CTA, the `/sign-up`
  route and the sign-in page**: no anonymous register CTA (it is an unauthenticated write path into
  the shared IdP org — spam accounts, GDPR records), and a register path offered **only** on the
  invitation entry, keyed on the `callbackUrl`. Pass the intent to the IdP with OIDC `prompt`
  (`login` on the invitation entry so an existing account can't slip into registration, `create` for
  the register CTA, **none** on the everyday path so SSO survives). Two decisions to take now rather
  than discover: whether the sign-in page **forwards to the IdP by itself** — if so it needs an
  escape hatch (`?auto=false`), because the error banner, the invitation branch and the dev-mock
  login still live there and the E2E helper drives that button — and whether the invite-only notice
  can be **left**: without a sign-out that ends *both* sessions it is an absorbing state, since every
  tenant-less route redirects back to it and re-login returns the same subject over SSO. See the
  *knowledge* skill, § *The public entry points of an invite-only app must agree with it*.
- **Know `create_personal_organizations` — the app-side guard doesn't stop the PS.** The PS
  JIT-creates a user on first authenticated request when `create_users_by_userinfo=true`, and if
  `create_personal_organizations=true` that new user *also* gets a **personal organization** (PS
  `user_access_token` extractor → `User::create_with_personal_organization`). Both are **`true`** on
  the itemis accelerator (verified: `PLATFORM__API__CREATE_USERS_BY_USERINFO` /
  `…__CREATE_PERSONAL_ORGANIZATIONS` in `itemis-accelerator-cf-infra`, live + preview). So an app-side
  invite-only guard (previous bullet) is **"almost" invite-only**: it stops the app from provisioning a
  usable **tenant / named org**, but the PS still mints a *personal org* for **every** self-registered
  subject the moment they first authenticate (the app's login-time `getCurrentUser` triggers it).
  Consequences to plan for:
  - That personal org is **inert** for the app — no local tenant is keyed to it, so the user still hits
    the invite-only wall. The guarantee holds **because** the app keys entry on its **own** tenant
    table, not on "user has a PS org" — never regress to the latter (a future "adopt the personal org
    as the tenant" shortcut would silently reopen the hole).
  - The PS **accrues a personal org per signup** (cost / clutter), independent of the app guard.
  - Truly suppressing it means `create_personal_organizations=false` — but that lives on the **PS
    deployment**, so the right answer depends on whether the PS is **shared** or **dedicated**:
    - **Shared instance** (e.g. the launchpad CF org's accelerator PS): leave it **`true`**. The flag
      is platform-wide — flipping it hits every co-tenant app, and other apps legitimately use personal
      orgs (handy defaults). Accept the inert per-signup personal org and scope "invite-only" to *app
      tenants*, not *PS orgs*. (Reflect this in naming — e.g. `LAW_FIRM_CREATION_ALLOWLIST`, not a
      generic `ORG_…`, so the allowlist reads as gating the app's tenant, not PS orgs.)
    - **Dedicated instance** (the app has **graduated** out of the shared launchpad org into its own
      deployment with its **own** PS): graduation only **removes the shared-instance constraint** (no
      co-tenants to break) — it does **not** by itself mean flip to `false`. Decide by whether **this
      app actually uses personal orgs**: if it doesn't (e.g. curaibo — every user belongs to a law-firm
      tenant, never a personal org), set `create_personal_organizations=false` to make signup *truly*
      no-org and drop the inert personal orgs; if the app **does** rely on personal orgs, keep it
      `true` even when dedicated. So once dedicated it's a genuine per-app choice — record the reason in
      the graduation / split-out runbook, **don't default to `false`**.

- **Decide what the seed OWNS, key by key — it is not "everything it writes".** The seed must
  overwrite the values it generates (`OIDC_CLIENT_ID`, the audiences, the service-account keys):
  they identify *this* IdP instance, and keeping a previous instance's values would be the bug.
  It must **not** overwrite keys it merely *seeds a sensible default into* — the founder allowlist
  is the case. Seeds run on **every** `up`, so an unconditional write (`sed s|^KEY=.*|…|`) silently
  reverts anything a developer added, and the only symptom is the app's guard refusing an account
  that *is* in the file the developer just edited. Use an **ensure-contains** helper for those keys
  (`ensure_env_list_contains` in the seed template), and keep the clobbering write for generated
  IDs. Two consequences fall out of this and are worth planning for explicitly:
  - **Applying a hand edit needs `--no-deps`.** `env_file:` is read only when a container is
    *created*, so picking up an edit means `up -d --force-recreate <svc>` — but that walks the
    dependency chain, re-runs the seed, and the seed rewrites the env-file. Without `--no-deps` the
    edit is reverted *before* the new container reads it, and the change looks ineffective.
  - **Never detect "stale environment" by timestamp.** The seed rewrites the env-file on every
    `up`, seconds **after** Compose created the containers, so mtime-vs-creation-time marks every
    service stale forever — a check built on it degrades into "always recreate" while still
    *reading* as conditional. Compare **values**: `docker compose config` resolves `env_file`, the
    `environment:` precedence and interpolation exactly as an `up` would, so diffing it against the
    container's `Config.Env` is the authoritative test.
- **A reset that cannot delete its volumes must fail, not continue.** The E2E/local reset path
  (`docker compose down -v` + recreate) races the daemon: the unmount can land after `docker rm`
  returns, so `docker volume rm` intermittently fails. Retry it a few times, and if a volume still
  will not go, **abort** — continuing mounts *stale* data into an environment that looks freshly
  reset, which is the worst of both (tests pass or fail against data nobody believes is there).
  Same rule as the fail-closed authority: a reset that half-worked must say so.

### Phase 5 — Emit the plan artifact and the decision ADRs

Write the plan to the app repo (e.g. `docs/architecture/platform-service-integration-plan.md`)
so it is reviewable and reviewed **before** scaffolding starts (format below).

Then **emit a decision ADR per PS-owned concern the refactor adopts** — the plan is the *how*; an
ADR is the durable *why/what*. Planning is the **primary** trigger-point for these (scaffold Phase 5
only instantiates one if planning was skipped). Instantiate the templates from the scaffold skill's
`templates/`, Status **Proposed**, and emit **only** the ADRs for concerns *this* app actually has
(driven by the Phase 1 inventory — an app with no secrets/RBAC gets just the auth ADR):

- **auth** (always) — `adr-platform-service-auth.md`
- **secret management** (if the app holds per-tenant secrets) — `adr-secret-management.md`
- **RBAC** (if the app needs fine-grained authz beyond the coarse role) — `adr-rbac-on-platform-service.md`
- **subscriptions** (if the app sells plans or gates features on what an organization subscribed
  to) — `adr-subscriptions-on-platform-service.md`

Translate to the project's ADR language if needed (curaibo's are German). Each ADR cross-links the
plan artifact so the *why* (ADR) and the *how/migration* (plan) stay one source of truth.

### Phase 6 — Land the plan and open a tracker (ask, don't assume)

A plan that stays on the author's laptop is invisible to the team, and this one is **not a
throwaway** — it records the de-mirroring rationale and the #51 lessons, and it accompanies the
**decision ADRs** (auth always; secret-management / RBAC where adopted) emitted in Phase 5, which
`platform-service-integration-scaffold` then reuses rather than re-emits. So it belongs **in the repo**, at
`docs/architecture/platform-service-integration-plan.md` (a human-discoverable design record — **not**
`.claude/…`, which is Claude-private scratch). The Phase-3 `docker-compose.platform-service.yml` is
durable dev tooling too — commit it (e.g. `docker/`) so any dev can re-run the local PS loop.

By Phase 6 the **Phase-3 feature branch already exists** (you cut it to prove the refactor). That is
what dissolves the "it's only a proposal, an MR feels heavy" tension: the branch already carries the
plan doc + compose + first-pass refactor, so a **draft MR is not overhead — it *is* the review
surface** the plan needs ("reviewed *before* scaffolding"). The **issue** is the durable tracker.

This is an outward-facing step — **always ask first, act only on the user's choice**; never push,
open an MR, or file an issue unprompted. Offer these three dispositions (recommend the first):

1. **Draft MR + issue (recommended).** Commit the plan doc + compose (+ the WIP proving refactor) on
   the Phase-3 feature branch; open a **draft/WIP MR** as the review surface (the plan doc is the
   reviewable deliverable; the code is illustrative, not merge-ready). Open the tracking issue
   linking the MR + doc. The plan doc merges later as the accepted design record.
2. **Issue only, self-contained.** Paste the full plan into the issue body, compose as a code block;
   nothing committed. For "just floating the idea." Note the trade-off to the user: no versioning, no
   inline review, and the compose has no real home.
3. **Commit on the current branch, no MR + issue.** Only when already on a shared working branch and
   `main`/direct push is acceptable. Commit plan + compose, open the issue linking the doc.

**Git host** — detect from the app repo's `origin` remote and use the matching CLI:

- `github.com` → `gh issue create` / `gh pr create --draft`
- a GitLab host (`gitlab.com` or self-managed) → `glab issue create` / `glab mr create --draft`
- **neither CLI available / remote unrecognized** → don't guess; print the ready-to-paste branch
    name, title, and issue/MR body so the user can do it by hand.

**Issue/MR title:** `Platform Service integration: pre-integration refactor ({app})`.
**Body** — derive from the plan artifact so tracker and artifact stay in sync:

- the **Verdict** paragraph and the **go/no-go** for scaffold,
- a **link/path to the plan artifact** in the repo (source of truth; the issue only tracks),
- the **Refactor Plan** concepts (§2) as a **task list** so each drop/rewrite is checkable,
- the **Phase 3 loop result** (green / gaps) and the **Phase 4 footgun checklist** as task-list items,
- the **open questions** for the scaffold/cloud step (§5 Handoff).

**Label** if the project uses labels (e.g. `platform-service`, `refactor`); skip labels on error
rather than failing the whole call. Record the resulting **issue/MR URLs** back into the plan
artifact's *Handoff* section so the plan points at its tracker.

---

## Output plan format

```text
# Platform Service Integration Plan: {app}

## Verdict
{One paragraph: how much of the app mirrors PS-owned state, the biggest risk, and whether
the local loop (Phase 3) is green. End with the go/no-go for handoff to scaffold.}

## 1. Mirror Surface Inventory  (Phase 1)
| Concept | Where (file:line / table.column) | Read as source of truth? | FKs pointing at it | Verdict |
|---|---|---|---|---|
| Users   | app_users.id (surrogate), .subject_id | yes (authz) | 6 tables | drop surrogate → composite (tenant_id, user_id)=PS UUID |
| Role    | app_users.role | yes (authz)  | —          | drop; resolve role_fqn from PS once per login |
| …       | … | … | … | … |

## 2. Refactor Plan  (Phase 2)  — current → target, per concept
### Identity & keys
- Drop `app_users.id` surrogate + `subject_id`; PK becomes `(tenant_id, user_id)` (PS UUID).
- Re-point FKs: <list each `(tenant_id, …) → app_users(tenant_id, user_id)`>.
- Map IdP `sub` → PS UUID at login via `getCurrentUser` (never stored).
### tenant_id vs organization_id
- Internal partition key `tenant_id` (RLS/FKs); PS `organization_id` stored beside it; mapping at the PS boundary.
### Roles
- Model as PS `role_fqn` — either the built-ins (`owner`/`maintainer`/`member`) or roles the app
  registers and owns (`<app>:*`); never an `x:` prefix that is registered nowhere. Cache app_role
  from PS in the token. <state which, and — if own roles — that the app still READS the built-ins.>
### Profile & display
- Drop email/name/avatar columns; render name + `@handle`; honor *_public flags.
### Plans & seats  (only if the app sells plans)
- Features/plans `<app>:<name>` (list the FQNs) → preconfigured at deploy time (step: <job>).
- Organization plans → PS subscriptions, synced from <billing provider> by <provisioning process> on the app's service identity, registered as owner of namespace `<app>` (below PS 1.10.0: admin key, in that process only).
- Renewal switch → owners (B1); billing sync: <push / reconciler / both>.
- Per-user access → seat assignments, managed by owners (B1); bridge and gap-filling module: <path>.
- Model: <seat-based / org-wide>; pending invitees <may / may not> hold seats.
- Drop: <plan column, plan→feature table, seat flags>, after the per-org data migration.
### Migrations
- <ordered migration steps: drop columns → rewrite PKs → re-point FKs → backfill via getCurrentUser>

## 3. Local Test Loop  (Phase 3)  — what was proven
- Stack: docker-compose.platform-service.yml (Postgres + PS {version} + local ZITADEL), brought up
  against a dedicated `.env.e2e.local` (APP_ENV_FILE override — seed never touches personal .env.local).
- Flows exercised: login, create/join org, invite+accept, cross-tenant RLS isolation, token expiry.
- Codified as: {FULL-mode integration tests `tests/e2e/full/**` per the §3 mapping / manual only}.
- Result: {green / gaps found}. Evidence: {logs, screenshots, notes}.

## 4. Footguns designed out  (Phase 4)
- [ ] GUC RLS uses `NULLIF(current_setting('app.current_tenant_id', true), '')::uuid` — verified in loop
- [ ] tenant_id ≠ organization_id — cross-tenant isolation asserted in loop
- [ ] single "session alive?" predicate — applied in middleware + redirect layouts + jwt callback
- [ ] stale-tenant session: existence checked at the boundary, `updateMany` count-0 branch, server
      actions + SSR renders covered, local-only invalidation route (no `end_session`) — proven in loop
- [ ] sslmode pinned to verify-full for the cloud runtime (per cloud-foundry-postgres-database)
- [ ] (plans) seat limit, expiry, `active: false` keeping access, seatless members denied, renewal switch reaching billing and member-removal cleanup proven in loop; subscription terms come only from the billing record

## 5. Handoff
- Go/no-go for `platform-service-integration-scaffold`.
- Open questions for the scaffold/cloud step (client_id allow-listing, audience, CUPS).
- Disposition (Phase 6): {draft MR + issue / issue only / commit + issue}. Tracking issue: {URL}. MR: {URL / n/a}.
```

---

## Loop Exit Conditions

- ✅ **Mirror Surface Inventory** complete — every PS-owned concept the app owns/mirrors is
  listed with its FKs and its "source of truth?" verdict (an honest empty inventory counts).
- ✅ **Refactor plan** specifies current → target per concept: composite PS-id keys (no surrogate
  identity mirror), dropped identity/role/profile columns, `tenant_id` split from
  `organization_id`, `role_fqn` registered at the PS (no unregistered `x:` prefixes), name + `@handle` display.
- ✅ **Local loop green** — the refactor + a first-pass integration run against the
  Docker-Compose'd PS + local ZITADEL on a feature branch; the target flows pass **before** any
  scaffold or CF provisioning.
- ✅ **Footguns designed out and verified in the loop** — GUC `NULLIF` RLS, tenant/org split, the
  single session-alive predicate, the stale-tenant session path (boundary existence check + count-0
  branch + all three entry surfaces + local-only invalidation), sslmode pinning recorded for the
  cloud runtime.
- ✅ **Plan artifact written** to the repo at `docs/architecture/…` (a team-visible design record,
  not `.claude/…` scratch), with the Phase-3 compose committed as durable dev tooling.
- ✅ **Decision ADRs emitted** (Status: Proposed) — one per PS-owned concern the app adopts: auth
  always, plus secret-management / RBAC / subscriptions where the inventory shows them (an app with none gets
  only the auth ADR). From the scaffold skill's `templates/`, cross-linking the plan artifact.
- ✅ **Landed and tracked** — the skill offers the three Phase-6 dispositions (draft MR + issue /
  issue only / commit + issue), recommends the draft MR + issue, and acts only on the user's choice
  via the git-host-appropriate CLI (`gh`/`glab`). Declining to commit is fine; the artifact is the
  deliverable, the MR/issue are how the team sees and tracks it.
- ❌ Scaffolding or cloud provisioning started before the local loop is green → out of order;
  the whole point is to de-risk on a laptop first.
- ❌ A local user row keeps a surrogate id + `subject_id` + a role/email/name mirror → that is
  the #51 anti-pattern the plan exists to prevent; fix the plan, not later.
- ❌ `tenant_id` and `organization_id` treated as one key → split them in the plan now.
- ❌ A plan/tier column or a plan→feature table kept as the source of truth, or a design that
  creates subscriptions from the web request path → move plan state onto PS subscriptions, and
  subscription provisioning into its own process.

## References

- `platform-service-integration-knowledge` — the rubric (state ownership, composite keys,
  session robustness, resource-server contract). Read first; cite throughout.
- `platform-service-integration-scaffold` — the **next** step; consumes this plan once the loop is green.
- `platform-service-integration-review` — reviews the eventual integration against the same rubric.
- `cloud-foundry-postgres-database` — the sslmode-pinning source (`cf-start.js`/`cf-migrate.js`)
  the plan records for the cloud runtime.
- [`templates/docker-compose.platform-service.yml`](templates/docker-compose.platform-service.yml)
  — the local PS + Postgres + ZITADEL stack for the Phase 3 loop (an app-agnostic extraction of
  curaibo's `docker-compose.yml`; its header lists the `docker/` support files to copy). The
  `${APP_ENV_FILE:-.env.local}` override (dedicated E2E/CI env-file) is from curaibo MR !70.
- [`templates/tests/e2e/full/zitadel-signin.helper.ts`](templates/tests/e2e/full/zitadel-signin.helper.ts)
  — reusable Playwright driver for the real ZITADEL Login-v2 flow, to codify the Phase 3 loop as
  FULL-mode integration tests (§3 mapping table). Extracted from curaibo MR !70.
- **curaibo** — the reference PS integrator: the source of the local stack, and (**#51**) of the
  reactive de-mirror this skill does proactively. The canonical worked example throughout.
