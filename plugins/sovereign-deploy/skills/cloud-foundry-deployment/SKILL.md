---
name: cloud-foundry-deployment
description: >-
  Sets up CI/CD deployment of a Next.js app to Cloud Foundry via GitLab pipelines.
  Creates CF service accounts, wires GitLab CI/CD variables, generates all required
  config files, triggers the pipeline, and verifies the deployment succeeded. Use when
  deploying a Next.js app to CF for the first time or fixing a broken deployment. Works
  with any CF provider (STACKIT, SAP BTP, IBM Cloud, anynines, etc.).
allowed-tools: ["Bash", "mcp__claude_ai_gitlab__*", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    cloud-foundry-logme-service
    stackit-cloud-foundry-knowledge
  suggests: >-
    git-essentials:gitlab-knowledge
---

# Cloud Foundry Deployment via GitLab CI/CD

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Recommended Topology** section to suggest the right CF org name and space naming scheme (Phase 1: `<app>-live` / `<app>-preview` inside `launchpad`; Phase 2+: `live` / `preview` inside a dedicated org). If the user hasn't specified a CF org, ask which phase applies before generating config files.

---

## Context

This skill deploys a **Next.js app** to **Cloud Foundry** using a **GitLab CI/CD pipeline**.
It works with any CF provider — STACKIT, SAP BTP, IBM Cloud, anynines, etc.

- The app is built once using `next build` with `output: "standalone"`
- The standalone bundle is pushed to CF directly — no `npm install` on CF during staging
- Two CF spaces are used: **live** (`main`) and **preview** (the integration branch, e.g.
  `develop`) — **not** every feature branch. Deploying each feature branch into one shared
  preview space looked cheap and made preview unstable as branches multiplied (they overwrite
  each other's app, env and database state); two production projects both stopped doing it.
- GitLab environments are named **stage first, component second**: `live/app`, `preview/app`
  (or `live/api`, `preview/ui`, … for several deployables, and
  `live/platform-preconfiguration` for a Platform Service preconfiguration job). A secret
  differs per stage, so it gets one CI/CD variable entry per stage under the same name, scoped
  to exactly the environment that needs it (`live/api`, keeping a backend-only secret out of the
  frontend deploy); the scope picks the stage's value, with no `_LIVE`/`_PREVIEW` mapping
  (`gitlab-knowledge` § *CI/CD variables*). Keep the names stable — never the branch name.
  Renaming later is a new environment to GitLab (history restarts, protection rules and scoped
  variables must be recreated), so pick the names up front.
- CF service accounts are created per-space using `space-scoped-service-account`
- Credentials are stored as GitLab CI/CD variables

## Prerequisites

Before starting, confirm with the user:

- [ ] `cf` CLI v8 installed (`winget install --id CloudFoundry.CLI.v8 --exact` on Windows; other platforms in [`stackit-cloud-foundry-knowledge`](../stackit-cloud-foundry-knowledge/SKILL.md) → *Installing the cf CLI*)
- [ ] `glab` CLI installed and authenticated (`glab auth login`)
- [ ] `jq` installed (the setup script and Phase 2c both use it)
- [ ] CF API endpoint (e.g. `https://api.system.01.cf.eu01.stackit.cloud` for STACKIT)
- [ ] CF org name and two space names (live + preview)
- [ ] GitLab project accessible from current git remote

## Instructions

### Phase 1 — Generate Config Files

1. **next.config.ts** — add `output: "standalone"` to the Next.js config:

   ```ts
   output: "standalone",
   ```

   > **Why standalone?** Two reasons: (1) CF staging containers have limited memory — running `npm install` for a heavy Next.js app (with deps like pdfjs, tesseract, etc.) causes OOM failures. Standalone bundles all required modules at build time so CF never needs to run `npm install`. (2) Efficiency — the app is built once in the CI build job and the resulting bundle is pushed directly in the deploy job, avoiding any redundant work.

2. **Two CF manifests** — one per space, with hardcoded app names. This avoids CF
   variable substitution (`--var app-name=…`) and lets each file declare the correct
   routes independently.

   **`<app-dir>/manifest-live.yml`:**

   ```yaml
   ---
   applications:
     - name: <CF_SPACE_LIVE>   # e.g. myapp-live
       memory: 1G
       disk_quota: 2G
       instances: 1
       buildpacks:
         - nodejs_buildpack
       command: node server.js
       env:
         NODE_ENV: production
       health-check-type: http
       health-check-http-endpoint: /
   ```

   **`<app-dir>/manifest-preview.yml`:**

   ```yaml
   ---
   applications:
     - name: <CF_SPACE_PREVIEW>   # e.g. myapp-preview
       memory: 1G
       disk_quota: 2G
       instances: 1
       buildpacks:
         - nodejs_buildpack
       command: node server.js
       env:
         NODE_ENV: production
       health-check-type: http
       health-check-http-endpoint: /
   ```

   If the project already has a single `manifest.yml`, delete it and gitignore the name
   (a user might generate one locally for manual `cf push`):

   ```bash
   git rm <app-dir>/manifest.yml    # if tracked
   echo "manifest.yml" >> <app-dir>/.gitignore
   ```

   > **Secrets and env vars:** The `env:` block is for non-sensitive, version-controlled
   > config only (e.g. `NODE_ENV`). API keys, webhook URLs, tokens, and any other secrets
   > must never go into a manifest — they would be committed to git. Inject them via
   > `cf set-env` in `scripts/cf-deploy.sh` instead (see step 7).

3. **\<app-dir\>/Procfile**:

   ```text
   web: node server.js
   ```

4. **\<app-dir\>/.cfignore** — `cf push` runs from inside `.next/standalone/`, so only
   exclude files that may end up there but must not be uploaded:

   ```text
   .next/cache/
   *.tsbuildinfo
   .env*
   node_modules/
   ```

   > **Do not exclude `scripts/`** — the CF runtime scripts (`cf-start.js`,
   > `cf-migrate.js`, `cf-deploy.sh`) live there and must be uploaded.
   >
   > `node_modules/` is excluded because the build step generates `package.json` and
   > `package-lock.json` in the standalone dir (via `cf-prepare-standalone.sh`). The CF
   > nodejs buildpack installs from the lock file using its module cache — much faster
   > than uploading the full `node_modules/` tree.

5. **package.json** — pin Node.js version to match CI (replace `X` with the version used
   in your CI image, e.g. `22.x` for `node:22-alpine`):

   ```json
   "engines": { "node": "X.x" }
   ```

   > **Why the toolchain is pinned — and why the lock file must be generated with CI's npm.**
   > The deploy model is "build the app **once** in CI as a standalone bundle, then push that
   > **prebuilt** bundle into a **resource-constrained CF staging/runtime container** that only
   > installs production deps from `package-lock.json` (step 6) — it never re-resolves the tree."
   > That makes the lock a **build artifact of one specific npm**, and CI's `npm ci` is *strict*: it
   > fails the whole pipeline if the lock doesn't match what that npm resolves. `node:22-alpine`
   > ships **npm 10**, so the lock must be an npm-10 lock. Regenerating it with a **newer local npm**
   > (e.g. npm 11) silently reshuffles optional/transitive deps — classically the `@emnapi/*` wasm
   > packages — into a lock npm 10 rejects as out-of-sync, and every job dies in `before_script`.
   > To refresh the lock, use the CI npm: `npx -y npm@10 install --package-lock-only`, then validate
   > with `npx -y npm@10 ci` before pushing. Never hand a newer-npm lock to a pinned-npm pipeline.

6. **`scripts/cf-prepare-standalone.sh`** — copies static assets, CF config files,
   `.npmrc`, and a pre-generated `package-lock.json` into `.next/standalone/` so that
   `cf push` can run directly from there without npm needing to resolve deps at staging time.

   > **The bundle lock is generated *seeded with the committed `package-lock.json`*** — npm then
   > keeps every already-locked version that satisfies its range and only resolves what is
   > genuinely missing. An unseeded generation re-resolves **all** floating ranges at deploy
   > time, so the droplet drifts from the versions the build used whenever upstream releases
   > between build and deploy. Next.js breaks hard on that skew: a `.next` built by 16.2.12
   > crash-loops under a 16.3.0 runtime (`TypeError: Cannot read properties of undefined
   > (reading 'validationLevel')` — the newer server reads `experimental.instantInsights`
   > off the older serialized config), turning an unrelated redeploy into an outage.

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

   Copy [templates/cf-prepare-standalone.sh](templates/cf-prepare-standalone.sh) into the
   project's `scripts/` folder. If the project later adds a Postgres database with
   Prisma, this script is replaced with a version that also copies the Prisma client and
   migration files.

7. **`scripts/cf-deploy.sh`** — targets the CF space, injects secrets, selects the correct
   manifest, and pushes the app.

   Copy [templates/cf-deploy.sh](templates/cf-deploy.sh) into the project's `scripts/`
   folder. Then:

   **a) Add secrets via `cf set-env`** — ask the user which app-specific secrets the app
   needs (e.g. `SLACK_WEBHOOK_URL`, third-party API keys) and add each name to one of the
   two loops in the template's "Configuring app environment" section — *required* (the
   deploy aborts when unset) or *optional* (`[ -n "${VAL}" ] && cf set-env`, skipped when
   unset). Each loop sets app env var `${VAR}` from the job variable of the same name.
   Never put secret values in the manifest `env:` block — they would be committed to git.

   **b) Store each secret as a GitLab CI/CD variable** per the **GitLab CI/CD variables**
   convention in `stackit-cloud-foundry-knowledge` (`<APP_ENV_VAR>_<STAGE>`).

   **c) Forward it in both deploy jobs' `variables:` blocks** under the env var's own name
   (see step 8), e.g. `SLACK_WEBHOOK_URL: $SLACK_WEBHOOK_URL_LIVE`.

   **d) Write an optional secret's runtime consequence down once.** The optional loop lets
   the deploy succeed with the variable unset, so what the app then does is the only thing
   separating "off by design" from "silently broken". State that consequence once, in the
   source file that implements it (e.g. `Details: src/lib/email/smtp-sender.ts`), and have
   `.env.example`, the `.gitlab-ci.yml` variable inventory, the manifests and
   `cf-deploy.sh` point there — copies of a claim about code behavior go stale together.
   Where copies exist, `git grep -n <VAR>` whenever its semantics change and fix every hit
   in the same commit.

