---
name: python-project-knowledge
description: >-
  Reference for Python projects built with uv, of three kinds — application, library and
  MCP (Model Context Protocol) server: the common baseline (pyproject.toml with hatchling,
  the version from git tags, dev and test dependency groups, ruff, ty, pytest with
  coverage; src layout; the Python git hooks on top of the git-hooks-setup baseline;
  GitHub Actions for static checks, tests, tests against the dependency floors and a PyPI
  publish gated on them; repository files; release flow), what each kind adds, which
  deviations are a project's own, the canonical structure of README and CONTRIBUTING per
  kind, and the templates and doc snippets all of it is written from. Not invoked
  directly.
user-invocable: false
metadata:
  requires: >-
    git-essentials:git-hooks-knowledge
---

# Python Project Knowledge Base

What a Python project built with `uv` contains, for each of three kinds: the
baseline a new project is created with and an existing one is held against.
Each item says what is required; *Deviations that are the project's own* at the
end says what is not judged.

| Part | Holds |
| --- | --- |
| This file | The baseline: what every kind has, and what each kind adds |
| [`references/docs-structure.md`](references/docs-structure.md) | The structure of `README.md` and `CONTRIBUTING.md` per kind, and the snippet behind each section |
| `templates/` | The files a project is written from: `pyproject.toml`, the Python hooks, `.gitignore`, `.gitattributes`, an application's `cli.py`, the workflows, and the doc snippets under `readme/` and `contributing/` |

Derived on 2026-12-01 from one project of each kind that share a toolchain, and
from the release workflows of a library published to PyPI. Where those projects
differed by accident (a line length, a test-tool floor), the baseline takes the
newer form.

## The three kinds

| Kind | What it is | How to recognize an existing one |
| --- | --- | --- |
| **Library** | A package other code imports | No `[project.scripts]` |
| **MCP server** | A Model Context Protocol server, started by an MCP client | `[project.scripts]` and a dependency on `fastmcp` or `mcp` |
| **Application** | A program a person or a service manager runs: a command-line tool, a daemon, a web service | `[project.scripts]`, and no MCP dependency |

A library that also ships a small command is still a library. When the signals
disagree, ask.

## What every kind has

### Layout

```text
[repo]/
├── .gitattributes
├── .gitignore
├── .pre-commit-config.yaml
├── .github/workflows/     run-static-checks.yml, run-tests.yml (GitHub)
├── CONTRIBUTING.md
├── LICENSE
├── README.md
├── pyproject.toml
├── uv.lock
├── src/[package]/         __init__.py, py.typed
└── tests/                 __init__.py, conftest.py, test_*.py
```

- **`src/` layout**, one import package named after the distribution with
  underscores for hyphens.
- **`py.typed`** (empty) in the package, in every kind: the code is typed and
  checked with ty, and the marker costs nothing where nobody imports the package.
- **Flat `tests/`** with `__init__.py` and `conftest.py`.
- **`uv.lock` is committed.** No `.python-version`: `requires-python` states the
  floor, and CI names the version it tests.
- No `requirements.txt`, `setup.py`, `setup.cfg`, `pytest.ini`, `tox.ini` or
  `Makefile`: `pyproject.toml` configures every tool, and the commands are
  `uv run …`.

> [!WARNING]
> A `pytest.ini` wins over `[tool.pytest.ini_options]` in `pyproject.toml` even
> when it holds no usable section. One written with the header `[tool:pytest]`,
> which pytest reads only from `setup.cfg`, therefore switches off both
> configurations at once, a coverage gate included (per pytest's documented
> precedence; seen in one MCP server, 2026-12-01). Any `pytest.ini` beside a
> configured `pyproject.toml` is a finding.

### `pyproject.toml`

[`templates/pyproject.toml`](templates/pyproject.toml) is what a new project gets. The
table below is what an existing project is judged by; a line of the template that no row
names (`minversion`, the hatch `exclude` lists, `Development Status`) is not a finding
where it is missing:

| Area | Baseline | Why |
| --- | --- | --- |
| Build | `hatchling` with `uv-dynamic-versioning`; `dynamic = ["version"]`, `[tool.hatch.version] source = "uv-dynamic-versioning"`, `vcs = "git"`, `style = "pep440"`, `fallback-version = "0.0.0"`, all under `[tool.uv-dynamic-versioning]` with `enable = true` | The version comes from the git tag, so a release is a tag and nothing in the tree is bumped. The fallback lets a tree without git metadata, such as a source archive, still build; a checkout without any tag builds without it (verified 2026-12-01: `0.0.0.post82.dev0+<sha>`) |
| Metadata | `name`, `description`, `readme`, `authors`, `license`, `classifiers`, `requires-python` | |
| Closed source | `license = { text = "Proprietary" }` and the classifiers `License :: Other/Proprietary License` and `Private :: Do Not Upload` | PyPI rejects an upload carrying a `Private ::` classifier, so a closed-source package cannot be published by accident |
| Python versions | A `Programming Language :: Python :: 3.X` classifier for the `requires-python` floor; a library adds one per further minor version it supports. No upper cap in `requires-python` | Which later versions a project supports cannot be read from the repository, so a missing newer classifier is never a finding |
| Dependencies | Every runtime dependency has a floor (`name>=X.Y`), unless a comment at the place says why not, or `[tool.uv.sources]` takes it from git or a path. The value of a floor or cap is the project's own, and the floors of the `dev` and `test` tools are not judged | A bare name promises that every release ever made works. The floor is also what `run-tests-lowest.yml` tests |
| Groups | `[dependency-groups]` `dev` (`prek`, `ruff`, `ty`) and `test` (`pytest`, `pytest-cov`, `pytest-timeout`, and `pytest-asyncio` with async code); `[tool.uv] default-groups = ["dev", "test"]`; no extras for development tools | `uv sync` installs both. The split lets `run-tests-lowest.yml` install the test tools without the linters |
| Ruff | `line-length = 120`; `extend-select = ["I", "UP"]`; `per-file-ignores` for `__init__.py` (`F401`, `I001`, `RUF013`) | Import sorting and syntax upgrades on top of ruff's defaults |
| ty | No `[tool.ty]` section; ty runs on its defaults | |
| codespell | `[tool.codespell] skip = "*.lock,pyproject.toml"` | The hook reads its settings from here |
| pytest | `testpaths = ["tests"]`, `pythonpath = ["src"]`, `addopts` with `-ra --strict-markers --strict-config --cov=[package] --cov-report=term-missing --cov-report=html`; `asyncio_mode = "auto"` with `pytest-asyncio` | |
| Coverage | `[tool.coverage.run] source = ["src"]`; the `exclude_lines` of the template | |

### Git hooks

`.pre-commit-config.yaml`, run by prek, in two layers:

1. **The language-neutral baseline** (`gitleaks`, `codespell`, `prettier`,
   `fail_fast: false`), owned by the `git-hooks-knowledge` skill (`git-essentials`
   plugin) together with the runner, `.gitleaks.toml` and the commands.
2. **The Python layer**, below it, from
   [`templates/pre-commit-config.python.yaml`](templates/pre-commit-config.python.yaml):

   | Hook | Baseline |
   | --- | --- |
   | `validate-pyproject` | Present |
   | (order) | Not judged: the project's hooks keep their order, wherever the Python hooks sit among the baseline's |
   | `ruff-check` | Under this id, not the earlier `ruff`; `args: [--fix, --exit-non-zero-on-fix]` |
   | `ruff-format` | Present, after `ruff-check` |
   | `ty` (shown as `ty check`) | A `local` hook, `entry: uv run ty check`, `language: system`, `pass_filenames: false`, triggered by files under `src/` and `tests/` |

`prek` is in the `dev` group and `pre-commit` is not, so the commands are
`uv run prek …`.

### Workflows (GitHub)

Every action is pinned by commit SHA with its release tag as a trailing comment
(`actions/checkout@<sha> # v5.1.0`), because a tag can be moved to other code.
`gh api repos/<owner>/<action>/commits/<tag> --jq .sha` gives the SHA of a tag.

| File | Kinds | What it does |
| --- | --- | --- |
| [`run-static-checks.yml`](templates/github/workflows/run-static-checks.yml) | All | The tree scan for secrets of `git-hooks-knowledge` (off with `SKIP_SECRET_SCAN`), `uv sync`, `uv lock --check`, then every hook through `j178/prek-action`. Replaces the language-neutral workflow of the same name from `git-hooks-setup`, which does not sync the project the `ty` hook needs |
| [`run-tests.yml`](templates/github/workflows/run-tests.yml) | All | `uv sync --frozen` and `uv run pytest` on Ubuntu and Windows, on the `requires-python` floor |
| [`run-tests-lowest.yml`](templates/github/workflows/run-tests-lowest.yml) | Library; an MCP server or application published as a package | The test suite against the floor of every direct dependency (`uv lock --resolution lowest-direct`), installing only the `test` group |
| [`publish.yml`](templates/github/workflows/publish.yml) | Any kind published to PyPI | Triggered by a GitHub release. Calls the check workflows above as jobs and uploads only when they pass, through PyPI's trusted publishing |
| [`publish-test.yml`](templates/github/workflows/publish-test.yml) | Any kind published to PyPI | Manual upload to TestPyPI, without the checks, to try a work in progress |

- **Triggers** of the check workflows: `push` to `main` limited by `paths`
  (`src/**`, `tests/**`, `uv.lock`, `pyproject.toml`, `.github/workflows/**`),
  every `pull_request` and `workflow_dispatch`. `permissions: contents: read`.
  `workflow_call` is needed only where a publish workflow calls them; the
  templates carry it, and its absence is a finding only in a published project.
