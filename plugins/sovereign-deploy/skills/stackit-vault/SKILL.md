---
name: stackit-vault
description: >-
  Provisions STACKIT Secrets Manager — the managed HashiCorp Vault KV v2-compatible
  secret store on STACKIT — using the STACKIT CLI: creates an instance (one per
  environment for credential isolation), issues a UserPass user (write by default),
  derives the KV v2 connection tuple (url, mount, username, password), and either writes
  the UserPass into caller-named CI/CD variables or prints it. A PURE PROVISIONER: it is
  agnostic to the consumer. Mapping the tuple onto a consumer's config (e.g. the
  Platform Service's vault-kv backend) belongs to that consumer's integration skill.
  Sibling of stackit-object-storage-bucket and stackit-postgres-flex-instance. Use when
  a Vault KV v2 consumer needs a real secret store on STACKIT.
allowed-tools: ["Bash", "Read", "Edit", "Write"]
metadata:
  requires: >-
    shared-material
    stackit-cloud-foundry-knowledge
---

# STACKIT Vault (Secrets Manager)

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use its **Naming Conventions → Per-stage shared-services tier** (*Secrets Manager instance*)
to suggest a default instance name without asking when the value is unambiguous.

---

## Context

**STACKIT Secrets Manager is "HashiCorp Vault on STACKIT"** — a managed secret store that
exposes a **Vault KV v2-compatible REST API** at `https://prod.sm.<region>.stackit.cloud`
and authenticates via **UserPass only**. It is the secrets sibling of
`stackit-object-storage-bucket` (S3) and `stackit-postgres-flex-instance` (Postgres).

**This skill is a pure provisioner** — like `stackit-postgres-flex-instance`, which
provisions the Postgres *server* and hands off admin credentials for a *separate* skill to
wire the consumer. It provisions the STACKIT resource and outputs a **connection tuple**
(`url`, `mount`, `username`, `password`); it does **not** know or configure any consumer.

> **Separation of concerns.** Mapping the tuple onto a consumer's config is the **consumer's**
> job, not this skill's — because the same STACKIT SM instance can back different consumers,
> and the same consumer can be backed by non-STACKIT KV stores (self-hosted Vault, OpenBao,
> HCP Vault). For the **Platform Service (PS)**, the mapping onto
> `PLATFORM__SECRET_STORE__*` — plus the `--features vault` image prerequisite and the
> preview-first rollout — lives in `platform-service-integration-scaffold` (Phase 3·B2-secrets)
> and `platform-service-integration-knowledge` (§ *Secret store*). Those PS facts are
> deliberately kept **out** of this cloud provisioner.

```text
STACKIT project
└── Secrets Manager
    ├── instance: platform-secrets-preview   ← this skill (one per environment)
    │   └── UserPass user (write)            ← this skill
    └── instance: platform-secrets-live      ← this skill
        └── UserPass user (write)            ← this skill
              │  connection tuple (url, mount, username, password)
              ▼
        consumer's integration skill  →  maps onto the consumer's config
        (Platform Service: platform-service-integration-scaffold → PLATFORM__SECRET_STORE__*)
```

**Who runs this:** a STACKIT **project**-scope `editor` (or `owner`) on the target project — that
is the role carrying `secrets-manager.*` (and `postgres-flex.*`, `object-storage.*`). An
organization-scope "Editor" (`organization.member`) is a different role and provisions nothing;
see **Known Gotchas**. An administrator grants it with the
platform-operator shape of the `cloud-foundry-user-onboarding` skill.

**What it creates (per instance):**

- A Secrets Manager **instance** (idempotent by `--name`); its **id is the KV v2 mount**.
- A **UserPass user** (write by default; `--read-only` to override). Always issued fresh —
  STACKIT reveals the password only once.
- Handoff: the **connection tuple** printed, and — with `--gitlab-project` + `--username-var`/
  `--password-var` — the UserPass written into **caller-named** Protected+Masked CI/CD vars.

**What it does NOT do:**

- Configure or redeploy any consumer, or emit any consumer-specific config. It prints the
  tuple; the consumer's integration skill maps it.
- Manage individual secrets — the consumer owns the KV paths.

> ⚠️ **One instance per environment — no path-level ACL.** A STACKIT SM UserPass user has
> **engine-wide** access (the whole instance). There is no per-path ACL, so isolating
> environments (preview must not read prod credentials) requires a **separate instance per
> environment** — run this skill once per instance with a distinct `--name`. This mirrors
> object-storage's "true isolation needs separate projects/instances" and Postgres's per-stage
> operator split.

> ⚠️ **Most consumers need a write user.** The user is created **write** by default. Pass
> `--read-only` only for a genuinely read-only consumer. (The Platform Service creates/updates/
> deletes secrets, so it needs write.)

---

## Prerequisites

Confirm before starting:

