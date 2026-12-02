---
name: docker-compose-powershell-launcher
description: >-
  Write, translate or fix a PowerShell launcher for a Docker Compose stack on
  Windows — a thin `compose.ps1` pass-through wrapper or a larger start-up
  orchestrator — that works on both Docker Desktop and bare Docker CLI + WSL2:
  backend detection, bind-mount path conversion, Compose command selection,
  readiness detection, access banners, failed-container reporting, profile-aware
  `down` and env-file-aware `restart`. Use when the user wants a `.ps1` equivalent
  of a bash `docker compose up` script, Windows support for a Compose start
  script, or a launcher that misbehaves on Windows.
metadata:
  requires: >-
    docker-wsl2-setup
---

# Docker Compose PowerShell Launcher

Patterns for writing PowerShell scripts that start Docker Compose stacks on Windows,
handling both Docker Desktop and bare Docker CLI + WSL2 backends correctly.

The reference implementation of the thin pass-through wrapper is
[`examples/compose.ps1`](examples/compose.ps1) (Patterns 1-4 and 7). Patterns 5-6 serve
descriptive-name orchestrators and Patterns 8-10 are optional additions to the wrapper;
both are shown inline below.

---

## Naming Convention

Standardize the generated launcher's filename on its role:

- **`compose.ps1`** — a thin pass-through wrapper around `docker compose` (handles backend
  detection + path conversion, then forwards all arguments). This is the default for the
  generic case, because it works for every subcommand (`up`, `down`, `logs`, `--profile …`)
  — an action-specific name like `up.ps1` or `start.ps1` would be misleading. Invoked as
  `.\compose.ps1 up`, which reads naturally.
- **A descriptive name** (e.g. `start-local-instance.ps1`) — for an *orchestrator* that does
  substantially more than wrap Compose (prerequisite checks, cloud login, file syncing,
  running a backend, readiness waits). The Compose call is only one step among many, so the
  name should describe the whole workflow rather than claim to be a Compose wrapper.

---

## Key Patterns

### 1. Script Boilerplate

Always anchor to the script's own directory and restore on exit:

```powershell
#Requires -Version 5.1
$ErrorActionPreference = 'Continue'
Push-Location $PSScriptRoot

try {
    # ... all work here ...
} catch {
    Write-Error $_
    exit 1
} finally {
    Pop-Location  # always restores caller's directory, even on error
}
```

`Push-Location $PSScriptRoot` ensures Docker Compose resolves relative paths from the
compose file's directory, regardless of where the script was invoked from.

**Use `'Continue'`, not `'Stop'`** (see Pitfall 7): a bare WSL2 daemon exposed over
`DOCKER_HOST=tcp://…:2375` prints a `[DEPRECATION NOTICE]` to stderr on every command.
Under `'Stop'`, a `2>&1`-captured stderr line (e.g. from `docker info 2>&1 | Out-String`)
is promoted to a terminating error and kills the script before it does anything. `throw`
still terminates under `'Continue'`, so explicit error handling
(`if ($LASTEXITCODE -ne 0) { throw … }`) is unaffected.

**Cross-platform OS detection** (see Pitfall 8): `$IsWindows` is a read-only automatic
variable in PowerShell Core (pwsh 6+), including on macOS and Linux; in legacy Windows
PowerShell 5.x it does not exist at all. Never assign to it — even a guarded assignment
(`if (-not (Test-Path Variable:IsWindows)) { $IsWindows = … }`) still trips
PSScriptAnalyzer's `PSAvoidAssignmentToAutomaticVariable`. Read it into a custom variable
instead:

```powershell
# No assignment to $IsWindows -> no PSScriptAnalyzer warning, works on pwsh and 5.x.
$onWindows = if (Test-Path Variable:IsWindows) { $IsWindows } else { $env:OS -eq "Windows_NT" }
```

**Extract configurable values at the top**: hardcoded strings that a developer may need to
adjust (profile names, hostnames, ports) should be declared as named variables near the
top of the script, not scattered inline, so they are easy to find and change.

---

### 2. Docker Desktop vs Bare WSL2 Detection

```powershell
$dockerInfoOutput = docker info 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw "Docker is not running." }

$isDockerDesktop = $dockerInfoOutput -match 'Docker Desktop'
```

**Why it matters**: Docker Desktop has its own Windows path translation layer.
Bare Docker CLI + WSL2 does not — the daemon is a Linux process that only
understands Linux paths.

---