- **The publish gate.** A release can be created from any tag, whatever the
  state of that commit's own checks: a release created seconds after the push
  once published a commit whose static checks then failed. So `publish.yml`
  runs the checks again, and its upload job `needs` them. The upload job stays
  in `publish.yml` itself: PyPI's trusted publishing does not accept an upload
  from a reusable workflow.
- **Published** means uploaded to a package index, PyPI or a private one. A
  project that only builds a wheel now and then, or is installed from git, is
  not published.
- **Earlier names.** `run-static.yml` (job `static_analysis`) is the earlier
  name of `run-static-checks.yml` (job `static_checks`, shown as *Static
  checks*), and `run-test-lowest.yml` (job `run_test_lowest`) that of
  `run-tests-lowest.yml` (job `run_tests_lowest`). Rename rather than add a
  second workflow, and move a required check of the branch protection to the
  new job name.
- **A private git dependency** needs a read token in CI. Add this step before
  the first `uv` command of each workflow, with a repository secret holding a
  token that can read the dependency:

  ```yaml
  - name: Allow reading the private [dep-repo] repository
    shell: bash
    run: git config --global url."https://x-access-token:${{ secrets.[DEP]_READ_TOKEN }}@github.com/[org]/".insteadOf "https://github.com/[org]/"
  ```

On GitLab there is no Python workflow template yet: the project gets the
`check:static` job of `git-hooks-knowledge`, extended by a `uv sync` before prek
runs, and its test job is written by hand.

### Repository files

| File | Baseline |
| --- | --- |
| `.gitignore` | The entries of [`templates/gitignore`](templates/gitignore): build output, `.venv/`, coverage output, `*.log`, `.env*` except `.env.example`, `.claude/settings.local.json`. None of these is tracked |
| `.gitattributes` | `* text=auto eol=lf` |
| `LICENSE` | Present, matching `license` in `pyproject.toml`. A project counts as closed source when its `LICENSE` reserves all rights, whatever `pyproject.toml` says or omits |
| `README.md`, `CONTRIBUTING.md` | The structure in [`references/docs-structure.md`](references/docs-structure.md) |

### Release flow

1. Push a tag `vX.Y.Z` on `main`.
2. Create a GitHub release from the tag, with release notes.
3. Where the project is published, `publish.yml` then uploads it.

No `CHANGELOG.md`: the release notes are the changelog.

## What each kind adds

| | Library | MCP server | Application |
| --- | --- | --- | --- |
| `[project.scripts]` | None | `[command] = "[package].__main__:main"` | `[command] = "[package].cli:main"` |
| Entry module | Public names re-exported from `__init__.py` | `__main__.py` with `main()`: stdio by default, HTTP with `--port`, plus `--debug` and `--silent` | `cli.py` with `main(argv)`, built on `argparse` subcommands |
| Credentials sample | `examples/.env.example`, read by the examples | `.env.example` at the root | `.env.example` at the root, or a sample of the application's own configuration file (`config.example.toml`) |
| Examples | `examples/` with runnable scripts | Optional | None |
| Python versions | A classifier for every supported minor version | The floor | The floor |
| `run-tests-lowest.yml` | Yes | When published as a package | When published as a package |
| Publishing to PyPI | When open source or meant for an index | Same | Rarely; an application is deployed from a checkout or an image |
| `.gitignore` additions | `*.har` when reverse-engineered | `mcp*.json` (MCP Inspector configs holding local paths), `*.mcpb` | The application's runtime data and its real configuration file |
| README body | Installation, Authentication, Usage, API Reference, Examples | Usage with Quick Start, Tools, client connection, Troubleshooting | How It Works, Setup, Usage |
| CONTRIBUTING additions | *Building Packages Locally*; *Capturing HAR Files* when reverse-engineered | *Running the Server* | *Running the Application* |

## Deviations that are the project's own

Not findings, and never "aligned" away:

- Its dependencies, their floors and caps, and `[tool.uv.sources]`.
- More ruff rules, more per-file ignores, a `[tool.ty]` section, more pytest
  options or markers, a coverage threshold (`--cov-fail-under`).
- More hooks, the order of all hooks, and a hook the project dropped on purpose
  (`prettier` where another tool formats JSON and YAML).
- More workflows, more matrix entries (further Python versions, macOS), a
  longer timeout.
- More sections in README and CONTRIBUTING, placed where they fit.
- More `.gitignore` entries, more `codespell` skips and ignored words.
- A deployment route of its own: a container image, a hosted platform, a bundle.

A project that departs from a baseline item on purpose says so in a comment at
the place; the item then counts as kept, not as a finding. Where there is no
place for a comment, because a whole file or directory is absent (no CI in a
repository its owner alone uses), the item is a finding once, and the owner's
answer decides.
