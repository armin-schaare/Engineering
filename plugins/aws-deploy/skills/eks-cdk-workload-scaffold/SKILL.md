---
name: "eks-cdk-workload-scaffold"
description: >-
  Scaffold an EKS CDK application, or a new component of an existing one. First
  classifies whether the change is a brand-new independent app (own folder, Flux
  Kustomization, namespace, CDK stack, CI jobs) or a component (pod/container/sidecar)
  that folds into an existing app (manifests appended to the host app's base files,
  reusing its ServiceAccount/SecretStore/stacks) — then generates the right shape:
  Kubernetes workload manifests (Deployment/StatefulSet, Service, Ingress,
  ServiceAccount, SecretStore, ExternalSecret, Kustomize overlays, Flux Kustomization
  CRDs) and the supporting CDK infrastructure (IRSA role, SSM parameters, Route53 DNS
  record, uptime monitor). Use when onboarding a new service or adding a workload to an EKS cluster
  managed by Flux and CDK.
metadata:
  requires: >-
    eks-cdk-workload-knowledge
---

# EKS CDK Workload Scaffold

## Setup

Start by reading the shared knowledge base:

```text
read: skills/eks-cdk-workload-knowledge/SKILL.md
```

All naming conventions, manifest rules, Flux variable constraints, CDK patterns, and CI/CD requirements are defined there. Apply them throughout this skill without re-stating them.

---

## Phase 0 — Classify the change: new app or new component of an existing app?

**Do this first, before touching any files.** Read the **"Two Kinds of Change: New App vs. New Component of an Existing App"** section of the knowledge base. Contributors usually assume "new app" — often wrongly — so never silently pick a path:

1. **Assess** the request. Is it a self-contained app with an independent lifecycle (**Case A**), or an extra pod/container/sidecar that ships and releases with an existing app (**Case B**)? Signals: does it front/extend an existing app? Own public product identity? Deployed/released on its own?
2. **Explain** both outcomes concretely:
   - **Case A** → new `eks/apps/{app}/` folder, own Flux Kustomization, own namespace/SA/IRSA, own CDK stack + `cdk/bin` wiring + CI jobs (Phases 1–6 below).
   - **Case B** → manifests **appended to the host app's base files**, reuse its namespace/SA/SecretStore, substitute vars added to its Flux Kustomization, CDK folded into its stacks. No new folder, Kustomization, stack, or CI jobs (see **Adding a Component to an Existing App** below).
3. **Ask** the user which path to take.
4. Give a **clear recommendation**: independent lifecycle → A; ships-with-an-existing-app → B. Note that a wrong Case A for a real Case B creates a parallel app, a redundant Flux Kustomization, a superfluous stack + CI jobs, a second namespace/SA, and duplicated clients/secrets.

Only after the user confirms the path do you proceed — **Case A**: Phases 1–6. **Case B**: the *Adding a Component to an Existing App* section.

---

## Prerequisites (Case A — new app)

> For **Case B** (a component of an existing app), skip to *Adding a Component to an Existing App*.

Confirm with the user before generating any files:

- [ ] App name (short, kebab-case, e.g. `my-app`)
- [ ] Workload type: **Deployment** (stateless) or **StatefulSet** (stateful with persistent volumes)
- [ ] Container image URI and tag strategy (static tag, or Flux image automation from ECR?)
- [ ] Port the app listens on
- [ ] Liveness and readiness probe paths
- [ ] Active stages (any subset of: `dev`, `sand`, `stage`, `prod`)
- [ ] Public hostname per active stage
- [ ] Uptime monitoring: the path that proves the app healthy (usually the readiness path), whether its status code alone proves it (otherwise the body string to assert), and the stages where the endpoint answers — never `sand`, which is never monitored (see **Uptime Monitoring** in the knowledge base)
- [ ] Secrets: list each SSM Parameter Store key and its target env var
- [ ] Does the app need a database? → `DatabaseBlock` in CDK all-stack; if yes:
  - Does the app support **IAM (password-less) auth** to RDS? → no DB credentials ExternalSecret needed; IRSA role gets `rds-db:connect`
  - Or does it use **username/password auth**? → DB credentials ExternalSecret needed (`{app}-db-ext-sec`, and `{app}-migrator-db-ext-sec` if a migrator Job exists)
  - Does it need a **migrator Job** for schema migrations?
