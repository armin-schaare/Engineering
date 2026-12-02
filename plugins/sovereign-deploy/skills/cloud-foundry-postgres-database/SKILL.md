---
name: cloud-foundry-postgres-database
description: >-
  Sets up a dedicated database plus an operator user (DML only) and a migrator user
  (DDL) in an existing STACKIT Postgres Flex instance for each CF app space, and injects
  their credentials into the space as user-provided services (VCAP_SERVICES). Wires
  cf-start.js, cf-migrate.js and cf-deploy.sh into the project to consume them. Can also
  provision an extra migrator-writable schema (--queue-schema), e.g. for a pg-boss
  worker, and grants the migrator CREATEROLE via the STACKIT v3alpha API for apps whose
  migrations create Postgres roles. Run by a platform operator after
  stackit-postgres-flex-instance has provisioned the shared server. Use when adding a
  database to a new CF app space, onboarding an additional space, or enabling an app
  whose migrations create Postgres roles.
allowed-tools: ["Bash", "mcp__claude_ai_gitlab__*", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    stackit-cloud-foundry-knowledge
    stackit-postgres-flex-instance
    cloud-foundry-deployment
---

# Cloud Foundry Postgres Database

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Admin CUPS Coordinate Resolution** algorithm to locate the admin CUPS (and its org/space) before asking the user. Use the **Naming Conventions** table to pre-compute all resource names from the STACKIT project name.

---

## Context

This skill provisions a **dedicated database and two users** inside an existing STACKIT Postgres Flex server instance for each CF app space, and creates **CF user-provided services (CUPS)** in those spaces so that apps receive credentials through standard `VCAP_SERVICES` injection.

**Who runs this:** A CF SpaceDeveloper on **both** the app spaces *and* the infra space that holds the admin CUPS (`services`) — reading a CUPS's credentials requires SpaceDeveloper in the space holding it, so without the second one Phase 0 fails at the admin-CUPS lookup rather than at anything that mentions permissions. It also needs **project-scope `editor` (or the service-scoped `postgres-flex.editor`) on the STACKIT project**: STACKIT Postgres Flex admin users never have `CREATEROLE`, so the operator and migrator users are created with `stackit postgresflex user create` rather than `psql CREATE USER` (see *Resolve STACKIT project and instance IDs* below), and **Granting CREATEROLE to a User** calls the STACKIT v3alpha API. Everything else is `psql` against an instance that must already exist (provisioned by the `stackit-postgres-flex-instance` skill), using credentials read from the admin CUPS. Both combinations are the *platform operator* shape of the `cloud-foundry-user-onboarding` skill.

**What it creates per app space:**

| Resource | Name | Privileges |
| --- | --- | --- |
| Database | `<space_underscored>` e.g. `nova_live` | — |
| Operator user | `<space_underscored>_operator` | SELECT, INSERT, UPDATE, DELETE |
| Migrator user | `<space_underscored>_migrator` | Full DDL on the database |
| CUPS (operator) | `<space>-db-operator` e.g. `nova-live-db-operator` | uri injected via VCAP_SERVICES |
| CUPS (migrator) | `<space>-db-migrator` e.g. `nova-live-db-migrator` | uri injected via VCAP_SERVICES |

**Overriding DB/user/CUPS names (`--db-name-base`):**

Pass `--db-name-base <base>` to scope all created resources under a custom name root instead of the app space name. This is used by `cloud-foundry-shared-docker-service` to provision the shared service's own DB inside a `services-<stage>` space without colliding with other shared services that live in the same space.

| Resource | Name with `--db-name-base platform-live` |
| --- | --- |
| Database | `platform_live` |
| Operator user | `platform_live_operator` |
| Migrator user | `platform_live_migrator` |
| CUPS (operator) | `platform-live-db-operator` (in the `--app-space`, e.g. `services-live`) |
| CUPS (migrator) | `platform-live-db-migrator` (in the `--app-space`, e.g. `services-live`) |

The override applies to all `--app-space` values in a single invocation, so you typically pass exactly one `--app-space` together with `--db-name-base`.

**Additional migrator-writable schema (`--queue-schema`):**

Pass `--queue-schema <name>` to grant the **migrator** `CREATE`-on-database and pre-create one extra admin-owned schema (beyond `public`), granting the migrator `CREATE` on it and the **operator** `USAGE`:

```sql
SELECT format('GRANT CREATE ON DATABASE %I TO %I', current_database(), '<db>_migrator') \gexec
CREATE SCHEMA IF NOT EXISTS "<name>";
GRANT ALL   ON SCHEMA "<name>" TO "<db>_migrator";  -- migrator creates/owns objects here
GRANT USAGE ON SCHEMA "<name>" TO "<db>_operator";  -- operator can resolve it; DML granted later
```

**`CREATE`-on-database is the key, not just `CREATE`-on-schema.** A pg-boss-style consumer runs `CREATE SCHEMA IF NOT EXISTS` at *every* start, and managed Postgres (STACKIT Flex) checks `CREATE`-on-database **before** the "already exists" short-circuit — verified empirically: as the migrator, `CREATE SCHEMA IF NOT EXISTS x` fails with `permission denied for database` even when `x` already exists. So a pre-created schema alone is **not** enough — the moment the queue tables are lost (a shared DB loses them), the consumer re-runs its installer, hits `CREATE SCHEMA` and crash-loops. With `CREATE`-on-database the consumer **self-provisions** the schema + tables and **self-heals**; the pre-creation is just a head start. Granting on the database (rather than `CREATE SCHEMA … AUTHORIZATION <migrator>`) avoids the role-membership requirement that managed instances like STACKIT Flex don't allow. Add **`--queue-schema-only`** to provision *only* this against an already-set-up DB — it skips database/user/password/CUPS work, so running apps need **no restart** (safe against a live environment).

> **This flag is a generic mechanism — keep this skill pg-boss-agnostic.** Its primary consumer is a **pg-boss worker** (the schema holds the queue tables), but that is a separate concern owned by the **`cloud-foundry-pgboss-worker`** skill (when installed), which has the guided provisioning flow (when/why, the prefilled command, verify, troubleshoot) and calls this flag for you. Invoke *that* skill to add or repair a worker's queue schema; do not document worker specifics here.

**Credential injection flow:**

```text
STACKIT Postgres Flex server
  └── nova_live DB
        ├── nova_live_operator  ──→  CUPS: nova-live-db-operator  ──→  VCAP_SERVICES  ──→  cf-start.js  ──→  DATABASE_URL
        └── nova_live_migrator  ──→  CUPS: nova-live-db-migrator  ──→  VCAP_SERVICES  ──→  cf-migrate.js ──→  MIGRATOR_DATABASE_URL
```

Apps never receive `DATABASE_URL` as a plain env var. Instead, `cf-start.js` reads `VCAP_SERVICES` at startup and sets `DATABASE_URL` before handing off to the real server. This enables credential rotation via `cf update-user-provided-service` + `cf restart` — no CI pipeline run required.

## Prerequisites

Confirm before starting:

- [ ] CF CLI v8 installed
- [ ] `psql` (PostgreSQL client) installed and in PATH — see **Installing `psql`** below
- [ ] `jq` installed
- [ ] `openssl` installed
- [ ] `stackit` CLI installed and authenticated (`stackit auth login`)
- [ ] The STACKIT Postgres Flex instance is `READY` (confirmed by the `stackit-postgres-flex-instance` skill)
- [ ] Admin credentials available — either as a CUPS in a CF services space (needs SpaceDeveloper **in that space**) or as host/port/user/pass values
- [ ] App spaces exist (e.g. `nova-live`, `nova-preview`) — created by the `cloud-foundry-deployment` skill

### Installing `psql`

`psql` is the one tool the schema-only path needs (full provisioning also uses `cf`/`jq`/`openssl`). Check: `psql --version`. If it's missing, install the **PostgreSQL client** — the client is version-compatible across server majors, so just take the **latest** (it need not match the STACKIT server version):

- **Windows (winget):** install the newest major `winget search PostgreSQL.PostgreSQL` lists (e.g. 18):

  ```powershell
  winget install --id "PostgreSQL.PostgreSQL.18" --exact --accept-source-agreements --accept-package-agreements
  ```

  In the EDB installer's component screen you can **deselect "PostgreSQL Server"** and keep only **"Command Line Tools"** — that's all `psql` needs (no server/service). (Add `--silent` to skip the GUI; it then installs the full server too, which can be ignored.) It does **not** add `psql` to `PATH` — append the bin dir (match the major) and persist it:

  ```powershell
  [Environment]::SetEnvironmentVariable('Path', "$env:Path;C:\Program Files\PostgreSQL\18\bin", 'User')
  ```

- **macOS:** `brew install libpq && brew link --force libpq` (client-only), or `brew install postgresql@17`.
- **Linux (Debian/Ubuntu):** `sudo apt-get install -y postgresql-client`.

Verify: `psql --version`.

## Instructions

> **Before emitting any command, apply the shared *Command Presentation* convention** from the architecture knowledge base loaded in Setup (`stackit-cloud-foundry-knowledge/SKILL.md`): **prefill every argument** (resolve real values from `.gitlab-ci.yml`, Admin CUPS Coordinate Resolution and Naming Conventions — no `<placeholder>` templates) and **emit PowerShell on Windows / bash on Linux+macOS**. The bash blocks below are the canonical reference; translate them to the user's shell. The `*.sh` provisioning script is always run via `bash <skill-dir>/scripts/...` (Git Bash on Windows).

### Choose the task

Determine what's needed (ask the user if it isn't clear from their request) and follow the matching flow:

| Task | When | Follow |
| --- | --- | --- |
| **Provision a new environment** | First-time setup of a database + operator/migrator users + CUPS for an app space | **Phases 0–3** below |
| **Enable an app that creates PG roles** | The app's migrations create Postgres roles (role-based RLS) and fail with `permission denied to create role`, or a later stage can't grant a role | **"Enable an app whose migrations create Postgres roles"** below |
| **Rotate credentials** | Operator/migrator password rotation | **Credential Rotation** section |

> Adding or repairing a **pg-boss queue schema** is a separate task owned by the **`cloud-foundry-pgboss-worker`** skill — invoke that one, when installed. It uses this skill's generic `--queue-schema-only` flag (which changes no credentials, so running apps need no restart).

### Enable an app whose migrations create Postgres roles (CREATEROLE + RLS bootstrap grants)

Use this when the app's **migrations create Postgres roles themselves** — role-based RLS, with static roles created at migration time and per-user roles created at runtime via `SECURITY DEFINER` triggers. On STACKIT Flex this fails because nothing short of the internal `postgres` superuser has `CREATEROLE`, and on a shared instance a *later* stage can't grant the cluster-wide roles a *first* stage created. Two operations fix it (both confirmed by STACKIT support, applied 2026-06-10). The deep rationale is in **Granting CREATEROLE to a User** and **Post-migration bootstrap grants** at the bottom of this skill.

> Only for apps whose schema runs `CREATE ROLE` / `GRANT <role> TO <role>` (role-based RLS). Symptom: `permission denied to create role` during the app's **migrations** — **not** during DB setup (that's a different gotcha: pass `--stackit-project-id`/`--stackit-instance-id` so users are created via the STACKIT CLI).

#### Procedure A — grant the migrator `CREATEROLE` (before the first migration)

