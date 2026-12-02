---
name: "stackit-cloud-foundry-knowledge"
description: >-
  Background knowledge base for STACKIT + Cloud Foundry topology, naming conventions,
  and live-inspection helpers. Not invoked directly: the STACKIT and Cloud Foundry skills
  load it at their start to pre-compute defaults and derive resource coordinates without
  asking the user.
user-invocable: false
---

# STACKIT + Cloud Foundry Architecture

---

## The Two Hierarchies

**STACKIT** is the infrastructure layer:

```text
STACKIT Org → (optional Folder) → STACKIT Project → Resources (service instances)
```

A STACKIT **project** is the provisioning and billing boundary — equivalent to an AWS account. All cloud services (Postgres Flex, Object Storage, …) belong to exactly one project.

**Cloud Foundry** is the runtime layer:

```text
CF Org → CF Space → Apps + Service Instances
```

One STACKIT project can contain multiple CF orgs. **The two access models are entirely independent**: a STACKIT project member has zero automatic CF access, and a CF OrgManager cannot touch STACKIT infrastructure.

Inside CF, org roles and space roles are separate grants too: **an OrgManager holds no space role until one is granted**, so a freshly promoted OrgManager can grant themselves anything but sees nothing in `cf apps` / `cf services` / `cf logs`. `cf set-space-role` adds the baseline `OrgUser` implicitly, so that one is never granted by hand. Who needs which combination is worked out per role profile in the `cloud-foundry-user-onboarding` skill, which an administrator runs — reach for it whenever a skill here fails on a missing role, or a developer cannot see a space or reach logs.

The one bridge point is `cf create-service` — it calls a CF service broker, which provisions a real STACKIT resource on the project's behalf. For Postgres Flex this is intentionally avoided: the shared instance is provisioned once via the STACKIT CLI and credentials are distributed via CUPS.

---

## Service Tiers

CF orgs hold two structurally different kinds of shared resources, and they belong in different spaces:

| Tier | What lives here | Lifecycle | Space(s) |
| --- | --- | --- | --- |
| **Singleton infra tier** | CUPS pointing at STACKIT-provisioned infrastructure that exists once per STACKIT project (Postgres Flex admin CUPS, object storage admin CUPS, etc.) | Provisioned once, rarely changes | `services` |
| **Per-stage shared-services tier** | Self-deployed shared services (e.g. a platform service, an auth proxy, a shared API gateway) that need separate live and preview instances for the same reasons app spaces do (independent backends, independent secrets, blast-radius isolation, staging before live) | Redeployed on every release | `services-live`, `services-preview` |

