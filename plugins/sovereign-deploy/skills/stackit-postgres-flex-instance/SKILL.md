---
name: stackit-postgres-flex-instance
description: >-
  Provisions a new STACKIT Postgres Flex server instance at STACKIT project level using
  the STACKIT CLI. Run once per project (or per environment tier) by a STACKIT project
  member. The resulting server is shared across all CF orgs, spaces, and apps in the
  project. Admin credentials are either stored as a CUPS in a CF services space (for
  seamless handoff to the cloud-foundry-postgres-database skill) or printed for manual
  handoff.
allowed-tools: ["Bash", "Read", "Edit", "Write"]
metadata:
  requires: >-
    shared-material
    stackit-cloud-foundry-knowledge
---

# STACKIT Postgres Flex Instance

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Naming Conventions** and **Recommended Topology** sections to suggest defaults for instance name, admin username, and CF services space without asking the user when the values are unambiguous.

---

## Context

This skill provisions a **STACKIT Postgres Flex server instance** at STACKIT project level — the correct level for shared infrastructure that serves multiple CF orgs, spaces, and apps. It is the prerequisite for per-space database and user provisioning inside the server, which is a separate step.

**Who runs this:** A STACKIT **project**-scope `editor` (or `owner`) on the target project — that is the role carrying `postgres-flex.*`, `object-storage.*` and `secrets-manager.*`. An organization-scope "Editor" (`organization.member`) is a different role and provisions nothing; see **Known Gotchas**. An administrator grants it with the platform-operator shape of the `cloud-foundry-user-onboarding` skill. CF SpaceDevelopers do not need access to this skill.

**What it creates:**

- A STACKIT Postgres Flex server instance in the specified STACKIT project
- A fresh admin password (always reset on run for a clean credential state)
- Optionally: a CUPS named `<instance-name>-admin` in a CF services space, for the per-space database provisioning to consume without manual credential handoff

**What it does NOT do:**

- Create individual databases or app users — that is the per-space database provisioning (the `cloud-foundry-postgres-database` skill, when installed)
- Bind anything to CF apps

**Relationship to the architecture:**

```text
STACKIT project
└── Postgres Flex server instance  ← this skill
    ├── nova_live DB               ← cloud-foundry-postgres-database skill
    │   ├── nova_live_operator user
    │   └── nova_live_migrator user
    └── nova_preview DB
        ├── nova_preview_operator user
        └── nova_preview_migrator user
```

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

  **Fallback, when a package manager is unavailable or unwanted.** The provided scripts download the latest release and verify its SHA-256 checksum before extracting. They install to `$env:USERPROFILE\bin` (Windows) or `~/.local/bin` (Linux/macOS) and **do not add either to `PATH`** — add it yourself, ahead of any pre-existing copy, or the install has no visible effect. See [`../shared-material/scripts/install-stackit-cli.ps1`](../shared-material/scripts/install-stackit-cli.ps1) and [`../shared-material/scripts/install-stackit-cli.sh`](../shared-material/scripts/install-stackit-cli.sh). **This skill owns the installer**; it lives in `shared-material/scripts/` because `stackit-object-storage-bucket` and `stackit-vault` run the same one. Change it here — the other two invoke this file rather than a copy of it.

  ```powershell
  powershell.exe -ExecutionPolicy Bypass -File "<skill-dir>\..\shared-material\scripts\install-stackit-cli.ps1"
  ```

  ```bash
  bash <skill-dir>/../shared-material/scripts/install-stackit-cli.sh
  ```

- [ ] STACKIT CLI authenticated: `stackit auth get-access-token` (if not: `stackit auth login`)
- [ ] STACKIT project ID available — find it in the STACKIT Portal under **Project → Settings**, or via `stackit project list`
- [ ] `jq` installed
- [ ] CF CLI v8 installed — **only needed** if storing admin credentials as a CUPS in CF

## Instructions

### Phase 0 — Gather Configuration

Ask the user for the following. Collect all answers before running anything.

**1. STACKIT project ID**
UUID, e.g. `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`. Run `stackit project list` if the user doesn't have it handy.

**2. Instance name**
Suggested default: `<project-name>-postgres-flex`. Confirm or let the user override.

**3. Admin username**
Suggested default: `<project-name>-admin`. Must not be a reserved name (e.g. `admin`, `postgres`, `stackit`).

> **Naming convention:** instance name, admin username, and CUPS name should share the same prefix derived from the STACKIT project name. For a project called `accelerator`:
>
> - Instance: `accelerator-postgres-flex`
> - Admin user: `accelerator-admin`
> - CUPS: `accelerator-postgres-flex-admin`

**4. Profile**
`production` or `development`:

- **development** — 1 replica, 10 GB storage; suitable for preview and sandbox environments. The ACL is measured, never defaulted (see §6) — a development instance sits on the same public endpoint as a production one
- **production** — 3 replicas, larger storage; recommend configuring PgBouncer in the STACKIT portal after provisioning

**4. Postgres version**
Default: latest available. Run the following to see what versions are available:

```bash
stackit postgresflex options \
  --project-id "<PROJECT_ID>" \
  --versions \
  --output-format json | jq -r '.versions[]'
```

**5. Storage size (GB)**
Default: `10` for development. Ask for production; `50` is a reasonable starting point.

**6. ACL (CIDR allowlist)**
Comma-separated CIDR blocks that may connect to the instance. **There is no safe default — measure it.**

A Postgres Flex instance is published on a public FQDN (`<instance-uuid>.postgresql.<region>.onstackit.cloud`) that resolves to a routable address from anywhere on the Internet. The ACL is the *only* network boundary in front of the database, and it is enforced at the network layer — a blocked source sees the TCP connect fail, not an auth error. Never provision with `0.0.0.0/0`; that leaves the password as the sole protection.

> [!WARNING]
> Do **not** copy CIDRs out of STACKIT's documentation. The `acl` block in the "Manage \<product\> Flex with Cloud Foundry" how-tos (`193.148.160.0/19`, `45.129.40.0/21`) is introduced as *"an example for a minimum set of configuration elements"* — it is not a published egress list. Those are real STACKIT ranges, which is what makes the mistake convincing, but they do not necessarily contain the egress of the foundation you are targeting. Applying them unverified cuts every CF app off from its database.

Measure the foundation's actual egress instead, from any started app on it:

```bash
# Repeat a few times, and sample both web and worker processes, to reveal a NAT pool
cf ssh <app> -c "curl -s https://ifconfig.me/ip; echo"
cf ssh <app> --process worker -c "curl -s https://ifconfig.me/ip; echo"
```

Then widen the observed address to its registered block and allowlist that:

```bash
curl -s "https://rdap.db.ripe.net/ip/<OBSERVED_IP>" | jq -r '.handle'
```

**Scope — measure per foundation, not per space or per org.** The egress NAT belongs to the CF *foundation*: the installation behind one API endpoint (e.g. `api.system.01.cf.eu01.stackit.cloud`, where `01` is the foundation and `eu01` the region). Orgs and spaces are tenancy layers above it, so a single CIDR covers every org, space, and stage on that endpoint. Confirm by sampling an app in each space that will use the instance, then re-measure whenever the API endpoint changes. The NAT address is not contractually stable — treat it as observed state, not a constant.

**7. Flavor (CPU / RAM)**
List available flavors and ask the user to pick one:

```bash
stackit postgresflex options \
  --project-id "<PROJECT_ID>" \
  --flavors \
  --output-format json \
  | jq -r '.flavors[] | "\(.id)  \(.cpu) vCPU  \(.memory) GB RAM"'
```

Suggested defaults:

- development: smallest available (e.g. `2.4` — 2 vCPU / 4 GB RAM)
- production: at least 2 vCPU / 4 GB RAM

**8. Admin credentials handoff**

Ask the user:
> "After provisioning, should I store the admin credentials as a CUPS in a CF services space (so the per-space database provisioning can read them automatically), or just print them for manual handoff?"

- **CUPS:** ask for CF API endpoint, CF org name, and CF services space name
- **Print:** no further input needed

### Phase 1 — Run Setup Script

**Step 1a — Verify STACKIT auth**

```bash
stackit auth get-access-token
```

If not authenticated: `stackit auth login` — guide the user through the browser flow.

**Step 1b — Run the script**

```bash
# Without CUPS handoff — print admin credentials:
bash <skill-dir>/scripts/setup-stackit-postgres-flex-instance.sh \
  --project-id     "<PROJECT_ID>"            \
  --name           "<INSTANCE_NAME>"         \
  --admin-username "<PROJECT_NAME>-admin"    \
  --flavor-id      "<FLAVOR_ID>"             \
  --storage-gb     "<STORAGE_GB>"            \
  --pg-version     "<PG_VERSION>"            \
  --profile        "<production|development>" \
  --acl            "<CIDR>[,<CIDR>]"

# With CUPS handoff to a CF services space (add --cf-passcode if not already logged in):
bash <skill-dir>/scripts/setup-stackit-postgres-flex-instance.sh \
  --project-id        "<PROJECT_ID>"            \
  --name              "<INSTANCE_NAME>"         \
  --admin-username    "<PROJECT_NAME>-admin"    \
  --flavor-id         "<FLAVOR_ID>"             \
  --storage-gb        "<STORAGE_GB>"            \
  --pg-version        "<PG_VERSION>"            \
  --profile           "<production|development>" \
  --acl               "<CIDR>[,<CIDR>]"        \
  --cf-api            "<CF_API>"               \
  --cf-org            "<CF_ORG>"               \
  --cf-services-space "<CF_SERVICES_SPACE>"    \
  --cf-passcode       "<CF_PASSCODE>"
```

The script will:

- Verify STACKIT auth
- Create the Postgres Flex instance if it doesn't already exist (idempotent by name)
- Wait for the instance to reach `Ready` status
- Create or reset the admin user (`--admin-username`), always generating a fresh password
- If `--cf-api/org/services-space` are provided: create or update a CUPS named `<instance-name>-admin` in the CF services space with host, port, username, password, and `uri`
- Otherwise: print admin credentials to stdout