- [ ] Does the app need SMTP? → `SmtpCredentialsBlock` in CDK all-stack
- [ ] AWS account ID, region, OIDC provider ID (check existing stacks or `CLAUDE.md`)
- [ ] If the app integrates a **third-party framework's auth/config** (an OAuth/OIDC provider library, an MCP framework, etc.), **verify its current env-var/config contract against the library's own docs** — these change across releases; don't rely on training knowledge. If the framework requires the app to read config and construct the provider **in code** (no env auto-load), the env var **names become an infra↔app contract** you define in the deployment and document for the app team.

---

## Instructions

### Phase 1 — Kubernetes base manifests

All files go under `eks/apps/{app-name}/base/`.

**Deployment (stateless):**

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {app}-dpm
  annotations:
    reloader.stakater.com/auto: "true"
spec:
  replicas: 1
  selector:
    matchLabels:
      app: {app}-server
  template:
    metadata:
      labels:
        app: {app}-server
    spec:
      serviceAccountName: {app}-sa
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions:
                  - key: lifecycle
                    operator: In
                    values:
                      - ${node_type}
      containers:
        - name: {app}
          image: {image-uri}:{image-tag}
          imagePullPolicy: ${image_pull_policy}
          ports:
            - containerPort: {port}
          livenessProbe:
            httpGet:
              path: {liveness-path}
              port: {port}
            initialDelaySeconds: 120
            periodSeconds: 15
            failureThreshold: 3
            timeoutSeconds: 10
          readinessProbe:
            httpGet:
              path: {readiness-path}
              port: {port}
            initialDelaySeconds: 30
            periodSeconds: 15
            failureThreshold: 3
            timeoutSeconds: 10
          envFrom:
            - secretRef:
                name: {app}-config-sec
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              cpu: 500m
              memory: 512Mi
```

**StatefulSet (stateful):** use `kind: StatefulSet` and add:

- `securityContext.fsGroup: {gid}` on the pod spec
- `volumeClaimTemplates` for dynamic PVCs, or pre-created `PersistentVolume` objects with `claimRef` for static EBS volumes (pass volume IDs via postBuild variables). Ask which data needs a backup: that data goes on a static PV, everything else may stay dynamic (criterion in **Persistent Storage Patterns** in the knowledge base). For each static PV, write the restore and resize procedure from the knowledge base as a comment next to its storage request, filled in with the app's volume, PV and backup-stack names — including the step that redeploys `{app}-backup-{stage}` after the `*_volume_id` changes
- Init container for volume ownership if the app runs as a non-root user:

```yaml
initContainers:
  - name: fix-volume-permissions
    image: busybox
    command: ["sh", "-c", "chown -R {uid}:{gid} /data /logs"]
    volumeMounts:
      - name: data
        mountPath: /data
      - name: logs
        mountPath: /logs
```

**Service:**

```yaml
apiVersion: v1
kind: Service
metadata:
  name: {app}-svc
spec:
  selector:
    app: {app}-server
  ports:
    - port: 80
      targetPort: {port}
```

**Ingress:**

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {app}-ing
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-issuer
spec:
  ingressClassName: nginx-external
  tls:
    - hosts:
        - ${app_host}
      secretName: ${app_host}-cert-sec
  rules:
    - host: ${app_host}
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: {app}-svc
                port:
                  number: 80
```

**ServiceAccount:**

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {app}-sa
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::${aws_account_id}:role/eks-{app}-sa-${stage}
```

**SecretStore:**

```yaml
apiVersion: external-secrets.io/v1beta1
kind: SecretStore
metadata:
  name: {app}-aws-parameter-secret-store
spec:
  provider:
    aws:
      service: ParameterStore
      region: ${region}
      auth:
        jwt:
          serviceAccountRef:
            name: {app}-sa
```

**Decide what goes where before writing any ExternalSecret:**

| Value type | Delivery mechanism |
| --- | --- |
| Secret (password, key, token) | SSM SecureString → ESO ExternalSecret → K8s Secret |
| Rotates independently of deployments | SSM SecureString → ESO ExternalSecret → K8s Secret |
| Static, known at deploy time (OIDC issuer, client ID, internal URL) | `postBuild.substitute` in the Flux Kustomization — **never SSM/ESO** |

Never use SSM parameters, ESO, or GitLab CI/CD variables pushed into manifests for static configuration. The cost (SSM parameter, IAM policy, ExternalSecret, K8s Secret, CDK coupling) is not justified when the value never changes at runtime.

**ExternalSecret** (for secrets only — name the purpose after the actual content):

```yaml
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: {app}-{purpose}-ext-sec   # e.g. {app}-db-ext-sec, {app}-encryption-key-ext-sec
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: {app}-aws-parameter-secret-store
    kind: SecretStore
  target:
    name: {app}-{purpose}-sec
  data:
    - secretKey: MY_ENV_VAR
      remoteRef:
        key: MY_APP_MY_ENV_VAR_${stage_upper_case}
