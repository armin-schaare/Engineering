# Development <!-- omit in toc -->

The `development` plugin marketplace of itemis AG for [Claude Code](https://claude.com/product/claude-code): plugins for developers. Its sibling, the [`general`](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general) marketplace, holds the plugins for every itemis affiliate, developer or not; some plugins of this marketplace depend on plugins of that one.

- [Available Plugins](#available-plugins)
- [Installation in Claude Code](#installation-in-claude-code)
  - [Install by audience](#install-by-audience)
  - [Updates](#updates)
- [Other agents](#other-agents)
- [Invoking skills](#invoking-skills)
- [Where the plugins come from](#where-the-plugins-come-from)
- [Earlier content](#earlier-content)
- [Contributing](#contributing)

## Available Plugins

| Plugin | Description | Documentation |
| --- | --- | --- |
| `dev-essentials` | Developer essentials that are useful on their own and that other plugins may build on — a self-hosted Renovate runner with repository onboarding and config audits, and live third-party API docs. | [README](plugins/dev-essentials/README.md) |
| `dev-machine-gears` | Keep a developer workstation in shape — Docker without Docker Desktop on Windows/WSL2, PowerShell launchers for Compose stacks, disk-space reclaim, and a baseline Python/uv setup. | [README](plugins/dev-machine-gears/README.md) |
| `sovereign-deploy` | Deploy to European sovereign infrastructure — STACKIT (Postgres Flex, Object Storage, Vault), Cloud Foundry apps, services, domains and user onboarding, bunny.net static sites, custom-domain DNS, and the bundled ZITADEL admin MCP. | [README](plugins/sovereign-deploy/README.md) |
| `aws-deploy` | Scaffold and review EKS workloads deployed with AWS CDK — workload manifests, Flux, External Secrets, IRSA, SSM parameters and CI wiring. | [README](plugins/aws-deploy/README.md) |
| `platform-dev` | Plan, scaffold and review itemis Platform Service integrations — OIDC and service-to-service auth, the generated client SDK, permissions, and subscriptions. | [README](plugins/platform-dev/README.md) |
| `python-dev` | Python application, library and MCP server development — project scaffold, baseline audit, and refactor verification. | [README](plugins/python-dev/README.md) |
| `rust-dev` | Maintain a Rust ecosystem — cascading CI image, toolchain, advisory and dependency refreshes across shared crates. | [README](plugins/rust-dev/README.md) |
| `agentic-dev` | Agentic maintenance — backlog triage, parallel worker dispatch and round close-out in the maintainer's judgment, Renovate merge sweeps, and audits that surface workflows worth automating. | [README](plugins/agentic-dev/README.md) |

## Installation in Claude Code

For Codex and other agents, see [Other agents](#other-agents).

This marketplace and `general` are part of itemis' Claude Team plan, where their plugins can be installed without further setup. To add this one by hand, add `general` as well, because plugins of this marketplace depend on a plugin of that one. Register both from within a Claude Code session, with an account that can clone the two projects:

```shell
/plugin marketplace add https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general.git
/plugin marketplace add https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/development.git
```

Then install the plugins you need with `/plugin install <plugin>@development`. Dependencies install automatically: every plugin but `platform-dev` depends on `dev-essentials`, which depends on `git-essentials` of the `general` marketplace, and `platform-dev` depends on `sovereign-deploy`, so installing a plugin always brings along the plugins its skills build on.

### Install by audience

| If you … | Install |
| --- | --- |
| keep dependencies current with Renovate, or look up third-party API docs | `/plugin install dev-essentials@development` |
| set up or repair a developer workstation | `/plugin install dev-machine-gears@development` |
| deploy to STACKIT, Cloud Foundry or bunny.net, or administer ZITADEL | `/plugin install sovereign-deploy@development` |
| deploy workloads to EKS with AWS CDK | `/plugin install aws-deploy@development` |
| integrate an application with the itemis Platform Service | `/plugin install platform-dev@development` |
| build a Python application, library or MCP server | `/plugin install python-dev@development` |
| maintain a family of Rust crates and services | `/plugin install rust-dev@development` |
| maintain a project with agents: triage, dispatch, Renovate sweeps | `/plugin install agentic-dev@development` |

### Updates

To pick up the latest changes, update the marketplace from within a Claude Code session:

```shell
/plugin marketplace update development
```

To get updates automatically instead, open `/plugin` → **Marketplaces**, select **development**, and choose **Enable auto-update**.

## Other agents

The skills follow the open [Agent Skills](https://agentskills.io) format, so agents other than Claude can use them.

**Codex** reads this project as a plugin marketplace:

```shell
codex plugin marketplace add https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/development.git
codex plugin add <plugin>@development
```

To update, run `codex plugin marketplace upgrade development`. Codex does not install dependencies, and it cannot see `git-essentials` in the `general` marketplace at present ([general#1](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general/-/work_items/1)), so take that plugin's skills by the next route.

**Any agent with a skills directory** can take the skills of a plugin, and of the plugins it depends on, from a clone. `~/.agents/skills/` is read by Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode:

```shell
git clone https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/development.git
cp -r development/plugins/<plugin>/skills/* ~/.agents/skills/
```

To update, run `git pull` in the clone and copy again. Outside Claude Code, a few things work differently:

- **Dependencies** are not installed for you: add the plugins a plugin depends on yourself (see the dependency chain under [Installation in Claude Code](#installation-in-claude-code)).
- **Skill names** carry no plugin prefix. Invoke a skill by its bare name, in your agent's own syntax: `$renovate-onboarding` in Codex, `/renovate-onboarding` in most others.
- **Background skills** may be listed like any other skill.
- **MCP servers** from a plugin's `.mcp.json` have to be added to your agent's own MCP configuration.

## Invoking skills

Claude Code namespaces every skill by its plugin, so a skill is invoked as `/<plugin>:<skill>` — for example `/dev-essentials:renovate-onboarding`. The bare name (`/renovate-onboarding`) works as well as long as no other installed plugin has a skill of the same name. Context-activated skills also trigger on their own when a request matches their description. Other agents know no plugin namespace and invoke a skill by its bare name (see [Other agents](#other-agents)).

## Where the plugins come from

Plugins are either delivered or added here by hand:

- **Delivered plugins** are written in another repository and committed here by [skillship](https://github.com/stephaneberle9/skillship), a tool that delivers a selection of skills with their dependencies to a target repository. The file `.skillship.json` at the root records, for each delivery, its source revision and the files it owns. Change such a file in its source repository, not here: the next delivery stops when a delivered file was edited in this repository, and offers the edit as a patch for the source. All eight plugins are delivered from [dev-catalysts](https://github.com/stephaneberle9/dev-catalysts).
- **Plugins added by hand** live beside them under `plugins/`, with an entry of their own in `.claude-plugin/marketplace.json`. A delivery changes only the entries of the plugins it delivers and writes no other plugin's files.

Requests for a change are filed in the [`general`](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general) project, with its **Marketplace request** template.

## Earlier content

The branch `backup-main` holds this repository as it was before the first delivery, including the plugins `git` and `review`. What becomes of them is tracked in the issues of this repository.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to request a change, which files are delivered and which are this project's, adding a plugin by hand, and the checks.
