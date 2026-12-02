---
name: cloud-foundry-shared-docker-service
description: >-
  Deploys a self-hosted Docker image as a shared service on Cloud Foundry, exposed on an
  internal apps.internal route (for in-cluster CF consumers) and a public custom-domain
  route (for external clients). Provisions an optional one-shot migrator app from a
  separate Docker image and triggers it via cf run-task. Publishes a service-info CUPS
  in the publisher space for downstream consumers to discover the service. Run once per
  stage (live, preview) by a CF SpaceDeveloper. Use when adding a shared service that
  other CF apps and external clients depend on — e.g. an internal platform service, an
  auth proxy, a shared API gateway.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    cloud-foundry-logme-service
    stackit-cloud-foundry-knowledge
    cloud-foundry-postgres-database
  suggests: >-
    cloud-foundry-custom-domain
---

# Cloud Foundry Shared Docker Service

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Service Tiers** and **Naming Conventions → Per-stage shared-services tier** sections to derive defaults for the publisher space, service app name, migrator app name, internal route, and info CUPS name without asking the user.

---

## Context

This skill deploys a **self-hosted Docker image as a shared service** on Cloud Foundry, sitting in the per-stage shared-services tier (`services-live` or `services-preview`). It is the counterpart of `cloud-foundry-deployment` for shared services rather than per-app deployments.

**Who runs this:** A CF SpaceDeveloper with rights on the publisher space (typically `services-live` and `services-preview` in the org that hosts shared services — Phase 1: `launchpad`; Phase 3: `<project-org>`).

**What it creates per stage:**

| Resource | Name | Purpose |
| --- | --- | --- |
| App | `<service>-<stage>` | The shared service, started, with public + internal routes. **Stage-suffixed** so live and preview are distinguishable across spaces and the app name equals the internal-route host (below). |
| Migrator app | `<service>-<stage>-migrator` | One-shot migrator, pushed task-only (`cf push --task`), invoked via `cf run-task` |
| Internal route | `<service>-<stage>.apps.internal:<port>` (hosts are foundation-unique, so the stage must be in the host — **equals the app name**) | In-cluster CF consumers reach the service here |
| Public route | `<service>.<domain>` (live) / `preview-<service>.<domain>` (preview; see item 9) | External clients (web frontend, MCP proxy, …) |
| Info CUPS | `<service>-info` | Discovery record bound by `cloud-foundry-shared-service-consumer` (unsuffixed — its space is already stage-specific) |

The info CUPS payload (example for `--service platform` on the `example.com` domain):

```json
{
  "internal_url":    "http://platform-live.apps.internal:3000",
  "public_url":      "https://platform.example.com",
  "host":            "platform-live.apps.internal",
  "port":            3000,
  "app_name":        "platform-live",
  "publisher_org":   "launchpad",
  "publisher_space": "services-live"
}
```

**Prerequisites (must already exist before running this skill):**

1. A STACKIT Postgres Flex instance + admin CUPS (from `stackit-postgres-flex-instance`).
2. A `services-<stage>` space in the publisher CF org (created on first run, or created manually).
3. The service's own DB + operator + migrator CUPS in the publisher space — provisioned by running `cloud-foundry-postgres-database` with `--db-name-base <service>-<stage> --app-space services-<stage>` before this skill.
4. A registry pull credential for the Docker image (e.g. a GitLab deploy token with `read_registry` scope).

**What this skill does NOT do:**

- It does not provision the underlying DB — call `cloud-foundry-postgres-database` first. The shared service binds the pre-existing operator CUPS at startup, and the migrator app binds the pre-existing migrator CUPS for `cf run-task`.
- It does not wire downstream consumers — that is the job of `cloud-foundry-shared-service-consumer`.
- It does not provision the custom domain itself — for first-time use of the domain, run `cloud-foundry-custom-domain` first to register the domain and CF route; this skill only maps an additional route onto the app.

## Prerequisites

Confirm before starting:

- [ ] CF CLI v8 installed
- [ ] `jq` installed
- [ ] CF API endpoint known (e.g. `https://api.system.01.cf.eu01.stackit.cloud`)
- [ ] Publisher CF org and `services-<stage>` space name resolved (defaults from arch knowledge: `launchpad` + `services-live` / `services-preview` in Phase 1)
- [ ] Docker image and tag (e.g. `registry.gitlab.com/<group>/<project>/platform:v1.2.3`)
- [ ] Registry credentials available (username + token), `CF_DOCKER_PASSWORD` will be set from the token
- [ ] Operator/migrator DB CUPS already exist in the publisher space (from `cloud-foundry-postgres-database --db-name-base <service>-<stage>`)
- [ ] Custom domain already registered on CF (from `cloud-foundry-custom-domain`) — needed only if mapping a custom public hostname
- [ ] Required env vars known (e.g. `PLATFORM__MAIL__USERNAME`, `PLATFORM__MAIL__PASSWORD`, OAuth client IDs)
- [ ] For auth-validating services (OAuth2 resource servers, e.g. the Platform Service): the IdP **resource-server registration** exists and the matching authz env vars are set (see Phase 0.12a)

## Instructions

### Phase 0 — Gather Configuration

Collect all of the following before running anything:

**1. Service name** — short kebab-case identifier (e.g. `platform`, `auth`, `queue`). Stage-suffixed, it is the CF app name in the publisher space and the internal-route host (`<service>-<stage>`); bare, it is the info-CUPS prefix and the per-consumer-space CUPS name.

**2. Stage** — `live` or `preview`. Determines the publisher space (`services-live` vs `services-preview`) and the public hostname (`<service>.<domain>` vs `preview-<service>.<domain>`, item 9).

**3. Publisher CF org**

Default per arch knowledge:

- Phase 1 / Phase 2 (shared service stays in launchpad): `launchpad`
- Phase 3 (graduated project owns its own shared services): `<graduated-project-org>`

**4. Docker image + tag** — fully qualified (e.g. `registry.gitlab.com/<group>/<project>/platform:v1.2.3`).

**5. Registry username + token** — for `cf push --docker-username` + `CF_DOCKER_PASSWORD`. For GitLab CR, this is a deploy token with `read_registry`. The token value should not be passed on the command line — ask the user to export `CF_DOCKER_PASSWORD` before running, or read it from a CI secret.

**6. Container port** — the port the image exposes (e.g. `3000`). Maps to both the internal route's port and the public route's backend port.

**7. Memory + disk + instances**

Suggested defaults: `--memory 1G --disk 1G --instances 1`. If the service already runs elsewhere (e.g. on EKS), use its resource limits as the reference — CF kills the app at the memory limit, so size to the limit, not the request (e.g. the Platform Service (PS) runs 1 Gi request / 2 Gi limit on EKS, so it gets `--memory 2G` on CF). Adjust based on observed footprint.

**8. Health check endpoint** — HTTP path that returns 200 when the service is ready (e.g. `/health`). Used as `health-check-type http` + `health-check-http-endpoint`.

**9. Public hostname** — for STACKIT CF, the custom domain must already be registered (see `cloud-foundry-custom-domain`). Two patterns; **use Pattern A**. Pattern B works with DNS-only records (the CF router issues a certificate per route) but needs the intermediate level registered as its own CF domain (below), and its preview host fails the TLS handshake if a proxy is ever put in front (`cloud-foundry-custom-domain` → *Choosing hostnames*):

| Stage | Pattern A: stage at root (default) | Pattern B: stage as sub-subdomain |
| --- | --- | --- |
| live | `<service>.<domain>` | `<service>.<domain>` |
| preview | `preview-<service>.<domain>` | `preview.<service>.<domain>` |

An existing deployment that uses Pattern B (e.g. `platform.example.com` + `preview.platform.example.com`) keeps it; do not copy the pattern to a new domain.

