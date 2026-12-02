<#
.SYNOPSIS
    Points the Windows Docker CLI at the rootless Docker daemon running in WSL2.

.DESCRIPTION
    Writes DOCKER_HOST=tcp://127.0.0.1:2375, COMPOSE_CONVERT_WINDOWS_PATHS=1 and
    TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/run/user/<uid>/docker.sock into the current
    user's environment (registry) and into the current session.

    The loopback address is used deliberately instead of the WSL2 VM's IP address, which
    is reassigned on every boot — that used to require a logon task to re-discover it and
    left every terminal opened before the change pointing at a dead address.

    The IPv4 *literal* is used just as deliberately instead of the name "localhost".
    Both are boot-stable, but the name taxes every new connection: getaddrinfo returns
    ::1 first, the rootless daemon binds IPv4 only (RootlessKit publishes 0.0.0.0:2375),
    and the ::1 SYN is dropped rather than refused — so a client cannot fail fast.

    How much that costs depends on the client's dialer, not on the tool. A sequential
    dialer (PowerShell/.NET, Python, Rust/tokio) waits out the whole Windows TCP connect
    timeout before retrying over IPv4: ~21000 ms. Go races both address families, so the
    docker CLI itself only pays ~490 ms — which is precisely why this goes undiagnosed,
    since "docker seems fine" looks like an alibi when it is not one.

    The cost is per connection, not per command, so it hides rather than fails. Anything
    deriving a host from DOCKER_HOST inherits it — testcontainers' get_host() above all,
    measured at 2.7x on one Rust integration test (26 s vs 71 s).

    Also rewrites any WSL2 IP still baked into persisted buildx builder definitions,
    which store their node endpoint on the Windows side and never follow DOCKER_HOST,
    and migrates an endpoint left on the slow "localhost" spelling.

    TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE tells Java Testcontainers (and the libraries
    that share its configuration) which daemon socket to mount into Ryuk, its cleanup
    container. By default it mounts /var/run/docker.sock, the rootful path; the rootless
    daemon's socket is /run/user/<uid>/docker.sock, so without the override Ryuk exits
    with "Cannot connect to the Docker daemon at unix:///var/run/docker.sock" and every
    suite fails before its first test. The value is a path inside the WSL2 distro, read by
    the daemon, not by Windows.

    Idempotent. Safe to re-run at any time; no running Docker daemon required.

.PARAMETER Distro
    The WSL distro hosting the daemon, used to look up the user id in the socket path.
    Defaults to the WSL default distro; falls back to uid 1000 (the first user WSL
    creates) when WSL cannot be asked.

.NOTES
    No administrator privileges required.
    Deployed to %USERPROFILE%\.docker\ by install-docker-wsl2-windows-integration.ps1.
#>

param(
    [string]$Distro = ""
)

$ErrorActionPreference = "Stop"

$dockerHost = "tcp://127.0.0.1:2375"

# The rootless daemon's socket lives under the distro user's runtime directory.
$wslArgs = @()
if ($Distro) { $wslArgs = @("-d", $Distro) }
$uid = $null
try { $uid = (& wsl.exe @wslArgs -- id -u 2>$null | Select-Object -First 1) } catch { }
if ("$uid".Trim() -notmatch '^\d+$') { $uid = "1000" }
$testcontainersSocket = "/run/user/$("$uid".Trim())/docker.sock"

# Persist for future sessions, and apply to this one so no new terminal is needed.
# Note: plain HTTP (no TLS). The endpoint is reachable from this machine only.
[System.Environment]::SetEnvironmentVariable("DOCKER_HOST", $dockerHost, [System.EnvironmentVariableTarget]::User)
[System.Environment]::SetEnvironmentVariable("COMPOSE_CONVERT_WINDOWS_PATHS", "1", [System.EnvironmentVariableTarget]::User)
[System.Environment]::SetEnvironmentVariable("TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE", $testcontainersSocket, [System.EnvironmentVariableTarget]::User)
$env:DOCKER_HOST = $dockerHost
$env:COMPOSE_CONVERT_WINDOWS_PATHS = "1"
$env:TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE = $testcontainersSocket

# Remove TLS-related variables if they exist
foreach ($var in @("DOCKER_TLS", "DOCKER_TLS_VERIFY", "DOCKER_CERT_PATH")) {
    [System.Environment]::SetEnvironmentVariable($var, $null, [System.EnvironmentVariableTarget]::User)
}

# Migrate buildx builders that still point at a hard-coded WSL2 IP, or at the slow
# "localhost" spelling. docker-container builders persist their node endpoint in a JSON
# file under %USERPROFILE%\.docker\buildx; that file never follows DOCKER_HOST, so a stale
# IP there surfaces as "i/o timeout" on the next build and a "localhost" there costs the
# ~21 s IPv6 stall per build — both independently of DOCKER_HOST.
$instances = "$env:USERPROFILE\.docker\buildx\instances"
if (Test-Path $instances) {
    Get-ChildItem $instances | ForEach-Object {
        $json  = Get-Content $_.FullName -Raw
        $fixed = $json -replace 'tcp://(?:\d{1,3}(?:\.\d{1,3}){3}|localhost):2375', $dockerHost
        if ($fixed -ne $json) {
            Set-Content -Path $_.FullName -Value $fixed -NoNewline
            Write-Host "Repointed buildx builder '$($_.Name)' at $dockerHost"
        }
    }
}

Write-Host "Docker environment variables updated!"
Write-Host "DOCKER_HOST: $dockerHost (plain HTTP - this machine only)"
Write-Host "COMPOSE_CONVERT_WINDOWS_PATHS: 1 (enables path conversion for WSL)"
Write-Host "TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE: $testcontainersSocket (socket Ryuk mounts)"
Write-Host ""
Write-Host "These variables are now set in your user environment (persistent across sessions)."
