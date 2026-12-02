# Docker Compose PowerShell Launcher — Pitfall Reference

## Pitfall 1: `COMPOSE_CONVERT_WINDOWS_PATHS` converts to `/w/…`, not `/mnt/w/…`

**Symptom**: Setting `$env:COMPOSE_CONVERT_WINDOWS_PATHS = '1'` before `docker compose up`
still results in a bind mount that is empty, or a container that reports the mounted file
missing — on a machine where the variable is *not* accompanied by drive-letter symlinks.

**Root cause**: the variable is honored, and the conversion it performs is not the one most
people assume. Compose v2 loads projects through compose-go: `cli/options.go` passes
`COMPOSE_CONVERT_WINDOWS_PATHS` into `loader.Options.ConvertWindowsPaths`
(`withConvertWindowsPaths`), and `loader/loader.go` runs `convertVolumePath` over every
service's volumes when that option is set. The output is the MSYS-style `/w/GitHub/project`,
which exists only if something has made `/w` resolve. Under WSL2 the drive is mounted at
`/mnt/w`, so the converted path points at nothing and Docker helpfully creates an empty
directory there — it does not error.

The [`docker-wsl2-setup`](../../docker-wsl2-setup) skill closes that gap deliberately: its
engine script symlinks `/<letter> → /mnt/<letter>` for every mounted drive, and its
`configure-docker-wsl2-env.ps1` sets the variable. On a machine it set up, relative bind
mounts therefore work with no launcher involvement at all.

> [!WARNING]
> **Do not "clean up" the variable or the symlinks.** An earlier revision of this skill
> called the variable Compose-v1-only dead code and told launchers to delete it; that claim
> was wrong, and acting on it breaks every compose file on a `docker-wsl2-setup` machine
> that relies on plain relative bind mounts. The variable and the symlinks are that skill's
> to own — this one neither sets nor unsets them.

**Fix**: keep converting paths in the launcher regardless, because the machine-level
mechanism is not portable — a hand-built WSL2 box, a CI runner, or a Docker Desktop machine
has neither piece. Use the env-var-with-default pattern in docker-compose.yml and inject
`/mnt/<drive>/…` from the PS1 script (Pattern 3 in SKILL.md). The two mechanisms compose:
an injected path is already Linux-shaped, so `convertVolumePath` finds no drive letter and
leaves it alone.
Without a launcher, running `docker compose` from inside WSL also works: the path is
already `/mnt/<drive>/…` there.

---

## Pitfall 2: Windows drive-letter colon breaks Docker volume spec parsing

**Symptom**:

```text
Error response from daemon: invalid volume specification:
'W:\GitHub\project\file.json:/container/path:rw'
```

**Root cause**: Docker's volume specification format is `host:container[:options]`,
using `:` as delimiter. A Windows absolute path like `W:\path` contains a second colon
(after the drive letter), producing a spec with too many `:` separators. The parser
either rejects it entirely or misparses the fields.

**Why Docker Desktop doesn't have this problem**: Docker Desktop runs its own translation
layer that intercepts Windows paths before they reach the daemon. Bare Docker CLI + WSL2
has no such layer — paths go directly to the Linux daemon.

**Fix**: Convert `W:\path\to\file` → `/mnt/w/path/to/file` in the PS1 script and inject
via an environment variable the compose file reads.

---

## Pitfall 3: `Invoke-WebRequest` / `curl.exe` can't reach WSL2-hosted ports

**Symptom**: Health check loop never exits even though the service is running and
accessible from a browser on the same machine.

**Root cause**: this is a property of the machine's **WSL networking mode**, not of WSL2 as
such — which is why it reproduces on one machine and not the next.

| `.wslconfig` `[wsl2] networkingMode` | What a Windows-side HTTP poll traverses | Reliable? |
| --- | --- | --- |
| `nat` (the default) | `wslrelay.exe` forwards Windows loopback into the VM | No — the forwarding gap below |
| `mirrored` (what [`docker-wsl2-setup`](../../docker-wsl2-setup) sets) | nothing: the distro shares the host network namespace | Yes |

