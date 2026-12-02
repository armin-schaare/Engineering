# platform-dev

Plan, scaffold and review itemis Platform Service integrations — OIDC and service-to-service auth, the generated client SDK, permissions, and subscriptions.

## Skills

| Skill | Description |
| --- | --- |
| [`/platform-service-integration-planning`](skills/platform-service-integration-planning/SKILL.md) | Produce a pre-integration refactor plan that gets an app's architecture and database schema ready to adopt the itemis Platform Service, before any scaffolding or cloud provisioning. Inventories every place the app owns or mirrors a PS-owned concept (users, organizations, memberships, roles, invitations, profiles) and plans the refactor: local rows keyed by PS ids, the internal tenant id split from the PS organization id, roles as PS-registered FQNs, authorization on PS permissions instead of an in-app stack, and plan and seat state on PS subscriptions. Mandates a Docker-Compose'd PS test loop so RLS and session aftershocks surface on a laptop, not on preview, and emits the decision ADRs the scaffold step reuses. Use before platform-service-integration-scaffold when adopting the Platform Service into an existing app. |
| [`/platform-service-integration-review`](skills/platform-service-integration-review/SKILL.md) | Review an MR/PR or changed files for correct and secure itemis Platform Service integration, on both the end-user OIDC plane and the service-to-service plane. Flags deprecated x-api-key use, secrets reaching the client bundle, missing aud/scope binding, hand-rolled clients instead of the generated SDK, unsafe concurrent token refresh, logout that skips the IdP end_session endpoint, cached session state trusted without re-checking it, apps that mirror PS-owned identity or reimplement its permission engine, runtime code on the admin plane or admin keys in the app environment, permission catalogs no deploy step registers, subscriptions created from the request path, `active` mistaken for access, renewal switches that never reach billing, feature checks that bypass the PS or lack the bridge its stage still needs, broken plan/feature FQNs, MCP endpoints that run their own OAuth server, and Cloud Foundry transport misuse. Use when reviewing a merge request that adds or changes Platform Service integration. |
| [`/platform-service-integration-scaffold`](skills/platform-service-integration-scaffold/SKILL.md) | Scaffold itemis Platform Service integration into an app — install the generated client SDK, wire the end-user OIDC plane (public PKCE client) and/or the machine plane (a least-privilege service identity for the runtime and a separate admin identity for ops scripts, both via private key JWT), automate identity provisioning via the IdP API, delegate Cloud Foundry CUPS/network policy to cloud-foundry-shared-service-consumer, optionally wire subscriptions (deploy-time feature and plan preconfiguration, subscription sync from billing on the service identity, owner seat management, a per-member feature check), and emit or extend the per-app decision ADRs, reusing any the planning skill produced. IdP-agnostic (ZITADEL automated). Use when adding Platform Service integration to a new app, migrating one off the deprecated x-api-key, or letting an app sell plans and let organization owners assign seats. |

## Background Skills

Other skills load these; invoking them as slash commands has no effect.

| Skill | Description |
| --- | --- |
| [`platform-service-integration-knowledge`](skills/platform-service-integration-knowledge/SKILL.md) | Shared knowledge base for integrating the itemis Platform Service into an app — its OAuth2 resource-server contract, the auth planes (end-user OIDC vs service-to-service), the deprecated x-api-key path, the generated client SDK, Cloud Foundry transport topology, IdP service-identity provisioning, and subscriptions (features, plans, subscriptions, seat assignments — FQN naming, who may write what, what the PS enforces and what the app still must; distinct from the LMX-based licensing of the desktop tools), and exposing an app's MCP endpoint to external clients through authsome-mcp-proxy. IdP-agnostic (ZITADEL/Keycloak as examples). Not invoked directly. |

## Other agents

The skills follow the open [Agent Skills](https://agentskills.io) format, so agents other than Claude can use them too. Copy the folders under [`skills/`](skills/) into the skills directory your agent reads: `~/.agents/skills/` is read by Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode. To update, copy them again.

- **Skill names** carry no plugin prefix. Invoke a skill by its bare name, in your agent's own syntax.
- **Dependencies** are not installed for you: copy the skills of the plugins under [Dependencies](#dependencies) as well.
- **Background skills** may be listed like any other skill.

## Dependencies

Installed automatically with this plugin:

- [`sovereign-deploy`](../sovereign-deploy/README.md)