**CF hostname constraint for Pattern B:** a CF route hostname is a single DNS label — it cannot contain dots, so `--public-hostname preview.platform` is invalid. Instead, register the intermediate level as its own CF domain (`cf create-private-domain <org> <service>.<domain>`); the live stage then maps the **apex route** of that domain (omit `--public-hostname`) and preview maps `--public-hostname preview` onto it. Note: if a route like `<service>.<domain>` already exists, it blocks creating the same-named CF domain — delete the route first.

**10. Migrator image + tag** — optional. If provided, the skill deploys it as `<service>-<stage>-migrator` via `cf push --task` (staged but not started — `--no-start` would skip staging and leave `cf run-task` without a droplet) and runs `cf run-task` on every release. `--migrator-command` is then required: docker tasks do not fall back to the image's CMD (e.g. pass `"/migrator"`). Set to empty if the service has no migrator.

**11. Migrator memory + disk** — defaults `256M` / `1G`. Migrator tasks are short-lived, but the disk is sized for the *image*, not the workload: the task container unpacks the whole migrator image before running anything.

> [!IMPORTANT]
> A task does **not** inherit the app's `-m`/`-k`. The script passes both to `cf run-task` explicitly; without that they would apply only to the staged-but-never-started migrator app, the task would silently use the platform defaults (256M / 512M), and `--migrator-disk` would have no effect in the one situation it exists for. Disk is not constrained by the CF org quota, so err high; memory is, so a raised `--migrator-memory` can be rejected with `memory_in_mb exceeds organization memory quota`.

**12. Env vars** — a list of `KEY=VALUE` pairs to set via `cf set-env` after `cf push` and before `cf start`. Use this for:

- Service configuration that on EKS lived in `Settings.toml` (e.g. `PLATFORM__OAUTH2__OPENID_URL`, `PLATFORM__MAIL__RELAY_DOMAIN`)
- Secrets (e.g. `PLATFORM__MAIL__USERNAME`, `PLATFORM__MAIL__PASSWORD`)

**Do not pass secret values on the command line.** The skill reads them from GitLab CI/CD variables when invoked from a pipeline, or prompts via `AskUserQuestion` for interactive runs. Non-secret config can be hardcoded into the invocation.

**12a. Resource-server / IdP registration** — *only if the service validates OAuth2 bearer tokens (it is an OAuth2 **resource server**, e.g. the Platform Service (PS)).*

Such a service can authorize callers only once its IdP holds a **registration** it can validate tokens against — the authorization primitive the service checks (an OAuth2 scope, or a role, depending on the IdP), e.g. a `platform/admin` scope/role. Creating that registration is a **deployment-side** step, done once per instance **before the first consumer is onboarded**, and **distinct** from per-app onboarding (which provisions each consumer's own service identity). Set the IdP **issuer** and the matching **authz env vars** (item 12) on the service here too, so the running instance knows which issuer/scope/role/audience to accept.

The concrete IdP steps (creating the scope/role, the registration recipe, the `aud`/`client_id` allow-listing) are service- and IdP-specific — follow the integration documentation for the service you are deploying.

**13. Operator + migrator CUPS names** — defaults follow the `<service>-<stage>` base passed to `cloud-foundry-postgres-database`:

- operator CUPS: `<service>-<stage>-db-operator`
- migrator CUPS: `<service>-<stage>-db-migrator`

**14. Log drain (recommended)** — attach the service to the shared per-stage **STACKIT LogMe** store so its logs are retained and queryable for days instead of rolling off CF's ~1-minute buffer. The store is provisioned once per stage by the **[`cloud-foundry-logme-service`](../cloud-foundry-logme-service/SKILL.md)** skill — run that first, then read the drain URL from the `logme-<stage>-info` discovery CUPS in `services-<stage>` (target that space first — reading a CUPS's credentials needs SpaceDeveloper there):

```bash
DRAIN=$(cf curl "/v3/service_instances/$(cf service logme-<stage>-info --guid)/credentials" \
        | jq -r '.syslog_drain_url')
```