```

Add `remoteRef.property: "jsonKey"` for JSON-encoded SSM parameters. When the app needs both ParameterStore and SecretsManager secrets, create a second SecretStore pointing to `SecretsManager` and reference it from the relevant ExternalSecrets.

**kustomization.yaml (base):**

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - deployment.yaml      # or statefulset.yaml
  - service.yaml
  - ingress.yaml
  - serviceaccount.yaml
  - secretstore.yaml
  - externalsecret.yaml
  # add job.yaml and serviceaccount-migrator.yaml if a migrator Job is needed
  # add ../../all/base and the three flux/*.yaml files if the image tag is automated (see below)
```

Add `configMapGenerator` if the app uses a ConfigMap for non-secret config. Add `disableNameSuffixHash: true` only when the ConfigMap name must be stable (e.g. referenced by a HelmRelease `valuesFrom`).

#### Flux image automation (if the tag strategy is "automated from ECR")

When the app's pipeline pushes images to ECR and Flux is to roll each new one out, add three files
under `eks/apps/{app-name}/base/flux/`. Skip the whole section for a static tag.

**`flux/imagerepository.yaml`** — scans the ECR repository for tags. One document per image:

```yaml
apiVersion: image.toolkit.fluxcd.io/v1
kind: ImageRepository
metadata:
  name: {app}-ir
spec:
  image: ${{app_underscored}_image_repository}
  interval: 1m
  serviceAccountName: ecr-credentials-sa
  provider: aws
```

`provider: aws` and `serviceAccountName: ecr-credentials-sa` are fixed, the name included
(knowledge base → **ImageRepository authenticates to ECR as `ecr-credentials-sa`**). `interval: 1m`
is right here: this scan decides how soon a new tag is noticed.

**`flux/imagepolicy.yaml`** — picks the latest tag. One document per independently versioned image:

```yaml
apiVersion: image.toolkit.fluxcd.io/v1
kind: ImagePolicy
metadata:
  name: {app}-ip
spec:
  imageRepositoryRef:
    name: {app}-ir
  filterTags:
    pattern: ^(\d+\.)?(\d+\.)?(\*|\d+)-(?P<shortHash>[0-9a-fA-F]{8})-(?P<pipelineId>\d+)-${stage}
    extract: "$pipelineId" # part of tag to be used to determine the latest tag
  policy:
    numerical:
      order: asc
```

The pattern must match the tags the app's pipeline really pushes; ask for one real tag per stage
and test the pattern against it rather than assuming this form. The trailing `-${stage}` keeps each
stage on its own images; drop it only when all stages share one tag series. Sorting by pipeline id
is what makes "latest" mean "built last". An app and a migrator built by the same pipeline share
**one** policy (see *Drive both tags from one ImagePolicy* below).

**`flux/imageupdateautomation.yaml`** — commits the new tag back to the repository. One per app:

```yaml
apiVersion: image.toolkit.fluxcd.io/v1
kind: ImageUpdateAutomation
metadata:
  name: {app}-iua
spec:
  git:
    checkout:
      ref:
        branch: ${source_branch}
    commit:
      author:
        name: CI Agent
        email: <ci agent email, copy from an existing automation>
      signingKey:
        secretRef:
          name: ci-agent-gpg-secret-key-sec
      messageTemplate: |
        Automated {APP} image update
        [skip CI]

        Automation name: {{ .AutomationObject }}

        Files:
        {{ range $filename, $_ := .Changed.FileChanges -}}
        - {{ $filename }}
        {{ end -}}

        Objects:
        {{ range $resource, $changes := .Changed.Objects -}}
        - {{ $resource.Kind }} {{ $resource.Name }}
          Changes:
        {{- range $_, $change := $changes }}
            - {{ $change.OldValue }} -> {{ $change.NewValue }}
        {{ end -}}
        {{ end -}}
    push:
      branch: ${source_branch}
  # Keep at 10m, do not lower. This interval is not involved in deploying a new image from ECR. That path is: the
  # ImageRepository scan (1m) finds the tag -> the ImagePolicy selects it -> this automation commits and pushes at
  # once, because the image-automation-controller reacts to ImagePolicy changes -> the flux-system GitRepository (1m)
  # fetches the commit and the app's Kustomization applies it. The interval only sets how often the automation also
  # runs unprompted. Those runs only cover the case where a commit to the branch changes a tag behind the controller's
  # back, for example a manual edit or a revert. Each of them opens an SSH connection to gitlab.com; at 1m, rare
  # transient failures raised daily alerts.
  interval: 10m
  sourceRef:
    kind: GitRepository
    name: flux-system
    namespace: flux-system
  update:
    # No 'path': the update markers live in the Flux Kustomization CRDs under eks/cluster/flux/, outside the app's
    # overlay folder, so the automation has to work on the root of the repository (the default).
    strategy: Setters
```

