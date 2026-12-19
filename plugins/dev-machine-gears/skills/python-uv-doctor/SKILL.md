---
name: python-uv-doctor
description: >-
  Bring a workstation's Python/uv setup to a known baseline so uv stops downloading
  private CPython runtimes that endpoint scanners such as FortiClient then flag: installs
  or patches the newest stable CPython minor as the system Python, blocks
  bare `pip install` outside a venv (PIP_REQUIRE_VIRTUALENV), makes uv prefer the system
  Python, pins it globally, rebuilds project venvs stranded on uv-managed runtimes or an
  older system Python, uninstalls runtimes nothing uses, and prunes the uv cache. Reports — never edits —
  project `.python-version` pins and MCP launchers that keep an old runtime alive.
  Windows, macOS and Linux. Use when uv keeps downloading Python runtimes, a scanner
  flags a uv-managed interpreter, to find which project or MCP launcher holds an old
  runtime, or to check a machine's Python/uv setup; invoke with /python-uv-doctor.
---

# Python/uv Doctor

Run this on every machine you work on — it converges each one to the same baseline
and is safe to re-run. Run it again when a new CPython minor ships, and after a
scanner flags a `uv\python` or `uv\cache` interpreter.

The baseline is the **newest stable CPython minor**, not whatever system Python happens
to be installed. Aligning everything on an old one just moves the scanner's finding: a
system 3.12 is flagged as vulnerable the same way a uv-managed 3.12 is.

## Why runtimes keep coming back

Deleting a uv-managed Python fixes nothing for long. Three mechanisms bring it back, and
the skill closes each one:

| Mechanism | How it shows up | Fix |
| --- | --- | --- |
| **uv prefers its own runtimes.** The default `python-preference = "managed"` makes any downloaded runtime win over a perfectly good system Python. Once one 3.12 exists, every `uvx` / `uv run --with` MCP server without an explicit `--python` lands on it. | Scanner lists `uv\cache\archive-v0\*\Scripts\python.exe` and `builds-v0\.tmp*` — ephemeral MCP environments, all on the same old minor | `python-preference = "system"` in the user `uv.toml`, plus `uv python pin --global <system minor>` |
| **A stranded venv.** A project `.venv` records the runtime it was built on. Uninstall the runtime and the venv's `home =` dangles — and the next uv command in that project downloads the same minor again. | The runtime returns overnight with no new project touched | Rebuild the venv on the system Python |
| **A `.python-version` pin** below the system minor. Any uv command in that repo downloads the pinned minor. | Same, triggered by opening one particular repo | Re-pin — a **todo** the user confirms, because the file is tracked in someone's repo |

