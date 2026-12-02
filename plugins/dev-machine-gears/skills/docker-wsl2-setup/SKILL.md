---
name: "docker-wsl2-setup"
description: >-
  Sets up Docker and Docker Compose on Windows without Docker Desktop — Docker CLI,
  Compose and Buildx via WinGet, rootless dockerd in WSL2 as the engine,
  `DOCKER_HOST=tcp://127.0.0.1:2375`, and the lingering, idle-timeout and logon-task
  settings that keep the daemon running unattended. Also diagnoses and repairs an
  existing setup: daemon unreachable or dying when the last WSL terminal closes, a stale
  WSL IP or slow `localhost` in `DOCKER_HOST`, silent `docker run` output, failing image
  pulls, connection resets during long test runs, and a native PostgreSQL shadowing a
  container port. Use when installing Docker on Windows without Docker Desktop or
  troubleshooting this WSL2 Docker setup.
allowed-tools: ["Bash", "Read", "Write"]
metadata:
  suggests: >-
    dev-disk-reclaim
---

# Docker WSL2 Setup

Sets up a license-free Docker environment on Windows: Docker CLI + Compose + Buildx on the Windows side (via WinGet), rootless Docker in WSL2 as the engine, and a fixed `DOCKER_HOST` so all Windows terminals can reach the daemon.

**Key trade-off:** No Docker Desktop license required. The daemon runs unattended — no WSL terminal has to stay open — but that depends on three settings working together (lingering, the two WSL idle timeouts, and a logon task), all of which this skill configures.

**What this skill owns.** These are *machine-level* facts: this skill sets them, and no other skill or generated script may change them out from under it.

| Fact | Value | Why it is here and not in a project |
| --- | --- | --- |
| `DOCKER_HOST` spelling | `tcp://127.0.0.1:2375` — the IPv4 literal, never `localhost` | Every client on the machine inherits it; the name costs ~21 s per connection on a sequential dialer |
| `COMPOSE_CONVERT_WINDOWS_PATHS` | `1`, together with the `/w → /mnt/w` drive symlinks | The two are one mechanism (see Phase 4 step 8); either alone silently mis-mounts |
| WSL networking mode | `[wsl2] networkingMode=mirrored` | Removes the `wslrelay` hop, which mangles attach streams and forwards loopback unreliably |

Writing a `docker compose` wrapper for a project on top of this setup is a different job, and belongs to the `docker-compose-powershell-launcher` skill. A launcher must work on machines this skill never touched, so it converts bind-mount paths itself instead of relying on the variable and symlinks above — but it neither sets nor unsets them.

## Architecture

```text
Windows terminal (docker / docker compose / docker buildx)
    │  DOCKER_HOST=tcp://127.0.0.1:2375
    ▼  (WSL2 mirrored networking — shared network namespace, no relay)
WSL2 distro
    └── rootless dockerd  (systemd user service, port 2375)
```

| Component | Where | Installed by |
| --- | --- | --- |
| Docker CLI | Windows | WinGet `Docker.DockerCLI` |
| Docker Compose | Windows | WinGet `Docker.DockerCompose` + symlink |
| Docker Buildx | Windows | WinGet `Docker.Buildx` + symlink |
| rootless dockerd | WSL2 | `get.docker.com/rootless` |
| Compose + Buildx plugins | WSL2 | GitHub releases |
| `DOCKER_HOST` env var | Windows user env | `configure-docker-wsl2-env.ps1` |
| `TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE` env var (`/run/user/<uid>/docker.sock`) | Windows user env | `configure-docker-wsl2-env.ps1` |
| Idle timeouts + mirrored networking (`.wslconfig`) | Windows user profile | Windows integration script |
| Distro autostart | Task Scheduler logon task | Windows integration script |
| User lingering | WSL2 | engine setup script (`loginctl enable-linger`) |
| Drive-letter symlinks (`/w` → `/mnt/w`) | WSL2 | setup script |
| `keep-awake.ps1` (holds the machine out of standby while a long command runs) | Windows user profile | Windows integration script |

### Why the daemon stays up

Three independent mechanisms are needed; miss one and the daemon dies when the last terminal closes.

| Mechanism | Setting | What it prevents |
| --- | --- | --- |
| systemd lingering | `loginctl enable-linger <user>` | systemd stopping the per-user manager (and dockerd with it) when the last login session ends |
| Distro instance timer | `[general] instanceIdleTimeout=-1` | WSL terminating the distro ~15 s after the last session exits — this kills systemd itself, so lingering cannot help |
| VM timer | `[wsl2] vmIdleTimeout=-1` | WSL shutting down the VM ~60 s after the last distro stops |

Plus a logon task that starts the distro once per Windows session, since nothing else does after a reboot.

`DOCKER_HOST` points at the loopback address, not at the VM's IP. Under mirrored networking the distro shares the Windows network namespace, so loopback reaches the daemon directly; under the default NAT mode WSL2 forwards loopback into the distro instead (`localhostForwarding`). Either way the endpoint survives VM restarts. The NAT IP does not — it is reassigned on every boot, and a setup that pins it needs a logon task to re-discover it, leaves already-open terminals pointing at a dead address, and breaks buildx builders that persist the endpoint.