8. **.gitlab-ci.yml** — build + deploy pipeline using standalone output:
   See [templates/gitlab-ci.yml](templates/gitlab-ci.yml) as a template.
   Key variables to adapt: `CF_API`, `CF_ORG`, `CF_SPACE_LIVE`, `CF_SPACE_PREVIEW`.

   The template ships a `workflow:` block that runs **branch-push pipelines only** (no detached
   MR pipelines) to prevent duplicate pipelines robustly — keep it. Don't dedup with
   `$CI_OPEN_MERGE_REQUESTS`: it's empty on the push that precedes/creates the MR, so the branch
   and MR pipelines both run for that commit. If a project needs MR-only pipelines instead (e.g. to
   read `$CI_MERGE_REQUEST_*` in a job), flip the model in that one block rather than mixing both.

   For each secret identified in step 7, add it to both deploy job `variables:` blocks:

   ```yaml
   deploy-live:
     variables:
       CF_SPACE:             $CF_SPACE_LIVE
       CF_SA_USERNAME:       $CF_SA_USERNAME_LIVE
       CF_SA_PASSWORD:       $CF_SA_PASSWORD_LIVE
       SLACK_WEBHOOK_URL:    $SLACK_WEBHOOK_URL_LIVE
   ```

### Phase 1b — Native OS packages (optional, multi-buildpack)