- **`interval: 10m`, never `1m`**, and keep the comment so nobody lowers it again (knowledge base →
  **ImageUpdateAutomation runs at `interval: 10m`, not `1m`**).
- `[skip CI]` in the message keeps the automation's commits from starting a pipeline.
- Without a `policySelector` the automation applies every policy in its namespace, which is what a
  single-app namespace wants. **When the namespace is shared with another app's automation, the
  selector is mandatory on both sides**: add `policySelector.matchLabels` plus the same label on
  this app's policies, and check the automation that is already there. If that one has no
  selector, give it one and label its policies in the same change; otherwise it applies the new
  app's policy too, both automations push the same tag change, and every image of the new app
  raises a false `incorrect old value provided` alert (knowledge base → **One
  `ImageUpdateAutomation` per `ImagePolicy`: selectors in a shared namespace**).

**Wire the three files in:**

1. **Base `kustomization.yaml`** — add `../../all/base` and the three files to `resources`. The
   shared base brings `ecr-credentials-sa` and the `ci-agent-gpg-secret-key-sec` signing key into
   the app's namespace; without it the scan and the signed commit both fail.

   ```yaml
   resources:
     - ../../all/base
     # ... the app's manifests ...
     - flux/imagerepository.yaml
     - flux/imagepolicy.yaml
     - flux/imageupdateautomation.yaml
   ```

2. **Deployment** — reference the image through the two variables instead of a literal:
   `image: ${{app_underscored}_image_repository}:${{app_underscored}_tag}`.
3. **Flux Kustomization CRD of every stage (Phase 3)** — add the variables. The marker comment on
   the tag line is what the automation rewrites; it names namespace, policy and field:

   ```yaml
   postBuild:
     substitute:
       source_branch: main # the branch this cluster's flux-system GitRepository tracks
       {app_underscored}_image_repository: <account-id>.dkr.ecr.<region>.amazonaws.com/{ecr-repo}
       {app_underscored}_tag: <a tag that exists in ECR> # {"$imagepolicy": "{app}-{stage}:{app}-ip:tag"}
   ```

   Seed the tag with one that exists in ECR for that stage; a placeholder leaves the first pod in
   `ImagePullBackOff` until the automation's first commit.
4. **CDK** — the ECR repository itself and the roles behind `ecr-credentials-sa` and the signing
   key come from the app's stacks and `FluxServiceAccountRolesBlock` (Phase 4).

#### Database migrator Job (if needed)

When the app has a database and runs schema migrations, add a `job.yaml` and a dedicated migrator ServiceAccount. The migrator runs once per deploy as a `Job` — never as an init container. For apps using IAM (password-less) auth to RDS, omit the credential env vars and the migrator ExternalSecret; everything else in this section applies unchanged.

**`serviceaccount-migrator.yaml`:**

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {app}-migrator-sa
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::${aws_account_id}:role/eks-{app}-migrator-sa-${stage}
```

**`job.yaml`:**

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: {app}-migrator-jb-${{app_underscored}_migrator_tag}
spec:
  # Never retry a schema migration. The default of 6 replays it against a database the previous
  # attempt may have left mid-change, and buries the original error behind five more failures.
  # (A migrator that only calls *another service's* API is the opposite case — see below.)
  backoffLimit: 0
  template:
    metadata:
      labels:
        app: {app}-migrator
    spec:
      serviceAccountName: {app}-migrator-sa
      containers:
        - name: {app}-migrator
          image: ${migrator_image_repository}:${{app_underscored}_migrator_tag}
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
            - name: DATABASE_URL
              value: "postgresql://$(DB_USERNAME):$(DB_PASSWORD)@${db_host}:5432/${db_name}"
      restartPolicy: Never
```

Add a separate ExternalSecret `{app}-migrator-db-ext-sec` → `{app}-migrator-db-sec` pointing to the migrator DB credentials in SecretsManager. The migrator IRSA role in CDK only attaches the migrator DB secret read policy — not the app's other secrets.

**Do not add `ttlSecondsAfterFinished`.** The TTL controller would delete the Job, Flux would
recreate it from git on the next reconcile, and the migration would re-run every interval forever.
The `-${{app_underscored}_migrator_tag}` suffix plus `prune: true` already removes the previous release's Job.

#### Make the Deployment wait for the migrator

