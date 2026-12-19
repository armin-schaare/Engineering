# Satellite Python installs

How to turn an endpoint scanner's list of vulnerable `python.exe` files into actions that
reduce real risk without breaking the applications that ship them.

---

## Why the report looks the way it does

Endpoint scanners (FortiClient, Defender for Endpoint, Qualys) walk the filesystem, read
the `FileVersion` resource of every `python.exe`, and map that CPython patch level to its
published CVEs. They do not distinguish an installed interpreter from a copy inside a
throwaway build environment, so a machine using `uv` and pre-commit hooks reports
hundreds of "installations".

Two consequences:

1. **Match findings by path, not by version string.** The reported version is the Win32
   `FileVersion` resource (`3.12.12150.1013`), not the semantic version (`3.12.12`).
   Trying to match on the number leads nowhere; the path identifies the owner.
2. **The count is dominated by regenerable copies.** Clearing them collapses the report
   without changing a single installed application — but only if the *source* runtime is
   patched first, or they rebuild exactly as vulnerable.

---

## Classification by owner

`Audit-PythonInstalls.ps1` assigns each interpreter to one of these. The question it
answers is **"who regenerates this file"**, which is what determines the safe action —
not whether it sits in `Program Files`.

### 1. Primary managed install — keep and upgrade

```text
%LOCALAPPDATA%\Programs\Python\Python3xx\python.exe
C:\Program Files\Python3xx\python.exe
```

Registered under `HKCU:\Software\Python\PythonCore` / `HKLM:\SOFTWARE\Python\PythonCore`
and visible to the `py` launcher. Normally WinGet-managed.

**Action:** `winget upgrade Python.Python.3.xx`. Never delete — it backs your PATH, `py`,
and typically the `uv` and `pipx` executables themselves.

### 2. Runtime-manager-owned — never delete by hand

```text
%APPDATA%\uv\python\cpython-<ver>-windows-x86_64-none\python.exe
%LOCALAPPDATA%\pypoetry\...  |  ~\.pyenv\pyenv-win\versions\...
```

Downloaded by a version manager (`uv`, `pyenv-win`, Hatch). These are
`python-build-standalone` builds, which is why their `FileVersion` looks unusual.

**Action:** hand uv-managed runtimes to
[python-uv-doctor](../../python-uv-doctor/SKILL.md), which upgrades the minors still in use
and uninstalls the ones nothing uses; patch pyenv or Hatch runtimes through that manager.

**What makes one load-bearing is its backlinks.** Every virtualenv records its base
interpreter in `pyvenv.cfg`:

```text
home = C:\Users\<u>\AppData\Roaming\uv\python\cpython-3.13-windows-x86_64-none
```

The audit script scans your source roots for these lines and reports the count per
runtime. A runtime with backlinks is load-bearing: removing it leaves every one of those
venvs with a dangling `home` and a `.venv` that fails to start. Whether one with **zero**
backlinks can go is python-uv-doctor's call, since it also counts `uv` tool environments
and running processes.

### 3. Regenerable tool environment — delete freely, except uv's

```text
%LOCALAPPDATA%\prek\hooks\python-<hash>\Scripts\python.exe
~\.cache\pre-commit\repo<hash>\py_env-*\Scripts\python.exe
%LOCALAPPDATA%\uv\cache\builds-v0\.tmp*\Scripts\python.exe
%LOCALAPPDATA%\uv\cache\archive-v0\<hash>\Scripts\python.exe
<project>\.venv\Scripts\python.exe
```

Caches and throwaway environments, rebuilt on the next hook run, sync, or install.
**This is where most of the scanner's count lives.**

The `builds-v0\.tmp*` entries deserve a specific mention: they are build environments uv
failed to clean up after interrupted or failed operations, and they accumulate
indefinitely — hundreds of directories, each containing a complete interpreter.

**Action:** hook envs — `prek cache clean` / `pre-commit clean` + `pre-commit gc`.
Project venvs — `StaleVenvs`, or delete and `uv sync`. Both uv cache paths go to
python-uv-doctor: `uv cache prune` does **not** remove the `builds-v0\.tmp*` entries, as an
earlier version of this section claimed, so the doctor deletes them itself — only those
older than an hour with no process running from them, since a young one may be a build
in progress.

### 4. Application-bundled interpreter — never delete the file

```text
C:\Program Files\PostgreSQL\<major>\pgAdmin 4\python\python.exe
C:\Program Files\Microsoft SDKs\Azure\CLI2\python.exe
...and inside GIMP, Krita, Inkscape, Blender, FreeCAD, Ansys, JetBrains, Autodesk
```

