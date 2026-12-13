# Plugin checks

Automated checks for this plugin repository. They run as the `plugin-checks` hook of
`.pre-commit-config.yaml`, with [prek](https://prek.j178.dev/): in CI on every pull or merge
request and on every push to the default branch (the static-checks job), and before every
local commit once the hook is active. Activate it once per clone with:

```sh
prek install -f
```

`-f` replaces a hook that an earlier `pre-commit install` left behind.

## Without prek: a `.githooks/pre-commit` script

A repository whose owner keeps hook scripts of their own in `.githooks/` instead runs
neither prek's hook nor its CI job: `core.hooksPath` makes git ignore what `prek install`
writes into `.git/hooks/`. There the script must call the runner itself, and a CI job of
the repository's own must run it too, as `python scripts/plugin-checks/run-plugin-checks.py`
with PyYAML installed. The `claude-plugin-knowledge` skill ships such a script
(`templates/githooks/pre-commit`); its core is:

```sh
#!/bin/sh
root=$(git rev-parse --show-toplevel) || exit 1
runner="$root/scripts/plugin-checks/run-plugin-checks.py"
if command -v uv >/dev/null 2>&1; then
  exec uv run --quiet --no-project --with pyyaml python "$runner"
fi
exec python3 "$runner"   # needs PyYAML installed
```

Commit it executable and activate it once per clone:

```sh
git add --chmod=+x .githooks/pre-commit
git config core.hooksPath .githooks
```

A script that already runs other checks calls the runner as one more line and keeps its
exit status, for example `uv run --quiet --no-project --with pyyaml python
scripts/plugin-checks/run-plugin-checks.py || exit 1`. If the repository also has a
`.pre-commit-config.yaml`, end the script with `prek run` and leave the `plugin-checks`
hook out of that file, so the checks do not run twice.

## Without prek: husky or lefthook

A repository on another hook runner keeps it. The plugin checks are one command, which
goes where that runner keeps its checks, and into a CI job of the repository's own:

```sh
uv run --quiet --no-project --with pyyaml python scripts/plugin-checks/run-plugin-checks.py
```

Under husky, add it as a line of `.husky/pre-commit` ending in `|| exit 1`; under
lefthook, as a job of `pre-commit` in `lefthook.yml`. The `plugin-checks` hook of
`.pre-commit-config.yaml` and the static-checks job need prek and have no other form.

## By hand

Run them by hand from the repository root (PyYAML is the only dependency):

```sh
uv run --no-project --with pyyaml python scripts/plugin-checks/run-plugin-checks.py
uv run --no-project --with pyyaml python scripts/plugin-checks/run-plugin-checks.py --base origin/main
```

`--base` adds the version policy against the target branch. In CI the prek hook of
`.pre-commit-config.yaml` runs the same script, and in a pull or merge request pipeline
it finds and fetches the target branch itself (`GITHUB_BASE_REF`,
`CI_MERGE_REQUEST_TARGET_BRANCH_NAME`).

## What they check

| Check | Finds |
| --- | --- |
| `check-skill-frontmatter.py` | Frontmatter that Claude Code drops silently or the claude.ai marketplace sync refuses, and breaches of the house rules for skills, agents and commands |
| `check-skill-crossrefs.py` | Drift between skills: dead links, byte-identical copies, drifted declared copies, stale templates, skills missing from a README, links leaving their plugin, undeclared plugin dependencies, and skill dependencies (`metadata.requires`) that do not match what the skill's files rely on. `--write-requires` adds the missing ones |
| `check-plugin-manifests.py` | Broken `marketplace.json` or `plugin.json`, a `version` in `marketplace.json`, unlisted plugin directories, and — with `--base` — a versioned plugin changed without a version bump |
| `check-secrets.py` | Credentials in tracked files |
| `check-confidential-names.py` | Names of projects, organizations and domains the skills' readers cannot see (in clear text, or as keyed hashes for names that must not be written down), and issue or merge request references outside the allowed public projects, all from `local/confidential-names.json`; passes without that file |

## Do not edit the shared checks

Every file in this directory except `local/` comes from the `claude-plugin-knowledge` skill of
the skill-crafting plugin and is kept byte-identical to it. `/claude-plugin-audit` reports a
copy that differs and updates it. A local edit is overwritten by that update; a rule that is
wrong belongs fixed in the skill.

## This repository's own checks: `local/`

- **`local/check-*.py`** — a check only this repository needs. The runner calls each with the
  repository root as its only argument, plus `--base REF` when given; it fails by exiting
  non-zero.
- **`local/confidential-names.json`** — what `check-confidential-names.py` looks for: the
  names that must not appear in shipped skills (`deny`, case-insensitive regular expressions),
  the public projects whose issues the skills may cite (`allowed-refs`), what is scanned
  (`paths`, `exempt`), and where the rule is explained (`rules`):

  ```json
  {
    "rules": "AGENTS.md, *Customer-neutral content*",
    "paths": ["plugins"],
    "exempt": ["plugins/internal-only"],
    "deny": ["acme", "widget(?!s)"],
    "allowed-refs": ["fluxcd/flux2"]
  }
  ```

  A name that must not be written down even here, such as a client of a firm whose client
  list is confidential, goes into `deny-hmac` as a keyed hash instead: the key stays out of
  the repository (`CONFIDENTIAL_NAMES_KEY`, or a file named by
  `CONFIDENTIAL_NAMES_KEY_FILE`; in CI a secret), the clear list stays with the key, and
  `check-confidential-names.py --hash-names <list>` prints the hashes to paste. Without
  the key the hashed names are skipped locally and fail the check in CI. Where the clear
  list's path is in `CONFIDENTIAL_NAMES_LIST_FILE`, a `deny-hmac` out of step with it
  fails as `STALE`, and `--hash-names` reads it without an argument; a repository without
  `deny-hmac` ignores both variables, and a second list gets variables of its own
  (`hmac-key-env`, `hmac-list-env`). `--config <file>`
  lets a repository that is not a plugin repository keep the file elsewhere,
  `"paths": "tracked"` scans every file git tracks there, and `"refs": false` turns off
  the `REF` findings.

- **`local/copies.json`** — files kept as copies on purpose, where a shared file or a plugin
  dependency cannot reach the consumer (for example a packager that bundles one skill folder on
  its own). `check-skill-crossrefs.py` then stops reporting them as `CLONE` and instead fails
  when a copy differs from its original:

  ```json
  {
    "copies": [
      {
        "original": "plugins/a/skills/x/references/f.md",
        "copies": ["plugins/b/skills/y/references/f.md"],
        "reason": "Packager Z bundles one skill folder on its own"
      }
    ]
  }
  ```

  Its `templates` list names the files of this repository that were made from a template of
  one of its skills, which `check-skill-crossrefs.py` reports as `STALE` once they differ from
  that template. A repository file that only
  shares a template's name is compared with nothing. `"extends": true` lets the copy add lines
  below the template, as `.pre-commit-config.yaml` does:

  ```json
  {
    "templates": [
      {
        "template": "plugins/a/skills/x/templates/pre-commit-config.yaml",
        "copy": ".pre-commit-config.yaml",
        "extends": true
      }
    ]
  }
  ```

## Where drift from a template is caught

A file made from a skill's template is checked in one of two places:

- **In the repository that holds the template**, by these plugin checks:
  `check-skill-crossrefs.py` compares each file with its template and reports a `STALE`
  finding when they differ. It compares only the pairs declared under `templates` in
  `local/copies.json`.
- **In a repository that [skillship](https://github.com/stephaneberle9/skillship) delivers the
  skills to**, by skillship at its next delivery. skillship creates a `.skillship.json` at the
  root of that repository and records in it each file it delivered, with the file's ownership.

| Repository | Checked files | Ownership | Checked by | When drift is found |
| --- | --- | --- | --- | --- |
| The one holding the templates | Those declared under `templates` in `local/copies.json` | None: not delivered | `check-skill-crossrefs.py`, at every commit and in CI | A `STALE` finding fails the checks until file and template match |
| A delivery target | The delivered plugins with every file they contain, `scripts/plugin-checks/` except `local/`, `.gitlab/ci/static-checks.yml` | Owned | skillship, at the next delivery | The delivery stops; `skillship drift` offers the recipient's edit as a patch for the source |
| A delivery target | `.pre-commit-config.yaml`, `.github/workflows/run-static-checks.yml` | Seeded | skillship, at the next delivery | The delivery does not stop, because the recipient may change them. When a template has changed, the delivery announces the newer version as a patch and does not apply it |
| A delivery target | `.gitlab-ci.yml` | Seeded: generated, when none existed | skillship, at the next delivery | The delivery does not stop. When the file does not include a delivered CI job file, the delivery says which `include:` lines to add |
| Either | `local/` | None: the repository's own | Nothing | — |