### 3. Windows Path Conversion for Volume Mounts (Bare WSL2)

Docker Compose resolves `./file.json` to an absolute Windows path (`W:\path\file.json`).
Docker's volume spec parser uses `:` as a delimiter, so `W:\path` (drive-letter colon)
breaks the `host:container:options` format and causes:

```text
Error: invalid volume specification: 'W:\path\file.json:/container/path:rw'
```

**`COMPOSE_CONVERT_WINDOWS_PATHS=1` does work in Compose v2, and on a machine set up by
[`docker-wsl2-setup`](../docker-wsl2-setup) it is already set** — there, a plain relative
bind mount resolves with the launcher doing nothing at all. Compose v2 loads projects
through compose-go, which reads the variable into `loader.Options.ConvertWindowsPaths` and
rewrites every service's volume spec when it is set (see Pitfall 1 for the evidence). What
it emits is the MSYS-style `/w/path` form, **not** `/mnt/w/path`; that resolves only because
the same skill symlinks `/w → /mnt/w` for every mounted drive. Variable and symlinks are one
machine-level mechanism, owned by that skill. **Never unset the variable or delete the
symlinks** to make a launcher's own conversion work — that breaks every other compose file
on the machine.

Convert paths in the launcher anyway, because **the machine-level mechanism is not
portable**: a hand-built WSL2 box, a CI runner, or a colleague on Docker Desktop has neither
the variable nor the symlinks, and the same compose file has to work there. The pattern below
is the repo-level mechanism — it emits `/mnt/<drive>/…`, which needs nothing installed. The
two compose rather than collide: an injected path is already Linux-shaped, carries no drive
letter, and Compose's conversion pass leaves it untouched.

The portable fix is a two-part approach:

**Part A — docker-compose.yml**: use an env var with a Linux-compatible default:

```yaml
volumes:
  - ${MY_FILE_PATH:-./file.json}:/container/path
```

This keeps the compose file working unchanged for bash/Linux users (env var unset →
default used) while allowing the PS1 script to inject a converted path.

**Part B — PowerShell script**: detect bare WSL2 and convert:

```powershell
if (-not $isDockerDesktop) {
    $winPath = Join-Path $PSScriptRoot 'file.json'
    if ($winPath -match '^([A-Za-z]):\\(.*)') {
        $env:MY_FILE_PATH = '/mnt/' + $matches[1].ToLower() + '/' + $matches[2].Replace('\', '/')
        # e.g. W:\GitHub\project\file.json → /mnt/w/GitHub/project/file.json
    }
}
# Docker Desktop: leave MY_FILE_PATH unset — Desktop translates Windows paths natively.
```

---

### 4. Docker Compose Command Selection

**Prefer the `docker compose` v2 plugin**, falling back to a standalone `docker-compose`
binary only if the plugin is unavailable. Docker Compose v1 is EOL (June 2023); a standalone
`docker-compose` today is itself v2, and the [`docker-wsl2-setup`](../docker-wsl2-setup)
skill installs Compose specifically as a `~/.docker/cli-plugins` symlink so the canonical
`docker compose` form works.

**Pitfall**: do NOT check exit codes inside `if`/`elseif` expressions — PowerShell does not
allow statements (`;`) inside expressions and throws a parser error (see Pitfall 5):

```powershell
# WRONG — parser error: "Missing closing ')' in expression"
if ((docker help compose 2>&1 | Out-Null; $LASTEXITCODE -eq 0)) { ... }
```

Correct pattern: run the probe first, then branch on the result:

```powershell
docker help compose 2>&1 | Out-Null
$composePlugin = ($LASTEXITCODE -eq 0)

if ($composePlugin) {
    $dc = { docker compose @args }; $dcDisplay = 'docker compose'
    Write-Host "Using docker compose (v2 plugin)"
} elseif (Get-Command 'docker-compose' -ErrorAction SilentlyContinue) {
    $dc = { docker-compose @args }; $dcDisplay = 'docker-compose'
    Write-Host "Using standalone docker-compose"
} else {
    throw "Docker Compose is not installed."
}
```

---

### 5. Reliable Readiness Detection (Two-Signal Approach)

