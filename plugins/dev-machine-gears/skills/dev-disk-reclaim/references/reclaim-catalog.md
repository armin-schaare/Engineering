# Reclaim catalog

Every target the scanner probes, what it costs to delete, and the gotcha that makes it
behave differently from what its folder size suggests.

Tiers: **R** = regenerable (auto-recreated), **P** = reproducible (needs a deliberate
command), **S** = state-bearing (never swept).

---

## Container and VM layers — the big ones

| Target | Tier | Reclaim | Gotcha |
| --- | --- | --- | --- |
| **buildx builder cache** | R | `docker buildx prune -af --builder <name>` | **`docker system df` does not report this.** With the `docker-container` driver the cache lives in the builder container's own buildkit, surfacing on the host only as a volume with `LINKS=1` — so `docker system prune -a --volumes` skips it as "in use". Enumerate builders with `docker buildx ls` and ask each one: `docker buildx du --builder <name>`. Routinely the single largest item on a machine that builds images. |
| **Docker build cache (default driver)** | R | `docker builder prune -af` | Only covers the `default` (daemon) builder. Does not touch `docker-container` builders. |
| **Dangling / unused images** | P | `docker image prune -a` | `-a` removes every image not backing a container, including base images you will pull again. Without `-a` only dangling `<none>` layers go. |
| **Stopped and dead containers** | P | `docker container prune` | A `Dead` container still pins its image and its anonymous volume. |
| **Anonymous volumes** | R | `docker volume prune` | Safe-ish: only unreferenced anonymous volumes. |
| **Named volumes** | **S** | `docker volume rm <name>` — one at a time | Frequently the only copy of a dev database. Never sweep. The scanner lists and sizes them so you can decide per volume. |
| **WSL2 VHDX** | — | Two steps, see below | Never shrinks on its own. Deleting inside frees 0 host bytes. |
| **Unused WSL distros** | P | `wsl --unregister <name>` | Deletes the entire distro filesystem irreversibly. Export first if unsure: `wsl --export <name> <path>.tar`. |

### The VHDX two-step

```powershell
# 1. free bytes inside the distro (buildx prune, volume rm, apt clean, rm -rf)
# 2. stop everything and compact
wsl --shutdown
diskpart
  select vdisk file="C:\Users\<u>\AppData\Local\wsl\{guid}\ext4.vhdx"
  attach vdisk readonly
  compact vdisk
  detach vdisk
  exit
```

`Optimize-VHD` is the cmdlet equivalent but ships only with the Hyper-V PowerShell
module, which is absent on most workstations. `wsl --manage <distro> --set-sparse true`
(WSL 2.0+) converts the disk to sparse so it self-releases in future — a good follow-up,
but it is a change to how the disk behaves from then on, not a one-off compaction, so
run the `diskpart` compaction first and treat sparse mode as a separate decision.

The distro must be stopped for either. Confirm with `wsl --list --verbose` — and set
`$env:WSL_UTF8 = 1` first, or `wsl.exe` emits UTF-16LE that PowerShell renders as
interleaved nulls.

---

## Package-manager caches

| Target | Tier | Reclaim | Gotcha |
| --- | --- | --- | --- |
| **uv cache** | R | Not reclaimed here — sized and handed to [python-uv-doctor](../../python-uv-doctor/SKILL.md) | `archive-v0` is **hardlinked into every project `.venv`**, so pruning while those venvs exist frees far less than the folder size implies — delete stale `.venv`s first (`StaleVenvs`). `uv cache prune` does **not** clear `builds-v0`, whatever an earlier version of this row said: the leaked `.tmp*` build environments are not cache entries, so the doctor deletes them itself, but only those older than an hour with no process running from them. The doctor also reports which processes hold the cache as `Blocked`. |
| **pip cache** | R | `pip cache purge` | Independent of uv's cache; both can be present. |
| **npm cache** | R | `npm cache clean --force` | `--force` is required; npm refuses otherwise. |
| **npx package trees** | R | `Invoke-DiskReclaim.ps1 -Target NpxCache` | `npm-cache\_npx` holds one package tree per distinct `npx` invocation and `npm cache clean` never touches it, so it only grows. An npx-launched MCP server executes from its tree for the whole session, and node holds no file open to show it — the target reads the tree off each process's command line and skips those, rather than deleting the folder wholesale. |
| **pnpm store** | R | `pnpm store prune` | Content-addressed and hardlinked into `node_modules` — same hardlink caveat as uv. |
| **Yarn cache** | R | `yarn cache clean` | — |
| **Cargo registry + git** | R | delete `~/.cargo/registry/{cache,src}` and `~/.cargo/git/checkouts` | No first-class prune command. `cargo-cache --autoclean` if installed. Do **not** delete `~/.cargo/bin` — that is your installed toolchain, not cache. |
| **Go module cache** | R | `go clean -modcache` | Files are read-only; plain `rm -rf` fails partway. Use the command. |
| **Go build cache** | R | `go clean -cache` | — |
| **Gradle caches** | R | delete `~/.gradle/caches`, `~/.gradle/daemon` | Stop daemons first: `gradle --stop`. Leave `~/.gradle/gradle.properties` — it is config, not cache. |
| **Maven repository** | R | delete `~/.m2/repository` | Slow to rebuild on a bad connection; `~/.m2/settings.xml` is config, keep it. |
| **NuGet packages** | R | `dotnet nuget locals all --clear` | — |
| **Playwright / Puppeteer browsers** | R | `npx playwright uninstall --all` | Multi-hundred-MB browser builds, one set per version ever installed. |