The two tiers stay separate because conflating them puts a once-per-project resource and a per-stage resource into the same lifecycle scope, which causes operational pain (you can't redeploy the per-stage tier without "touching" the singleton tier, releases bleed across stages, naming collides between services).

Apps in `<app>-live` / `<app>-preview` (or `live` / `preview` after graduation) typically consume from both tiers: the singleton tier supplies the DB credentials, while the per-stage tier supplies URLs and credentials for shared application-level services. A network policy is required for cross-space access to a per-stage shared service over `apps.internal`.

## Topology Options

### Option A — Single CF org "Monolith"

All apps live in one CF org. Good for an accelerator/launchpad where several early-stage apps share resources. Easy to graduate an app later.

```text
STACKIT Project: "accelerator"
└── CF Org: "launchpad"
    ├── CF Space: <app>-live
    ├── CF Space: <app>-preview
    ├── CF Space: services           ← singleton infra tier (Postgres Flex admin CUPS)
    ├── CF Space: services-live      ← per-stage shared-services tier (live)
    └── CF Space: services-preview   ← per-stage shared-services tier (preview)
```

### Option B — One CF org per app

Each app gets its own CF org with independent quota and access control. The singleton infra tier (Postgres Flex admin CUPS) stays where it was provisioned — typically the originating launchpad org's `services` space. The per-stage shared-services tier (`services-live` / `services-preview`) likewise stays in the org that owns those shared services; graduated app orgs consume them via cross-org network policies.

```text
STACKIT Project: "accelerator"
├── CF Org: "app-1"      →  live / preview
├── CF Org: "app-2"      →  live / preview
└── CF Org: "launchpad"  →  services (singleton infra) + services-live + services-preview
```

### Option C — Multiple STACKIT projects

Full infrastructure-level isolation per app. Each project has its own billing, IAM, Postgres Flex instance, and (if it runs its own shared services) its own per-stage shared-services tier. Use only when the app is truly production-ready and requires independent governance.

```text
STACKIT Project: "accelerator"  →  CF Org: "launchpad"  →  live / preview / services / services-live / services-preview
STACKIT Project: "nova"         →  CF Org: "nova"        →  live / preview / services / services-live / services-preview (own DB, own shared services)
```

---

## Recommended Topology and Graduation Path

### Phase 1 — Accelerator (starting point)

```text
STACKIT Org
└── STACKIT Project: "accelerator"
    └── CF Org: "launchpad"
        ├── CF Space: nova-live
        ├── CF Space: nova-preview
        ├── CF Space: pulse-live
        ├── CF Space: pulse-preview
        ├── CF Space: services           ← singleton infra: Postgres Flex admin CUPS
        ├── CF Space: services-live      ← per-stage shared services (live)
        └── CF Space: services-preview   ← per-stage shared services (preview)
```

- One shared Postgres Flex instance provisioned once via the STACKIT CLI
- Admin CUPS in `launchpad/services`; per-space DB CUPS (`<space>-db-operator`, `<space>-db-migrator`) in each app space or — for shared services — in the matching `services-<stage>` space (with `--db-name-base` to keep names scoped to the service)
- Shared services (platform, auth, queue, …) deploy into `services-live` / `services-preview`; their info CUPS (`<service>-info`) live in the same `services-<stage>` space
- App space names carry the app prefix: `<app>-live`, `<app>-preview`

### Phase 2 — App graduation (CF org promotion)

The app gets its own CF org within the same `accelerator` STACKIT project. The `launchpad` org, its shared DB, and its shared-services tier are unchanged — the graduated org reaches them via cross-org network policies and consumer CUPS. The graduated app can either continue using the shared DB and shared services from `launchpad`, or provision its own within the same STACKIT project.

```text
STACKIT Project: "accelerator"
├── CF Org: "launchpad"   →  pulse-live / pulse-preview / services / services-live / services-preview
└── CF Org: "nova"        →  live / preview  (consumes shared services from launchpad)
```

App space names in a dedicated org drop the app prefix: `live`, `preview`. A graduated org only adds its own `services` / `services-live` / `services-preview` triple if it actually owns local shared services — most graduated apps just consume the launchpad-hosted ones.

### Phase 3 — Production readiness (STACKIT project promotion)

The app graduates into its own STACKIT project with independent billing and IAM. It provisions its own Postgres Flex instance, its own admin CUPS, and (if it runs its own shared services) its own per-stage shared-services tier.

```text
STACKIT Project: "accelerator"  →  CF Org: "launchpad"  (remaining apps + shared services)
STACKIT Project: "nova"         →  CF Org: "nova"        →  live / preview / services / services-live / services-preview (own DB, own shared services)
```

---

## Command Presentation

Whenever a CF skill emits a shell command for the user to run, two rules apply:

1. **Prefill every argument — never hand the user a `<placeholder>` template.** Resolve the real values first: read `CF_API`, `CF_ORG` and the app spaces from the project's `.gitlab-ci.yml`; resolve admin-CUPS coordinates via **Admin CUPS Coordinate Resolution** below; resolve STACKIT `PROJECT_ID`/`REGION`/`INSTANCE_ID`; derive DB/user/CUPS names via **Naming Conventions** below. Substitute them so the command is **copy-paste runnable**. If exactly one value is a secret the user holds (e.g. an admin password), fill everything else and clearly mark just that one — don't emit a wall of placeholders.

2. **Match the shell to the user's OS.** Emit **PowerShell on Windows**, **bash on Linux/macOS** — never bash to a Windows user. PowerShell translation of the bash snippets in these skills: assign with `$Base = "..."` (not `BASE=...`), reference with `"$Base/users"`, continue lines with a backtick `` ` `` (not `\`), and keep single-quoted JSON literals as-is (`'{"roles":[...]}'`). Bash provisioning scripts (`*.sh`) are still run **via** `bash <skill-dir>/scripts/...` even on Windows (Git Bash on PATH) — don't rewrite the script; only the invocation and standalone `stackit`/`psql`/`cf` commands translate to the native shell. **But** when the thing a script does is itself a short standalone command, prefer emitting that **native** command directly over wrapping the `.sh` in `bash` — fall back to `bash <script>` only when the script's own logic (arg resolution, user/CUPS provisioning, etc.) is actually needed. A `bash …`-wrapped call is *not* a native PowerShell command. For example, the database skill's `--queue-schema-only` is just `CREATE SCHEMA` + two grants — on Windows emit it as native PowerShell rather than `bash <script>`:

```powershell
$env:PGPASSWORD = '<admin-pass>'; $env:PGSSLMODE = 'require'
psql -h '<host>' -p 5432 -U '<admin-user>' -d '<db>' -v ON_ERROR_STOP=1 `
  -c 'CREATE SCHEMA IF NOT EXISTS <schema>;' `
  -c 'GRANT ALL   ON SCHEMA <schema> TO <db>_migrator;' `
  -c 'GRANT USAGE ON SCHEMA <schema> TO <db>_operator;'
Remove-Item Env:PGPASSWORD
```

3. **Authoring `.ps1` scripts shipped in a skill: keep them ASCII-only.** Windows PowerShell 5.1 reads `.ps1` as ANSI (Windows-1252) unless the file has a UTF-8 BOM, so a non-ASCII character (em-dash `—`, smart quotes, `→`) in a **string literal** gets mangled and breaks parsing (`TerminatorExpectedAtEndOfString`). Use plain ASCII (`-`, `"`, `->`) in scripts. Also verify the actual release-asset names when a script downloads from GitHub (they're often versioned, e.g. `tool_<ver>_checksums.txt`, not `checksums.txt`).

---

## Naming Conventions

All infra-tier names are derived from the **STACKIT project name** (not the CF org name). The two usually match, but they diverge in Phase 2 (the STACKIT project is still `accelerator` while the CF org is `nova`). Shared-services-tier names are derived from the **service name** (e.g. `platform`).

### Singleton infra tier

| Resource | Convention | Phase 1 example | Phase 3 example |
| --- | --- | --- | --- |
| Postgres Flex instance | `<stackit-project>-postgres-flex` | `accelerator-postgres-flex` | `nova-postgres-flex` |
| Admin DB user | `<stackit-project>-admin` | `accelerator-admin` | `nova-admin` |
| Admin CUPS | `<stackit-project>-postgres-flex-admin` | `accelerator-postgres-flex-admin` | `nova-postgres-flex-admin` |
| Admin CUPS location | `services` space of the provisioning CF org | `launchpad/services` | `nova/services` |
| Singleton services space | always `services` | `services` | `services` |

### App tier

| Resource | Convention | Phase 1 example | Phase 3 example |
| --- | --- | --- | --- |
| App space (Phase 1) | `<app>-live`, `<app>-preview` | `nova-live`, `nova-preview` | — |
| App space (Phase 2+) | `live`, `preview` | — | `live`, `preview` |
| Per-app DB | underscored space name | `nova_live` | `live` |
| Per-app operator user | `<db>_operator` | `nova_live_operator` | `live_operator` |
| Per-app migrator user | `<db>_migrator` | `nova_live_migrator` | `live_migrator` |
| Per-app operator CUPS | `<space>-db-operator` | `nova-live-db-operator` | `live-db-operator` |
| Per-app migrator CUPS | `<space>-db-migrator` | `nova-live-db-migrator` | `live-db-migrator` |
| Per-app object-storage CUPS | `<space>-s3` | `nova-live-s3` | `live-s3` |
| Per-app WORM object-storage CUPS | `<space>-s3-worm` | `nova-live-s3-worm` | `live-s3-worm` |
| Per-app syslog-drain CUPS | `<space>-logs` | `nova-live-logs` | `live-logs` |

> **General convention — per-app CUPS are named `<space>-<resource>`.** The CUPS lives in the **app's own space**, takes the space name as prefix, and appends a resource/role suffix. This is the single rule behind every row above and it extends to any future per-app resource — e.g. a secrets CUPS would be `<space>-secrets`, an external-API credential `<space>-<api>`. Two consequences the wiring relies on:
>
> - **Which space — the decision rule.** Put the CUPS in the **app's own space** (`<app>-live` / `<app>-preview`) when the underlying resource is provisioned *for that one app* — a Postgres database/role (`<space>-db-operator`/`-migrator`), an object-storage bucket (`<space>-s3`/`-s3-worm`), an app secret (`<space>-secrets`). Put it in a **`services` / `services-<stage>` space** only when the resource is genuinely *shared* across apps or is singleton/per-stage infra — the Postgres *server* admin CUPS (`<instance>-admin` in `services`), a shared service's info CUPS (`<service>-info` in `services-<stage>`). Rule of thumb: *provisioned for one app → app space; shared by many → services space.*
> - **Suffix-resolvable.** Start-up wiring (`cf-start.js` and helpers) finds each *credential-bearing* CUPS by its suffix — `-db-operator` → `DATABASE_URL`, `-s3` → `S3_*`, `-s3-worm` → `S3_WORM_*` — so suffixes must stay unambiguous (e.g. a WORM CUPS ending in `-s3-worm`, never `…-worm-s3` which also matches `-s3`). The one exception is the **`-logs` syslog-drain CUPS** (`cloud-foundry-logme-service`): it carries no VCAP credentials the app reads — it holds a drain URL that the **CF platform's syslog agent** consumes to stream the app's logs out, so it's bound but never resolved by `cf-start.js`.
>
> DB and S3 above are the worked examples; the rows are instances of the rule, not an exhaustive list.

### Per-stage shared-services tier

| Resource | Convention | Phase 1 example |
| --- | --- | --- |
| Shared-services spaces | `services-live`, `services-preview` | `services-live`, `services-preview` |
| Shared service app | `<service>-<stage>` — equals the internal-route host | `platform-live` in `services-live` |
| Shared migrator app | `<service>-<stage>-migrator`, pushed with `cf push --task` (staged, never started, no route) | `platform-live-migrator` in `services-live` |
| Shared service DB base | `<service>-<stage>` — used as `--db-name-base` for cloud-foundry-postgres-database | `platform-live` |
| Shared service DB | underscored base | `platform_live` |
| Shared service operator user | `<db>_operator` | `platform_live_operator` |
| Shared service migrator user | `<db>_migrator` | `platform_live_migrator` |
| Shared service operator CUPS | `<base>-db-operator` (in `services-<stage>`) | `platform-live-db-operator` |
| Shared service migrator CUPS | `<base>-db-migrator` (in `services-<stage>`) | `platform-live-db-migrator` |
| Shared service info CUPS | `<service>-info` (in `services-<stage>`) | `platform-info` in `services-live` |
| Secrets Manager instance | `<consumer>-secrets-<stage>` — one STACKIT Secrets Manager instance per consumer and stage, provisioned by `stackit-vault` (a STACKIT resource, not a CF one) | `platform-secrets-live` |
| Log store (LogMe) instance | `<stackit-project>-logs-<stage>` — named after the STACKIT project, **shared by every app + shared service** in the stage (in `services-<stage>`) | `<stackit-project>-logs-live` in `services-live` |
| Log store discovery CUPS | `logme-<stage>-info` (in `services-<stage>`) — holds `{ syslog_drain_url, dashboard_url }` | `logme-live-info` in `services-live` |
| Consumer CUPS (per consumer space) | `<service>` | `platform` in `nova-live` |
| Internal route | `<service>-<stage>.apps.internal:<port>` — internal hosts are unique across the foundation, so the stage must be part of the host | `platform-live.apps.internal:3000` |
| Public route (custom domain) | Pattern A: `<service>.<domain>` (live), `preview-<service>.<domain>` (preview) — single-label hosts, see `cloud-foundry-shared-docker-service` item 9 | `platform.example.com`, `preview-platform.example.com` |

An existing deployment that uses Pattern B (e.g. `preview.platform.example.com`) is a recorded exception; keep it there and do not copy it to a new domain.

> Earlier revisions of this table named the shared service app `<service>` and pushed the migrator with `--no-route --no-start`; both were wrong — acting on them yields an app that is not the `<service>-<stage>` network-policy target consumers set up, so their `apps.internal` traffic is dropped, and a migrator that `--no-start` never staged, so `cf run-task` finds no droplet.

### GitLab CI/CD variables

Variables in deployment-pipeline repos follow a purpose-prefix scheme so that pairs and provenance are recognizable from the name alone:

| Prefix | Purpose | Examples |
| --- | --- | --- |
| `CF_SA_*` | CF service-account auth, suffixed with the target space | `CF_SA_USERNAME_SERVICES_LIVE`, `CF_SA_PASSWORD_SERVICES_LIVE` |
| `CF_DOCKER_*` | Container-registry pull credentials. `CF_DOCKER_PASSWORD` is **fixed by cf CLI convention** (read from the environment during `cf push --docker-username`); name the username `CF_DOCKER_USERNAME` so the pair is recognizable | `CF_DOCKER_USERNAME`, `CF_DOCKER_PASSWORD` |
| `<SERVICE>_IMAGE_TAG_*` | Which image tag to deploy, per stage | `PLATFORM_IMAGE_TAG_LIVE` |
| `<APP_ENV_VAR>_<STAGE>` | App config that maps **1:1 to the service's env-var contract**: the variable name is exactly the target env var plus a stage suffix — strip the suffix to get the env var. No extra prefix such as `CF_`. | `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS_LIVE` → env var `PLATFORM__OAUTH2__ALLOWED_CLIENT_IDS` |

**Every variable gets a `description`** (supported by the GitLab API and UI): one sentence on what it is, plus operational hints where relevant (how to rotate it, masking caveats). Set it when creating variables via `glab api … -f description="…"`.

**Masking caveats** worth recording in descriptions: GitLab can only mask single-line values from a restricted charset — values with spaces (e.g. space-separated lists) or generated passwords with special characters are not maskable; note that in the description instead of silently leaving them unmasked.

---

## Admin CUPS Coordinate Resolution

When `cloud-foundry-postgres-database` needs to locate the admin CUPS, follow this algorithm before asking the user:

1. **Read `CF_ORG` and `CF_API` from `.gitlab-ci.yml`** (or ask the user for the CF API).

2. **Check the target org's `services` space:**

   ```bash
   cf target -o "<CF_ORG>" -s services
   cf services
   ```

   Look for a CUPS whose name ends in `-postgres-flex-admin`. If found → use it.

3. **If not found, check the `launchpad` org** (Phase 2 scenario — app graduated to own org but still shares the Phase 1 DB):

   ```bash
   cf target -o launchpad -s services 2>/dev/null && cf services
   ```

   Look for the same pattern. If found → use it; also note that `--services-space services` belongs to `launchpad`, not the target CF org.

4. **If still not found** → the admin CUPS may not have been created. Fall back to Option B (direct credentials) and tell the user what happened.

Present the resolved CUPS name and its org/space location as the default. Only ask the user to correct it if the lookup fails or the user signals the defaults are wrong.

## Shared Service Info CUPS Coordinate Resolution

When `cloud-foundry-shared-service-consumer` needs to locate a shared service's info CUPS, follow this algorithm before asking the user:

1. **Determine the target stage** from the consumer space name:
   - Consumer space ends in `-live` (Phase 1: `nova-live`) or equals `live` (Phase 2+) → stage = `live`
   - Consumer space ends in `-preview` or equals `preview` → stage = `preview`

2. **Check the consumer's own CF org for a `services-<stage>` space:**

   ```bash
   cf target -o "<CONSUMER_CF_ORG>" -s "services-<stage>" 2>/dev/null && cf services
   ```

   Look for a CUPS named `<service>-info`. If found → use it.

3. **If not found, check the `launchpad` org** (Phase 2 scenario — graduated app org consuming launchpad-hosted shared services):

   ```bash
   cf target -o launchpad -s "services-<stage>" 2>/dev/null && cf services
   ```

   Look for `<service>-info`. If found → use it; note that the publisher org is `launchpad`, not the consumer's CF org. The network policy must point at `launchpad/services-<stage>/<service>-<stage>` (the publisher's app, named in the info CUPS `app_name`).