If `--profile production` was chosen, prompt the user after the script completes to configure HA (standby replicas, PgBouncer) in the STACKIT portal before continuing.

### Phase 2 — Verify

```bash
stackit postgresflex instance list \
  --project-id "<PROJECT_ID>" \
  --output-format json \
  | jq -r '.items[] | select(.name=="<INSTANCE_NAME>") | "\(.status)  \(.id)"'
```

Should show `Ready`.

If CUPS was created:

```bash
cf target -o "<CF_ORG>" -s "<CF_SERVICES_SPACE>"
cf service "<INSTANCE_NAME>-admin"
```

### Phase 3 — Hand Off to Space Developer

Pass the following to whoever provisions the per-space databases:

**If CUPS was created:**

```text
--admin-cups-name <instance-name>-admin
--services-space  <cf-services-space>
```

**If credentials were printed:**

```text
--admin-host <host>
--admin-port 5432
--admin-user <username>
--admin-pass '<password>'
```

Also hand off the CF API, CF org, and the list of app spaces to provision (e.g., `nova-live`, `nova-preview`).

## Loop Exit Conditions

- ✅ `stackit postgresflex instance list` shows `Ready` for the instance
- ✅ Admin credentials printed or CUPS visible in the CF services space
- ❌ Instance stuck in `CREATING` for more than 10 minutes → check STACKIT portal; the instance may have failed; delete and retry
- ❌ `flavor not found` → re-run Phase 0 flavor listing and correct the ID
- ❌ `CUPS creation fails — cf not found` → install CF CLI v8 or use the print option and create the CUPS manually
- ❌ Same error repeats 3+ times → explain and suggest manual intervention via STACKIT portal

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `403` / `permission denied` on every provisioning call, though the portal shows the person as "Editor" | The grant was made at **organization** scope. `organization.member` is the org-scope "Editor" and carries ~28 org-object permissions — billing, network-area reads, `resource-manager.project.create` — and **no service permissions at all** | Grant at **project** scope instead: `stackit project member add <email> --project-id <ID> --role editor`. Check what a role really carries rather than trusting its label: `stackit project role list --project-id <ID> --output-format json \| jq -r '.items[] \| select(.name=="editor") \| .permissions[].name'` |
| Removing one role from a subject wipes their whole membership | Removal cascades along the modern/companion pairing. Removing a **companion** (`project.admin`, `project.member`, `project.auditor`) takes the **modern role** it belongs to with it — removing `project.admin` from an `owner` leaves them with nothing | Only ever remove the **modern** role (`owner` / `editor` / `reader`); that takes its companions and nothing else. Restore by re-adding the modern role — the companions come back with it |
| `subject must be part of the same organization as the resource` when granting a project role | Organization membership is a **prerequisite** for any project-scope role. Dropping someone's last org role silently makes every future project grant fail | Grant org first, then project: `stackit organization member add <email> --organization-id <ID> --role organization.viewer`, then `stackit project member add … --role editor`. `organization.viewer` (4 permissions) is enough — the provisioning permissions all ride on the project role |
| Legacy roles (`project.admin`, `project.owner`, `project.member`, `organization.admin`, `organization.owner`) keep reappearing | They are **auto-attached companions**, not stale leftovers: granting `owner` re-creates `project.admin` + `project.owner`, granting `editor` re-creates `project.member` | Leave them. They carry nothing the modern role lacks (verified by set comparison: 0 permissions missing either way) and cannot be removed independently |
| `subject has memberships on child resources. delete them first, or use the force option` | An org-scope role cannot be removed while the subject holds project- or instance-scope memberships | Enumerate the children before reaching for `--force` — the message names them (project, and e.g. `secrets-manager.instance <id>`). `--force` removes *all* of them, which usually includes access you meant to keep |
| `token invalid` or `auth required` | STACKIT session expired | `stackit auth login` |
| Instance stuck in `CREATING` | STACKIT infra provisioning delay | Normal; wait up to 10 min; poll with `stackit postgresflex instance describe` |
| `psql: connection refused` from local machine | Expected once the ACL is correctly restricted to CF egress — your laptop is not in it | Run admin/DDL work from inside CF (`cf ssh`, or `cf run-task -k <droplet-size>`), or add your public IP temporarily and remove it afterwards |
| CF apps can't connect after deployment | ACL doesn't contain the foundation's real egress block | Measure it (`cf ssh <app> -c "curl -s https://ifconfig.me/ip"`) and set that block — never copy ranges out of STACKIT's docs |
| Apps keep working for a while after a wrong ACL is applied, then fail | Network ACLs drop only *new* connections; established pool sockets survive until they recycle | Do not read "still up" as "unaffected" — verify with a fresh connection after any ACL change |
| CUPS creation fails with `org not found` | CF CLI not targeted | Re-run with `--cf-passcode <CF_PASSCODE>` to log in via SSO |
| Admin password unknown after re-run | Script always resets the admin password | Update the admin CUPS and re-run the per-space database provisioning to rotate the per-space credentials |
