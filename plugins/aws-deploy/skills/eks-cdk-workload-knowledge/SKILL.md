---
name: "eks-cdk-workload-knowledge"
description: >-
  Shared architectural knowledge base for EKS workload and CDK infrastructure
  applications. Covers naming conventions, manifest patterns, Flux CD configuration,
  External Secrets Operator (ESO) setup, AWS CDK stack structure, uptime monitoring,
  and CI/CD wiring.
  Not invoked directly.
user-invocable: false
---

# EKS CDK Workload Knowledge Base

This skill is a shared reference for the two-sided application model used in this platform:

- **EKS workload** — Kubernetes manifests (Deployment/StatefulSet, Service, Ingress, ServiceAccount, SecretStore, ExternalSecret) managed by Flux CD + Kustomize
- **CDK infrastructure** — AWS resources (IRSA role, SSM parameters, Route53 DNS record, uptime monitor, optional RDS and SES) provisioned via AWS CDK (TypeScript)

Both the scaffold and review skills load this file first.

---

## Two Kinds of Change: New App vs. New Component of an Existing App

Before scaffolding or reviewing, **classify the change**. There are two structurally different ways to add a workload, and they lead to opposite file layouts. Contributors usually assume "new app" by default — often incorrectly.

### Case A — A new, independent app/workload

A self-contained product or service with its own lifecycle (e.g. `opensearch`, a new backend, a new frontend). It gets its **own everything**:

- new `eks/apps/{app}/` folder (base + overlays)
- its own Flux Kustomization CRD(s) under `eks/cluster/flux/{env}/apps/{app}.yaml`
- its own namespace (`{app}-{stage}`), ServiceAccount, SecretStore, IRSA role
- its own CDK stack(s) under `cdk/lib/{app}-infra-stack*.ts` + registration in `cdk/bin/*.ts` + its own `.gitlab-ci.yml` deploy jobs

This is the path the rest of these skills describe by default.

### Case B — A new component (pod/container/sidecar) of an existing app

An additional workload that belongs to, is deployed with, and **releases with** an existing app (e.g. an MCP/auth proxy sidecar, a second server, a companion pod beside an existing app). It does **not** get its own app folder or stack — it is **folded into the existing (host) app**:

- its Deployment/Service/Ingress/ExternalSecret/ImageRepository/ImagePolicy are **appended as additional YAML documents to the host app's existing base files** (`deployment.yaml`, `service.yaml`, `ingress.yaml`, `externalsecret.yaml`, `flux/imagerepository.yaml`, `flux/imagepolicy.yaml`) — **no new folder, no subfolder**
- it **reuses the host app's namespace, ServiceAccount, and SecretStore** wherever the auth/permission scope allows — grant any extra SSM/Secrets params on the host app's **existing IRSA role** rather than minting a new SA/role
- it is deployed by the **host app's existing Flux Kustomization** — add the component's `postBuild.substitute` variables (image repo/tag, host) to it; **do not create a new Flux Kustomization CRD**
- it adds its own `ImageRepository` + `ImagePolicy` (each image needs them) but **no new `ImageUpdateAutomation`** — the host app's existing repo-wide (Setters) IUA updates the new image-tag marker. The `$imagepolicy` marker namespace is the **host app's** namespace (`{app}-{stage}`)
- **CDK: fold into the host app's stacks** — add the Route53 record to its `createAliasRecords()`, the ECR repo to its `createContainerRepositories()`, and any IRSA grants to its existing role. **No new CDK stack, no `cdk/bin` registration, no new CI deploy jobs**
- reuse existing shared IdP/OAuth clients, DB instances, buckets, etc. where semantically appropriate rather than provisioning parallel ones

### How to tell which case

Ask: **does this thing have an independent lifecycle, or does it live and release with an existing app?**

| Signal | Case A (new app) | Case B (component of existing app) |
| --- | --- | --- |
| Deployed / released independently? | Yes | No — ships with the host app |
| Own public identity / product | Yes | No — an implementation detail of the host app |
| Own namespace & IRSA role | Yes | Reuses the host app's |
| Own Flux Kustomization & CDK stack | Yes | Folded into the host app's |
| Examples | `opensearch`, a new backend | an MCP/auth proxy in front of an existing app; a second server pod beside an app |

### Behavior for the scaffold: assess → explain → ask → recommend

Contributors are usually **not aware** of this distinction and default to "new app." When a request could be either, the scaffold **must not silently pick one**. It must **(1) assess** the request and infer the likely case, **(2) explain** both outcomes concretely (what files each produces), **(3) ask** the user which path to take, and **(4) give a clear recommendation** with reasoning (independent lifecycle → A; ships-with-an-existing-app → B).

A wrongly-chosen Case A for what is really a Case B produces a parallel app folder, a redundant Flux Kustomization, a superfluous CDK stack + CI jobs, a second namespace/SA, and duplicated clients/secrets — all of which fight the host app and add operational surface for zero benefit.

---

## Technology Stack

| Component | Role |
| --- | --- |
| Flux CD | GitOps operator — reconciles manifests from Git |
| Kustomize | Base + overlay layering for per-environment config |
| AWS CDK (TypeScript) | Provisions IRSA roles, SSM parameters, Route53 records |
| External Secrets Operator (ESO) | Syncs AWS SSM / Secrets Manager → K8s Secrets |
| Stakater Reloader | Auto-restarts pods when ConfigMaps or Secrets change |
| cert-manager | Issues TLS certificates via Let's Encrypt |
| ingress-nginx | Ingress controller (class: `nginx-external`) |
| Kuvasz | Central uptime checker; probes every public host from outside the cluster and alerts the owning team (see **Uptime Monitoring**) |

---

## Stages

Projects use a subset of these four stages. Not all projects use all four — always confirm which are active.

| Stage | Short | Upper-case | Git branch | Hostname pattern |
| --- | --- | --- | --- | --- |
| Development | `dev` | `DEV` | `develop` | `{app}.dev.example.com` |
| Sandbox | `sand` | `SAND` | `sandbox` | `{app}.sand.example.com` |
| Staging | `stage` | `STAGE` | `staging` | `{app}.stage.example.com` |
| Production | `prod` | `PROD` | `main` | `{app}.example.com` |

---

## Repository Layout

```text
eks/apps/{app-name}/
├── base/
│   ├── kustomization.yaml
│   ├── deployment.yaml        # or statefulset.yaml
│   ├── service.yaml
│   ├── ingress.yaml
│   ├── serviceaccount.yaml
│   ├── secretstore.yaml
│   ├── externalsecret.yaml
│   └── flux/                  # optional: ImageRepository, ImagePolicy, ImageUpdateAutomation
└── overlays/
    ├── {app}-dev/
    ├── {app}-sand/
    ├── {app}-stage/
    └── {app}-prod/

eks/cluster/flux/
├── development/apps/{app}.yaml
├── sandbox/apps/{app}.yaml
├── staging/apps/{app}.yaml
└── production/apps/{app}.yaml

cdk/lib/
├── {app}-infra-stack.ts       # per-stage stack
└── {app}-infra-stack-all.ts   # optional: shared resources (RDS, SES)
```

---

## Naming Conventions

| Resource | Pattern | Example |
| --- | --- | --- |
| Deployment | `{app}-dpm` | `my-app-dpm` |
| StatefulSet | `{app}-sts` | `my-app-sts` |
| DaemonSet | `{app}-ds` | `my-app-ds` |
| Job / CronJob | `{app}-{purpose}-jb` | `my-app-migrator-jb` |
| Service | `{app}-svc` | `my-app-svc` |
| Ingress | `{app}-ing` | `my-app-ing` |
| ServiceAccount | `{app}-sa` | `my-app-sa` |
| Role | `{app}-{purpose}-rl` | `my-app-await-migrator-rl` |
| RoleBinding | `{app}-{purpose}-rb` | `my-app-await-migrator-rb` |
| StorageClass | `{app}-sc` | `my-app-sc` |
| ImageRepository (Flux) | `{image}-ir` | `my-app-ir`, `my-app-adapter-ir` |
| ImagePolicy (Flux) | `{image}-ip` | `my-app-ip`, `my-app-adapter-ip` |
| ImageUpdateAutomation (Flux) | `{app}-iua` | `my-app-iua` |
| SecretStore | `{app}-aws-parameter-secret-store` | `my-app-aws-parameter-secret-store` |
| ExternalSecret | `{app}-{purpose}-ext-sec` | `my-app-config-ext-sec` |
| K8s Secret (target) | `{app}-{purpose}-sec` | `my-app-config-sec` |
| TLS certificate secret (cert-manager) | `{host}-cert-sec` | `my-app.dev.example.com-cert-sec` |
| ConfigMap | `{app}-{purpose}-cm` | `my-app-config-cm` |
| Namespace | `{app}-{stage}` | `my-app-prod` |
| Pod label `app` | `{app}-{role}` | `my-app-server` |
| CDK stack (per-stage) | `{app}-infra-{stage}` | `my-app-infra-prod` |
| CDK stack (shared) | `{app}-infra-all` | `my-app-infra-all` |
| IRSA role | `eks-{app}-sa-{stage}` | `eks-my-app-sa-prod` |
| SSM parameter | `{APP}_{SECRET}_{STAGE_UPPER}` | `MY_APP_API_KEY_PROD` |

**Jobs that must re-run per release additionally carry the image tag** —
`my-app-migrator-jb-${my_app_migrator_tag}` — and that suffix is load-bearing, not decoration. A
Job's spec is effectively immutable, so a per-release name makes each release apply a *new* object
instead of trying to patch a completed one, and `prune: true` removes the previous release's Job on
the way. Omit it on Jobs that run once for the lifetime of the stack, or on a schedule.

**`ImageRepository` and `ImagePolicy` are named after the image, not the app**, because one app can
track several (`my-app-ir` and `my-app-adapter-ir` side by side). `ImageUpdateAutomation` is named
after the app that owns the substitution markers it updates.

---

## Manifest Rules

### Required on every Deployment and StatefulSet

```yaml
annotations:
  reloader.stakater.com/auto: "true"
```

### Container security context and non-root users

When `runAsNonRoot: true` is set in the securityContext, the Dockerfile **must** use a numeric UID in the final `USER` instruction. Kubernetes cannot verify a named user is non-root at admission time and will reject the pod:

```dockerfile
# ✅ Correct — Kubernetes can verify at admission time
USER 1001

# ❌ Wrong — pod rejected: "cannot verify user is non-root (username appuser)"
USER appuser
```

The named user and group can still be created via `adduser`/`addgroup` in an earlier `RUN` layer (so filesystem ownership works); only the final `USER` directive must be numeric.

### Node affinity (spot instances)

```yaml
affinity:
  nodeAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      nodeSelectorTerms:
        - matchExpressions:
            - key: lifecycle
              operator: In
              values:
                - ${node_type}
```

### Ingress

- `ingressClassName: nginx-external`
- Annotation: `cert-manager.io/cluster-issuer: letsencrypt-issuer`
- TLS secret name: `${app_host}-cert-sec` — keyed off the **host**, not app/purpose. With multiple hosts on one Ingress, each `spec.tls[]` entry uses `${that_host}-cert-sec`. These are provisioned by cert-manager (distinct from ESO-synced `{app}-{purpose}-sec` secrets).
- **Caution:** renaming an existing `secretName` makes cert-manager request a *new* certificate (the old secret is orphaned; brief TLS gap on that host). At scale this counts against the Let's Encrypt **50-certs/week per registered domain** limit — stage such renames in batches across weeks; it is not a free refactor.

### Health probes

- Liveness and readiness use **separate** endpoints
- Liveness: `initialDelaySeconds: 120` minimum for slow-starting apps
- Standard timing: `periodSeconds: 15`, `failureThreshold: 3`, `timeoutSeconds: 10`

### ServiceAccount IRSA annotation

