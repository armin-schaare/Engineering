---
name: cloud-foundry-pgboss-worker
description: >-
  Runs a pg-boss background worker as a second CF process next to the web app, from the
  same droplet, with least-privilege database wiring: the worker owns the pgboss schema
  through the migrator connection and grants the web's operator user DML so the web can
  enqueue. Composes on cloud-foundry-postgres-database. Also covers a worker that gets
  killed rather than failing: sizing the container against V8's cgroup-derived heap
  limit, budgeting memory per job, why batchSize > 1 and Promise.all in a batch handler
  break that, and recovering rows an uncatchable death left stuck in 'processing' (stale
  cutoff, heartbeat, sweep). Use when a CF Next.js/Node app needs a Postgres-backed job
  queue with the operator/migrator split, when a worker is OOMKilled or crash-looping,
  or when jobs are stuck in an in-progress status and retries do nothing.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    cloud-foundry-postgres-database
    stackit-cloud-foundry-knowledge
---

# Cloud Foundry pg-boss Worker

## Setup

This skill **composes on** [`cloud-foundry-postgres-database`](../cloud-foundry-postgres-database/SKILL.md). Apply that one first — it provisions the per-space database, the **operator** (DML-only) and **migrator** (DDL) users, the `<space>-db-operator` / `<space>-db-migrator` CUPS, and the migrate-at-start `cf-start.js` / `cf-deploy.sh`. This skill adds the worker process, the queue schema, and the queue's privilege wiring on top.

When emitting commands, follow the **Command Presentation** convention from [`stackit-cloud-foundry-knowledge/SKILL.md`](../stackit-cloud-foundry-knowledge/SKILL.md): prefill every argument (no `<placeholder>` templates) and emit **PowerShell on Windows / bash on Linux+macOS**.

---

## Context