---

## Global Python site-packages

| Target | Tier | Reclaim | Gotcha |
| --- | --- | --- | --- |
| **Global site-packages** | R | `Clear-GlobalPythonPackages.ps1` | Packages land here whenever `pip install` runs with no venv active. Usually tens to hundreds of MB — modest as disk reclaim, but each one adds to the CVE surface a scanner reports against that interpreter, and they shadow project dependencies in confusing ways. |

The sweep itself is the *symptom*. The cause is that nothing stops a bare `pip install`;
the guard against it, `PIP_REQUIRE_VIRTUALENV`, is owned and set by
[python-uv-doctor](../../python-uv-doctor/SKILL.md). The scanner only reports whether it is
set.

**What must never be swept**, and why a path-shaped guess is not enough:

| Looks global, is not | Why |
| --- | --- |
| Project virtualenv | Its packages *are* the project |
| `uv` tool env (`%APPDATA%\uv\tools\*`) | Its packages *are* the tool — clearing it uninstalls the tool |
| prek / pre-commit hook env | Regenerable, but clear it through its own tool so the cache index stays consistent |
| App-bundled interpreter | Its packages are part of the shipped application |

The reliable test is `sys.prefix != sys.base_prefix`, asked of the interpreter itself — not
a pattern match on the path. A venv can live anywhere, and path-shaped guesses get it wrong
in both directions.

> [!WARNING]
> The naive version of this tool targets `sys.executable` — whichever interpreter happens
> to be running it. Run it with a venv active and it wipes that venv instead of the global
> environment. Always target interpreters explicitly.

---

## Pre-commit hook environments

| Target | Tier | Reclaim |
| --- | --- | --- |
| **prek** | R | `prek cache clean`, or delete `%LOCALAPPDATA%\prek\hooks` |
| **pre-commit** | R | `pre-commit clean` + `pre-commit gc`, or delete `~/.cache/pre-commit` |

Both build one isolated environment per hook repo per revision and never garbage-collect
old revisions on their own. Each Python-language hook env contains its own interpreter,
which is why these dominate an endpoint scanner's interpreter count. See
[satellite-python.md](satellite-python.md) — patch the runtime **before** deleting the
envs, or they rebuild vulnerable.

---

## Per-project build output

Sized only with `-IncludeProjectSweep`, because walking source roots is slow.

| Pattern | Tier | Note |
| --- | --- | --- |
| `node_modules` | R | `npm ci` restores. Largest per-project offender by a wide margin. |
| `target` (Rust) | R | `cargo clean`. Multi-GB per workspace with several profiles. |
| `.venv` | R | `uv sync` restores. Delete these **before** python-uv-doctor prunes the uv cache. |
| `bin` / `obj` (.NET) | R | `dotnet clean`. |
| `build`, `dist`, `.next`, `.turbo`, `.gradle` | R | Framework build output. |

Only sweep paths git considers ignored. An untracked file that is not ignored is
somebody's work in progress, not build output.

---

## OS-level targets

| Target | Tier | Reclaim | Gotcha |
| --- | --- | --- | --- |
| **User temp** (`%TEMP%`) | R | delete contents | Files held by running processes will refuse; skip and continue, do not force. |
| **Windows temp** (`C:\Windows\Temp`) | R | delete contents | Needs elevation. |
| **Recycle Bin** | S→R | `Clear-RecycleBin -Force` | It is a bin of things someone deleted — irreversible past this point. Report size, confirm, then clear. |
| **Component store** | R | `Dism /Online /Cleanup-Image /StartComponentCleanup` | Elevated. Adding `/ResetBase` reclaims more but makes every installed update permanently non-removable — a real trade-off, not a free win. |
| **Delivery Optimization cache** | R | `Delete-DeliveryOptimizationCache -Force` | Peer-to-peer update chunks; multi-GB after a feature update. |
| **Windows Update download cache** | R | stop `wuauserv`, clear `C:\Windows\SoftwareDistribution\Download`, restart | Elevated. |
| **Crash dumps** | R | delete `%LOCALAPPDATA%\CrashDumps`, `C:\Windows\Memory.dmp` | A full memory dump is RAM-sized. |
| **Old Windows installation** (`C:\Windows.old`) | P | Storage Sense, or `cleanmgr` | Removing it forfeits rollback to the previous build. Auto-expires after 10 days anyway. |
| **Hibernation file** | — | `powercfg /h off` | **Reported, never done automatically.** Frees RAM-sized bytes at the cost of hibernate and fast startup. |
| **System Restore / shadow copies** | S | `vssadmin list shadowstorage`, then resize | These are your rollback points. Resize the cap; do not delete wholesale. |
| **Browser caches** | R | via each browser's settings | Small relative to everything above; rarely worth the session loss. |

---

## Reporting-only targets

The scanner surfaces these and stops. They are large, frequently forgotten, and never
safe to delete programmatically:

- `~\Downloads` — often tens of GB of installers, and occasionally the only copy of something.
- `~\OneDrive` locally-available files — "Free up space" in Explorer dehydrates them; deleting them deletes them from the cloud too.
- ISO and VM images outside the WSL path.
- Old `wsl --export` tarballs from a previous cleanup.
