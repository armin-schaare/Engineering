# AGENTS.md

The `development` marketplace of itemis: Claude plugins for developers. The skills follow the [Agent Skills](https://agentskills.io) format; the repo is a Claude plugin marketplace (`.claude-plugin/marketplace.json`) with one plugin per directory under `plugins/`.

## Working in this repo

- **Where the plugins come from, adding a plugin, the checks:** [CONTRIBUTING.md](CONTRIBUTING.md).
- **Never edit a file a delivery owns** (listed in `.skillship.json`): the delivered plugins, their `marketplace.json` entries, `scripts/plugin-checks/` outside `local/` and `.gitlab/ci/static-checks.yml`. Their source is [dev-catalysts](https://github.com/stephaneberle9/dev-catalysts); a request for a change goes to the `general` project, as CONTRIBUTING.md describes.
- **Before handing work over, run the checks** and fix what they report: `prek run --all-files`, or without prek `uv run --no-project --with pyyaml python scripts/plugin-checks/run-plugin-checks.py`; and `npx --yes markdownlint-cli2 "**/*.md"`.
- **Never link from one plugin into another with `../`.** Refer to the other skill by name and declare the plugin in `dependencies`; a plugin of the `general` marketplace is declared as `<plugin>@general`.
- **Keep the three renders of a plugin description identical:** `plugin.json`, `marketplace.json` and the Available Plugins table of the README.