Do **not** make `Invoke-WebRequest` or `curl.exe` the *only* readiness signal. Whether an
HTTP poll from Windows reaches a WSL2-published port depends on the machine's WSL networking
mode, which a launcher cannot assume: under `networkingMode=mirrored` (what
[`docker-wsl2-setup`](../docker-wsl2-setup) configures) the distro shares the host network
namespace and the poll is reliable; under the default NAT mode it goes through the
`wslrelay` forwarding hop, which is not (Pitfall 3). The two signals below work in both
modes, which is why they are the default — add an HTTP probe on top only where the launcher
must know the app is *answering* rather than merely started (§7), and dial it with the IPv4
literal, never the name `localhost` (Pitfall 10).

Do **not** rely solely on `docker inspect` health status. Docker healthchecks have
`start_period` + `interval` delays (often 90+ seconds total) before a fresh container
is ever marked `healthy`.

**Use both signals together**:

```powershell
# Set timeout to at least start_period + retries × interval from docker-compose.yml
$timeout = 240
$counter = 0
$ready = $false

while ($counter -lt $timeout) {
    # Signal 1: Docker's healthcheck status.
    # Instant on re-runs; delayed on fresh starts due to start_period + interval.
    $health = docker inspect --format='{{.State.Health.Status}}' <container-name> 2>&1
    if ($health -eq 'healthy') { $ready = $true; break }

    # Signal 2: Parse container logs for the service's own startup message.
    # Runs entirely through the Docker daemon — no WSL2 networking involved.
    # Catches fresh starts seconds after the service is ready, well before
    # Docker's healthcheck would fire.
    $allLogs = docker logs <container-name> 2>&1 | Out-String
    if ($allLogs -match '<startup pattern>') { $ready = $true; break }

    Write-Host "   Still waiting... ($counter/$timeout seconds)"
    # Reuse $allLogs — no second docker logs call needed:
    ($allLogs -split "`n" | Where-Object { $_ -match '\S' } | Select-Object -Last 3) |
        ForEach-Object { Write-Host "     $_" }

    Start-Sleep -Seconds 5
    $counter += 5
}

if (-not $ready) { throw "Service did not start within $timeout seconds." }
```

**Startup log patterns** to match (examples):

| Service | Pattern |
| --- | --- |
| Keycloak 26.x | `'Keycloak .* started in'` |
| Spring Boot | `'Started \w+ in'` |
| Quarkus | `'started in \d+\.\d+s'` |
| Express / Node.js | `'listening on port'` |

---

### 6. Missing Bind-Mount Files → Docker Creates a Directory

If a file listed as a bind-mount in `docker-compose.yml` does not exist on the host when
`docker compose up` runs, Docker silently **creates a directory** at that path instead of
mounting a file. This breaks any container that expects a regular file (e.g., SQL init
scripts, config files) and produces confusing errors at runtime rather than at startup.

**Symptoms**: init scripts silently skipped, `Is a directory` errors inside the container,
or a postgres init sequence that partially runs.

**Fix**: ensure every bind-mounted file is present on the host before calling
`docker compose up`. In a PS1 launcher that copies files from another location, verify the
copy manifest is complete — a missing entry means Docker creates a ghost directory on first
run that persists across restarts.

```powershell
# Verify critical bind-mount files exist before starting compose
$requiredFiles = @(
    'scripts/devenv/init_platform.sql',
    'scripts/devenv/init_agent_runtime.sql'
)
foreach ($f in $requiredFiles) {
    if (-not (Test-Path $f -PathType Leaf)) {
        throw "Required bind-mount file missing: $f"
    }
}
```

---

### 7. Access-Info Banner for `up` (gated, foreground/detached-aware)

A pass-through launcher should tell the user where to reach the app after starting it — but
only for `up`, and at the right moment. Three subtleties, all from the pass-through design:

- **Default to `up -d`, not `up`.** A bare `.\compose.ps1` is what newcomers run. If it
  defaults to a foreground `up`, the access info scrolls past and they're left staring at a
  live log stream with no idea what to do. Defaulting to detached `up -d` returns to the
  prompt and (per the placement rule below) leaves the service URLs as the last thing on
  screen. It is slightly more opinionated than mirroring `docker compose up`, but the UX win
  is worth it — and `up` (foreground) becomes an explicit entry in the "useful commands".
- **Gate it to `up`.** `down`, `logs`, `config`, `restart` must not print service URLs.
  Detect with `$composeArgs -contains 'up'`.
- **Placement depends on foreground vs detached.** A foreground `up` (no `-d`) blocks attached
  to the logs until Ctrl-C — there is no "after", so print the banner **before** invoking. A
  detached `up -d` returns immediately, so print **after**, otherwise the URLs are scrolled
  off-screen by the `Container ... Started` lines. Keep the `Running:` echo **directly above**
  the live `docker compose` output in both modes (i.e. *after* the foreground banner), so the
  two layouts mirror each other and the banner's own blank lines don't double up.

```powershell
[string[]]$composeArgs = if ($args.Count -gt 0) { $args } else { 'up', '-d' }   # detached default
$isUp       = $composeArgs -contains 'up'
$isDetached = ($composeArgs -contains '-d') -or ($composeArgs -contains '--detach')