```yaml
eks.amazonaws.com/role-arn: arn:aws:iam::${aws_account_id}:role/eks-{app}-sa-${stage}
```

---

## External Secrets Operator (ESO)

- **SecretStore** authenticates to AWS via `jwt.serviceAccountRef` (IRSA) — one per app
- **ParameterStore**: use for simple string or JSON-encoded config values (API keys, encryption keys)
- **SecretsManager**: use for RDS credentials or secrets requiring rotation
- `refreshInterval: 1h` on all ExternalSecrets — it governs the *successful* re-sync cadence only, so do not shorten it to speed up recovery from a failed sync (see **First deploy: Flux races the CDK stack** below)
- For JSON-encoded SSM params, use `remoteRef.property` to extract a specific key
- When an app needs both backends, create **two SecretStores** (one per backend type) rather than mixing them in a single ExternalSecret

### Rule: inspecting a secret store must never print values

Auditing this platform's configuration — which SSM parameters exist, which CI/CD variables are still used, why an ExternalSecret will not sync — needs **names**, never values. Project to keys **at the source**, inside the command itself; filtering afterwards is too late, because the values have already reached the terminal.

| Store | Safe (names/metadata) | Prints secrets |
| --- | --- | --- |
| GitLab CI/CD variables | `glab variable list` — keys only, but it pages at 20 and gives no sign it truncated, so use the API form with an explicit `per_page` **and** a key projection | `glab api ".../variables"` — every value, in full |
| SSM ParameterStore | `aws ssm describe-parameters` | `get-parameter` / `get-parameters --with-decryption` |
| SecretsManager | `aws secretsmanager list-secrets` | `get-secret-value` |
| Synced K8s secret | `kubectl get secret -o name`, `kubectl describe externalsecret` | `kubectl get secret -o yaml` |
| CloudFormation | `list-stack-resources` | `get-template` — a SecureString written by a custom resource sits in the template in plaintext |

That last row is the platform-specific trap: because CloudFormation cannot create a `SecureString`, these stacks write them through an `AwsCustomResource`, which puts the value in the template **and** in the custom-resource Lambda's event log. So `get-template` on an infrastructure stack is a credential dump, not a debugging aid.

**Why this is a rule and not a preference:** a single `glab api "projects/<id>/variables?per_page=100"`, run to test a pagination theory, once dumped all 73 of a project's variables in plaintext into a session transcript and forced a mass rotation. The orphan-detection tooling being debugged at the time was explicitly built never to read a value — the leak came from an ad-hoc command beside it. Ask what a command's output *contains*, not what you intend to read from it; audit questions are almost always answerable from counts or key names alone.

### Rule: never use SSM/ESO (or CI/CD variables) for static configuration

**Static values** — those known at deploy time and stable across pod restarts — must be injected via Flux `postBuild.substitute`, **not** via SSM parameters, ESO ExternalSecrets, or GitLab CI/CD variables pushed into manifests.

Examples of static values: OIDC issuer URLs, Cognito client IDs, feature flag names, internal service URLs.

An SSM + ESO route for a static value adds a SecureString parameter, an IAM read policy, an ExternalSecret, and a K8s Secret for zero benefit. It also creates a CDK → Kubernetes coupling that makes the stack harder to reason about.

```yaml
# ✅ Correct for static config
postBuild:
  substitute:
    oidc_issuer_url: https://cognito-idp.eu-central-1.amazonaws.com/eu-central-1_AbCdEf
    oidc_allowed_audiences: myclientid123

# ❌ Wrong — don't put non-secret static values in SSM + ESO
```

Reserve SSM SecureString + ESO for values that are **secret** (passwords, keys, tokens) or that must **rotate independently** of a manifest deployment.

### Database authentication: IAM vs username/password

Apps that connect to RDS can use one of two auth modes. **Confirm which the app supports before deciding whether DB credentials need to exist at all.**

| Mode | How it works | ESO ExternalSecret needed? |
| --- | --- | --- |
| **IAM (password-less)** | IRSA role has `rds-db:connect` permission; app generates a short-lived auth token at runtime | ❌ No DB credentials secret |
| **Username/password** | Static credentials stored in Secrets Manager, synced via ESO | ✅ Yes — `{app}-db-ext-sec` → `{app}-db-sec` (and `{app}-migrator-db-ext-sec` → `{app}-migrator-db-sec` for the migrator) |

A platform usually runs both: for example, `app-a` connects with **IAM auth** and has no DB
credentials secret, while `app-b` uses **username/password** and gets both ExternalSecrets.

Do not scaffold DB credential ExternalSecrets for apps that support IAM auth.

### ExternalSecret purpose naming

The `{purpose}` segment in `{app}-{purpose}-ext-sec` / `{app}-{purpose}-sec` must reflect the actual content of the secret — not a generic catch-all like `config`. If a secret only holds the database credentials, name it `db`; if it only holds an encryption key, name it `encryption-key`. Multiple focused ExternalSecrets per app are preferred over one broad `config` secret.

### First deploy: Flux races the CDK stack, and ESO does not recover on its own

A commit that introduces an IRSA role *and* the manifests that use it has a race built into it, because **Flux and the deploy pipeline are independent**. Flux polls git on its own interval and applies the ServiceAccount, SecretStore and ExternalSecrets as soon as it sees the commit; the IAM role only exists once the `deploy-{app}-infra: [{stage}]` job reaches its `AWS::IAM::Role` resource. Flux usually wins.

Measured on a real prod merge (licgen, 2026-08-07), the whole sequence:

| Time | Event |
| --- | --- |
| 13:22:11 | Flux applies the commit: SA, SecretStore, both ExternalSecrets, renamed Deployment. Old Deployment pruned |
| 13:22–13:30 | SecretStore: `AssumeRoleWithWebIdentity` → **403 AccessDenied**, 9 times. The role it names does not exist yet |
| 13:26:33 | CloudFormation creates the role — **4 minutes after Flux needed it** |
| 13:30:41 | SecretStore revalidates on its own → `store validated`, Ready |
| 13:30:41–13:33:40 | ExternalSecrets: **nothing**. No retry, no Secret, no events |
| 13:33:40 | `force-sync` annotation → both `SecretSynced` in ~2 s |
| 13:34:21 | Pod leaves `CreateContainerConfigError`, endpoint returns 200 |

Total outage on a live prod host: ~12 minutes.

**The SecretStore self-heals; the ExternalSecrets do not follow it.** This is the part that surprises people. Once the role appeared, the store revalidated unprompted — but the ExternalSecrets sat idle for at least three minutes with a healthy store, a live role and the parameters present. Everything needed for success was in place and nothing retried. The observed floor is three minutes; the ceiling was not measured, because the force-sync ended it.

