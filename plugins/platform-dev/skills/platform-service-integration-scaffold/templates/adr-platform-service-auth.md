<!--
TEMPLATE — instantiated by platform-service-integration-scaffold (Phase 5).
Save as: adr-{NNN}-platform-service-auth-{idp}.md in the project's ADR directory.
Replace placeholders: {NNN} {app} {idp} {IdP} {project_id} {instance-config-location}
  ({project_id}              = the IdP project/resource whose id the token must carry as `aud`
                               — ZITADEL: the platform-service project id)
  ({instance-config-location}= where the deployed Platform Service instance's config lives,
                               named concretely — e.g. https://gitlab.com/itemis/accelerator/itemis-accelerator-cf-infra
                               for itemis accelerator apps; a self-hosted instance points wherever its deploy config is.)
Set Status to Proposed until the migration ships. Translate to the project's ADR
language if it isn't English (e.g. curaibo's ADRs are German).
IdP-agnostic body; {IdP}-specific specifics are confined to the "Decision" and
"Provisioning" sections — swap them per IdP. curaibo's instance is the canonical worked
example: docs/architecture/adr-002-platform-service-auth-zitadel.md.
-->

# ADR-{NNN}: {IdP}-based authentication against the itemis Platform Service (user-token-first)

**Status:** Proposed
**Date:** {YYYY-MM-DD}
**Context:** {trigger — e.g. security finding / new integration}

> **Scope note:** The IdP-agnostic principles (OAuth2 resource-server contract, the two
> auth planes + the B1/B2 sub-cases, the deprecated API key, the SDK, transport topology)
> live in the `platform-service-integration-knowledge` skill. This ADR records **{app}'s
> concrete {IdP} realization**. Other IdPs get their own `adr-NNN-platform-service-auth-<idp>`.

---

## Context

{app} calls the itemis Platform Service to manage users, organizations, memberships and
invitations. {Describe the current auth — e.g. a static `PLATFORM_SERVICE_API_KEY` in an
`x-api-key` header.}

- The Platform Service is an OAuth2 **resource server**: it validates bearer access tokens
  against the IdP's JWKS and authorizes from `iss` / `aud` / `client_id` / `scope` / `roles`.
  The deprecated API key is an unrestricted, anonymous, **cross-org** shared secret.
- {app} already authenticates users via {IdP} OIDC (public PKCE client) — the **same** IdP the
  Platform Service validates against.
- **The creator of an organization becomes a member on the role `createOrganization` names**
  (`roleFqn`, PS ≥ 1.7.0; the built-in `owner` when none is named), and that role's holders may
  invite and manage members (the same data model the end-user UI relies on). From PS 1.10.0 the
  role must hold `pltf:organizations:delete`, so the creator is always an owner, and the last
  owner can be neither removed nor demoted (`409 MEMBER_IS_LAST_OWNER`).
- The sister implementation **itemis ANALYZE** forwards the **logged-in user's own token** for
  user-context calls and reserves an admin service token only for genuine no-user system
  operations — it uses **no** `itemis-on-behalf-of-user-id`.

---

## Decision

**User-token-first.** For its (user-context) calls, {app} forwards the **{IdP} access token of
the logged-in user** to the Platform Service. The `x-api-key` path is removed.

1. **User token as the default (Plane B1).** All current operations run "as the user"
   (org creation → auto-owner, invitations, accept, read self/membership). The Platform
   Service authorizes from the **user's own org membership** — least-privilege and
   attributable per user, no shared service credential, **no `itemis-on-behalf-of-user-id`**.
2. **Token capture at login (Plane A).** The {IdP} OIDC provider requests the scopes that make
   the user's access token valid against the PS — a refresh scope, the audience scope that puts
   `{project_id}` into the token's `aud`, and the user-roles claim. {app} captures
   `access_token`/`refresh_token`/`expires_at` server-side with refresh rotation and **never**
   puts the access token in the client-visible session; it reads it server-side and injects it
   via the `accessToken` resolver of the SDK's shared `Configuration`.
3. **Machine identities (Plane B2) — two, one per plane, and only the service one in the
   runtime.** User-less work in the app or worker (e.g. reading tenant secrets) runs as a
   **least-privilege service identity** (IdP role `platform/service-account`, key in
   `PLATFORM_SVC_KEY_JSON`), whose authority comes solely from the PS organization role
   `service` that each tenant organization grants it. Genuinely instance-wide operations
   (registering a global permission catalog, preconfiguring plans and features, creating
   subscriptions) run as a separate **admin identity** (`platform/admin`, key in
   `PLATFORM_ADMIN_KEY_JSON`) — from **out-of-band ops scripts only**; its key is never set in the
   app or worker environment. {If {app} has no user-less work yet: neither identity is provisioned
   until it does.} **No `itemis-on-behalf-of-user-id`:** the Platform Service honors it only on
   an admin token, which the runtime does not hold.
