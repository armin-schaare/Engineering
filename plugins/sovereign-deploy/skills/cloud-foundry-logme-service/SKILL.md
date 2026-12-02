---
name: cloud-foundry-logme-service
description: >-
  Provisions a STACKIT LogMe (a9s LogMe2 — OpenSearch + Fluentd + Dashboards) log store
  as a shared, per-stage logging sink on Cloud Foundry, and publishes a discovery CUPS
  that app spaces use to attach a syslog drain. LogMe is a syslog_drain service: a
  service key yields a syslog_drain_url (syslog-tls://…:514) that consumer spaces wrap
  in a per-app {space}-logs CUPS and bind their apps to; the CF platform delivers each
  app's logs, so it works across spaces/orgs with no network policy. One instance per
  stage (live, preview) is shared by every app + shared service in that stage. Run once
  per stage by a CF SpaceDeveloper. Sibling of cloud-foundry-shared-docker-service
  (publisher shape). Use to give CF apps durable, queryable log retention instead of the
  ~1-minute `cf logs --recent` buffer.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    stackit-cloud-foundry-knowledge
---

# Cloud Foundry LogMe Service

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Service Tiers** and **Naming Conventions → Per-stage shared-services tier**
sections to derive defaults for the `services-<stage>` space, the instance name, the
discovery-CUPS name, and the per-app drain CUPS name without asking the user.

---

## Context

Cloud Foundry only keeps a **very small in-memory log buffer** (`cf logs --recent`
retains ~1–2 minutes). By the time an incident is reported — "an invited user could not
log in" — the relevant log lines have already rolled off and the failure can't be
reconstructed. This skill fixes that by provisioning a **durable, queryable log store**
and giving apps a **syslog drain** into it.

**STACKIT LogMe** (a9s LogMe2 under the hood — a dedicated **OpenSearch + Fluentd +
OpenSearch Dashboards** stack from the CF marketplace) is a **`syslog_drain` service**:
apps never talk to it directly. Instead:

```text
cf create-service logme <plan> <stackit-project>-logs-<stage>   ← this skill (the store)
         │  create a service key
         ▼
   syslog_drain_url  (syslog-tls://<instance>-fluentd…a9ssvc:514)
         │  published in the logme-<stage>-info discovery CUPS
         ▼
consumer app space:  cf cups <space>-logs -l <syslog_drain_url>   ← the deployment skills
                     cf bind-service <app> <space>-logs
         │  the CF platform's syslog agent delivers each app's logs
         ▼
   OpenSearch Dashboards  ← query by time / user / app / process
```

**Who runs this:** a CF SpaceDeveloper with rights on the publisher org's
`services-<stage>` space (Phase 1: `launchpad`; Phase 3: `<project-org>`).

**What it creates per stage:**

| Resource | Name | Purpose |
| --- | --- | --- |
| LogMe instance | `<stackit-project>-logs-<stage>` | The OpenSearch/Fluentd log store. **One per stage**, shared by every app + shared service in that stage. |
| Service key | `<stackit-project>-logs-<stage>-key` | Yields the `syslog_drain_url` + OpenSearch Dashboards URL/credentials. |
| Discovery CUPS | `logme-<stage>-info` | Holds `{ syslog_drain_url, dashboard_url }` in `services-<stage>` so app spaces can attach a drain (mirrors the `<service>-info` convention). |

**Why one store per stage, shared by all apps (not one per app):**

- Live and preview are already fully isolated — separate instances — so preview noise never pollutes a live incident search.
- Within a stage, apps are **additive**: a new app (e.g. `myapp`) just attaches its own `<space>-logs` drain to the *same* instance. No new instance, no change to this skill. The only ceiling is the plan's throughput/retention capacity — scale the plan up (`logme-cluster-*`) if volume outgrows it.

**What this skill does NOT do:**

- It does **not** attach drains to apps. That is the consumer side, done by the two
  deployment skills (**`cloud-foundry-deployment`** for any app; **`cloud-foundry-shared-docker-service`**
  for shared services / the Platform Service), which read `logme-<stage>-info`, create a
  `<space>-logs` CUPS, and bind it. See **Phase 3 — Hand off to consumers**.
- It does not configure alerting, dashboards, or index lifecycle beyond the retention
  passed at creation.

## Prerequisites

Confirm before starting:

- [ ] CF CLI v8 installed
- [ ] `jq` installed
- [ ] CF API endpoint known (e.g. `https://api.system.01.cf.eu01.stackit.cloud`)
- [ ] Publisher CF org resolved (arch knowledge: `launchpad` in Phase 1)
- [ ] The `logme` marketplace service is available (`cf marketplace | grep -i log` — on STACKIT it is)

## Instructions

### Phase 0 — Gather Configuration

Collect all of the following before running anything:

**1. Stage** — `live` or `preview`. Run this skill **once per stage**; both stages get
their own instance for isolation. Do **preview first**, verify, then `live`.

**2. Publisher CF org** — default per arch knowledge: `launchpad` (Phase 1). The instance
and discovery CUPS live in that org's `services-<stage>` space.

**3. Plan** — default `logme2-1.4.10-single` (the smallest single-node plan: 1 vCPU /
4 GB RAM / 10 GB disk). `single` plans are fine for a small platform; move to a `replica`
plan (3 nodes) for HA / higher volume. All plans are **paid** (`free=false`). List the
current set with `cf marketplace -e <logme-service>` (STACKIT: `appcloud-logme2`), e.g.
`logme2-2.8.50-single`, `logme2-2.8.50-replica`, … `logme2-16.64.5000-replica`.

**4. Retention** — default **30 days** (incident lookups need at least a few days). LogMe2 uses
**OpenSearch ISM**: the store deletes indices older than **`ism_deletion_after`** (a
duration string). `--retention-days 30` builds `{"ism_deletion_after":"30d"}` (verified
against the plan's provisioning schema). Override the whole params block with
`--create-params` for other knobs (`ism_job_interval`, `max_disk_threshold`, TLS,
`fluentd-*` ports — see `cf marketplace -e appcloud-logme2`).

**5. STACKIT project name** — required (`--stackit-project`); the instance is named
`<stackit-project>-logs-<stage>`. Named after the **STACKIT project**, not any one app,
because it is shared across apps. An instance that already exists under another name keeps
it: pass `--instance-name <its name>` instead, or the script creates a second instance.

### Phase 1 — Run Setup Script

**Step 1a — Check CF auth**

```bash
cf target
```

- **Authenticated** → run the script directly.
- **Not authenticated** → derive the passcode URL from `CF_API` (replace `api.` with
  `login.`, append `/passcode`), output it as a clickable markdown link, ask for the OTP
  via `AskUserQuestion` (title: "CF Passcode"), and run with `--passcode "<CF_PASSCODE>"`.

**Step 1b — Run the script**

```bash
bash <skill-dir>/scripts/setup-cf-logme-service.sh \
  --api            "<CF_API>"       \
  --org            "<PUBLISHER_CF_ORG>" \
  --stage          "<live|preview>" \
  --stackit-project "<STACKIT_PROJECT>" \
  --plan           "logme2-1.4.10-single" \
  --retention-days "30"             \
  [--logme-service "appcloud-logme2"]  \
  [--create-params '<JSON>']        \
  [--passcode      "<CF_PASSCODE>"]
```

The script will:

1. Log in to CF (via SSO passcode if needed) and ensure the `services-<stage>` space exists.
2. Resolve the LogMe marketplace service name (auto from `cf marketplace`, or `--logme-service`).
3. `cf create-service` the instance (idempotent) with the retention params, and **poll
   the async provisioning** until `create succeeded` (a dedicated ELK stack takes minutes).
4. Create a **service key** and extract the `syslog_drain_url`, the OpenSearch Dashboards
   URL, and its credentials (defensively — field names vary between LogMe/LogMe2; on a miss
   it prints the raw credentials for manual pickup).
5. Publish the **`logme-<stage>-info`** discovery CUPS with `{ syslog_drain_url, dashboard_url }`.
6. Print the dashboard URL + login and the consumer attach commands.

### Phase 2 — Verify

```bash
cf target -o "<PUBLISHER_CF_ORG>" -s "services-<stage>"
cf service "<stackit-project>-logs-<stage>"          # status: create succeeded; also prints the browser `dashboard url`
cf service "logme-<stage>-info"                 # discovery CUPS exists
cf service-key "<stackit-project>-logs-<stage>" "<stackit-project>-logs-<stage>-key"  # syslog_drain_url + OpenSearch creds
```

Dashboards will be empty until an app is drained (Phase 3). Getting into it is **two hops
with two different logins** — the single most common place operators get stuck, because the
first hop succeeds with their normal identity and the second one refuses it.

**Hop 1 — the a9s broker page (your CF identity, SSO).** `cf service
<stackit-project>-logs-<stage>` prints a `dashboard url` of the form
`https://a9s-logme2-dashboard.<cf-system-domain>/service-instances/<guid>`. That is **not**
OpenSearch: it is the a9s service-instance page, showing *Service Instance* / *Available
Backups* / *Restart Or Recreate*. It is CF-SSO gated, so it opens under your own account.

**Hop 2 — OpenSearch Dashboards (the service-key credentials).** On that a9s page, click
**OpenSearch Dashboard** in the **top navigation bar** (next to *Backups* and *Updates*).
That lands on the OpenSearch login form, which accepts **only** the generated service-key
user:

```bash
cf service-key "<stackit-project>-logs-<stage>" "<stackit-project>-logs-<stage>-key"
# → username: a9s<hex…>   password: a9s<hex…>
```

> **Do not enter your SSO/email address here.** There is no per-person identity in this
> OpenSearch — the a9s broker mints **one shared `a9s…` user per service key**. Because hop 1
> just accepted the email, entering it again at hop 2 is the natural move, and it fails with
> a flat `Invalid username or password. Please try again.`

The service key holds only `host`, `username`, `password`, `cacrt`, `syslog_drain_url` — no
browser URL. Its `host` is the OpenSearch **API** endpoint on a9s-internal DNS
(`…a9ssvc:9200`), reachable only from inside the foundation, never from a laptop.

**Live and preview are separate instances → separate dashboards, separate credentials** —
read each stage's URL and key from its own `cf service` / `cf service-key`; never assume one
dashboard shows both.

### Phase 3 — Hand off to consumers

The store is useless until apps drain into it. Attaching a drain is the **consumer** side,
built into the two deployment skills — hand off the discovery coordinates:

```text
--logme-info-cups   logme-<stage>-info
--publisher-org     <PUBLISHER_CF_ORG>
--publisher-space   services-<stage>
```

- **Any app:** `cloud-foundry-deployment` → its "Enable log drain"
  phase creates `<app-space>-logs` and binds the app. Binding the app covers **both its
  web and worker processes** (they share the droplet + bindings; the drain distinguishes
  them by `PROCID`).
- **Shared services / Platform Service:** `cloud-foundry-shared-docker-service` → its
  "Enable log drain" phase creates `<service>-<stage>-logs` and binds the service app.

To attach a drain **manually** (what those skills automate):

```bash
cf target -o "<PUBLISHER_ORG>" -s "services-<stage>"   # the discovery CUPS lives here
DRAIN=$(cf curl "/v3/service_instances/$(cf service logme-<stage>-info --guid)/credentials" \
        | jq -r '.syslog_drain_url')
cf target -o "<CONSUMER_ORG>" -s "<APP_SPACE>"
cf create-user-provided-service "<APP_SPACE>-logs" -l "$DRAIN"
cf bind-service "<APP>" "<APP_SPACE>-logs"
cf restart "<APP>"    # a new syslog drain binding takes effect on (re)start
```

> **Cross-space works without a network policy.** Unlike an `apps.internal` HTTP service,
> a syslog drain is delivered by the CF platform's **syslog agent**, not by the app — so a
> `<space>-logs` CUPS holding the drain URL works from any space/org with no network
> policy. (An alternative is `cf share-service` + a direct `cf bind-service`, but it needs
> service-instance sharing enabled on the foundation; the drain-URL CUPS is universal.)

### Querying & distinguishing sources (incident forensics)

Every drained message is RFC5424 syslog stamped by the CF syslog agent, which a9s LogMe2's
Fluentd parses into the fields below (**verified against a live drain**), so sources are
distinguishable **automatically — no per-app tagging needed**:

| Field (a9s LogMe2) | Value | Distinguishes |
| --- | --- | --- |
| `host` | `<org>.<space>.<app>` (e.g. `launchpad.services-preview.platform-preview`) | **which app** (and its space/org) |
| `pid` | `[APP/PROC/WEB/0]`, `[APP/PROC/WORKER/0]`, `[RTR/0]`, `[STG/0]` | **which process** — web vs worker vs router vs staging |
| `extradata` tags (`app_name`, `space_name`, `organization_name`, `process_type`, `source_type`) | parsed `tags@47450` structured data | filter by app/space/org/process without string-matching `host` |
| `message` | the raw app log line | full-text search (email, subject, request id) |
| *(instance)* | live vs preview are **separate LogMe instances** | **which stage** (never co-mingled) |

Logs land in a **daily `fluentd-YYYYMMDD` index**. A fresh instance has **no index pattern**,
so Discover is unreachable until you create one — once per instance, i.e. **once per stage**:

1. **Manage** (top right of the Home screen) — or ☰ → **Management → Dashboards Management**.
2. **Index patterns → Create index pattern**.
3. Name: **`fluentd-*`** → *Next step*. It should list matching `fluentd-YYYYMMDD` indices;
   if it matches nothing, no app has drained yet — that is a wiring problem (Phase 3), not a
   UI mistake.
4. Time field: **`@timestamp`** → *Create index pattern*.

Then ☰ → **Discover**, select `fluentd-*`, and widen the time range (it defaults to *Last 15
minutes*). Add `pid` and `message` as columns from the field list on the left — that turns
the raw `_source` blob into a readable log view. A typical incident lookup — a past
auth/onboarding failure by time window and user subject/email — is a search like:

```text
host: "launchpad.myapp-live.myapp-live" AND message: "<user-email-or-subject>"
```

scoped to the incident time range. Add `process_type: "web"` (or `pid: "[APP/PROC/WEB/0]"`)
to isolate web-request logs from worker/router noise.

> **Put this in the consuming project's docs.** This section is the **canonical "where to
> look" snippet** — the consumer skills (`cloud-foundry-deployment`,
> `cloud-foundry-shared-docker-service`) advise adding a short *Logging* section to each app's
> README with the per-stage OpenSearch Dashboards URL, the login creds
> (`cf service-key <stackit-project>-logs-<stage> <stackit-project>-logs-<stage>-key`), who needs access
> (CF SpaceDeveloper on `services-<stage>`), and the query above — so operators can find logs
> mid-incident without rediscovering all this.

### Who can read the store

The instance lives in `services-<stage>`, and the Dashboards login is its **service-key**
credentials — which CF only lets a **SpaceDeveloper of the space holding the instance**
read. So an app developer with full access to their own `<app>-live` / `<app>-preview`
still cannot open Dashboards: they need SpaceDeveloper on `services-<stage>` as well.

That grant also exposes the shared-services space's other credentials, and because the
store is shared per stage, every reader sees every app's logs for that stage. The
trade-off, and the two alternatives (hand out the service key out-of-band; give the app
its own LogMe instance), are laid out in
the `cloud-foundry-user-onboarding` skill — the
**App developer** / **App team lead** shapes. Decide it deliberately rather than by default.

## Loop Exit Conditions

- ✅ `cf service <stackit-project>-logs-<stage>` shows `create succeeded`
- ✅ `cf service-key …` exposes a `syslog_drain_url` and a Dashboards URL
- ✅ `cf service logme-<stage>-info` shows the discovery CUPS
- ✅ After a consumer is wired (Phase 3) and restarted, its logs appear in Dashboards
- ❌ Provisioning stuck in `create in progress` > ~15 min → check the STACKIT portal; a9s ELK provisioning is slow but not that slow — likely a plan/quota problem
- ❌ `create failed` → read `cf service <stackit-project>-logs-<stage>` for the message (quota, plan not entitled)
- ❌ Same error repeats 3+ times → explain and suggest provisioning via the STACKIT portal

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Service offering not found` / auto-resolve empty | Marketplace service name differs on this foundation (STACKIT: `appcloud-logme2`) | `cf marketplace \| grep -i log` and pass the exact name via `--logme-service` |
| `create-service` returns immediately but the instance is unusable | a9s provisioning is **async**; the instance is `create in progress` for minutes | The script polls `last_operation.state` to `succeeded` — wait for it; don't create the service key early |
| Poll never detects `succeeded` (times out though `cf service` shows it done) | A direct `GET /v3/service_instances/<guid>` is rejected `CF-NotFound "Unknown request"` on some STACKIT foundations | The script polls the **list** endpoint `?names=…&space_guids=…` instead of GET-by-guid — reliable across foundations |
| Script can't extract `syslog_drain_url` | LogMe vs LogMe2 credential field names differ | The script prints the raw service-key JSON; read the drain URL from it and pass it to consumers via `--syslog-drain-url` |
| Consumer bound the drain but no logs appear | A syslog drain binding takes effect on **(re)start** | Restart the app after binding; wait a few seconds for indexing. Prefer **`cf restart <app>`** over `cf restage` — a drain activates on plain (re)start, and `cf restage` needs an extra ~1 GB staging container that can trip a tight org memory quota (`organization's memory limit exceeded: staging requires 1024M`). `cf restart` reuses the existing droplet (no staging), so it activates the drain without the quota hit. |
| `cf restage` fails: `organization's memory limit exceeded: staging requires 1024M memory` | The transient staging container tips a near-full org quota (common on shared orgs) | Use **`cf restart`** instead (activates the drain, no staging container). Only a real code/manifest change needs a restage — do that via a `cf push` deploy, or free quota first. |
| Can't reach the OpenSearch **API** (`…a9ssvc:9200`) from a laptop / `cf ssh -L` tunnel refused | The API host is on a9s-internal DNS and has no ASG opening for a drain-only consumer app (a syslog drain is delivered platform-side, not by the app) | Don't query the API directly. Verify in the **browser dashboard** (`cf service <stackit-project>-logs-<stage>` → `dashboard url`) with the `fluentd-*` index pattern. |
| Live logs missing though the app is drained | Looking at the **wrong stage's** dashboard — live and preview are separate instances | Open the matching stage's `cf service <stackit-project>-logs-<stage>` → `dashboard url`; each is its own OpenSearch (create the `fluentd-*` index pattern per instance). |
| Manual `cf auth --sso-passcode <code>` prints usage / stays unauthenticated | `cf auth` does not accept an SSO passcode | Use **`cf login --sso-passcode "<code>"` `-o <org> -s <space>`** (fresh code from `login.<CF_API-host>/passcode`). This is the form the setup scripts use; match it when running `cf` by hand. |
| Retention not honored / `create-service` rejects params | Wrong retention param for the plan — LogMe2 wants `ism_deletion_after` (string, e.g. `"30d"`), not the older a9s `curator_*` keys | The script uses `ism_deletion_after`; if a plan's schema differs, read it from `cf marketplace -e appcloud-logme2` and pass via `--create-params` |
| Dashboards login unknown | Credentials are in the **service key**, not the CUPS | `cf service-key <stackit-project>-logs-<stage> <stackit-project>-logs-<stage>-key` — read `username`/`password` |
| OpenSearch login rejects you: `Invalid username or password` — though CF SSO just let you in | You entered your **SSO/email identity**. OpenSearch has no per-person accounts; the a9s broker mints **one shared `a9s…` user per service key** | Paste `username`/`password` from `cf service-key <stackit-project>-logs-<stage> <stackit-project>-logs-<stage>-key`. The email works only on the *a9s broker* page (hop 1), never on the OpenSearch form (hop 2) |
| Opened `dashboard url` and got *Backups / Restart / Recreate* — no logs anywhere | That is the **a9s service-instance page**, not OpenSearch | Click **OpenSearch Dashboard** in that page's **top nav bar** (beside *Backups* / *Updates*) to reach the real Dashboards login |
| Logged in, but there is no **Discover** to open / no data view | A fresh instance ships **no index pattern** | Create `fluentd-*` (time field `@timestamp`) once per instance — *Manage → Index patterns → Create index pattern*. See **Querying & distinguishing sources** |
| `cf service <stackit-project>-logs-<stage>` reports **`There are no bound apps for this service instance`** | Expected, not a fault — apps bind the per-space **`<space>-logs` CUPS** that carries the drain URL, never the managed instance itself | Verify the drain on the **consumer** side: `cf services` in the app space, then `cf service <space>-logs` → bound apps. Alarming to read mid-incident; it does not mean the drain is broken |
| Preview logs pollute live search | Both stages pointed at one instance | Provision **one instance per stage** (this skill's default) — never share a single instance across live + preview |

## References

- STACKIT LogMe — [product page](https://stackit.com/en/products/logging-monitoring/stackit-logme) (OpenSearch + Fluentd + Dashboards, CF service broker)
- a9s LogMe2 — [Using](https://docs.anynines.com/docs/application-developer/a9s-logme2/a9s-ad-logme2-using/) / [Stream Logs](https://docs.anynines.com/docs/application-developer/a9s-logme2/a9s-ad-logme2-streaming/) (service key → `syslog_drain_url`, OpenSearch Dashboards)
- Cloud Foundry — [Streaming app logs to log management services](https://docs.cloudfoundry.org/devguide/services/log-management.html) (syslog drain CUPS, `-l`)
- **Consumer wiring:** `cloud-foundry-deployment` (any app) + `cloud-foundry-shared-docker-service` (shared services / Platform Service) — each reads `logme-<stage>-info` and attaches a `<space>-logs` drain
- `stackit-cloud-foundry-knowledge` — naming conventions + topology