Pass it as `--syslog-drain-url "$DRAIN"`. The script creates/updates a `<service>-<stage>-logs` CUPS and binds it to the service app; the drain activates on the start/rolling push. Omit the flag to skip logging. In a pipeline, store the URL as the `CF_SYSLOG_DRAIN_URL` CI/CD variable (Protected+Masked — the `syslog-tls://…` value is single-line) and forward it as `--syslog-drain-url "$CF_SYSLOG_DRAIN_URL"`.

Finally, **document where to look** in the service's deployment repo so operators can find the logs during an incident: add a short *Logging* section covering the per-stage **OpenSearch Dashboards** URL (`cf service <stackit-project>-logs-<stage>` → `dashboard_url`), the login creds (`cf service-key <stackit-project>-logs-<stage> <stackit-project>-logs-<stage>-key`), **who needs access** (CF SpaceDeveloper on `services-<stage>`), and the `fluentd-*` incident query. Reuse the ready snippet in `cloud-foundry-logme-service` → *Querying & distinguishing sources*.

### Phase 1 — Run Setup Script

**Step 1a — Check CF auth**

```bash
cf target
```

- **Authenticated** → run the script directly (Step 1b, first variant).
- **Not authenticated** → derive the passcode URL from `CF_API`: replace `api.` with `login.` and append `/passcode`. Then:
  1. Output the URL as a clickable markdown link so the user can open or copy it.
  2. Ask for the OTP via `AskUserQuestion` (title: "CF Passcode") and run with `--passcode "<CF_PASSCODE>"`.

**Step 1b — Run the script**

```bash
# Minimum invocation (no migrator, no env vars beyond the CUPS bindings):
bash <skill-dir>/scripts/cf-deploy-shared-docker-service.sh \
  --api               "<CF_API>"                            \
  --org               "<PUBLISHER_CF_ORG>"                  \
  --stage             "<live|preview>"                      \
  --service           "<SERVICE_NAME>"                      \
  --image             "<REGISTRY_IMAGE>:<TAG>"              \
  --registry-username "<REGISTRY_USERNAME>"                 \
  --port              "<CONTAINER_PORT>"                    \
  --memory            "1G"                                  \
  --disk              "1G"                                  \
  --instances         "1"                                   \
  --health-endpoint   "/health"                             \
  --public-domain     "<PUBLIC_DOMAIN>"                     \
  --public-hostname   "<PUBLIC_HOSTNAME>"                   \
  --operator-cups     "<SERVICE>-<STAGE>-db-operator"

# With migrator + env vars:
bash <skill-dir>/scripts/cf-deploy-shared-docker-service.sh \
  --api               "<CF_API>"                            \
  --org               "<PUBLISHER_CF_ORG>"                  \
  --stage             "<live|preview>"                      \
  --service           "<SERVICE_NAME>"                      \
  --image             "<REGISTRY_IMAGE>:<TAG>"              \
  --registry-username "<REGISTRY_USERNAME>"                 \
  --port              "<CONTAINER_PORT>"                    \
  --memory            "1G"                                  \
  --disk              "1G"                                  \
  --instances         "1"                                   \
  --health-endpoint   "/health"                             \
  --public-domain     "<PUBLIC_DOMAIN>"                     \
  --public-hostname   "<PUBLIC_HOSTNAME>"                   \
  --operator-cups     "<SERVICE>-<STAGE>-db-operator"       \
  --db-url-env        "<DB_URL_ENV_NAME>"                   \
  --syslog-drain-url  "<syslog-tls://...:514>"              \
  --migrator-image    "<MIGRATOR_IMAGE>:<TAG>"              \
  --migrator-cups     "<SERVICE>-<STAGE>-db-migrator"       \
  --migrator-command  "<MIGRATOR_COMMAND>"                  \
  --migrator-memory   "256M"                                \
  --migrator-disk     "1G"                                  \
  --env               "KEY1=VAL1"                           \
  --env               "KEY2=VAL2"                           \
  [--passcode "<CF_PASSCODE>"]
```