if ($isUp -and -not $isDetached) { Show-AccessInfo }   # foreground: banner before the "Running:" line

Write-Host "Running: docker compose $($composeArgs -join ' ')"   # always directly above the output
& $dc @composeArgs
$exitCode = $LASTEXITCODE

if ($isUp -and $isDetached -and $exitCode -eq 0) { Show-AccessInfo }  # detached: banner after it returns
exit $exitCode
```

`Show-AccessInfo` is a small `Write-Host` helper listing the stack's URLs and a couple of
handy commands (see [`examples/compose.ps1`](examples/compose.ps1)). Do **not** restore an
unconditional "Service is ready!" banner from a `up -d` + readiness-wait template into a
pass-through launcher: for a foreground `up` it would print only after Ctrl-C (i.e. never, in
practice), and for non-`up` commands it would be nonsense.

**Print the banner only once it is true.** `up -d` returns when the containers have *started*,
which for a dev server with a compile step (Next.js, Vite, Angular) is 30–60 s before anything
answers. The banner then advertises a URL that returns a blank page, and the first impression is
a broken stack rather than one that needs a moment. Put the readiness wait from §5 *before*
`Show-AccessInfo` — the URLs stay the last thing on screen either way, and now they are accurate:

```text
Waiting for the app to compile - the dev server builds on first start, and :3000 stays blank
until it is done ...
  Ready - http://127.0.0.1:3000 is answering.