The Job and the Deployment are applied in the same reconcile, so without this the rollout races the
migration and briefly runs new code against the old schema — or old code against the new one, which
is how a dropped table becomes a 500.

Note this does **not** contradict the rule above: the migration still runs in the Job, under the
migrator's own ServiceAccount and elevated database user. These init containers only *wait*. A pod
has exactly one ServiceAccount, so running the migration here would silently drop it to the app's
identity and its lesser database rights.

Add to the Deployment pod spec, before `containers:`:

```yaml
      initContainers:
        - name: await-migrator-job
          image: alpine/kubectl:<matches the cluster minor version>
          command: [kubectl]
          args: [wait, --for=create, --timeout=5m, job/{app}-migrator-jb-${{app_underscored}_migrator_tag}]
        - name: await-migration
          image: alpine/kubectl:<matches the cluster minor version>
          command: [kubectl]
          args: [wait, --for=condition=complete, --timeout=15m, job/{app}-migrator-jb-${{app_underscored}_migrator_tag}]
```

Two steps because `--for=condition=complete` **errors on a missing object** instead of waiting, and
the Job may not exist yet when the pod is created.

Keep these as plain argument lists. A `sh -c` script here would have its `$variables` eaten by Flux's
envsubst-flavored `postBuild` substitution — silently, and replaced with empty strings.

**`rbac.yaml`** — reading a Job's status is an API call, and pods have no API access by default:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: {app}-await-migrator-rl
rules:
  - apiGroups: [batch]
    resources: [jobs]
    # All three are needed: `kubectl wait --for=condition=...` drives an informer that LISTs and
    # WATCHes even when the condition is already satisfied. `get` alone hangs until timeout.
    verbs: [get, list, watch]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: {app}-await-migrator-rb
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: {app}-await-migrator-rl
subjects:
  - kind: ServiceAccount
    name: {app}-sa
```

Verify against the **target** namespace rather than trusting a green non-prod rollout — a lax
cluster may grant `view` to `Group:system:authenticated`, which supplies `list`/`watch` to every
ServiceAccount and masks an under-scoped Role:

```bash
kubectl auth can-i list jobs --as=system:serviceaccount:{app}-{stage}:{app}-sa -n {app}-{stage}
```

At `replicas: 1` blocking is safe: the default rolling update gives `maxSurge=1 / maxUnavailable=0`,
so the previous pod keeps serving and a stalled migration stalls the *rollout*, not the service.
Re-check that if the app runs more replicas or sets an explicit strategy.

#### Drive both tags from one ImagePolicy

If the app and migrator images come out of the same pipeline they carry an identical tag. Point both
`postBuild` substitutions at the **app's** `ImagePolicy` and give the migrator no policy of its own:

```yaml
{app_underscored}_tag:          ... # {"$imagepolicy": "{app}-{stage}:{app}-ip:tag"}
{app_underscored}_migrator_tag: ... # {"$imagepolicy": "{app}-{stage}:{app}-ip:tag"}
```

`{app_underscored}` is the app name with hyphens replaced by underscores (`my-app` → `my_app`);
Flux variable names cannot contain hyphens.

Two separate policies scan independently, so the automation writes two commits and Flux reconciles
twice — the migrator moves minutes ahead of the app, reopening exactly the window the init
containers above are there to close.

> **Dockerfile note:** when `runAsNonRoot: true`, the Dockerfile must use a **numeric UID** in the final `USER` instruction (`USER 1001`), not a named user (`USER appuser`). Kubernetes cannot verify named users are non-root at admission time.

---

### Phase 2 — Kustomize overlays

Create one overlay per active stage under `eks/apps/{app-name}/overlays/`:

**`{app-name}-{stage}/namespace.yaml`:**

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: {app}-{stage}
```

**`{app-name}-{stage}/kustomization.yaml`:**

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: {app}-{stage}
commonLabels:
  environment: {stage}
resources:
  - ../../base
  - namespace.yaml
```

---

### Phase 3 — Flux Kustomization CRDs

Create one file per active stage. Path mapping:

| Stage | File location |
| --- | --- |
| `dev` | `eks/cluster/flux/development/apps/{app}.yaml` |
| `sand` | `eks/cluster/flux/sandbox/apps/{app}.yaml` |
| `stage` | `eks/cluster/flux/staging/apps/{app}.yaml` |
| `prod` | `eks/cluster/flux/production/apps/{app}.yaml` |

```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: {app}
  namespace: flux-system