A private interpreter the vendor ships and links against. It is not on PATH and not
registered; it exists solely to run that application.

**Deleting it breaks the application, usually not immediately** — the app starts fine and
fails the first time it reaches a feature that needs the interpreter. That delay is what
makes this the most damaging instinct on the whole list.

Two legitimate resolutions:

**(a) Upgrade the host application.** Vendors ship patched interpreters in point
releases. `winget upgrade <package>` is the whole fix, and it is the default answer.

**(b) Uninstall the component, if it is optional and you do not use it.** Many bundles
are a single optional feature of a larger install. Removing the *feature* through the
vendor's own uninstaller removes its interpreter cleanly, with the vendor's own
dependency logic — which hand-deleting the folder does not.

#### Worked example: pgAdmin 4 under a PostgreSQL install kept only for `psql`

A common shape: the PostgreSQL package is installed for its client tools, the server is
disabled, and the bundled pgAdmin 4 has never been opened. It is typically the largest
component of the install (~670 MB) and ships its own CPython.

Do **not** try to remove pgAdmin through the vendor uninstaller's "Individual components"
page. A measured run that followed "uncheck ONLY pgAdmin 4" removed the server, the
command-line tools (`psql` with them), the service and the package registration, and
left most of pgAdmin in place. Reinstall the package as **command-line tools only**
instead; the outcome is deterministic, and it also removes the native server that could
shadow a container port (see `docker-wsl2-setup`).

```powershell
# 1. Confirm neither the server nor pgAdmin is in use
Get-Service | Where-Object Name -match '(?i)postgresql' | Select-Object Name, Status, StartType
Get-Process pgAdmin4 -ErrorAction SilentlyContinue

# 2. Elevated: install the tools-only package first, so a psql exists throughout.
#    Any major works for the client; the newest talks to every older server, while an
#    older psql against a newer server warns and some \d commands fail.
winget install --id PostgreSQL.PostgreSQL.<new> --override "--mode unattended --unattendedmodeui none --disable-components server,pgAdmin,stackbuilder"

# 3. Elevated: remove the old install. The uninstaller keeps data\ -- that is the old
#    cluster and the only copy of whatever it holds; delete it only once confirmed stale.
Start-Process "C:\Program Files\PostgreSQL\<old>\uninstall-postgresql.exe" -ArgumentList '--mode','unattended' -Wait

# 4. Elevated: the tools-only installer does not touch the machine PATH, and the old
#    entry survives the uninstall. Swap them.
$p = [Environment]::GetEnvironmentVariable('Path','Machine')
[Environment]::SetEnvironmentVariable('Path', ((($p -split ';') | Where-Object { $_ -and $_ -ne "C:\Program Files\PostgreSQL\<old>\bin" }) + "C:\Program Files\PostgreSQL\<new>\bin" -join ';'), 'Machine')

# 5. New shell: verify the client
psql --version
```

To stay on the same major, uninstall first (step 3), then install (step 2): winget
refuses to install a package ID that is already installed.

> [!WARNING]
> A plain `winget upgrade` of the package reruns the installer with its **default**
> components, which brings the server and pgAdmin back. Upgrade with the same
> `--override` as step 2.

Knowing the override is not enough, because a bulk upgrade does not ask. Measured: on a
machine whose owner knew the rule, the full install came back twice within two months,
the second time less than four weeks after the cleanup, each time with a pgAdmin
interpreter the scanner flagged. So pin the package right after the tools-only install:

```powershell
winget pin add --id PostgreSQL.PostgreSQL.<major> --exact
winget pin list                      # Pin type "Pinning"
```

A pin of this type makes `winget upgrade --all` skip the package; undo it with
`winget pin remove --id …`. Upgrade deliberately with the `--override` of step 2. Whether
an explicit `winget upgrade --id …` of a pinned package needs `--force` is not measured;
add it if winget refuses.

Keep the `--override` string on **one line**. Pasted with a line break inside the quotes,
the installer receives its arguments cut off at the break and exits with code 1 before it
writes a log (`Installer failed with exit code: 1`). The winget log shows the truncated
arguments (`%LOCALAPPDATA%\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir`,
the `Starting: '…' with arguments` line).

**Open end: is the pin enough?** Not yet known. UniGetUI, a graphical front end for
winget, was running on the measured machine and is the suspected source of the plain
upgrades. Whether it honors winget pins is unverified, and its own "Ignore updates for
this package" was left unset on purpose, to see whether the pin alone holds. If the full
install returns despite the pin (a `postgresql-x64-<major>` service, a `pgAdmin 4`
directory), do not just reinstall. Find what ran the upgrade first, in the winget logs
above and in UniGetUI's operation history. Then add the UniGetUI ignore, or replace the
pin with a blocking one (`winget pin add --id … --blocking`), and record here which of
the two it took.

