---
name: cloud-foundry-shared-service-consumer
description: >-
  Wires a CF app space to consume a shared service deployed by
  cloud-foundry-shared-docker-service. Reads the publisher's {service}-info CUPS,
  creates a per-consumer-space CUPS pointing at the service's internal apps.internal
  URL, and adds the cross-space network policy required for traffic from consumer apps
  to reach the service. Run by a CF SpaceDeveloper on the consumer space side, once per
  (service, consumer-space) pair. Use when an app needs to talk to a shared service like
  the platform service, an internal auth proxy, or any other apps.internal-exposed CF
  app.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    stackit-cloud-foundry-knowledge
    cloud-foundry-shared-docker-service
---

# Cloud Foundry Shared Service Consumer

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Shared Service Info CUPS Coordinate Resolution** algorithm to resolve the publisher org and `services-<stage>` space without asking the user. Use the **Naming Conventions → Per-stage shared-services tier** section to derive the consumer CUPS name (`<service>`) and network-policy parameters.

---

## Context

This skill wires a CF consumer space to a shared service that another skill (`cloud-foundry-shared-docker-service`) has already deployed and published an info CUPS for. It mirrors the consumer side of the same broker-free CUPS pattern used by Postgres: instead of a connection string for a DB, the per-space CUPS carries the internal URL of a shared HTTP service.

**Who runs this:** A CF SpaceDeveloper on the consumer space **and** on the publisher's `services-<stage>` space — reading the info CUPS's credentials requires SpaceDeveloper in the space that holds it.

**What it creates per consumer space:**

| Resource | Name | Purpose |
| --- | --- | --- |
| Per-space CUPS | `<service>` | `{ url: <internal_url>, host, port, public_url }` — bound by consumer apps |
| Network policy | from `<consumer-app>` to the publisher's app (`<service>-<stage>`, read from the info CUPS `app_name`) on TCP/`<port>` | Permits the cross-space `apps.internal` traffic |

**Credential injection flow (mirrors the Postgres pattern):**

```text
publisher services-<stage>
  └── <service>-info CUPS  ───┐
                              │ resolved + copied
                              ▼
consumer <space>
  ├── <service> CUPS  ──→  VCAP_SERVICES.<service>[0].credentials.url
  └── network-policy → publisher services-<stage>/<service>-<stage>:<port>
                              │
                              ▼
                       consumer app reaches
                       http://<service>-<stage>.apps.internal:<port>
```

The consumer app reads `VCAP_SERVICES` at startup and resolves the service URL just like it would resolve `DATABASE_URL`. For services authenticated via OAuth (e.g. the Platform Service (PS)), the consumer additionally obtains a token from the IdP — that part is outside the scope of this skill.

## Prerequisites

Confirm before starting:

- [ ] CF CLI v8 installed
- [ ] `jq` installed
- [ ] The publisher skill (`cloud-foundry-shared-docker-service`) has been run for this `(service, stage)` pair and the info CUPS exists in the publisher space
- [ ] CF API endpoint, consumer CF org, and consumer CF space known
- [ ] Stage to consume (`live` or `preview`) — typically matches the consumer space's stage suffix

## Instructions

### Phase 0 — Resolve Publisher Coordinates

Run the **Shared Service Info CUPS Coordinate Resolution** algorithm from the architecture knowledge base. It returns:

- `--publisher-org` (e.g. `launchpad`)
- `--publisher-space` (`services-live` or `services-preview`)
- The info CUPS name (`<service>-info`)

Present these as defaults; only ask the user if the lookup fails or the user signals the defaults are wrong.

### Phase 1 — Run Setup Script

**Step 1a — Check CF auth**

```bash
cf target
```

If not authenticated, derive the passcode URL from `CF_API`, output it as a clickable markdown link, ask the user for the OTP via `AskUserQuestion`, and pass it via `--passcode`.

**Step 1b — Run the script**

```bash
bash <skill-dir>/scripts/setup-cf-shared-service-consumer.sh \
  --api              "<CF_API>"               \
  --service          "<SERVICE_NAME>"         \
  --publisher-org    "<PUBLISHER_CF_ORG>"     \
  --publisher-space  "services-<stage>"       \
  --consumer-org     "<CONSUMER_CF_ORG>"      \
  --consumer-space   "<CONSUMER_SPACE>"       \
  --port             "<CONTAINER_PORT>"       \
 [--protocol         "tcp"]                   (default: tcp) \
 [--passcode         "<CF_PASSCODE>"]         (omit if logged in)
```

Repeat once per consumer space. For an app deployed to both `<app>-live` and `<app>-preview` (Phase 1) or `live` and `preview` (Phase 2+), you typically run this **twice per phase**: live consumer × live publisher, preview consumer × preview publisher. The cross-stage combinations (live consumer → preview publisher) are deliberate exceptions and almost always wrong.

The script will:

1. Log in to CF (via SSO passcode if needed).
2. Resolve the publisher info CUPS — fetch its credentials payload via `cf curl "/v2/user_provided_service_instances?q=name:<service>-info&q=space_guid:<publisher-space-guid>"` — scoped to the publisher space, since the name exists in both stages.
3. Extract `internal_url`, `host`, `port`, `public_url` from the payload.
4. Create or update the per-consumer-space `<service>` CUPS with that payload (so consumer apps read it from VCAP_SERVICES under `user-provided.<service>[0].credentials`).
5. Add a network policy from any app in the consumer space to the publisher's service app on TCP/`<port>`.

### Phase 2 — Verify