#### Why the IPv4 literal and not the name `localhost`

Use **`tcp://127.0.0.1:2375`**, never `tcp://localhost:2375`. Both are boot-stable, so this is not about correctness — it is about a tax on **every new connection**.

`getaddrinfo("localhost")` returns `::1` **before** `127.0.0.1`. The rootless daemon binds IPv4 only — RootlessKit publishes `0.0.0.0:2375`, and `ss -lntp` inside the distro confirms a single `*:2375` listener with no `[::]` — and the `::1` SYN is **dropped rather than refused**. A client therefore cannot fail fast; how badly it suffers depends entirely on **how its runtime dials a dual-stack name**:

| Dialer | `localhost:2375` | `127.0.0.1:2375` |
| --- | --- | --- |
| **Sequential** — Python, .NET / PowerShell, **Rust (tokio)** | **~21 000 ms** — waits out the Windows TCP timeout (`WinError 10060`), then retries IPv4 | ~1–20 ms |
| **Go dual-stack (Happy Eyeballs)** — the `docker` CLI itself | **~490 ms** — races both families with a ~300 ms head start | ~150 ms |

> [!WARNING]
> **The `docker` CLI is the *least* affected consumer, which is exactly why this goes undiagnosed.** Go's dialer hides the problem: `docker ps` feels marginally sluggish, so the endpoint gets ruled out as the cause. Meanwhile a **Rust** client on the very same `DOCKER_HOST` is ~40× worse. The worst-affected consumer is **testcontainers**, whose `get_host()` derives the container host from `DOCKER_HOST`: one integration test measured **26 s on `127.0.0.1` against 71 s on `localhost`** (2.7×, compiled test binary so no compilation is in the number, images warm), and it gets misdiagnosed as a broken test, a slow image pull, or Docker itself.
>
> **Do not attribute a suite that emits *no output at all* to this.** The stall makes a run steadily slower, never silent. Silence is buffering — a run piped through `tail`/`head` emits nothing until it exits — or a build step inside the suite. Time the two spellings before concluding.
>
> Diagnose by timing both spellings — and probe with a **sequential** dialer, because a Go tool will mask the split:
>
> ```powershell
> Measure-Command { Test-NetConnection -ComputerName localhost -Port 2375 }
> Measure-Command { Test-NetConnection -ComputerName 127.0.0.1 -Port 2375 }
> ```
>
> A ~21000 ms / ~1 ms split is the signature. The same trap applies to any other host name pointing at a WSL2-published port — `DATABASE_URL`, ad-hoc `psql -h`, a compose healthcheck — so prefer `127.0.0.1` in all of them.

### Why mirrored networking

The default NAT mode reaches the daemon through a Windows-side relay (`wslrelay.exe`). That relay proxies ordinary request/response calls correctly — `ps`, `info`, `logs`, image pulls, published ports and testcontainers all work — but it **mangles Docker's hijacked attach stream**. The symptom is subtle and easy to misdiagnose: a foreground `docker run` exits `0` and the container demonstrably ran, but **its stdout never reaches the client**, so `docker run --rm hello-world` prints nothing at all.

The relay is provably the culprit, not the daemon: running `docker -H tcp://127.0.0.1:2375 run --rm alpine echo ok` *from inside the distro* — same daemon, same RootlessKit `builtin` port driver, but no `wslrelay` hop — prints its output normally. `networkingMode=mirrored` removes the relay, and attached/interactive streams then arrive intact.

> [!IMPORTANT]
> Mirrored mode shares the host network namespace, so **TCP 2375 must be free on the Windows side**. If anything already holds it, RootlessKit's `0.0.0.0:2375` bind fails with `bind: address already in use`, dockerd never starts, and every client call dies with a connection reset — which looks like "mirrored mode broke Docker" rather than a port conflict. The usual squatter is a stale `netsh interface portproxy` rule (`*:2375 -> <wsl-nat-ip>`) left over from an IP-pinning workaround, hosted by `svchost`/`iphlpsvc`. The Phase 5 script preflights this; see Known Gotchas for the fix.

### What mirrored networking costs: host power transitions drop connections

Mirrored mode shares more than a namespace: the VM mirrors the host's network adapters, and **every host power or adapter transition re-syncs that mirror** — entering or leaving Modern Standby, or a network adapter losing or regaining its link. The re-sync drops every established TCP connection into the VM, loopback connections to `127.0.0.1` included. Nothing crashes and nothing restarts: dockerd stays up, the containers stay up, and the next connection works. Only the connections open at that instant die.

That is why it presents as flaky tests rather than as a network fault. A long suite against a containerized database fails in scattered places, with a **different set of failing tests on every run** — whichever happened to be mid-transaction when the host transitioned. The fingerprint, once you know to look for it:

| Where | What |
| --- | --- |
| Windows client | `WSAECONNRESET` (`10054`, "An existing connection was forcibly closed by the remote host"), sometimes `PoolTimedOut` as a pool loses its connections |
| Server log inside the container | `unexpected EOF on client connection` — several within milliseconds of each other |
| Windows System log | a Kernel-Power **506** ("entering Modern Standby") within seconds of each cluster, and bursts of Hyper-V-VmSwitch **291** ("NIC connect") as the mirrored adapters re-attach |

Both ends see the peer vanish and neither initiated it, which places the break on the path between them. The server never logs a crash, an OOM or `too many clients`, and the container's `RestartCount` stays `0` — so ruling out the database is quick, and is the first step.

Two triggers drive it:

- **Running on battery.** Power plans commonly enter standby far sooner on battery than on AC, and on battery Windows additionally forces standby to protect the charge (`Austerity Battery Drain Budget Exceeded`), which no idle setting controls.
- **An enabled wired adapter with no cable in it.** With power saving on (Energy Efficient Ethernet, Ultra Low Power Mode, PCI Express Link Power Saving), an unplugged NIC powers its link down and up around every standby transition, and each change is one more re-sync. It carries no traffic, so it costs nothing to switch off.

Remedies, most effective first:

1. **Connect the power supply** for long runs. On AC the standby timer is usually off, and austerity never applies.
2. **Run long work under `keep-awake.ps1`** where no power supply is at hand: `%USERPROFILE%\.docker\keep-awake.ps1 cargo test`. It holds a display-and-system-required power request for exactly as long as the command runs and passes the command's exit code through. The request belongs to its thread, so a crashed or killed run releases it as well — nothing can leave the machine pinned awake.
3. **Disable the unused wired adapter** from an Administrator PowerShell — `Disable-NetAdapter -Name 'Ethernet' -Confirm:$false` — and `Enable-NetAdapter` it again before plugging a cable in.

`scripts\check-host-connection-stability.ps1` detects all three and prints the remedies that apply to the machine it runs on; Phase 6 runs it.

> [!WARNING]
> **Do not answer this by switching back to NAT mode.** That removes the amplifier, and it also brings back everything mirrored mode exists to fix: the `wslrelay` hop that swallows Docker's attach stream, and a NAT IP that changes on every boot. Remove the triggers instead.

### Native Windows servers shadow container ports — PostgreSQL in particular

A container published through this daemon is not the only thing that can answer on a port. A server installed **natively on Windows** can hold the same port number, and then clients reach the native server instead of the container, without any error that looks like a port conflict.

PostgreSQL is where this happens. Its default port is **5432**, so projects routinely publish a containerized Postgres on **5433** to stay clear of a native install. That buys no isolation: the Windows PostgreSQL installer does not refuse to install when 5432 is taken, it silently **moves to the next free port**. A native server installed while 5432 was occupied therefore lands on **5433**, the very port chosen to be safe. Both strategies converge on the same number, and moving to 5434 only defers the collision by one.

The failure does not look like a port conflict. The container starts, and clients quietly reach the native server, which has neither the credentials nor the schema. On a German-locale system the authentication rejection can surface as sqlx's baffling `Postgres returned a non-UTF-8 string for its error message`.

**The fix is to install no native server at all.** The WinGet package (`PostgreSQL.PostgreSQL.<major>`) is worth having for the `psql` client alone, which is how you shell into running instances, containerized ones included (`psql -h 127.0.0.1 -p 5432 -U <user> <database>`). Install it as command-line tools only, and upgrade it the same way, because **a plain `winget upgrade` reruns the installer with its default components** and brings the server back:

```powershell
winget install --id PostgreSQL.PostgreSQL.<major> --override "--mode unattended --unattendedmodeui none --disable-components server,pgAdmin,stackbuilder"
```

The tools-only installer does not add `C:\Program Files\PostgreSQL\<major>\bin` to the machine PATH; add it by hand. Pick the newest major: a newer `psql` talks to every older server, while an older one against a newer server warns and some `\d` commands fail. Converting an existing full install is in `dev-disk-reclaim` → `references/satellite-python.md` (pgAdmin worked example); do not use the uninstaller's "Individual components" page, which removed `psql` and kept pgAdmin in a measured run.

With no native server, nothing on Windows can claim a PostgreSQL port, so a project needs no detour: publish its container on the default **5432**. A project that moved to 5433 to dodge a native install can move back once every machine it is developed on is tools-only; until then 5433 only renames the collision, as above.

