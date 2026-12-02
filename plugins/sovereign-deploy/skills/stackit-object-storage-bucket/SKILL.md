---
name: stackit-object-storage-bucket
description: >-
  Provisions STACKIT Object Storage for a STACKIT project using the STACKIT CLI: enables
  the service, creates an S3 bucket (optionally with Object Lock / WORM), creates a
  credentials group, and issues an S3 access key / secret key. Credentials are either
  stored as a CUPS in a CF space (for seamless handoff to a CF app that consumes S3_*
  env vars) or printed for manual handoff. Run once per bucket/stage by a STACKIT
  project member. Sibling of stackit-postgres-flex-instance.
allowed-tools: ["Bash", "Read", "Edit", "Write"]
metadata:
  requires: >-
    shared-material
    stackit-cloud-foundry-knowledge
---

# STACKIT Object Storage Bucket

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Naming Conventions** and **Recommended Topology** sections to suggest defaults for bucket name, credentials-group name, and CF services space without asking the user when the values are unambiguous.

---

## Context

This skill provisions **STACKIT Object Storage** — an S3-compatible object store — at STACKIT project level. It is the storage sibling of the `stackit-postgres-flex-instance` skill. **Where the credential CUPS lives differs by ownership**, though: a Postgres *server* is shared infrastructure, so its admin CUPS sits in the singleton `services` space — but an object-storage **bucket is provisioned for one specific app**, so its S3 CUPS belongs in **that app's own space** (e.g. `myapp-live`), exactly like the per-app `*-db-operator` CUPS. Only put an S3 CUPS in a `services*` space when the bucket is genuinely shared across multiple apps.

**Who runs this:** A STACKIT **project**-scope `editor` (or `owner`) on the target project — that is the role carrying `postgres-flex.*`, `object-storage.*` and `secrets-manager.*`. An organization-scope "Editor" (`organization.member`) is a different role and provisions nothing; see **Known Gotchas**. An administrator grants it with the platform-operator shape of the `cloud-foundry-user-onboarding` skill. CF SpaceDevelopers do not need access to this skill.

**What it creates:**

- Object Storage enabled on the STACKIT project (idempotent — safe to re-run)
- An S3 bucket (idempotent by name), optionally with **Object Lock** for WORM/immutable storage
- A credentials group (idempotent by name)
- A fresh S3 **access key + secret key** inside that group (always issued — STACKIT only reveals the secret once)
- **By default**, a least-privilege **bucket policy** scoping the bucket to only this credentials group (Allow this group + Deny every other principal). Opt out with `--no-bucket-policy`.
- Optionally: a CUPS in the consuming app's CF space, holding `endpoint`, `accessKey`, `secretKey`, `bucket`, `region`. **Name it by space + role suffix:** `<space>-s3` for the main store, `<space>-s3-worm` for a WORM/audit store (matching the per-app `<space>-db-operator` convention). The `cf-s3-credentials.js` template (see App-side wiring) keys off exactly these `-s3` / `-s3-worm` suffixes.

**What it does NOT do:**

- Bind the CUPS to the app or restart it — the skill creates the CUPS and ships the `cf-s3-credentials.js` wiring template (App-side wiring section), but `cf bind-service` + `cf restart` are run against the actual app deployment
- Lifecycle policies, bucket versioning, or per-object retention tuning — configure those in the STACKIT portal afterward

**Relationship to the architecture:**

```text
STACKIT project
└── Object Storage (enabled)              ← this skill
    ├── bucket: myapp-live                ← this skill
    ├── bucket: myapp-worm (Object Lock)  ← this skill (--object-lock)
    └── credentials group → access/secret ← this skill
        └── CUPS <space>-s3 in the app's space ← this skill (optional CF handoff)
```

> ⚠️ **Credential scope — read before isolating stages.** By default, STACKIT Object Storage S3 credentials are **project-wide**: a credentials group's keys can read/write **every bucket in the STACKIT project**, not just the one created here. Scope them down with **[Bucket Policies](https://docs.stackit.cloud/products/storage/object-storage/how-tos/bucket-policies/)** — a policy names the credentials group as principal (`urn:sgws:identity::<acct>:group/<credentials-group-id>`, StorageGRID under the hood) and restricts it to specific buckets, prefixes, actions, and source IPs. Use **one credentials group per stage + a bucket policy per bucket** for least-privilege, individually-revocable keys; pair with `--expire-date` for rolling rotation. Hard isolation (separate billing/IAM) still requires **separate STACKIT projects** (see the graduation path in the architecture knowledge).
>
> ℹ️ **No keyless data plane.** The S3 data plane (PutObject/GetObject, SigV4) has **no STS / IRSA / managed-identity equivalent** on STACKIT — static access/secret keys are unavoidable, and Object Storage is not a CF service-broker offering. The realistic best practice is *platform-managed, scoped, rotatable* keys: inject via CUPS/`VCAP_SERVICES` (never hardcoded), scope via bucket policies, rotate via credential expiry. Only the **control plane** (the automation that runs this skill) can be keyless — via STACKIT service-account Workload Identity Federation or the key flow.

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
- [ ] STACKIT project ID available — find it in the STACKIT Portal under **Project → Settings**, or via `stackit project list`
- [ ] `jq` installed
- [ ] CF CLI v8 installed — **only needed** if storing credentials as a CUPS in CF

