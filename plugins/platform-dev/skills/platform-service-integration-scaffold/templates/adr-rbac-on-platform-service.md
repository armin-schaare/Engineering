<!--
TEMPLATE — emitted by platform-service-integration-planning (primary trigger, alongside the
plan artifact) or instantiated by platform-service-integration-scaffold Phase 5 as the
idempotent fallback (only if planning wasn't used and no such ADR exists yet).
Save as: adr-{NNN}-rbac-on-platform-service.md in the project's ADR directory.
Replace placeholders: {NNN} {app} {YYYY-MM-DD} {trigger} {capabilities} {app-roles} {record}
  ({capabilities} = the app's fine-grained capabilities, e.g. template-mappings:edit,
                    audit-log:view — these become PS org-permission FQNs)
  ({app-roles}    = the app's role names and their PS built-in mapping, e.g.
                    admin→owner, manager→maintainer, member→member)
  ({record}       = the per-record entity whose access is modeled as a PS resource,
                    e.g. case / document / project)
Set Status to Proposed until the migration ships. Translate to the project's ADR language if
it isn't English (e.g. curaibo's ADRs are German). Only relevant if the app needs fine-grained
authorization beyond the coarse role. curaibo's instance is the canonical worked example:
docs/architecture/adr-005-rbac-auf-platform-service-permissions.md.
-->

# ADR-{NNN}: RBAC on the itemis Platform Service permission/role model (not a parallel app engine)

**Status:** Proposed
**Date:** {YYYY-MM-DD}
**Context:** {trigger — e.g. a first fine-grained-RBAC implementation that built a parallel stack}

> **Scope note:** The IdP-agnostic Platform Service (PS) principles — the RBAC engine, the
> preconfiguration and check endpoints, register-≠-authorize, the caching stance — live in the
> `platform-service-integration-knowledge` skill (§ *Authorization model*). This ADR records
> **{app}'s** concrete realization.

---

## Context

{app} needs fine-grained authorization beyond the coarse role. {Describe the current handling —
e.g. a `PERMISSION_CATALOG` constant, a `role_permissions` table for role→permission bindings,
local `hasPermission` checks, and an app-side `own/assigned/all` record-visibility filter — using
PS only to map its built-in roles to app roles.} That **duplicates the PS RBAC engine** and makes
{app} a **second authorization authority** — a source of truth that drifts, invisible to other
PS-integrated apps and the PS's own UIs.

- The PS owns a full **RBAC engine** the SDK already ships: **org permissions** (FQN-identified
  capabilities), **org roles** (each binds a set of permission FQNs; `owner`/`maintainer`/`member`
  are just built-in defaults), **resource permissions + resource roles** (per-record ACLs, a
  "resource" = an app-defined sub-entity with per-resource memberships), **preconfiguration
  endpoints** (register a catalog + role bindings at deploy time), and **check endpoints**.
- {app} maps the PS built-in roles to its app roles ({app-roles}).

---

## Decision

**Build authorization on the PS engine; keep local only what PS cannot express yet.**

1. **Register the catalog AND bind it to roles (deploy-time, idempotent).** Register {app}'s
   capabilities ({capabilities}) as PS **org-permission FQNs** via preconfiguration, **and** put
   them on the org-roles that should grant them. **Registering an FQN alone grants nothing — only
   a role carrying it makes PS authoritative** (the check authorizes off roles).

   Two shapes, and this is the decision to record here — changing it later means migrating every
   membership's `roleFqn`:

   - **{app} owns its roles** (`{app}:*`, registered with their COMPLETE permission set — yours
     plus the `pltf:*` the platform needs, since an app-owned role inherits nothing). Your
     capabilities stay yours. Costs: every path that assigns a role must name yours (see step 5),
     your admin role must hold every permission of the roles it hands out (PS ≥ 1.8.0), and the
     role set is yours to keep current.
   - **Extend the PS built-ins** (`owner`/`maintainer`/`member`). Least resistance, and what the
     preconfiguration API makes easy — but those roles are **instance-wide**, so `{app}:x` on
     `maintainer` grants it in **every** organization on the instance, including ones that have
     nothing to do with {app}. Defensible for an app whose org-level authorization is thin; not
     something to end up with by default.

   Either way {app} keeps **reading** the built-in role FQNs, because the PS assigns them wherever
   a caller names no role (organizations created without `roleFqn`, domain auto-join, resource
   invitations of non-members). Reading a built-in role is not the same as granting your
   capability on it.