### 5. Execution-alias stub — not an interpreter

```text
%LOCALAPPDATA%\Microsoft\WindowsApps\python.exe      (0 bytes)
```

A zero-length reparse point that opens the Microsoft Store. Harmless, but it shadows a
real `python` on PATH and confuses tooling.

**Action:** *Settings → Apps → Advanced app settings → App execution aliases* → turn off
`python.exe` and `python3.exe`. Nothing to delete.

---

## When the newest release is still flagged

Sometimes the patched version *is* installed and the scanner still reports it, because the
CVE is unfixed upstream. Confirm before doing anything else:

```powershell
uv python list --all-versions | Select-String '^cpython-3\.\d+\.\d+'   # newest per minor
```

If what you have already matches the newest available, **no upgrade exists and deleting
achieves nothing** — the runtime is required by a pin, so the next `uv sync` re-downloads
the same vulnerable build. That is the same loop as deleting a hook env without patching
its runtime, one level up: here there is nothing left to patch.

Two responses that do work:

1. **Reduce how many minors you keep.** Each installed minor is separately flagged, so the
   surface is proportional to the number of Python lines in play, not to how much Python
   you run. Consolidating pins onto one minor cuts it accordingly. Read the real
   requirement from `.python-version` (what `uv` actually uses) and `requires-python` (the
   declared floor) — a project pinned to 3.11 whose floor is `>=3.8` can usually move.
   python-uv-doctor finds such pins and offers each re-pin as a decision.
2. **Accept and document**, until upstream ships a fix.

> [!CAUTION]
> Do not "fix" this by uninstalling a runtime a pin still requires. It comes back on the
> next sync, the finding returns, and the only lasting effect is a re-download. Zero venv
> backlinks does **not** mean a minor is unused — it means no virtualenv exists at that
> moment, which is also true immediately after a venv cleanup.

---

## What pins a runtime, and how to un-pin it

`uv python uninstall` checks nothing, which is why python-uv-doctor re-audits backlinks
before it uninstalls anything. So the practical question is never "how do I delete this
runtime" but "what is still pointing at it". There are four answers, each with its own
move:

| Holder | Un-pin with | Note |
| --- | --- | --- |
| Project virtualenv | Delete it (`-Target StaleVenvs`), or `uv sync` to rebuild it on the patched runtime | The common case; python-uv-doctor rebuilds venvs stranded on a managed runtime |
| `uv` tool environment | python-uv-doctor names the command (a `Decision`) | Plain `uv tool upgrade --all` does not move it |
| prek / pre-commit hook env | `prek cache clean`, `pre-commit gc` | Rebuilds on next run |
| Nothing | — | python-uv-doctor uninstalls it |

None of these is an alternative route to *removing* a runtime; removal is
python-uv-doctor's, once nothing holds it. They differ only in what holds the thing, so
read the holder off the audit and pick the matching move.

---

## The ordering that actually clears the report

Deleting derived environments before patching what they derive from is a loop: the next
hook run rebuilds them from the same vulnerable runtime and the scanner re-flags them.

```text
1. Patch the sources
     winget upgrade Python.Python.3.xx        # primary install
     python-uv-doctor                         # every uv-managed runtime
     winget upgrade <app>                     # each app-bundled interpreter

2. Delete everything derived from the old sources
     prek cache clean            /  rm %LOCALAPPDATA%\prek\hooks
     pre-commit clean && gc
     rm stale project .venv directories

3. Remove what is now orphaned
     python-uv-doctor again                   # uv cache, builds-v0, unused runtimes
     uninstall unused bundled components      # e.g. pgAdmin 4

4. Let the rest rebuild on next use, now on patched runtimes

5. Re-run the endpoint scan and confirm the remaining findings are
   app-bundled interpreters awaiting a vendor release
```

Step 5 usually leaves a short list. Those are real, and the honest status is "waiting on
the vendor" — track them rather than closing them.

---

## What not to do

- **Do not add scanner exclusions for these paths.** An exclusion removes the finding, not
  the unpatched interpreter, which remains invocable by anything that can reach the disk.
  The report going quiet is then actively misleading.
- **Do not delete a bundled interpreter to silence a scanner.** Section 4.
- **Do not delete a managed runtime that has venv backlinks.** Section 2.
- **Do not assume `Program Files` means load-bearing and `AppData` means disposable.** The
  most disposable interpreters on a dev box are in `AppData`, and so are the most
  load-bearing. Owner, not location.
