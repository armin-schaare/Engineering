---
name: python-project-audit
description: >-
  Check an existing Python project built with uv — an application, a library or an MCP
  server — against the baseline in python-project-knowledge and report the differences
  by area with reason and cost: pyproject.toml, layout, git hooks (missing Python hooks,
  pre-commit instead of prek, hooks behind), GitHub workflows (missing, under an earlier
  name, actions pinned by tag, a publish workflow without its check gate), repository
  files, and README and CONTRIBUTING out of line with the canonical structure. Changes
  nothing unless asked; on request it aligns the chosen findings from the baseline's
  templates and proves the result with the hooks and the tests. Use when auditing a
  Python project's setup, updating its README or CONTRIBUTING, adding or updating its
  workflows or hooks, or bringing an older project up to the current baseline. Invoke with
  /python-project-audit.
metadata:
  requires: >-
    python-project-knowledge
    git-essentials:git-hooks-audit
    git-essentials:git-hooks-setup
---

# Python Project Audit

Holds **one existing Python project** against the baseline and reports where it
differs. It writes nothing until the user picks findings to align. A new
project is the business of `python-project-scaffold`.

## Setup

Start by reading the shared knowledge base:

```text
read: skills/python-project-knowledge/SKILL.md
```

The baseline is not restated here; judge against these two only:

| Reference | Holds |
| --- | --- |
| [The baseline](../python-project-knowledge/SKILL.md) | What every kind has, what each kind adds, and the deviations that are the project's own |
| [`docs-structure.md`](../python-project-knowledge/references/docs-structure.md) | The structure of README and CONTRIBUTING per kind, the facts that select the variants, what never appears, and the checks after writing |

The templates and snippets that an alignment writes from are under
`../python-project-knowledge/templates/`.

---

## Step 0 — Survey

Fetch first, and read the default branch as the remote has it
(`git fetch origin`; where `git diff origin/<default> --stat` is empty the
working tree is that state, otherwise read with `git show origin/<default>:<path>`):
a finding from a stale checkout is a wrong finding. In Git Bash on Windows,
`git show` on a path starting with a dot fails with "ambiguous argument" unless
`MSYS_NO_PATHCONV=1` is set for the command.

Read, skipping what does not exist:

- `pyproject.toml`, and whether `uv.lock` is tracked
- `pytest.ini`, `setup.cfg`, `setup.py`, `tox.ini`, `requirements*.txt`,
  `.python-version`
- the tree two levels deep, the package under `src/`, and `tests/`
- `.pre-commit-config.yaml`, and the first lines of `.git/hooks/pre-commit` plus
  `git config --get-regexp '^hook\.'` (where prek 0.6 and later registers its hook
  instead of writing that file), which belong to this checkout and not to the
  repository: report what they show as a local observation, and hooks as never
  installed here only when both are missing
- `.github/workflows/*.yml` (or `.gitlab-ci.yml`)
- `.gitignore`, `.gitattributes`, `LICENSE`, and `git ls-files` for files the
  baseline ignores but the project tracks (`.coverage`, `.env`,
  `.claude/settings.local.json`)
- `README.md`, `CONTRIBUTING.md`, the documents they link, the `.env.example`
  or configuration sample, and the entry point named in `[project.scripts]`
- what decides a finding's cost: whether the default branch is protected and
  which checks it requires (`gh api repos/<owner>/<repo>/branches/<default>/protection`,
  where a 404 means unprotected, and `…/rulesets`), and whether Renovate serves
  the repository (a Renovate config on the default branch)

Establish the **kind** (the baseline, *The three kinds*) and the facts that
`docs-structure.md` lists under *Facts to establish first*. Say which kind you
took the project for and on what evidence, so that a wrong guess costs one
correction.

---

## Step 1 — Compare

