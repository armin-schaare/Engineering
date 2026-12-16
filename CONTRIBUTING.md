# Contributing <!-- omit in toc -->

- [Request a change](#request-a-change)
- [Where the plugins come from](#where-the-plugins-come-from)
- [Add a plugin by hand](#add-a-plugin-by-hand)
- [Checks](#checks)

## Request a change

Requests for every marketplace of the [`plugin-marketplaces`](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces) group are filed in the [`general`](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general) project, as an issue with its **Marketplace request** template: name the affected plugin or skill. How a request is routed and approved is described in `general`'s [CONTRIBUTING.md](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/general/-/blob/main/CONTRIBUTING.md).

## Where the plugins come from

The eight plugins of this marketplace are delivered from [dev-catalysts](https://github.com/stephaneberle9/dev-catalysts) by [skillship](https://github.com/stephaneberle9/skillship); the README explains it under [Where the plugins come from](README.md#where-the-plugins-come-from). What that means for a change:

- **A file a delivery owns is changed in dev-catalysts, not here.** `.skillship.json` lists those files: the delivered plugins' files, `scripts/plugin-checks/` outside `local/`, and `.gitlab/ci/static-checks.yml`. A delivery also sets its plugins' entries in `.claude-plugin/marketplace.json`. The next delivery stops when one of them was edited here, and offers the edit as a patch for dev-catalysts.
- **A file a delivery seeded is this project's.** `.pre-commit-config.yaml`, `.codespellrc`, `.prettierignore`, `.markdownlint.jsonc` and `.markdownlint-cli2.jsonc` were created by a delivery and are not written again; edit them here. When their template in dev-catalysts changes, the delivery commit carries the change as a patch to apply with `git apply -3`.
- **Everything else is this project's own:** `README.md`, this file, `AGENTS.md`, `CLAUDE.md`, `.gitlab-ci.yml`, and any plugin added by hand.

## Add a plugin by hand

A plugin that is not delivered lives beside the delivered ones, and a delivery leaves it alone:

1. Put it under `plugins/<plugin>/`, with its `.claude-plugin/plugin.json`, a `README.md` and its skills under `skills/<skill>/SKILL.md`. A plugin name that a delivery already uses is refused by the next delivery.
2. Add its entry to `.claude-plugin/marketplace.json`, with `"source": "./plugins/<plugin>"` and the same `description` as its `plugin.json`.
3. Add a row to the *Available Plugins* table of the [README](README.md), with the description copied verbatim, and to *Install by audience* if it serves a new audience.
4. Run the [checks](#checks).

## Checks

Every commit runs through git hooks, and the pipeline runs the same hooks over the whole repository in the job `check:static`: secret detection (gitleaks), spelling (codespell), JSON and YAML formatting (prettier), and the plugin checks under [`scripts/plugin-checks/`](scripts/plugin-checks/README.md), which hold the manifests and the skills to the conventions Claude Code needs. The job `check:secrets` scans the tree for secrets once more.

Activate the hooks once per clone with [prek](https://prek.j178.dev/) (for example `uv tool install prek`), and run them over everything before you push:

```shell
prek install -f
prek run --all-files
```

`-f` replaces a hook that an earlier `pre-commit install` left behind.

- **A word codespell does not know** goes into the `ignore-words-list` of [`.codespellrc`](.codespellrc).
- **A file prettier must not reformat** goes into [`.prettierignore`](.prettierignore). Files under a `templates/` directory are ignored already.
- **Markdown** is linted with `npx --yes markdownlint-cli2 "**/*.md"`, against the rules in `.markdownlint.jsonc`; neither the hooks nor the pipeline run it.
- **A check of this project's own** goes under `scripts/plugin-checks/local/`, which deliveries never write.