Under NAT the daemon exposes ports on the WSL2 VM's loopback interface and Windows forwards
its own loopback there through a relay. That relay is unreliable for native Windows
processes in some configurations (network adapter state, distro version, Windows build), and
after sleep/resume it can stop forwarding entirely. `Invoke-WebRequest` and `curl.exe` are
native Windows processes and hit the gap; a browser may take a different path and keep
working, which makes the diagnosis confusing. The same relay mangles Docker's hijacked
attach stream — a foreground `docker run` that exits 0 and prints nothing is the same root
cause, and is why `docker-wsl2-setup` switched to mirrored mode in the first place.

**Fix**: keep `docker inspect` healthcheck status + container log scanning as the readiness
signals, since both go through the Docker daemon and work in either mode. A launcher runs on
machines it did not configure, so it cannot assume mirrored networking — but it may add an
HTTP probe as an *extra* signal where it needs to know the app answers rather than merely
started (SKILL.md §7). Check the mode before blaming the relay:

```powershell
Select-String -Path "$env:USERPROFILE\.wslconfig" -Pattern 'networkingMode'
```

> [!NOTE]
> Two other diagnoses look like this one and are not it. If the mode is `mirrored`, the
> relay is out of the picture entirely — look at the container, not the network. And a
> request that *eventually* succeeds after ~21 s is never a forwarding gap: that is the
> IPv6 stall in Pitfall 10, which swapping in `127.0.0.1` fixes outright. The relay gap is
> the diagnosis only under NAT, and only when the request fails or hangs indefinitely with
> the IPv4 literal too.

---

## Pitfall 4: Docker healthcheck alone is too slow for fresh starts

**Symptom**: Script reports timeout after 120 seconds even though the service started
at second 15 (visible in the log output during the wait).