**Step 1 — Gather:** STACKIT `PROJECT_ID`, `REGION`, `INSTANCE_ID` (the instance id is the first label of the admin host `<uuid>.postgresql.<region>.onstackit.cloud`; resolve the project with `stackit project list` — automatic if there's only one), and the **migrator** username `<db>_migrator`.

The stable user API/CLI only knows `login` + `createdb`; the **v3alpha API** additionally supports `createrole`, and a `PATCH` updates roles **in place without rotating the password**.

**Step 2 — Run** (grant to the migrator **only** — never the operator):

```bash
BASE="https://postgres-flex-service.api.eu01.stackit.cloud/v3alpha1/projects/<PROJECT_ID>/regions/<REGION>/instances/<INSTANCE_ID>"
stackit curl "${BASE}/users"                          # find the migrator's numeric <USER_ID>
stackit curl "${BASE}/users/<USER_ID>" -X PATCH \
  -H "Content-Type: application/json" \               # mandatory header — 415 otherwise
  --data '{"roles":["createdb","login","createrole"]}'
```

**Step 3 — Verify:** `psql "<admin-uri>" -t -A -c "SELECT rolcreaterole FROM pg_roles WHERE rolname='<db>_migrator';"` → `t`.

**Caution:** **never drop/recreate the migrator afterwards** — the app's `SECURITY DEFINER` functions are bound to their owner role (password rotation is fine).

#### Procedure B — apply the RLS bootstrap grants (after the first successful migration)

The migrations do **not** perform the role-membership grants the app needs (on AWS these live in a DB-init Lambda). Run them on the `<base>-db-migrator` CUPS uri **after the first migration** (the roles don't exist before it), **once per stage**, and **before deploying the next stage**. Read the real role names from the app's migrations (`admin-access` is the Platform Service (PS) example):

```sql
-- 1. Let the operator SET ROLE into the per-user RLS roles (else permission-denied on
--    the RLS tables, which grant privileges to the RLS roles, not to the operator):
GRANT "admin-access" TO <stage_operator>;

-- 2. Give the NEXT stage's migrator ADMIN OPTION on the cluster-wide root role:
--    roles are cluster-wide on a shared instance, the FIRST stage's migrator created
--    the static roles and holds the implicit ADMIN OPTION (PG16+), so a later stage's
--    grants/triggers fail without this. Run as the FIRST stage's migrator:
GRANT "admin-access" TO <next_stage_migrator> WITH ADMIN OPTION;
```

**Verify:**

```sql
SELECT u.rolname AS member, r.rolname AS member_of, m.admin_option
FROM pg_auth_members m
JOIN pg_roles r ON m.roleid = r.oid JOIN pg_roles u ON m.member = u.oid
WHERE u.rolname LIKE '<base-underscored>%';
```

**Troubleshooting:**

| Symptom | Cause | Fix |
| --- | --- | --- |
| `permission denied to create role` during the app's **migrations** | Migrator lacks `CREATEROLE` | Procedure A |
| `permission denied to grant role … Only roles with the ADMIN option may grant this role` on a **later** stage | The cluster-wide root role was created by the first stage's migrator; this stage's migrator has no ADMIN OPTION | Procedure B grant 2, run as the **first** stage's migrator, before deploying this stage |
| App (operator) hits permission-denied on RLS tables at runtime | Operator isn't a member of the RLS root role | Procedure B grant 1 |

### Phase 0 — Read Project Config and Gather Admin Credentials

Read the project's `.gitlab-ci.yml` to extract:

- `CF_API` — Cloud Foundry API endpoint
- `CF_ORG` — organization name
- `CF_SPACE_LIVE` and `CF_SPACE_PREVIEW` — app spaces to provision databases for

**Admin credentials — two options (prefer A — no manual DB password):**

**Option A — Admin CUPS in a CF services space (preferred):** if `stackit-postgres-flex-instance` was run with `--cf-services-space`, the admin creds live in an `<instance>-admin` CUPS. You authenticate with the **CF SSO passcode** — `cf login --sso-passcode`, exposed as the script's `--passcode` flag: open the one-time-passcode URL `cf` prints, grab the token from the browser, paste it. The script then reads the admin creds from the CUPS — **you never type the DB password**.

Run the **Admin CUPS Coordinate Resolution** algorithm from the architecture knowledge base. It returns the CUPS name, the services space, and (if different from `CF_ORG`) the CF org that holds the CUPS. Present those values as defaults; only ask the user to correct them if the lookup fails.

**Option B — Direct credentials (fallback — only when there is no admin CUPS,** e.g. the DB was set up manually before the skills existed): ask the user for `--admin-host`, `--admin-port`, `--admin-user`, `--admin-pass`.

> `psql`/PostgreSQL has **no** browser/SSO login of its own. The "click a link, paste a token" convenience is the **CF** SSO passcode (Option A), which authenticates `cf` so the script can fetch the admin creds from the CUPS. Without an admin CUPS, the creds must be supplied directly (Option B) — there's no SSO shortcut for a bare `psql` connection.

**Don't have the admin password?** The admin is a DB role (typically `<project>-admin`), **not** your SSO identity — and STACKIT won't reveal an existing password, so **reset** it via the STACKIT CLI (install per the `stackit-postgres-flex-instance` skill). This does **not** affect your portal/SSO login or any running app (apps connect as the operator/migrator roles, never the admin):

```bash
stackit auth login                                              # browser SSO
stackit project list                                            # -> PROJECT_ID
stackit postgresflex instance list --project-id <PROJECT_ID>    # -> INSTANCE_ID (= first label of the DB host)
stackit postgresflex user list --project-id <PROJECT_ID> --instance-id <INSTANCE_ID>   # find <project>-admin -> USER_ID
stackit postgresflex user reset-password <USER_ID> --project-id <PROJECT_ID> --instance-id <INSTANCE_ID> --region <region>
```

The reset prints a fresh password **once** — use it for `--admin-pass` (or `psql -U <project>-admin`). The admin must have `CREATE`-on-database on the target DB (it's the instance owner that created the per-stage databases).

> ⚠️ **Before resetting, check whether an admin CUPS already exists** (`cf target -o <org> -s services && cf services` → look for `*-postgres-flex-admin`). If it does, **resetting the admin password stales the CUPS's stored value** — update it right after: `cf uups <instance>-admin -p "host, port, username, password"`. And **don't trust a "no CUPS found"** result from a possibly-stale `cf` session — an expired token makes `cf services`/`cf curl` return empty silently; re-login (`cf login --sso`) before concluding a CUPS doesn't exist.

**Resolve STACKIT project and instance IDs (always required):**

STACKIT Postgres Flex admin users never have `CREATEROLE`, so operator and migrator users must be created via the STACKIT CLI rather than `psql CREATE USER`. Resolve the IDs automatically before running the script:

1. **Instance ID** — extract from the admin host resolved above. The hostname follows the pattern `<instance-uuid>.postgresql.<region>.onstackit.cloud`. Pull the UUID from the first segment:

   ```bash
   # Example host: 00000000-1111-2222-3333-444444444444.postgresql.eu01.onstackit.cloud
   # → STACKIT_INSTANCE_ID=00000000-1111-2222-3333-444444444444
   ```

2. **Project ID** — run `stackit project list`. If there is exactly one project, use its ID automatically. If there are multiple, present the list and ask the user to confirm which one owns this Postgres Flex instance.

### Phase 1 — Run Setup Script

**Step 1a — Check CF auth**

```bash
cf target
```

- **Authenticated** → run the script directly (Step 1b, first variant).
- **Not authenticated** → derive the passcode URL from `CF_API`: replace `api.` with `login.` and append `/passcode`. Then:
  1. Output the URL as a clickable markdown link in a text message so the user can open or copy it:
     `To log in, open your CF passcode URL: [<passcode-url>](<passcode-url>)`
  2. Ask for the OTP using `AskUserQuestion` (title: "CF Passcode"):
     > "Paste the one-time passcode here (via 'Other')."
  Then run the script with `--passcode "<CF_PASSCODE>"` (Step 1b, second variant).

**Step 1b — Run the script**

Always include `--stackit-project-id` and `--stackit-instance-id` — STACKIT Flex admin users lack `CREATEROLE`, so user creation must go through the STACKIT CLI.

```bash
# Option A — admin credentials from CUPS:

# Already authenticated:
bash <skill-dir>/scripts/setup-cf-postgres-database.sh \
  --api                  "<CF_API>"              \
  --org                  "<CF_ORG>"              \
  --services-space       "<CF_SERVICES_SPACE>"   \
  --admin-cups-name      "<CUPS_NAME>"           \
  --app-space            "<CF_SPACE_LIVE>"       \
  --app-space            "<CF_SPACE_PREVIEW>"    \
  --stackit-project-id   "<STACKIT_PROJECT_ID>"  \
  --stackit-instance-id  "<STACKIT_INSTANCE_ID>"

# Login needed:
bash <skill-dir>/scripts/setup-cf-postgres-database.sh \
  --api                  "<CF_API>"              \
  --org                  "<CF_ORG>"              \
  --services-space       "<CF_SERVICES_SPACE>"   \
  --admin-cups-name      "<CUPS_NAME>"           \
  --app-space            "<CF_SPACE_LIVE>"       \
  --app-space            "<CF_SPACE_PREVIEW>"    \
  --stackit-project-id   "<STACKIT_PROJECT_ID>"  \
  --stackit-instance-id  "<STACKIT_INSTANCE_ID>" \
  --passcode             "<CF_PASSCODE>"

# Option B — admin credentials as direct arguments:

bash <skill-dir>/scripts/setup-cf-postgres-database.sh \
  --api                  "<CF_API>"      \
  --org                  "<CF_ORG>"      \
  --admin-host           "<ADMIN_HOST>"  \
  --admin-port           "<ADMIN_PORT>"  \
  --admin-user           "<ADMIN_USER>"  \
  --admin-pass           "<ADMIN_PASS>"  \
  --app-space            "<CF_SPACE_LIVE>"    \
  --app-space            "<CF_SPACE_PREVIEW>" \
  --stackit-project-id   "<STACKIT_PROJECT_ID>"  \
  --stackit-instance-id  "<STACKIT_INSTANCE_ID>"
```

Add further `--app-space` flags for any additional spaces. (To add an extra migrator-writable schema in the same run, append `--queue-schema <name>` — but a pg-boss worker's queue schema is provisioned by its own skill (`cloud-foundry-pgboss-worker`, when installed), not here.)

The script will:

- Log in to CF via SSO (if not already authenticated)
- Read admin credentials from the CUPS (Option A) or use the provided args (Option B)
- For each `--app-space`:
  - Create a dedicated database (idempotent)
  - If `--queue-schema` is set: grant the migrator `CREATE`-on-database, pre-create that schema, grant the migrator `CREATE` on it and the operator `USAGE`
  - Create / update the operator user with DML-only privileges (STACKIT role `login` only — it needs no `createdb`; see the script's `stackit_provision_user`)
  - Create / update the migrator user with full DDL privileges
  - Create or update CUPS `<space>-db-operator` and `<space>-db-migrator` in the app space
- Print a summary with `cf bind-service` instructions

Credentials are always rotated on re-run. Any running app must be restarted (`cf restart`) or redeployed to pick up the new credentials.

### Phase 2 — Verify

```bash
# For each app space:
cf target -o <CF_ORG> -s <CF_SPACE_LIVE>
cf services   # should list nova-live-db-operator and nova-live-db-migrator
```

### Phase 3 — Wire Into App Deployment

Four things need updating in the project.

#### 3a — `scripts/cf-start.js`

Copy [templates/cf-start.js](templates/cf-start.js) into the project's `scripts/` folder.

Reads `VCAP_SERVICES` at startup to locate the bound `*-db-operator` and `*-db-migrator` CUPS, sets `DATABASE_URL` and `MIGRATOR_DATABASE_URL` in `process.env`, then requires `../server.js`. This keeps Prisma working without any code changes to the app itself.

#### 3b — `scripts/cf-migrate.js`

Copy [templates/cf-migrate.js](templates/cf-migrate.js) into the project's `scripts/` folder.

Same `VCAP_SERVICES` lookup pattern. Runs `prisma migrate deploy` as the migrator user, then re-grants DML privileges to the operator user using `prisma db execute --stdin`.

CF tasks inherit `VCAP_SERVICES` from the app's service bindings, so no extra configuration is needed.

> **No noop scaffold needed.** The script exits early (exit 0) when `prisma/migrations/`
> contains no migration subdirectories, so the migration task succeeds without touching the
> database. Install `prisma` and `@prisma/client` and create `prisma/schema.prisma` only
> when you are ready to define your first model. Then run `prisma migrate dev --name initial`
> to create the first migration file, and subsequent deploys will run it automatically.

> **Prisma 7 note:** The script writes a minimal `prisma.config.js` at runtime before invoking the CLI and deletes it afterwards. Prisma 7 requires the datasource URL in a config file, not in `schema.prisma`; the runtime `prisma.config.js` exists only to inject the migrator `DATABASE_URL` for this run. The Prisma CLI lives in `prisma-cli/` (not `node_modules/`) to avoid npm pulling in `@prisma/dev` (~500 MB PGLite) during CF staging. `migrate deploy` loads `@prisma/config` eagerly regardless of the config file's contents — and `@prisma/config` eagerly imports non-`@prisma` runtime deps (`deepmerge-ts`, `c12`, `effect`, `empathic`) — so the CLI must be **self-contained**: `cf-prepare-standalone.sh` mirrors the CLI's full transitive dependency closure (not just the `@prisma/*` scope) into `prisma-cli/node_modules/`. Resolving those deps from the app-root `node_modules` breaks, because Next traces only the partial/CJS files a prod consumer reached there, so the ESM-only `@prisma/config` import of `index.mjs` fails with `ERR_MODULE_NOT_FOUND`.

#### 3c — `scripts/cf-deploy.sh`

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

Replace `scripts/cf-deploy.sh` with [templates/cf-deploy.sh](templates/cf-deploy.sh) from this skill (the `cloud-foundry-deployment` skill created a base version; this one adds CUPS binding and migrate-at-start).

Creates the app record, binds the two CUPS, uploads the bundle (`cf push --no-start`), then `cf start`s the app. The migration runs **inside the web start command** (`cf-start.js` → `cf-migrate.js`, migrator CUPS) before the server is served — *not* via a pre-start `cf run-task`.

> **Why migrate at start, not via a pre-start `cf run-task`?** `cf push --no-start` does **not** stage a droplet. A `cf run-task` before `cf start` therefore has no droplet on a fresh app (`Error running task: App is not staged.`), and on a redeploy runs against the **previous** deploy's stale droplet (so it executes old code / old migrations — and sees leftover files like a phantom `.profile.d`). `cf start` stages the freshly-uploaded package, so migrating from the start command guarantees the new code + new migrations run against the new droplet before any traffic. No `--var DATABASE_URL` needed — credentials arrive via the bound CUPS.

If the app needs additional secrets (e.g. `SLACK_WEBHOOK_URL`, third-party API keys):

1. Store the value as a GitLab CI/CD variable per the **GitLab CI/CD variables** convention in `stackit-cloud-foundry-knowledge` (`<APP_ENV_VAR>_<STAGE>`).
2. Forward it in both deploy jobs' `variables:` blocks in `.gitlab-ci.yml` under the env var's own name:

   ```yaml
   variables:
     CF_SPACE:          $CF_SPACE_LIVE
     SLACK_WEBHOOK_URL: $SLACK_WEBHOOK_URL_LIVE
   ```

3. Add its name to one of the two loops in the template's "Configuring app environment" section, which runs **before `cf start`** — *required* (the deploy aborts when unset) or *optional* (`[ -n "${VAL}" ] && cf set-env`, skipped when unset). Each loop sets app env var `${VAR}` from the job variable of the same name. Never put secrets in the manifest `env:` block, which is committed to git.

Ask the user which secrets the app needs.

#### 3d — `manifest-live.yml` and `manifest-preview.yml`

Update the `command` to `node scripts/cf-start.js` and remove `DATABASE_URL` /
`MIGRATOR_DATABASE_URL` from `env:` in both files. The `services:` block is managed
by the deploy script via `cf bind-service`, so no `services:` entry is needed here.

```yaml
# manifest-live.yml
applications:
  - name: <CF_SPACE_LIVE>   # e.g. myapp-live — hardcoded, no substitution
    command: node scripts/cf-start.js
    env:
      NODE_ENV: production
      # Database credentials are injected via VCAP_SERVICES — no DATABASE_URL here
```

```yaml
# manifest-preview.yml
applications:
  - name: <CF_SPACE_PREVIEW>   # e.g. myapp-preview — hardcoded, no substitution
    command: node scripts/cf-start.js
    env:
      NODE_ENV: production
      # Database credentials are injected via VCAP_SERVICES — no DATABASE_URL here
```

If the project still has a single `manifest.yml`, delete it and add it to `.gitignore`
so a locally-generated copy does not accidentally overwrite the two-file setup:

```bash
git rm <app-dir>/manifest.yml    # if tracked
echo "manifest.yml" >> <app-dir>/.gitignore
```

#### 3e — `.gitlab-ci.yml`

The deploy jobs need no database variables — credentials arrive through the bound CUPS:

```yaml
.deploy:
  stage: deploy
  image: cloudfoundry/cli:8.18.4 # pin, not :latest - see note below
  before_script:
    - cf api "$CF_API"
    - cf auth "$CF_SA_USERNAME" "$CF_SA_PASSWORD"
  script:
    - sh scripts/cf-deploy.sh

deploy-live:
  extends: .deploy
  variables:
    CF_SPACE:       $CF_SPACE_LIVE
    CF_SA_USERNAME: $CF_SA_USERNAME_LIVE
    CF_SA_PASSWORD: $CF_SA_PASSWORD_LIVE

deploy-preview:
  extends: .deploy
  variables:
    CF_SPACE:       $CF_SPACE_PREVIEW
    CF_SA_USERNAME: $CF_SA_USERNAME_PREVIEW
    CF_SA_PASSWORD: $CF_SA_PASSWORD_PREVIEW
```

> [!NOTE]
> **Pin the CF CLI image; don't use `:latest`.** A deploy job stops the app before pushing under the recreate strategy, so its base image must not change underneath it. `:latest` also hides staleness rather than preventing it — `governmentpaas/cf-cli`, long a common choice, is abandoned upstream and still serves cf **8.7.1 (2023-06)** from that tag, which is how a two-year-old CLI passes for current. Prefer the official `cloudfoundry/cli` at an explicit version and bump it deliberately.
>
> That image is Alpine and ships **neither `bash` nor `jq`**. The `sh scripts/cf-deploy.sh` invocation above is fine, but add `apk add --no-cache bash jq` to `before_script` if your deploy script needs either.

The **build job** replaces all the manual copy/config steps with a single call to the bundler script:

```yaml
    - <package-manager> run build
    - sh scripts/cf-prepare-standalone.sh
```

Replace `scripts/cf-prepare-standalone.sh` with [templates/cf-prepare-standalone.sh](templates/cf-prepare-standalone.sh) from this skill (the `cloud-foundry-deployment` skill created a base version without Prisma; this one adds Prisma client, schema, and CLI copy). It handles static assets, CF config files, Prisma files, `.npmrc`, npm version pinning, and `package-lock.json` generation in one place.

Also copy [templates/cf-complete-prisma-cli.js](templates/cf-complete-prisma-cli.js) into the project's `scripts/` folder — `cf-prepare-standalone.sh` invokes it (`node scripts/cf-complete-prisma-cli.js "${STANDALONE}"`) to make the bundled CLI self-contained (see the note below). It is a build-time helper only; it is not run on the dyno.

**Package managers (npm/pnpm):** the bundle is shipped npm-shaped so the CF buildpack stages either identically — see the **Standalone Bundle: Package Managers** section in [`stackit-cloud-foundry-knowledge`](../stackit-cloud-foundry-knowledge/SKILL.md).

> **The `prisma-cli/` bundle must be self-contained.** After `cp -rL node_modules/prisma prisma-cli`, the helper `scripts/cf-complete-prisma-cli.js` (invoked by `cf-prepare-standalone.sh`) mirrors the CLI's **full transitive dependency closure** — not just the `@prisma/*` scope — into `prisma-cli/node_modules/` (excluding `@prisma/dev`/`@prisma/studio-core`/`@prisma/client`). This is required because `migrate deploy` loads `@prisma/config`, which eagerly imports non-`@prisma` runtime deps (`deepmerge-ts`, `c12`, `effect`, `empathic`). Resolving those from the app-root `node_modules` breaks: Next's standalone tracer copies only the partial/CJS files a prod consumer reached there (e.g. just `deepmerge-ts/dist/index.cjs`), so the ESM-only `@prisma/config` import of `index.mjs` fails with `ERR_MODULE_NOT_FOUND`. Mirroring the whole closure next to the CLI makes it resolve every dep locally and completely.

## Credential Rotation

To rotate database credentials without a full CI pipeline run:

```bash
# Re-run the setup script (rotates passwords, updates CUPS automatically)
bash <skill-dir>/scripts/setup-cf-postgres-database.sh [same args as before]

# Then restart the app; cf-start.js reads the new VCAP_SERVICES at startup:
cf target -o <CF_ORG> -s <CF_SPACE_LIVE>
cf restart <app-name>
```

No GitLab CI/CD variable updates required.

## Granting CREATEROLE to a User (v3alpha API)

> **Background / rationale.** The step-by-step walkthrough is under **Instructions → Enable an app whose migrations create Postgres roles** (Procedures A and B). This section and the next keep the full "why" — the AWS-Lambda parity, the PG16 ADMIN-OPTION membership chain, and the shared-cluster coupling.

Some applications' migrations create Postgres roles themselves (e.g. role-based
RLS schemas like the Platform Service (PS): static roles at migration time
plus per-user roles at runtime via `SECURITY DEFINER` triggers). Those fail on
STACKIT Flex with `permission denied to create role` because nothing short of
STACKIT's internal `postgres` superuser has `CREATEROLE` — the stable user
API/CLI only knows the `login` and `createdb` roles.

The **v3alpha API** additionally supports `createrole`, and a `PATCH` updates
an existing user's roles **in place without rotating the password** (confirmed
by STACKIT support, applied successfully 2026-06-10).

Like the user creation in the main flow, this step needs a **STACKIT** permission —
`postgres-flex.user.update`, carried by project-scope `editor` or by the
service-scoped `postgres-flex.editor`. A CF-only operator gets a `403` from the
STACKIT API, so check the STACKIT plane before assuming the payload is wrong:

```bash
BASE="https://postgres-flex-service.api.eu01.stackit.cloud/v3alpha1/projects/<PROJECT_ID>/regions/<REGION>/instances/<INSTANCE_ID>"

# 1. Find the numeric user id
stackit curl "${BASE}/users"

# 2. Update roles in place (Content-Type header is mandatory — 415 otherwise)
stackit curl "${BASE}/users/<USER_ID>" -X PATCH \
  -H "Content-Type: application/json" \
  --data '{"roles":["createdb","login","createrole"]}'

# 3. Verify in Postgres
psql "<admin-uri>" -t -A -c "SELECT rolname, rolcreaterole FROM pg_roles WHERE rolname = '<user>';"
```

Grant it to the **migrator user only** — runtime role creation typically runs
through `SECURITY DEFINER` trigger functions owned by the migrator, so the
operator stays unprivileged. **Never drop/recreate the migrator user
afterwards** (password rotation is fine) — `SECURITY DEFINER` functions are
bound to their owner role.

### Post-migration bootstrap grants

RLS apps usually need role-membership grants that the schema migrations
themselves do **not** perform — on AWS they live in a DB-init Lambda. The CF
equivalents, run via the `<base>-db-migrator` CUPS uri **after the first
successful migration** (the roles don't exist before it):

```sql
-- 1. Operator membership (Lambda line 128): without it the app — connected as
--    the operator — cannot SET ROLE into the per-user RLS roles and gets
--    permission-denied on the RLS tables (migrations grant table privileges
--    to the RLS roles, not to the operator). Run once per stage, as that
--    stage's migrator:
GRANT "admin-access" TO <stage_operator>;

-- 2. Cross-stage migrator grant (Lambda line 129): Postgres roles are
--    cluster-wide on a shared instance (AWS shares one RDS instance across
--    stages just like the shared Flex instance), so the FIRST stage's
--    migrator creates the app's static roles and holds the implicit ADMIN
--    OPTION (PG16+). Every LATER stage's migration then fails on bare
--    role-to-role grants ("permission denied to grant role … Only roles with
--    the ADMIN option may grant this role"), and its runtime triggers would
--    fail the same way. On AWS this never bites because the Lambda runs once
--    PER STAGE as the RDS master user (which created "admin-access") and
--    grants each stage's migrator ADMIN OPTION on it; granting the root role
--    alone suffices because the migrations grant the other static roles TO
--    "admin-access" WITH ADMIN OPTION, and PG16+ grant authority flows
--    through the membership chain. On STACKIT Flex there is no master with
--    CREATEROLE, so the grant must come from the first stage's migrator
--    instead — run BEFORE deploying the next stage:
GRANT "admin-access" TO <next_stage_migrator> WITH ADMIN OPTION;
-- (granting the other static roles too is harmless belt-and-braces, but the
--  membership chain via the root role already covers them)
```

Verify with:

```sql
SELECT u.rolname AS member, r.rolname AS member_of, m.admin_option
FROM pg_auth_members m
JOIN pg_roles r ON m.roleid = r.oid
JOIN pg_roles u ON m.member = u.oid
WHERE u.rolname LIKE '<base-underscored>%';
```

The shared-cluster coupling in grant 2 is the strongest argument for a
**dedicated Flex instance per service (or per stage)** — separate clusters
remove it entirely.

## Loop Exit Conditions

- ✅ `cf services` in each app space shows both CUPS (`*-db-operator`, `*-db-migrator`)
- ✅ `cf-start.js`, `cf-migrate.js`, and `cf-complete-prisma-cli.js` present in `scripts/`
- ✅ App starts and connects to the database after deployment
- ❌ `psql: could not connect` → on a correctly configured instance this is **expected**: the ACL admits the CF foundation's egress, not your laptop. Run the script from inside CF (`cf ssh`, or `cf run-task -k <droplet-size>`), or add your public IP to the ACL for the duration and remove it afterwards. `--acl` replaces the whole list, so pass the existing CIDRs plus `<your-ip>/32`, and expect about a minute after the update reports success before the connect stops timing out (seen 2026-11-17). Do not "fix" it by widening the ACL permanently — see the `stackit-postgres-flex-instance` skill
- ❌ CUPS not found in `cf services` → check that the script targeted the correct space
- ❌ App fails to start with `No user-provided service ending in "-db-operator" found` → check that `cf bind-service` ran successfully in the deploy script
- ❌ Same error repeats 3+ times → explain and suggest manual intervention

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| **Secrets printed in clear in the deploy job log**, as removed entries of the push diff (`-  NEXTAUTH_SECRET: …`, `-  NPM_TOKEN: <base64>`) | `cf push` diffs "current app env vs. manifest" before uploading; anything set via `cf set-env` is in the app env but not the manifest, so it renders as a removal **with its value**. Pushing *before* `set-env` (as this template does) does **not** help — from the second deploy onward the previous run's values are already there | `cf push --redact-env` (the template does this). Then **rotate every secret** that already reached a job log — the flag stops recurrence, it does not un-leak |
| `permission denied to create role` during **setup** | STACKIT Flex admin user lacks `CREATEROLE` — this is always the case on STACKIT | Pass `--stackit-project-id` and `--stackit-instance-id`; the script uses the STACKIT CLI for user creation instead of `psql CREATE USER` |
| `permission denied to create role` during **app migrations** | The app's schema creates PG roles itself (e.g. role-based RLS) and the migrator user lacks `CREATEROLE` | Grant `createrole` to the migrator via the v3alpha API `PATCH` — see **Granting CREATEROLE to a User** above |
| `psql: could not connect` | Expected — the ACL admits only the CF foundation's egress | Run from inside CF (`cf ssh`, `cf run-task -k <droplet-size>`), or add your IP for the duration and remove it afterwards |
| `permission denied` after migration | New tables not covered by initial GRANT | `cf-migrate.js` re-grants after every migration — ensure it ran successfully |
| `No "-db-operator" service found` at app startup | CUPS not bound to the app | Check `cf services` and re-run `cf bind-service` in the deploy script |
| `BuildpackCompileFailed — prisma: not found` | CF buildpack re-runs `npm rebuild` | The template `cf-prepare-standalone.sh` writes `ignore-scripts=true` into the bundle `.npmrc` — make sure the project uses the current template |
| `cf create-user-provided-service` fails with duplicate | Script re-run with existing CUPS | Script uses `update` if CUPS exists — idempotent |
| Credentials not refreshed after `cf restart` | CUPS was not updated before the restart | Re-run the setup script first, then `cf restart` |
| `The datasource.url property is required` in migration task | Prisma 7: no `url` in `schema.prisma`, `prisma.config.ts` not in bundle | `cf-migrate.js` writes a runtime `prisma.config.js` — ensure the template version is in use |
| `PrismaClientInitializationError` in migration task | Prisma 7: `new PrismaClient()` with no args rejected when schema has no `url` | Use `prisma db execute --stdin` for re-grant (template already does this) |
| `Error running task: App is not staged` (migration), or migration runs **old** code / `Cannot find module scripts/…` / a phantom `.profile.d` in the droplet | A pre-start `cf run-task` was used to migrate, but `cf push --no-start` does **not** stage a droplet — so the task hits no droplet (fresh app) or the **previous** deploy's stale droplet | Migrate **at start**, not via a pre-start run-task: `cf start` stages the fresh package and the web start command (`cf-start.js` → `cf-migrate.js`) migrates before serving. The templates already do this |
| App start / migration `FAILED` but no error in the CI trace | `cf start` reports only success/failure, not the start command's stdout/stderr | The template wraps it in `if ! cf start …; then cf logs "$APP" --recent; exit 1; fi` — the migration/start output is dumped into the CI log. Inspect it there |
| Need to force a clean stage (genuinely stuck app/cache state) | App-GUID-scoped buildpack cache or app metadata in a bad state | Run once with `CF_RESET=true` (the template deletes + recreates the app first → fresh GUID → empty cache). CUPS survive; re-set any `cf set-env` secrets afterwards. Default `CF_RESET` off |
| `cp -r node_modules/prisma` copies a dangling symlink | pnpm stores packages as symlinks into `.pnpm/` | Use `cp -rL` to dereference symlinks when copying prisma-cli |
| `migrate deploy` crashes with `ERR_MODULE_NOT_FOUND: Cannot find module '.../deepmerge-ts/dist/index.mjs' … Did you mean index.cjs?` (imported from `@prisma/config`) | `@prisma/config` eagerly imports non-`@prisma` deps (`deepmerge-ts`, `c12`, `effect`, `empathic`) and resolved them from the app-root `node_modules`, where Next traced only the partial/CJS files a prod dep reached (a transitive bump like `mailparser → html-to-text@10` can flip `deepmerge-ts` into the prod tree along just its CJS path) | Make the prisma CLI **self-contained**: mirror its full transitive dependency closure (not just `@prisma/*`) into `prisma-cli/node_modules/` — the template's `cf-prepare-standalone.sh` does this via `scripts/cf-complete-prisma-cli.js` |
| OOM during CF staging (`npm install`) | npm 11 (buildpack default) runs out of memory on large `node_modules` trees | Pin `engines.npm: "10.x"` in the standalone `package.json` |
| `npm install` takes 40–60s on every deploy | No `package-lock.json` in the standalone bundle, so npm resolves from scratch | Pre-generate `package-lock.json` in a clean temp dir during CI build, **seeded with the committed lockfile** so locked versions are kept, not re-resolved (the template does this) |
| Web crash-loops right after a deploy with an error that matches **no code change** (e.g. Next `TypeError … (reading 'validationLevel')`) | The bundle lock was generated **unseeded**, so a floating range resolved to a release published after the build — the droplet runs a different version than `.next` was built with (build/runtime skew) | Seed the lock generation with the committed `package-lock.json` (current template); redeploy |
| App crashes immediately (12 MB RAM, `state: crashed`) with `scripts/` in `.cfignore` | `cf push` runs from inside `.next/standalone/`; any `scripts/` entry in `.cfignore` strips `cf-start.js` before upload — CF then tries to run a file that does not exist | Remove `scripts/` from `.cfignore`. `.next/standalone/scripts/` holds the CF runtime scripts (`cf-start.js`, `cf-migrate.js`) — which must be uploaded — plus the build-time helper `cf-complete-prisma-cli.js` (harmless on the dyno, never invoked there) |
| `migrate deploy` fails with `P3009 … migration … failed`, and **every later deploy** refuses to run | A **destructive** migration (drops/rewrites, written to assume **empty** tables — e.g. a greenfield schema cutover) ran against a **populated** shared preview/staging DB with test data. Prisma records the failure in `_prisma_migrations` and blocks all further migrations until it's resolved | The migration was only ever meant for empty tables → **wipe and redeploy**. Wipe as the **migrator** user (see the reset gotcha below — plain `migrate reset` fails on STACKIT), then `prisma migrate deploy` re-applies the whole chain. Don't `migrate resolve --applied` a genuinely-partial destructive migration; it leaves the schema half-transformed |
| `P3009` after a migration that failed **partway**, with the schema left half-changed (e.g. a constraint the migration dropped is gone, but its replacement was never added) | **Prisma does not wrap these migrations in a single transaction** — statements that ran before the failure stay **committed**. `_prisma_migrations.applied_steps_count = 0` is bookkeeping about a migration that never *completed*; it is **not** evidence that its effects were undone. Reproducing the run locally under `psql --single-transaction` manufactures a rollback that never happens on deploy, and will mislead you | **Read the real schema before choosing the verb.** For a non-destructive migration, make it converge from the partial state — `DROP … IF EXISTS`, `WHERE`-guarded `UPDATE`s, re-addable constraints — so it is safe to replay, then `migrate resolve --rolled-back <name>` and let the next deploy re-apply it. Replayability is not optional here: the crash-looping web process re-runs `cf-migrate.js` on **every** restart. `--applied` would strand the half-state permanently. (Contrast the row above: that one *is* destructive and empty-tables-only, so wipe-and-redeploy is right there — pick by which kind you have) |
| A migration `UPDATE` reports **0 rows** on a table you know has matching rows, and a following `ALTER TABLE … ADD CONSTRAINT` fails with `23514 … check constraint … is violated by some row` | The table carries **`FORCE ROW LEVEL SECURITY`**, which applies its tenant-isolation policy to the **table owner** as well — and the migrator owns the app tables. `app.current_tenant_id` is unset during a migration, so the policy matches nothing and the backfill silently touches 0 rows, while `ADD CONSTRAINT` validation scans **every** row regardless of RLS and trips over the un-migrated ones. Tables with plain `ENABLE ROW LEVEL SECURITY` are unaffected — the owner bypasses those. **Masked on a fresh/empty DB**, so it sails through CI and surfaces only against a populated preview/live DB | Bracket the backfill: `ALTER TABLE … NO FORCE ROW LEVEL SECURITY;` → `UPDATE`s → `ALTER TABLE … FORCE ROW LEVEL SECURITY;`. The enclosing `ALTER TABLE`s hold an `ACCESS EXCLUSIVE` lock until commit, so no concurrent session observes the relaxed state, and the original flags are restored. Verify afterwards that `pg_class.relforcerowsecurity` is back to `true`. To reproduce this locally at all you need a **non-superuser** owning role — a superuser or `BYPASSRLS` role bypasses RLS entirely and hides the bug |
| `cf run-task` fails before your command runs, with `Copying into the container failed: … tar: … Cannot open: No space left on device` | The task inherits a **default disk quota** too small to hold the droplet, so it dies while the droplet is being *copied in*. Reads like a container/platform bug rather than a quota, because the failure is in the copy step and never reaches your command | Pass an explicit quota matching the app's processes, e.g. `cf run-task <app> -k 3G -m 512M --command …`. Check `cf app <app>` for the per-process disk figures and match the largest |
| A `cf run-task` "succeeded" but nothing changed | `cf run-task`'s own exit code only means the task was **accepted** for execution — it says nothing about the outcome, and the task's stdout goes to the app log, not your terminal | Treat `cf tasks <app>` as the verdict (`SUCCEEDED`/`FAILED`; a non-zero script exit shows there), and read the output with `cf logs <app> --recent` |
| `prisma migrate reset` fails with `P3016 … must be owner of view "pg_stat_kcache_detail"` (or another extension view) | STACKIT Flex installs monitoring extensions (`pg_stat_kcache`, `pg_stat_statements`, …) whose **views are owned by a STACKIT admin role**. `reset` can't `DROP SCHEMA public` (not owner) and its object-by-object fallback then chokes on those admin-owned views. **Its best-effort pass may already have dropped `_prisma_migrations` + your app tables before erroring** — leaving a half-wiped DB where `migrate resolve` also fails (`… without migrations table`) | Don't use `reset` on STACKIT. As the **migrator** (which owns the app objects), drop only your own: `DROP OWNED BY <migrator> CASCADE` — or targeted `DROP TABLE <app>_* CASCADE` + `DROP TABLE _prisma_migrations` + `DROP TYPE <app>_*`, run via `prisma db execute --file wipe.sql` — then `prisma migrate deploy` rebuilds from scratch. Leaves the admin-owned extension views untouched |
| **Intermittent** `invalid input syntax for type uuid: ""` from a query on a tenant-scoped table (**GUC-based RLS** only) — fails on some requests, works on others, and only once the table has rows | A **placeholder GUC** (dotted name, e.g. `app.current_tenant_id`) used in a GUC-based RLS policy — `USING (tenant_id = current_setting('app.current_tenant_id', true)::uuid)`. **Postgres footgun:** once a pooled connection has *ever* run `set_config('app.current_tenant_id', <uuid>, true)` (transaction-local, e.g. via a `withTenantContext` wrapper), `current_setting(..., true)` reads back as the **empty string `''` — not NULL** — on later transactions that don't set it. A query that scans the table **without** a tenant context (a cross-tenant *bootstrap* lookup keyed on a different GUC) then evaluates `''::uuid` → throws. **Intermittent** because it only fires on a pooled connection previously used for a tenant-scoped query; **masked on an empty table** (RLS `USING` is evaluated per scanned row, so zero rows → never evaluated), which is why it hides in fresh-DB testing and surfaces after the first insert | Guard **every** `current_setting(...)::uuid` cast in GUC-based RLS policies with `NULLIF`: `tenant_id = NULLIF(current_setting('app.current_tenant_id', true), '')::uuid` — `''` → NULL → `NULL::uuid` = NULL (matches nothing, no cast error); a real uuid is unchanged, so tenant-scoped access via `withTenantContext` is unaffected. The only table that actually needs it is the one queried *without* a tenant context (the bootstrap lookup); the rest are latent until some code path queries them outside `withTenantContext`, so guard them all. `set_config(..., false)` (session-scope) leaks the same way across the pool — prefer transaction-local `true` and `NULLIF`-guard regardless |
| Startup log: `SECURITY WARNING: The SSL modes 'prefer', 'require', and 'verify-ca' are treated as aliases for 'verify-full'` (from `pg`/`pg-connection-string`) | The CUPS URIs carry `sslmode=require` (baked in by `setup-cf-postgres-database.sh`). **node-postgres currently resolves `require`→`verify-full`** (full cert + hostname verification) and it works — but a future major (**pg v9**) will switch to libpq semantics where `require` = encrypt-only (**no** verification). Left as-is, an upgrade would **silently downgrade** DB TLS. Cosmetic today, a security regression later | The CUPS keep `sslmode=require` (libpq-safe — the **psql-based setup script** uses it, and `verify-full` there would need an `sslrootcert` CA it doesn't have). The **Node** runtime pins `verify-full` on the URI **variables** so every consumer inherits it — `cf-start.js` (`DATABASE_URL`/`MIGRATOR_DATABASE_URL`) and `cf-migrate.js` (`migratorUri`→`prisma migrate deploy` **and** `operatorUri`→the `pg.Client` re-grant). Pin at the **variable definition**, not at one `process.env.DATABASE_URL =` site — a raw `new Client({connectionString: migratorUri})` elsewhere still warns. Regex only rewrites `require\|prefer\|verify-ca`, leaves `disable`/absent alone. Verified `verify-full` also works for the Prisma migrate engine (Rust) on STACKIT, not just node-postgres |

> [!TIP]
> **Guard against the placeholder-GUC footgun recurring — lint `pg_policies` in CI.** The `NULLIF` fix above is easy to forget the moment someone adds a new tenant-scoped table with a fresh `USING (tenant_id = current_setting('app.current_tenant_id', true)::uuid)` policy — and, being masked on an empty table, it sails through unit tests and fresh-DB smoke tests, then surfaces in production after the first insert. Make the invariant self-enforcing with a cheap CI test that queries `pg_policies` against a migrated throwaway DB and fails if **any** policy's `qual`/`with_check` casts `current_setting('app.current_tenant_id', …)` to `uuid` without a wrapping `NULLIF(…, '')`. It's the highest-ROI RLS test there is: no seeding, runs in milliseconds, and it permanently blocks the whole class of regression as tables/policies accrue. (Reference implementation in a production project: an `rls-tenant-guard.test.ts` — a `pg_policies` lint plus a poisoned-connection repro, both gated on `DATABASE_URL_TEST` and sharing the `prisma migrate deploy` harness.)
>
> **The same harness catches the `FORCE`-RLS backfill footgun.** Both bugs share a shape — *invisible on an empty database, therefore invisible to CI* — so the cheapest guard is the same one: against a migrated throwaway DB, assert that no migration performs an `UPDATE`/`INSERT` on a table whose `pg_class.relforcerowsecurity` is `true` without bracketing it in a `NO FORCE` / `FORCE` pair, and that every table ends the migration chain with the `relrowsecurity` / `relforcerowsecurity` flags it started with. A blunter but still effective version: seed one row per tenant-scoped table **before** running the chain in CI, which turns every silently-skipped backfill into a loud constraint failure. Fresh-DB migration testing is the blind spot both bugs live in — closing it is worth more than either individual check.
