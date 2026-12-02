# aws-deploy

Scaffold and review EKS workloads deployed with AWS CDK — workload manifests, Flux, External Secrets, IRSA, SSM parameters and CI wiring.

## Skills

| Skill | Description |
| --- | --- |
| [`/eks-cdk-workload-review`](skills/eks-cdk-workload-review/SKILL.md) | Review a contribution (MR/PR or changed files) to an EKS CDK application for compliance with architectural conventions, best practices, and platform requirements. Checks that the change is correctly modeled — a brand-new app vs. a component folded into an existing app — and covers the EKS workload manifests (naming, Flux config, ESO setup) and the CDK infrastructure stack (IRSA, SSM parameters, uptime monitors, CI wiring). Use when reviewing a merge request that adds or modifies an EKS workload or its CDK infrastructure. |
| [`/eks-cdk-workload-scaffold`](skills/eks-cdk-workload-scaffold/SKILL.md) | Scaffold an EKS CDK application, or a new component of an existing one. First classifies whether the change is a brand-new independent app (own folder, Flux Kustomization, namespace, CDK stack, CI jobs) or a component (pod/container/sidecar) that folds into an existing app (manifests appended to the host app's base files, reusing its ServiceAccount/SecretStore/stacks) — then generates the right shape: Kubernetes workload manifests (Deployment/StatefulSet, Service, Ingress, ServiceAccount, SecretStore, ExternalSecret, Kustomize overlays, Flux Kustomization CRDs) and the supporting CDK infrastructure (IRSA role, SSM parameters, Route53 DNS record, uptime monitor). Use when onboarding a new service or adding a workload to an EKS cluster managed by Flux and CDK. |

## Background Skills

Other skills load these; invoking them as slash commands has no effect.

| Skill | Description |
| --- | --- |
| [`eks-cdk-workload-knowledge`](skills/eks-cdk-workload-knowledge/SKILL.md) | Shared architectural knowledge base for EKS workload and CDK infrastructure applications. Covers naming conventions, manifest patterns, Flux CD configuration, External Secrets Operator (ESO) setup, AWS CDK stack structure, uptime monitoring, and CI/CD wiring. Not invoked directly. |

## Other agents

The skills follow the open [Agent Skills](https://agentskills.io) format, so agents other than Claude can use them too. Copy the folders under [`skills/`](skills/) into the skills directory your agent reads: `~/.agents/skills/` is read by Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode. To update, copy them again.

- **Skill names** carry no plugin prefix. Invoke a skill by its bare name, in your agent's own syntax.
- **Dependencies** are not installed for you: copy the skills of the plugins under [Dependencies](#dependencies) as well.
- **Background skills** may be listed like any other skill.

## Dependencies

Installed automatically with this plugin:

- [`dev-essentials`](../dev-essentials/README.md)