Only needed when the app shells out to an **OS-level binary** at runtime (e.g. `poppler-utils`
for `pdftoppm`/`pdftotext`, `ghostscript`, `imagemagick`). The nodejs buildpack alone can't
supply these — stack a **community supply buildpack** ahead of it.

**STACKIT (like most commercial CF) registers only the standard *system* buildpacks** —
`staticfile, java, ruby, dotnet_core, nodejs, go, python, php, binary, nginx, r` (confirm with
`cf buildpacks`). Community buildpacks such as `apt-buildpack` are **not** among them, so
referencing one by bare name (`- apt_buildpack`) fails staging with
`Buildpack "apt_buildpack" not found`. Reference the **packaged release archive by URL** instead:

```yaml
    buildpacks:
      # supply buildpack(s) FIRST, final (start-command) buildpack LAST
      - https://github.com/cloudfoundry/apt-buildpack/releases/download/v0.3.14/apt-buildpack-cflinuxfs4-v0.3.14.zip
      - nodejs_buildpack
```

Rules that make this reliable:

- **Packaged release zip, not the bare git repo.** apt-buildpack's README documents
  packaged-artifact usage; a plain `…/apt-buildpack` git URL is not guaranteed to stage. Use the
  release asset under `…/releases/download/…`. (STACKIT's FAQ mentions a git-URL-plus-tag form,
  but the release zip is the form verified to stage.)