`--public-hostname` is optional: omit it to map the **apex route** of `--public-domain` (the Pattern-B live case, where `<service>.<domain>` is itself a registered CF domain). When set, it must be a single DNS label (no dots).

`--db-url-env <ENV_NAME>` covers services that read their database config from a plain env var instead of parsing `VCAP_SERVICES` (binding a CUPS only surfaces credentials there). When set, the script resolves the `uri` credential of the operator CUPS and sets it as `<ENV_NAME>` on the service app — and likewise the migrator CUPS `uri` on the migrator app. The env var name follows the service's own config convention (e.g. `PLATFORM__DATABASE__URL` for the Platform Service (PS), `DATABASE_URL` for most Node/Rails apps).

`CF_DOCKER_PASSWORD` must be set in the environment before invoking the script. The script will refuse to run if it is empty.

The script will:

1. Log in to CF (via SSO passcode if needed).
2. Create the `services-<stage>` space if it doesn't exist (idempotent).
3. Verify the operator and migrator CUPS exist in `services-<stage>`. If either is missing, exit with an actionable error pointing at `cloud-foundry-postgres-database --db-name-base <service>-<stage>`.
4. Push the migrator app (if `--migrator-image` is set) with `--task --docker-image <migrator-image>`, bind the migrator CUPS (and set `--db-url-env` from its `uri`, if requested), then `cf run-task <service>-<stage>-migrator --command "<migrator-command>"` and wait for the task to reach `SUCCEEDED`. Fail the run if the task fails.
5. Push the service app with `--docker-image <image> --no-start --no-route`, bind the operator CUPS (and set `--db-url-env` from its `uri`, if requested), set each `--env KEY=VAL` via `cf set-env`, attach the log drain (if `--syslog-drain-url` is set: create/update the `<service>-<stage>-logs` CUPS and bind it), map both the internal route (`<service>-<stage>.apps.internal:<port>`) and the public route (`<public-hostname>.<public-domain>`, or the apex of `<public-domain>` when no hostname is given), then `cf start <service>-<stage>`.
6. Poll the health endpoint over the public route until it returns 200, then report (it warns rather than fails if the timeout expires). The poll targets HTTP directly rather than gating on `cf app` output — parsed CLI text is version-fragile, and the endpoint is what actually matters.
7. Create or update the `<service>-info` CUPS in `services-<stage>` with `{ internal_url, public_url, host, port, app_name, publisher_org, publisher_space }`.

Re-runs are idempotent: the script `cf delete`s and re-creates the migrator app on each invocation (since the image tag may have changed), and uses `cf push --strategy rolling` for the service app to avoid downtime.

### Phase 2 — Verify

```bash
cf target -o "<PUBLISHER_CF_ORG>" -s "services-<stage>"
cf apps                                # <service>-<stage> running; <service>-<stage>-migrator stopped (state: stopped — expected)
cf service "<service>-info"            # info CUPS exists
cf routes | grep -E "(<service>-<stage>\.apps\.internal|<public-hostname>\.<public-domain>)"
curl -sI "https://<public-hostname>.<public-domain>/health"  # expect HTTP/2 200
```

Optionally, from a CF app in a different space (after the consumer skill has run), confirm internal reachability:

```bash
# From a consumer app:
cf ssh <consumer-app>
curl -sI "http://<service>-<stage>.apps.internal:<port>/health"   # expect HTTP/1.1 200
```

### Phase 3 — Hand Off to Consumers