spec:
  interval: 10m
  sourceRef:
    kind: GitRepository
    name: flux-system
  path: ./eks/apps/{app-name}/overlays/{app-name}-{stage}
  prune: true
  dependsOn:
    - name: infra-configs
  postBuild:
    substitute:
      region: <aws-region>
      aws_account_id: "<account-id>"
      stage: {stage}
      stage_upper_case: {STAGE}
      node_type: spot
      image_pull_policy: IfNotPresent
      app_host: {hostname}
```

---

### Phase 4 — CDK infrastructure stack

Create `cdk/lib/{app}-infra-stack.ts`:

```typescript
import * as cdk from 'aws-cdk-lib'
import * as iam from 'aws-cdk-lib/aws-iam'
import { ExternalResourcesBlock } from './external-resources-block'
import { ParameterBlock } from './parameter-block'

export class MyAppInfraStack extends cdk.Stack {
  constructor(scope: cdk.App, id: string, stage: string, props?: cdk.StackProps) {
    super(scope, id, props)

    const ext = new ExternalResourcesBlock(this, 'ext')

    const oidcIssuer = `oidc.eks.${this.region}.amazonaws.com/id/${OIDC_PROVIDER_ID}`
    const saRole = new iam.Role(this, 'sa-role', {
      roleName: `eks-{app}-sa-${stage}`,
      assumedBy: new iam.FederatedPrincipal(
        `arn:aws:iam::${this.account}:oidc-provider/${oidcIssuer}`,
        {
          StringEquals: {
            [`${oidcIssuer}:aud`]: 'sts.amazonaws.com',
            [`${oidcIssuer}:sub`]: `system:serviceaccount:{app}-${stage}:{app}-sa`,
          },
        },
        'sts:AssumeRoleWithWebIdentity',
      ),
    })

    const myParam = new ParameterBlock(this, 'my-param', {
      parameterName: 'MY_APP_MY_SECRET',
      stage,
    })
    saRole.addManagedPolicy(myParam.accessPolicy)

    const hostname = stage === 'prod' ? '{app}.example.com' : `{app}.${stage}.example.com`
    new cdk.aws_route53.ARecord(this, 'dns', {
      zone: ext.hostedZone,
      recordName: hostname,
      target: cdk.aws_route53.RecordTarget.fromAlias(
        new cdk.aws_route53_targets.LoadBalancerTarget(ext.nlb),
      ),
    })
  }
}
```

For stacks complex enough to warrant private `create*()` methods, store any resources shared between them (e.g. `ParameterBlock.accessPolicy`) as class fields rather than threading them through return values and parameters — see the **Stack method organization** section in the knowledge base.

> **Every `ParameterBlock` needs a GitLab CI/CD variable of the same name, per active stage, created unprotected.** `ParameterBlock` reads `process.env[parameterName]` and throws at synth time when it is unset, and `cdk diff` synthesises the whole app — so a *protected* variable turns `check:cdk-diff` red on every feature branch, not only the one adding the parameter. Scaffolding the stack without creating the variables leaves the repository un-buildable. Leave masking on; GitLab only rejects it for JSON-encoded compound values. See **The CI/CD variables behind SSM parameters must be unprotected** in the knowledge base.

> **Docker Lambda asset in this stack?** If the per-stage stack includes a `lambda.DockerImageCode.fromImageAsset(...)` or `DockerImageAsset` call, you **must** pass `STAGE: stage` as a `buildArg` and declare `ARG STAGE` + `LABEL stage=$STAGE` in the Dockerfile. Without this, parallel matrix jobs race on the same ECR tag and fail with `tag invalid: tag is immutable`. Full rationale and example in the **Docker Lambda Asset Hashing** section of the knowledge base.
>
> ```typescript
> code: lambda.DockerImageCode.fromImageAsset(folder, {
>   buildArgs: { STAGE: stage /* ...other buildArgs */ },
> }),
> ```
>
> Docker Lambda assets in shared (`*-infra-stack-all`) stacks do not need this — they're deployed by a single non-matrix job and cannot race.

> **Adding a `cdk.CustomResource` (database initializer or similar)?** Two rules are not optional, because getting either wrong fails *silently* — the stack reports `UPDATE_COMPLETE` and CI goes green while the resource's effect is undone or applied to the wrong target.
>
> **1. Pin the physical resource id at `Create`.** Deriving it on every invocation makes any property change look like a replacement to CloudFormation, and the cleanup `Delete` that follows carries the **old** properties — so it lands on the resource you just provisioned.
>
> ```js
> const physicalResourceId = event.PhysicalResourceId
>   ?? `${databaseHost}#${appDatabaseName}-initialization`
> ```
>
> **2. Require every property; default nothing.** Name-check the `properties: { ... }` keys against what the handler destructures, and have the handler throw on anything missing. A silent `?? \`{app}_${stage}\`` fallback is how a resource ends up managing a *different* application's database for months without a single failed deploy. Never default `stage` — it usually decides whether the `Delete` branch destroys or skips.
>
> The handler must also be a plain `async handler(event)` that returns, never one that posts its own `cfn-response`. Full contract, verification commands and failure modes in the **Custom-Resource Lambda Contract** section of the knowledge base.