- **Stack-specific.** Release zips are per stack (`cflinuxfs4`, `cflinuxfs3`) and must match the
  app's stack — check `cf app <name>` (or `cf apps`) → `stack:`. STACKIT's current default is
  `cflinuxfs4`.
- **Pin the version + record the checksum.** Pin an explicit release (`…/vX.Y.Z/…`), never a
  moving `master`/tag, and note the published SHA256 (`<zip-url>.SHA256SUM.txt`) in a manifest
  comment. Stronger posture: mirror the zip into an org-controlled store (object storage / package
  registry) and add a CI checksum gate — then the trust set no longer includes GitHub availability.
- **Order matters.** Supply buildpacks come first; the buildpack that provides the start command
  (`nodejs_buildpack`) is **last**.

**apt-buildpack config: `apt.yml`, not `Aptfile`.** Recent apt-buildpack (≥ v0.3.x) *rejects* the
legacy `Aptfile` (`**ERROR** Aptfile is deprecated. Please convert to apt.yml`). Ship an `apt.yml`
at the app-dir root:

```yaml
---
packages:
  - poppler-utils
```

> **CI `changes:` allowlist trap.** If the repo gates pipelines with a `workflow:rules`
> `changes:` allowlist (some projects do, to skip docs-only pushes), **add `apt.yml` (and any new
> buildpack-config path) to that allowlist.** Otherwise a commit that touches *only* `apt.yml`
> matches nothing, creates **no pipeline at all**, and silently skips build/deploy — the merge
> looks green because nothing ran.

**Verify at runtime, not over `cf ssh`.** A bare `cf ssh <app>` shell has `PATH=/bin:/usr/bin` —
*not* what the app process sees — so `command -v pdftoppm` there returns nothing even on a correct
deploy. Confirm via the CF launcher instead (see `stackit-cloud-foundry-knowledge` →
Live Inspection Commands).

### Phase 2 — Provision CF Infrastructure and GitLab Variables

**Step 2a — Check CF auth**

Do **not** call `cf api` before this — it resets the auth token. Run:

```bash
cf target
```

- **Authenticated** → run the script directly (Step 2b, first variant).
- **Not authenticated** → derive the passcode URL from `CF_API`: replace `api.` with
  `login.` and append `/passcode`. Confirm with the user if the pattern looks wrong for
  this provider. Then:
  1. Output the URL as a clickable markdown link in a text message so the user can open or copy it:
     `To log in, open your CF passcode URL: [<passcode-url>](<passcode-url>)`
  2. Ask for the OTP using `AskUserQuestion` (title: "CF Passcode"):
     > "Paste the one-time passcode here (via 'Other')."
  Then run the script with `--passcode "<CF_PASSCODE>"` (Step 2b, second variant).

**Step 2b — Run the script**

```bash
# Already authenticated:
bash <skill-dir>/scripts/setup-cf-infra.sh \
  --api     "<CF_API>"           \
  --org     "<CF_ORG>"           \
  --live    "<CF_SPACE_LIVE>"    \
  --preview "<CF_SPACE_PREVIEW>"

# Login needed:
bash <skill-dir>/scripts/setup-cf-infra.sh \
  --api      "<CF_API>"           \
  --org      "<CF_ORG>"           \
  --live     "<CF_SPACE_LIVE>"    \
  --preview  "<CF_SPACE_PREVIEW>" \
  --passcode "<CF_PASSCODE>"
```

Use the skill's base directory path shown at the top of the conversation for `<skill-dir>`.

See [scripts/setup-cf-infra.sh](scripts/setup-cf-infra.sh).

The script will:

- Log in to CF via SSO
- **Create the live and preview spaces** if they do not exist yet (idempotent)
- Create a `space-scoped-service-account` service instance in each space
- Extract the credentials from the service key
- Upsert `CF_SA_USERNAME_LIVE`, `CF_SA_PASSWORD_LIVE`, `CF_SA_USERNAME_PREVIEW`, `CF_SA_PASSWORD_PREVIEW` as GitLab CI/CD variables

