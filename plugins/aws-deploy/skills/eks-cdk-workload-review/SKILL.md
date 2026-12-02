---
name: "eks-cdk-workload-review"
description: >-
  Review a contribution (MR/PR or changed files) to an EKS CDK application for
  compliance with architectural conventions, best practices, and platform requirements.
  Checks that the change is correctly modeled — a brand-new app vs. a component folded
  into an existing app — and covers the EKS workload manifests (naming, Flux config, ESO
  setup) and the CDK infrastructure stack (IRSA, SSM parameters, uptime monitors, CI
  wiring). Use when
  reviewing a merge request that adds or modifies an EKS workload or its CDK
  infrastructure.
metadata:
  requires: >-
    eks-cdk-workload-knowledge
---

# EKS CDK Workload Review

## Setup

Start by reading the shared knowledge base:

```text
read: skills/eks-cdk-workload-knowledge/SKILL.md
```

All naming conventions, manifest rules, Flux constraints, CDK patterns, and CI requirements are defined there. Use them as the review rubric throughout this skill.

---

## Input

Accept one of the following from the user:

- A **MR/PR diff** (paste or file path) — review only the changed files
- A **directory path** — review all manifests under that path
- An **app name** — locate the app under `eks/apps/{app-name}/` and `cdk/lib/` and review both sides

If the scope is ambiguous, ask before proceeding.

---

## Review Checklist

Work through each section below. For each item, report:

- ✅ **Pass** — compliant
- 🟡 **Minor** — small deviation or nit; note it, non-blocking
- 🟠 **Should fix** — works but deviates from convention; flag with explanation, non-blocking
- 🔴 **Violation** — must be fixed before merge

Collect all findings and present them as a single structured report at the end (see Report Format below).

### Finding reference examples

For every violation or warning, **search the existing codebase for an app that already implements the correct pattern** and link to it in the report. This anchors the feedback in real, working code that the author can copy directly.

How to find references — search commands to run:

| Finding | Search command |
| --- | --- |
| Resource `requests`/`limits` | `grep -rl "requests:" eks/apps/*/base/` — pick a deployment or statefulset |
| `securityContext` | `grep -rl "runAsNonRoot\|allowPrivilegeEscalation" eks/apps/*/base/` |
| Overlay `commonLabels.environment` | `grep -rl "environment:" eks/apps/*/overlays/` |
| Flux `interval: 10m` | Read an active (non-commented) CRD from `eks/cluster/flux/production/apps/` |
| `ParameterBlock.accessPolicy` on SA role | `grep -rn "addManagedPolicy" cdk/lib/*.ts` |
| Field-based `create*()` method wiring | `grep -rn "private.*: iam\.ManagedPolicy" cdk/lib/*.ts` |
| `grantReadWrite` on S3 | `grep -rn "grantReadWrite" cdk/lib/*.ts` |
| ExternalSecret purpose naming | `grep -rn "ext-sec" eks/apps/*/base/externalsecret.yaml` — find a focused name |
| Static volume selected by ARN | `grep -rn "staticVolumeBackupResources\|findReferencedVolumeId" cdk/lib/*.ts` |
| Restore/resize procedure next to a static PV | `grep -rln "modify-volume" eks/apps/*/base/` |
| Uptime monitor next to the Route53 record | `grep -rn "createUptimeCheckMonitors\|UptimeCheckMonitorBlock(" cdk/lib/*.ts` — prefer one whose stage gate carries a verification comment |
| Per-stage Docker Lambda asset with `STAGE` buildArg | `grep -rn "STAGE: this\.stage\|STAGE: stage" cdk/lib/**/*.ts` — should appear inside a `fromImageAsset` or `DockerImageAsset` `buildArgs` block in any `*-infra-stack.ts` (per-stage) file |

If no existing app demonstrates the correct pattern, omit the reference rather than citing a partial example.

---

### 0. Change model (new app vs. component of an existing app)