> **Static PVs in the app?** Add a `{App}BackupStack` (`{app}-backup-{stage}`, backup role, vault, plan) whose selection reads the volume ids from Flux instead of matching a tag — a tag selection silently stops matching a volume restored from a snapshot, and AWS Backup reports that as success. Copy `static-volume-backup.ts` and `static-volume-validator.ts` from the knowledge skill's `templates/` to `cdk/lib/` if the repository lacks them, together with `static-volume-validator.test.ts` to `cdk/test/`, and call `validateReferencedVolumes()` at the end of the entry point, after `app.synth()` and only when `assembly.manifest.missing` is empty, exiting non-zero on failure (snippet in the knowledge base; the checks use AWS SDK v3, so add `@aws-sdk/client-ec2`, `@aws-sdk/client-backup`, `@aws-sdk/client-sts` and `@aws-sdk/credential-providers`, pinned to one version, to the CDK project's dependencies — no aws CLI in the CI image). State in a comment why any dynamic volume of the app is not selected.
>
> ```typescript
> const resources = staticVolumeBackupResources(this, this.stage, '{app}')
> if (resources.length > 0) {
>   backupPlan.addSelection('Selection', { resources, role: this.backupRole })
> }
> ```
>
> Add a `deploy-{app}-backup` CI job like the infra job in Phase 5 (`CDK_STACKS: {app}-backup-$STAGE`). Full rationale in **Persistent Storage Patterns** in the knowledge base.

> **Every public host gets an uptime monitor**, registered by the stack that owns its Route53 record — this one. Add a `createUptimeCheckMonitors()` next to the alias record, one `UptimeCheckMonitorBlock` per host (the FQDN as name, the construct id keyed on the host), gated to the stages confirmed in the prerequisites, with a comment saying when and how the endpoint was verified:
>
> ```typescript
> new UptimeCheckMonitorBlock(this, `uptime-check-monitor-${hostname}`, {
>   monitorName: hostname,
>   monitorUrl: `https://${hostname}{readiness-path}`,
> })
> ```
>
> The block is a thin `cdk.CustomResource` on the account's shared provider; it adds no Lambda, policy or CI variable to this stack. If the repository has no `uptime-check-monitor-block.ts` yet, copy it from the knowledge skill's `templates/` and fill in `DEFAULT_INTEGRATIONS` and `REREGISTER_TRIGGER`. If the account has no `UptimeCheckMonitorProviderBlock` yet, that belongs in the infrastructure repository's account-wide stack, not here — say so rather than adding a per-repository provider. Never copy a construct that brings its own Lambda. Full rules in **Uptime Monitoring** in the knowledge base.

Register in the CDK entry point for each active stage:

```typescript
for (const stage of getStages()) {
  new MyAppInfraStack(app, `{app}-infra-${stage}`, stage, { env })
}
```

If the app needs a database or SMTP, add a shared `{App}InfraAllStack` (outside the stage loop) using `DatabaseBlock` or `SmtpCredentialsBlock`.

---

### Phase 5 — GitLab CI job

```yaml
deploy-{app}-infra:
  extends: .deploy
  parallel:
    matrix:
      - STAGE: [dev, sand, stage, prod]   # trim to active stages only
  variables:
    CDK_STACKS: {app}-infra-$STAGE
  needs:
    - deploy-cluster-infra-all
```

With an all-stack:

```yaml
deploy-{app}-infra-all:
  extends: .deploy
  variables:
    CDK_STACKS: {app}-infra-all
  needs:
    - deploy-cluster-infra-all

deploy-{app}-infra:
  extends: .deploy
  parallel:
    matrix:
      - STAGE: [dev, sand, stage, prod]
  variables:
    CDK_STACKS: {app}-infra-$STAGE
  needs:
    - deploy-{app}-infra-all