Tell whoever will run `cloud-foundry-shared-service-consumer` (the consuming app's space developer):

```text
--service           <service>
--publisher-org     <PUBLISHER_CF_ORG>
--publisher-space   services-<stage>
--port              <container-port>
--protocol          tcp
```

Each consumer-space run creates a `<service>` CUPS in that consumer space (pointing at the internal URL) and adds the cross-space network policy.

### Phase 4 — CI/CD Wiring (optional)

To run this skill from a GitLab pipeline on every push to a release branch, follow the **GitLab CI/CD variables** conventions from `stackit-cloud-foundry-knowledge` (purpose-prefix naming, every variable with a `description`):

1. Store the registry pull credentials as `CF_DOCKER_USERNAME` + `CF_DOCKER_PASSWORD` (masked — the password name is fixed by cf CLI convention).
2. Store each app-config value under exactly its target env-var name plus a stage suffix (e.g. `<SERVICE_PREFIX>__MAIL__PASSWORD_LIVE` → env var `<SERVICE_PREFIX>__MAIL__PASSWORD`). No extra prefix.
3. Store the image tag as `<SERVICE>_IMAGE_TAG_LIVE` / `_PREVIEW` and the CF auth as `CF_SA_USERNAME_SERVICES_<STAGE>` / `CF_SA_PASSWORD_SERVICES_<STAGE>`.
4. If the service drains logs to STACKIT LogMe (Phase 0 item 14), store the per-stage drain URL as `CF_SYSLOG_DRAIN_URL_LIVE` / `_PREVIEW` (masked — the `syslog-tls://…` value is single-line, so it masks fine). Read it from the `logme-<stage>-info` CUPS provisioned by `cloud-foundry-logme-service`.
5. Give every variable a one-sentence `description` (rotation hints, masking caveats) — `glab api "projects/<proj>/variables" -X POST -f key=… -f value=… -f description="…"`.
6. Add a `deploy-<service>-live` / `deploy-<service>-preview` job that invokes the script with the right `--stage`, forwards each secret as `--env KEY=$KEY_LIVE`, and — when the log drain is used — forwards it as `--syslog-drain-url "$CF_SYSLOG_DRAIN_URL"` (append it only when the stage's variable is set, so a stage without a store keeps the CF buffer only).

This wiring is outside the scope of this skill — add it manually once the live/preview deployments are stable.

### Phase 5 — Post-deploy e2e smoke tests (recommended)

A shared service that other apps depend on deserves automated post-deploy verification beyond the deploy script's `/health` probe. Add a **lightweight Python smoke-test suite** — not a `.sh` + `curl` script. The point is real assertions, fixtures, and per-stage parameters; a few dozen lines of `pytest` + `requests` reads far better and fails far more legibly than shell.

**Shape** — a handful of files in `tests/`:

- `tests/test_<service>_<plane>.py` — one file per concern, named `test_<service>_<plane>.py`. The **`<service>` infix** leaves room for several services' suites in the same `tests/` dir as the platform grows; the **`<plane>`** suffix splits distinct auth/usage planes (e.g. `test_platform_admin_plane.py` for the role-bearing service identity, `test_platform_user_plane.py` for a roleless end-user token). Each asserts the service is operational (`GET /health` → 200) **and** that its contract holds: at least one representative real call, plus a negative check (e.g. an unauthenticated request is rejected).
- `tests/conftest.py` — a `--stage preview|live` option mapping to the per-stage public base URL; fixtures for any credentials.
- `tests/pyproject.toml` — declare the deps (`pytest`, `requests`, plus whatever the auth needs) and pytest config here, **not** a `requirements.txt`. Run with **`uv`**: `uv run --directory tests pytest …` auto-creates and syncs `tests/.venv` from the file — no manual venv, no install step — and `--directory tests` lets you run it from the repo root. Mark it a non-package project (`[tool.uv] package = false`, since there's no module to build). Commit the generated `uv.lock` for reproducible CI; git-ignore `.venv/`.
- Read secrets from env and **self-skip** the authenticated tests when the secret is absent, so the suite still runs (health + negative checks) without credentials and the pipeline stays green before the secret is provisioned.
- Keep any local credential **file** (e.g. a downloaded service-account JSON key) **outside the repo tree**, namespaced per project so a shared secrets dir doesn't collide (e.g. `~/.secrets/<repo>/<key>.json`), and feed it to the tests via the env var — never a tracked file. Add `*.key.json` / `svc-*.json` to `tests/.gitignore` as a backstop.

**CI** — a `test` stage after `deploy`, one job per stage (uv image, no `pip install` step):

```yaml
stages: [ check, deploy, test ]

.e2e-<service>:
  stage: test
  image: ghcr.io/astral-sh/uv:python3.12-bookworm-slim
  script: [ "cd tests && uv run pytest --stage \"$STAGE\" -v" ]

e2e-<service>-preview:
  extends: .e2e-<service>
  rules: [ { if: '$CI_COMMIT_BRANCH == "preview"', changes: [ .gitlab-ci.yml, scripts/**/*, tests/**/* ] } ]
  variables: { STAGE: "preview" }
# …and e2e-<service>-live on main
```

- **No `needs:`** — stage ordering runs it after the deploy job, so a *tests-only* change re-verifies the existing deployment without forcing a redeploy. A failed deploy stops the pipeline before `test`.
- Test secrets go in **Protected** CI/CD variables; mark them **not masked** if the value is multi-line (e.g. a PEM key — GitLab can't mask those).

**If the service is an OAuth2 resource server** (it validates bearer tokens), the representative call needs a token — provision a dedicated **test service identity**, grant it the role/scope the service checks, allow-list its `client_id`, and mint a token in `conftest.py`, plus a negative auth check. The IdP-specific mechanics belong in the service's own integration docs, not here. This skill is **generic across shared services**, so any audience/token env var it names must stay **service-scoped and generic** — `OIDC_<SERVICE>_AUDIENCE`, never a specific service's name like `OIDC_PLATFORM_AUDIENCE` (that one is owned by the `platform-service-integration-*` skills).

**If the service sends outbound mail** via an SMTP relay configured at deploy time, add a smoke test that exercises the relay the way the service uses it — connect → STARTTLS → authenticate → send a probe message from the configured sender — so a broken credential or unverified sender fails **loudly here** instead of surfacing in production as silently-dropped mail (a mailer that no-ops on a missing/bad config is the common failure). Read the relay password from the **same** masked CI/CD variable the deploy already sets (no extra CI wiring), use stdlib `smtplib` (no new dependency), and **self-skip** when it's absent like the other credential-gated tests. The relay/sender/verification specifics belong in the service's own integration docs, not here.

## Loop Exit Conditions

- ✅ `cf app <service>-<stage>` shows `running` with healthy instance(s) in `services-<stage>`
- ✅ `curl <public-url>/health` returns 200
- ✅ `cf service <service>-info` shows the info CUPS with `internal_url` and `public_url`
- ✅ (recommended) a `tests/` smoke suite + `test` CI stage exist and pass against the deployed stage (Phase 5)
- ❌ Migrator task fails 3 times in a row → check task logs with `cf logs <service>-<stage>-migrator --recent`; do not proceed
- ❌ `cf push` fails with `BuildpackCompileFailed` or similar → wrong image tag, image not pullable, or `CF_DOCKER_PASSWORD` wrong
- ❌ Internal route not reachable from consumer → confirm the consumer skill has added the network policy
- ❌ Public route returns 502 or times out → app crashed at startup; `cf logs <service> --recent` and `cf events <service>`

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Server error, status code: 401, error code: NotAuthorized` on `cf push` | `CF_DOCKER_PASSWORD` not exported or expired | Set `CF_DOCKER_PASSWORD` in the shell, or regenerate the GitLab deploy token |
| `Server error, status code: 401` on `cf push` (private image, with creds) | Image is private but `--docker-username` was omitted | Always pass `--docker-username` with private images |
| App stuck in `CRASHED` state | Service expects a config file (e.g. `/Settings.toml`) that isn't in the image | Either rebuild the image with the config baked in, or expose every config knob as an env var and set them via `--env KEY=VALUE` |
| Migration task fails instantly with `Copying into the container failed: ... nstar: ... No space left on device` | The **task's** disk is too small to unpack the image into — not a full cell, which is the natural misreading | Raise `--migrator-disk`; it is passed through to `cf run-task`, and disk is not org-quota'd. Confirm the value actually applied with `cf curl /v3/apps/<guid>/tasks` → `disk_in_mb` |
| `cf run-task` succeeds but DB schema unchanged | Migrator image's CMD doesn't run migrations by default | Pass an explicit command: `cf run-task <service>-<stage>-migrator "/path/to/migrate"` |
| `cf push` aborts with ``Incorrect Usage: unknown flag `redact-env'`` | The cf CLI in the job image predates `--redact-env`; CI images routinely lag the CLI you have locally | The script detects support and degrades to not redacting. Don't re-add the flag unconditionally: under `--strategy recreate` the app is already stopped when the push runs, so an unsupported flag turns a failed job into an **outage** |
| `cf map-route` fails with `domain not found` | Custom domain not registered on CF | Run `cloud-foundry-custom-domain` first |
| Health check fails after deploy, app keeps restarting | Health endpoint path wrong, or service slow to boot | Verify `--health-endpoint`; for slow boots raise the invocation timeout on the app (`cf set-health-check <app> http --endpoint <path> --invocation-timeout <s>`) — the script exposes no flag for it |
| Re-deploy with same tag does nothing | CF's Docker pull caches the digest | Use immutable tags (`:v1.2.3`, not `:latest`); to force a refresh, push a new tag |
| App can't reach DB | Operator CUPS not bound, or VCAP_SERVICES not read at startup | Check `cf env <service>` for the CUPS entry; for non-`VCAP_SERVICES`-aware services, pass `--db-url-env <ENV_NAME>` so the script sets the CUPS `uri` as a plain env var |
| Migration task fails with `permission denied to create role` | The service's schema creates PG roles itself (e.g. role-based RLS) and the migrator user lacks `CREATEROLE` (STACKIT Flex default) | Grant `createrole` to the migrator via the STACKIT v3alpha API — see **Granting CREATEROLE to a User** in `cloud-foundry-postgres-database` |
| Migrator runs every push but takes minutes | Migrator runs synchronously inside the deploy script; can't be avoided | Expected — the script runs the migrator task on every invocation and has no skip option; make the migrator itself return quickly when the schema is already current |
| Network policy missing from consumer space | Consumer skill not run yet, or run against wrong publisher coordinates | Re-run `cloud-foundry-shared-service-consumer` |
| Some `--env` flags silently dropped (app missing env vars; deploy logs fewer pairs than expected) | A `#` comment placed **inside** a YAML `>`/`\|` folded `script` block — `#` is literal there, the block folds to one line, and **bash** then treats the first ` #` as a comment and discards every flag after it | Never put `#` comments inside the folded command; keep comments on separate YAML lines (outside the scalar). Verify with the deploy log's `Env vars : N pair(s)` count |
| Removed an `--env` from CI but the app **still has** the old value (e.g. a deleted `API_KEYS`/secret persists) | `cf set-env` only ever adds/updates — it **never unsets**; dropping the `--env` line leaves the var on the app from a prior deploy | One-time `cf unset-env <app> <KEY>` (per stage) + `cf restart`. Don't assume removing it from CI removes it from the running app — check `cf env <app>` |
| `--syslog-drain-url` passed but no logs in OpenSearch Dashboards | A syslog drain binding activates on the app's next **start**; also you may be on the **wrong stage's** dashboard, or the drain URL is wrong/rotated | The script binds then the start/rolling push activates it — confirm with `cf services` (the `<service>-<stage>-logs` CUPS bound) and search `host: "<org>.services-<stage>.<service>-<stage>"` in the `fluentd-*` index. Open the dashboard for the **matching stage** (`cf service <stackit-project>-logs-<stage>` → `dashboard url`; **live and preview are separate instances → separate dashboards**). Re-read the URL from `logme-<stage>-info` if rotated |
