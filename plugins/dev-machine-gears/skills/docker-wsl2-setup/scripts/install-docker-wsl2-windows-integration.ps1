<#
.SYNOPSIS
    Completes the Windows-side Docker WSL2 integration.

.DESCRIPTION
    1. Deploys Windows integration scripts from the skill's assets folder to
       %USERPROFILE%\.docker\:
         - configure-docker-wsl2-env.ps1  (points DOCKER_HOST at the WSL daemon)
         - start-docker-wsl2-engine.ps1   (boots the distro hosting the daemon)
         - uninstall-docker-wsl2.ps1      (full uninstall orchestrator)
         - keep-awake.ps1                 (holds off standby while a long command runs)
    2. Configures %USERPROFILE%\.wslconfig:
         - disables WSL's two idle timeouts, so the distro and VM stay up once
           started and the Docker daemon stays reachable;
         - enables mirrored networking, so attached/interactive `docker run`
           streams reach the Windows client (the NAT wslrelay hop mangles them).
    3. Preflights the mirrored-mode port collision: warns (read-only) if a
       Windows-side listener or stale netsh portproxy rule holds TCP 2375, which
       would make rootless dockerd fail to bind in the shared namespace.
    4. Runs configure-docker-wsl2-env.ps1 so DOCKER_HOST is set immediately.
    5. Registers a Task Scheduler logon task that starts the distro on every login.
    6. Removes the legacy IP-discovery task and script, if present.

.PARAMETER Distro
    Name of the WSL2 distribution hosting the Docker engine.
    Defaults to the current WSL default distro.

.NOTES
    No administrator privileges required.
    Part of the docker-wsl2-setup skill.
#>

param(
    [string]$Distro = ""
)

$ErrorActionPreference = "Stop"

$dockerDir = Join-Path $env:USERPROFILE ".docker"
$assetsDir = Join-Path $PSScriptRoot "..\assets"
$taskName  = "Start Docker WSL2 Engine"

# Names used by versions of this skill that discovered the WSL2 IP on each logon.
# Both word orders shipped ("Docker WSL2" and "WSL2 Docker"), so match every
# variant — a missed one silently re-pins DOCKER_HOST to the NAT IP at next logon,
# undoing this setup with no visible error.
$legacyTaskNames   = @(
    "Update Docker WSL2 Environment",
    "Update WSL2 Docker Environment"
)
$legacyScriptNames = @(
    "update-docker-wsl2-env.ps1",
    "update-wsl2-docker-env.ps1",
    "install-update-wsl2-docker-env-task.ps1",
    "install-update-docker-wsl2-env-task.ps1"
)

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

# Sets Key=Value under [Section] in an INI-style file, preserving everything else.
# Returns $true if the file content changed.
function Set-IniValue {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Section,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Value
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    if (Test-Path $Path) {
        foreach ($line in ((Get-Content $Path -Raw) -split "`r?`n")) { $lines.Add($line) }
        # Drop the trailing empty element produced by a final newline.
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq "") { $lines.RemoveAt($lines.Count - 1) }
    }

    $sectionStart = -1
    $sectionEnd   = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[(.+?)\]\s*$') {
            if ($Matches[1].Trim() -ieq $Section) {
                $sectionStart = $i
            } elseif ($sectionStart -ge 0 -and $sectionEnd -lt 0) {
                $sectionEnd = $i
            }
        }
    }
    if ($sectionStart -ge 0 -and $sectionEnd -lt 0) { $sectionEnd = $lines.Count }

    if ($sectionStart -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -ne "") { $lines.Add("") }
        $lines.Add("[$Section]")
        $lines.Add("$Key=$Value")
        [System.IO.File]::WriteAllLines($Path, $lines, (New-Object System.Text.UTF8Encoding($false)))
        return $true
    }

    for ($i = $sectionStart + 1; $i -lt $sectionEnd; $i++) {
        if ($lines[$i] -match "^\s*$([regex]::Escape($Key))\s*=") {
            if ($lines[$i] -match "^\s*$([regex]::Escape($Key))\s*=\s*$([regex]::Escape($Value))\s*$") {
                return $false
            }
            $lines[$i] = "$Key=$Value"
            [System.IO.File]::WriteAllLines($Path, $lines, (New-Object System.Text.UTF8Encoding($false)))
            return $true
        }
    }

    # Key absent: insert after the section's last non-empty line, so trailing blank
    # lines stay between sections rather than swallowing the new entry.
    $insertAt = $sectionEnd
    while ($insertAt -gt $sectionStart + 1 -and $lines[$insertAt - 1].Trim() -eq "") { $insertAt-- }
    $lines.Insert($insertAt, "$Key=$Value")
    [System.IO.File]::WriteAllLines($Path, $lines, (New-Object System.Text.UTF8Encoding($false)))
    return $true
}