First determine whether the contribution should be a **new app (Case A)** or a **new component of an existing app (Case B)** — see **Two Kinds of Change** in the knowledge base. Contributors frequently scaffold a full new app for what is really a component that ships with an existing app.

- [ ] If the workload has an **independent lifecycle / own product identity**, Case A is correct — its own folder, Flux Kustomization, namespace/SA/IRSA, CDK stack, and CI jobs.
- [ ] If it **ships and releases with an existing app** (a sidecar, proxy, or companion pod), Case B is correct — flag as 🔴 if it was instead scaffolded as a separate app:
  - a new `eks/apps/{component}/` folder or Flux Kustomization CRD where the manifests should be **appended as documents to the host app's base files**
  - a new namespace/ServiceAccount/SecretStore/IRSA role where it should **reuse the host app's**
  - a new CDK stack + `cdk/bin` registration + CI deploy jobs where the resources should be **folded into the host app's stacks**
  - a newly-minted IdP/OAuth client, DB, or bucket duplicating one the host app already has
- [ ] For a Case B contribution, verify the folding is correct: manifests appended as documents (no subfolder), host SA/SecretStore reused, substitute vars added to the host app's Flux Kustomization, **no** redundant `ImageUpdateAutomation`, and the `$imagepolicy` marker namespace equals the host app's namespace.

---

### 1. Repository structure

- [ ] Manifests live under `eks/apps/{app-name}/base/` and `eks/apps/{app-name}/overlays/`
- [ ] Each active stage has an overlay directory named `{app-name}-{stage}`
- [ ] Each overlay contains exactly `kustomization.yaml` and `namespace.yaml`
- [ ] Flux Kustomization CRDs exist under `eks/cluster/flux/{environment}/apps/` for each active stage
- [ ] CDK stack file(s) exist under `cdk/lib/`

---

### 2. Naming conventions

Check every resource `metadata.name` against the naming table in the knowledge base:

- [ ] Deployment: `{app}-dpm` / StatefulSet: `{app}-sts` / DaemonSet: `{app}-ds`
- [ ] Job / CronJob: `{app}-{purpose}-jb` (plus `-${tag}` if it must re-run per release)
- [ ] Service: `{app}-svc`
- [ ] Ingress: `{app}-ing`
- [ ] ServiceAccount: `{app}-sa`
- [ ] Role: `{app}-{purpose}-rl` / RoleBinding: `{app}-{purpose}-rb` — and `roleRef.name` matches the Role's actual name (a dangling `roleRef` applies cleanly and grants nothing)
- [ ] Flux: `{image}-ir` / `{image}-ip` (named after the **image**) and `{app}-iua`
- [ ] SecretStore: `{app}-aws-parameter-secret-store`
- [ ] ExternalSecret: `{app}-{purpose}-ext-sec`
- [ ] K8s Secret target: `{app}-{purpose}-sec`
- [ ] ConfigMap: `{app}-{purpose}-cm`
- [ ] Namespace: `{app}-{stage}`
- [ ] Pod label `app`: `{app}-{role}`
- [ ] CDK stack ID: `{app}-infra-{stage}` / `{app}-infra-all`
- [ ] IRSA role name: `eks-{app}-sa-{stage}`
- [ ] SSM parameter name: `{APP}_{SECRET}_{STAGE_UPPER}`

---

### 3. Workload manifest quality

- [ ] `reloader.stakater.com/auto: "true"` annotation present on Deployment/StatefulSet
- [ ] Node affinity set on `lifecycle: ${node_type}` (spot)
- [ ] Liveness and readiness probes use **separate** paths
- [ ] Liveness `initialDelaySeconds` ≥ 120 (or justified if lower for a fast-starting app)
- [ ] Probe timing: `periodSeconds: 15`, `failureThreshold: 3`, `timeoutSeconds: 10`
- [ ] `imagePullPolicy: ${image_pull_policy}` (not hardcoded)
- [ ] Resource `requests` and `limits` both set
- [ ] StatefulSet: `securityContext.fsGroup` set; init container present if app runs non-root
- [ ] If `runAsNonRoot: true` is set: Dockerfile must use a numeric `USER` (e.g. `USER 1001`), not a named user — Kubernetes cannot verify named users at admission time