4. **Resource-server config (the gate) — {instance-config-location}, per stage:** the
   **end-user OIDC `client_id`** must be in the deployed instance's
   `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS`, and `{project_id}` must be in
   `PLATFORM__OAUTH2__ALLOWED_AUDIENCES` (validated unconditionally; {IdP} tokens carry an
   `aud`, so empty ⇒ `403 InvalidAudience`). **No** per-instance "user role" config is needed —
   user-scoped operations are authorized by **org membership** (data-driven);
   `ADMIN_ROLES`/`ADMIN_SCOPES` gate only the admin endpoints. Each machine identity's
   `client_id` goes into `ALLOWED_CLIENT_IDS` as well, and the instance's
   `PLATFORM__API__SERVICE_ACCOUNT_ROLES` must list `platform/service-account` **before** the service identity
   first authenticates.

The hand-rolled client is replaced by `@itemis-solutions/platform-client-sdk` (openapi-generator
`typescript-fetch`: one shared `Configuration`, one `*Api` instance per tag); its `basePath`
comes from `VCAP_SERVICES` (the consumer CUPS), not a deploy variable.

---

## Rationale

The problem was never that {app} holds broad rights but the **credential's nature** and reach.
User-token-first fixes both at the root:

- **Least privilege.** Each call carries exactly that user's rights in their org — not an
  app-wide admin reach over every organization.
- **Attributable & ephemeral.** Per-user, JWKS-validated, short-lived tokens with refresh
  rotation — vs an anonymous, shared, permanent key.
- **No on-behalf trust problem.** User-context operations run *as* the user, not simulated by
  an admin token, so the `itemis-on-behalf-of-user-id` trust anchor disappears for them.
- **Consistency.** Matches the established user-service / admin-service split in ANALYZE.

The grant type is transparent to the resource server — it only ever sees the resulting JWT.

---

## Consequences

**Positive:** attributable, ephemeral, user-scoped authorization; blast radius per call =
one user's rights. No resource-server *code* change — only deployment-config (allow-list the
end-user OIDC `client_id`, set the audience). Retires the deprecated key.

**Accepted trade-offs / new dependencies:**

- **Plane-A work:** the login must capture, scope and refresh the user's access token (more
  than a static header).
- **External config:** the end-user OIDC `client_id` (and `{project_id}` as the audience) must
  be set on the deployed instance ({instance-config-location}) — not controllable from {app}'s
  repo.
- **Refresh window:** a token expiring mid-request before the callback refreshes can yield a
  transient `401` (proactive refresh mitigates).
- **Onboarding grant:** every new tenant organization must grant the service identity the
  `service` role — by naming it as `serviceAccountSubjectId` on `createOrganization` (PS ≥ 1.7.0),
  so the grant cannot fail after the organization exists — or user-less reads for that tenant fail
  closed.
- **Two keys to keep apart:** the admin key lives in the ops secret store, supplied per script
  run. The service module refuses a key whose minted token carries `platform/admin`, so a stale
  single-identity key fails loudly instead of keeping instance-wide access.

---

## Provisioning the machine identities

Only once {app} has user-less work — {IdP} steps (see the knowledge skill's
`references/idps/{idp}.md`). Create **two** identities; never one holding both roles (a token
carrying both stays admin, and its organization memberships are then inert):

| Identity (user name / display name) | {IdP} role | Key (deploy secret, never committed) | Used by |
| --- | --- | --- | --- |
| `svc-{app}-service` / {App} Service Identity | `platform/service-account` | `PLATFORM_SVC_KEY_JSON` — app + worker env | the runtime |
| `svc-{app}-admin` / {App} Admin Identity | `platform/admin` | `PLATFORM_ADMIN_KEY_JSON` — ops secret store only | ops scripts |

In GitLab CI/CD both keys are stored base64-encoded as `PLATFORM_{SVC,ADMIN}_KEY_B64`
(Protected, Masked) and decoded into the `*_KEY_JSON` variable (the service key by the deploy
script, the admin key by the preconfiguration job), since
GitLab cannot mask raw JSON. Each identity holds one key per stage, each scoped to the
environment of the jobs that use it, so a stage's key can be revoked or rotated on its own.

For each: create the machine user, attach a **private key** (JSON key), grant its role on the
platform-service project, and record its **`client_id`** (for ZITADEL machine users the User
Name — not the numeric user id) for the instance's `ALLOWED_CLIENT_IDS`. {IdP} service identities
are typically **org/instance-wide**, so one identity/key serves all stages; the allow-list is
still **per stage**.

`{project_id}` (the audience) is already required for the user-token scopes above — it is an
**instance-wide constant**, so one value for all stages.

---

## References

- `platform-service-integration-knowledge` skill — IdP-agnostic principles (B1/B2, claim contract)
- `analyze-backend` — reference pattern (user-token forwarding vs admin service token)
- Platform-Service wiki: Administrative and service-to-service access
- {IdP} docs — OIDC client + service identity / machine user provisioning
- {instance-config-location} — where the deployed instance's `allowed_client_ids` / `allowed_audiences` live
- {trigger reference — e.g. the MR/issue that prompted this decision}