# Step 1: Deploy Windows assets.
# Every assets\*.ps1 is a Windows-side script, so enumerate rather than keeping a
# hardcoded list that a newly added asset could fall out of. Report per file
# whether it was new, updated or already current: editing an asset does not touch
# the copy already deployed under %USERPROFILE%\.docker, so "updated" is the
# signal that the machine had drifted.
Write-Host "Step 1: Deploying Windows integration scripts..." -ForegroundColor Yellow
New-Item -ItemType Directory -Path $dockerDir -Force | Out-Null

$updatedAssets = 0
Get-ChildItem (Join-Path $assetsDir "*.ps1") | ForEach-Object {
    $target = Join-Path $dockerDir $_.Name
    if (-not (Test-Path $target)) {
        Copy-Item $_.FullName $target -Force
        Write-Host "  Deployed $($_.Name) (new)" -ForegroundColor Green
        $updatedAssets++
    } elseif ((Get-FileHash $_.FullName).Hash -ne (Get-FileHash $target).Hash) {
        Copy-Item $_.FullName $target -Force
        Write-Host "  Updated  $($_.Name) (deployed copy was out of date)" -ForegroundColor Green
        $updatedAssets++
    } else {
        Write-Host "  Current  $($_.Name)" -ForegroundColor Gray
    }
}

# Step 2: Configure .wslconfig — keep WSL alive, and use mirrored networking.
#
# Idle timeouts: two independent timers tear WSL down and both matter here.
# instanceIdleTimeout stops the distro ~15 s after the last session exits (taking
# systemd and dockerd with it); vmIdleTimeout then shuts down the VM ~60 s later.
#
# networkingMode=mirrored: the default NAT mode reaches the daemon through the
# wslrelay localhost-forwarding hop, which proxies ordinary request/response calls
# fine but mangles Docker's *hijacked* attach stream — so foreground `docker run`
# produces no output (exit code and `docker logs` are still correct). Attach works
# when tested from inside WSL, proving the daemon and RootlessKit port driver are
# fine and wslrelay is the culprit. Mirrored mode removes that relay. It needs
# Windows 11 22H2+ (already a prerequisite) and free TCP 2375 on the host (Step 3).
Write-Host "`nStep 2: Configuring .wslconfig (idle timeouts + mirrored networking)..." -ForegroundColor Yellow
$wslConfig = Join-Path $env:USERPROFILE ".wslconfig"
if (Test-Path $wslConfig) {
    Copy-Item $wslConfig "$wslConfig.bak" -Force
    Write-Host "  Backed up existing .wslconfig to .wslconfig.bak" -ForegroundColor Gray
}
$changedInstance = Set-IniValue -Path $wslConfig -Section "general" -Key "instanceIdleTimeout" -Value "-1"
$changedVm       = Set-IniValue -Path $wslConfig -Section "wsl2"    -Key "vmIdleTimeout"       -Value "-1"
$changedNet      = Set-IniValue -Path $wslConfig -Section "wsl2"    -Key "networkingMode"      -Value "mirrored"
$wslConfigChanged = $changedInstance -or $changedVm -or $changedNet
if ($wslConfigChanged) {
    Write-Host "  Set [general] instanceIdleTimeout=-1, [wsl2] vmIdleTimeout=-1, [wsl2] networkingMode=mirrored" -ForegroundColor Green
} else {
    Write-Host "  Already configured." -ForegroundColor Gray
}

# Step 3: Preflight the mirrored-mode port collision (read-only; needs no admin).
# Under mirrored networking the distro shares the host network namespace, so
# rootless dockerd's 0.0.0.0:2375 bind fails with EADDRINUSE if any Windows-side
# listener already holds 2375 — most often a stale `netsh interface portproxy`
# rule (*:2375 -> <wsl-nat-ip>) left over from an IP-pinning workaround. When that
# happens the daemon never starts and the client sees a connection reset. Detect
# it and hand the user the exact elevated fix; deleting a portproxy rule needs
# admin, which this script deliberately does not require.
Write-Host "`nStep 3: Preflighting TCP 2375 for mirrored-mode conflicts..." -ForegroundColor Yellow
$portproxyLines = @()
try { $portproxyLines = netsh.exe interface portproxy show all 2>$null } catch {}
$stalePortproxy = $portproxyLines | Where-Object { $_ -match '^\s*[\d\.\*]+\s+2375\b' }
$foreignListener = Get-NetTCPConnection -State Listen -LocalPort 2375 -ErrorAction SilentlyContinue |
    Where-Object {
        $pr = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
        # wslrelay/rootlesskit holding 2375 is expected; anything else (classically
        # svchost/iphlpsvc fronting a portproxy) is the collision we care about.
        $pr -and $pr.ProcessName -notmatch '(?i)wslrelay|rootlesskit'
    }
