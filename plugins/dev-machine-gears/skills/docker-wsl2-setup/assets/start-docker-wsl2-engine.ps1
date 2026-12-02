<#
.SYNOPSIS
    Starts the WSL2 distro that hosts the rootless Docker daemon.

.DESCRIPTION
    Boots the target distro (a no-op if it is already running). systemd inside the
    distro then starts the rootless Docker user service on its own, because the
    setup script enabled lingering for the user, so the service does not need a
    login session to stay alive.

    Run by the "Start Docker WSL2 Engine" logon task, so Docker is available in
    every Windows terminal without anyone opening a WSL window first. Combined with
    the instanceIdleTimeout/vmIdleTimeout settings in %USERPROFILE%\.wslconfig, one
    boot per Windows session is enough: nothing tears WSL down again while idle.

    Also useful manually after a `wsl --shutdown`.

.PARAMETER Distro
    Name of the WSL2 distribution hosting the Docker engine.
    Defaults to the current WSL default distro.

.PARAMETER TimeoutSeconds
    How long to wait for the daemon to answer on tcp://127.0.0.1:2375. Expect ~20 s
    on a cold start: Docker deliberately slows startup when binding a TCP socket
    without --tlsverify. Pass 0 to boot the distro and return immediately.

    The probe below connects to the IPv4 literal, not to "localhost". The daemon binds
    IPv4 only, and a connect to ::1 is dropped rather than refused — so probing the name
    would block ~21 s per attempt on the Windows TCP timeout, blowing the poll interval
    and making a healthy daemon look unreachable within a short -TimeoutSeconds.

.NOTES
    No administrator privileges required.
    Deployed to %USERPROFILE%\.docker\ by install-docker-wsl2-windows-integration.ps1.
#>

param(
    [string]$Distro = "",
    [int]$TimeoutSeconds = 60
)

$ErrorActionPreference = "Stop"

if (-not $Distro) {
    # wsl.exe writes UTF-16LE, which PowerShell reads as one character per byte:
    # every other character is a NUL that Trim() keeps, so "Ubuntu" arrives as
    # "U`0b`0u`0n`0t`0u" and no distro of that name exists. Strip the NULs.
    $Distro = (wsl.exe -l -q 2>$null | ForEach-Object { ($_ -replace "`0", "").Trim() } | Where-Object { $_ } | Select-Object -First 1)
    if (-not $Distro) {
        Write-Error "No WSL distro found. Specify one with -Distro <name>."
        exit 1
    }
}

# Boots the distro if it is not running; returns immediately if it is.
wsl.exe -d $Distro -e true | Out-Null

if ($TimeoutSeconds -le 0) { exit 0 }

$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
while ((Get-Date) -lt $deadline) {
    $probe = New-Object System.Net.Sockets.TcpClient
    try {
        $probe.Connect("127.0.0.1", 2375)
        $probe.Close()
        Write-Host "Docker daemon is reachable at tcp://127.0.0.1:2375 (distro: $Distro)."
        exit 0
    } catch {
        Start-Sleep -Seconds 2
    } finally {
        $probe.Dispose()
    }
}

Write-Warning "Distro '$Distro' was started but nothing is listening on 127.0.0.1:2375 after $TimeoutSeconds s."
Write-Warning "Check the daemon with: wsl -d $Distro -e systemctl --user status docker"
exit 1