When adding further CI/CD variables (registry credentials, app secrets), follow the **GitLab CI/CD variables** conventions in `stackit-cloud-foundry-knowledge`: purpose-prefix naming (`CF_SA_*`, `CF_DOCKER_*`, `<APP_ENV_VAR>_<STAGE>` for values that map 1:1 to the app's env contract) and a one-sentence `description` on every variable (rotation hints, masking caveats) — set via `glab api … -f description="…"`.

> **Note:** The `space-scoped-service-account` service broker is provided by STACKIT out of the box.
> On other CF providers the service name or plan may differ — check with `cf marketplace`.

### Phase 2c — Enable log drain to STACKIT LogMe (recommended)

CF only keeps a ~1–2 minute in-memory log buffer (`cf logs --recent`), so a past
incident — "an invited user couldn't log in yesterday" — can't be reconstructed. Attach a
**syslog drain** into the shared per-stage **STACKIT LogMe** store so logs are retained and
queryable for days. The store itself is provisioned once per stage by the
**[`cloud-foundry-logme-service`](../cloud-foundry-logme-service/SKILL.md)** skill — run
that first (or confirm `logme-<stage>-info` already exists in `services-<stage>`); this
phase is the **consumer** side.

Skip this phase only if the project has explicitly opted out of centralized logging.

**1. Resolve the drain URL** from the publisher's discovery CUPS (per stage):

```bash
cf target -o "<PUBLISHER_CF_ORG>" -s "services-<stage>"
DRAIN=$(cf curl "/v3/service_instances/$(cf service logme-<stage>-info --guid)/credentials" \
        | jq -r '.syslog_drain_url')
```

If the store lives in a different org (Phase 2 graduated app consuming launchpad-hosted
logging), target `launchpad/services-<stage>` for the lookup — the drain URL is
platform-reachable from any space, so no network policy is needed.

**2. Create the per-space drain CUPS and bind the app** — once per app space (do preview
first, then live). Binding the app covers **both its web and worker processes** (a pg-boss
worker runs as a second process in the *same* droplet, so it shares the binding; the drain
tells them apart by `PROCID`):

```bash
cf target -o "<CF_ORG>" -s "<CF_SPACE_PREVIEW>"
cf create-user-provided-service "<CF_SPACE_PREVIEW>-logs" -l "$DRAIN"
cf bind-service "<CF_SPACE_PREVIEW>" "<CF_SPACE_PREVIEW>-logs"
cf restart "<CF_SPACE_PREVIEW>"   # a new syslog drain binding activates on (re)start
# …then repeat for <CF_SPACE_LIVE>.
```

> Use **`cf restart`**, not `cf restage`. The drain activates on a plain (re)start, and
> `restage` needs an extra ~1 GB staging container that trips a tight org quota
> (`organization's memory limit exceeded: staging requires 1024M memory` — common on shared
> orgs). `cf restart` reuses the droplet with no staging container. Binding one
> app covers **all its processes** (web + worker share the droplet). Note: a `restart`/`push`
> can't *add* a process the running droplet lacks — if `manifest-<stage>.yml` gained a `worker` since
> the live droplet was last pushed, that worker (and its logs) only appears on the next full
> `cf push` deploy; the drain is already bound, so it drains automatically once it exists.

**3. Keep it bound + rotatable through CI** — store the drain URL as the `CF_SYSLOG_DRAIN_URL`
GitLab CI/CD variable (Protected; the `syslog-tls://…` value is single-line so it can be
Masked) and forward it in both deploy jobs' `variables:` blocks. `templates/cf-deploy.sh`
already carries a guarded block that, when `CF_SYSLOG_DRAIN_URL` is set, creates-or-updates
the `<space>-logs` CUPS (so rotation flows through the pipeline) and keeps the app bound —
and is a **no-op when the variable is unset**, so non-adopters are unaffected. Give the
variable a one-sentence `description` per the arch-knowledge convention (what it is, that it
comes from `logme-<stage>-info`, how to rotate it).

**Verify** (after the restart): open the LogMe **OpenSearch Dashboards** URL — read it per
stage from `cf service <stackit-project>-logs-<stage>` → `dashboard url` (the SSO-gated a9s broker
URL; **live and preview are separate instances, so separate dashboards** — check the one that
matches the stage you drained). Create the `fluentd-*` index pattern, then search for this
app — `host: "<org>.<space>.<app>"`. Don't try to curl the OpenSearch API directly: its host
is a9s-internal (`…a9ssvc:9200`) and unreachable from a drain-only app or a laptop. See
`cloud-foundry-logme-service` → *Querying & distinguishing sources* for the incident-lookup
query (`host: … AND message: "<user-email>"` over a time window).

**4. Document where to look** — add a short *Logging* note to the app's README/docs so
operators can find the logs during an incident without rediscovering all this. Include: the
per-stage **OpenSearch Dashboards** URL (`cf service <stackit-project>-logs-<stage>` →
`dashboard_url`), the login creds (`cf service-key <stackit-project>-logs-<stage>
<stackit-project>-logs-<stage>-key`), **who needs access** (CF SpaceDeveloper on
`services-<stage>`), and the `fluentd-*` incident query. Reuse the ready snippet in
`cloud-foundry-logme-service` → *Querying & distinguishing sources*.

**5. Grant the app's developers that access** — the drain writes from the app space, but the
store lives in `services-<stage>`, and CF only lets a SpaceDeveloper *of that space* read the
service key the Dashboards login needs. A team with perfect access to its own two spaces
still cannot open Dashboards until it is added there. Apply the **App developer** / **App team lead** shapes
of the `cloud-foundry-user-onboarding` skill, which an administrator runs and which also
covers what that grant exposes and the two alternatives to it.

### Phase 3 — Trigger & Monitor Pipeline

1. The pipeline runs on push, so list the generated files and ask the user to commit and
   push them — or do it when they ask (`/commit`), never unprompted:

   ```bash
   git add <generated files>
   git commit -S -m "Add Cloud Foundry deployment pipeline"
   git push
   ```

2. Monitor the pipeline with `glab ci status --output json` (poll it — `glab ci view` is an
   interactive TUI that blocks), or the GitLab MCP pipeline and job tools where connected
   (their prefix depends on how the server is installed). Read a failed job's trace to find
   the cause.

3. **If the build job fails** — analyze CI logs and fix:
   - TypeScript errors → fix code
   - Missing env vars → check GitLab CI/CD variables
   - OOM during `npm install` on CF → ensure `output: "standalone"` is set in next.config.ts

4. **If the deploy job fails** — common causes:
   - `Cannot find module 'server.js'` → ensure `command: node server.js` in manifest (not the full path)
   - OOM during staging → stale CF build cache; delete the CF app and re-deploy
   - Auth failure → re-run bootstrap script

### Phase 4 — Verify Deployment

After the pipeline goes green:

1. Confirm both `build` and `deploy` jobs succeeded (`glab ci status --output json`, or the GitLab MCP job tools)
2. Use `bash` to retrieve the app URL from CF:

   ```bash
   cf target -o <org> -s <space>
   cf app <app-name>
   ```

3. Perform a live smoke test:

   ```bash
   curl -sI <app-url> | head -5
   ```

   Expect `HTTP/1.1 200 OK` (or 307 redirect to HTTPS).
4. Report the deployment URL and confirm the app is reachable.

## Loop Exit Conditions

- ✅ App responds with HTTP 200 and pipeline is green
- ❌ Same error repeats 3+ times → explain to user and suggest manual intervention
- ❌ User requests to stop

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| **Secrets printed in clear in the deploy job log**, as removed entries of the push diff (`-  NEXTAUTH_SECRET: …`, `-  NPM_TOKEN: <base64>`) | `cf push` prints a diff of "current app env vs. manifest" before uploading. Anything set via `cf set-env` is in the app env but not the manifest, so it renders as a removal **with its value**. `cf set-env` masks its own output — the push diff is the leak. Appears from the **second** deploy onward, so the first smoke test looks clean | `cf push --redact-env` (both templates do this). Then **rotate every secret** that already reached a job log — the flag stops recurrence, it does not un-leak. Note base64 (e.g. an npm `_auth` token) is encoding, not encryption |
| `BuildpackCompileFailed` — `prisma: not found` (or similar postinstall script failure) | CF nodejs buildpack runs `npm rebuild` on the pre-built `node_modules/`, which triggers postinstall scripts. The CLI tool (e.g. Prisma) is a devDep and absent from the standalone bundle | The template `cf-prepare-standalone.sh` writes `ignore-scripts=true` into the bundle `.npmrc` — make sure the project uses the current template |
| OOM during CF staging | Stale node_modules cache from previous non-standalone deploy | Delete CF app, re-push |
| `Cannot find module server.js` | Wrong path in manifest command | Use `node server.js` not `node .next/standalone/server.js` |
| `value: [is invalid]` on `glab variable set` | Special chars in CF password | Pipe value via stdin; use plain variable (no `--masked`/`--hidden`) |
| `[key] has already been taken` | Variable exists, `set` won't update | Use `update` first, fall back to `set` |
| Node version warning | `engines.node` missing in package.json | Add `"engines": { "node": "X.x" }` matching your CI Node.js version |
| CI `npm ci` fails in `before_script`: *"can only install … when package.json and package-lock.json … are in sync"* (e.g. `@emnapi/*` version mismatch / "Missing from lock file") — **all** jobs then fail | The lock was regenerated with a **newer local npm** than CI's (`node:22-alpine` = npm 10); npm 11+ resolves optional/wasm deps differently, so the pinned CI npm rejects it. Local `npm install` masks it (lenient); `npm ci` is strict | Regenerate with the CI npm from the proven base lock: `npx -y npm@10 install --package-lock-only`, then verify `npx -y npm@10 ci`. The diff should be only the dep you intended to change |
| TypeScript missing at CF runtime | `typescript` in devDeps, `NPM_CONFIG_PRODUCTION=true` | Use standalone output (TypeScript not needed at CF runtime) |
| `space-scoped-service-account` not found | Service broker not available on this CF provider | Check `cf marketplace`; adapt bootstrap script accordingly |
| `Buildpack "<name>" not found` for a community buildpack (e.g. `apt_buildpack`) on STACKIT | Only *system* buildpacks resolve by name; community ones aren't registered | Reference the packaged release-zip URL (stack-specific, pinned) — see Phase 1b |
| apt-buildpack staging: `Apt buildpack requires apt.yml` / `Aptfile is deprecated` | apt-buildpack ≥ v0.3.x removed `Aptfile` support | Provide `apt.yml` with a `packages:` list |
| Commit touches only a buildpack-config file (e.g. `apt.yml`) → **no pipeline runs**, deploy silently skipped | Repo's `workflow:rules` `changes:` allowlist doesn't include that path | Add the new path to the allowlist alongside `manifest-*.yml` |
| OS-package binary works in the running app but `cf ssh … "command -v <bin>"` says "not found" | A bare `cf ssh` shell gets `PATH=/bin:/usr/bin`, not the app's runtime PATH | Inspect via the CF launcher — see architecture → Live Inspection Commands |
| Log drain bound but nothing in OpenSearch Dashboards | A syslog drain binding only takes effect on app **(re)start**; the running instance predates the bind | `cf restart <app>` (Phase 2c does this once); steady-state deploys restart via `cf push`. Then search `host: "<org>.<space>.<app>"` in the **matching stage's** dashboard (`cf service <stackit-project>-logs-<stage>` → `dashboard url`; live/preview are separate instances) |
| `cf restage` fails: `organization's memory limit exceeded: staging requires 1024M memory` | The transient staging container tips a near-full org quota | Use **`cf restart`** to activate a drain binding (reuses droplet, no staging container). Reserve `restage`/`push` for real code/manifest changes, or free org quota first |
| Live has only `web`, no `worker` (drain shows no worker logs) | The running live droplet predates the `worker` process being added to `manifest-<stage>.yml`; `restart` can't add a process | The worker appears on the next full `cf push` deploy (fresh droplet); the drain is already bound, so its logs flow automatically once it exists |
| Manual `cf auth --sso-passcode <code>` prints usage / stays unauthenticated | `cf auth` doesn't accept an SSO passcode | Use `cf login --sso-passcode "<code>" -o <org> -s <space>` (fresh code from `login.<CF_API-host>/passcode`) — the form the setup scripts use |
| `cf push` fails: service instance `<space>-logs` not found (manifest binding) | The drain CUPS was referenced before it existed | Don't hard-list `<space>-logs` under manifest `services:`; the drain is wired via `cf-deploy.sh`'s guarded block + the one-time Phase 2c bind, which is a no-op when `CF_SYSLOG_DRAIN_URL` is unset |
