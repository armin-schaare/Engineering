---
name: dev-disk-reclaim
description: >-
  Reclaim disk space on a developer workstation that is running out — the areas OS
  cleaners handle (temp dirs, Recycle Bin, Windows component store, crash dumps) and the
  larger ones they miss: container build caches, Docker volumes, the WSL2 VHDX and
  package-manager caches (cargo, npm, Gradle, Go). Ranks targets by bytes actually
  reclaimable, states the regeneration cost of each deletion, and compacts virtual disks
  so the host drive gets the space back; sizes the uv cache and runtimes and hands them
  to python-uv-doctor. Also triages extra Python installs that endpoint scanners such as
  FortiClient flag, without breaking the app that ships them. Use when a drive is full or
  nearly full, when Docker or the WSL disk image has grown large, or when an endpoint
  scanner flags Python installs; invoke with /dev-disk-reclaim.
metadata:
  requires: >-
    python-uv-doctor
---

# Dev Disk Reclaim

On a developer workstation the reclaimable bytes are almost never where a disk cleaner
looks. Windows Disk Cleanup, Storage Sense and third-party cleaners walk the filesystem
they can see, so they find a few gigabytes of temp files and browser cache — and then
report a single 124 GB `ext4.vhdx` as one opaque file they can do nothing with.

The space is behind **indirection layers**: a VM disk image, a container volume, a
build cache living inside a running builder container, a package cache whose files are
hardlinked into a hundred project virtualenvs. Each layer hides its contents from the
host's accounting and needs its own tool to release them.

This skill is that set of tools plus the ordering rules that make them actually free
space instead of appearing to.

---

## The three rules

### 1. Rank by *reclaimable*, not by size

Folder size is a bad proxy for what you get back.

- A **40 GB `uv` archive cache** whose files are hardlinked into live project `.venv`s
  frees close to **zero** when pruned — the last link has to go before the extent is
  released.
- A **75 GB buildx build cache** frees the whole 75 GB, because nothing else references it.

Always ask the owning tool what it considers reclaimable (`docker buildx du`,
`docker system df -v`) before ranking by `du`. The uv cache is the exception this skill
does not answer: `uv cache prune` has no dry run (an earlier version of this skill
suggested `--dry-run`, which uv rejects), so its yield is counted by
[python-uv-doctor](../python-uv-doctor/SKILL.md).

### 2. Every deletion carries a regeneration cost — state it

Three tiers, and they are not interchangeable:

| Tier | Meaning | Examples | Rule |
| --- | --- | --- | --- |
| **Regenerable** | Recreated automatically on next use; cost is time and bandwidth | build caches, package caches, hook envs, `target/`, `node_modules`, `.venv` | delete freely |
| **Reproducible** | Recreated only by re-running a deliberate command | Docker images, WSL distros, tool-managed Python runtimes | delete after checking who depends on it |
| **State-bearing** | Holds the only copy of something | Docker volumes with dev DB data, `.env` files, unpushed branches, VM home dirs | **never** delete as part of a space sweep |

The failure mode is a *named* Docker volume that looks like cache and is actually the
only copy of a development database. `docker system prune --volumes` does not know the
difference. This skill does not delete volumes without naming each one first.

### 3. Freeing bytes inside an indirection layer does not free them on the host

This is the rule that generic cleaners get wrong, and it is where the biggest wins are.

A **WSL2 VHDX grows to its high-water mark and never shrinks.** Deleting 70 GB inside the
distro frees 70 GB of ext4 — and exactly 0 bytes on `C:`. Reclaim is always two steps:

```text
Step 1  free the bytes inside   (docker buildx prune, docker volume rm, rm -rf)
Step 2  compact the disk image  (wsl --shutdown, then diskpart compact vdisk)
```

Step 2 without step 1 reclaims nothing. Step 1 without step 2 reclaims nothing *visible*.
Both, in that order, reclaim everything.

The same shape applies more weakly to hardlink-backed caches: pruning the cache index
frees space only once the last hardlink into it is gone, so stale project `.venv`s must
go **before** python-uv-doctor prunes the uv cache, not after.

---

## Workflow

### Phase 0 — Measure (read-only, always first)

```powershell
pwsh -File <skill-dir>/scripts/Scan-DiskReclaim.ps1
```

