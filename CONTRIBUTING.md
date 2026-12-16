# Contributing <!-- omit in toc -->

Thank you for your interest in contributing to `development`! This document provides guidelines for requesting a change, setting up a development environment, making changes and testing them locally before pushing to GitLab.

- [Requesting a Change](#requesting-a-change)
- [Dev-Setup vs. Normal Installation](#dev-setup-vs-normal-installation)
- [Prerequisites](#prerequisites)
- [Clone the Repository](#clone-the-repository)
- [Register the Marketplace Locally](#register-the-marketplace-locally)
- [Install the Plugins](#install-the-plugins)
- [Test Skills](#test-skills)
- [Repository Layout](#repository-layout)
- [Delivered Plugins](#delivered-plugins)
- [Referencing Skills Across Plugins](#referencing-skills-across-plugins)
- [Contributing Changes](#contributing-changes)
- [Releasing Changes](#releasing-changes)
- [Adding a New Plugin](#adding-a-new-plugin)
- [Back to Normal Installation](#back-to-normal-installation)

## Requesting a Change

Requests for every marketplace of the [`plugin-marketplaces`](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces) group are filed in the [`general`](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general) project, as an issue with its **Marketplace request** template: name the affected plugin or skill. How a request is routed and approved is described in `general`'s [CONTRIBUTING.md](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general/-/blob/main/CONTRIBUTING.md).

## Dev-Setup vs. Normal Installation

The normal installation (described in the [README](README.md)) fetches the marketplace directly from GitLab. Claude Code clones the repository into an internal cache directory (`~/.claude/plugins/`) and serves the plugins from there until it updates them.

> [!WARNING]
> With normal installation, local edits have no effect until they are pushed
> to `main`.

The dev-setup creates a dedicated local clone of the repository and configures Claude Code to read the marketplace directly from that clone instead of its internal cache. Every change to skills, configuration files, or prompts takes effect immediately — no commit or push required.

The dev-setup is Claude Code's. To try a skill in another agent, copy it from your clone into that agent's skills directory, as the README describes under [Other agents](README.md#other-agents), and copy again after each edit.

## Prerequisites

- [Git](https://git-scm.com/)
- [VS Code](https://code.visualstudio.com/) with the [Claude Code for VS Code Extension](https://marketplace.visualstudio.com/items?itemName=anthropic.claude-code)
- or alternatively [Claude Desktop](https://claude.ai/download) (includes Claude Code as a CLI)
- [prek](https://prek.j178.dev/) for the git hooks, for example `uv tool install prek` (see [Contributing Changes](#contributing-changes))

## Clone the Repository

Choose a folder of your choice for the clone — e.g., `~/code` (Linux/macOS) or `C:\dev` (Windows). Open a terminal and run:

```bash
cd ~/code   # adjust to your folder
git clone git@gitlab.com:itemis/itemis-ai/plugin-marketplaces/development.git
cd development
```

> [!TIP]
> The command above uses SSH, which is the recommended default — it avoids repeated credential prompts once your [SSH key](https://docs.gitlab.com/user/ssh/) is set up. If you prefer HTTPS, clone with `git clone https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/development.git` instead.

## Register the Marketplace Locally

The next step happens inside Claude Code — that can be the VS Code extension, the Claude Code CLI, or the Code tab in Claude Desktop.

If the marketplace is already installed from GitLab, remove it first:

> [!WARNING]
> Removing the marketplace also uninstalls any plugins installed from it.

```text
/plugin marketplace remove development
```

Then register your local clone as the marketplace source — adjust the path if you cloned elsewhere:

```text
/plugin marketplace add ~/code/development
```

Keep the `general` marketplace added: plugins of this one depend on `git-essentials@general`.

## Install the Plugins

Install the plugin you are working on; its dependencies install automatically:

```text
/plugin install <plugin>@development
```

## Test Skills

Skills are callable in Claude Code as `/<plugin>:<skill>`, e.g. `/dev-essentials:renovate-onboarding`, or by their bare name (`/renovate-onboarding`) while no other installed plugin has a skill of that name.

Because Claude Code reads the marketplace directly from your local clone, changes to skills and configuration take effect immediately.

> [!TIP]
> After editing a skill, just invoke the slash command again — no restart or
> reinstall needed.

A delivered skill is changed in its source, not here (see [Delivered Plugins](#delivered-plugins)); try the change in this clone, then carry it over.

## Repository Layout

The repository is a multi-plugin marketplace. [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) lists the plugins, and each plugin lives in its own directory under `plugins/`:

```text
plugins/<plugin>/
├── .claude-plugin/plugin.json   # name, description, dependencies
├── README.md                    # what the plugin is for, its Skills table
├── CONNECTORS.md                # only if the plugin has connectors
├── .mcp.json                    # only if the plugin bundles MCP servers
└── skills/
    ├── <skill>/SKILL.md
    └── shared-material/         # optional: material shared by this plugin's skills
```

[`AGENTS.md`](AGENTS.md) at the repository root holds the instructions for agents working in this repository, whichever agent that is; `CLAUDE.md` only imports it, so add a rule to `AGENTS.md`.

`dev-essentials` depends on `git-essentials` of the `general` marketplace, every other plugin depends on `dev-essentials`, and `platform-dev` depends on `sovereign-deploy`, which in turn brings both along.

## Delivered Plugins

The eight plugins of this marketplace are delivered from [dev-catalysts](https://github.com/stephaneberle9/dev-catalysts) by [skillship](https://github.com/stephaneberle9/skillship), a tool that delivers a selection of skills with their dependencies to a target repository; the README explains it under [Where the plugins come from](README.md#where-the-plugins-come-from). What that means for a change:

- **A file a delivery owns is changed in dev-catalysts, not here.** `.skillship.json` lists those files: the delivered plugins' files, `scripts/plugin-checks/` outside `local/`, and `.gitlab/ci/static-checks.yml`. A delivery also sets its plugins' entries in `.claude-plugin/marketplace.json`. The next delivery stops when one of them was edited here, and offers the edit as a patch for dev-catalysts.
- **A file a delivery seeded is this project's.** `.pre-commit-config.yaml`, `.codespellrc`, `.prettierignore`, `.markdownlint.jsonc` and `.markdownlint-cli2.jsonc` were created by a delivery and are not written again; edit them here. When their template in dev-catalysts changes, the delivery commit carries the change as a patch, to apply with `git apply -3`.
- **Everything else is this project's own:** `README.md`, this file, `AGENTS.md`, `CLAUDE.md`, `.gitlab-ci.yml`, and any plugin added by hand.

## Referencing Skills Across Plugins

Claude Code caches each installed plugin on its own and rejects any path that resolves outside the plugin root. A `../` link that crosses into another plugin's directory resolves in this repository but is dead for every user who installed the plugin.

- **Within a plugin**, skills link each other by relative path (`../<sibling-skill>/…`) and share material through the plugin's own `skills/shared-material/`.
- **Across plugins**, refer to the other skill **by name** — e.g. "the `renovate-knowledge` skill (`dev-essentials` plugin)" — and declare the providing plugin in the consuming plugin's `plugin.json` `dependencies`, so installing the consumer installs the provider. A plugin of the `general` marketplace is declared as `<plugin>@general`.
- **Against the dependency direction** — a provider mentioning a consumer — phrase the reference conditionally ("…, from the `platform-dev` plugin when installed"), since nothing guarantees the consumer is there.

Never link with `../` across plugins. If several plugins need the same material, move it to where all its consumers live, or make it a skill in a plugin they all depend on.

## Contributing Changes

**With write access to this repository:**

1. Create a feature branch (e.g. `feat/my-change`) directly in the repo
2. Make commits on that branch
3. Open a Merge Request targeting `main`
4. Have the MR reviewed, approved, and merged

**Without write access:**

Fork the repository and follow the same procedure as above.

Every MR and every push to `main` runs the checks; the MR can only be merged when they pass. The job `check:static` runs the git hooks over the whole repository: secret detection (gitleaks), spelling (codespell), JSON and YAML formatting (prettier), and the plugin checks under [`scripts/plugin-checks/`](scripts/plugin-checks/README.md), which hold the manifests and the skills to the conventions Claude Code needs. The job `check:secrets` scans the tree for secrets once more. To run the hooks before each commit as well, activate them once per clone, and run them over everything before you push:

```bash
prek install -f
prek run --all-files
```

`-f` replaces a hook that an earlier `pre-commit install` left behind.

- **A word codespell does not know** goes into the `ignore-words-list` of [`.codespellrc`](.codespellrc).
- **A file prettier must not reformat** goes into [`.prettierignore`](.prettierignore). Files under a `templates/` directory are ignored already.
- **Markdown** is linted with `npx --yes markdownlint-cli2 "**/*.md"`, against the rules in `.markdownlint.jsonc`; neither the hooks nor the pipeline run it.
- **A check of this project's own** goes under `scripts/plugin-checks/local/`, which deliveries never write.

## Releasing Changes

`main` is the release branch: users only ever receive states of `main`. Two release modes are supported, on Claude Code as well as in Claude on the web and in Claude Desktop:

- **Continuous release** — every merge to `main` reaches users automatically. This is the recommended mode.
- **Selective release** — `main` can move on, and only the states picked by a manual update or sync are released.

The mode is chosen by the same switch on both sides — automatic updating on or off — set by whoever added the marketplace: each user for their own Claude Code or claude.ai account, or an admin for the whole organization.

| | Claude Code | Claude (web and Desktop) |
| --- | --- | --- |
| **Continuous release** | Turn auto-update on: `/plugin` → **Marketplaces** → **development** → **Enable auto-update** (or an admin sets `"autoUpdate": true` for the marketplace in managed settings). Each merge to `main` is then picked up within the next session. | Turn **Sync automatically** on for the marketplace (personal: **Plugins** in the left sidebar → **Add** → **Manage marketplaces** → **⋮**; organization: **Organization settings** → **Plugins** → **Marketplaces**). Each merge to `main` syncs. |
| **Selective release** | Leave auto-update off and run `/plugin marketplace update development` when `main` holds a state worth taking. | Turn **Sync automatically** off and select **Check for updates** (personal) or **Re-sync** (organization) when `main` holds a state worth releasing. |

In both modes, `plugin.json` and `marketplace.json` carry no `version`: Claude Code then versions the plugins by commit SHA, and claude.ai never reads `version` to decide what to ship. Each delivery from dev-catalysts is a commit to `main`, so it is a release.

> [!NOTE]
> A `version` in `plugin.json` (never in `marketplace.json`) is optional on top of either mode. It gives releases readable names instead of commit SHAs, and gives the publisher a gate in Claude Code: users, auto-update included, receive nothing new until the version is bumped, so commits between two bumps never reach them. It has no such effect in Claude on the web and in Claude Desktop, which display the `version` but keep showing the last one while shipping newer commits — so bump it with every release, or the number shown there is wrong. A delivery keeps a `version` set here and raises its patch number whenever the plugin's files change.

## Adding a New Plugin

Each plugin is an independent bundle of skills for one audience. A plugin that is not delivered lives beside the delivered ones, and a delivery leaves it alone. Once its MR is merged, it appears in the marketplace and users can install it with `/plugin install <plugin>@development`.

1. Create a new directory under `plugins/` with `.claude-plugin/plugin.json` and `README.md`. In `plugin.json`, list in `dependencies` `dev-essentials` plus every plugin whose skills the new plugin's skills refer to by name. A plugin name that a delivery already uses is refused by the next delivery.
2. Add an entry in [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json), with `"source": "./plugins/<plugin>"` and the same `description` as `plugin.json`.
3. Add a row to the *Available Plugins* table of the [README](README.md), with the description copied verbatim from `plugin.json`, and to *Install by audience* if it serves a new audience.
4. Run the checks from [Contributing Changes](#contributing-changes), then open the MR.

## Back to Normal Installation

To switch back to installing from GitLab, remove the local marketplace and replace it with the remote source:

```text
/plugin marketplace remove development
/plugin marketplace add https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/development.git
/plugin install <plugin>@development
```