**Root cause**: Docker healthchecks have a `start_period` (grace period during which
failures don't count) and an `interval` (time between checks). A typical config of
`start_period: 60s` + `interval: 30s` means the container won't be marked `healthy`
until at least 60–90 seconds after it actually started. The status stays `starting`
until the first successful check after `start_period` expires.

**Fix**: Add the log-scan signal as a second readiness indicator. The service logs its
own startup message immediately — this can be detected within seconds of startup
regardless of Docker's healthcheck schedule.

**Timeout sizing**: Set `$timeout` to at least `start_period + retries × interval`
so the script never gives up before Docker itself does. Example: `start_period: 60s`,
`retries: 5`, `interval: 30s` → minimum timeout = 60 + 5×30 = 210s → use 240s.

---

## Pitfall 5: Semicolon inside `elseif` expression causes parser error

**Symptom**:

```text
ParserError: Missing closing ')' in expression.
```

**Root cause**: PowerShell's parser does not allow statement separators (`;`) inside
expressions. The pattern `elseif ((cmd; $LASTEXITCODE -eq 0))` attempts to use a
statement inside an expression, which is valid in bash but illegal in PowerShell.

**Fix**: Run the command as a separate statement before the `if/elseif` block, capture
the result in a variable, and reference that variable in the condition:

```powershell
# Before the if block:
some-command 2>&1 | Out-Null
$commandSucceeded = ($LASTEXITCODE -eq 0)

# In the if block:
} elseif ($commandSucceeded) {
```

---

## Pitfall 6: `$healthStatus -match 'healthy'` also matches `unhealthy`

**Symptom**: Script reports Keycloak ready but the service is actually broken.

**Root cause**: PowerShell's `-match` operator does substring/regex matching.
`'unhealthy' -match 'healthy'` returns `$true` because `healthy` is a substring
of `unhealthy`.

**Fix**: Use `-eq` for exact equality when checking Docker health status:

```powershell
if ($health -eq 'healthy') { ... }    # correct
if ($health -match 'healthy') { ... } # wrong — also matches 'unhealthy'
```

---

## Pitfall 7: A tcp-exposed daemon's stderr notice + `$ErrorActionPreference = 'Stop'` kills the script

**Symptom**: The launcher exits immediately with a Docker `[DEPRECATION NOTICE]` (or any
other stderr line) surfaced as a PowerShell error, before it runs a single Compose command:

```text
start-service.ps1 : [DEPRECATION NOTICE]: API is accessible on http://0.0.0.0:2375 without encryption.
    + CategoryInfo          : NotSpecified: (:) [Write-Error], WriteErrorException
```

**Root cause**: A bare Docker CLI + WSL2 setup is wired with
`DOCKER_HOST=tcp://127.0.0.1:2375` (an unencrypted TCP socket). The daemon prints a
`[DEPRECATION NOTICE]` to **stderr on every single command**. When the script both sets
`$ErrorActionPreference = 'Stop'` *and* captures that output with `2>&1` (e.g.
`docker info 2>&1 | Out-String`), Windows PowerShell 5.x wraps each stderr line in a
`NativeCommandError` ErrorRecord, and under `Stop` that record becomes a **terminating
error** — caught by the script's own `catch`, which reports the notice as a fatal error.
The probe command (`docker info`) actually returned exit code 0; nothing was wrong.

**Fix**: Use `$ErrorActionPreference = 'Continue'` for launchers that capture docker
output with `2>&1`. `throw` still terminates under `Continue`, so explicit error handling
(`if ($LASTEXITCODE -ne 0) { throw ... }`) is unaffected — only the spurious
stderr-as-terminating-error behavior goes away.

```powershell
# Safe even when DOCKER_HOST points at a tcp daemon that spams stderr.
$ErrorActionPreference = 'Continue'
...
$dockerInfoOutput = docker info 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw "Docker is not running." }   # still terminates
```

Do **not** keep `'Stop'` and try to scrub stderr — every captured docker invocation
(`docker info`, `docker help compose`, `docker inspect`, `docker logs`) hits the same
notice and would need individual handling.

---

## Pitfall 8: Assigning to `$IsWindows` trips PSScriptAnalyzer even when guarded

**Symptom**: PSScriptAnalyzer reports `PSAvoidAssignmentToAutomaticVariable` on a line that
is already guarded against the runtime error:

```powershell
if (-not (Test-Path Variable:IsWindows)) { $IsWindows = $env:OS -eq 'Windows_NT' }
#                                          ~~~~~~~~~~ still flagged
```

**Root cause**: `$IsWindows` is a read-only automatic variable on PowerShell Core (pwsh
6+). The `Test-Path Variable:IsWindows` guard prevents the *runtime* assignment error (it
only assigns on Windows PowerShell 5.x, where `$IsWindows` does not exist). But
PSScriptAnalyzer flags the assignment **statically** — it cannot reason about the runtime
guard — so the warning persists and shows up in CI lint.

**Fix**: Never assign to the automatic `$IsWindows` at all. Read it if present, otherwise
fall back, into a **custom** variable, and use that variable everywhere:

```powershell
# No assignment to $IsWindows -> no PSScriptAnalyzer warning, works on pwsh and 5.x.
$onWindows = if (Test-Path Variable:IsWindows) { $IsWindows } else { $env:OS -eq 'Windows_NT' }
...
$gradlew = if ($onWindows) { 'gradlew.bat' } else { 'gradlew' }
```

---

## Pitfall 9: A single-element default arg array is unwrapped, then splat enumerates the string

**Symptom**: A pass-through launcher works with explicit arguments
(`.\compose.ps1 config --services`) but fails with **no** arguments, where it defaults to
`up`. Docker prints its help, and (with the standalone `docker-compose` shim) you get:

```text
unknown docker command: "compose u"
```

The `up` has been split into `u` and `p` — Docker ran `... u p`, where `u` is an unknown
command.

**Root cause**: two PowerShell behaviors compounding:

1. An `if` used as an **expression** sends its branch value through pipeline output
   processing, which **unwraps a single-element array** to a scalar. So
   `$composeArgs = if (...) { $args } else { @('up') }` makes `$composeArgs` the *string*
   `'up'`, not the array `@('up')`. (`$composeArgs.Count` is still `1` and
   `$composeArgs -join ' '` is still `up`, because a scalar string reports `.Count = 1` —
   so the bug is invisible until you splat.)
2. Splatting a **string** with `@composeArgs` enumerates it **character by character**, so
   the callee receives `'u','p'` instead of `'up'`.

With explicit arguments the bug hides, because `$args` is always a real array and is never
unwrapped.

**Fix**: force an array with a `[string[]]` cast so the splat always passes whole tokens:

```powershell
# [string[]] coerces a scalar 'up' back into @('up'); @composeArgs then splats whole tokens.
[string[]]$composeArgs = if ($args.Count -gt 0) { $args } else { 'up' }
& $dc @composeArgs
```

---

## Pitfall 10: The host name `localhost` costs ~21 s per connection against a WSL2 daemon

**Symptom**: Everything works, but slowly, and the slowness scales with the number of
connections rather than the amount of work. A PowerShell readiness loop polling
`http://localhost:<port>` appears to hang; a testcontainers-backed integration suite takes
several times longer than it should (measured: one integration test 26 s on `127.0.0.1`
versus 71 s on `localhost`). Nothing ever reports an error, so it reads as "Docker is
slow on Windows". Note the symptom is slowness, not silence: a run that emits *nothing*
is buffering (piped through `tail`) or compiling, which is a different problem. Confusingly, `docker` commands themselves look fine — see
the dialer table below for why that is not the exoneration it appears to be.

**Root cause**: `getaddrinfo("localhost")` returns `::1` **before** `127.0.0.1`. A rootless
WSL2 daemon binds IPv4 only (RootlessKit publishes `0.0.0.0:2375`), and the `::1` SYN is
**dropped rather than refused** — so the client cannot fail fast. It waits out the full
Windows TCP connect timeout (~21 s), then retries over IPv4 and succeeds. Measured:

| Dialer | `localhost:2375` | `127.0.0.1:2375` |
| --- | --- | --- |
| **Sequential** — PowerShell/.NET, Python, **Rust (tokio)** | **~21 000 ms** (`WinError 10060`, then IPv4 retry) | ~1–20 ms |
| **Go dual-stack (Happy Eyeballs)** — the `docker` CLI | **~490 ms** (races both families) | ~150 ms |

**The `docker` CLI is the least affected consumer**, so "docker seems fine" does not rule
this out — Go races the address families while PowerShell and Rust wait out the full
timeout. Probe with a sequential dialer or you will measure the wrong thing.

The cost is per **connection**, not per command, which is why it hides in a single call and
dominates anything that opens many. It applies to every host name pointing at a
WSL2-published port, not just `DOCKER_HOST`: database URLs, healthcheck URLs, and
testcontainers' `get_host()` (which derives its host from `DOCKER_HOST`) all inherit it.

**Fix**: use the IPv4 literal everywhere — `tcp://127.0.0.1:2375`, `http://127.0.0.1:<port>`,
`postgres://…@127.0.0.1:<port>/…`. It is exactly as boot-stable as the name (unlike the WSL
VM's NAT IP, which is reassigned every boot) and skips the doomed IPv6 attempt entirely.
The `docker-wsl2-setup` skill's `configure-docker-wsl2-env.ps1` writes the literal form.

Confirm the diagnosis in seconds rather than reasoning about it — a ~21000 ms / ~1 ms split
is the signature:

```powershell
Measure-Command { Test-NetConnection -ComputerName localhost -Port 2375 }
Measure-Command { Test-NetConnection -ComputerName 127.0.0.1 -Port 2375 }
```

---

## Pitfall 11: `$array[($i+1)..($array.Count-1)]` counts BACKWARDS when the range is empty

A launcher often needs the service names a user passed after the verb — everything after `up`
that is not a flag:

```powershell
$verb  = [array]::IndexOf($composeArgs, 'up')
$named = @($composeArgs[($verb + 1)..($composeArgs.Count - 1)] | Where-Object { $_ -notlike '-*' })
```

For a bare `up` this reads `$composeArgs[1..0]`. PowerShell does **not** return an empty range
there — `1..0` is a *descending* sequence, so it yields indices 1 and 0: one out-of-bounds `$null`
and the verb itself. `$named` then contains `up`, the code concludes a service list was given, and
whatever it gates on that (profile derivation, post-`up` fix-ups) is silently skipped for exactly
the invocation newcomers use.

Guard the range explicitly:

```powershell
$named = @()
if ($verb -ge 0 -and ($verb + 1) -lt $composeArgs.Count) {
    $named = @($composeArgs[($verb + 1)..($composeArgs.Count - 1)] | Where-Object { $_ -notlike '-*' })
}
```

Nothing errors, nothing warns — the only symptom is a feature that quietly does not fire.

---

## Pitfall 12: `Write-Host` output is invisible to `2>&1 | Out-String`

Testing a launcher by capturing its output and matching on it will "prove" the messages are
missing:

```powershell
$out = (.\compose.ps1 2>&1 | Out-String)
$out -match 'Waiting for the app'      # False — yet the line is on screen
```

`Write-Host` writes to the **information stream** (6), which `2>&1` (error → success) does not
redirect. Only the native `docker compose` output is captured. Use `6>&1` as well, use
`Write-Output` where the value is meant to be consumed, or verify from the console/transcript
instead of a capture. Worth knowing before concluding a message was not printed.

---

## Pitfall 13: `Select-Object -First N` terminates the upstream command

Trimming a launcher's output for a test can abort the very thing being tested:

```powershell
.\compose.ps1 up -d | Select-Object -First 8      # kills `docker compose up` mid-flight
```

`Select-Object -First` stops the pipeline once it has enough items, and PowerShell propagates
that stop to the upstream native command. A long-running `up` is cut off part-way, leaving
containers in `Created` — which then looks like a bug in the launcher. Capture everything first
and slice afterwards:

```powershell
$out = (.\compose.ps1 up -d 2>&1 6>&1 | Out-String)
$out.Trim() -split "`n" | Select-Object -First 8
```

## Pitfall 14: Deciding "is this container's environment stale?" by timestamp

The obvious test for whether a running container still matches its env-file is mtime against
creation time:

```powershell
(Get-Item $envFile).LastWriteTimeUtc -gt (container .Created)   # WRONG in any seeded stack
```

It reads as conservative and is wrong wherever something *writes* the env-file during startup — an
IdP seed writing back generated client ids and service-account keys is the common case. The seed
runs as part of `up`, so the file is rewritten **seconds after** Compose created the containers:

```text
env-file   (UTC): 15:41:59.158Z
app created(UTC): 15:41:53.906Z     <- permanently "older"
```

Every service is then stale on every check, and a feature built on it — "recreate only when the
environment changed" — silently degrades into "always recreate", still *printing* the conditional
explanation. The failure is invisible precisely because the wrong answer is the safe-looking one.

Compare **values** instead, and let Compose resolve them, since it is the thing that would apply
them:

```powershell
$model   = (& $Dc --profile '*' config --format json | Out-String | ConvertFrom-Json)
$desired = $model.services.PSObject.Properties[$service].Value.environment
# vs. docker inspect -f '{{json .Config.Env}}' <container>  → "KEY=VALUE" entries
```

`docker compose config` merges `env_file`, applies the `environment:` precedence (a compose-level
`environment:` entry beats the env-file — comparing raw file contents gets this wrong) and
interpolates, exactly as an `up` would. Compare only keys present in that model: `Config.Env` also
carries the image's own `PATH`/`NODE_VERSION`, which say nothing about staleness.
