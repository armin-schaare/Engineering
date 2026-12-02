# python-dev

Python application, library and MCP server development — project scaffold, baseline audit, and refactor verification.

## Skills

| Skill | Description |
| --- | --- |
| [`/python-project-audit`](skills/python-project-audit/SKILL.md) | Check an existing Python project built with uv — an application, a library or an MCP server — against the baseline in python-project-knowledge and report the differences by area with reason and cost: pyproject.toml, layout, git hooks (missing Python hooks, pre-commit instead of prek, hooks behind), GitHub workflows (missing, under an earlier name, actions pinned by tag, a publish workflow without its check gate), repository files, and README and CONTRIBUTING out of line with the canonical structure. Changes nothing unless asked; on request it aligns the chosen findings from the baseline's templates and proves the result with the hooks and the tests. Use when auditing a Python project's setup, updating its README or CONTRIBUTING, adding or updating its workflows or hooks, or bringing an older project up to the current baseline. Invoke with /python-project-audit. |
| [`/python-project-scaffold`](skills/python-project-scaffold/SKILL.md) | Set up a new Python project built with uv as one of three kinds — an application, a library, or an MCP (Model Context Protocol) server — from one common baseline: pyproject.toml (hatchling, version from git tags, dev and test dependency groups, ruff, ty, pytest with coverage), src layout with a first test, the Python git hooks on top of the git-hooks-setup baseline, GitHub Actions for static checks, tests, tests against the dependency floors and, where the package is published, a PyPI publish workflow gated on those checks, and README and CONTRIBUTING assembled from snippets the kinds share. Use when starting a Python application, library or MCP server, or when asked what a Python project should contain; for an existing project, use python-project-audit instead. Invoke with /python-project-scaffold. |
| [`/python-refactor-verification`](skills/python-refactor-verification/SKILL.md) | Use this skill after any structural Python refactor that moves code between modules — splitting a monolithic ``server.py`` into submodules, extracting helpers into a new file, restructuring into a ``src/`` layout, renaming a package, or relocating functions that depended on module-level state. Runs ``ruff check --select=F`` (and optionally ``ty`` / ``mypy``) on the touched files to surface undefined-name (F821) and orphaned-import (F401) errors that a mock-based pytest suite cannot catch. Invoke with /python-refactor-verification, or use for any post-restructure verification in a Python project. |

## Background Skills

Other skills load these; invoking them as slash commands has no effect.

| Skill | Description |
| --- | --- |
| [`python-project-knowledge`](skills/python-project-knowledge/SKILL.md) | Reference for Python projects built with uv, of three kinds — application, library and MCP (Model Context Protocol) server: the common baseline (pyproject.toml with hatchling, the version from git tags, dev and test dependency groups, ruff, ty, pytest with coverage; src layout; the Python git hooks on top of the git-hooks-setup baseline; GitHub Actions for static checks, tests, tests against the dependency floors and a PyPI publish gated on them; repository files; release flow), what each kind adds, which deviations are a project's own, the canonical structure of README and CONTRIBUTING per kind, and the templates and doc snippets all of it is written from. Not invoked directly. |

## Other agents

The skills follow the open [Agent Skills](https://agentskills.io) format, so agents other than Claude can use them too. Copy the folders under [`skills/`](skills/) into the skills directory your agent reads: `~/.agents/skills/` is read by Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode. To update, copy them again.

- **Skill names** carry no plugin prefix. Invoke a skill by its bare name, in your agent's own syntax.
- **Dependencies** are not installed for you: copy the skills of the plugins under [Dependencies](#dependencies) as well.
- **Background skills** may be listed like any other skill.

## Dependencies

Installed automatically with this plugin:

- [`dev-essentials`](../dev-essentials/README.md)
- `git-essentials@general`