2. **Check via PS, as plain functions — for every role.** Route boolean capability checks through
   the PS **check endpoints**, under the **caller's user token** (subject-scoped — the
   service/admin token would evaluate the service account instead). **Fail closed** if PS is
   unreachable — **no local fallback**, and no exemption for the most privileged role either: an
   `if (role === 'admin') return true` ahead of the call is a second decision point, and one that
   cannot fail cannot report a PS-side failure. Express "this role holds everything" as its **role
   binding at PS**. Since there is exactly one PS-backed implementation it is **plain functions,
   not a port** — nothing to abstract. **No cache by default:** a PS check replaced a managed-DB
   read (both network), so a cache is observe-and-add, not on-spec.

   {If the app has a pure mock mode with **no** Platform Service at all: state that it answers
   from the local catalog defaults, and that this is not a fallback — a PS that exists and does
   not answer still denies. Without it, every admin-only surface goes dark in mock dev.}
3. **Per-record access as PS resources.** Model per-record access (a {record}) as a PS
   **resource**; "assigned" = a **resource membership**; the check moves to
   `check_for_user_on_resource`. This is a **lifecycle + preconfiguration obligation**: create/
   delete the PS resource in step with the {record}, add/remove membership on (re)assignment, and
   preconfigure the resource-permission FQNs + resource-roles at deploy time. Plan the failure
   modes (a failed resource-create must not orphan the {record} or silently drop access).
4. **Local only the per-tenant override.** The **one** thing the PS cannot express today is a
   **per-tenant, admin-configurable** role→permission override (PS org-roles are **global to the
   instance**). Keep a **thin** local override, keyed on the **PS-registered FQNs** from step 1 —
   not a private catalog + table + enforcement stack. [platform-service#93](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/93)
   (per-org custom roles) absorbs it; then the local override is dropped. Exempt from it any role
   the settings UI refuses to reduce, so the decision cannot disagree with the matrix rendered.
5. **{If {app} owns its roles:} put the organization creator on {app}'s admin role at creation.**
   Onboarding passes {app}'s admin role as `roleFqn` to `createOrganization` (PS ≥ 1.7.0), so the
   creator's membership is created on it in the same transaction. No switch from `owner`
   afterwards: from PS 1.8.0 on, changing a role needs every permission of both roles, and `owner`
   holds none of {app}'s, so the switch is refused. {app}'s admin role carries every permission of
   the roles it assigns, including `pltf:resources:secrets:read` / `write`, and
   `pltf:organizations:delete`, which PS 1.10.0 requires of a creator's role. Deploy order per stage:
   PS ≥ 1.7.0, then this change, then PS 1.8.0; the local and e2e stacks pin a PS ≥ 1.7.0 too.

---

## Rationale

- **The PS stays the single authorization authority** — no second source of truth to drift, and
  {app}'s catalog is PS-visible and consistent across apps.
- **Per-record ACLs become first-class PS resource memberships**, not an app-side heuristic.
- **The check logic is plain, directly testable functions** — no port ceremony for a single impl.

---

## Consequences

**Positive:** one authorization authority; catalog + bindings visible at the PS; per-record
access modeled as PS resources; check logic is simple and testable.

**Accepted trade-offs / new dependencies:**

- **Deploy-time preconfiguration** (permissions + role bindings + resource types) must be wired,
  instance-side and idempotent.
- **A network check per request** on hot paths — fail-closed on PS outage (a deliberate
  security/availability trade-off; no silent local fallback). Caching stays observe-and-add.
  This includes the admin role: a PS outage closes the admin-only surfaces too. That exposure
  exists either way; an exemption hides it rather than removing it.
- **Role bindings live in the PS instance, not in the repo** — so a change of shape (step 1) takes
  effect per instance, when that stage's preconfiguration runs, and removing a binding **revokes**
  the capabilities of anyone still on the affected role.
- **Resource lifecycle sync** (step 3) is a new surface touching the {record}/assignment paths —
  usually its own milestone.

**Only remaining local dependency:** the per-tenant override (step 4) waits on
[platform-service#93](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/93);
steps 1–3 are #93-independent.

---

## References

- `platform-service-integration-knowledge` skill — § *Authorization model* (register-≠-authorize,
  fail-closed, plain-functions-not-a-port, caching stance, resource-lifecycle obligation)
- curaibo `docs/architecture/adr-005-rbac-auf-platform-service-permissions.md` — the canonical
  worked example (`src/lib/rbac/`)
- [platform-service#93](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/93) —
  per-org custom roles (absorbs the per-tenant override)
- {trigger reference — e.g. the MR/issue that prompted this decision}