```bash
# In the consumer space:
cf target -o "<CONSUMER_CF_ORG>" -s "<CONSUMER_SPACE>"
cf service "<SERVICE_NAME>"           # CUPS exists
cf network-policies                   # policy lists destination <service> in publisher org/space
```

If a consumer app is already bound:

```bash
cf env <consumer-app> | jq '.VCAP_SERVICES."user-provided"[] | select(.name=="<SERVICE_NAME>")'
cf ssh <consumer-app>
# inside the SSH session:
curl -sI "http://<SERVICE>-<STAGE>.apps.internal:<PORT>/health"
```

Expect HTTP 200. If you get a connection timeout, the network policy didn't take — `cf network-policies` in both the consumer and publisher spaces should show the entry.

### Phase 3 — Wire the bind into the consumer app's deploy script

The CUPS must be **bound** to each consumer app for its URL to reach `VCAP_SERVICES`, and the
bind must live in the app's **deploy script** — **not** a one-off `cf bind-service` — because a
CF app delete/recreate (e.g. a buildpack-cache reset) drops bindings, so they're re-applied on
every deploy. Don't leave this as a manual reminder; **inject** it:

1. **Locate** the consumer app's CF deploy script (commonly `scripts/cf-deploy.sh`; grep for
   `cf push` / `cf bind-service`).
2. If a `cf bind-service … <SERVICE>` isn't already present, **insert** the snippet from
   [`templates/bind-consumer-cups.sh`](templates/bind-consumer-cups.sh) — substitute `<SERVICE>`
   and the app-name variable the script already uses (e.g. `${APP}`/`${CF_SPACE}`) — **next to
   the app's other `cf bind-service` calls and BEFORE the stage/push** (so `VCAP_SERVICES` is
   populated on the next start). Keep it **non-fatal** (the `|| echo WARN …` form), matching how
   apps bind their DB CUPS during the transitional phase.
3. If you can't confidently locate/edit the script (non-standard layout, no obvious bind
   section), **print the snippet** and ask the app developer to add it — don't guess an
   insertion point.

After the next deploy (or, for an already-running app, `cf restart <app>` — a restart starts
the existing droplet with the current `VCAP_SERVICES`; restage only if the build reads the
binding), read it in app code from `VCAP_SERVICES`:

```js
// Example: Node.js consumer reading the platform service URL
const services = JSON.parse(process.env.VCAP_SERVICES);
const platform = services["user-provided"].find(s => s.name === "platform");
const platformUrl = platform.credentials.url;        // http://platform-live.apps.internal:3000
const platformPublic = platform.credentials.public_url; // https://platform.example.com
```

Use `credentials.url` (internal) for service-to-service calls inside CF, and `credentials.public_url` only when the call must escape the CF network (rare for backend-to-backend).

## Loop Exit Conditions

- ✅ `cf service <service>` shows the CUPS with the expected `credentials.url`
- ✅ `cf network-policies` lists a policy from the consumer space to the publisher's `<service>` app on TCP/`<port>`
- ✅ A consumer app `cf ssh`ed into the consumer space can `curl http://<service>-<stage>.apps.internal:<port>/health` and get 200
- ✅ The `cf bind-service … <service>` snippet is wired into the consumer app's deploy script
  (Phase 3) — not just bound once by hand — so it survives an app recreate
- ❌ Publisher info CUPS not found → publisher skill was not run for this (service, stage); stop and have it run first
- ❌ `cf curl` returns no credentials → publisher info CUPS was created without credentials; re-run the publisher skill
- ❌ Network policy created but consumer still cannot reach the service → check that `cf app <service>` in the publisher space is in `running` state, and that the internal route is mapped (`cf routes` in publisher space)

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `cf curl /v2/user_provided_service_instances?q=name:<svc>-info` returns empty | Wrong publisher space (info CUPS lives in `services-<stage>`, not `services`) | Re-run with the correct `--publisher-space` |
| Consumer wired to the **wrong stage's** backend (live CUPS got preview URL or vice versa) | `?q=name:<svc>-info` is **not space-scoped** — `<svc>-info` exists in both `services-live` and `services-preview`, so `.resources[0]` can pick the wrong instance | The script filters by `q=space_guid:` and asserts the resolved app is `<service>-<stage>`; if you hit a stage-mismatch error, the info CUPS in that space is genuinely mis-published — fix it on the publisher side |
| `cf add-network-policy` fails with `app not found` | Network policies are added from the consumer side and target an app by name in the publisher space; if you mistype the service app name or publisher space, this fails | Confirm `--service` matches the app name in the publisher space (it should, by convention) |
| Consumer app gets `ECONNREFUSED` to `<service>-<stage>.apps.internal` | Either no network policy, or the publisher app is stopped | Run `cf network-policies` and `cf app <service>` to confirm both; restart the service if it's stopped |
| Consumer app gets `ETIMEDOUT` | Network policy missing, or publisher space's internal-route binding was lost | Re-run this skill; verify with `cf routes -s services-<stage>` in the publisher space |
| `VCAP_SERVICES` doesn't show the CUPS after `cf bind-service` | App was not restarted after the bind | `cf restart <app>` — the running instances still carry the old environment; restage only if the build reads the binding |
| Wrong stage wired (live consumer → preview service) | Defaults applied without confirming stage | Always pass `--publisher-space services-<stage>` matching the consumer space's stage |
| Multiple consumer spaces, policy missing in one | Skill run only against one space | Re-run for each consumer space — policies are per-space |