---

### 4. Ingress

- [ ] `ingressClassName: nginx-external`
- [ ] Annotation `cert-manager.io/cluster-issuer: letsencrypt-issuer` present
- [ ] TLS secret name is `${app_host}-cert-sec` (host-keyed, cert-manager-managed) — one per `spec.tls[]` host as `${host}-cert-sec`
- [ ] Host uses `${app_host}` postBuild variable (not hardcoded)
- [ ] No gratuitous `secretName` rename on an existing ingress (triggers cert re-issuance / Let's Encrypt rate-limit risk — if intentional, it should be staged in rate-limit-aligned batches, not bundled as a free refactor)

---

### 5. ServiceAccount and IRSA

- [ ] `eks.amazonaws.com/role-arn` annotation present and uses `${aws_account_id}` variable
- [ ] Role ARN pattern matches `arn:aws:iam::${aws_account_id}:role/eks-{app}-sa-${stage}`
- [ ] CDK trust policy `system:serviceaccount` subject exactly matches namespace (`{app}-{stage}`) and SA name (`{app}-sa`)
- [ ] Every `ImageRepository` sets `provider: aws` and `serviceAccountName: ecr-credentials-sa`, that exact name. 🔴 on any other ServiceAccount: since Flux 2.10 the cluster grants token creation for `ecr-credentials-sa` only, so the ECR scan fails silently and image automation stops. See **ImageRepository authenticates to ECR as `ecr-credentials-sa`** in the knowledge base

---

### 6. External Secrets Operator (ESO)

- [ ] SecretStore uses `jwt.serviceAccountRef` for auth (IRSA pattern)
- [ ] SecretStore references the correct ServiceAccount name
- [ ] ExternalSecret `refreshInterval: 1h` — flag any app-specific shortening as 🟠 and ask what it is for; `refreshInterval` controls the *successful* re-sync cadence, not error retry, so it is a common but ineffective attempt to speed up recovery from a failed first sync
- [ ] **Change introduces an IRSA role and the manifests that consume it in one commit?** Then the first deploy will race: Flux applies the SecretStore before the CDK job creates the role, and the ExternalSecrets do not recover once the SecretStore does. Not a blocker, but call it out in the review with the rollout step — deploy the CDK stack first, or force-sync each new ExternalSecret after the deploy job goes green — and say plainly that a green pipeline will not reveal it. See **First deploy: Flux races the CDK stack** in the knowledge base
- [ ] ExternalSecret target name follows `{app}-{purpose}-sec` — purpose reflects actual content (e.g. `db`, `encryption-key`), not generic `config`
- [ ] SSM parameter keys follow `{APP}_{SECRET}_{STAGE_UPPER}` — no hardcoded stage suffix in the key (should use `${stage_upper_case}` substitution where applicable)
- [ ] **Change renames or removes an SSM parameter?** The old one is orphaned: the SecureString helper only ever calls `putParameter`, and it has no `onDelete` — wiring one has been tried twice and reverted. Not a blocker, but require the cleanup naming the old parameter in the MR description, and say plainly that nothing will fail if it is skipped. For a `SecureString` the leftover is a live credential. See **Configuration Lifecycle: Orphaned Parameters and Variables** in the knowledge base
- [ ] JSON-encoded params use `remoteRef.property` to extract specific keys
- [ ] Static values that don't rotate (OIDC issuer URLs, client IDs, internal service URLs) are in `postBuild.substitute` — **never in SSM, ESO, or CI/CD variables**; flag as 🔴 if found in SSM
- [ ] Apps with both ParameterStore and SecretsManager secrets use separate SecretStores (one per backend)
- [ ] DB credential ExternalSecrets (`{app}-db-ext-sec`, `{app}-migrator-db-ext-sec`) are present **only** for apps using username/password auth — flag as 🔴 if present for apps that support IAM (password-less) auth to RDS

---

### 7. Kustomize overlays

- [ ] Each overlay `namespace` matches `{app}-{stage}`
- [ ] Each overlay `commonLabels.environment` matches the stage short name
- [ ] Base `kustomization.yaml` lists all manifest files
- [ ] `disableNameSuffixHash: true` only present when genuinely required (name referenced externally)

---

### 8. Flux Kustomization CRDs

- [ ] One CRD per active stage in the correct directory (`development/`, `sandbox/`, `staging/`, `production/`)
- [ ] `dependsOn: [{name: infra-configs}]` present on every CRD
- [ ] `prune: true` set
- [ ] `interval: 10m` (or justified deviation)
- [ ] All postBuild variable names use underscores only — **no hyphens**
- [ ] Required standard variables present: `region`, `aws_account_id`, `stage`, `stage_upper_case`, `node_type`, `image_pull_policy`, `app_host`
- [ ] `path` points to the correct overlay: `./eks/apps/{app-name}/overlays/{app-name}-{stage}`
- [ ] `timeout` exceeds the slowest thing the Kustomization waits on — with `wait: true`, a 5m default times out *while a migration is still running* and reports it as a deploy failure

---

### 8a. Migrator Jobs and schema migrations

Skip if the app ships no migrator. Otherwise start by classifying it — the rules below invert
between the two kinds (see the knowledge base):

- [ ] **Classified**: DB migrator (owns a database) vs service configurator (calls another
      service's API). A `{app}-{other-service}-migrator` name usually means the latter.
- [ ] **DB migrator has `backoffLimit: 0`.** The default of 6 replays a migration against a
      database the previous attempt may have left mid-change, and buries the original error behind
      five more.
- [ ] **Service configurator keeps the default `backoffLimit`.** Its failure is transient — the
      dependency is not up yet — so retrying is the mechanism, not a hazard.
- [ ] **No `ttlSecondsAfterFinished`** on any Flux-managed Job: TTL deletes it, Flux recreates it
      from git, and the Job re-runs every interval forever.
- [ ] **Job name carries the image tag** if it must re-run per release (Job specs are effectively
      immutable), and `prune: true` handles removing the previous one.
- [ ] **App and migrator tags come from one `ImagePolicy`** when both images are built by the same
      pipeline. Two policies scan independently → two commits → the migrator moves minutes before
      the app, running new schema against old code.
- [ ] **No orphaned Flux automation**: every `ImageUpdateAutomation` with a `policySelector` matches
      a policy that still exists. One that matches nothing stays `READY=True` forever and reads as
      load-bearing.
- [ ] **No two automations apply the same `ImagePolicy`.** List the automations per namespace
      (several apps may share one, e.g. `platform-{stage}`). 🔴 when a namespace holds more than
      one automation and any of them has no `policySelector`: it applies every policy of the
      namespace, both automations push the same tag change, and GitLab rejects the slower push
      with `incorrect old value provided`, a false alert on every image of the other app. Every
      automation there needs a selector, and every policy the label of exactly one. No selector
      is fine only for the sole automation of a namespace. Check the automations that were there
      first, not only the one under review. See **One `ImageUpdateAutomation` per `ImagePolicy`:
      selectors in a shared namespace** in the knowledge base
- [ ] **`ImageUpdateAutomation` runs at `interval: 10m`**, not `1m`. 🟠 on `1m`: every run opens an
      SSH connection to gitlab.com, and the rare transient rejection becomes a daily false alert.
      New images are not delayed, because the controller reconciles on `ImagePolicy` changes;
      `ImageRepository` stays at `1m`. 🟡 when the "Keep at 10m, do not lower" comment above the
      interval is missing: without it the value gets lowered again. See **ImageUpdateAutomation
      runs at `interval: 10m`, not `1m`** in the knowledge base, which holds the comment text
- [ ] **The Deployment waits for the migrator** — init containers with
      `kubectl wait --for=create` then `--for=condition=complete`. One commit is not an ordering;
      Flux applies Job and Deployment together.
- [ ] **The wait's RBAC covers `get`, `list` **and** `watch`** on `jobs`, namespaced, bound to the
      app's own SA. `kubectl wait --for=condition=...` drives an informer and LISTs/WATCHes even when
      the condition is already met; `get` alone hangs the init container until timeout.
- [ ] **RBAC was verified against the *target* namespace**, not inferred from a green non-prod
      rollout — a `view`-to-`system:authenticated` ClusterRoleBinding in a lax cluster masks an
      under-scoped Role. Check with
      `kubectl auth can-i list jobs --as=system:serviceaccount:<ns>:<app>-sa -n <ns>`.
- [ ] **No shell script in any manifest under `postBuild`.** Flux substitution is
      envsubst-flavored and silently blanks `$var`. Plain argument lists, or `$$var` if a script is
      unavoidable.
- [ ] **Blocking is safe at this replica count**: at `replicas: 1` the default rolling update gives
      `maxUnavailable=0`, so a stalled migration stalls the rollout, not the service. Re-check if
      replicas or strategy differ.
- [ ] **Expand/contract respected**: the release does not both introduce a new shape and drop the
      old one. If it does, flag that there is **no rollback path** and require a pre-migration
      snapshot plus an abort-if-rows-remain assertion in the drop migration.
- [ ] **No grant of the migration-bookkeeping table** (`_sqlx_migrations` or equivalent) to the app
      role in order to satisfy a readiness check.

---

### 9. CDK infrastructure stack

- [ ] Per-stage stack named `{app}-infra-{stage}`, instantiated inside the stage loop
- [ ] Shared all-stack (if present) named `{app}-infra-all`, instantiated outside the stage loop
- [ ] `ExternalResourcesBlock` used (not manually looking up NLB, hosted zone, etc.)
- [ ] `ParameterBlock` used for every SSM parameter (not raw `ssm.StringParameter`)
- [ ] `saRole.addManagedPolicy(param.accessPolicy)` called for every `ParameterBlock`
- [ ] **Every new `ParameterBlock` has a matching GitLab CI/CD variable, per active stage, and it is not protected.** `ParameterBlock` throws at synth time when `process.env[parameterName]` is unset, and `cdk diff` synthesises the whole app — so a protected variable turns `check:cdk-diff` red on **every** feature branch touching `cdk/**`, not just this one. Check the MR's own pipeline before anything else; this failure mode is invisible in the diff. Verify with `glab api "projects/<id>/variables?per_page=100" | jq -r '.[] | select(.key|startswith("<APP>_")) | "\(.key) protected=\(.protected) masked=\(.masked)"'`. Flag as 🔴 when a parameter's variable is missing or protected. **Masking is not a finding** — it only redacts job logs and never affects synthesis; it is expected to be `true`, and `false` only for JSON-encoded compound values, which GitLab cannot mask. See **The CI/CD variables behind SSM parameters must be unprotected** in the knowledge base
- [ ] When the stack uses private `create*()` methods, resources shared between them (e.g. `iam.ManagedPolicy` from `ParameterBlock.accessPolicy`) are stored as class fields — not passed as return values or method parameters
- [ ] **CDK code and synth-time helpers call AWS through the SDK v3, not the aws CLI.** 🟠 on `spawnSync`/`execSync`/`child_process` running `aws …` where an SDK call would do: a CI image without the CLI makes such a check skip and protect nothing, and the spawn defeats the orphan sweep's environment recording. Read-only lookups run as the CDK lookup role via `fromTemporaryCredentials` — see the validator in **Persistent Storage Patterns** in the knowledge base
- [ ] IRSA role name follows `eks-{app}-sa-${stage}`
- [ ] Route53 record: prod uses apex subdomain, non-prod uses `{app}.{stage}.domain`
- [ ] `DatabaseBlock` used for RDS (not raw `rds.DatabaseInstance`)
- [ ] `SmtpCredentialsBlock` used for SES (not raw SES resources)
- [ ] **Per-stage stacks with Docker Lambda assets** (`lambda.DockerImageCode.fromImageAsset`, `new DockerImageAsset`) pass `STAGE: stage` (or `STAGE: this.stage`) as a `buildArgs` entry, AND the corresponding Dockerfile declares `ARG STAGE` and `LABEL stage=$STAGE`. Flag as 🔴 when the asset's containing stack is per-stage (`*-infra-stack.ts`, not `*-infra-stack-all.ts`) and either side is missing — without this, the parallel matrix races on the same ECR tag and the deploy fails with `tag invalid: tag is immutable`. Shared (`*-infra-stack-all.ts`) Docker Lambda assets are exempt. See **Docker Lambda Asset Hashing** in the knowledge base for full rationale.

---

### 9a. Custom-resource Lambda handlers

Applies whenever the change touches a `cdk.CustomResource` / `customresources.Provider` pair or the handler behind one (database initializers, Cognito Hosted UI customizers, and the like). These handlers sit outside `eslint bin lib` and are often ignored outright, so the linter will not catch anything here — read them.

- [ ] **Physical resource id is pinned at `Create`, not re-derived.** Expect `const physicalResourceId = event.PhysicalResourceId ?? \`...\``. Flag as 🔴 any handler that computes it unconditionally from `ResourceProperties` — returning a changed id from an `Update` tells CloudFormation the resource was replaced, and the cleanup `Delete` that follows carries the **old** properties and destroys the live resource. The stack still reports `UPDATE_COMPLETE`, so nothing catches it downstream
- [ ] A `Delete` branch guarded on `event.PhysicalResourceId !== derivedId` is **not** an acceptable substitute — 🔴 and explain why: the replayed old properties reproduce the recorded id, so the guard always sees a match
- [ ] Handler does **not** call `cfn-response` / post to `event.ResponseURL` when wrapped in `customresources.Provider` — the framework owns the response; two writers race and the loser's id is discarded
- [ ] Handler signature is `async handler(event)` with no `callback` parameter (the Node.js 24 runtime dropped the callback form)
- [ ] **Every property naming a target** (database, user, schema prefix, host, stage) is required, and a missing one throws with the property name. 🔴 on `??` defaults for these — a property that fails to bind then resolves to another application's resource and the deploy reports success. Credential-*source* properties (`databaseSecretName` and friends) may be optional, since a local run substitutes an inline config
- [ ] **`stage` is never defaulted.** 🔴 if it is, especially when the default equals the stage whose `Delete` branch is destructive (`if (['sand'].includes(stage))`)
- [ ] **Property names at the call site match exactly what the handler destructures.** Diff the `properties: { ... }` keys against the handler's destructuring — a purely mechanical check that catches the highest-impact bug in this category
- [ ] When a handler is shared between several `cdk.CustomResource` instances, each passes its own complete property set — no reliance on handler-side fallbacks to distinguish them
- [ ] For MySQL-on-RDS initializers: `CREATE USER` still carries `IDENTIFIED WITH AWSAuthenticationPlugin AS 'RDS'`. 🔴 if that clause can go missing — it silently downgrades a password-less IAM user to password auth
- [ ] Behavior is verified by exercising the handler (imports stubbed, asserted calls/SQL), not by reading it — a deleted declaration whose uses remain passes `node --check` and every repo check, then throws at runtime

Full rationale, verification commands and the two-deploy recipe for correcting an already-wrong recorded id are in **Custom-Resource Lambda Contract** in the knowledge base.

---

### 9b. Persistent storage and backups

Applies whenever the change adds or touches a PVC, a `volumeClaimTemplate`, a static `PersistentVolume`, a `*_volume_id` variable or a `{app}-backup-{stage}` stack. A broken selection is invisible: AWS Backup reports it as successful with zero jobs.

- [ ] **Backup-relevant data is on a static PV.** 🔴 when data that must survive a loss (a registry, a database file, user uploads, dashboards kept only on the volume) sits on a dynamic PVC — it can be snapshotted but not restored through Flux. Data that needs no backup may stay dynamic; then the backup stack says in a comment why that volume is not selected (🟠 if the comment is missing). Monitoring volumes may go either way — see the criterion in the knowledge base
- [ ] **Static volumes are selected by ARN**, via `staticVolumeBackupResources(this, this.stage, '{app}')` or `findReferencedVolumeId()`. 🔴 on a `BackupResource.fromTag(...)` that is meant to cover a static volume — the EBS CSI driver's `kubernetes.io/created-for/pvc/namespace` tag is missing on volumes restored by hand, and a hand-set `backup-plan` tag is equally lost on restore. Also 🔴 when a tag selection names a namespace the workload does not run in
- [ ] **Every new `*_volume_id` belongs to an app whose backup stack reads it** — the helper picks it up from `{app}.yaml` / `{app}-{stage}.yaml`; a volume id in a differently named Flux file is silently not selected
- [ ] **A static PV comes with a restore and a resize procedure**, as a comment next to its storage request, with the app's real names. 🟠 when missing. 🔴 when the restore procedure changes the `*_volume_id` but does **not** redeploy the backup stack — the selection keeps the old volume's ARN until the stack is synthesized again. 🔴 when the resize procedure edits the PVC's storage request (refused for `storageClassName: ""`) or raises `*_volume_size` (immutable `volumeClaimTemplates`) instead of `aws ec2 modify-volume` plus an online `resize2fs`
- [ ] **Silent failures stay detectable:** a new backup vault is covered by the `AwsBackupVaultWithoutRecentBackup` alert (automatic where YACE exports `aws_backup_info` for every vault), and the entry point still runs `validateReferencedVolumes()` after `app.synth()`, failing the process on error. 🔴 if the change makes the check skip silently for anything but a missing account (e.g. on missing credentials or a missing CLI). A vault expected to stay empty is flagged 🟡 with the reason it will fire
Rationale, the selection snippet, the restore and resize procedures and both checks are in **Persistent Storage Patterns** in the knowledge base.

---

### 9c. Uptime monitoring

Applies whenever the change adds, renames or removes a public host (a Route53 record, an Ingress host), or touches an `UptimeCheckMonitorBlock` or the uptime-monitor provider. A missing monitor is invisible: nothing fails, and the first sign is an outage nobody was told about.

- [ ] **Every new public host has a monitor**, registered by the stack that owns its Route53 record, in `createUptimeCheckMonitors()`. 🔴 when a new public host has none and no comment explains why. An alias domain of the same app needs its own
- [ ] **The monitor is a thin `UptimeCheckMonitorBlock` on the account's shared provider.** 🔴 on a newly added copy of the construct that brings its own Lambda, provider or API key policy — that is the pattern being retired, and every copy is one more place each handler fix has to be ported to. An existing copy is 🟡, with a pointer to the migration recipe
- [ ] **Monitor name is the host's FQDN**, and no other stack registers the same name. 🔴 on a duplicate: the handler matches by name, so deleting either stack removes the monitor of the other
- [ ] **Construct id is keyed on the host** (`uptime-check-monitor-${host}`). 🟠 on a fixed id — a later host change would leave the old monitor alerting in Kuvasz
- [ ] **The URL proves health**: the app's readiness path or an equivalent endpoint, not `/` of an app whose `/` redirects or always answers. Where the status code proves nothing, `expectedStatusCodes` plus `expectedKeyword`. 🟠 when unclear, and ask
- [ ] **No `sand` monitor.** 🔴 on any monitor registered for `sand`, directly or through a `stages` list containing `Stage.sand` — sand alerts are noise that gets the team channel muted, and with it the alerts of every other stage. Settled, not a per-app judgment
- [ ] **The other stages are gated deliberately**, in code, with a comment saying when and how DNS, certificate and health path were verified. 🟠 on a gap without a comment
- [ ] **The monitor names the owning team's integration**, and that integration already exists in the Kuvasz configuration. 🔴 on `integrations: []` for a monitor someone is expected to act on — its alerts go to the Kuvasz owner's catch-all channel instead of the team's
- [ ] **A widened stage list comes with a fresh verification date** in the comment above it. 🟡 when stages were added under an old date
- [ ] **No overridden defaults without a reason**: `failureCountThreshold` below 3 alerts on every pod restart, `sslExpiryThreshold` at 30 days fires on every cert-manager renewal. 🟠 either way
- [ ] **A change to the shared handler keeps it non-blocking**: network errors, timeouts and 5xx on Create/Update, and any failure on Delete, are logged and succeed; only a 4xx or a missing property fails; two requests at the request timeout fit the Lambda timeout. 🔴 otherwise — a Kuvasz outage would then roll back app deploys account-wide
- [ ] **A migration from a per-repository copy retains the old resource first**, in a deploy of its own, verified live in the target environment before the swap. 🔴 when both happen in one MR or one promotion: the old handler deletes the monitor the new resource has just adopted, with a green deploy
- [ ] **A promotion that changes monitor properties in production is deployed while Kuvasz is up**, as long as any repository still carries a handler copy without the non-blocking behavior: every production stack with a changed monitor calls Kuvasz during its deploy, and a failure rolls the whole stack update back. 🟠 when the MR does not say so
- [ ] **The MR says how the monitor was verified after deploy** (Kuvasz itself, or no `NOT registered` line in `/aws/lambda/uptime-check-monitor-provider`). 🟡 when missing — a green pipeline does not prove a monitor exists

Rationale, templates and the migration recipe are in **Uptime Monitoring** in the knowledge base.

---

### 10. CI/CD wiring

- [ ] Deploy job uses `.deploy` template
- [ ] `parallel.matrix.STAGE` lists only the active stages (no extra stages)
- [ ] `CDK_STACKS: {app}-infra-$STAGE` set correctly
- [ ] `needs` chain is correct (`deploy-cluster-infra-all` or `deploy-{app}-infra-all`)
- [ ] All new jobs added to `security-scanning:kics-iac-sast` needs with `optional: true`
- [ ] No deploy job missing from `kics-iac-sast` needs list
- [ ] **Change adds a CI/CD variable the CDK app does not read, or an SSM parameter no stack creates?** (consumed by a shell step, the runner or another repository; created by hand because the app cannot generate it; or belonging to a stack that is commented out.) It must go into `tools/known-external-cicd-variables.txt` or `tools/known-external-ssm-parameters.txt` with a one-line reason, or the scheduled orphan sweep reports it forever — and a permanently yellow check is one nobody reads. Flag as 🟠 if the entry is being used to silence a leftover rather than record a deliberate external: that wants deleting, and rotating if it is a credential
- [ ] **Change removes the last reader of a CI/CD variable?** Say so in the MR description; the variable outlives the code and nothing will flag it until the next sweep

---

## Report Format

Present findings grouped by section. Omit sections with no findings (all passes). End with a summary line.

```text
## EKS CDK Workload Review: {app-name}

### 2. Naming conventions
🔴 Service named `{app}-service` — must be `{app}-svc`
🟠 Pod label `app: {app}` — convention is `{app}-{role}` (e.g. `{app}-server`)
   See: [eks/apps/other-app/base/deployment.yaml](eks/apps/other-app/base/deployment.yaml)

### 5. ServiceAccount and IRSA
🔴 CDK trust policy uses namespace `default` — must be `{app}-{stage}`
   See: [cdk/lib/other-app-infra-stack.ts](cdk/lib/other-app-infra-stack.ts) lines 65–81

### 8. Flux Kustomization CRDs
🔴 Variable `app-host` contains a hyphen — rename to `app_host`
🟠 `interval` set to `5s` — only use short intervals when fast sync is explicitly required
   See: [eks/cluster/flux/production/apps/other-app.yaml](eks/cluster/flux/production/apps/other-app.yaml)

---
**Summary:** 3 violations (must fix), 2 should-fix. Approve after violations are resolved.
```

Include a `See:` reference link for every violation and warning where a matching example exists in the codebase. Omit the `See:` line only when no existing app demonstrates the correct pattern.

If there are zero findings: state that the contribution is compliant and ready to merge.