if ($stalePortproxy -or $foreignListener) {
    Write-Host "  CONFLICT: TCP 2375 is held on the Windows host." -ForegroundColor Red
    if ($stalePortproxy) {
        Write-Host "  Stale netsh portproxy rule(s):" -ForegroundColor Red
        $stalePortproxy | ForEach-Object { Write-Host "    $($_.Trim())" -ForegroundColor Red }
        Write-Host "  Remove it from an ELEVATED prompt, then re-run the shutdown/start below:" -ForegroundColor Yellow
        Write-Host "    netsh interface portproxy delete v4tov4 listenaddress=* listenport=2375" -ForegroundColor Yellow
    }
    if ($foreignListener) {
        $foreignListener | ForEach-Object {
            $pr = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
            Write-Host "  Listener: $($_.LocalAddress):2375  pid=$($_.OwningProcess) $($pr.ProcessName)" -ForegroundColor Red
        }
        Write-Host "  Free 2375 (or move the daemon off it) before starting under mirrored mode." -ForegroundColor Yellow
    }
    Write-Host "  Until 2375 is free, rootless dockerd fails to bind and the daemon will not start." -ForegroundColor Yellow
} else {
    Write-Host "  TCP 2375 is free on the host." -ForegroundColor Green
}

# Step 4: Set DOCKER_HOST immediately for this session
Write-Host "`nStep 4: Setting DOCKER_HOST for the current session..." -ForegroundColor Yellow
& (Join-Path $dockerDir "configure-docker-wsl2-env.ps1") -Distro $Distro

# Step 5: Register logon task
Write-Host "`nStep 5: Registering logon task..." -ForegroundColor Yellow
$startScript = Join-Path $dockerDir "start-docker-wsl2-engine.ps1"

if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
    Write-Host "  Task already exists. Updating..." -ForegroundColor Gray
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
}

$action    = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$startScript`" -Distro `"$Distro`""
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
    -Description "Starts the WSL2 distro hosting the rootless Docker daemon on every login" | Out-Null

Write-Host "  Logon task registered for distro '$Distro'." -ForegroundColor Green

# Step 6: Retire the logon task and script that chased the WSL2 IP address
Write-Host "`nStep 6: Removing legacy IP-discovery integration..." -ForegroundColor Yellow
$legacyFound = $false
foreach ($name in $legacyTaskNames) {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        Write-Host "  Removed legacy task '$name'." -ForegroundColor Green
        $legacyFound = $true
    }
}
foreach ($name in $legacyScriptNames) {
    $legacyScript = Join-Path $dockerDir $name
    if (Test-Path $legacyScript) {
        Remove-Item $legacyScript -Force
        Write-Host "  Removed legacy script $name." -ForegroundColor Green
        $legacyFound = $true
    }
}

# Catch generations this list does not know about. A surviving logon task that
# rewrites DOCKER_HOST is worse than a noisy warning, so surface anything
# suspicious rather than reporting a clean run.
$strays = Get-ScheduledTask -ErrorAction SilentlyContinue |
    Where-Object { $_.TaskName -match '(?i)docker' -and $_.TaskName -ne $taskName }
foreach ($stray in $strays) {
    Write-Host "  WARNING: unrecognised Docker-related task '$($stray.TaskName)' left in place." -ForegroundColor Red
    Write-Host "           If it sets DOCKER_HOST at logon it will undo this setup. Inspect with:" -ForegroundColor Red
    Write-Host "             (Get-ScheduledTask -TaskName '$($stray.TaskName)').Actions" -ForegroundColor Red
    Write-Host "           then remove it with: Unregister-ScheduledTask -TaskName '$($stray.TaskName)' -Confirm:`$false" -ForegroundColor Red
}
if (-not $legacyFound -and -not $strays) {
    Write-Host "  No legacy integration found." -ForegroundColor Gray
}

Write-Host "`n=== Windows integration complete ===" -ForegroundColor Green
Write-Host "DOCKER_HOST is set for this session and persists across logins." -ForegroundColor Gray
if ($wslConfigChanged) {
    Write-Host ""
    Write-Host "ACTION REQUIRED: run 'wsl --shutdown' to apply the .wslconfig change." -ForegroundColor Yellow
    Write-Host "This stops all running containers; start the distro again with:" -ForegroundColor Yellow
    Write-Host "  powershell -ExecutionPolicy Bypass -File `"$startScript`"" -ForegroundColor Yellow
}
Write-Host ""
Write-Host "To uninstall Docker later, run:" -ForegroundColor Gray
Write-Host "  powershell -ExecutionPolicy Bypass -File `"$(Join-Path $dockerDir 'uninstall-docker-wsl2.ps1')`"" -ForegroundColor Gray