Builds that die without cleaning up (an editor or Claude Desktop closing while a `uvx` MCP
server builds a source package, or a delete failing on a file the scanner holds open)
leave `builds-v0\.tmp*` build environments behind. Each has a `Scripts\python.exe` carrying
the runtime's version, so the scanner keeps flagging it **after the runtime itself is
uninstalled**. `uv cache prune` does not remove them — they are not cache entries ("No
unused entries found") — so step 7 deletes them itself.

## Workflow

### 1. Report (read-only, always first)

```powershell
pwsh -File <skill-dir>/scripts/Repair-PythonUv.ps1 -Json
```

Takes seconds. Source roots default to `permissions.additionalDirectories` in
`~/.claude/settings.json`; pass `-ProjectRoot` to override. Each finding has a `Step` and
a `Status`:

| Status | Meaning | What to do |
| --- | --- | --- |
| `OK` | Already at baseline, or deliberately kept (detail says why) | Nothing — mention only if the detail matters |
| `Fix` | `-Apply` will do it unattended | Summarize all of them in one sentence and ask **once** whether to apply |
| `Todo` | One known next step the script does not take on its own: a flag to pass (`-RebuildProject`, `-RepinProject`), a checkout or fork to update, a lock bump, a command to run | List them with their step and offer to do them — see below |
| `Decision` | Real alternatives only the user can weigh | Ask — see below |
| `Blocked` | Held by a running process | Hand over: name the PIDs and the app that owns them |

### 2. Apply

```powershell
pwsh -File <skill-dir>/scripts/Repair-PythonUv.ps1 -Apply
```

Steps run in a fixed order that is **not** arbitrary:

0. **System Python** — first, because every later step aligns on the system minor. The
   target is the newest stable minor in uv's download list. If the system Python is a
   minor behind (or missing), `-Apply` installs that minor (`winget install --id
   Python.Python.3.x --scope user`; macOS `brew install python@3.x`) and re-reads the
   inventory, so the steps below already align on it in the same run. uv lists a new
   minor before winget or brew package it; until the package manager ships it, the report
   says so as `OK` and stays on the current minor rather than offering an install that
   cannot succeed. On the newest
   minor, it applies the package manager's newer patch, if one exists. The patch bar is
   winget's or brew's, not uv's, which can be one release ahead. On Linux the
   distribution owns Python, so a minor behind is a `Todo`. The older system minor
   stays installed. Step 6 reports it.
1. **Guard** — `PIP_REQUIRE_VIRTUALENV=true` (Windows user environment; `~/.profile` and
   `~/.zshenv` elsewhere). Overriding for one command: `PIP_REQUIRE_VIRTUALENV= pip install …`.
2. **Preference** — `python-preference = "system"`. Not `only-system`: a project whose
   `requires-python` excludes the system minor must still be able to get a runtime.
3. **Global pin** — the newest system minor.
4. **Venvs** — rebuilds the `.venv`s named in `-RebuildProject`
   (`uv sync --frozen --python <system minor>` — named explicitly, since with an older
   system Python still installed uv's own pick could be that one);
   every other rebuildable venv is reported as a `Todo`, because `uv sync` runs the
   project's build backend and its source-only dependencies' build scripts — code from
   that repo. The old venv is moved aside first and restored if the sync fails. Only
   default groups are installed; re-add extras by hand if a project used them.
   A venv whose `requires-python` excludes the system minor (and with no `.python-version`)
   is rebuildable too when its interpreter is gone, when it sits below the newest minor
   that spec allows, or on an exact-patch home (`cpython-3.13.16-…`) while a newer patch is installed. Such a venv
   never follows `uv python upgrade` and alone keeps the old patch alive. Its rebuild
   names the bare minor (`--python 3.13`), which makes uv record the `cpython-3.13-…`
   alias as home (measured).
   Before a rebuild or a re-pin is offered, the script asks whether the lock installs
   on the target minor at all (`uv sync --frozen --dry-run`, which plans from the lock
   and builds nothing). A lock that pins a package with no wheel for that minor turns
   the finding into a `Todo` naming the package, and `-RebuildProject` and
   `-RepinProject` leave the project alone. Measured after the 3.15 switch: `pywin32`
   311 (wheels up to cp314) blocked every MCP server venv while 312 already had the
   wheel, and a re-pin made before the lock bump left the project unable to sync.
   The dry run cannot see a package that has an sdist but no wheel for the minor, so
   the script also reads the lock for packages that ship wheels, though none for the
   target minor. The rebuild and re-pin details list them with one
   `uv lock --upgrade-package …` command for all. It is a warning, not a refusal: such
   a package is built from source, and a compiled one usually refuses a new minor
   (`rpds-py` 0.30.0 and `watchfiles` 1.1.1 on 3.15) while others build (`pyyaml`
   6.0.3). Offer the lock bump together with the rebuild, as one step. Without
   the list the failures arrive one package per rebuild round. A package that another
   locked package pins with `==` cannot move on its own, so the command also names the
   pinner: `pydantic` 2.11.5 requires `pydantic-core==2.33.2`, and
   `uv lock --upgrade-package pydantic-core` alone left 2.33.2, which has no 3.15 wheel
   and whose PyO3 0.24 refuses the build. `uv.lock` records a dependency's name but not
   its specifier, so the script reads the specifier from PyPI's JSON API for the locked
   release (pypi.org packages only; offline, no pinner is named).
   The command is a starting point, not a guarantee. uv keeps every package not named
   at its locked version, so a bump can stop short of a release with the wheel: measured
   2026-12-12, `--upgrade-package pydantic --upgrade-package pydantic-core` moved
   `pydantic` only to 2.11.10, still pinning the wheel-less `pydantic-core` 2.33.2,
   because pydantic 2.12 and later need a newer locked `typing-extensions`. After a
   bump, check the lock for the target minor's wheels; if one is still missing,
   `uv lock --dry-run --upgrade-package <pkg>==<latest>` lists what else must move.
   The bump can also reach a release the project's other dependencies cannot run on:
   in the same project, `fastmcp` 2.8 failed to import under pydantic 2.13 and later,
   and the newest `fastmcp` 2.x pulled in `lupa`, which had no 3.15 wheel and did not
   build. Smoke-test the import after the rebuild, with the venv's own interpreter
   (`.venv\Scripts\python.exe -c "import <pkg>"`), never `uv run`: on a venv whose
   interpreter is gone, `uv run` silently recreates it on whatever runtime it picks and
   reports success (measured: a venv rebuilt on 3.13 came back on 3.12).
   **Stop when the move needs migration work.** If the only lock that reaches the new
   minor takes a framework to a new major release (here `fastmcp` 2 to 4), or code
   changes for the new dependencies, the re-pin is no longer a todo: it is a migration
   project for the repository's owner. Restore the pin, the lock and the venv
   (`git checkout -- .python-version uv.lock`, then `uv sync --frozen`), confirm the
   import works again, and report what blocks the move and what the migration would
   take. The pinned runtime stays until then. The same holds when the stack does not
   reach the new minor at all yet.
   A **broken venv** (interpreter gone) is rebuilt only where a healthy one would be.
   Below a lower `.python-version` it is a `Todo` pointing at the project's `Pin`
   finding: rebuilt on the system minor, the next uv command in the project would
   replace it and download the pinned minor. A broken `.venv` with no `uv.lock` has
   nothing to be rebuilt from faithfully and runs nothing, so it is a `Fix`: `-Apply`
   deletes it (never through a link, and not while a process runs from it).
   A rebuilt venv can still fail at the next commit when its `pre-commit` is the venv's
   own. An old locked `virtualenv` seeds hook environments with a pip that does not
   import on the new minor (`virtualenv` 20.34's pip 25.2 on 3.15:
   `module 'typing' has no attribute 'no_type_check_decorator'`). The remedy is the
   same lock bump, `uv lock --upgrade-package virtualenv --upgrade-package pre-commit`,
   then `uv sync --frozen`. Hook environments cached from the old minor hide this
   until a hook revision changes.
   A rebuild that fails anyway after a minor bump is nearly always the lock too: a
   package whose source build refuses the new minor (`pydantic-core` 2.33's
   PyO3 0.24 stops at 3.13). The `Failed` detail names the package and gives the remedy.
   For a fork, that is the resync. Otherwise it is `uv lock --upgrade-package <name>`,
   an uncommitted lock change in that repo that needs the user's go-ahead, followed by
   a rebuild. **Do not diagnose with a plain `uv sync` in the project.** It replaces the
   venv before it fails, and nothing moves the old one aside first. Read the detail, or
   use `uv sync --dry-run`.
   The rebuild's `uv sync` runs without the script's git guards. uv checks a git
   dependency out of its own cache with a local `git clone`, which `protocol.allow=never`
   refuses ("transport 'file' not allowed"); measured on a dev dependency from a git
   source. The guards keep protecting the script's own git calls in the scanned repos.
5. **Upgrade** — `uv python upgrade <minor>`, only for minors still in use *after* step 4,
   so it never downloads a patch that step 6 would uninstall. Skipped (reported `OK`) for a
   minor already on the newest patch uv knows of, and for one whose every user pins an
   exact patch (`.python-version` `3.13.15`): such a venv records the versioned runtime
   dir, not uv's `cpython-3.13-…` alias, so it would not follow the upgrade — the lever
   is that project's pin.
6. **Runtimes** — re-audits backlinks (project venvs and `uv tool` environments, junction
   aliases resolved) and uninstalls managed runtimes with none. A runtime held only by
   `uv tool` environments is a `Todo` that gives one move per tool:
   `uv tool upgrade <tool> --python <minor>`. The minor is the newest one that tool's own
   `Requires-Python` allows, read from its installed metadata. It is **never** a blanket
   `--all --python <system minor>`. Measured: `mcp-zammad` caps at `<3.14`, so `--all`
   would have failed it, and its move was to 3.13. A runtime whose tools already sit on
   the newest patch of the newest minor they allow is `OK`, not a `Todo`: their move
   would land on that same runtime. Never use plain `--all` either: it
   upgrades packages only, and measured, it upgraded all 78 packages of a tool and left
   it on the same 3.12.12, still pinning that runtime. A tool that is running, often an
   MCP server under Claude Desktop, is named with its PIDs; its upgrade waits until that
   app quits. Not applied unattended, because moving a tool to another interpreter can
   break it, so smoke-test each tool afterwards. Deleting the venvs that held a runtime can
   uncover tools that held it too, so re-run after every round.
   An **older system Python** (winget-installed, or brew's on macOS) is a `Decision`
   carrying its uninstall command, the venvs still on it and every `uv tool` on it with
   that tool's move (`uv tool upgrade <tool> --python <minor>`, as for a managed
   runtime). The tools are named in full because no other finding lists them and no
   venv rebuild reaches them. It is never removed
   unattended, because it may serve things the scan cannot see: `py -3.12`, scheduled
   tasks, app plugins. Globally pip-installed packages go with it, and so do their
   console scripts on PATH; the detail lists them. If `uv` itself runs from that
   interpreter (a `pip install uv`), the detail says so. Install standalone uv first
   (`winget install astral-sh.uv`), and move the CLIs still in use to
   `uv tool install --python <system minor>`. Otherwise the uninstall takes uv with it.
   If the old system Python was removed anyway, `winget uninstall` leaves its `Lib\` and
   `Scripts\` behind, and its PATH entries too. The pip-installed `uv.exe` there is a
   native binary, so it keeps working and quietly shadows the standalone uv, while every
   other console script there points at a `python.exe` that is gone. A `uv tool` that
   was still on it can no longer be moved with `uv tool upgrade <tool> --python <minor>`:
   measured, that fails with "`<tool>` is missing a valid environment". Reinstall it
   instead with `uv tool install --force --python <minor> <tool>`. The `Leftover`
   findings handle it in three parts:
   - **PATH** — a `Fix`: `-Apply` drops the user-PATH entries, but only when uv also lives
     elsewhere. If the leftover holds the only uv, this is a `Todo`: install
     standalone uv first. Machine-PATH entries need an elevated shell.
   - **Dead CLIs** — a `Decision`, grouped by the package that owns them, with evidence
     of which are still called. "Called" means a local script, task runner, MCP config
     or VS Code task invokes the name as a command. CI files and `package.json` don't
     count, and neither do `uv run <name>` calls, which use the project venv's copy.
     For pre-commit, the evidence is its config files plus the git hooks that fall back
     to the `pre-commit` on PATH: those whose `INSTALL_PYTHON` is gone or lacks
     `pre_commit`. Ask which to keep, then pass `-ReinstallTool <package>,…`. Each one
     becomes `uv tool install --python <system minor>`.
   - **Directory** — deleted only with `-RemoveLeftover <dir>`, and refused while it is
     still on PATH or in use.
   The leftover is also found after its PATH entries are gone, by scanning the standard
   install roots, so a later run still sees it.
   **pre-commit hooks** are checked on every run. A hook records the interpreter it was
   installed with. If that interpreter lacks `pre_commit`, the hook fails outright,
   because the hook template falls back to PATH only when the interpreter is missing.
   A hook pointing at a moved venv runs whatever `pre-commit` PATH yields. A venv rebuild
   without the dev group breaks a hook just as surely as an uninstall does. With a live
   `pre-commit` on PATH, re-running `pre-commit install` is a `Fix`. The script lifts its
   own git guards for that call, since pre-commit refuses to install while
   `core.hooksPath` is set.
   **prek hooks** are never judged by pre-commit's template: a prek hook has no
   `INSTALL_PYTHON`, and measured, a fresh one was reported as broken with
   `pre-commit install` offered over it. That install moves prek's hook to
   `pre-commit.legacy` and calls it from its own, and on Windows pre-commit cannot
   start that `#!/bin/sh` script ("Executable `/bin/sh` not found"), so every commit
   fails. A repo runs its hooks with prek when its hook is prek's, its
   `pre-commit.legacy` is, it has a `prek.toml`, its `pyproject.toml` lists `prek`, or
   its `CONTRIBUTING.md` says `prek install`. Such a repo with pre-commit's hook
   installed is a `Fix`: `-Apply` runs
   `prek install -f`, as the contributing guide does; `-f` also removes the legacy
   hook, which prek would otherwise keep running. This is the runner drift
   `python-project-audit` reports for the installed shim, so the two agree. A
   `pre-commit.legacy` that is not prek's stays, as a `Todo` to inspect, and so does a
   hook that is neither prek's nor pre-commit's generated one (a hand-written hook,
   husky's or lefthook's shim): both are recognized by their generator's header line,
   since `prek install -f` would overwrite the one and delete the other. A prek hook
   whose prek is gone, with none on PATH, is a `Todo` to install prek.
   Another app's private uv runtime is not a system Python. That
   covers one under a `cpython-3.x…` directory registered as `Astral/CPython…` (e.g.
   remio's) and its trampolines in uv's bin dir (`~\.local\bin\python3.11.exe`). Both
   are skipped; they belong to `dev-disk-reclaim`.
7. **Cache** — `uv cache prune`, only when there is something to prune. Prune has no dry
   run, so the script counts what it would remove — outdated `<bucket>-vN` dirs, cached
   environments, source revisions their `revision.rev`/`.http` pointer no longer names,
   and archives no cache link (Unix symlink, Windows `archive-v0/<id>` link file) refers
   to — and reports `OK` at zero, even while uvx MCP servers run from the cache: they
   block a prune, not a count. Only a non-zero count with such processes is `Blocked`,
   and its detail says what is waiting. On a large cache the prune takes many minutes (measured:
   over 10 on a cache that had served months of `uvx` MCP servers). It holds the cache
   lock the whole time, so every other uv command, `uv tool list` included, waits behind
   it. Run `-Apply` in the background and do not read a waiting uv as a hang. Then deletes leaked `builds-v0\.tmp*` build envs that
   prune skips. Only those older than an hour with no process running from them — a
   young one may be another uv's build in progress.

### 3. Todos and decisions

A `Todo` is not a question. Present all of them as one list, each with its project and
the step its `Detail` names, grouped by kind: flags to pass (`-RebuildProject`,
`-RepinProject`), checkouts or forks to update, lock bumps, commands to run. Then offer
to do them in one confirmation. Name the origin owner of each rebuild and re-pin:
rebuilding a repo runs its build code, and re-pinning a repo you do not own leaves a
change you cannot upstream. Updating a checkout follows the rules below (fetch, never
pull without a go-ahead, hand a conflict to the user).

Present `Decision` findings as a multi-select (`AskUserQuestion`, `multiSelect: true`),
one option per item, labeled with the project name and described from its `Detail`.

Then run exactly what was confirmed or ticked:

```powershell
pwsh -File <skill-dir>/scripts/Repair-PythonUv.ps1 -Apply -RepinProject <dir>,<dir> -RebuildProject <dir>,<dir> `
    -ReinstallTool <package>,<package> -RemoveLeftover <dir>
```

A checkout is not always what the repo says. Its pin may be a local edit, and its branch
may be behind a re-pin or lockfile change already pushed from another machine — repairing
from it repeats or undoes that work. So before judging a low pin or offering a venv
rebuild, the script fetches that repo (once, non-interactively; `-NoFetch` skips it) and
compares against the remote:

- A pin that is an **uncommitted local edit**, that the tracking branch changes, or that
  is older than what the remote default branches (`upstream`, `origin`) pin, is a
  stale-checkout `Todo` — even when `requires-python` would make a managed runtime
  legitimate, since that cap is exactly what hid a local `3.12` edit in a repo whose
  `main` pins `3.13`. Never `-RepinProject`.
- A venv whose checkout is behind its tracking branch in `.python-version`,
  `pyproject.toml` or `uv.lock` is a `Todo` too, and `-RebuildProject` refuses it: a
  rebuild would build the old lock. The same holds when a remote default branch changed
  one of those files after the checkout's branch forked off it. A feature branch level
  with its own tracking branch looks current, while the re-pin or lock bump landed on
  the default branch after it forked. (`analyze-skill-provider`: the checkout sat on a
  merged feature branch whose lock predated the 3.14 migration.) A venv kept on an old
  runtime by its `requires-python` cap or its pin is checked the same way, since the
  remote may have lifted the cap already (`Zammad-MCP`: `origin/main` had dropped
  `<3.14`, and the checkout, left diverged by a force-push, still carried it).

- A **fork** is also judged against its parent: the `upstream` remote, or, if there is
  none, the GitHub parent `gh api repos/<owner>/<repo>` reports. That parent is fetched
  into the private ref `refs/python-uv-doctor/parent`; no remote is added. If the parent
  changed `.python-version`, `pyproject.toml` or `uv.lock` since the fork's merge base,
  the pin or venv is a "resync the fork first" `Todo`, and `-RepinProject` and
  `-RebuildProject` refuse it. Upstream has often already done the re-pin or lock bump.
  Making it locally adds a redundant edit that then conflicts with the resync.
  The detail always says whether the sync already happened from another machine: it
  names any branch of the fork on `origin` that already contains all of the parent
  branch (`upstream/main`), or says that none does. It names the remotes and branches
  instead of saying "parent", which reads as jargon. It also lists the user's open PRs to the parent that touch
  `.python-version`, `pyproject.toml` or `uv.lock`, with their mergeable state. Such
  a PR may already carry the move, or have been overtaken by the parent. Measured
  2026-12-12: a fork's FastMCP 4 + Python 3.14 PR sat open and conflicting after the
  parent merged its own FastMCP 4 migration, crediting that PR, while keeping its
  `<3.14` cap. Settle the PR first: rebase it onto the parent and keep only what the
  parent lacks (here the Python cap), or close it. Then resync the fork.
  (`dicom-mcp`: upstream's lock already had a 3.14-ready `pydantic-core`, while the
  fork's needed a "fix".)
- **A fork that never took back its own merged PRs** is a `Fork` `Todo`. This check
  runs only on repos that already have a pin or venv finding, so no repo is fetched or
  queried just for it. That keeps git and gh out of repos where there's nothing to fix,
  and that's also where a missed realignment matters: under the fix about to be judged. The PRs are the user's PRs the
  parent merged (`gh pr list --author <origin owner> --state merged`, whose
  `mergeCommit` covers merge, squash and rebase merges). Without `gh`, GitHub's
  `Merge pull request #N from <owner>/` subject is the fallback. A fork flagged here is
  missing those PRs' merge commits, even when it carries its own copy of the PR's
  commits. That is the usual trap: the fork looks current, while the parent's merge,
  often with a regenerated `uv.lock`, never came back. (`dicom-mcp`: its own `4533b04`
  was the PR #23 refactor, but the merge that came with upstream's lock was missing.) Realign
  first: merge the parent into the fork's default branch, push, then judge pins and
  locks. If upstream's lock still blocks the system minor after that, fix it on the fork
  and offer the same change upstream as a small PR.
- **A stale checkout of a fork that is itself current** is not a fork to resync. Behind
  the parent is measured from `HEAD`, so the script also asks whether the fork's own
  default branch on `origin` already contains the parent. If it does, the detail says
  to update the checkout from `origin`, and no `Fork` finding is raised. A checkout
  both behind and ahead of its tracking branch is reported as diverged: the remote
  branch was rewritten, or the local commits are unpushed. Compare them
  (`git cherry <tracking branch> HEAD`) before any reset, and leave the reset to the
  user. (`dicom-mcp`: `origin/master` held all of `upstream/master`; the local
  `master` was 10 ahead and 17 behind it.)

The script **fetches but never pulls**: the working tree is the user's and may hold work
in progress, a feature branch, or unpushed commits. Updating it is the user's call — or
yours on their go-ahead — then re-run. A resync of a fork is a merge or rebase onto the
parent, which can conflict with the fork's own commits. Look at it (`git merge-tree
--write-tree --name-only HEAD <parent ref>`) and hand a conflict to the user. Do not
resolve it as part of this skill.

**The script runs git only in repos it has vetted, and pins every call to them.** Every
git call reads the repo's `.git/config`. Keys there can run commands: a credential
helper `!cmd`, `core.gitProxy`, `core.alternateRefsCommand`, a remote's `vcs` helper,
filter and diff drivers. Others can reach a UNC share: `include.path`, `core.worktree`,
`objects/info/alternates`. `.git/config` doesn't travel with a clone, but it does with
an archived repo. So before git runs anywhere, the script checks three things by
reading files only:

- `.git`, and every git dir it points to, is local and not a link.
- Alternates are local.
- Every config key is on an **allowlist** of keys that only store data, read with
  `git config --file … --no-includes`.

A denylist of dangerous keys is never complete, so an unknown key fails closed: the
repo becomes a `Git` `Todo` naming the keys, no git runs in it, and its pins and
venvs count as stale. When a harmless tool key turns up there, such as `glab-resolved-*`
or GitKraken's `gk-*`, extend the allowlist; never switch it to a denylist. Every git
call then names the vetted repo (`--git-dir`/`--work-tree`, and `GIT_DIR` for
`pre-commit install`), so git never runs its own discovery. Discovery is where a
differential hides: git skips a `.git` it deems invalid and keeps walking up, possibly
to a repo whose config was never read. The calls also run under a transport allowlist
of https and ssh only, which shuts out `ext::`, `git://` and `file://` or path remotes.
A `\\host\share` remote would hand that host your NTLM hash.

**Never pass `-NoFetch` except offline.** The re-run after a pull or a re-pin is exactly
when the remote matters, and every git note in the detail says `(fetched just now)` or
`(NOT fetched …)`. Report the remote state only from a fetched run. When you check a
remote ref by hand, do it from PowerShell, not Git Bash: MSYS path conversion mangles
`git show origin/main:.python-version` into an empty result, which reads as "no pin".

A venv rebuild is offered for a `.venv` with a `uv.lock` sitting on a managed runtime the
system Python can replace, on an older system Python, or on an interpreter that is gone. A venv not rebuilt keeps its
runtime alive: step 6 does not uninstall a runtime a venv still points at.

The edits stay uncommitted. Never commit them as part of this skill.

Other todos: an MCP config pinning `--python 3.x` (edit the config), a runtime kept only
by `uv tool` environments (run the `uv tool upgrade … --python` command its detail names,
then re-run), and, where no package manager is available, a missing or outdated system
Python (install the named minor, then re-run). Other decisions: a working venv without
`uv.lock` (cannot be rebuilt faithfully — keep it, or delete it by hand), and an older
system Python (run the uninstall command its detail names once nothing listed still uses
it). A broken one without `uv.lock` is no decision: `-Apply` deletes it (step 4).

### 4. Blocked items

A `Blocked` runtime or cache means a process is running on it — almost always an MCP
server launched by Claude Desktop, an editor, or another Claude Code session. **Never
kill these processes.** Tell the user which app to quit (the detail names the PIDs and
executables), then re-run `-Apply`. After the restart the servers come back on the system
Python, which is the point.

When the host is Claude Code itself (the current session included), re-running the skill
cannot work: every Claude Code session starts its plugin MCP servers at launch, so they hold
the cache again before the skill runs. Trace each PID's parent chain to the `claude.exe` that
owns it, and name every host, Claude Desktop and each Claude Code session alike. Then hand
over the script command: the user quits all of them, runs `-Apply` from a plain terminal, and
lets the prune finish (it can take many minutes) before starting any Claude app again.

## Rules

- **Report before apply, every time.** The two machines differ; never assume one's
  findings for the other.
- **Do not delete scanner-flagged interpreters by hand.** Deleting a runtime a venv
  points at breaks the venv and re-downloads the runtime. Let step 6 decide.
- **Do not add scanner exclusions** for uv paths. Fix the cause.
- **App-bundled interpreters** (pgAdmin, Azure CLI) and disk-space work belong to the
  `dev-disk-reclaim` skill, not this one; that skill only sizes the uv cache, runtimes and
  pip guard and hands them here. When the flagged path is
  `PostgreSQL\<major>\pgAdmin 4\python\python.exe`, still run the report here, since the
  uv side may have findings of its own. Then follow that skill's
  `references/satellite-python.md`, section 4: reinstall PostgreSQL as command-line tools
  only and pin the package in winget, because a bulk upgrade otherwise restores the full
  install. Its open end, whether the pin alone holds, is recorded there.