## Instructions

### Phase 0 — Gather Configuration

Ask the user for the following. Collect all answers before running anything.

**1. STACKIT project ID**
UUID, e.g. `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`. Run `stackit project list` if the user doesn't have it handy.

**2. Bucket name**
DNS-style, unique within the project. Suggested default: `<app>-<stage>` (e.g. `myapp-live`, `myapp-preview`). For a WORM/audit bucket use a `-worm` suffix (e.g. `myapp-worm`).

**3. Region**
`eu01` (Germany, default) or `eu02` (Austria). For DSGVO-sensitive workloads prefer `eu01` unless the user states otherwise. The S3 endpoint is derived as `https://object.storage.<region>.onstackit.cloud`.

**4. Object Lock (WORM)?**
Ask whether the bucket needs **Object Lock** (immutable, write-once-read-many — for audit logs, legally-retained documents). Object Lock **must be enabled at bucket creation** — it cannot be turned on later. Default: off for normal document buckets, on for `-worm` buckets.

> ⚠️ **Project-level prerequisite:** creating an Object-Lock bucket **requires the project's compliance lock to be enabled first** (`stackit object-storage compliance-lock lock`), otherwise bucket creation fails with `409 … "Project compliance lock must be enabled"`. This is a **project-wide** setting (it affects every app in the STACKIT project, not just this one) and, while reversible via `unlock` while unused, becomes effectively permanent once any object is under compliance retention. Treat enabling it as a deliberate governance decision — confirm with the project owners before running `compliance-lock lock`.