**Do not try to fix this by lowering `refreshInterval`.** It is the obvious lever and it is the wrong one. Per the [ESO API reference](https://external-secrets.io/latest/api/externalsecret/), `refreshInterval` governs when a *successful* sync is repeated — "the controller will update the `Kind=Secret` at the specified interval or when the `ExternalSecret` specification changes." Error retry is not documented as being tied to it. So a shorter interval buys nothing for this failure, while permanently multiplying provider API calls for every app and every secret, and splitting the platform-wide `refreshInterval: 1h` convention for a first-deploy-only problem.

**Flux's own `retryInterval` does not rescue it either.** With `wait: true` the Kustomization does keep failing and retrying every minute — that is why the deploy is visibly red — but re-applying an unchanged ExternalSecret is a server-side no-op. No generation bump, no ESO reconcile. Flux retried for twelve minutes and changed nothing.

What actually works, in order of preference:

1. **Order the two.** Land the CDK change so it deploys *before* the manifests reach Flux — a separate earlier MR, or suspend the app's Kustomization (`flux suspend kustomization apps-{app}-{stage}`) across the merge and resume it once the deploy job is green.
2. **Force-sync as a deliberate first-deploy step.** After the deploy job goes green, for every brand-new ExternalSecret:

   ```sh
   kubectl -n {app}-{stage} annotate externalsecret {name} force-sync=$(date +%s) --overwrite
   ```

   Non-destructive, and Flux stripping the annotation later has no effect — the Secret persists.

Either way, **watch the endpoint, not the pipeline**. Both the CDK job and the CDK diff were green throughout the outage above; the only honest signal was an HTTP probe against the public host.

### The CI/CD variables behind SSM parameters must be unprotected

`ParameterBlock` reads its value from `process.env[parameterName]` and **throws at synth time** when the variable is absent. `cdk diff` and `cdk deploy` both synthesise the *entire* app, not just the stacks named in `--exclusively`. So a single missing variable fails every job that runs CDK — including the `check:cdk-diff` job that runs on **feature branches**.

That makes one GitLab variable flag load-bearing, and the other a free choice:

| Flag | Must be | Why |
| --- | --- | --- |
| **Protected** | `false` | A protected variable is exposed only to protected branches. Feature branches then synthesise without it and `check:cdk-diff` fails with `no environment variable matching parameter name '<NAME>' found` — on **every** branch touching `cdk/**`, not just the one that introduced the variable. |
| **Masked** | `true` where GitLab allows it | Masking only redacts the value in job logs; it does not affect which branches receive it, so it never causes the failure above. Keep it on — it is free defense against an accidental `echo`. GitLab refuses masking for values that are multi-line or contain characters outside `[a-zA-Z0-9_+=/@:.~-]`, which rules out every JSON-encoded compound credential; those stay unmasked because there is no alternative, not by preference. |

Do not reach for unmasking when a synth fails — the flag doing the damage is always **protected**. Unprotecting does not widen who can read the secret (the value only ever reaches a job that already holds the AWS deploy credentials, and lands in SSM as a `SecureString` either way); it widens which *branches* can synthesise the app, which is the point.

One consequence worth knowing: `ParameterBlock` builds the SecureString through an `AwsCustomResource`, so the plaintext value appears in the synthesised CloudFormation template — which the deploy jobs upload as a 5-day artifact. That is true of every parameter in the platform, not a property of any one app.

**A new SSM parameter is therefore a two-part change**: the CDK code *and* a GitLab CI/CD variable of the same name, created unprotected (and masked unless the value is JSON), for every active stage. Verify with:

```sh
glab api "projects/<id>/variables?per_page=100" \
  | jq -r '.[] | select(.key|startswith("<APP>_")) | "\(.key) protected=\(.protected) masked=\(.masked)"'
```

---

## Configuration Lifecycle: Orphaned Parameters and Variables

Removing or renaming a construct that creates an SSM parameter removes the CloudFormation resource and leaves the parameter behind, holding a stale value — for a `SecureString`, a live credential. The same applies to the GitLab CI/CD variable that fed it. Renames therefore accumulate silently: nothing fails, nothing is reported, and the leftovers are indistinguishable from live configuration a year later.

### Why this is detected, not automated away

Wiring `onDelete` into the SecureString helper looks like the fix and is not. Two attempts were reverted:

- The custom resource returned a different `physicalResourceId` from `onCreate` than from `onUpdate`. CloudFormation follows a physical-id change with a **Delete against the old id**, so the first update after creation would delete the parameter the same deployment had just written. Harmless for years while nothing was wired to `onDelete`; fatal the moment something was.
- Making the id stable is **necessary but not sufficient**. `AwsCustomResource` answers with a Lambda-generated id when an invocation fails, and CloudFormation records it; the next *successful* invocation returns the deterministic id, which reads as a change and triggers a Delete. SSM `Rate exceeded` throttling makes such failures routine, so any resource that has ever failed is one success away from a spurious Delete.
- `AwsCustomResourcePolicy.fromSdkCalls` does **not** grant `ssm:DeleteParameter`. That missing permission is the only reason no parameter was lost in either attempt — which makes granting it the obvious-looking and most dangerous fix.

Detection carries none of that risk, so it is the end state until SecureStrings leave CloudFormation entirely.

### The two sweeps

Both live in `tools/` of the infrastructure repository. Every repo using this SecureString helper inherits the defect, so a repo without them wants them ported rather than the problem rediscovered. They answer the same question through completely different oracles — and, because of that, one interrogates the deployed account while the other interrogates the source in front of it:

| Sweep | Oracle | Why not the other way |
| --- | --- | --- |
| `find-orphaned-ssm-parameters.py` | Ownership. The helper derives its construct id from the SHA-256 of the parameter name, and CloudFormation keeps that digest verbatim in the logical id, so hashing each live name and looking it up across every stack says who owns it. Natively managed `AWS::SSM::Parameter` resources match by name | — |
| `find-orphaned-cicd-variables.py` + `record-cdk-env-reads.js` | Consumption. CI/CD variables have no creator to interrogate, so a recording proxy stands in for the app during a real `cdk synth` and captures every name it reads from `process.env` | Grepping fails outright: `ParameterBlock` resolves `process.env[name]` with the name built at runtime (`{APP}_{SECRET}_${stage.toUpperCase()}`), so a textual scan reports **every** variable as unused |

A third oracle applies where a construct writes parameters under a path naming their owner — `cloudfront-authorization-at-edge` produces `/cf/region/<region>/stack/<stack>/…`. Resolve it only against a stack the sweep has **seen alive in that region**: the path is written by whoever created the parameter, so trusting it unconditionally lets a leftover from a deleted stack certify its own owner. Skip this entirely in a repo that does not use such a construct rather than carrying dead code.

Each sweep needs an allowlist file, and the entries fall into three kinds worth keeping distinct: parameters that exist **on purpose without a stack** (a certificate pair the CDK app cannot generate); variables consumed **outside** the CDK app (a shell step, the runner, or the sweep's own API token); and either kind belonging to a stack that **exists but is commented out** of the entry point — dormant, not dead, and deleting those turns re-enabling the stack into a credential-recreation exercise.

An allowlist is not a place to silence a leftover. Something nothing reads should be deleted — and for a `SecureString`, deletion does not undo the exposure, so it wants rotating rather than only removing.

### Rules that make the sweeps correct

- **Ownership is not consumption.** Both sweeps prove nothing *creates* a thing; neither proves nothing *reads* it. Run a consumption check across the repos before deleting anything — that check is what caught a developer script still fetching a parameter that looked entirely dead.
- **Spawning a child process must not count as a read.** Node builds a child's environment by walking `process.env` and reading each value, and those reads go through the recording proxy — so an app that shells out during synth (e.g. an older volume-id validator that calls the AWS CLI; the current template uses the SDK, see **Persistent Storage Patterns**) records every variable that merely *exists* in the environment. Locally that is noise; in CI it is fatal, because the runner has put every project CI/CD variable into the job's environment, so the sweep reports zero unread on every run whatever the app uses. Wrap `child_process` and hand each spawn the unproxied snapshot. Test it with a canary variable the app cannot possibly read: if it appears in the recording, the sweep is answering nothing.
- **The two sweeps answer to different things, so they do not belong on the same schedule by default.** The parameter sweep asks the AWS account and answers the same from any branch. The variable sweep records a synth of the **checked-out source**, so a stack the branch does not declare is never instantiated and its variables come back unread — a finding that says nothing about the variable and everything about the branch. Run it from the branch that is **authoritative** for what the app declares — which is not always the branch declaring the most. Two topologies, and they take opposite answers. Where branches form a promotion chain (a long-lived integration branch merging into the default one), the leading branch is authoritative for the superset: sweep there, because a run from the trailing branch invents findings for whatever is not yet merged. Where a branch is experimental alongside an authoritative default, sweep the **default** even though the experimental branch declares more — a variable only that branch reads genuinely is not required by the authoritative source, so an allowlist entry saying so states a fact about scope rather than papering over a false positive. Either way, be explicit about which branch the answer is about; that is the thing a reader cannot infer from the report.
- **Record every account the stage model distinguishes.** Where `getStages()` depends on the account — `[prod]` for production, `[stage, dev, sand]` otherwise — a single-account run never instantiates the other account's stacks and reports all of its variables as unread. Refuse to report at all if any recording failed. Where the stage model is account-independent, one run covers everything and this rule and the next both fall away; do not port machinery a single-account repo does not need.
- **Set every account-id variable the app compares against.** `Account.isProduction` compares `AWS_ACCOUNT_ID` against `PRODUCTION_AWS_ACCOUNT_ID`; with the latter unset the production run silently records the *construction* stacks and looks entirely successful.
- **Scan every region a stack can write to, by default.** A region reachable only by passing a flag is a silent blind spot — it closes when somebody remembers, not when it matters. Scanning a region with no stacks costs one empty listing.
- **Never judge group-level CI/CD variables.** They are inherited by every project in the group, so whether one repository reads a variable says nothing about whether it is needed.
- **Page explicitly.** `glab variable list` pages at 20 by default and gives no sign that it truncated — a project with 73 variables reported its first 20 as the whole set, and the sweep declared a clean bill of health while seeing a third of the data.
- **Read metadata only.** `describe-parameters`, never `get-parameter`; see **Rule: inspecting a secret store must never print values** above.

### Where the check runs, and where it must not

Scheduled jobs, `allow_failure: true`. Give each sweep its own job rather than one job running both: the parameter sweep runs on every deploying branch with that branch's account credentials, while the variable sweep runs on the leading branch alone, for the reason above. Separating them also right-sizes the images — the parameter sweep needs only Python and boto3, and only the variable sweep needs Node, the CDK and an `npm install`, which a combined job makes every branch pay for.

Both are deliberately **not** called from the CDK entry point beside a validator like `validateReferencedVolumes`, which is the obvious-looking home:

- That validator checks a property of *the change being deployed* — a missing volume id makes this deploy produce a broken PV — so failing synthesis is right. An orphan is residue from a change that shipped long ago, and failing an unrelated app's deploy over it blocks work nobody in that pipeline caused or can fix from there.
- It would report a rename as an orphan right up until the deploy completing that rename has run, i.e. block the very operation that resolves the finding.
- It is an account-wide scan that every parallel deploy job would repeat identically, and throttling under that load is exactly what poisoned the physical ids above.

A scheduled check is only read while its **baseline is zero**. Resolve or allowlist every finding; a permanently yellow job trains people to ignore it, which is worse than not having it.

---

## Migrator Jobs and Schema Migrations

An app that owns a database ships a migrator Job beside its Deployment. Getting this wrong produces
outages that look like application bugs, so the rules below are not stylistic.

### First: which kind of migrator is it?

Two very different jobs often share the name "migrator". Decide which one you have before applying
any rule here, because the correct settings are opposite.

| | **DB migrator** | **Service configurator** |
| --- | --- | --- |
| What it does | Applies schema/data migrations to *its own* database | Calls another service's API to configure it (often named `{app}-{service}-migrator`) |
| On failure | Leaves **partial state** behind | Leaves **nothing** — the calls are idempotent |
| Typical failure | A migration is genuinely wrong | Transient: the dependency is not up yet |
| `backoffLimit` | **`0`** — never retry | Leave the default — retry is how it converges |
| Image policy | Shares the app's tag; drive from the app's policy | Versioned independently; keep its own policy |

A naming tell: `{app}-{other-service}-migrator` usually configures *that other service*, not the
app's own database.

### One ImagePolicy per tag, not per image

If the app image and its migrator image are built by the same pipeline, they carry a byte-identical
tag. Giving them **separate** `ImagePolicy`/`ImageRepository` objects means two independent scan
cycles, so the automation writes **two commits** and Flux performs two reconciles — the migrator
moves minutes before the app.

That window runs the new schema against the old code (or the reverse), which is exactly how a
dropped table becomes a 500. Point both substitutions at the *app's* policy:

```yaml
my_app_tag:          1.2.3-abc12345-678-dev # {"$imagepolicy": "my-app-dev:my-app-ip:tag"}
my_app_migrator_tag: 1.2.3-abc12345-678-dev # {"$imagepolicy": "my-app-dev:my-app-ip:tag"}
```

Then **delete** the migrator's now-unreferenced `ImagePolicy`, `ImageRepository` **and any
`ImageUpdateAutomation` that selected them by label**. An automation whose `policySelector` matches
nothing still reports `READY=True` forever — inert config that reads as load-bearing to the next
person. An automation with *no* `policySelector` matches every policy in its namespace and is fine.

Trade-off worth stating in the MR: a partial publish (app pushed, migrator not) now surfaces as
`ImagePullBackOff` on the Job rather than a silent version skew. Louder, and it blocks.

### Order the app behind the migrator

One commit is not an ordering — Flux applies the Job and the Deployment together, so the rollout
still races the migration. Gate the Deployment with init containers:

```yaml
initContainers:
  - name: await-migrator-job
    image: alpine/kubectl:<matches cluster minor>
    command: [kubectl]
    args: [wait, --for=create, --timeout=5m, job/my-app-migrator-jb-${my_app_migrator_tag}]
  - name: await-migration
    image: alpine/kubectl:<matches cluster minor>
    command: [kubectl]
    args: [wait, --for=condition=complete, --timeout=15m, job/my-app-migrator-jb-${my_app_migrator_tag}]
```

Two steps because `--for=condition=complete` **errors on a missing object** rather than waiting for
it, and the Job may not exist yet when the pod is created.

This needs RBAC — reading a Job's status is an API call and pods have no API access by default.
Scope it to `jobs` only, namespaced, bound to the app's own ServiceAccount, with verbs
**`get`, `list` and `watch`**.

All three are required, and this is a trap: `kubectl wait --for=condition=...` drives an informer,
which LISTs and WATCHes even when the object *already* satisfies the condition. It does not
short-circuit on a get. With `get` alone the init container retries the list forever and hangs until
its timeout — while `--for=create`, which is a plain get, passes and makes the first step look fine.

**Verify RBAC against the target namespace, not a laxer one.** A non-production cluster often carries
a permissive binding such as `view` granted to `Group:system:authenticated`, which silently supplies
`list`/`watch` to every ServiceAccount and masks an under-scoped Role. A green rollout there is not
evidence. The honest check is:

```bash
kubectl auth can-i list jobs --as=system:serviceaccount:<ns>:<app>-sa -n <ns>
```

Blocking here is safe at `replicas: 1`: the default rolling update yields `maxSurge=1 /
maxUnavailable=0`, so the previous pod keeps serving and a stalled migration stalls the *rollout*
rather than the service. Verify that assumption if replica counts change.

### Never put a shell script in a Flux-substituted pod spec

Flux `postBuild` substitution is envsubst-flavored: it consumes `$var` and `${var}` alike. A
`sh -c` script in a manifest under `postBuild` has its shell variables silently replaced with empty
strings before the container ever runs. Prefer plain argument lists, so the only `${...}` in the
spec is the substitution you intended. If a script is unavoidable, escape every shell variable as
`$$var`.

### Never set `ttlSecondsAfterFinished` on a GitOps-managed Job

The TTL controller deletes the Job; Flux still declares it in git and recreates it on the next
reconcile; the migration runs again — every interval, forever. Per-release Job names plus
`prune: true` already clean up the previous release's Job, so there is nothing for TTL to solve.

### Give the Kustomization enough timeout

With `wait: true`, the Kustomization `timeout` must exceed a realistic migration. The common
5-minute default reports a **deploy failure while the migration is still running**, which invites
someone to intervene at the worst possible moment. 15m is a reasonable floor for stacks that run a
migrator.

### Expand/contract, or accept that you cannot roll back

Ordering shrinks the window; it does not remove it, because a rolling update means old and new pods
coexist by design. The durable rule is that **no release both introduces a new shape and drops the
old one**:

- Release N: add tables/columns, backfill, dual-write. Drop nothing.
- Release N+1: drop the legacy shape, once nothing running references it.

A release that adds, backfills and drops in one step has **no rollback path** — reverting the
Deployment leaves code querying tables the migrator already dropped. Recovery is restore-from-
snapshot. If such a release is unavoidable, snapshot the database before the migrator runs, and put
an assertion in the drop migration that aborts if the backfill left rows behind.

### Keep migration bookkeeping out of the app's reach

The migration-tracking table (e.g. `_sqlx_migrations`) is owned by the migrator role. Do not grant
the app `SELECT` on it to satisfy a readiness check — that erodes a privilege boundary to serve an
app concern. Gate on the Job via the API instead (above). The app and migrator are usually distinct
database users *and* distinct IRSA identities, so a pod cannot borrow the migrator's rights anyway:
a pod has exactly one ServiceAccount.

---

## Flux Kustomization Rules

- Every app Kustomization must have `dependsOn: [{name: infra-configs}]` — ensures ESO is ready before secrets are needed
- `interval: 10m` is the standard; use shorter intervals only when faster sync is explicitly required
- `prune: true` on all app Kustomizations
- `timeout` must exceed the slowest thing the Kustomization waits on — see the migrator section above

### postBuild variable name rule

Variable names must match `^[_[:alpha:]][_[:alpha:][:digit:]]*$` — **no hyphens**. Use underscores.

| ✅ Valid | ❌ Invalid |
| --- | --- |
| `my_app_host` | `my-app-host` |
| `stage_upper_case` | `stage-upper-case` |

### ImageRepository authenticates to ECR as `ecr-credentials-sa`

Every `ImageRepository` sets `provider: aws` and `serviceAccountName: ecr-credentials-sa`. That
ServiceAccount comes from the shared `eks/apps/all/base/flux/ecr-credentials.yaml` in the app's
namespace, and its IRSA role from `FluxServiceAccountRolesBlock`. image-reflector-controller
requests a token for it on every scan, through Flux's object-level workload identity
(`--feature-gates=ObjectLevelWorkloadIdentity=true` in the cluster's `flux-system`).

**The name is fixed, not a convention to vary.** From Flux 2.10 on, the default RBAC no
longer lets the controllers create ServiceAccount tokens ([fluxcd/flux2#6139](https://github.com/fluxcd/flux2/pull/6139)).
The clusters grant it back with the ClusterRole `image-reflector-controller-flux-system`, for
ServiceAccounts named `ecr-credentials-sa` only. An ImageRepository that names any other
ServiceAccount fails its ECR scan, and nothing reports it: CI stays green, the Kustomization
stays Ready, and the Flux alerts do not watch ImageRepositories. Image automation for that
image just stops.

### ImageUpdateAutomation runs at `interval: 10m`, not `1m`

Every run of an `ImageUpdateAutomation` opens a new SSH connection to gitlab.com to list the
remote branch, even when no image changed. At `interval: 1m` that is 1,440 connections a day per
automation and stage; eight automations in one cluster made about 11,500. A small share of them
fails transiently on the GitLab side with

```text
failed to checkout source: unable to list remote for 'ssh://git@gitlab.com/...': ssh: handshake failed: ssh: unable to authenticate, attempted methods [none publickey], no supported methods remain
```

and each failure raises a Flux error alert although the deploy key is valid and the next run
succeeds. The message reads like a revoked key; a revoked key fails **every** run, and the
`flux-system` `GitRepository`, which uses the same key, fails with it.

**The interval is not what deploys a new image quickly**, so `1m` buys nothing. A newer tag in
ECR reaches the cluster through four steps, none of which waits for the automation's interval:

1. The `ImageRepository` scans ECR at its own `interval: 1m` and finds the tag.
2. The `ImagePolicy` picks it as its latest image.
3. The automation runs at once: image-automation-controller watches `ImagePolicy` objects and
   reconciles when a latest image changes (`Watches(&reflectorv1.ImagePolicy{}, …,
   latestImageChangePredicate{})` in `imageupdateautomation_controller.go`; verified for v1.2.5
   and v1.3.0).
4. The `flux-system` `GitRepository` fetches the pushed commit at its `interval: 1m`, and the
   app's Kustomization applies it.

The automation's `interval` controls only the periodic run, which corrects a tag that a commit
changed by hand (a manual edit, a revert). `10m` bounds that correction and cuts the connections
and the false alerts to a tenth. Leave the `ImageRepository` and `flux-system` `GitRepository`
intervals at `1m`: those two do decide how fast an image deploys. Decided in two production
GitOps repositories.

**The comment travels with the value.** `1m` looks like the faster setting, so an uncommented `10m`
gets "fixed" back. Every `imageupdateautomation.yaml` carries this comment directly above the
interval, without an issue reference, so that it reads the same in every repository:

```yaml
  # Keep at 10m, do not lower. This interval is not involved in deploying a new image from ECR. That path is: the
  # ImageRepository scan (1m) finds the tag -> the ImagePolicy selects it -> this automation commits and pushes at
  # once, because the image-automation-controller reacts to ImagePolicy changes -> the flux-system GitRepository (1m)
  # fetches the commit and the app's Kustomization applies it. The interval only sets how often the automation also
  # runs unprompted. Those runs only cover the case where a commit to the branch changes a tag behind the controller's
  # back, for example a manual edit or a revert. Each of them opens an SSH connection to gitlab.com; at 1m, rare
  # transient failures raised daily alerts.
  interval: 10m
```

### One `ImageUpdateAutomation` per `ImagePolicy`: selectors in a shared namespace

An `ImageUpdateAutomation` without a `policySelector` applies **every** `ImagePolicy` of its
namespace. That is harmless while one app owns the namespace. As soon as a second app with its own
automation moves in (`app-a`, `app-b` and `app-c` all live in
`apps-{stage}`), the selector-less automation also applies the newcomer's policy. Every new
image of the newcomer then makes two automations write the identical tag change and push it. One
wins; GitLab rejects the other, two or three seconds later, with

```text
failed to update source: failed to push to remote: command error on refs/heads/<branch>: incorrect old value provided
```

and a Flux error alert goes out although the tag is deployed. The message says nothing about a
duplicate; it is GitLab's wording for "the branch head is no longer the commit your push was based
on". The alert names whichever automation lost, so it blames the two apps in turn, and it stays
away whenever one automation happens to finish before the other starts, which makes a
deterministic defect look like an occasional glitch.

**How to recognize it.** Put the alert times next to `git log` of the branch. Each alert sits
seconds after an automated commit, and across a few alerts the commit's `Automation name:` and the
alert's automation are the same two, swapping roles. In the commits, an automation named after one
app changes the other app's Flux Kustomization file.

**Rule: in a namespace with more than one automation, every automation has a `policySelector`,
and every policy carries the label of exactly one of them.**

```yaml
kind: ImagePolicy
metadata:
  name: my-app-ip
  labels:
    app: my-app
---
kind: ImageUpdateAutomation
metadata:
  name: my-app-iua
spec:
  # Never drop the selector: other apps' automations run in this namespace too, and an automation without a selector
  # applies every ImagePolicy of its namespace. It would then push the same tag update as the other app's automation,
  # and GitLab rejects the slower of the two pushes with "incorrect old value provided" -- a false Flux error alert
  # on every image of the other app.
  policySelector:
    matchLabels:
      app: my-app
```

When an app joins a namespace, check the automations **already there**: the one that was written
when the namespace had a single tenant is the one without a selector. An app with several
policies (app, init container, migrator) puts the same label on all of them.

**Do not treat the symptom.** Running image-automation-controller with `--concurrent=1` makes the
alert disappear, because the second automation then finds nothing left to change. The overlap
stays, and with it commits attributed to the wrong app. Excluding the message in the Alert's
`exclusionList` would also hide a push that fails on every run.

**The same question applies to everything that selects "all of a kind" in a namespace.** A
namespace that starts with one tenant collects resources written as if it had only one; they
turn wrong, without any change to themselves, on the day a second workload moves in. When adding
a workload to an existing namespace, review what is already there for namespace-wide selection:
automations without a `policySelector`, Alerts with `name: "*"` event sources, label selectors
on Services, NetworkPolicies and PodDisruptionBudgets that match only the labels both workloads
share.

Found in a production GitOps repository: all `incorrect old value
provided` alerts of November 2026 in its alert channel followed a commit by the other of
`app-a-iua` and `app-b-iua` by two to three seconds. `app-a-iua` had no selector
while sharing `apps-{stage}`, and `app-d-iua` had had none for much longer while
sharing `team-{stage}` with `app-e-iua`.

### Standard postBuild variables

Every Flux Kustomization must supply:

```yaml
postBuild:
  substitute:
    region: <aws-region>
    aws_account_id: "<account-id>"
    stage: <stage>
    stage_upper_case: <STAGE>
    node_type: spot
    image_pull_policy: IfNotPresent
    app_host: <hostname>
```

---

## CDK Conventions

### Stack types

| Type | Naming | When |
| --- | --- | --- |
| Per-stage | `{app}-infra-{stage}` | IRSA, SSM params, Route53 — always needed |
| Shared (all) | `{app}-infra-all` | RDS, SES — created once, outside stage loop |
| Backup | `{app}-backup-{stage}` | AWS Backup plans for S3, RDS and static EBS volumes (selected by ARN, see **Persistent Storage Patterns**) |

### IRSA trust policy

The `system:serviceaccount` subject must exactly match the namespace (`{app}-{stage}`) and ServiceAccount name (`{app}-sa`) in the Kubernetes manifests.

### Reusable constructs

| Construct | Purpose |
| --- | --- |
| `ParameterBlock` | SSM parameter + managed read policy; falls back to `process.env[name]` |
| `ExternalResourcesBlock` | Looks up shared infra (NLB, hosted zones, VPCs, OIDC, EKS cluster) |
| `DatabaseBlock` | RDS instance + Lambda initializer + SecretsManager secret |
| `SmtpCredentialsBlock` | SES ConfigurationSet + SMTP credentials stored in SSM |
| `FluxServiceAccountRolesBlock` | IRSA roles for Flux image automation and GPG signing |
| `UptimeCheckMonitorProviderBlock` | The one Kuvasz monitor provider of an account, in the account-wide stack; publishes its service token in SSM |
| `UptimeCheckMonitorBlock` | Uptime monitor for one public host — a thin `cdk.CustomResource` on that provider |

### Stack method organization

When a stack is split into private `create*()` methods, wire data between them via **class fields**, not method return values or parameters. This keeps the constructor readable as a table of contents:

```typescript
// ✅ Correct — constructor is a clean ToC; data flows through fields
class MyAppInfraStack extends cdk.Stack {
  private settingsAccessPolicy: iam.ManagedPolicy
  private credentialsAccessPolicy: iam.ManagedPolicy

  constructor(...) {
    this.createParameters()         // assigns the fields above
    this.createServiceAccountRole() // reads  the fields above
  }

  private createParameters(): void {
    this.settingsAccessPolicy = new ParameterBlock(this, 'settings', { ... }).accessPolicy
    this.credentialsAccessPolicy = new ParameterBlock(this, 'credentials', { ... }).accessPolicy
  }

  private createServiceAccountRole(): void {
    // ...
    role.addManagedPolicy(this.settingsAccessPolicy)
    role.addManagedPolicy(this.credentialsAccessPolicy)
  }
}

// ❌ Wrong — return values and parameters clutter the constructor
constructor(...) {
  const policies = this.createParameters()   // return value passed down
  this.createServiceAccountRole(policies)    // consumed as parameter
}
```

Name fields after what they represent (`settingsAccessPolicy`), not after the construct. `ParameterBlock.accessPolicy` returns an `iam.ManagedPolicy`.

**`createServiceAccountRoles()` is plural on purpose**: it holds the `FluxServiceAccountRolesBlock` *and* the app's own `sa-role`, with the policies the role attaches. Do not split the Flux block into its own method — the app role sitting next to it is the established shape, not an oversight, and every stack that has both follows it.

---

## CI/CD Rules

- CDK deploy jobs use `.deploy` template with `parallel.matrix.STAGE` set to the active stages only
- Stack naming: `CDK_STACKS: {app}-infra-$STAGE`
- Shared stack job: `needs: [deploy-cluster-infra-all]`
- Per-stage job with all-stack: `needs: [deploy-{app}-infra-all]`
- All new jobs must be added to `security-scanning:kics-iac-sast` needs with `optional: true`
- Artifacts: `cdk/cdk.out/*.template.json` + `cdk-outputs.json`, expire in 5 days

---

## Database Migrator Job Pattern

When an app needs schema migrations, run them as a Kubernetes `Job` (not an init container). The migrator gets its own ServiceAccount and IRSA role with access only to the migration DB credentials:

- ServiceAccount: `{app}-migrator-sa` with IRSA annotation
- ExternalSecret: `{app}-migrator-db-ext-sec` → `{app}-migrator-db-sec` (SecretsManager, migration user credentials)
- Job name includes the image tag — `{app}-migrator-jb-${my_app_migrator_tag}` — so a new Job is created on every deploy

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: {app}-migrator-jb-${my_app_migrator_tag}
spec:
  backoffLimit: 0   # never retry a schema migration — see "Which kind of migrator is it?"
  template:
    spec:
      serviceAccountName: {app}-migrator-sa
      containers:
        - name: {app}-migrator
          image: ${image_repository}:${my_app_migrator_tag}
          imagePullPolicy: ${image_pull_policy}
          securityContext:
            runAsNonRoot: true
            allowPrivilegeEscalation: false
          env:
            - name: DB_USERNAME
              valueFrom:
                secretKeyRef:
                  name: {app}-migrator-db-sec
                  key: username
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: {app}-migrator-db-sec
                  key: password
      restartPolicy: Never
```

The migrator IRSA role in CDK only attaches the migrator DB secret read policy — it does not get access to the app's encryption keys or other secrets.

---

## Persistent Storage Patterns

Decide between static and dynamic by whether the data needs a backup, because only a static PV can be restored through Flux.

- **Backup-relevant data lives on static PVs** — a manually created `PersistentVolume` with a specific `spec.csi.volumeHandle`, bound through `claimRef`, `storageClassName: ""` and `persistentVolumeReclaimPolicy: Retain`. A restore is then a change of one Flux variable (see **Restore** below).
- **Dynamic PVCs only for data that needs no backup** — a `volumeClaimTemplate` in a StatefulSet or a standalone PVC with a StorageClass, for ephemeral or cache-like data, indexes that can be rebuilt, or data whose source of truth is elsewhere (e.g. a Nexus data volume whose artifacts live in an S3 blob store and whose metadata lives in a managed PostgreSQL). A dynamically provisioned volume can be snapshotted, but not restored through Flux: the PVC would bind a fresh, empty volume. So it is no backup target, and the app's `{app}-backup-{stage}` stack says in a comment why its dynamic volumes are not selected. Dynamic volumes are created and recycled automatically and avoid the static-PV pitfalls below.

**Monitoring is a judgment call, and both answers are valid.** Prometheus, Grafana and Alertmanager state earns a static PV only while it holds something that cannot be recreated. Grafana dashboards are the usual reason, and they can instead be provisioned from code: ConfigMaps labeled `grafana_dashboard: "1"`, picked up by the Grafana dashboard sidecar. Once they are, the monitoring volumes hold only metric history and silences, which a deployment may decide it can lose, and they may stay dynamic and unbacked. A deployment that keeps dashboards or history worth restoring on the volumes puts monitoring on static PVs selected by ARN. What is not valid is a backup plan that looks as if it covers monitoring but selects nothing.

**Rule: never hardcode a volume ID.** Volume IDs are account-scoped. Base manifests shared across environments will carry the wrong ID for at least one environment. Always use a Flux postBuild variable named with the `_volume_id` suffix:

```yaml
# In the PersistentVolume manifest (base layer, shared across environments)
spec:
  csi:
    volumeHandle: ${grafana_volume_id}
```

```yaml
# In each environment's Flux Kustomization (per-environment values)
postBuild:
  substitute:
    grafana_volume_id: vol-0abc123...
```

**Critical pitfalls:**

| Pitfall | Explanation |
| --- | --- |
| `spec.csi.volumeHandle` is immutable | Changing the ID requires delete-and-recreate. Flux `force: true` triggers this automatically, but `kubernetes.io/pv-protection` blocks deletion while the PVC is bound — the reconciliation goroutine hangs indefinitely. Fix: remove the finalizer with `kubectl patch pv $pv -p '{"metadata":{"finalizers":null}}'`, then let Flux recreate. |
| PV creation succeeds with a nonexistent volume ID | Kubernetes does not call the cloud provider when creating a PV object. PVC binding is also in-cluster. The wrong ID is only discovered when a pod tries to mount the volume. If the pod was already running with the old volume attached, the failure is silent until the next reschedule. Flux reports `Ready: True` throughout. |
| The PVC of a static PV cannot be expanded | Kubernetes expands a PVC only through a StorageClass with `allowVolumeExpansion: true`; a PVC with `storageClassName: ""` has none, so editing its `spec.resources.requests.storage` is refused. Resize on the EBS side instead (see **Resize** below). |
| The declared size lags the real one | `volumeClaimTemplates` are immutable, so the Flux `*_volume_size` variable feeding them cannot be raised without deleting and re-creating the StatefulSet. After an EBS-side resize the PV and PVC keep declaring the old capacity while the pod gets the real one. Leave `*_volume_size` alone and say so in a comment next to it. |

**Validation:** `validateReferencedVolumes()` in `cdk/lib/static-volume-validator.ts` scans all `*.yaml` files under the cluster's Flux directory for `*_volume_id: vol-xxx` patterns (skipping commented-out lines) and checks each ID with EC2 `DescribeVolumes`, fails the synth with a clear error if one is wrong or missing, and then runs the backup check described under **Detecting silent backup failures** below. The ids go in as a `volume-id` **filter** (in chunks of 200, following `NextToken`), not as `VolumeIds`: a filter simply omits unknown ids, whereas `VolumeIds` fails the whole call on the first one and leaves you parsing `InvalidVolume.NotFound`. Any other AWS error fails with its real message.

Both checks call AWS through the **AWS SDK for JavaScript v3** (`@aws-sdk/client-ec2`, `@aws-sdk/client-backup`, `@aws-sdk/client-sts`), never by spawning the aws CLI from CDK code: a CI image without the CLI made the earlier CLI-based check skip with a warning for its whole life, and a spawned child also defeats the environment recording of the orphan sweep (see **Configuration Lifecycle** above). They run with the credentials of the CDK bootstrap lookup role (`cdk-hnb659fds-lookup-role-<account>-<region>`, ReadOnlyAccess), obtained with `fromTemporaryCredentials` from `@aws-sdk/credential-providers` and resolved eagerly once, since the provider is lazy and the fallback decision would otherwise be deferred to the first call. Every CDK deployer may already assume that role, so the CI user needs no extra grant. If it cannot be assumed, the checks warn and fall back to the default credential chain, but only after STS `GetCallerIdentity` (`@aws-sdk/client-sts`) confirms that those credentials belong to the account being checked: DescribeVolumes answers for the caller's own account, so credentials of another account would report every volume missing. That happens with `cdk synth --profile <p>`, which does not hand the profile to the app; select the account with `AWS_PROFILE` instead. **The only skip is a missing account (`AWS_ACCOUNT_ID` unset)**: missing credentials and every other AWS error fail the synth, because a check that skips silently protects nothing.

Run them **once per synth, after it**: define the stacks synchronously, then

```typescript
const assembly = app.synth()
if (!assembly.manifest.missing?.length) {
  validateReferencedVolumes(env.account, env.region).catch((error: unknown) => {
    console.error(error instanceof Error ? error.message : error)
    process.exit(1)
  })
}
```

When context lookups are missing (on every fresh checkout, CI included, where `cdk.context.json` is gitignored), the toolkit resolves them and executes the app a second time; the guard makes the checks run only in that complete execution. The client factories of `createVolumeCheckClients()` are injectable, so the checks are unit-tested with hand-written stubs of the `Ec2Api` / `BackupApi` interfaces (answer `DescribeVolumes` from a map of existing volumes, `ListRecoveryPointsByResource` from a map of recovery points) — no AWS mocking library needed; `skills/eks-cdk-workload-knowledge/templates/static-volume-validator.test.ts` (copy to `cdk/test/`) covers the lookup-role fallback, the filter and paging, real errors versus missing volumes, and the 48 h rule. The template is at `skills/eks-cdk-workload-knowledge/templates/static-volume-validator.ts`; its stage-scoped helpers expect `stage.ts` to export `getFluxEnvironmentDir(stage)` (e.g. `prod` → `production`).

### Backup selection: by ARN, never by tag

The `{app}-backup-{stage}` stack selects each static volume by the ARN built from its `*_volume_id`, read from the stage's Flux Kustomization at synth time (template: `skills/eks-cdk-workload-knowledge/templates/static-volume-backup.ts`):

```typescript
backupPlan.addSelection('Selection', {
  resources: [
    ...staticVolumeBackupResources(this, this.stage, '{app}'), // every *_volume_id in {app}.yaml
    // backup.BackupResource.fromTag(...) only for resources that are no static volume, e.g. an S3 bucket
  ],
  role: this.backupRole,
})
```

`staticVolumeBackupResources(stack, stage, app)` returns an ARN resource for every `*_volume_id` in the stage's `{app}.yaml` (or `{app}-{stage}.yaml`), so a new static volume is picked up without touching the stack; `findReferencedVolumeId(stage, variable)` returns a single one for stacks that need it by name. In a stage where the app has no static volume the helper returns nothing — skip `addSelection` there rather than add an empty one.

A tag selection does not work for static volumes. The EBS CSI driver's `kubernetes.io/created-for/pvc/namespace` tag exists only on volumes the driver provisions, so a volume restored from a snapshot by hand lacks it; its value also follows the namespace, which can drift from what the selection names (a plan selecting `monitoring` while kube-prometheus-stack runs in `kube-prometheus`). A hand-set tag such as `backup-plan` is just as fragile, because nobody re-applies it to a restored volume. And AWS Backup reports a plan whose selection matches nothing as **successful with zero jobs** — this is how a registry's data volume went without a single recovery point for over a year, unnoticed.

### Restore

Snapshots are taken by the CDK backup plan, outside Flux. To restore or replace a static volume:

1. Create a volume from the recovery point's snapshot in the PV's availability zone, and copy its id.
2. Set the `*_volume_id` variable in the environment's Flux Kustomization to it, commit and push. Leave `*_volume_size` alone (see the pitfalls above).
3. Flux force-recreates the PV, which blocks on `pv-protection` — remove the finalizer as described above and wait for the pod to come up.
4. **Redeploy the `{app}-backup-{stage}` stack.** Its selection holds the ARN of the old volume until it is synthesized again from the new `*_volume_id`; until then the new volume is not backed up. The stack's CI deploy job usually runs only on changes under `cdk/`, so re-run it by hand after a Flux-only change.
5. Delete the old volume once the new one is verified.

Write this procedure next to the storage request of each static PV (as a comment in the StatefulSet or `pv.yaml`), with the app's real volume, PV and stack names — that is where it is found under pressure.

### Resize

Grow a static volume on the EBS side, online and without a pod restart:

1. `aws ec2 modify-volume --volume-id <vol> --size <GiB>` (gp3 grows online), then wait until `aws ec2 describe-volumes-modifications --volume-ids <vol>` reports `optimizing` or `completed`.
2. Extend the ext4 filesystem online on the node running the pod (`kubectl get po <pod> -o wide`), e.g. via SSM Run Command (`AWS-RunShellScript`) on that node's instance. The NVMe device is the one whose serial is the volume id without the dash: `dev=$(lsblk -dno NAME,SERIAL | awk '$2 == "vol0abc123..." { print "/dev/" $1 }') && resize2fs "$dev"`.
3. Verify with `kubectl exec <pod> -- df -h <mount path>`.

The volume id stays the same, so neither Flux nor the backup selection changes. Resizing through the PVC does not work for a static PV, and the declared `*_volume_size` stays behind (see the pitfalls above).

### Detecting silent backup failures

Because an empty selection looks like success, a backup setup needs two independent checks:

- **Alert on a vault without a recent job.** YACE (`prometheus-yet-another-cloudwatch-exporter`, IRSA role with `cloudwatch:GetMetricData`/`ListMetrics` and `tag:GetResources`) exports `AWS/Backup` `NumberOfBackupJobsCompleted` per vault as the sum over the last 30 h with `nilToZero`, together with `aws_backup_info`, which lists every vault from the tagging API — including vaults that never ran a job. The PrometheusRule `AwsBackupVaultWithoutRecentBackup` (`aws_backup_info unless on (name) (aws_backup_number_of_backup_jobs_completed_sum > 0)`, `for: 30m`) routes through Alertmanager like every other alert, and `AwsBackupMetricsAbsent` (`absent(aws_backup_info)`, `for: 1h`) keeps a broken exporter from silencing it. 30 h covers a daily schedule whose completion window lets two jobs finish up to about 28 h apart.
- **Fail the synth for a static volume without a recent recovery point.** The second half of `validateReferencedVolumes()` requires every `*_volume_id` referenced by Flux to have a recovery point younger than 48 h (Backup `ListRecoveryPointsByResource`, SDK v3 as the lookup role, as above), unless the volume itself is younger, so a freshly restored volume gets a grace period for its first backup. It fails listing the offenders and the likely cause.

A vault deliberately left without jobs (a plan whose selection was removed pending a decision) fires the alert; silence it with a reason rather than weaken the rule, and delete the vault once the decision is made.

---

## Docker Lambda Asset Hashing

CDK's `DockerImageAsset` and `lambda.DockerImageCode.fromImageAsset` produce an ECR tag from the SHA-256 of the Docker build context. The tag is **content-addressed**: two stacks whose build contexts are byte-identical produce the same tag. ECR repos created by `cdk bootstrap` typically have **tag-immutability enabled** — once a tag is written, it cannot be overwritten.

### Parallel-matrix race condition

When a project deploys per-stage stacks via `parallel.matrix.STAGE`, **a Docker Lambda asset inside a per-stage stack** triggers a race:

1. All matrix slots (e.g. `sand`, `dev`, `stage`) synth the same asset hash (same Dockerfile + same content + same buildArgs).
2. Each slot's `cdk-assets` pre-check sees the tag missing in ECR.
3. All three jobs push concurrently. The first to finish wins.
4. The other slots' pushes are rejected by ECR:

```text
tag invalid: The image tag '<hash>' already exists in the
'cdk-hnb659fds-container-assets-...' repository and cannot be
overwritten because the tag is immutable.
```

The race is **dormant** as long as the asset hash is unchanged — `cdk-assets` skips the push entirely when the tag already exists. It surfaces whenever the Dockerfile or its inputs change (e.g. a Dockerfile-wide refactor), because all stages compete for the new hash at once.

### Remedy: per-stage `STAGE` buildArg

Pass `STAGE` as a Docker buildArg. CDK includes buildArgs in the asset hash, so each matrix slot produces a distinct tag.

```typescript
// per-stage CDK stack — pass STAGE alongside any other buildArgs
new lambda.DockerImageFunction(this, 'my-fn', {
  code: lambda.DockerImageCode.fromImageAsset(folder, {
    buildArgs: {
      STAGE: this.stage,
      // ... other buildArgs
    },
  }),
})
```

```dockerfile
# Lambda Dockerfile — declare and label, with a comment for future readers
# STAGE is included as a buildArg so each per-stage instance produces a
# distinct CDK asset hash. Without it, parallel matrix jobs race on the
# same ECR tag and lose to tag-immutability after the first stage wins.
ARG STAGE
LABEL stage=$STAGE
```

The `LABEL` is what makes the ARG useful at image-inspection time and prevents future readers from stripping it as dead code — always pair `ARG STAGE` with a meaningful use (label, env, or comment).

### When this does *not* apply

Docker Lambda assets that live in **shared (`*-infra-stack-all`) stacks** do not need this remedy — they are deployed by a single, non-matrix job, so no race is possible. Add `STAGE` only when the asset's containing stack is per-stage.

### Branching-model alternative

Projects that can adopt **one branch per stage** (e.g. `staging`, `main`) can gate matrix slots per branch via job-name regex rules in `.gitlab-ci.yml`, so only one slot runs per pipeline. This serializes pushes across pipelines and eliminates the race entirely without buildArg trickery. Example pattern:

```yaml
.deploy:
  rules:
    - if: '$CI_COMMIT_REF_NAME == "main" && $CI_JOB_NAME =~ /(-infra(-all|: \[prod\])|-prod)$/'
    - if: '$CI_COMMIT_REF_NAME == "staging" && $CI_JOB_NAME =~ /(-infra(-all|: \[stage\])|-stage)$/'
```

This is **not applicable** when a single non-prod branch must deploy to multiple stages (e.g. `construction` → `sand`/`dev`/`stage`) — use the buildArg remedy in that case.

---

## Custom-Resource Lambda Contract

Database initializers, Cognito Hosted UI customizers and similar "do a thing AWS has no CFN resource for" Lambdas run behind `customresources.Provider` and a `cdk.CustomResource`. The contract has sharp edges that have already caused one production outage and came within one property change of dropping databases.

### The handler returns; it must not answer CloudFormation itself

The provider framework relays the handler's return value (or thrown error) to CloudFormation. A handler that *also* posts to `event.ResponseURL` via `cfn-response` creates two writers for one response, and whichever CloudFormation reads first wins. The loser's `PhysicalResourceId` is silently discarded — so the id you believe you set may not be the recorded one, and you will not find out until something depends on it.

Also required: a plain `async handler(event)`. The Lambda **Node.js 24 runtime dropped the callback signature**, so `handler(event, context, callback)` no longer works. A `callback`-based handler that "waits until the response is sent" is a pre-Node-24 workaround; delete it rather than port it.

### Pin the physical resource id at Create; never re-derive it

```js
// Derive only when nothing is on record — that is, on Create. Echo it back otherwise.
const physicalResourceId = event.PhysicalResourceId
  ?? `${databaseHost}#${appDatabaseName}-initialization`
```

Returning a `PhysicalResourceId` from an `Update` that differs from the recorded one **is** how a provider tells CloudFormation "this resource was replaced". CloudFormation then cleans up the old one by sending a `Delete` for the superseded id — after the update has already succeeded.

Re-deriving the id from `ResourceProperties` on every invocation therefore turns any change to a property that feeds the id (a database rename, a new RDS endpoint, a corrected property name) into a replacement. So does *starting* to return a deterministic id when the record holds an older one.

### A replacement-cleanup Delete carries the OLD ResourceProperties

This is the part that makes the failure destructive, and it is verifiable: in the incident, the cleanup `Delete` arrived with the *pre-update* `UpdateIndicator`, not the value the `Update` had just been given.

Consequences:

- A `Delete` branch that resolves its target from `ResourceProperties` resolves to the **live** resource — the one the `Update` just finished provisioning. For a Hosted UI customizer that means clearing the branding two seconds after applying it. For a database initializer it means `DROP DATABASE` on what was just created.
- **Guarding the `Delete` branch on the id does not work.** Because the old properties are replayed, the handler re-derives exactly the recorded id and any `event.PhysicalResourceId !== derivedId` check sees a match and proceeds. This is a tempting fix; it is not a fix. Pin the id instead.

### The failure is invisible to CI

CloudFormation **tolerates a failed cleanup `Delete`**: the stack still reports `UPDATE_COMPLETE`, the deploy job goes green, and the only trace is `DELETE_FAILED` resource events. In the incident this hid the loss of Hosted UI branding across all four stages, including production, for three days.

So never conclude from a green pipeline that a custom resource did the right thing. Verify the **effect** in the target system:

```bash
# what CloudFormation recorded, and whether a cleanup delete fired
aws cloudformation describe-stack-events --stack-name <stack> \
  --query "StackEvents[?ResourceStatus=='DELETE_FAILED'].[Timestamp,LogicalResourceId,ResourceStatusReason]" --output text

# and the actual outcome — e.g. for a Hosted UI customizer
aws cognito-idp get-ui-customization --user-pool-id <pool> --client-id <client> \
  --query 'UICustomization.[ImageUrl,length(CSS)]'
```

A framework-level id mismatch surfaces as this, which is worth recognizing on sight:

```text
Error: DELETE: cannot change the physical resource ID from "<old>" to "<new>" during deletion
```

The inverse mistake is just as easy: **do not infer that a resource is absent from the fact that this handler never created it.** Concluding "the handler defaulted to the wrong database, therefore the right one was never provisioned" is a guess about the world drawn from one creator's logs — and it was wrong in the incident, where the database and its users turned out to already exist, provisioned outside CDK. Query the target system before asserting absence.

### Require every property; default nothing

A property that fails to bind must **fail**, not fall back:

```js
const missing = Object.entries({ databaseHost, appDatabaseName, appDatabaseUsername, stage })
  .filter(([, value]) => value === undefined || value === null || value === '')
  .map(([name]) => name)
if (missing.length > 0) {
  throw new Error(`Missing required resource properties: ${missing.join(', ')}`)
}
```

The incident: a custom resource passed `databaseName` / `databaseAppUserName` / `databaseMigratorUserName` where the shared handler read `appDatabaseName` / `appDatabaseUsername` / `appDatabaseMigratorName`. Nothing bound, the handler's `?? \`platform_${stage}\`` defaults filled the gap, and it re-initialized **another application's database** on every deploy for months — reporting success every time, because re-running an idempotent `createSchema` against the wrong database looks exactly like success.

Two specifics worth stating outright:

- **Never default `stage`.** It is usually the property that decides whether the `Delete` branch destroys or skips (`if (['sand'].includes(stage))`). Defaulting it to that same value hands a caller who forgot it the destructive configuration.
- **Sharing one handler between resources is fine; sharing it *with defaults* is not.** Reuse is what made the fallback resolve to a sibling application's database rather than a harmless no-op.

Local-invocation helper scripts (`invoke-locally.js`) are the reason these defaults usually exist. Make the script pass its arguments explicitly instead — a conditional "local vs deployed" branch inside the handler adds nothing to the deployed path, which is the only path that matters. Keep exactly one exception: the *credential-source* property (`databaseSecretName` and friends) may be absent, because a local run substitutes an inline config — that is an either/or, not a missing value.

### These handlers are usually outside the linter's reach

`eslint bin lib` does not cover a handler sitting in `lib/<app>/<fn>/docker/`, and such directories are typically ignored outright (`File ignored because of a matching ignore pattern`). So `no-undef` never runs on them, and `node --check` only parses. A **deleted variable declaration whose uses remain passes every check in the repo and fails at runtime.** That happened while simplifying a handler: a span-based edit removed a `const` whose two uses survived.

Verify handler behavior by importing it with the SDK and DB client stubbed, then asserting the calls it makes — not by reading it:

```js
// point the handler's imports at stubs, then assert the SQL/API calls it issues
const source = fs.readFileSync(handlerPath, 'utf8')
  .replace("'@aws-sdk/client-secrets-manager'", "'./stub-sdk.mjs'")
  .replace("'mysql2'", "'./stub-mysql.mjs'")
```

Worth asserting explicitly for MySQL on RDS: the app user is created with `IDENTIFIED WITH AWSAuthenticationPlugin AS 'RDS'`, which is what makes it **password-less** for IAM auth. Lose that clause and `CREATE USER` silently produces a conventional password-authenticated user — a downgrade no test notices unless it inspects the statement. PostgreSQL initializers have no equivalent single point of failure.

### Correcting an already-wrong recorded id

Once ids are pinned at `Create`, a bad recorded id cannot be corrected in place — the resource has to be retired and recreated. That takes **two deploys**, because CloudFormation deletes a removed resource using the `DeletionPolicy` from the *currently deployed* template:

1. Deploy `removalPolicy: cdk.RemovalPolicy.RETAIN` on the existing resource, alone. CloudFormation applies it as metadata and does not invoke the provider.
2. Then swap the construct id. The old logical resource is dropped from the stack **without the provider being called**; the new one `Create`s and mints a correct id.

Verify the gate between the two — `RETAIN` must be live before the swap:

```bash
aws cloudformation get-template --stack-name <stack> \
  --query 'TemplateBody.Resources.<LogicalId>.DeletionPolicy'   # must print "Retain"
```

Doing both steps in one merge is the trap: the delete still runs under the old `Delete` policy. And weigh the cost first — a merely cosmetic id is inert when the destructive path keys off `ResourceProperties` rather than the id.

**The gate is per environment, and a promotion collapses it.** In a two-branch model (`construction` → `main`, or any staging→prod promotion), two merges to the integration branch are two deploys *there* — but one promotion carries both commits into a **single** deploy on the target branch. Splitting A from B is only meaningful if the promotions are split too. This is not hypothetical: it happened while doing exactly the repair described above. Step A merged 88 minutes after the promotion that was assumed to have carried it, so the next promotion delivered A and B together and CloudFormation deleted the retired resource under the old policy — `DELETE_COMPLETE`, not `DELETE_SKIPPED`, with a real `Delete` reaching the provider. Only a stage guard on the destructive branch prevented a production database being dropped.

Two defenses follow. Verify the gate **in the environment you are about to deploy to**, not in the one you tested in:

```bash
aws cloudformation get-template --stack-name <stack> --profile <target-env> \
  --query 'TemplateBody.Resources.<LogicalId>.DeletionPolicy'   # must print "Retain"
```

And keep an independent guard on the destructive branch — an environment allow-list around the `DROP`, not just the id/policy machinery — so that one wrong assumption about ordering is not the only thing between a deploy and data loss.

---

## Uptime Monitoring

Every public host of a workload is probed from outside the cluster by the central Kuvasz instance, which alerts the owning team's channel. Probes and Alertmanager rules see the app from inside the cluster; only an external check notices a broken DNS record, certificate, NLB or ingress. It is also the honest signal the first-deploy race above calls for: every pipeline was green throughout that outage, and only an HTTP probe against the public host showed it.

### Where a monitor lives

A monitor is registered by the **CDK stack that owns the host's Route53 record**, in a `createUptimeCheckMonitors()` method next to `createAliasRecords()`. It is then created and removed together with the record it checks, and a renamed host moves its monitor along. A host of the account-wide stack (the cluster's Grafana, for instance) is monitored from that stack. Repositories outside the infrastructure repository that own public hosts themselves, such as API Gateway backends with their own DNS records, follow the same rule in their own stacks.

### One provider per account

| Piece | Lives in | Exists once per |
| --- | --- | --- |
| Kuvasz API key: SSM SecureString `UPTIME_CHECK_API_KEY` and its read policy (`ParameterBlock`) | Account-wide stack of the infrastructure repository | Account |
| Handler Lambda and `customresources.Provider` (`UptimeCheckMonitorProviderBlock`) | Same stack | Account |
| The provider's service token, SSM parameter `UPTIME_CHECK_MONITOR_SERVICE_TOKEN` | Same stack | Account |
| `UptimeCheckMonitorBlock`, a `cdk.CustomResource` on that service token | The stack owning the host | Monitored host |

Wired into the infrastructure repository's account-wide stack (`cluster-infra-stack-all.ts`), next to the API key it reads:

```typescript
constructor(...) {
  // ...
  this.createUptimeCheckApiKeyParameter()
  this.createUptimeCheckMonitorProvider()
  this.createUptimeCheckMonitor()
}

// Every account registers its monitors in the same Kuvasz instance, so every account reads the same
// key from the CI/CD variable UPTIME_CHECK_API_KEY_PROD.
createUptimeCheckApiKeyParameter(): void {
  this.uptimeCheckApiKeyParameterAccessPolicy = new ParameterBlock(this, 'uptime-check-api-key-parameter-block', {
    parameterName: 'UPTIME_CHECK_API_KEY',
    parameterValue: process.env['UPTIME_CHECK_API_KEY_PROD'],
    secureParameter: true,
    parameterAccessPolicyName: '<org>-uptime-check-api-key-parameter-read-only-access',
  }).accessPolicy
}

createUptimeCheckMonitorProvider(): void {
  this.uptimeCheckMonitorProvider = new UptimeCheckMonitorProviderBlock(this, 'uptime-check-monitor-provider', {
    kuvaszBaseUrl: 'https://<kuvasz-host>',
    apiKeyParameterName: 'UPTIME_CHECK_API_KEY',
    apiKeyParameterAccessPolicy: this.uptimeCheckApiKeyParameterAccessPolicy,
  })
}

// The stack's own host (the cluster's Grafana)
createUptimeCheckMonitor(): void {
  const host = Account.isProduction(this.account) ? 'monitoring.example.com' : 'monitoring.example.construction'
  new UptimeCheckMonitorBlock(this, `uptime-check-monitor-${host}`, {
    // Passed directly: this stack creates the SSM parameter, and CloudFormation resolves an SSM
    // parameter reference before creating any resource, so the lookup would fail on the first deploy.
    serviceToken: this.uptimeCheckMonitorProvider.serviceToken,
    monitorName: host,
    monitorUrl: `https://${host}/api/health`,
  })
}
```

Only this stack needs the API key's access policy now. Per-stage stacks no longer receive it as a prop; they register monitors through the SSM lookup, which resolves because their CI jobs `need` this stack's deploy.

This is the pattern of the database initializers (an `-all` stack owns the Lambda, per-stage stacks consume it), stretched across repositories by the SSM parameter. It replaces a construct that was **copied into every repository**, handler and IAM grant included: every handler fix had to be ported to six copies, and every monitor deployed two Lambdas and their log groups. A consumer now holds a thin wrapper with no Lambda, no Python and no policy.

What follows from it:

- The account-wide stack has to be deployed before any stack that registers a monitor. Inside the infrastructure repository the CI `needs` chain already ensures that (`deploy-cluster-infra-all`); other repositories depend on it having been deployed once.
- Removing the provider while monitors reference it breaks the next update or deletion of every consuming stack, because CloudFormation can no longer invoke it.
- A handler change reaches every monitor of the account at once, with nothing gating it per consumer. It takes effect for a monitor only on that monitor's next invocation, i.e. its next property change.

Templates, in `skills/eks-cdk-workload-knowledge/templates/`:

- `uptime-check-monitor-provider-block.ts` and `uptime-check-monitor-function/handler.py` → `cdk/lib/` of the infrastructure repository, instantiated once in the account-wide stack.
- `uptime-check-monitor-block.ts` → `cdk/lib/` (or `deploy/lib/`) of every repository that registers monitors, with `DEFAULT_INTEGRATIONS` (the team's Kuvasz integration, e.g. `slack:<team-channel>`) and `REREGISTER_TRIGGER` filled in.

### What to monitor, and how

```typescript
// Monitored where the endpoint actually answers, verified <date> by DNS, certificate and health
// path. sand is never monitored: its alerts would be noise that gets the channel muted.
private createUptimeCheckMonitors(): void {
  if (![Stage.prod, Stage.stage, Stage.dev].includes(this.stage)) {
    return
  }
  for (const host of this.publicHosts) {
    new UptimeCheckMonitorBlock(this, `uptime-check-monitor-${host}`, {
      monitorName: host,
      monitorUrl: `https://${host}/health`,
    })
  }
}
```

- **Name the monitor after the host's FQDN.** Monitor names are unique across the whole Kuvasz instance, which other organizations' stacks share: a short name such as `monitoring (prod)` was already taken. The handler matches monitors by name, so **every host has exactly one owning stack**: two stacks registering the same name manage one and the same monitor, and deleting either stack removes it.
- **Key the construct id on the host** (`uptime-check-monitor-${host}`). A host change then replaces the resource, and the `Delete` of the old one removes the old monitor. With a fixed id, the `Update` registers the new name and leaves the old monitor behind in Kuvasz, alerting about a host that no longer exists.
- **Probe the endpoint that proves the app healthy**, normally the path of its own readiness probe: Grafana's `/api/health` (its `/` only redirects to the login page), an MCP server's `/.well-known/oauth-protected-resource/mcp`, an API's `/v1/health` when the gateway proxies it through to the backend. Where the status code proves nothing, assert the body: a WebSocket server that answers plain HTTP with 404 either way is monitored with `expectedStatusCodes: [404]` and `expectedKeyword` set to the string its own liveness probe greps for.
- **Monitor every public host**, including an alias domain served by the same app (a second production domain gets its own monitor).
- **An app with several hosts keeps them in one table** of `{ id, sub, path, stages }` entries, looped over in `createUptimeCheckMonitors()`, with `id` as the construct-id suffix. Hosts, health paths and verified stages differ per entry, and a table makes that matrix reviewable at a glance; an entry may appear twice when a host's path or stages differ between account groups.
- **Never monitor `sand`.** This is a settled decision, not a per-app judgment. Sandbox endpoints break and get torn down routinely, so their alerts are noise, and a channel that is noisy gets muted — taking the alerts of dev, stage and prod down with it. The team channel is only worth anything while every alert in it is worth reading.
- **Monitor the other stages only where the endpoint answers.** Before enabling a stage, verify DNS, certificate and health path (`curl -s -o /dev/null -w '%{http_code}' https://<host><path>`). A stage serving the ingress controller's fallback certificate fails the SSL check permanently. Gate stages in code, with the verification and its date in a comment, so the next reader knows a gap is deliberate.

### Defaults, and why they differ from Kuvasz's

| Setting | Platform default | Kuvasz default | Why |
| --- | --- | --- | --- |
| `uptimeCheckInterval` | 60 s | 60 s | — |
| `failureCountThreshold` | 3 | 1 | At 1, every pod restart becomes an alert |
| `sslExpiryThreshold` | 14 days | 30 days | cert-manager renews a 90-day certificate 30 days before expiry, so the warning would fire on every renewal |
| `integrations` | always sent | — | An empty list has to overwrite whatever a monitor still carries, otherwise a monitor meant to be silent keeps alerting |

**Name the team's integration explicitly on every monitor.** The Kuvasz instance belongs to another team, which routes every monitor *without* an explicit integration to its own catch-all channel. So a monitor with `integrations: []` alerts somebody who does not own the app, and the instance owner cannot switch that catch-all off until every monitor names its owner. Integrations are defined in the Kuvasz configuration, not by the monitors: get the team's integration added there and deployed **before** the first monitor names it.

### The handler must never block a deploy

A failed custom resource rolls back the whole stack update, so a Kuvasz outage would block a hotfix of the very app the monitor watches, and a stack deletion would end in `DELETE_FAILED`. The handler therefore distinguishes:

| Request | Outcome | Handler |
| --- | --- | --- |
| Create / Update | Network error, timeout, HTTP 5xx | Logs `WARNING: Kuvasz unavailable …, monitor '<name>' NOT registered`, succeeds |
| Create / Update | HTTP 4xx (bad API key, invalid payload) or a missing property | Fails: a fault on our side that no retry fixes |
| Delete | Any failure | Logs `WARNING: monitor '<name>' NOT deleted …`, succeeds; the leftover shows as DOWN in Kuvasz and is removed there by hand |

Two details make this hold:

- **The request timeout has to fit the Lambda timeout.** An invocation makes two Kuvasz requests (look up by name, then create or update), so 10 s each plus the SSM read stay inside the Lambda's 30 s. A Lambda that times out fails the custom resource, bypassing the tolerance entirely.
- **The rest of the Custom-Resource Lambda Contract applies unchanged.** The physical id is pinned at `Create` (`kuvasz-monitor-<name>`), and since one handler serves every consumer, it requires every property and defaults nothing; the wrapper always sends the full set.

The price of the tolerance: a monitor missed during an outage **stays missing**, because CloudFormation invokes the provider only on a property diff. Bump `REREGISTER_TRIGGER` in the repository's `uptime-check-monitor-block.ts` and redeploy; the same bump re-registers every monitor after Kuvasz has lost its data.

So a green deploy does not prove a monitor exists. After a deploy that adds or changes one, check Kuvasz itself, or the handler's log, which has a fixed name in every account:

```bash
aws logs filter-log-events --log-group-name /aws/lambda/uptime-check-monitor-provider \
  --filter-pattern '"NOT registered"' --start-time $(( ($(date +%s) - 3600) * 1000 )) \
  --query 'events[].message' --output text
```

### Migrating a per-repository copy to the shared provider

A repository that still carries its own copy of the construct (Lambda, provider and API key policy in every stack) switches in **two deploys**, like **Correcting an already-wrong recorded id** above:

1. Deploy `removalPolicy: cdk.RemovalPolicy.RETAIN` on the copy's `cdk.CustomResource`, alone. CloudFormation records it without invoking the provider.
2. Replace the copy with the thin wrapper, keeping every `monitorName`, and delete the copy's handler. The wrapper's resource has a different logical id (`…/monitor` instead of `…/customresource`), so CloudFormation creates it and the handler adopts the existing monitor by name (a `PATCH`, not a new monitor). The retained old resource is dropped without its provider being called, and the copy's Lambda and provider are deleted.

Skipping step 1 loses the monitor while the deploy stays green: after creating the new resource, CloudFormation deletes the old one **through the old copy's handler**, which looks the monitor up by name — the monitor the new resource has just adopted. Keeping the old logical id and swapping only the service token is not an option either, because CloudFormation does not allow a custom resource's `ServiceToken` to change. As with any two-step gate, a promotion that carries both commits into one deploy collapses it, so verify `RETAIN` is live in the environment you are about to deploy to before step 2.

---

## Known Failure Modes

| Symptom | Cause | Fix |
| --- | --- | --- |
| Pod crashloops with `secret not found` | ExternalSecret not yet synced or SecretStore misconfigured | Check `kubectl describe externalsecret`; verify IRSA role ARN on ServiceAccount |
| Flux stuck in `Substitution failed` | Hyphen in a postBuild variable name | Rename variable to use underscores |
| Occasional Flux error alert `imageupdateautomation/... failed to checkout source: unable to list remote ... ssh: unable to authenticate, attempted methods [none publickey]`, gone on the next run | Transient rejection on the GitLab side; `interval: 1m` on the automations makes thousands of SSH connections a day, so a rare failure shows up daily | Set the `ImageUpdateAutomation` `interval` to `10m`; new images are not delayed. See **ImageUpdateAutomation runs at `interval: 10m`, not `1m`** above |
| Flux error alert `imageupdateautomation/... failed to update source: failed to push to remote: command error on refs/heads/<branch>: incorrect old value provided`, seconds after an automated image commit, although the tag is deployed | Two automations in one namespace apply the same `ImagePolicy` (one of them has no `policySelector`) and push the same change; GitLab rejects the slower push | Give every automation of a shared namespace a `policySelector` and label each policy for exactly one. See **One `ImageUpdateAutomation` per `ImagePolicy`: selectors in a shared namespace** above |
| TLS cert not issued | Wrong `cluster-issuer` annotation or issuer name | Use `cert-manager.io/cluster-issuer: letsencrypt-issuer` |
| IRSA token rejected | SA name or namespace mismatch in CDK trust policy | Verify `system:serviceaccount:{namespace}:{sa-name}` exactly matches manifests |
| Reloader not restarting pod | Missing `reloader.stakater.com/auto: "true"` annotation | Add annotation to the workload metadata |
| ConfigMap hash breaks `valuesFrom` | Kustomize appends hash to generated ConfigMap names | Add `generatorOptions.disableNameSuffixHash: true` |
| Static EBS volume not mounting | `PersistentVolume.claimRef.namespace` wrong | Set to the actual app namespace (e.g. `my-app-prod`) |
| A static volume has no recovery points, while its backup plan reports every run as successful | The plan selects by tag, and the volume lacks it — typically re-created from a snapshot by hand, so the EBS CSI driver's `kubernetes.io/created-for/pvc/namespace` tag is missing — or the backup stack was not redeployed after the `*_volume_id` changed. AWS Backup treats an empty selection as success with zero jobs | Select the volume by ARN with `staticVolumeBackupResources()` and redeploy `{app}-backup-{stage}`. Detect it with the vault alert and the synth-time recovery-point check. See **Persistent Storage Patterns** above |
| Editing the PVC's storage request to resize a static volume is refused | A PVC with `storageClassName: ""` has no StorageClass to allow expansion | `aws ec2 modify-volume`, then an online `resize2fs` on the node. See **Resize** above |
| A configuration audit leaks live credentials into a transcript or CI log | A command that returns **values** was used where names would do — `glab api .../variables`, `get-parameter --with-decryption`, `kubectl get secret -o yaml`, `cloudformation get-template` | Project to keys at the source, in the command itself. Rotate anything already printed. See **Rule: inspecting a secret store must never print values** above |
| Secrets not refreshing after SSM update | `refreshInterval` too long or ExternalSecret not reconciling | Check ESO logs; force refresh with `kubectl annotate externalsecret ... force-sync=$(date +%s)` |
| On an app's **first** deploy: pod stuck in `CreateContainerConfigError`, ExternalSecrets `SecretSyncedError`, SecretStore logging `AssumeRoleWithWebIdentity ... 403 AccessDenied` — while the CDK deploy job reports success | Flux applied the SecretStore before the CDK job created the IRSA role it names. The store recovers by itself once the role exists; the ExternalSecrets do **not** follow it, and Flux's `retryInterval` cannot help because re-applying an unchanged object is a no-op | `kubectl -n {app}-{stage} annotate externalsecret {name} force-sync=$(date +%s) --overwrite` on each new ExternalSecret. Prevent it by deploying the CDK stack ahead of the manifests. Lowering `refreshInterval` does **not** fix this. See **First deploy: Flux races the CDK stack** above |
| Pod rejected: "cannot verify user is non-root" | `runAsNonRoot: true` in securityContext, Dockerfile uses named `USER appuser` | Change to `USER 1001` (numeric UID) in the Dockerfile |
| Pod rejected: "expected string, got bool" | Flux variable substituting `true`/`false` into `env[].value` strips quotes after Kustomize re-serialization | Hardcode the safe default in base (`value: "false"`); use a Kustomize inline `patches:` block in the overlay to set the non-default value |
| ErrImagePull after Flux tag update | semantic-release prerelease suffix (`0.4.0-develop.1`) in Docker tag doesn't match ImagePolicy regex | Strip prerelease in CI before push: `sed 's/^\([0-9]*\.[0-9]*\.[0-9]*\)-[a-zA-Z][^.]*\.[0-9]*-/\1-/'` — ImagePolicy regex requires `{major}.{minor}.{patch}-{8hexchars}-{pipelineId}-{stage}` |
| Per-stage CDK deploy fails `tag invalid: ... cannot be overwritten because the tag is immutable` | Parallel matrix slots produce the same Docker Lambda asset hash and all try to push it; first wins, others rejected by ECR tag-immutability | Pass `STAGE` as a `buildArg` to the per-stage `DockerImageAsset` / `fromImageAsset` call, and `ARG STAGE` + `LABEL stage=$STAGE` in the Dockerfile — each stage then produces a distinct hash. See **Docker Lambda Asset Hashing** above. |
| `check:cdk-diff` fails on a feature branch with `no environment variable matching parameter name '<NAME>' found`, while the deploy jobs on `main` are green | The CI/CD variable behind a `ParameterBlock` is **protected**, so it is exposed only to protected branches — but `cdk diff` synthesises the whole app on every branch | Set the variable to unprotected. Leave masking on — it is not the cause. See **The CI/CD variables behind SSM parameters must be unprotected** above |
| New component scaffolded as a separate app (own folder + Flux Kustomization + CDK stack) when it ships with an existing app | Contributor defaulted to "new app" for what is really a **component of an existing app** (Case B) | Fold into the host app: append manifests as documents to its base files, reuse its namespace/SA/SecretStore, add substitute vars to its Flux Kustomization, fold Route53/ECR/IRSA into its CDK stacks. See **Two Kinds of Change** above. |
| Unexpected TLS cert re-issuance / Let's Encrypt rate-limit hit | An ingress `secretName` was renamed; cert-manager re-issues for the new name | Stage `secretName` renames in batches across weeks; keep each week under the 50-certs/week-per-registered-domain limit |
| A custom resource's effect is silently undone seconds after a successful deploy — branding cleared, database dropped — while the stack reports `UPDATE_COMPLETE` and CI stays green. `DELETE_FAILED` events present on the resource | The handler re-derived its `PhysicalResourceId` on `Update` and returned one differing from the record, so CloudFormation read it as a replacement and sent a cleanup `Delete` — carrying the OLD properties, which resolve to the live resource | Pin the id: `event.PhysicalResourceId ?? <derived>`, deriving only on `Create`. Guarding the `Delete` branch on the id does **not** work, because the replayed old properties reproduce the recorded id. See **Custom-Resource Lambda Contract** above |
| A custom resource silently provisions/manages a *different* application's resource, reporting success on every deploy | Property-name mismatch between the `cdk.CustomResource` `properties` block and what the handler destructures, combined with a `??` default in the handler that fills the gap with another app's identifier | Require every target-naming property and throw when absent; never default `stage`. Reuse of one handler across resources is fine — reuse *plus* defaults is what redirects the work. See **Custom-Resource Lambda Contract** above |
| A stack update rolls back, or a stack deletion ends in `DELETE_FAILED`, with the uptime-monitor custom resource as the failed resource | Kuvasz was unreachable during the deploy, and the handler (typically an old per-repository copy) fails on that | Use the shared provider, whose handler logs and succeeds when Kuvasz is unavailable. See **Uptime Monitoring** above |
| A host has no monitor in Kuvasz although its stack deployed green | Kuvasz was unavailable during the deploy (the handler logged `NOT registered`), or Kuvasz lost its data; CloudFormation re-invokes the provider only on a property change | Bump `REREGISTER_TRIGGER` in `uptime-check-monitor-block.ts` and redeploy. See **Uptime Monitoring** above |
| Uptime alerts on every pod restart, or an `SSL_WILL_EXPIRE` alert every two months per host | Kuvasz defaults: one failed check marks a monitor DOWN, and the 30-day expiry warning coincides with cert-manager's renewal point | `failureCountThreshold: 3`, `sslExpiryThreshold: 14`, the wrapper's defaults |
| A monitor vanished from Kuvasz right after a stack switched to the shared uptime-monitor provider, with a green deploy | The old copy's custom resource was deleted through the old handler, which removes the monitor by name — the one the new resource had just adopted | Retain the old resource in a deploy of its own before the switch. Bump `REREGISTER_TRIGGER` to bring the monitor back. See **Migrating a per-repository copy to the shared provider** above |
| A monitor disappears when an unrelated stack is deleted, or its settings flip between deploys of two stacks | Two stacks register a monitor of the same name, and the handler matches by name | One owning stack per host: the one with the host's Route53 record |