```

**Print the IPv4 literal in the banner too**, not the name `localhost`. A browser handles
either (it races both address families), so this looks like a free choice — but banner URLs
are what people copy into `.env` files, healthchecks and test configs, and there a sequential
dialer pays the ~21 s IPv6 stall of Pitfall 10 per connection against a WSL2-published port.
The literal is exactly as boot-stable as the name, so there is nothing to trade away.

---

### 8. After `up -d`: Report What Did Not Survive

`docker compose up -d` exits **0 once it has started everything**, not once anything works. A
container that dies a second later — a failed migration, an unreachable dependency, a bad env
value — leaves an exit code of 0, a cheerful `Container ... Started` line, and (per §7) a list of
URLs. The user's first evidence is `ERR_CONNECTION_REFUSED` in the browser, with nothing
connecting it back to the container that died. They then have to know to run `logs` at all.

After a detached `up`, ask Compose what is actually running and print the ones that are not,
with the tail of their log:

```powershell
function Show-FailedContainers {
    param([scriptblock]$Dc, [string[]]$ProfileArgs)

    # `ps --format json` is NDJSON on current Compose and a single JSON array on older ones —
    # parse per line and let a whole-array line come back as an array either way.
    function Get-Failed {
        $rows = @()
        foreach ($line in ((& $Dc @ProfileArgs ps --all --format json 2>$null) -split "`n")) {
            $t = $line.Trim(); if (-not $t) { continue }
            try { $rows += ($t | ConvertFrom-Json) } catch { continue }
        }
        # One-shot init containers exit 0 by design — only non-zero exits and loops count.
        return @($rows | Where-Object { $_.State -eq 'restarting' -or ($_.State -eq 'exited' -and $_.ExitCode -ne 0) })
    }

    $failed = Get-Failed
    if (-not $failed) { return }

    # A non-zero exit is final. `restarting` is ALSO what a container looks like for a second or
    # two after its restart policy fired, so a service recovering on its second attempt would be
    # announced as a crash loop while it was busy coming up. Look again before claiming anything.
    if ($failed | Where-Object { $_.State -eq 'restarting' }) {
        Start-Sleep -Seconds 8
        $failed = Get-Failed
        if (-not $failed) { return }
    }

    Write-Host 'Not running - the URLs above will refuse the connection:' -ForegroundColor Red
    foreach ($c in $failed) {
        $what = if ($c.State -eq 'restarting') { 'is restarting (crash loop)' } else { "exited with code $($c.ExitCode)" }
        Write-Host "  $($c.Name) ($($c.Service)) $what" -ForegroundColor Red
        foreach ($l in ((& $Dc @ProfileArgs logs --tail 12 --no-log-prefix $c.Service 2>&1) -split "`n")) {
            if ($l.Trim()) { Write-Host "    $($l.TrimEnd())" }
        }
        Write-Host "  Full log: .\compose.ps1 logs $($c.Service)"
    }
}
```

Two details that decide whether this helps or misleads. **Pass the same `--profile` flags** the
`up` used — `ps` and `logs` only see services of the profiles they are told about, so without
them a dead container in an optional profile is invisible. And **do not call a transient
`restarting` a crash loop**: the re-check above is what keeps the report trustworthy, and a
report that cries wolf is worse than none.

---

### 9. `down` Must Enable Every Profile

Compose only knows the services of the **active** profiles. A `down` without `--profile`
therefore removes the default services and their volumes, then cannot remove the networks the
still-running profile containers hang off:

```text
✔ Volume myapp_postgres_data  Removed
! Network myapp_default       Resource is still in use
```

What is left is a project whose data volumes are gone while half its containers keep running —
and a message that never mentions the missing flag. Since `down` means "tear down what this
project started", enable all profiles for it (`--profile *`, Compose v2.20+):

```powershell
$hasProfile = @($composeArgs | Where-Object { $_ -eq '--profile' -or $_ -like '--profile=*' }).Count -gt 0
if (($composeArgs -contains 'down') -and -not $hasProfile) {
    [string[]]$composeArgs = @('--profile', '*') + $composeArgs
    Write-Host 'down: enabling all profiles, so the optional-profile containers go with it'
}
```

An explicit `--profile` from the caller still wins, and no other subcommand is touched — `up`
should keep starting only what it was asked for.

---

### 10. `restart` Does Not Re-read the Env-File

`env_file:` is resolved when a container is **created** and frozen into its `Config.Env`.
`docker compose restart` reuses that container — so editing the env-file and restarting reports
success, brings the service back, and keeps the old values. Nothing reports it, and the printed
help usually makes it worse by naming `restart` as the way to apply a change.

Only the launcher sees both the file and the container, so it can decide. Upgrade `restart` to a
recreate exactly when the two disagree, and say why:

```powershell
$stale = @(Get-StaleEnvServices -Dc $dc -Services $restartSvcs)
if ($stale) {
    Write-Host "$($stale -join ', '): the running container's environment no longer matches $envFile." -ForegroundColor Yellow
    [string[]]$composeArgs = @('up', '-d', '--no-deps', '--force-recreate') + $stale
    $isUp = $true; $isDetached = $true   # it IS an `up -d` now — let the rest of the script treat it as one
}
```

Three details decide whether this helps or misleads.

**Compare values, not timestamps.** The obvious test — env-file mtime against container creation
time — is wrong wherever anything *writes* the env-file during startup (an IdP seed writing back
generated ids is the common case): the file is rewritten seconds **after** the containers were
created, so every service looks stale forever and the check quietly degrades into "always
recreate". Ask Compose instead — `docker compose config` merges `env_file`, applies the
`environment:` precedence and interpolates exactly as an `up` would:

```powershell
$model   = (& $Dc --profile '*' config --format json | Out-String | ConvertFrom-Json)
$desired = $model.services.PSObject.Properties[$row.Service].Value.environment
$actual  = @{}   # from: docker inspect -f '{{json .Config.Env}}' <container>  → "KEY=VALUE" entries
# stale ⇔ any key in $desired differs from $actual (compare ONLY keys in the model —
# Config.Env also carries the image's own PATH/NODE_VERSION, which say nothing about staleness)
```

**Pass `--no-deps`.** A `restart` acts on an already-running stack, so re-resolving dependencies
buys nothing — and where a seed container is in the chain, walking it re-runs the seed, which
rewrites the env-file and reverts the very edit that triggered the recreate.

**Keep it conditional.** `--force-recreate` re-runs the entrypoint (migrations, preconfiguration,
then the dev server), turning a two-second bounce into a minute. Paying that on every restart
trades one annoyance for a worse one. Recreating also updates the container's timestamp and
environment, so the condition clears itself.

---

## Additional Resources

- [`references/pitfalls.md`](references/pitfalls.md) — extended notes on each pitfall with root cause analysis
- [`examples/compose.ps1`](examples/compose.ps1) — annotated thin pass-through wrapper template