```

Add all new jobs to `security-scanning:kics-iac-sast` needs with `optional: true`.

---

### Phase 6 — Validate

1. `npm run lint && npm run build` in `cdk/` — zero errors
2. `dprint check` at repo root — zero format errors
3. `kubectl --dry-run=client apply -k eks/apps/{app-name}/overlays/{app-name}-stage/` — valid output
4. All postBuild variable names use underscores only
5. After the first deploy: each new host has its monitor in Kuvasz. A green deploy does not prove it, since the handler logs and succeeds when Kuvasz is unavailable — check Kuvasz, or the `NOT registered` lines in `/aws/lambda/uptime-check-monitor-provider` (command in **Uptime Monitoring** in the knowledge base)

---

## Adding a Component to an Existing App (Case B)

Use this when Phase 0 determined the change is a **new component of an existing app**, not a new app. The component is folded into the host app — nothing gets its own folder, Kustomization, or stack. The best template is how an existing component (e.g. an MCP/auth proxy sidecar) is already wired in the host app — read it first and mirror it.

**Confirm before editing:**

- [ ] Host app name and its `eks/apps/{host}/` layout
- [ ] The component's container image (ECR repo + tag strategy) and port
- [ ] Which host-app resources it can reuse: ServiceAccount, SecretStore, namespace, IdP/OAuth client, DB, bucket
- [ ] Any new secrets it needs (prefer reusing the host app's existing secret/params)

**Steps:**

1. **Append manifests as extra documents (`---`) to the host app's existing base files** — do **not** create a subfolder:
   - Deployment → `eks/apps/{host}/base/deployment.yaml`
   - Service → `service.yaml`; Ingress → `ingress.yaml`; ExternalSecret → `externalsecret.yaml`
   - `ImageRepository` + `ImagePolicy` → `flux/imagerepository.yaml` / `flux/imagepolicy.yaml`; the `ImageRepository` keeps `provider: aws` and `serviceAccountName: ecr-credentials-sa` (knowledge base → **ImageRepository authenticates to ECR as `ecr-credentials-sa`**)

   These files are already in the host app's `kustomization.yaml`, so **no kustomization change is needed.**
2. **Reuse the host app's ServiceAccount and SecretStore.** Set the component's `serviceAccountName` to the host app's SA; if it needs extra SSM/Secrets params, grant them on the host app's **existing IRSA role** in CDK — don't create a new SA/SecretStore/role. Container name follows `{host}-{component}` (e.g. `{host}-mcp-proxy`), **not** a generic name like `proxy`.
3. **No new `ImageUpdateAutomation`.** The host app's existing repo-wide (Setters) IUA updates the new image-tag marker. Add the component's own `ImageRepository` + `ImagePolicy`; the `$imagepolicy` marker namespace is the **host app's** namespace (`{host}-{stage}`).
4. **Add the component's substitute variables to the host app's Flux Kustomization(s)** (image repo, image tag with the `$imagepolicy` marker, host) — **do not create a new Flux Kustomization CRD.**
5. **Fold CDK into the host app's stacks:** add the Route53 record to the host app's `createAliasRecords()` and, if the component has a public host of its own, its uptime monitor to the host app's `createUptimeCheckMonitors()`, the ECR repo to its `createContainerRepositories()`, and any IRSA grants to its existing role. **No new stack, no `cdk/bin` registration, no new CI deploy jobs.** (Note: some repos keep `createContainerRepositories()` commented out — the ECR repo is then created manually out-of-band; confirm it exists before the first image push, or the Deployment `ErrImagePull`s.)
6. **Reuse existing shared clients/secrets** where semantically appropriate (e.g. an existing OAuth/OIDC client) instead of minting parallel ones. The component lands in the host app's namespace and inherits its overlay labels.
7. **Validate:** `kubectl kustomize eks/apps/{host}/overlays/{host}-{stage}` (component objects appear in the host namespace) and `cdk` lint/build.

---

## Loop Exit Conditions

- ✅ All base manifests present and listed in `kustomization.yaml`
- ✅ With image automation: `flux/imagerepository.yaml`, `flux/imagepolicy.yaml` and `flux/imageupdateautomation.yaml` present, the automation at `interval: 10m`, and every stage's tag variable carrying its `$imagepolicy` marker
- ✅ One overlay per active stage with correct namespace
- ✅ One Flux Kustomization CRD per active stage with `dependsOn: infra-configs`
- ✅ CDK stack instantiated for each active stage
- ✅ Every public host has an `UptimeCheckMonitorBlock` in the stack owning its Route53 record, or a comment saying why a stage is left out
- ✅ CI job added with correct STAGE matrix
- ✅ All new CI jobs wired to `kics-iac-sast` with `optional: true`
- ✅ `npm run lint`, `npm run build`, `dprint check` all pass
- ❌ postBuild variable names contain hyphens → rename to underscores
- ❌ IRSA trust policy namespace/SA name doesn't match manifests → IRSA fails silently
- ❌ Missing `dependsOn: infra-configs` → ESO not ready when Flux applies, secrets won't sync