**5. Credentials group name**
Suggested default: `<bucket>-cg`. Each group yields independently-revocable keys. By default the script applies a least-privilege **bucket policy** that scopes the bucket to only this group (see the scope warning above) — pass `--no-bucket-policy` to skip it (acceptable in a single-app project where project-wide keys are fine). The CLI normally returns the group's principal URN; only if it doesn't, pass `--group-urn <urn>` to override (the URN's group segment is a short name, not the group UUID, so it cannot be assembled — read it from `stackit object-storage credentials-group list`). Otherwise the script prints the policy + command instead of risking a lock-out.

**6. Credential expiry (optional)**
RFC3339 timestamp (e.g. `2027-01-01T00:00:00Z`), or none for non-expiring keys.

**7. Credentials handoff**

Ask the user:
> "After provisioning, should I store the S3 credentials as a CUPS in a CF space (so the app's `cf-start.js` can read them automatically), or just print them for manual handoff?"

- **CUPS:** ask for CF API endpoint, CF org name, and the **consuming app's space** (e.g. `myapp-live`) — *not* a `services` space, unless the bucket is shared across apps. Name the CUPS `<space>-s3` (main) or `<space>-s3-worm` (WORM), so it sits next to the app's `<space>-db-operator` CUPS and the `cf-s3-credentials.js` template can resolve it by suffix.
- **Print:** no further input needed — the script prints the `S3_*` env-var block.

### Phase 1 — Run Setup Script

**Step 1a — Verify STACKIT auth**

```bash
stackit auth get-access-token
```

If not authenticated: `stackit auth login` — guide the user through the browser flow.

**Step 1b — Run the script**

```bash
# Main bucket, CUPS handed off to the CONSUMING APP's space (e.g. myapp-live):
bash <skill-dir>/scripts/setup-stackit-object-storage-bucket.sh \
  --project-id        "<PROJECT_ID>"   \
  --bucket            "<app>-<stage>"  \
  --region            "eu01"           \
  --credentials-group "<app>-<stage>-cg" \
  --cf-api            "<CF_API>"       \
  --cf-org            "<CF_ORG>"       \
  --cf-space          "<app>-<stage>"  \
  --cups-name         "<app>-<stage>-s3"

# WORM bucket — same app space, "-s3-worm" CUPS suffix.
# NOTE: --object-lock requires the project compliance lock to be enabled first
# (see the Object Lock prerequisite). Omit it for a plain bucket.
bash <skill-dir>/scripts/setup-stackit-object-storage-bucket.sh \
  --project-id        "<PROJECT_ID>"        \
  --bucket            "<app>-worm-<stage>"  \
  --region            "eu01"                \
  --object-lock                             \
  --credentials-group "<app>-worm-<stage>-cg" \
  --cf-api            "<CF_API>"            \
  --cf-org            "<CF_ORG>"            \
  --cf-space          "<app>-<stage>"       \
  --cups-name         "<app>-<stage>-s3-worm"
```

The script will:

- Verify STACKIT auth
- Enable Object Storage on the project (idempotent)
- Create the bucket if it doesn't already exist (idempotent by name; `--object-lock` only honored at creation)
- Create the credentials group if it doesn't already exist (idempotent by name)
- Issue a **fresh** S3 access key + secret key in the group (always — the secret is shown only once)
- Unless `--no-bucket-policy`: apply (or print, if the URN/tool is unavailable) a least-privilege bucket policy scoping the bucket to this group
- If `--cf-api/org/space` are provided: create or update a CUPS named `<cups-name>` (default `<bucket>-s3`) holding `endpoint`, `accessKey`, `secretKey`, `bucket`, `region`
- Otherwise: print the `S3_*` env-var block to stdout

### Phase 2 — Verify

```bash
stackit object-storage bucket list --project-id "<PROJECT_ID>" --region "<REGION>" \
  --output-format json | jq -r '.[].name'
```

Should list `<BUCKET>`.

If CUPS was created:

```bash
cf target -o "<CF_ORG>" -s "<CF_SPACE>"
cf service "<CUPS_NAME>"
```

### Phase 3 — App-side wiring (`cf-start.js`)

The app consumes object storage through an env-var contract. Rather than hand-set these, ship the **[`cf-s3-credentials.js`](templates/cf-s3-credentials.js)** template so the bound CUPS are mapped at start-up — the object-storage analog to how `cloud-foundry-postgres-database` ships `cf-start.js`/`cf-migrate.js`.

**Env-var contract** (what the template sets):

```text
# from the *-s3 CUPS:
S3_ENDPOINT, S3_ACCESS_KEY, S3_SECRET_KEY, S3_BUCKET_NAME, S3_REGION
# from the *-s3-worm CUPS (worm-storage layer):
S3_WORM_ENDPOINT, S3_WORM_ACCESS_KEY, S3_WORM_SECRET_KEY, S3_WORM_BUCKET_NAME
```

**Wire it in (run against the app's repo + deployment):**

1. Copy the template into the app: `cp <skill-dir>/templates/cf-s3-credentials.js <app>/scripts/cf-s3-credentials.js`
2. Call it from `scripts/cf-start.js`, after the DB block and before `require('../server.js')`:

   ```js
   require('./cf-s3-credentials')();   // maps *-s3 / *-s3-worm CUPS → S3_* / S3_WORM_*
   ```

3. Bind the CUPS to the app and restart it:

   ```bash
   cf target -o "<CF_ORG>" -s "<app>-<stage>"
   cf bind-service "<app>" "<app>-<stage>-s3"
   cf bind-service "<app>" "<app>-<stage>-s3-worm"   # if a WORM bucket exists
   cf restart "<app>"   # starts the existing droplet with the new VCAP_SERVICES
   ```

   A restart is enough because `cf-s3-credentials.js` reads `VCAP_SERVICES` at start-up; restage only if the build consumes the credentials.

> The template resolves CUPS by **name suffix** (`-s3` → main, `-s3-worm` → WORM). Keep the worm CUPS on the `-s3-worm` suffix — a worm CUPS that also ends in `-s3` (e.g. `…-worm-s3`) would be ambiguous with the main one.

**Where the app uses this** (for reference when scoping): the configurable storage-provider abstraction (`src/lib/storage/`, `s3_compatible` / env-S3 providers), the background worker (`worker/lib/worker-storage.ts`), and the WORM/audit path (`src/lib/storage/worm-storage.ts`) — covering document uploads, e-mail-attachment ingestion, AI-extraction artifacts, generated documents/exports, DSGVO data-portability exports, OnlyOffice round-trips, and immutable approval/audit records.

**Rotation:** `cf update-user-provided-service <space>-s3 -p '{…}'` then `cf restart <app>` — no code change, no restage.

## Loop Exit Conditions

- ✅ `stackit object-storage bucket list` shows `<BUCKET>`
- ✅ S3 credentials printed or CUPS visible in the CF space
- ❌ `object storage is not enabled` → the `enable` step failed; re-run, or enable in the STACKIT portal
- ❌ `bucket already exists` for a name you don't own → bucket names are unique within the project; pick another
- ❌ `--object-lock` requested but bucket pre-existed → Object Lock can't be added later; recreate the bucket or accept no WORM
- ❌ Secret key not captured → STACKIT reveals it only once; delete the credential and issue a new one
- ❌ Same error repeats 3+ times → explain and suggest manual provisioning via the STACKIT portal

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `403` / `permission denied` on every provisioning call, though the portal shows the person as "Editor" | The grant was made at **organization** scope. `organization.member` is the org-scope "Editor" and carries ~28 org-object permissions — billing, network-area reads, `resource-manager.project.create` — and **no service permissions at all** | Grant at **project** scope instead: `stackit project member add <email> --project-id <ID> --role editor`. Check what a role really carries rather than trusting its label: `stackit project role list --project-id <ID> --output-format json \| jq -r '.items[] \| select(.name=="editor") \| .permissions[].name'` |
| Removing one role from a subject wipes their whole membership | Removal cascades along the modern/companion pairing. Removing a **companion** (`project.admin`, `project.member`, `project.auditor`) takes the **modern role** it belongs to with it — removing `project.admin` from an `owner` leaves them with nothing | Only ever remove the **modern** role (`owner` / `editor` / `reader`); that takes its companions and nothing else. Restore by re-adding the modern role — the companions come back with it |
| `subject must be part of the same organization as the resource` when granting a project role | Organization membership is a **prerequisite** for any project-scope role. Dropping someone's last org role silently makes every future project grant fail | Grant org first, then project: `stackit organization member add <email> --organization-id <ID> --role organization.viewer`, then `stackit project member add … --role editor`. `organization.viewer` (4 permissions) is enough — the provisioning permissions all ride on the project role |
| Legacy roles (`project.admin`, `project.owner`, `project.member`, `organization.admin`, `organization.owner`) keep reappearing | They are **auto-attached companions**, not stale leftovers: granting `owner` re-creates `project.admin` + `project.owner`, granting `editor` re-creates `project.member` | Leave them. They carry nothing the modern role lacks (verified by set comparison: 0 permissions missing either way) and cannot be removed independently |
| `subject has memberships on child resources. delete them first, or use the force option` | An org-scope role cannot be removed while the subject holds project- or instance-scope memberships | Enumerate the children before reaching for `--force` — the message names them (project, and e.g. `secrets-manager.instance <id>`). `--force` removes *all* of them, which usually includes access you meant to keep |
| `token invalid` or `auth required` | STACKIT session expired | `stackit auth login` |
| `403` / `SignatureDoesNotMatch` from S3 client | AWS SDK v3 sends checksum/trailer headers some S3 backends reject | Set `forcePathStyle: true` and `requestChecksumCalculation: 'WHEN_REQUIRED'` on the client (the app's `s3-compatible-provider` already does this) |
| App reaches bucket but every key 404s | Stage buckets mixed up (live vs preview share project-wide creds) | Verify `S3_BUCKET_NAME` per stage — creds are project-wide, the bucket name is what isolates data |
| `AccessDenied` for everyone after applying a policy | A wrong principal in the `Deny`/`NotPrincipal` statement locked out the bucket | Overwrite the bucket policy from the STACKIT portal (the project/root identity is not bound by the Deny); re-run with the correct `--group-urn` |
| Bucket policy printed instead of applied | Group URN not resolved, or no `aws`/`s3cmd` on PATH | Re-run with `--group-urn`, install `aws` CLI or `s3cmd`, or apply the printed policy via the portal |
| `put-bucket-policy` silently fails on Windows | A native `aws.exe` can't resolve a POSIX `file:///tmp/...` path | The script passes the policy **inline** (`--policy "$JSON"`) to avoid this; if applying by hand on Windows, do the same |
| `409 … "Project compliance lock must be enabled"` on `--object-lock` | Object-Lock buckets require the project-level compliance lock | Enable it (`stackit object-storage compliance-lock lock`) — a deliberate project-wide governance decision; see the Object Lock prerequisite above |
| Secret key lost after creation | STACKIT shows the secret only at creation | Issue a new credential in the group; revoke the old one |
| Object Lock not active on an existing bucket | Object Lock is creation-time only | Recreate the bucket with `--object-lock` and migrate objects |
| CUPS creation fails with `org not found` | CF CLI not targeted | Re-run with `--cf-passcode <CF_PASSCODE>` to log in via SSO |
| `endpoint host` differs from the derived default | Region/endpoint naming changed | Confirm the host in the STACKIT portal (bucket → connection details) and override `S3_ENDPOINT` |
