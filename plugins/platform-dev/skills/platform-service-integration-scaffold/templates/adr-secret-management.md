<!--
TEMPLATE — emitted by platform-service-integration-planning (primary trigger, alongside the
plan artifact) or instantiated by platform-service-integration-scaffold Phase 5 as the
idempotent fallback (only if planning wasn't used and no such ADR exists yet).
Save as: adr-{NNN}-secret-management.md in the project's ADR directory.
Replace placeholders: {NNN} {app} {YYYY-MM-DD} {trigger} {secret-prefix} {credential-list}
  ({secret-prefix}   = the app's secret-name namespace, e.g. `myapp` → `myapp-llm-api-key`)
  ({credential-list} = the per-tenant secrets the app holds today — LLM/OCR keys, IMAP
                       passwords, storage-provider secrets, …)
Set Status to Proposed until the migration ships. Translate to the project's ADR language if
it isn't English (e.g. curaibo's ADRs are German). Only relevant if the app stores per-tenant
secrets. curaibo's instance is the canonical worked example:
docs/architecture/adr-004-secret-management.md.
-->

# ADR-{NNN}: Per-tenant secrets in the itemis Platform Service secret store (not app-side crypto)

**Status:** Proposed
**Date:** {YYYY-MM-DD}
**Context:** {trigger — e.g. a security review of the app-side encryption of tenant credentials}

> **Scope note:** The IdP-agnostic Platform Service (PS) principles — the auth planes,
> the service-identity contract, the SDK — live in the `platform-service-integration-knowledge`
> skill (§ *Secret store*). This ADR records **{app}'s** concrete secret-store realization.

---

## Context

{app} stores per-tenant sensitive credentials ({credential-list}). {Describe the current
handling — e.g. app-side AES-256-GCM under a single global key, in the app's own DB columns.}
That makes {app} its own **crypto owner and secret store**: shared-key blast radius, no native
tenant isolation, no rotation/audit story, and the encrypted values sit in {app}'s DB.

- The PS provides **organization** and **resource secrets** (`SecretsService` in the SDK). An
  **organization secret belongs to exactly one PS organization** — and where org = tenant (the
  common model), that is natively tenant-scoped: no app-side crypto, no tenant key-derivation.
- {app} is already user-token-first integrated with the PS (see the auth ADR), so both auth
  planes are available.

---

## Decision

**Hold per-tenant secrets in the PS secret store as organization secrets**, behind a small
`SecretStore` seam — {app} is no longer a secret store or a crypto owner; secret *values* leave
its DB.

1. **`PlatformSecretStore` over `SecretsService`.** Resolve `tenantId → platform_org_id`,
   base64 the value. Call-sites (`get`/`set`/`delete`/`list`) don't know the backing store.
2. **Auth plane per operation, not per context.** **Reads (`get`/`list`) via the app's service
   identity (Plane B2)** — *even for user-triggered reads* — because on the end-user plane secret
   visibility follows the tenant's roles (the built-in `owner` reads every secret of the
   organization; `member`/`maintainer` could until platform-service #171), so any role change
   would change who sees plaintext credentials. Reading via the service identity **decouples
   secret visibility from end-user roles**. **Writes
   (`set`/`delete`) as the user**, from owner-triggered settings actions (PS checks
   `secrets:write`, which only the owner holds). This is the one deliberate deviation from
   user-token-first — secret **reads** only.
3. **No dev mock, no local fallback.** Local dev reads secrets from the **docker-compose PS**
   (which serves them from an in-container `local-file` backend — `PLATFORM__SECRET_STORE__TYPE=local-file`),
   so a file-based `LocalSecretStore` in the app is a redundant second store. With **one**
   implementation the seam needs no port — **plain functions** suffice unless a second backend
   is actually anticipated.
4. **Fail closed, cache on evidence.** On PS-unreachable, `get` returns a typed "credential
   unavailable" error — **never** a silent empty value. **No cache by default:** a PS read
   replaced a managed-DB read (both are network reads from managed cloud infra), so caching is
   an **observe-and-add** decision measured against the backing store's latency, not an on-spec
   default.
5. **Secret naming.** A config that is 1:1 with the tenant gets a **constant** name
   (`{secret-prefix}-llm-api-key`); a 1:N config encodes its id
   (`{secret-prefix}-imap-<mailboxId>-password`). Separator is `-` (PS URL paths accept only
   slug chars).
6. **Instance-side backend (once per stage).** The PS persists into a **managed secret store
   configured on the PS instance** (`PLATFORM__SECRET_STORE__*`; default `Noop` = every op
   fails) — one backend per stage, shared by all consuming apps, wired at PS-deploy time. The PS
   holds no secrets itself; it **forwards** to that store (STACKIT SM / Vault / …).
7. **Migration off app-side crypto.** One-shot re-write of existing `*_encrypted` values into PS
   secrets (read with the old key → `createOrUpdate`), then drop the columns, delete the
   encrypt/decrypt module, and remove its key env var (keep the old key only as a documented
   read-fallback until the migration runs; delete it and the script after).

---

## Rationale

- **No crypto owner, no key.** {app} holds no encryption key; secret values leave its DB, so a
  DB leak contains no credentials.
- **Native tenant isolation.** One org secret ↔ one PS organization ↔ one tenant — no HKDF
  salt tricks or per-tenant key derivation.
- **Central rotation/versioning/audit** at the PS, consistent with the rest of the PS
  integration, instead of a hand-rolled scheme.

---

## Consequences

**Positive:** {app} is no longer a secret store or crypto owner; native tenant isolation;
central rotation/audit; one fewer app-secret dependency; the `*_encrypted` columns are dropped.

**Accepted trade-offs / new dependencies:**

- **Runtime PS dependency on hot paths** (each read is a PS call) — mitigated by fail-closed
  behavior; a cache is added only on measured evidence.
- **The service identity (B2) is activated** for secret reads — add its `client_id` to the
  instance's `ALLOWED_CLIENT_IDS`; prefer a least-privilege `secrets:read` service role over
  full `platform/admin` once the deployed PS offers it.
- **Migration is one-way** (re-write + column drop); no automatic path back to app-side crypto.

**Not affected:** RLS / tenant context (unchanged); non-secret provider metadata (`provider`,
`endpoint_url`, `bucket_name`, …) stays in {app}'s DB — only the `*_encrypted` values move.

---

## References

- `platform-service-integration-knowledge` skill — § *Secret store* (auth plane per operation,
  instance-side backend wiring, hot-path/caching stance)
- curaibo `docs/architecture/adr-004-secret-management.md` — the canonical worked example
  (`src/lib/secrets/`)
- {trigger reference — e.g. the MR/issue that prompted this decision}