A [pg-boss](https://github.com/timgit/pg-boss) job queue stores all of its state — pending jobs, retries, schedules, archive — in a dedicated **`pgboss` schema** in the same Postgres database. The app is a **producer/consumer** split:

- **Web** (producer): calls `boss.send(queue, payload)` during a request → `INSERT` into `pgboss.job`. Runs as the **operator** (DML-only).
- **Worker** (consumer): a long-running process that creates, owns and migrates pg-boss's tables, processes jobs, and runs schedules. Runs as the **migrator** (DDL).

The crux is a **cross-role privilege gap**:

```text
admin (setup)     ── GRANT CREATE ON DATABASE → migrator                 (once)
worker (migrator) ── pg-boss migrate:true ──▶ CREATE SCHEMA pgboss + owns the TABLES  (DDL, self-healing)
web (operator)    ── boss.send() ───────────▶ INSERT INTO pgboss.job                  (DML)
```

The operator can resolve the schema but has **no** privileges on the migrator-owned `pgboss` tables by default — so the web's `send()` fails with `permission denied for table pgboss.job`. The fix: **the worker grants the operator DML right after `boss.start()`** — by construction race-free (the tables exist and the migrator owns them, so it may grant), and idempotent on every boot.

> **The worker self-provisions the schema — the admin's only job is one grant.** pg-boss's `migrate:true` issues `CREATE SCHEMA IF NOT EXISTS pgboss` at *every* start, and managed Postgres (STACKIT Flex) checks `CREATE`-on-database **before** the "already exists" short-circuit — verified empirically: as the migrator, `CREATE SCHEMA IF NOT EXISTS pgboss` fails with `permission denied for database` even when the schema already exists. So **pre-creating the schema is neither sufficient nor necessary**: insufficient because the moment the queue tables are lost (a shared DB loses them) the worker re-runs the installer, hits `CREATE SCHEMA` and crash-loops; unnecessary because with `CREATE`-on-database the worker creates the schema + tables itself and **self-heals** on any loss. The admin grants the migrator `CREATE`-on-database **once** (the `cloud-foundry-postgres-database` skill's `--queue-schema pgboss` does exactly this). Skip it and the worker crash-loops at `boss.start()` with `permission denied for database`.

**Why the grant from the worker, not the migration step?** The grant must cover the tables pg-boss creates for its queues (their exact layout — registry, partitions — varies by major version), which only exist after `boss.start()` / `createQueue`. Granting from an app migration would miss them and could race the worker. Granting from the worker, after `boss.start()`, is deterministic.

### The worker's second failure mode: it can be killed, not just fail

The privilege wiring above is what stops the worker from *starting*. The rest of this skill's hard-won material is about a worker that starts fine and then **dies mid-job**, which is a different problem with a different shape:

- **A process death is not an exception.** A V8 out-of-memory abort, an OOMKill from the cell, or a SIGKILL on evacuation runs no `catch` and no `finally`. Nothing you write inside the handler observes it.
- **It is not scoped to the job that caused it.** With `batchSize > 1`, one job's allocation takes down every sibling in the same handler invocation — and every database claim they hold.
- **Its damage outlives the process.** Whatever the handler wrote to mark work in progress is still there when the replacement boots, and the replacement is usually the same pid (node is pid 1 in the container), so pid-based ownership markers lie.

Step 4 sizes the container so this happens less; step 5 shapes the batch so one job cannot take its siblings with it; the Troubleshooting table covers recovering the rows a death left behind. Treat all three as one topic — fixing memory without fixing recovery leaves stuck rows behind after every incident, and fixing recovery without fixing memory means recovering constantly.

---

## Prerequisites

- [ ] `cloud-foundry-postgres-database` already applied (operator + migrator CUPS exist and bind). The migrator is granted **`CREATE`-on-database** in **Step 0** below, so the worker can self-provision (and self-heal) the `pgboss` schema.
- [ ] The app uses `pg-boss` and the **migrate-at-start** deploy flow from the base skill (`cf-start.js` → `cf-deploy.sh` runs `cf start`, which stages the fresh droplet).
- [ ] `cf-start.js` is the **entry-aware** variant (`node scripts/cf-start.js <server.js|worker/index.js>`), so one script serves both processes.

---

## Instructions

### 0 — Grant the migrator `CREATE`-on-database (admin, once per environment)

On a managed instance the migrator lacks `CREATE`-on-database by default, so pg-boss's installer (`CREATE SCHEMA IF NOT EXISTS pgboss`, run at *every* `boss.start()`) crash-loops with `permission denied for database` — even if the schema is pre-created, because STACKIT checks the privilege **before** the existence short-circuit. Fix it once per stage via the base skill's generic **`--queue-schema-only`** flag: it grants the migrator `CREATE`-on-database (and pre-creates the schema as a head start). The worker then **self-provisions** pg-boss's schema + tables and **self-heals** if they're ever lost. It **rotates no credentials and needs no app restart**, so it's safe against a live environment. This is admin-level work: it needs admin DB credentials that have `CREATE`-on-database (or DB ownership). With **direct** admin creds (`--admin-host/...`) it's a pure `psql` operation — **no `cf` login needed** (only `psql` + network access to the DB).

**Gather** (then prefill — see the Command Presentation convention): `CF_API`, `CF_ORG` and the app space(s) from `.gitlab-ci.yml` (do **preview first, then live**); the schema name (`pgboss`, or a project-prefixed name on a database shared across projects — it must match the app's pg-boss `schema` option); and the admin creds — **prefer** the admin CUPS via the CF SSO passcode (`--admin-cups-name <instance>-admin` + `--services-space` + `--passcode`): paste the one-time CF token and the script reads the creds from the CUPS, so you type **no DB password**. Fall back to direct `--admin-host/user/pass` only when there is **no** admin CUPS (e.g. a manually set-up DB). See the base skill's *Admin credentials* for the full picture (`psql` has no SSO of its own — the passcode authenticates `cf`).

**Run** (preview first):

```bash
# Option A (preferred) — admin CUPS + CF SSO passcode (no DB password typed):
bash <cloud-foundry-postgres-database-dir>/scripts/setup-cf-postgres-database.sh \
  --api "<CF_API>" --org "<CF_ORG>" \
  --app-space "<app>-preview" \
  --queue-schema pgboss --queue-schema-only \
  --admin-cups-name "<instance>-admin" --services-space "<services-space>" \
  --passcode "<one-time CF passcode>"
```

Re-run with `--app-space "<app>-live"` once preview is verified. Idempotent — safe to re-run.

> **Which form on which path:**
>
> - **Admin CUPS + `--passcode`** (preferred): run the **script** (`bash …`) — it needs `cf` to read the CUPS, so it's not a native-shell op.
> - **Direct admin creds** (`--admin-host/user/pass`, no CUPS): the operation is just `CREATE SCHEMA` + grants → on Windows emit the **native `psql`** form, not a `bash`-wrapped `.sh` (Command Presentation convention; the architecture skill has the snippet). This path needs only `psql` — no `cf`, no bash.

**Verify:** after the worker deploys (Steps 1–5), it reaches `running` **without** `permission denied for database` at `boss.start()` (see Verification below).

| Symptom | Cause | Fix |
| --- | --- | --- |
| `permission denied for database` at `boss.start()` | the migrator lacks `CREATE`-on-database — Step 0 not applied, or the role doing the grant couldn't grant it | re-run Step 0; the granting role must itself have `CREATE`-on-database or own the DB |
| `connection refused` / timeout to the DB | the runner's IP isn't in the instance ACL — expected, since the ACL admits the CF foundation's egress only | run it from inside CF (`cf ssh`, `cf run-task -k <droplet-size>`) or from CI; if you must add an IP, remove it again afterwards rather than leaving the ACL widened |

### 1 — Split pg-boss config: web is send-only, worker owns everything

The **worker** opens pg-boss with the defaults (`migrate`, `supervise`, `schedule` all on) and is the only place that calls `createQueue`. The **web** opens it with all three off and **never** calls `createQueue` (`createQueue` writes to pg-boss's queue registry/partitioning = DDL the operator can't do):

```ts
// web — producer only
const boss = new PgBoss({ connectionString, supervise: false, schedule: false, migrate: false });
await boss.start();            // verifies the schema (SELECT) — needs the grant below
// NO createQueue here. Just boss.send(...).
```

```ts
// worker — owns migrate/supervise/schedule + createQueue
const boss = new PgBoss(workerConnectionString);   // defaults: migrate/supervise/schedule on
await boss.start();
await boss.createQueue('...');  // one per queue
```

### 2 — Point the worker at the migrator connection

pg-boss `migrate: true` needs **DDL** to create/upgrade the `pgboss` schema; the operator is DML-only. In `cf-start.js`, set `WORKER_DATABASE_URL` to the migrator CUPS (the worker reads it in preference to `DATABASE_URL`); the web keeps `DATABASE_URL` = operator:

```js
// in cf-start.js, where the migrator CUPS is resolved:
if (migratorSvc?.credentials?.uri) {
  process.env.MIGRATOR_DATABASE_URL = migratorSvc.credentials.uri;
  // Worker (pg-boss migrate:true) needs DDL to own its pgboss schema → migrator.
  // Only the worker process reads WORKER_DATABASE_URL; the web keeps DATABASE_URL (operator).
  process.env.WORKER_DATABASE_URL = migratorSvc.credentials.uri;
}
```

```ts
// worker entrypoint
const connectionString = process.env.WORKER_DATABASE_URL ?? process.env.DATABASE_URL;
```

### 3 — Grant the operator on pgboss from the worker

Copy [templates/pgboss-grant.ts](templates/pgboss-grant.ts) into the worker (e.g. `worker/lib/pgboss-grant.ts`) and call it **after** `boss.start()` + `createQueue`:

```ts
import { grantOperatorOnPgboss } from './lib/pgboss-grant';

await grantOperatorOnPgboss({
  migratorConnectionString: connectionString,   // the worker (migrator) connection
  operatorUri: process.env.DATABASE_URL,         // operator URI (cf-start.js sets it on the worker too)
  log: msg => console.log(`[Worker] ${msg}`),
  warn: (msg, err) => console.warn(`[Worker] ${msg}`, err ?? ''),
});
```

It learns the operator username from `DATABASE_URL`, grants USAGE + DML on the `pgboss` schema and `ALTER DEFAULT PRIVILEGES` for future partitions. Best-effort: a failure is logged but does not crash the worker.

### 4 — Add the worker process to the manifest(s)

Use a CF v3 `processes:` block so web + worker run from the **same droplet** (one build, one push). The worker has **no route** and a `process` health-check:

```yaml
applications:
  - name: <app>
    buildpacks: [nodejs_buildpack]
    routes:
      - route: <hostname>
    env:
      NODE_ENV: production
    processes:
      - type: web
        command: node scripts/cf-start.js server.js
        instances: 1
        memory: 2G
        disk_quota: 6G       # the droplet (~1.8G) + buildpack cache + compression
        health-check-type: port
      - type: worker
        command: node scripts/cf-start.js worker/index.js
        instances: 1
        memory: 1G           # see the sizing note below — 512M is not a safe default
        disk_quota: 3G       # same droplet, smaller heap
        health-check-type: process
```

> Per-process `memory`/`disk_quota` are reserved per instance — keep the sum within the CF space quota. Raising the worker is not free: check `cf org <org> --guid` → `cf curl /v3/organizations/<guid>/usage_summary` against the org quota **before** the push, or `cf push` fails on quota with the app already stopped.

#### Sizing the worker — what the container gives V8, and what the bundle takes first

**Two thirds of the container is not yours.** V8 derives its old-space limit from the container's memory cap — roughly **half** — and the esbuild bundle is parsed and compiled into that heap at startup, *before the first job runs*. Measured on `node:22-slim`:

| container cap | V8 `heap_size_limit` | `os.totalmem()` |
| --- | --- | --- |
| `-m 512m` | **259 MB** | 15840 MB (the host) |
| `-m 1g` | **524 MB** | 15840 MB (the host) |

Reproduce it for whatever Node major the app pins — the behavior is version-dependent and worth re-checking rather than trusting this table:

```bash
docker run --rm -m 1g node:22-slim node -e \
  "console.log((require('v8').getHeapStatistics().heap_size_limit/1048576).toFixed(0)+' MB')"
```

Note which value tracks the container and which does not: **`heap_size_limit` respects the cgroup, `os.totalmem()` reports the host.** Any sizing logic that reaches for `os.totalmem()` — or for `os.freemem()` — is reading the cell, not the app, and will be wrong by an order of magnitude on CF. That cuts both ways: code that *budgets* against the container cap while the process actually dies at V8's limit is budgeting against a wall twice as far away as the real one.

So a worker that holds a document, an image, or a base64 payload in memory has far less room than the manifest suggests: a 512M cap on a bundle of ~215 MB leaves roughly 40 MB of usable old space, which one PDF parse consumes. **512M is a safe default only for a worker that moves rows around.** Anything that renders, parses, or encodes a file wants 1G as the floor, and wants the arithmetic done rather than guessed:

```text
usable old space ≈ (container cap / 2) − bundle resident size − steady-state working set
```

Get the bundle's resident cost from the worker's own startup log (`process.memoryUsage().heapUsed` right after boot) rather than from the file size on disk — minification changes it substantially, which makes it a **memory** setting for a worker, not a download-size one.

#### Budgeting in code — two walls, and which one is nearer

A worker that refuses oversized input *before* allocating (the only defense against an uncatchable V8 abort) needs a limit to measure against, and there are two:

- **The container wall** — the cgroup limit (`/sys/fs/cgroup/memory.max` on v2, `/sys/fs/cgroup/memory/memory.limit_in_bytes` on v1; treat `max` or a value in the terabytes as "unlimited"). It counts the whole process, including buffers outside the V8 heap. Crossing it gets an OOMKill.
- **The heap wall** — `v8.getHeapStatistics().heap_size_limit`. It bounds JavaScript objects: parsed documents, extracted text, base64 strings. Crossing it is the abort no `catch` sees.

Neither always wins. Above ~512 MB the heap wall is roughly half the container wall; **below it the relation inverts** — V8 keeps a floor and reports a heap limit *above* the cgroup ([nodejs/node#64646](https://github.com/nodejs/node/issues/64646): 96, 128 and 256 MB containers all report ~262 MB). Budget against `min(container, heap)`, and **log the resolved limit and its source (`env` / `cgroup-v2` / `cgroup-v1` / `v8-heap`) at worker start** — otherwise an unreadable cgroup file silently turns every check into a pass and nothing says so.

Two traps in the "memory left" half of the arithmetic:

- **Raw `rss` only ever rises.** V8 does not return heap it has grown into, so `limit − rss` makes a worker that once read one big document refuse everything afterward until restarted. Subtract the heap V8 holds but is not using: `occupied = rss − (heapTotal − heapUsed)`.
- **`rss` against the heap wall double-charges.** `rss` includes non-heap memory (code, native buffers) that does not count toward `heap_size_limit`. When the heap wall is the nearer one, `heapLimit − occupied` understates what is left by that non-heap amount, on top of any safety factor — safe, but it can refuse ordinary input. Either budget heap and non-heap allocations separately (`heapLimit − heapUsed` for heap, `container − rss` for native buffers), or check the refusal ceiling this produces against the largest input you accept (upload cap) before shipping.

### 5 — Decide the batch shape before it decides for you

`boss.work(queue, { batchSize: N }, handler)` hands the handler **N jobs at once**, and pg-boss fetches the next batch only after the handler resolves. Two consequences that are easy to get wrong in opposite directions:

**`Promise.all` in a batch handler crashes the worker.** It rejects on the first failure and returns while the other jobs are still running; their later throws then land as `unhandledRejection` with nothing awaiting them. Use `allSettled`, then re-throw the first failure so pg-boss still fails the batch and schedules retries:

```ts
async function runBatch<T>(jobs: Job<T>[], fn: (job: Job<T>) => Promise<void>): Promise<void> {
  const results = await Promise.allSettled(jobs.map(fn));
  const first = results.find((r): r is PromiseRejectedResult => r.status === 'rejected');
  if (first) throw first.reason;
}
```

Keep a `process.on('unhandledRejection', …)` handler that logs and stays alive as a backstop, but do not rely on it — a rejection is a bug to fix, not a condition to survive.

**`batchSize > 1` does not compose with any per-job resource check.** If the handler asks "does this document fit in the memory I have left?" before allocating, jobs that start together all read the *same* snapshot and are each admitted at their full share of it — so a batch of two is admitted at 120 % of what exists, and a batch of four at 240 %. The failure is not a rejected job: it is a V8 abort that takes the whole process down, along with every sibling job and every claim they hold.

For such a queue, run the batch **sequentially** so each job's snapshot includes what its predecessors took. `batchSize` still controls how many jobs are fetched per poll, which is the part worth keeping:

```ts
async function runBatchSequentially<T>(jobs: Job<T>[], fn: (job: Job<T>) => Promise<void>): Promise<void> {
  let failure: { reason: unknown } | null = null;
  for (const job of jobs) {
    try { await fn(job); } catch (reason) { failure ??= { reason }; }
  }
  if (failure) throw failure.reason;
}
```

The rule of thumb: **admission control and concurrency have to be designed together, or the admission control is decorative.** A queue whose jobs each touch a bounded, small amount of memory keeps `runBatch`; a queue whose jobs read whole files gets `runBatchSequentially`.

**Sequential batches start pg-boss's expiry clock early.** Every job in a batch is fetched at the same moment, and `expireInSeconds` runs from that fetch — so the second job's expiry keeps ticking while it waits behind the first. pg-boss does not cancel the handler, so the job still runs; it also gets a retry. That is harmless only when the handler's claim makes a duplicate run a no-op (see Troubleshooting). Without such a claim, either size `expireInSeconds` for `batchSize × max runtime` or keep `batchSize: 1`.

### 6 — Add the regression test

Copy [templates/pgboss-grant.test.ts](templates/pgboss-grant.test.ts) (DB-gated; runs only with `DATABASE_URL_TEST`). It provisions throwaway operator/migrator roles in an isolated schema and asserts the operator is **denied before** the grant and can **enqueue after** it — guarding the whole mechanism against regression.

---

## Verification

```bash
cf push ... && cf start <app>           # web + worker from the same droplet
cf app <app>                            # web 1/1 AND worker 1/1 running
cf logs <app> --recent | grep pgboss    # "pgboss DML privileges ... granted to operator '...'"
```

Then trigger a web action that enqueues a job and confirm the worker picks it up (`cf logs <app> --recent`).

---

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| A job's row sits on an in-progress status (`'processing'`, `'running'`) **forever**, and every retry is a no-op | The handler claims work with an atomic status transition (`UPDATE … WHERE status='pending'` → `'processing'`) as an idempotency guard, and the process was **killed** rather than failed — a V8 out-of-memory abort, an OOMKill, a SIGKILL on evacuation. None of those run a `finally`, so nothing releases the claim, and the retry finds the claim taken and *returns normally*, which ends the job for good | Three parts that must all agree, and they interlock: (1) a **stale cutoff** after which a claim is assumed abandoned; (2) a **heartbeat** the running job writes to the claimed row, so the cutoff measures silence rather than runtime — without it the cutoff has to exceed the longest job that will ever run, which is not a number anyone knows; (3) a **sweep** that fails or re-enqueues rows past the cutoff. Scope every terminal write to the claim's own attempt counter, so a run that lost its claim cannot overwrite the winner's result. **Do not** rely on pg-boss's `expireInSeconds` to deliver the retry after the cutoff: see the next row |
| The stale-claim recovery above works in tests and not in production, for long jobs only | `expireInSeconds` and the stale cutoff are measured **from different origins**: pg-boss's expiry runs from *job fetch*, the cutoff runs from the *last heartbeat* ≈ *process death*. Setting `expireInSeconds = cutoff + smallMargin` therefore only holds for a job that dies within `smallMargin` of being fetched; anything longer-running has its retry arrive while the row still looks fresh, skip, and end. Long jobs are exactly the ones that die of memory, so the mechanism fails precisely where it is needed. A test asserting `expireInSeconds > cutoff` passes and proves nothing — it never models the two clocks | Either size the margin against **maximum job runtime** (`expireInSeconds = cutoff + maxRuntime`), or stop using pg-boss expiry for recovery at all and let the sweep own it: have the sweep set the row back to `pending` and re-enqueue when the attempt count is under its ceiling. The second is cleaner — one owner instead of two mechanisms racing — and it needs an attempt ceiling, since a document that kills the worker kills it again |
| A job sits on `'processing'` **forever even though heartbeat and sweep are in place**, and the whole queue behind it has stopped | A **timer-driven** heartbeat keeps the claim fresh for as long as the process lives — including while it waits on a call that never returns. The sweep never sees the row as stale, and pg-boss fetches the next batch only after the handler resolves, so one hang stalls the queue on a single-instance worker. The usual un-timed calls: the AI SDK's `generateText` (no timeout of its own) and the AWS SDK `S3Client` (no request timeout by default) | Give **every external await in a heartbeat-covered job its own deadline** (`abortSignal: AbortSignal.timeout(...)` for AI SDK calls, `requestHandler: { requestTimeout, connectionTimeout }` on `S3Client`, the same for secret-store or other HTTP clients), or wrap the whole job in one deadline shorter than the stale cutoff. A heartbeat trades "recovered after the cutoff" for "held while alive" — only a deadline makes "alive" mean "making progress" |
| The recovery sweep runs, logs a clean sweep, and recovers nothing | The job table has `FORCE ROW LEVEL SECURITY`, and the sweep queries it without `app.current_tenant_id` — FORCE RLS fails closed, so the query returns zero rows rather than an error (the same property that makes an unscoped migration backfill match 0 rows) | Walk the tenants (the tenant table has no RLS) and run each tenant's sweep inside its tenant context. Isolate per-tenant failures so one tenant cannot block the others |
| After a recovery re-enqueue, the queue holds a job for a row that never moved — or a row sits on `'pending'` with no job | The sweep called `boss.send` inside the transaction that updates the row: the send goes over a different pool, so a rollback leaves the job behind, and holding the transaction open across that round-trip widens the window | Two phases: update rows in the transaction, commit, *then* enqueue. If the enqueue fails, move the row from `'pending'` to `'failed'` so it does not look queued. A crash between commit and enqueue still orphans a `'pending'` row — cover it in the sweep (`'pending'` older than the cutoff with no job) or accept it knowingly |
| A user's manual retry fails immediately with "attempt limit reached" | The attempt ceiling that stops a worker-killing document from looping is counted on the row, and the manual retry reset the status but not the counter | Reset `attempts` to 0 on user-initiated retry; the ceiling is for automatic recovery, not for a human deciding to try again |
| `permission denied for table pgboss.job` when the web enqueues | Operator has `USAGE` on the schema (granted at provisioning) but no DML on the migrator-owned pgboss tables | Ensure the worker calls `grantOperatorOnPgboss(...)` after `boss.start()`; check `cf logs` for the grant line |
| Worker crash-loops on start with a DDL error | `migrate: true` running as the operator (DML-only) | Set `WORKER_DATABASE_URL` to the **migrator** CUPS in `cf-start.js` (step 2) |
| Worker crash-loops at `boss.start()` with `permission denied for database` (`aclcheck_error`) | The migrator lacks `CREATE`-on-database, so pg-boss's `CREATE SCHEMA IF NOT EXISTS pgboss` fails — STACKIT checks the privilege **before** the "already exists" short-circuit, so a pre-created schema does **not** help (it only papered over this until the queue tables were lost) | Grant it: re-run `cloud-foundry-postgres-database` with `--queue-schema pgboss --queue-schema-only`. One-off on an existing DB (as admin/owner): `psql "<admin-uri>/<db>" -c 'GRANT CREATE ON DATABASE <db> TO <db>_migrator;'`. Then bring the crash-looped worker up: if it only needed the grant, `cf restart-app-instance <app> 0 --process worker` is enough; after a *failed* `cf start` (no started droplet) use a fresh `cf push` + `cf start`, **not** `cf restart` (`cf restart` only restarts an existing droplet, and a failed `cf start` leaves none to restart). |
| `permission denied` for a **new** queue after a deploy | A new pg-boss queue table the operator wasn't granted on | The grant includes `ALTER DEFAULT PRIVILEGES` for future tables; it re-runs every worker boot — restart the worker (`cf restart`) if it predates the queue |
| Queue broken after a **major pg-boss upgrade** (e.g. v10 → v11/v12) | v11+ changed the `pgboss` schema and partitioning and does **not** auto-migrate from v10 (`Cannot migrate pg-boss schema from version N`); v12 also drops the default export (`import { PgBoss }`) and rejects colons in queue names | Coordinate the upgrade (staging first, backup, rollback plan) — don't just merge. Alternatively, in a maintenance window, reset the schema and let the self-provisioning worker rebuild it on the new layout (queued jobs and archive are lost; schedules re-register at worker start). **How to reset:** `DROP SCHEMA pgboss CASCADE` usually fails with `must be owner of schema pgboss` — the provisioning step pre-creates the schema as **admin**, so the migrator only owns the objects *inside*. Emptying it is equivalent: as the migrator (e.g. via `cf run-task`, with `-k 2G` so the droplet fits the task disk), drop all **tables, enum/domain types, sequences AND functions** in `pgboss` — v12 installs SQL functions (`create_queue`, `delete_queue`) that v10 didn't have. And **scale the worker to 0 first** (`cf scale <app> --process worker -i 0`): sweeping while the crash-looping worker races its own install can interleave — verified failure mode: install completes, sweep removes tables but misses the functions, and every later install batch dies on `CREATE FUNCTION … already exists`, which pg-boss's `create()` **silently swallows** as a benign install race while the atomic batch rolls back — a permanent half-installed crash-loop with no error in the log pointing at the leftover functions. Sweep, then scale back to 1 |
| Web fails enqueuing right after a brand-new deploy | Web `send()` reached a queue before the worker created it | Transient on first boot only; the worker creates all queues at start and stays up. Web enqueues happen on user actions, well after |
| Migrator owns app tables AND pgboss, worker over-privileged | Worker uses the migrator connection for everything | Acceptable for a trusted background worker. With `FORCE ROW LEVEL SECURITY` the migrator is still subject to RLS, so per-tenant job processing stays isolated when the worker sets `app.current_tenant_id`. **Note the flip side of that same property:** because `FORCE` binds the owner, a **migration** running as the migrator is equally subject to the policy — with no `app.current_tenant_id` set, a data backfill matches **0 rows** silently instead of failing. Isolation here, footgun there; see `cloud-foundry-postgres-database` § *Known Gotchas* |
| Worker crash-loops at **startup** with a `fileURLToPath`/`import.meta` `TypeError` ("path argument must be of type string") | The app uses Prisma's new **`prisma-client` (ESM) generator**. Its generated client runs `globalThis.__dirname = path.dirname(fileURLToPath(import.meta.url))` at module load; the worker's **esbuild CJS** bundle (which transitively imports the client via shared `src` services, e.g. a storage service → `@/lib/db`) rewrites `import.meta.url` to `undefined` → throws | Set **`moduleFormat = "cjs"`** + `runtime = "nodejs"` on the `prisma-client` generator so it emits a CJS-safe client (no `import.meta`). The query compiler ships as base64-embedded WASM-in-JS, so no `.wasm` path resolution is needed in the bundle. (A web-only Next.js app can use the ESM default — only the esbuild-bundled worker forces CJS.) |