Go through the areas in this order. For each baseline item the project either
meets it, differs, or departs from it on purpose (a comment at the place says
so, or it falls under *Deviations that are the project's own*); only the second
is a finding.

1. **`pyproject.toml`** — every row of the baseline's table. Also:
   - a runtime dependency without a floor, where the baseline's row does not
     exempt it
   - development tools in extras (`[project.optional-dependencies]`) or in one
     undivided `dev` group, so that the test tools cannot be installed alone
   - a closed-source package without `Private :: Do Not Upload`
   - Python classifiers that contradict `requires-python`. Where the classifiers
     declare more versions than CI tests, say so under *Reported, not judged*:
     testing only the floor is the baseline
2. **Layout** — `src/` layout, `py.typed`, `tests/`, and the files the
   baseline rules out. A `pytest.ini` beside `[tool.pytest.ini_options]` is
   always reported, with the warning from the baseline; check which of the two
   pytest really reads with `uv run pytest --co --no-cov` and its `configfile:`
   line (`-q` would suppress it). Anything that has to run, runs in a scratch
   clone, never in the user's checkout: `uv run` creates `.venv`, and a covered
   run rewrites `.coverage`. Without `--python <floor>` uv takes the newest
   interpreter installed, where a failure may have nothing to do with the
   project's setup.
3. **Git hooks** — the language-neutral part belongs to the `git-hooks-audit`
   skill (`git-essentials` plugin): run its Steps 1 to 3 and take over its
   findings rather than restating its rules. On top, the Python layer:
   - **Structural drift:** a Python hook missing (`validate-pyproject`,
     `ruff-check` with `ruff-format`, the local `ty check`); the hook id `ruff`
     instead of `ruff-check`; `--exit-non-zero-on-fix` missing from the
     `ruff-check` args; `fail_fast: false` missing at the top
   - **Runner drift:** `pre-commit` instead of `prek` in the dev dependencies,
     in a workflow (`uv run pre-commit run`), or as the installed shim
   - **Version drift**, read-only: `uvx prek update --check --cooldown-days 3`
     lists the hooks that are behind. An offer of a pre-release (`v4.0.0-alpha.8`)
     is not drift but the sign of a hook repository that stopped releasing, as
     the archived `pre-commit/mirrors-prettier` has: report the repository
   - **The hook's ruff against the locked ruff:** the `ruff-pre-commit` rev and
     the ruff version in `uv.lock` differ by a minor version or more, so
     `prek run` and `uv run ruff` apply different rules
4. **Workflows** — for each workflow the kind gets: present, under its current
   name (the baseline lists the earlier ones), and every action pinned by SHA;
   in a published project also with `workflow_call` among the triggers. For a published project:
   `publish.yml` calls the check workflows and its upload job `needs` them. A
   `SKIP:` naming a hook the config does not have is noise, not a defect;
   mention it with the workflow's other findings.
5. **Repository files** — the baseline's table, and tracked files that should
   be ignored.
6. **Docs** — each file against `docs-structure.md`, by its *What counts as a
   difference*: a missing file (one finding, not one per section), sections
   missing or out of order; everything under *What never appears*;
   a TOC that no longer matches the headings; a *Code Quality* table that no
   longer matches the hook file; a *Release Process* that names a workflow
   under a wrong filename or describes another versioning model than the
   project uses. Statements the docs make about the code (a test file, an
   option, a command) are checked against the tree.

Verify before reporting: a finding about a file is confirmed against the
remote default branch, and a finding about tool behavior ("this config is
ignored") by running the tool, or it is reported as unverified with the reason.

---

## Step 2 — Report

Lead with one line: the kind, and how many findings in how many areas. Then one
table per area that has findings, the areas ordered by their most consequential
finding:

| Finding | Baseline | Why it matters | Cost to align |
| --- | --- | --- | --- |
| `pytest.ini` shadows `pyproject.toml` | One pytest configuration, in `pyproject.toml` | The coverage gate in neither file applies | Delete one file, move three options |

- **Rank by consequence**, not by area order: a check that silently does not
  run, a secret or build output tracked in git and a release that can publish a
  red commit come before a renamed workflow, and that before a heading.
- **Cost** is what aligning touches and what it can break: "one line", "renames
  a required check in the branch protection", "re-formats 40 files".
- Close with what was **reported, not judged** (observations the baseline takes
  no side on, and noise such as a stale `SKIP:`; none of them counts as a
  finding), what was **kept on purpose** (the project's own deviations, one
  line each) and what could **not be verified**.

Then ask which findings to align: all, an area, or single items. Change nothing
before the answer.

---

## Step 3 — Align, on request

Work on a branch from the freshly fetched default branch, unless the user owns
the repository alone and works on `main`. Align only what was chosen, one area
after the other, and keep the project's own content.

- **`pyproject.toml`** — edit the sections concerned; never replace the file
  with the template. Splitting a `dev` group into `dev` and `test`, or adding
  floors, changes `uv.lock`: run `uv lock`, and review the diff. Changing the
  line length or the ruff rules re-formats and re-lints the code: say how many
  files it touches before applying it, and keep that change in a commit of its
  own.
- **Hooks** — structural and runner drift: as `git-hooks-audit` aligns it
  (through `git-hooks-setup` where it is a procedure), then add
  or correct the Python hooks from
  `../python-project-knowledge/templates/pre-commit-config.python.yaml`. Version
  drift: `uv run prek update --cooldown-days 3`, then review
  `git diff .pre-commit-config.yaml`; never take a pre-release it offers. A new
  minor version of the ruff hook is a code change, not a version bump: it
  brings new default rules and formats more (Python blocks in Markdown since
  0.17), so say what it flags and re-formats before applying it, keep the
  ruff in `uv.lock` on the same minor version, and keep the fixes in a commit
  of their own. In a
  repository that Renovate serves, leave hook versions to it once its pre-commit
  manager is on, and propose that config line where it is off (`git-hooks-audit`,
  Step 2, item 6).
- **Workflows** — copy the template for a missing workflow, with
  `[PYTHON_MIN_VERSION]` replaced by the `requires-python` floor; in a project
  that is not published, drop `workflow_call` and its comment. Update an
  existing one in place, keeping its own steps (a private-dependency token, an
  extra matrix entry). Rename a workflow that carries an earlier name with
  `git mv`, and tell the user which required check of the branch protection
  changes its name. Add `workflow_call:` to the check workflows in the same
  change that makes `publish.yml` call them, since a called workflow without
  that trigger fails the whole publish run. `run-tests-lowest.yml` needs the
  `test` group and floors on the direct dependencies: without floors, skip it
  and say why — lowest-direct would install ancient releases nobody intends to
  support.
- **Repository files** — add the missing `.gitignore` entries; take a tracked
  file that should be ignored out of the index with `git rm --cached`, and
  never delete it from disk. A tracked `.env` or settings file may hold a
  credential that is now in the history: say so, and leave the decision to
  rotate with the user.
- **Docs** — prefer targeted edits over rewrites, and preserve content that
  already conforms as well as the project's own sections. Write each missing
  or drifted section from its snippet, with the variants the facts of Step 0
  select, then run the *Checks after writing* of `docs-structure.md`. Ask which
  license applies before creating a missing `LICENSE`.

Then prove the result:

```bash
uv lock --check
uv run prek run --all-files
uv run pytest
```

`prek run --all-files` sees tracked files only: make new files known first with
`git add -N`, which stages no content. `git mv` and `git rm --cached` do stage;
say so in the hand-over. Where no interpreter at the floor is installed, the
tests run on the one that is, and a failure that comes from that interpreter is
named as such.

A check that failed before the alignment and still fails is reported as
pre-existing, with its output, not fixed in passing. Finish with the list of
what changed, what was left as a finding, and what the user has to do outside
the repository (a required check, a trusted publisher, a secret). Do not commit
unless asked.