If you genuinely need a native server, pin it instead: set `port = 5432` in `C:\Program Files\PostgreSQL\<major>\data\postgresql.conf` (the data directory survives upgrades, so the pin sticks where the installer's next-free-port choice would not) and leave the service `Disabled` — disabling alone is not enough, because an upgrade re-enables and restarts it.

After any `winget upgrade`, re-check:

```powershell
Get-Service | Where-Object Name -match '(?i)postgresql' | Select-Object Name, Status, StartType
Get-NetTCPConnection -State Listen -LocalPort 5432,5433 -ErrorAction SilentlyContinue
```

The general lesson: a non-default port is not isolation. When a client talks to "the database on 5432" (or 5433), verify which server is answering rather than trusting the port number.

## Prerequisites

Confirm before starting:

- [ ] Internet connection
- [ ] **Administrator PowerShell** available for the Windows-side steps
- [ ] **Windows 11 22H2+ with a recent WSL** (`wsl --version`) — `vmIdleTimeout` is Windows 11 only, `instanceIdleTimeout` needs a current WSL release, and `networkingMode=mirrored` needs 22H2+. Without the timeout keys the daemon still works, but only while a WSL session is open; without mirrored mode it works too, but foreground `docker run` output is lost (see Known Gotchas).
- [ ] **TCP 2375 free on the Windows host** — mirrored mode shares the host network namespace, so a stale `netsh portproxy` rule or other listener on 2375 stops the daemon from binding. Check with `netsh interface portproxy show all`.

## Instructions

### Phase 0 — Check WSL Status

Run these two commands to determine what is already in place:

```bash
wsl.exe --version 2>/dev/null && echo "WSL_OK" || echo "WSL_MISSING"
```

```bash
wsl.exe -l -v 2>/dev/null
```

Decide which phase to start from:

| Situation | Next step |
| --- | --- |
| `WSL_MISSING` | Phase 1 — Install WSL |
| `WSL_OK` but no distributions listed | Phase 2 — Install a Linux distro |
| `WSL_OK` + at least one distro | Phase 3 — pick the distro, skip to Phase 3 |

If multiple distros are available, ask the user which one should host the Docker engine. Default to the distro marked with `*` (the WSL default). Store the chosen name as `TARGET_DISTRO` for later phases.

### Phase 1 — Install WSL (not yet installed)

Inform the user:

> "WSL is not installed yet. The `wsl --install` command will enable it and install Ubuntu. It requires an **Administrator PowerShell** and a **reboot** afterwards."

Ask the user to open an Administrator PowerShell and run:

```powershell
wsl --install
```

This enables the WSL feature, sets WSL2 as the default, and installs Ubuntu. After the command finishes it will prompt for a reboot.

Once the user confirms they have rebooted **and** completed Ubuntu's first-run setup (choosing a Unix username and password), continue to Phase 3 with `TARGET_DISTRO=Ubuntu`.

> **If the user cannot reboot right now:** Stop here and remind them to re-run this skill after rebooting.
>
> **If `wsl --install` fails** (Windows 10 older than build 19041): Explain that manual feature enablement is needed and point them to `https://learn.microsoft.com/en-us/windows/wsl/install-manual`.

### Phase 2 — Install a Linux Distribution (WSL installed, no distro)

WSL is available but no distribution is installed. Ask the user which distro they want; offer Ubuntu as the default. Then run:

```bash
wsl.exe --install -d Ubuntu
```

This launches the Ubuntu first-run setup in a new window where the user must choose a Unix username and password. Wait for the user to confirm they have completed that setup, then continue to Phase 3 with `TARGET_DISTRO=Ubuntu`.

### Phase 3 — Windows Docker CLI Setup

Inform the user:

> "I'll now install Docker CLI, Compose, and Buildx on the Windows side via WinGet. This requires an **Administrator PowerShell**."

Ask the user to open an Administrator PowerShell and run:

```powershell
powershell.exe -ExecutionPolicy Bypass -File "<skill-dir>\scripts\install-docker-cli.ps1"
```

The script:

- Installs `Docker.DockerCLI`, `Docker.Buildx`, and `Docker.DockerCompose` via WinGet (skips packages already installed)
- Creates `%USERPROFILE%\.docker\cli-plugins\` and places symlinks to `docker-buildx.exe` and `docker-compose.exe` there so they work as Docker CLI plugins

Wait for the user to confirm the script finished without errors before proceeding. On error, consult the Troubleshooting table.

### Phase 4 — WSL2 Docker Engine Setup

> [!IMPORTANT]
> **This script needs `sudo`, so ask the user to run it — do not run it yourself.** Unless the distro has passwordless sudo, `sudo apt update` prompts for a password. An agent-invoked shell has no terminal on stdin, so the prompt can never be answered: the script sits there indefinitely, produces **no output at all**, and looks like a slow download rather than a hang. The script preflights this and exits with an explanatory error rather than hanging, but the fix is the same — run it interactively.

Convert `<skill-dir>` to its WSL path (lowercase drive letter, `X:\` → `/mnt/x/`) and ask the user to run, in a WSL terminal:

```bash
wsl -d <TARGET_DISTRO>
bash /mnt/<drive>/path/to/skills/docker-wsl2-setup/scripts/install-docker-wsl2-engine.sh
```

If the distro already has passwordless sudo (`sudo -n true` succeeds), it is safe to invoke directly instead:

```bash
wsl.exe -d <TARGET_DISTRO> -- bash /mnt/<drive>/path/to/skills/docker-wsl2-setup/scripts/install-docker-wsl2-engine.sh
```

A third option, when the user is present but you want to run the rest yourself: have them pre-authenticate with `wsl -d <TARGET_DISTRO> -- bash -lc 'sudo -v'`, then invoke the script non-interactively within the sudo timestamp window (15 minutes by default).

The script:

1. Installs prerequisites (`uidmap`, `dbus-user-session`, etc.) via apt
2. Downloads and installs rootless Docker via `get.docker.com/rootless`
3. Fixes the systemd service PATH to exclude Windows paths with spaces
4. Enables lingering (`loginctl enable-linger`) so dockerd outlives login sessions
5. Enables the Docker user service via `systemctl --user`
6. Installs Docker Compose and Buildx plugins from GitHub releases
7. Configures the daemon to listen on TCP `0.0.0.0:2375`, and holds its start until WSL has written a nameserver into `/etc/resolv.conf` (see the Known Gotchas entry on `10.0.2.3:53`)
8. Creates drive-letter symlinks (`/w` → `/mnt/w`, etc.). With `COMPOSE_CONVERT_WINDOWS_PATHS=1` (Phase 5), Compose rewrites a bind-mount source of `W:\project\file` to the MSYS-style `/w/project/file` — which resolves nowhere under WSL2, where drives mount at `/mnt/w`. Without the symlink Docker creates an empty directory at the converted path instead of erroring, so the mount silently mounts nothing
9. Deploys `~/.docker/uninstall-docker-wsl2-engine.sh` for later use

Wait for the script to finish completely before proceeding.

### Phase 5 — Windows Integration Setup

Run the Windows integration script directly (no admin required), passing the distro chosen in Phase 0:

```bash
powershell.exe -ExecutionPolicy Bypass -File "<skill-dir>\scripts\install-docker-wsl2-windows-integration.ps1" -Distro "<TARGET_DISTRO>"
```

This single script handles everything in one shot:

1. Deploys `configure-docker-wsl2-env.ps1`, `start-docker-wsl2-engine.ps1`, `uninstall-docker-wsl2.ps1` and `keep-awake.ps1` to `%USERPROFILE%\.docker\`
2. Configures `%USERPROFILE%\.wslconfig` (merging into any existing file, keeping a `.bak`): disables both WSL idle timeouts **and** sets `networkingMode=mirrored`
3. Preflights TCP 2375 for a mirrored-mode port collision — warns if a stale `netsh portproxy` rule or other Windows listener holds it, and prints the elevated command to clear it
4. Runs `configure-docker-wsl2-env.ps1` — sets `DOCKER_HOST=tcp://127.0.0.1:2375` and `COMPOSE_CONVERT_WINDOWS_PATHS=1` (the half of the path-conversion mechanism whose other half is Phase 4's drive symlinks) and `TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/run/user/<uid>/docker.sock` (the rootless socket Ryuk must mount; see Known Gotchas), and repoints any buildx builder still carrying a WSL2 IP or the slow `localhost` spelling
5. Registers a Task Scheduler logon task that starts the distro on every login
6. Removes the legacy IP-discovery task and script from earlier versions of this skill

> [!IMPORTANT]
> If the script reports a **2375 conflict**, clear it before the restart below — otherwise the daemon will not come up under mirrored mode. Deleting a portproxy rule needs an **Administrator prompt** (it prints nothing on success, so verify by re-listing):
>
> ```powershell
> netsh interface portproxy delete v4tov4 listenaddress=* listenport=2375
> netsh interface portproxy show all        # confirm it is gone
> ```

If the script reports that `.wslconfig` changed, the setting only takes effect after a full WSL restart. Ask the user to confirm before proceeding — it stops all running containers:

```bash
wsl.exe --shutdown
powershell.exe -ExecutionPolicy Bypass -File "%USERPROFILE%\.docker\start-docker-wsl2-engine.ps1" -Distro "<TARGET_DISTRO>"
```

### Phase 6 — Verify

Run the verification commands directly:

```bash
docker.exe --version
docker.exe compose version
docker.exe buildx version
docker.exe run --rm hello-world
```

All four must succeed. If any fail, check the Troubleshooting table.

`hello-world` doubles as the **attach-stream** check, so judge it by its output, not its exit code: it must actually print `Hello from Docker!`. An empty result with `exit=0` means the container ran but its stdout was lost in transit — the NAT/`wslrelay` symptom that mirrored networking exists to fix. Confirm the daemon really is bound and reachable:

```bash
docker.exe run --rm alpine echo ATTACH_OK      # must print ATTACH_OK
wsl.exe -d <TARGET_DISTRO> -- systemctl --user is-active docker   # must say "active"
```

A `failed` service plus a client-side connection reset is the 2375 port collision — see Known Gotchas.

Finally, confirm the deployed helper scripts match this skill's assets:

```bash
powershell.exe -ExecutionPolicy Bypass -File "<skill-dir>\scripts\verify-docker-wsl2-deployment.ps1"
```

It exits `0` when everything matches and `1` when anything is missing or stale; add `-Fix` to refresh the Windows-side copies in place. Editing a file under `assets/` does **not** touch the copy already deployed to `%USERPROFILE%\.docker`, so a machine can sit on an outdated helper indefinitely with nothing to indicate it — run this after any change to the skill's assets, and whenever you want to answer "are my scripts current?". A stale WSL-side `uninstall-docker-wsl2-engine.sh` is reported but not auto-fixed; re-run the Phase 4 engine script inside the distro to redeploy it.

Next, check the host for conditions that silently drop connections into WSL2 — running on battery, recent Modern Standby entries, an enabled wired adapter with no cable (see *What mirrored networking costs* above):

```bash
powershell.exe -ExecutionPolicy Bypass -File "<skill-dir>\scripts\check-host-connection-stability.ps1"
```

It is read-only and exits `1` when it finds a risk factor, printing the remedies that apply in order of effect. **Relay every one of them to the user**: they are machine-level choices — plugging in, an elevated `Disable-NetAdapter` — so offer them rather than applying them unasked. Do not treat exit `1` as a failed setup either. Docker works regardless; the findings matter for long-running work against containers, and they are the first thing to check when such work starts failing intermittently.

Then verify the part that actually distinguishes this setup — that the daemon survives with no WSL session open. Close any WSL terminals, wait ~90 seconds (past the 15 s instance timer and the 60 s VM timer), and confirm both:

```bash
wsl.exe -l --running     # the target distro must still be listed
docker.exe info          # must still answer
```

If the distro is gone, the idle timeouts did not apply — see the Known Gotchas entry.

### Done

Summarise what was set up:

> Docker is available in every Windows terminal, with no WSL window kept open. The distro starts at logon and WSL's idle timeouts are disabled, so the daemon stays up until you reboot or run `wsl --shutdown`. After a manual `wsl --shutdown`, bring it back with `%USERPROFILE%\.docker\start-docker-wsl2-engine.ps1` (or just open any WSL terminal); allow ~20 s before the daemon answers. For long test runs against containers, stay on AC power or wrap the run in `%USERPROFILE%\.docker\keep-awake.ps1` — Modern Standby drops every open connection into WSL2.

## Loop Exit Conditions

- ✅ `docker --version` returns a version string in a Windows terminal
- ✅ `docker compose version` returns a version string
- ✅ `docker run --rm hello-world` **prints** the Hello from Docker message (empty output with exit 0 is a failure — the attach stream is being dropped)
- ✅ Distro still running and `docker info` still answers ~90 s after the last WSL session closed
- ✅ `verify-docker-wsl2-deployment.ps1` exits 0 (deployed helper scripts match the skill's assets)
- ℹ️ `check-host-connection-stability.ps1` has been run and its advice relayed — advisory, it does not gate completion
- ❌ Same command fails three times in a row → explain the error, show the relevant troubleshooting entry, and stop

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `cannot connect to the Docker daemon` on Windows | WSL is not running (fresh boot, or after `wsl --shutdown`), or dockerd is still starting | Run `%USERPROFILE%\.docker\start-docker-wsl2-engine.ps1`, or open any WSL terminal. Allow ~20 s: Docker deliberately slows startup when binding TCP without `--tlsverify` |
| Daemon dies a minute after the last WSL terminal closes | The idle timeouts are not in effect — `.wslconfig` was edited without a following `wsl --shutdown`, or the WSL/Windows version predates the keys | Verify with `wsl --version` (needs Windows 11 + a current WSL), check `%USERPROFILE%\.wslconfig` contains both `[general] instanceIdleTimeout=-1` and `[wsl2] vmIdleTimeout=-1`, then `wsl --shutdown` once. On unsupported versions, fall back to keeping a WSL terminal open |
| Daemon survives but only while a terminal is open, `.wslconfig` looks right | Only `vmIdleTimeout` was set. That keeps the VM alive but not the distro instance, and stopping the instance kills systemd and dockerd with it | Add `[general] instanceIdleTimeout=-1` — both keys are required |
| `docker` works in old terminals but not new ones (or vice versa) | `DOCKER_HOST` was changed in the user environment; already-running terminals keep the old value | Open a new terminal, or set `$env:DOCKER_HOST` in the existing one |
| `127.0.0.1:2375` unreachable although the distro is running | Under NAT, WSL localhost forwarding can break after sleep/resume, or `localhostForwarding` is off | `wsl --shutdown` and start again. The durable fix is `networkingMode=mirrored` (set by the Phase 5 script), which removes the forwarding relay entirely. Do **not** "fix" it by pinning `DOCKER_HOST` to the VM IP — that IP changes every boot |
| A testcontainers suite runs several times slower than expected, or a Python/.NET/Rust client is inexplicably slow, while `docker` itself seems fine | `DOCKER_HOST` (or another URL) uses the **name** `localhost`: `::1` is tried first and dropped. Sequential dialers (Rust, Python, PowerShell) wait ~21 s per connection; Go races the families, so the `docker` CLI masks it at ~0.5 s | Switch to the IPv4 literal — re-run `configure-docker-wsl2-env.ps1`, and check `DATABASE_URL` and any other host name pointing at a WSL2-published port. Confirm with the two `Measure-Command` probes in *Why the IPv4 literal* above (do not probe with a Go tool) |
| Foreground `docker run` prints **nothing** (exit 0, `docker logs` shows the output, `hello-world` silent) | NAT mode's `wslrelay` hop does not carry Docker's hijacked attach stream. The daemon is fine — `docker -H tcp://127.0.0.1:2375 run --rm alpine echo ok` *inside* the distro prints normally | Set `[wsl2] networkingMode=mirrored` in `.wslconfig` (Phase 5 script does this), free TCP 2375 on the host, then `wsl --shutdown` and restart the engine |
| Under mirrored mode the daemon never starts; every client call fails with `An existing connection was forcibly closed` / connection reset | A Windows-side listener holds TCP 2375, so RootlessKit cannot bind in the shared namespace. `journalctl --user -u docker` shows `failed to expose port … bind: address already in use` and `systemctl --user is-active docker` says `failed`. Classic cause: a stale `netsh interface portproxy` rule `*:2375 -> <wsl-nat-ip>` (hosted by `svchost`/`iphlpsvc`), invisible under NAT because `wslrelay` answered on IPv6 | Find it with `netsh interface portproxy show all` and `Get-NetTCPConnection -State Listen -LocalPort 2375`. Delete from an **elevated** prompt: `netsh interface portproxy delete v4tov4 listenaddress=* listenport=2375` (prints nothing on success — re-list to confirm), then `wsl -d <distro> -- systemctl --user restart docker` |
| A long test suite against a containerized database fails in scattered, non-repeating places: `WSAECONNRESET` (10054) on the client, `unexpected EOF on client connection` in the server log, a different set of failures on every run | A host power or adapter transition re-synced the mirrored network and dropped every connection open into the VM — almost always Modern Standby, which is far more frequent on battery (where Windows also forces it: `Austerity Battery Drain Budget Exceeded`), amplified by an enabled wired adapter with no cable. Nothing crashes or restarts, so it passes for flaky tests | Run `scripts\check-host-connection-stability.ps1` and apply what it reports: connect the power supply, run long work under `%USERPROFILE%\.docker\keep-awake.ps1 <command>`, disable an unused wired adapter. Confirm the diagnosis by matching failure times against Kernel-Power 506 events. Do **not** switch to NAT mode — see *What mirrored networking costs* |
| `wsl:` warning `Unbekannter Schlüssel` / `Unknown key: wsl2.hostAddressLoopback` | `hostAddressLoopback` is not a valid `.wslconfig` key (it is a `wsl.conf`/other-generation setting); WSL ignores it | Remove the line. Mirrored mode needs no loopback key here — `127.0.0.1:2375` works once 2375 is free |
| An **alpine-based build** fails with a bare `npm error network` / `apk: bad address`, while `nslookup <host>` **inside the same container** answers | RootlessKit fell back to the **vpnkit** network driver because `slirp4netns` was not installed (`dockerd-rootless.sh`: "Defaults to slirp4netns … else pasta, else vpnkit"). vpnkit's DNS proxy answers the AAAA query for an A-only host with **NXDOMAIN** instead of an empty NOERROR; musl takes that as "host not found" and drops the A record. glibc images and `nslookup` (which bypasses the libc resolver) are unaffected — so everything except the build looks healthy | `sudo apt install -y slirp4netns` in the distro, then `systemctl --user restart docker`; RootlessKit picks it up on its own (`ps aux \| grep rootlesskit` should show `--net=slirp4netns`). Phase 4 installs it. Confirm the mechanism with `getent ahosts <host>` (fails) vs `nslookup -type=AAAA <host>` (NXDOMAIN) in an `alpine` container |
| Every image pull fails with `lookup registry-1.docker.io on 10.0.2.3:53: … i/o timeout`, from the first pull after a boot on, while TCP from containers works and every name resolves fine outside Docker (in WSL and on Windows) | dockerd started before WSL had written its resolver. On WSL, `/etc/resolv.conf` is a symlink to `/mnt/wsl/resolv.conf`, which WSL writes only once the VM's networking is up. RootlessKit runs slirp4netns **sandboxed**, in a root holding only `/etc` and `/run`, so `/mnt/wsl` does not exist for it: slirp4netns takes its DNS server from the file once, at startup, and can never re-read it. Started too early, it answers no DNS query at all, and does not even open a socket for one. Typically the first boot after a Windows feature update. `ss -uanp` showing no slirp4netns socket while a query is pending, and `ls /proc/$(pgrep -x slirp4netns)/root/mnt/wsl` failing, confirm it | `systemctl --user restart docker` (it stops every container, and removes those started with `--rm`). Phase 4 installs `~/.config/systemd/user/docker.service.d/wait-for-resolv-conf.conf`, whose `ExecStartPre` holds dockerd until the file has a `nameserver` line (at most 120 s). On an engine installed without it, re-run the Phase 4 engine script, or copy that drop-in from it and run `systemctl --user daemon-reload` |
| A Java Testcontainers suite fails before its first test; the Ryuk container (`testcontainers/ryuk`) exits with `Cannot connect to the Docker daemon at unix:///var/run/docker.sock` | Testcontainers mounts the daemon socket into Ryuk, its cleanup container, and defaults to the rootful path `/var/run/docker.sock`. The rootless daemon's socket is `/run/user/<uid>/docker.sock`, so Ryuk finds nothing there. Rust testcontainers has no Ryuk, which is why it works on the same machine | `configure-docker-wsl2-env.ps1` sets `TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/run/user/<uid>/docker.sock` in the user environment; re-run it and open a new terminal. The value is a path inside the distro, so set it from PowerShell, never from Git Bash, whose path conversion rewrites it to `C:/Program Files/Git/run/…`. Do not disable Ryuk (`TESTCONTAINERS_RYUK_DISABLED`) instead: containers of an aborted run then outlive it |
| `wsl --install` fails: "feature not supported" | Windows Home edition | WSL2 needs Pro/Enterprise (Hyper-V dependency) |
| `wsl --version` exits non-zero despite WSL existing | Old WSL1 pre-dating the `--version` flag | Run `wsl --set-default-version 2`, then proceed |
| WinGet install fails: "no applicable installer" | WinGet outdated or missing | Update/install App Installer from Microsoft Store |
| `docker compose` not found as subcommand on Windows | Symlinks in `cli-plugins\` require Dev Mode or Admin | Re-run Phase 3 script as Administrator; script falls back to a file copy on symlink failure |
| `DOCKER_HOST` points to a stale WSL IP (`i/o timeout` on an IP address) | Left over from an earlier version of this skill, which discovered the VM's NAT IP at logon; that IP changes on every boot | Re-run `<skill-dir>\scripts\install-docker-wsl2-windows-integration.ps1` — it switches `DOCKER_HOST` to `tcp://127.0.0.1:2375` and retires the old logon task |
| `docker buildx build` fails with `i/o timeout` on `buildx_buildkit_<builder>0` | `docker-container` builders persist their node endpoint in `%USERPROFILE%\.docker\buildx\instances\<name>` — this file never follows `DOCKER_HOST`, so a builder created against a WSL IP keeps pointing at a dead address | `configure-docker-wsl2-env.ps1` rewrites those endpoints to `127.0.0.1`; re-run it, or remove the builder once with `docker buildx rm <name>` to force recreation |
| `~/.docker/uninstall-docker-wsl2-engine.sh` fails with `bad interpreter` or `syntax error near unexpected token $'do\r'` | It was deployed from a Windows checkout whose *worktree* had drifted to CRLF. The deploy now strips CR, but a machine set up before that fix still holds the broken copy, and it only surfaces when you actually uninstall | `tr -d '\r' < <skill-dir>/assets/uninstall-docker-wsl2-engine.sh > ~/.docker/uninstall-docker-wsl2-engine.sh && chmod +x ~/.docker/uninstall-docker-wsl2-engine.sh` |
| A fix made to a skill asset has no effect on the machine | Editing `assets/*.ps1` does not touch the copy already deployed to `%USERPROFILE%\.docker` — only a run of the Phase 5 script re-copies them, so the machine keeps running the old helper with nothing to indicate it | `scripts\verify-docker-wsl2-deployment.ps1` reports every stale/missing copy (exit 1); re-run it with `-Fix`, or re-run the Phase 5 script. For the WSL-side `uninstall-docker-wsl2-engine.sh`, re-run the Phase 4 engine script inside the distro |
| A bind-mounted file is missing inside the container, or arrives as an empty directory | Half the path-conversion mechanism is gone: either the drive-letter symlinks (`/w` → `/mnt/w`) or `COMPOSE_CONVERT_WINDOWS_PATHS=1`. Docker creates a directory at a bind-mount source that does not exist rather than failing, so the mount silently mounts nothing. A launcher script that "cleaned up" the variable is a known cause | Re-run the WSL setup script (symlinks) and `configure-docker-wsl2-env.ps1` (variable) — they are one mechanism and both must be in place. A project that must also run on machines without them should inject a `/mnt/<drive>/…` path per the `docker-compose-powershell-launcher` skill instead of removing these |
| `docker buildx create` fails during WSL setup | Builder instance already exists from a prior run | Safe to ignore — script falls back gracefully |
| Phase 4 produces no output and never finishes | The script was invoked non-interactively and `sudo apt update` is blocked on a password prompt with nowhere to read it from | Confirm with `wsl -d <distro> -- bash -lc 'pgrep -af sudo'`. Kill it, then re-run the script from an interactive WSL terminal (see Phase 4) |
| `DOCKER_HOST` reverts to a WSL IP after every logon | A legacy IP-discovery logon task from an older generation of this skill survived cleanup — the task and script shipped under two different word orders (`Update Docker WSL2 Environment` / `Update WSL2 Docker Environment`) | Re-run the Phase 5 script: it removes both variants and warns about any other Docker-named task it does not recognize. Verify with `Get-ScheduledTask \| Where-Object TaskName -match 'docker'` |
| A containerized Postgres on 5433 rejects valid credentials, lacks the schema, or fails with `Postgres returned a non-UTF-8 string for its error message` | A native Windows PostgreSQL service is answering on 5433 instead of the container — its installer takes the next free port when 5432 is occupied, and a `winget upgrade` re-enables and restarts it | See *Native Windows servers shadow container ports*: pin the native server to 5432 in its `postgresql.conf`, leave the service `Disabled`, and re-check after every `winget upgrade` |