- [ ] STACKIT CLI installed: `stackit --version`

  **Prefer the official package manager.** It puts the binary on `PATH`, verifies the download hash, and makes upgrades a single command. The failure it avoids is two copies shadowing each other on `PATH`, where the stale one wins and every version check silently lies.

  **Windows — [Scoop](https://scoop.sh/).** `stackit` is in the official `main` bucket with `autoupdate` tracking upstream releases. Detect Scoop first and install it if absent:

  ```powershell
  if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
    Invoke-RestMethod -Uri https://get.scoop.sh | Invoke-Expression
  }
  scoop install stackit      # upgrades later: scoop update stackit
  ```

  > **winget and Chocolatey carry no STACKIT package** (verified 2026-08-31). Scoop is the route STACKIT documents for Windows — do not send people to a manual download because winget came up empty.

  **macOS — Homebrew:**

  ```bash
  brew tap stackitcloud/tap
  brew install --cask stackitcloud/tap/stackit
  ```

  **Linux —** APT, DNF/YUM/Zypper, Snap, and Nix are all supported upstream; see [INSTALLATION.md](https://github.com/stackitcloud/stackit-cli/blob/main/INSTALLATION.md).

  **Fallback, when a package manager is unavailable or unwanted.** The provided scripts download the latest release and verify its SHA-256 checksum before extracting. They install to `$env:USERPROFILE\bin` (Windows) or `~/.local/bin` (Linux/macOS) and **do not add either to `PATH`** — add it yourself, ahead of any pre-existing copy, or the install has no visible effect. See [`../shared-material/scripts/install-stackit-cli.ps1`](../shared-material/scripts/install-stackit-cli.ps1) and [`../shared-material/scripts/install-stackit-cli.sh`](../shared-material/scripts/install-stackit-cli.sh), owned by the `stackit-postgres-flex-instance` skill.

  ```powershell
  powershell.exe -ExecutionPolicy Bypass -File "<skill-dir>\..\shared-material\scripts\install-stackit-cli.ps1"
  ```

  ```bash
  bash <skill-dir>/../shared-material/scripts/install-stackit-cli.sh
  ```

- [ ] STACKIT CLI authenticated: `stackit auth get-access-token` (if not: `stackit auth login`)
- [ ] STACKIT project ID available — STACKIT Portal → **Project → Settings**, or `stackit project list`
- [ ] `jq` installed
- [ ] `glab` installed + authenticated — **only** if writing the UserPass into CI/CD variables

---

## Instructions

### Phase 0 — Gather configuration

Collect all answers before running anything.

**1. STACKIT project ID** — UUID; `stackit project list` if not handy.

**2. Instance name(s)** — provision **one instance per environment** (see isolation note);
suggested default `<consumer>-secrets-<env>` (e.g. `platform-secrets-preview`).

**3. Region** — `eu01` (Germany, default). Secrets Manager availability is region-limited; the
API host is derived `https://prod.sm.<region>.stackit.cloud` but the script reads the
instance's own API URL from `describe` when present. Prefer `eu01` for DSGVO workloads.

**4. Handoff** — ask:
> "Should I write the UserPass into a GitLab project's CI/CD variables (Protected+Masked), or
> just print the connection tuple for the consumer's integration step?"

- **CI vars:** ask for the **GitLab project** (`<CONSUMER_CI_PROJECT>` in the examples — where
  the consumer reads its CI/CD vars; e.g. the deployment repository
  `<group>/<project>-cf-infra`) and the **variable names the consumer
  expects** (caller-supplied — the consumer's integration skill knows these; e.g. for the
  Platform Service, `PLATFORM__SECRET_STORE__AUTH__USERNAME_PREVIEW` / `…__PASSWORD_PREVIEW`).
- **Print:** no further input.

### Phase 1 — Run the setup script

```bash
# Verify STACKIT auth first (guide through `stackit auth login` if needed):
stackit auth get-access-token >/dev/null

# Preview instance; UserPass written into the consumer's CF-infra repo under the names it expects:
bash <skill-dir>/scripts/setup-stackit-vault.sh \
  --project-id     "<PROJECT_ID>"                                  \
  --name           "platform-secrets-preview"                      \
  --region         "eu01"                                          \
  --gitlab-project "<CONSUMER_CI_PROJECT>" \
  --username-var   "PLATFORM__SECRET_STORE__AUTH__USERNAME_PREVIEW" \
  --password-var   "PLATFORM__SECRET_STORE__AUTH__PASSWORD_PREVIEW"

# Live instance — separate instance, LIVE-suffixed var names:
bash <skill-dir>/scripts/setup-stackit-vault.sh \
  --project-id     "<PROJECT_ID>"                                  \
  --name           "platform-secrets-live"                         \
  --region         "eu01"                                          \
  --gitlab-project "<CONSUMER_CI_PROJECT>" \
  --username-var   "PLATFORM__SECRET_STORE__AUTH__USERNAME_LIVE"    \
  --password-var   "PLATFORM__SECRET_STORE__AUTH__PASSWORD_LIVE"
```

The script: verifies auth → reuses/creates the instance (id = mount) → creates a UserPass user
(write by default; password shown once) → derives the base URL → (with `--gitlab-project`) sets
the two caller-named CI/CD vars Protected+Masked → prints the connection tuple. **Capture the
printed password** — STACKIT never shows it again. The variable *names* are chosen by the
consumer's integration skill; this provisioner just fills them.

### Phase 2 — Verify the resource

```bash
stackit secrets-manager instance list --project-id "<PROJECT_ID>" --region "<REGION>" \
  -o json | jq -r '.[].name'          # → lists <NAME>
```

If CI vars were written, confirm they exist (`glab variable list -R <project> | grep SECRET_STORE__AUTH`).

**Hand off** the connection tuple (and note which CI vars hold the UserPass) to the consumer's
integration skill — for the Platform Service, `platform-service-integration-scaffold`
(Phase 3·B2-secrets) does the `PLATFORM__SECRET_STORE__*` wiring, the `--features vault` check,
and the preview-first rollout + verification. This provisioner's job ends at the tuple.

---

## Loop Exit Conditions

- ✅ `stackit secrets-manager instance list` shows `<NAME>`; a user (write unless `--read-only`) exists
- ✅ UserPass captured (printed once) — stored in the caller-named CI/CD vars, or handed off
- ✅ Connection tuple (url, mount, username, password) delivered to the consumer's integration step
- ✅ A **separate instance per environment** where isolation is required
- ❌ Password lost → STACKIT shows it once; create a new user, update the CI var
- ❌ Same STACKIT error 3+ times → explain and suggest provisioning via the STACKIT portal

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `403` / `permission denied` on every provisioning call, though the portal shows the person as "Editor" | The grant was made at **organization** scope. `organization.member` is the org-scope "Editor" and carries ~28 org-object permissions — billing, network-area reads, `resource-manager.project.create` — and **no service permissions at all** | Grant at **project** scope instead: `stackit project member add <email> --project-id <ID> --role editor`. Check what a role really carries rather than trusting its label: `stackit project role list --project-id <ID> --output-format json \| jq -r '.items[] \| select(.name=="editor") \| .permissions[].name'` |
| Removing one role from a subject wipes their whole membership | Removal cascades along the modern/companion pairing. Removing a **companion** (`project.admin`, `project.member`, `project.auditor`) takes the **modern role** it belongs to with it — removing `project.admin` from an `owner` leaves them with nothing | Only ever remove the **modern** role (`owner` / `editor` / `reader`); that takes its companions and nothing else. Restore by re-adding the modern role — the companions come back with it |
| `subject must be part of the same organization as the resource` when granting a project role | Organization membership is a **prerequisite** for any project-scope role. Dropping someone's last org role silently makes every future project grant fail | Grant org first, then project: `stackit organization member add <email> --organization-id <ID> --role organization.viewer`, then `stackit project member add … --role editor`. `organization.viewer` (4 permissions) is enough — the provisioning permissions all ride on the project role |
| Legacy roles (`project.admin`, `project.owner`, `project.member`, `organization.admin`, `organization.owner`) keep reappearing | They are **auto-attached companions**, not stale leftovers: granting `owner` re-creates `project.admin` + `project.owner`, granting `editor` re-creates `project.member` | Leave them. They carry nothing the modern role lacks (verified by set comparison: 0 permissions missing either way) and cannot be removed independently |
| `subject has memberships on child resources. delete them first, or use the force option` | An org-scope role cannot be removed while the subject holds project- or instance-scope memberships | Enumerate the children before reaching for `--force` — the message names them (project, and e.g. `secrets-manager.instance <id>`). `--force` removes *all* of them, which usually includes access you meant to keep |
| `user create` returned no password | Parsed the wrong JSON field, or STACKIT changed the shape | The script prints the raw response — read `username`/`password` from it and set the vars manually |
| Preview reads/writes prod secrets (or vice-versa) | One shared instance used for multiple environments (no path-level ACL) | Provision a **separate instance per environment** — a UserPass user is engine-wide |
| Consumer can read but not write | User created `--read-only` | Recreate the user without `--read-only`; update the CI var |
| Masked CI/CD var rejected by GitLab | Generated password contains a character GitLab's mask rules reject | Re-issue the user until the password is mask-compatible, or store Protected-but-unmasked as a last resort |
| `token invalid` / `auth required` (STACKIT) | STACKIT session expired | `stackit auth login` |
| API host differs from `https://prod.sm.<region>.stackit.cloud` | Region/endpoint naming changed, or SM not offered in that region | Read the host from `stackit secrets-manager instance describe … -o json` (portal → instance) and hand it off as the tuple's `url` |

## References

- STACKIT Secrets Manager — [CLI & API how-tos](https://docs.stackit.cloud/products/security/secrets-manager/how-tos/cli-and-api/) (KV v2 REST API, UserPass)
- **Consumer wiring (Platform Service):** `platform-service-integration-scaffold` (Phase 3·B2-secrets)
  + `platform-service-integration-knowledge` (§ *Secret store*) — maps the tuple onto
  `PLATFORM__SECRET_STORE__*`, owns the `--features vault` prerequisite + preview-first rollout
- Sibling STACKIT skills: `stackit-object-storage-bucket`, `stackit-postgres-flex-instance`
- `stackit-cloud-foundry-knowledge` — naming conventions + topology