4. **If still not found** → the publisher skill (`cloud-foundry-shared-docker-service`) has not been run for this service+stage. Tell the user what happened and stop.

Present the resolved info CUPS name and its publisher org/space as the default. Only ask the user to correct it if the lookup fails.

---

## Standalone Bundle: Package Managers (npm and pnpm)

A CF app that ships a Next.js (or similar) **standalone bundle** should produce an **npm-shaped bundle** regardless of how the source project installs its dependencies, so the CF nodejs buildpack stages npm and pnpm projects identically. This applies to every skill that builds such a bundle (`cloud-foundry-deployment`, `cloud-foundry-postgres-database`, `cloud-foundry-pgboss-worker`).

- **Ship the traced `node_modules`** — do *not* `.cfignore` it. Excluding it forces the buildpack to reinstall the full dependency tree and **OOM the staging container**. Shipped, the buildpack only reconciles (fast, low RAM).
- **Dereference symlinks with `cp -rL`** when copying anything out of `node_modules` (e.g. the Prisma CLI). pnpm stores packages as symlinks into a `.pnpm/` virtual store; a plain `cp -r` copies dangling links that break on the dyno. `-L` is a no-op for npm's flat trees, so it's safe either way.
- **For pnpm projects, set `node-linker=hoisted` in the *project* `.npmrc`** (not just the bundle's) so `pnpm install` — and therefore Next's standalone trace — produces a **flat** `node_modules` with no `.pnpm/` symlink store. `cp -rL` only fixes files you copy out *explicitly* (the Prisma CLI); the **main traced tree** comes straight from the install layout, so the only reliable fix is at the source. Without it the bundle carries pnpm's symlinks, which the npm buildpack can't stage.
- **Pin `engines.npm` to `10.x`** (npm 11 OOMs traversing large `node_modules` trees in the staging container) and **generate the `package-lock.json` in a clean temp dir, seeded with the committed lockfile** — the standalone tree may still contain pnpm's `.pnpm/` store, which crashes npm's tree traversal (`Cannot read properties of null (reading 'isDescendantOf')`). With a `package.json` + `package-lock.json` present, the buildpack stages with **npm**, not pnpm. The seed matters: an unseeded generation re-resolves all floating ranges at deploy time, so the droplet drifts from the versions the build used whenever upstream releases between build and deploy — Next.js crash-loops on such build/runtime skew (verified: 16.2.12-built `.next` under a 16.3.0 runtime dies reading `experimental.instantInsights.validationLevel` off the older serialized config).
- **Don't try to make the buildpack use pnpm** (e.g. setting `packageManager: "pnpm@…"` and shipping a `pnpm-lock.yaml`): STACKIT's `nodejs_buildpack` **ignores `packageManager`** and runs npm regardless. It then finds no `package-lock.json` (`PRO TIP: package-lock.json not found`), re-resolves the whole tree under npm 11, and crashes (`Cannot read properties of null (reading 'matches')`). The fix is to npm-shape the bundle (above), **not** to switch the buildpack to pnpm.
- Run migrations via **migrate-at-start** (the web start command runs the migration before serving), which is install-tool-independent.

Net effect: the source project's package manager is irrelevant to CF staging — the bundle is always an npm artifact. Verified on both an npm and a pnpm Next.js + Postgres app on the same STACKIT CF foundation.

> Any genuinely tool-specific divergence belongs in the owning skill, not here. The known one is **Prisma** (not package manager): the bundled `prisma-cli/` must be **self-contained** — its full transitive dependency closure (not just the `@prisma/*` scope) is mirrored into `prisma-cli/node_modules/`, because `@prisma/config` (loaded by `migrate deploy`) eagerly imports non-`@prisma` deps (`deepmerge-ts`, `c12`, `effect`, `empathic`) and resolving them from the app-root `node_modules` breaks (Next traces only partial/CJS files there). Documented in `cloud-foundry-postgres-database`.

---

## Installing the cf CLI

Every Cloud Foundry skill needs the cf CLI, version 8. Install it once per machine:

- **Windows:** `winget install --id CloudFoundry.CLI.v8 --exact`
- **macOS:** `brew install cloudfoundry/tap/cf-cli@8`
- **Linux (Debian/Ubuntu):**

  ```bash
  wget -q -O - https://packages.cloudfoundry.org/debian/cli.cloudfoundry.org.key | sudo gpg --dearmor -o /usr/share/keyrings/cli.cloudfoundry.org.gpg
  echo "deb [signed-by=/usr/share/keyrings/cli.cloudfoundry.org.gpg] https://packages.cloudfoundry.org/debian stable main" | sudo tee /etc/apt/sources.list.d/cloudfoundry-cli.list
  sudo apt-get update && sudo apt-get install cf8-cli
  ```

- **Linux (RHEL/Fedora/CentOS):**

  ```bash
  sudo wget -O /etc/yum.repos.d/cloudfoundry-cli.repo https://packages.cloudfoundry.org/fedora/cloudfoundry-cli.repo
  sudo yum install cf8-cli
  ```

Check with `cf version`; it must report 8.x.

---

## Live Inspection Commands

Use these to verify the actual state of the infrastructure before suggesting defaults.

**Detect STACKIT project name and its Postgres Flex instances:**

```bash
stackit project list
stackit postgresflex instance list --project-id "<PROJECT_ID>" --output-format json \
  | jq -r '.items[] | "\(.name)  \(.status)  \(.id)"'
```

**List CF orgs and spaces:**

```bash
cf orgs
cf target -o "<CF_ORG>"
cf spaces
```

**Inspect the services space for existing CUPS:**

```bash
cf target -o "<CF_ORG>" -s services
cf services
```

**Derive CF API suffix (used for app URLs and login URL):**

From `CF_API` = `https://api.system.01.cf.eu01.stackit.cloud`:

- Login/passcode URL: replace `api.` with `login.`, append `/passcode`
- App hostname pattern: `<space-name>.apps.<suffix>` where suffix = domain after `api.system.`

**Inspect an app's real runtime environment (not the bare `cf ssh` shell):**

A plain `cf ssh <app>` shell has `PATH=/bin:/usr/bin` — **not** what the app process sees, because
the CF launcher (which sets up `deps/*/bin` and `profile.d`) never runs for an ssh session. To
verify what the *running app* sees — e.g. that a community-buildpack-supplied binary is actually on
the app's PATH — invoke the launcher explicitly:

```bash
# Print the app's real runtime PATH and confirm a supplied binary resolves:
cf ssh <app> -c '/tmp/lifecycle/launcher /home/vcap/app "command -v pdftoppm pdftotext && echo PATH=$PATH" ""'
# apt-buildpack symlinks land in /home/vcap/deps/<idx>/bin, which the launcher adds to PATH.
```

Also list the installed binaries directly: `find /home/vcap/deps -name '<bin>' 2>/dev/null`.
