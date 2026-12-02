---
name: python-project-scaffold
description: >-
  Set up a new Python project built with uv as one of three kinds — an application, a
  library, or an MCP (Model Context Protocol) server — from one common baseline:
  pyproject.toml (hatchling, version from git tags, dev and test dependency groups, ruff,
  ty, pytest with coverage), src layout with a first test, the Python git hooks on top of
  the git-hooks-setup baseline, GitHub Actions for static checks, tests, tests against the
  dependency floors and, where the package is published, a PyPI publish workflow gated on
  those checks, and README and CONTRIBUTING assembled from snippets the kinds share. Use when
  starting a Python application, library or MCP server, or when asked what a Python
  project should contain; for an existing project, use python-project-audit instead.
  Invoke with /python-project-scaffold.
metadata:
  requires: >-
    python-project-knowledge
    git-essentials:git-hooks-setup
  suggests: >-
    dev-essentials:api-reference-lookup
---

# Python Project Scaffold

Creates **one new Python project**, once, and proves it works: the checks pass
and the first test is green before anything is handed over. An existing project
is the business of the `python-project-audit` skill, which reports the
differences from the same baseline and aligns them on request.

## Setup

Start by reading the shared knowledge base:

```text
read: skills/python-project-knowledge/SKILL.md
```

It holds what the project is built to, and this skill restates none of it:

| Reference | Holds |
| --- | --- |
| [The baseline](../python-project-knowledge/SKILL.md) | What every kind has (layout, `pyproject.toml`, hooks, workflows, repository files, release flow), what each kind adds, and what stays the project's own |
| [`docs-structure.md`](../python-project-knowledge/references/docs-structure.md) | The structure of README and CONTRIBUTING per kind, and the snippet behind each section |

Templates, all under `../python-project-knowledge/templates/`:

| Template | Becomes |
| --- | --- |
| [`pyproject.toml`](../python-project-knowledge/templates/pyproject.toml) | `pyproject.toml` |
| [`pre-commit-config.python.yaml`](../python-project-knowledge/templates/pre-commit-config.python.yaml) | The Python hooks, appended under `repos:` of `.pre-commit-config.yaml` |
| [`gitignore`](../python-project-knowledge/templates/gitignore), [`gitattributes`](../python-project-knowledge/templates/gitattributes) | `.gitignore`, `.gitattributes` |
| [`cli.py`](../python-project-knowledge/templates/cli.py) | `src/[package]/cli.py` of an application |
| [`github/workflows/`](../python-project-knowledge/templates/github/workflows/run-static-checks.yml) — `run-static-checks.yml`, [`run-tests.yml`](../python-project-knowledge/templates/github/workflows/run-tests.yml), [`run-tests-lowest.yml`](../python-project-knowledge/templates/github/workflows/run-tests-lowest.yml), [`publish.yml`](../python-project-knowledge/templates/github/workflows/publish.yml), [`publish-test.yml`](../python-project-knowledge/templates/github/workflows/publish-test.yml) | `.github/workflows/` |
| `readme/`, `contributing/` | Sections of `README.md` and `CONTRIBUTING.md`, listed in `docs-structure.md` |

---

## Step 1 — Establish what is being built

Ask in one round for whatever the request and the directory do not already say:

- [ ] **Kind** — application, library or MCP server (the baseline,
  *The three kinds*)
- [ ] **Distribution name** (kebab-case) — the import package is the same name
  with underscores. An MCP server is conventionally `mcp-server-[subject]` or
  `[subject]-mcp-server`
- [ ] **One-sentence description**
- [ ] **Python floor** — default: the oldest minor version that still receives
  security fixes, unless a dependency needs a newer one
- [ ] **License** — proprietary or an SPDX identifier such as `MIT`
- [ ] **Published to PyPI?** — default: no for a proprietary project and for an
  application. Decides `publish.yml`, `publish-test.yml` and, for an MCP
  server or application, `run-tests-lowest.yml`
- [ ] **Git host** — GitHub or GitLab, and the owner and repository name
- [ ] **Credentials** — whether the project talks to a service that needs them
- [ ] **Async code** — whether the code under test is async (`pytest-asyncio`)
- [ ] **Command name** (application, MCP server) — default: the distribution name
- [ ] **Transport** (MCP server) — stdio only, or stdio and HTTP

State the resolved values back before creating files. Refuse to scaffold into a
directory that already holds a `pyproject.toml`; that is an existing project.

---

## Step 2 — Create the project

Work in the target directory. Run `git init -b main` if it is not yet a
repository.

1. **`pyproject.toml`** from the template. Replace every placeholder, delete
   the bracketed guidance comments, and keep only the blocks that apply:
   `[project.scripts]` for an application or MCP server, the proprietary
   license lines or the SPDX form, `pytest-asyncio` and `asyncio_mode` only
   with async code. Add one Python classifier per supported minor version.
2. **The package**: `src/[package]/__init__.py` with a one-line docstring, and
   an empty `src/[package]/py.typed`.