Probes the catalog in [references/reclaim-catalog.md](references/reclaim-catalog.md),
sizes each existing target (via `robocopy /L`, which is an order of magnitude faster than
`Get-ChildItem -Recurse` on million-file caches), interrogates Docker and WSL for their
own reclaimable figures, and prints one table ranked by reclaimable bytes with the
regeneration tier attached.

| Switch | Effect |
| --- | --- |
| `-IncludeProjectSweep` | Also size per-project build output (`node_modules`, `target`, `.venv`, `bin`/`obj`) under your source roots, including each agent worktree under `<repo>/.claude/worktrees/` (one cold build each, below the walk's depth limit). Each git-ignored directory becomes a `Decision`: one per directory of `-BuildItemMinGB` (default 1) or more, the rest grouped into one |
| `-TopFolders` | Additionally rank the largest folders under `-TopFoldersRoot`, to catch space the catalog does not know about |
| `-MinMB <n>` | Suppress findings below this size (default 100) |
| `-Json` | Machine-readable output |

Source roots default to `permissions.additionalDirectories` in `~/.claude/settings.json`;
pass `-ProjectRoot` to override. A full scan takes several minutes — most of it spent
walking package caches that legitimately contain millions of files.

Do not skip this. The ranking is different on every machine, and acting on assumptions
about which cache is biggest wastes the expensive operations on the small ones.

The report ends with a **NEXT STEPS** block containing the actual commands for *this*
machine — one item per thing you can do, each with its own runnable command, plus the
verbatim command for anything no target can do safely (a vendor uninstaller) and for the
prevention items. Follow it rather than re-deriving the plan; a report that names a
problem without naming its fix is half a tool.

> [!IMPORTANT]
> **When relaying the plan to a user in chat, do not paste the console block.** Terminal
> output arrives as one undifferentiated code block, so the prose and the commands are
> welded together and *nothing in it can be copied and run* — the reader has to hand-edit
> every command out of the surrounding sentences. That defeats the entire point of
> printing commands.
>
> Instead run `-Json` and drive the conversation from the `Plan` array and `AutoBatch`
> summary, following the contract below.

### Who executes what

Every plan item is classified by **who can execute it**, not by what kind of thing it is.
Handing a user a flat list of commands makes them work out, line by line, which ones are
theirs to run — so the plan does that sorting instead.

| `Kind` / `Auto` | What to do with it |
| --- | --- |
| `Diagnostic` | Read-only: **run it immediately**, unprompted — don't ask permission first, and don't just print the command. Present the result, act on what it says, and ask how to proceed where it leaves a choice. |
| `Reclaim`, `Auto: true` | **Do not list these individually.** State the combined expected gain from `AutoBatch` (`HostGB`, and `InsideVmGB` separately — those bytes do not reach the host until the disk is compacted), name what it covers in one sentence, and ask once whether to run it. When quoting a figure that is split across the host and the VM disk, say **explicitly** whether the batch you are offering includes the VM-disk items and whether compaction is part of it — a bare "3.2 GB plus 0.6 GB inside the image, shall I run it?" leaves the reader unable to tell what they are approving. On yes, run `AutoBatch.Command` **and every entry in `AutoBatch.ExtraCommands`** — the latter are auto-runnable items (e.g. `yarn cache clean`) that are not `Invoke-DiskReclaim` targets and so cannot ride along in the combined call. |
| `Reclaim`, `Auto: false` | **Hand over.** One bullet each with its `Why`, its `Blocker` (the reason it can't be automated — elevation, an interactive installer, sessions that must be closed first), and its `Command` in a fenced block of its own. |
| `Decision` | **Ask, do not instruct.** (Manifest-less venvs, and project build output under `-IncludeProjectSweep`.) Present these as a multi-select (`AskUserQuestion`, `multiSelect: true`) — one option per item, labeled with its name and size, described from its `Why` — then delete exactly what was ticked. Handing over a delete command per item makes the user do the clerical work of a choice you could simply have offered. |
| `Delegate` | **Owned by another skill; never part of the batch.** Quote the size and what was found (from `Why`), then hand over to [python-uv-doctor](../python-uv-doctor/SKILL.md): after the batch, run its read-only report (`Command`) and follow that skill's workflow — it decides whether anything is pruned, deleted, upgraded or uninstalled. See [uv belongs to python-uv-doctor](#uv-belongs-to-python-uv-doctor). |

**Decisions are asked, never listed.** `Plan` items with `Kind: "Decision"` carry a `Path`
and exist because only the user can settle them — a virtualenv with no manifest cannot be
rebuilt, so deleting it is irreversible and no heuristic is entitled to decide. Offer them
as ticks, then run the selection through:

```powershell
Invoke-DiskReclaim.ps1 -Confirm:$false -Target SelectedVenvs -VenvPath <the chosen paths>
```

That target deletes only the paths named and refuses any lacking a `pyvenv.cfg`.

Project build output (`-IncludeProjectSweep`) arrives the same way, as `Decision` items
whose `Paths` array names the directories; a grouped item carries several. The cost is a
rebuild, not data, but only the user knows which project they are working in today. Run
the ticked ones through:

```powershell
Invoke-DiskReclaim.ps1 -Confirm:$false -Target SelectedBuildOutput -BuildPath <the chosen paths>
```

Both the scan and the target refuse a directory that git does not ignore, that holds a
tracked file, that sits outside a git work tree, or that a running process executes
from: `bin`, `dist` and even `target` are tracked source in some repos, so the name alone
proves nothing. `.venv` is never offered here; it belongs to the venv targets.

The same sweep finds **stray project copies**: a folder directly under a source root that
looks like a project but has no `.git`, while a git repo of the same name sits under
another root — a leftover from a move between hosts, an unpacked archive, a pre-git
prototype. Its build output is refused above, so the copy as a whole is the reclaim. Each
becomes a `Decision` carrying its evidence: how many files match the twin's working tree,
how many are stored somewhere in the twin's history, and which exist **nowhere in git**,
with credentials called out. It also says whether one of the twin's remotes actually
answers (`git ls-remote`, non-interactive) — a remote that responds is what shows the
project is kept off this machine; with none, the twin may be the only other copy. Run the
ticked ones through `-Target SelectedStrayCopies -StrayPath <paths>`, which re-checks that
each is still a stray copy and not in use.

> [!WARNING]
> "The project lives in the other repo" is not evidence that the copy is disposable. The
> first one found was a pre-git prototype: 78 of its files (older sources, PDFs, OAuth
> client secrets) were neither in the twin nor anywhere in its history. Present the
> nowhere-in-git list before asking, and never tick one on the user's behalf.

> [!NOTE]
> Every size in the scan is measured without following symlinks or junctions. A pnpm
> `node_modules` is thousands of symlinks into `.pnpm`; followed, one measured 177 GB
> instead of 0.8 GB, and a junction back to its own parent made a single tree loop for
> over an hour.
`AskUserQuestion` takes between two and four options, which shapes how to ask:

- **two to four items** — one multi-select, one option each.
- **more than four** — ask in batches, ordered largest first. Never drop the tail silently.
- **exactly one** — a multi-select is impossible, so ask it as a plain two-option choice
  (delete / keep). Do not pad the list with a filler option to reach the minimum.

`Plan[].Command` is deliberately self-contained — absolute path, no variables — so each
block works standing alone. The console view's `$reclaim = …` shorthand exists only to
fit the terminal width; do not reproduce it in chat, where it would make every subsequent
block depend on an earlier one.

Present **every** blocked item. Truncating to "the interesting few" drops precisely the
ones that need a human.

The report ends with a **Hygiene** block — findings worth zero bytes that nonetheless
decide whether the bytes come back. These deliberately bypass the size filter and the
ranking, because a list sorted by reclaimable size drops them first and they would then
only ever be seen by someone who took the Python path:

```text
HYGIENE -- no bytes to reclaim, but this is what stops them coming back
 [!!] pip global-install guard
      NOT set: a bare `pip install` outside a venv silently fills the global
      site-packages. python-uv-doctor sets it (step 1, Guard).
```

A missing guard also joins the `Delegate` item, since python-uv-doctor owns
`PIP_REQUIRE_VIRTUALENV`; this skill only reports it.

### Phase 1 — Free, in ranked order

```powershell
# what can be reclaimed, and what each one costs
pwsh -File <skill-dir>/scripts/Invoke-DiskReclaim.ps1 -ListTargets

# preview first — nothing is destructive under -WhatIf
pwsh -File <skill-dir>/scripts/Invoke-DiskReclaim.ps1 -Target BuildxCache,NpmCache,OsTemp -WhatIf

# then execute
pwsh -File <skill-dir>/scripts/Invoke-DiskReclaim.ps1 -Target BuildxCache,NpmCache,OsTemp
```

`-Interactive` gives the menu-driven walkthrough for working down the list by hand.
Every target is opt-in by name; there is no "clean everything" switch, deliberately.

> [!IMPORTANT]
> `Invoke-DiskReclaim.ps1` asks for confirmation before each step. An agent's shell is
> non-interactive and cannot answer, so there every step is skipped with a
> `ShouldProcess` error. Pass `-Confirm:$false` once the user has approved the targets —
> the commands in the scan's `Plan` and `AutoBatch` already carry it. `-WhatIf` needs
> nothing extra.

Order matters within this phase: anything living **inside** the WSL2 disk must be freed
before Phase 2, and anything hardlinking **into** a cache must go before that cache is
pruned.

### uv belongs to python-uv-doctor

Everything uv is [python-uv-doctor](../python-uv-doctor/SKILL.md)'s: the uv cache, the
leaked `builds-v0\.tmp*` build environments in it, uv-managed runtimes (upgrade,
uninstall, `python-preference`, pins) and the pip guard. This skill sizes them — the
archive cache, the leaked builds with their count, the runtimes — and reports them as one
`Delegate` plan item. It never prunes the cache, deletes a build environment, upgrades or
uninstalls a runtime, or sets `PIP_REQUIRE_VIRTUALENV`; there is no `Invoke-DiskReclaim`
target for any of them.

Hand over **after** the Phase 1 batch: `StaleVenvs` drops the venvs' hardlinks into the
cache and their backlinks to runtimes, which is what the doctor can then collect. Run its
read-only report (`/python-uv-doctor`, or `Repair-PythonUv.ps1 -Json`) and follow its
workflow; if it finds nothing worth doing, the space stays where it is.

> [!WARNING]
> `uv cache prune` does **not** clear `builds-v0` — an earlier version of this skill said
> it did, yet a measured prune left all 711 leaked build environments in place, because
> they are not cache entries.

### Phase 2 — Compact the virtual disks

Only after Phase 1, and only if a VHDX was freed into:

```powershell
pwsh -File <skill-dir>/scripts/Invoke-DiskReclaim.ps1 -Target WslCompact
```

Stops WSL, compacts the VHDX with `diskpart compact vdisk`, and reports before/after.
Expect this to take several minutes on a 100 GB+ image.

> [!IMPORTANT]
> If the Docker daemon runs rootless **inside** WSL2 — the topology the
> `docker-wsl2-setup` skill configures — then `wsl --shutdown` stops Docker with it. The
> logon task restarts the distro at next sign-in; to bring it back immediately, start the
> distro again and confirm `docker version` responds before assuming anything broke.

### Phase 3 — Verify

Re-run the scanner. Compare free space against the Phase 0 figure and against what each
tool claimed it would release. A target that reported 40 GB reclaimable and returned 2 GB
was hardlink-bound — the remaining links are still out there, and that is a finding, not
a failure of the tool.

---

## Safety rails

Never touched by any script here, and never touch them by hand during a space sweep:

- **Docker volumes with data in them.** Listed, sized and named in the report; removal is
  a separate deliberate act per volume.
- **`pagefile.sys` / `swapfile.sys`.** Managed by Windows; "reclaiming" them trades disk
  for stability.
- **`hiberfil.sys`.** Disabling hibernation frees RAM-sized bytes but breaks fast startup
  and sleep-to-disk. Report it; let the user decide.
- **`WinSxS`.** Never delete by hand. Only `Dism /Cleanup-Image /StartComponentCleanup`
  is supported, and `/ResetBase` makes installed updates non-removable — flag that
  trade-off before running it.
- **Anything under a source root that git does not consider ignored.** Build output is
  regenerable; an untracked file is somebody's work.
- **Bundled interpreters and runtimes inside an installed application.** See below.

---

## Satellite Python installs

An endpoint scanner (FortiClient, Defender for Endpoint, Qualys) reports every
`python.exe` on the box with its file version and flags the CVEs for that CPython patch
level. On a machine with `uv`, pre-commit hooks and a few bundled apps that is easily
**several hundred interpreters**, almost none of which is an "installation" in any
meaningful sense.

The scanner's report is not actionable as written, and the intuitive fix — delete the
flagged `python.exe` — breaks applications in ways that surface weeks later.

```powershell
# full sweep
pwsh -File <skill-dir>/scripts/Audit-PythonInstalls.ps1

# or paste one path straight out of the scanner's report
pwsh -File <skill-dir>/scripts/Audit-PythonInstalls.ps1 -Path 'C:\...\python.exe'
```

Enumerates every interpreter, classifies it **by owner**, and cross-references each
tool-managed runtime against the project virtualenvs that depend on it (by reading the
`home =` line out of every `pyvenv.cfg`), so you can see what would break before removing
anything.

> [!IMPORTANT]
> Backlink counting must resolve reparse points on both sides. `uv` publishes an
> unversioned alias directory (`cpython-3.13-…`) as a **junction** to the fully-versioned
> one (`cpython-3.13.13-…`), and a venv records whichever path it was handed. Comparing
> the raw strings reports a runtime with a dozen dependents as having zero — and
> "uninstall this orphan" is then advice that breaks every one of them.

The decisive question is never "where does it live" but **"who regenerates it":**

| Class | Looks like | Disposition |
| --- | --- | --- |
| **Primary managed install** | `%LOCALAPPDATA%\Programs\Python\Python3xx` (WinGet) | Keep. `winget upgrade` patches it. |
| **Runtime-manager-owned** | `%APPDATA%\uv\python\cpython-*` | **Never delete by hand** — deleting breaks every venv that points at it. Hand to [python-uv-doctor](../python-uv-doctor/SKILL.md), which upgrades the minors in use and uninstalls what nothing uses. |
| **uv cache interpreter** | `uv\cache\builds-v0\.tmp*`, `uv\cache\archive-v0\*` | Hand to python-uv-doctor. Not "delete freely", as this table once said: a young `builds-v0` entry may be a build in progress, so the doctor deletes only those older than an hour with no process running from them. |
| **Regenerable tool env** | `%LOCALAPPDATA%\prek\hooks\*`, `~/.cache/pre-commit/*` | Delete freely — rebuilt on next run. Much of the scanner's *count* is here. |
| **App-bundled interpreter** | `PostgreSQL\**\pgAdmin 4\python`, `Azure\CLI2\python.exe` | **Never delete the file.** Either upgrade the host app so it ships a patched interpreter, or — if the component is optional and unused — uninstall that component through the app's own uninstaller. |
| **Execution-alias stub** | `WindowsApps\python.exe`, 0 bytes | Not an interpreter. A reparse point to the Store installer. Disable under *Settings → Apps → App execution aliases*. |

### Packages that accumulate in a global Python

A related leak, same theme: `pip install` with no venv active drops packages into a global
site-packages, where they are invisible to disk cleaners, shadow project dependencies, and
add to the CVE surface reported against that interpreter.

```powershell
# report only -- changes nothing
pwsh -File <skill-dir>/scripts/Clear-GlobalPythonPackages.ps1

# sweep
pwsh -File <skill-dir>/scripts/Clear-GlobalPythonPackages.ps1 -Execute
```

The sweep is the symptom; a missing `PIP_REQUIRE_VIRTUALENV=true` is the cause, and
python-uv-doctor sets it — this script only reports whether it is set. A machine that has
moved to `uv` for everything tends to sit at the floor already — worth *verifying* rather
than assuming, since the check is free.

> [!CAUTION]
> The obvious implementation of this — `pip freeze`, then `pip uninstall -y` everything
> that is not on a keep-list, against `sys.executable` — is a trap. It targets whichever
> interpreter runs it, so with a venv active it wipes **that venv** instead. This script
> asks each interpreter whether `sys.prefix != sys.base_prefix` and refuses virtualenvs,
> `uv` tool environments, hook environments and app-bundled interpreters, because in every
> one of those the installed packages are the point rather than the litter. Auto-discovery
> targets primary managed installs only; anything else must be named explicitly.
>
> It also uses `pip list --format=json` rather than `pip freeze`: freeze omits
> pip/setuptools/wheel by default and emits non-`==` lines for editable and direct-URL
> installs, which a `"==" in line` filter then silently drops.

### A runtime pinned by a `uv` tool environment

The audit counts a `uv` tool environment as a holder of the runtime it runs on. Moving
the tool off that runtime is python-uv-doctor's: it reports such a runtime as a `Decision`
and names the command that moves the tool. Plain `uv tool upgrade --all` does not.

### The ordering that actually clears the report

Deleting regenerable hook environments silences the scanner only until the next
`prek run` rebuilds them **from the same vulnerable runtime**. The fix is upstream-first:

```text
1. run python-uv-doctor              # patch the runtime the envs are built from
2. delete the derived hook envs      # prek / pre-commit cache
3. let them rebuild on next use      # now on the patched runtime
```

Doing 2 without 1 is a loop.

Full per-owner detail, including the pgAdmin component-removal recipe and the rule
against adding scanner exclusions, is in
[references/satellite-python.md](references/satellite-python.md).

> [!WARNING]
> Do not resolve a scanner finding by excluding the path. An exclusion hides a real
> unpatched interpreter that an attacker can still invoke. Upgrade it, hand it to
> python-uv-doctor, or uninstall the component that ships it.

---

## Worked example

A full run on a Windows 11 workstation that had **29.1 GB free of 325 GB (9.0%)**.

| Step | What it did | Effect on `C:` |
| --- | --- | --- |
| `BuildxCache` | 75.37 GB → 0B in the builder; its volume 71.99 GB → 76.98 MB | **+0.01 GB** |
| `OsTemp`, `NpmCache`, `GoCache`, `CargoCache` | temp 2.04→0.38, npm 1.31→0.43, go-build 0.48→0, cargo 0.39→0.06 | +3.52 GB |
| `VSCodeExtensions`, `VSCodeWorkspaceState`, `HookEnvs`, `RecycleBin` | 4 superseded extension versions, 5 dead workspaces, 20 hook envs | +1.12 GB |
| `WslCompact` | `ext4.vhdx` 124.33 GB → 8.57 GB | **+115.8 GB** |

**Result: 29.1 GB → 149.5 GB free (9.0% → 46.0%), +120.4 GB.**

Read the first and last rows together — they are the whole argument. The single largest
item on the machine took one command to release and returned **10 MB**, because every one
of those bytes was freed *inside* a VHDX that had never once shrunk. The same bytes
arrived four steps later, when something finally compacted the image.

Note also that compaction reclaimed **115.8 GB while the cache pruned was only 75 GB**.
The extra ~40 GB was high-water-mark slack accrued over the machine's lifetime — images,
containers and layers deleted long ago whose space the VHDX had silently kept. So this
was not one large win; it was *every* deletion ever made inside WSL, returned at once.

Everything a conventional cleaner could even see totalled under 3 GB. To Disk Cleanup,
Storage Sense or a third-party tool, the other 115.8 GB was a single opaque 124 GB file.

Other findings from the same run, none of which move bytes by themselves:

| Finding | Detail |
| --- | --- |
| `uv\cache\archive-v0` | 40 GB, but hardlinked into live `.venv`s — prunes to far less. Its lock was held by MCP servers belonging to six open editor sessions, which is also why `builds-v0` had grown to ~700 leaked `.tmp*` build environments. |
| `pgAdmin 4` under PostgreSQL | 671 MB plus a CVE, on an install kept only for `psql`. Removable by reinstalling the package as command-line tools only — not through the uninstaller's component page, which removed `psql` and kept pgAdmin. |
| `cpython-3.13.13` runtime | Looks orphaned; actually reached through a junction by 6 venvs. Removing it would have broken all of them. |

---

## Scripts

| Script | Effect | Destructive |
| --- | --- | --- |
| `scripts/Scan-DiskReclaim.ps1` | Sizes and ranks every target; queries Docker/WSL for reclaimable figures; sizes uv and hands it to python-uv-doctor | No |
| `scripts/Audit-PythonInstalls.ps1` | Classifies every interpreter by owner; maps venv backlinks | No |
| `scripts/Clear-GlobalPythonPackages.ps1` | Reports packages installed globally instead of into a venv; `-Execute` removes them; reports whether the pip guard is set | Only with `-Execute` |
| `scripts/Invoke-DiskReclaim.ps1` | Executes reclaim per named target; `-WhatIf` supported throughout | Yes, per `-Target` |

All four are PowerShell 7, run without elevation except where noted per target
(`Windows Temp`, `Dism`, and `diskpart` need an elevated session).