3. **The entry module**, by kind:
   - **Application** — `src/[package]/cli.py` from the template, with the
     subcommands the user named.
   - **MCP server** — `src/[package]/__main__.py` with `main()`: it parses
     `--port`, `--debug` and `--silent`, sets up logging to stderr and to
     `[package].log` in the system's temp directory (stdout belongs to the
     stdio transport), and runs the server over stdio, or over HTTP when a port
     is given. Add `fastmcp` with a floor to `dependencies`, and write the
     server against the current FastMCP documentation rather than from memory
     (the `api-reference-lookup` skill, `dev-essentials` plugin): its API
     changes between major versions.
   - **Library** — nothing more; public names are re-exported from
     `__init__.py` as they are written.
4. **Tests**: an empty `tests/__init__.py`, `tests/conftest.py` with a
   one-line docstring, and a first test that proves the wiring:

   ```python
   """Smoke test: the package imports and reports a version."""

   from importlib.metadata import version

   import [package]


   def test_package_imports() -> None:
       assert [package].__doc__
       assert version("[distribution-name]")
   ```

5. **Repository files**: `.gitignore` and `.gitattributes` from the templates,
   with the kind's additions (the baseline, *What each kind adds*),
   and `LICENSE` per
   [`templates/readme/contributing-and-license.md`](../python-project-knowledge/templates/readme/contributing-and-license.md).
6. **Credentials sample**, only with credentials: `.env.example` at the root
   (application, MCP server) or `examples/.env.example` (library), holding
   variable names with empty or placeholder values, never a real one.
7. **Lock and install**: `uv sync`. It writes `uv.lock`, which is committed.

Add dependencies with `uv add "name>=X.Y"`, so that each carries a floor.

---

## Step 3 — Git hooks

1. Run the `git-hooks-setup` skill (`git-essentials` plugin) for the
   language-neutral baseline: `.pre-commit-config.yaml`, the runner and the
   installed hook. `prek` is already in the `dev` group, so its commands are
   `uv run prek …`. Skip that skill's CI step; Step 4 writes the workflow.
2. Append [`templates/pre-commit-config.python.yaml`](../python-project-knowledge/templates/pre-commit-config.python.yaml)
   under `repos:`, below the baseline hooks, unchanged.
3. Bring the hook versions up to date, since the templates' pins age:
   `uv run prek update --cooldown-days 3`, then review
   `git diff .pre-commit-config.yaml`.

---

## Step 4 — Workflows

On GitHub, copy the workflows the kind gets (the baseline,
*Workflows*) into `.github/workflows/`, replacing `[PYTHON_MIN_VERSION]` with
the Python floor (`"3.11"`). Leave the action pins as they are; never turn a
SHA pin back into a tag.

- **Not published:** `run-static-checks.yml` and `run-tests.yml`, plus
  `run-tests-lowest.yml` for a library.
- **Published to PyPI:** all five. `publish.yml` calls the three check
  workflows; if `run-tests-lowest.yml` is left out, remove the
  `run_tests_lowest` job from `publish.yml` and from the upload job's `needs`.
- **A private git dependency:** add the read-token step from
  the baseline to each workflow, and tell the user which secret to
  create.

`run-tests-lowest.yml` needs floors on the direct dependencies. A project with
no runtime dependency yet still gets it for a library: it starts testing the
floors with the first `uv add`.

On GitLab, follow the note at the end of *Workflows* in the baseline.

For a published project, tell the user about the one-time setup that
`publish.yml` relies on:

> **One-time PyPI setup required:** On [pypi.org](https://pypi.org) (and
> [test.pypi.org](https://test.pypi.org) for TestPyPI), go to your project →
> **Publishing** → **Add a trusted publisher**. Set:
>
> - Owner: your GitHub username or org
> - Repository: the repo name
> - Workflow filename: `publish.yml` (or `publish-test.yml` for TestPyPI)
> - Environment: leave blank (no GitHub environment needed with `uv publish`)
>
> No API tokens or GitHub environment secrets are needed — OIDC handles
> authentication automatically.

---

## Step 5 — README and CONTRIBUTING

Write both files per [`docs-structure.md`](../python-project-knowledge/references/docs-structure.md):
the kind's README body followed by the shared tail, and the CONTRIBUTING
sections in the listed order. A new project has little to document, so write
what is true today and leave out what is not there yet — no *API Reference* for
a library without a public class, no *Troubleshooting* without a known failure.
Run that reference's *Checks after writing*.

---

## Step 6 — Prove it and report

All three must pass before the project is handed over:

```bash
uv lock --check
uv run prek run --all-files
uv run pytest
```

- `prek run` may fix files on its first run (formatting, import order) and
  fail for that reason alone; run it again, and it must then pass.
- An application or MCP server also starts: `uv run [command] --help` exits 0.
- A published project builds: `uv build`, and `dist/` holds a wheel and a
  source distribution. Without a tag the version is the fallback `0.0.0`.

Report the created tree, the decisions taken in Step 1, and the follow-ups
that are the user's: the first commit and push, branch protection requiring
*Static checks* and the test jobs, the trusted publisher on PyPI, and a secret
for a private dependency. Do not commit unless asked.
