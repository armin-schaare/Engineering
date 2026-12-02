<#
.SYNOPSIS
    Fully uninstalls the Docker WSL2 setup from both WSL2 and Windows.

.DESCRIPTION
    1. Runs the WSL2-side uninstall script (~/.docker/uninstall-docker-wsl2-engine.sh)
       inside the target distro - stops dockerd, removes binaries, plugins, shell config.
    2. Removes Windows environment variables (DOCKER_HOST, COMPOSE_CONVERT_WINDOWS_PATHS,
       TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE).
    3. Removes the Docker logon task from Task Scheduler (current and legacy names).
    4. Reverts the settings this setup added to %USERPROFILE%\.wslconfig
       (idle timeouts and networkingMode=mirrored).
    5. Uninstalls Docker CLI, Buildx, and Compose via WinGet and removes cli-plugins.
    6. Removes deployed scripts from %USERPROFILE%\.docker\.

.PARAMETER Distro
    Name of the WSL2 distribution to uninstall Docker from.
    Defaults to the current WSL default distro.

.NOTES
    No administrator privileges required.
    Deployed to %USERPROFILE%\.docker\ by install-docker-wsl2-windows-integration.ps1.
#>

param(
    [string]$Distro = ""
)

$ErrorActionPreference = "Stop"

# Resolve target distro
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

Write-Host "=== Docker Uninstall ===" -ForegroundColor Cyan
Write-Host "Target WSL2 distro: $Distro" -ForegroundColor Gray
Write-Host ""

# Step 1: WSL2-side teardown
Write-Host "Step 1: Running WSL2-side uninstall..." -ForegroundColor Yellow
wsl -d $Distro -- bash -c "~/.docker/uninstall-docker-wsl2-engine.sh"

# Step 2: Windows environment variables
Write-Host "`nStep 2: Removing Windows environment variables..." -ForegroundColor Yellow
foreach ($var in @("DOCKER_HOST", "COMPOSE_CONVERT_WINDOWS_PATHS", "TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE", "DOCKER_TLS", "DOCKER_TLS_VERIFY", "DOCKER_CERT_PATH")) {
    [System.Environment]::SetEnvironmentVariable($var, $null, [System.EnvironmentVariableTarget]::User)
}
Write-Host "Environment variables removed." -ForegroundColor Green

# Step 3: Task Scheduler logon task (current name, plus the legacy IP-discovery one)
Write-Host "`nStep 3: Removing logon task..." -ForegroundColor Yellow
$removedTask = $false
foreach ($name in @("Start Docker WSL2 Engine", "Update Docker WSL2 Environment")) {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        Write-Host "  Removed task '$name'." -ForegroundColor Green
        $removedTask = $true
    }
}
if (-not $removedTask) { Write-Host "  No logon task found, skipping." -ForegroundColor Gray }

# Step 4: Revert the .wslconfig settings added for Docker.
# Only the keys this setup writes are removed; any other WSL configuration in the
# file is left untouched, and a section is dropped only once it holds nothing else.
Write-Host "`nStep 4: Reverting .wslconfig settings..." -ForegroundColor Yellow
$wslConfig = Join-Path $env:USERPROFILE ".wslconfig"
if (Test-Path $wslConfig) {
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ((Get-Content $wslConfig -Raw) -split "`r?`n")) { $lines.Add($line) }

    $removed = $false
    $targets = @(
        @{ Section = "general"; Key = "instanceIdleTimeout"; Value = "-1" },
        @{ Section = "wsl2";    Key = "vmIdleTimeout";       Value = "-1" },
        @{ Section = "wsl2";    Key = "networkingMode";      Value = "mirrored" }
    )

    # Collect first, delete afterwards in reverse: section membership is only known by
    # scanning forward from the header, while deleting by index requires going backwards.
    # Only the exact value this setup writes is matched, so a value the user changed
    # by hand is left alone.
    $toRemove = [System.Collections.Generic.List[int]]::new()
    $section = ""
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[(.+?)\]\s*$') {
            $section = $Matches[1].Trim()
            continue
        }
        foreach ($target in $targets) {
            if ($section -ieq $target.Section -and $lines[$i] -match "^\s*$([regex]::Escape($target.Key))\s*=\s*$([regex]::Escape($target.Value))\s*$") {
                $toRemove.Add($i)
            }
        }
    }
    for ($i = $toRemove.Count - 1; $i -ge 0; $i--) {
        $lines.RemoveAt($toRemove[$i])
        $removed = $true
    }

    # Drop sections left with no settings, and collapse the blank line they leave behind.
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($lines[$i] -notmatch '^\s*\[(.+?)\]\s*$') { continue }
        $hasContent = $false
        for ($j = $i + 1; $j -lt $lines.Count; $j++) {
            if ($lines[$j] -match '^\s*\[(.+?)\]\s*$') { break }
            if ($lines[$j].Trim() -ne "" -and $lines[$j] -notmatch '^\s*[#;]') { $hasContent = $true; break }
        }
        if (-not $hasContent) {
            $lines.RemoveAt($i)
            while ($i -lt $lines.Count -and $lines[$i].Trim() -eq "") { $lines.RemoveAt($i) }
            $removed = $true
        }
    }

    if ($removed) {
        Copy-Item $wslConfig "$wslConfig.bak" -Force
        [System.IO.File]::WriteAllLines($wslConfig, $lines, (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "  Removed idle-timeout and networking settings (backup at .wslconfig.bak)." -ForegroundColor Green
        Write-Host "  Takes effect after the next 'wsl --shutdown'." -ForegroundColor Gray
    } else {
        Write-Host "  Nothing to revert." -ForegroundColor Gray
    }
} else {
    Write-Host "  No .wslconfig found, skipping." -ForegroundColor Gray
}

# Step 5: Uninstall Windows Docker CLI packages via WinGet and remove cli-plugins
Write-Host "`nStep 5: Uninstalling Docker CLI packages via WinGet..." -ForegroundColor Yellow
foreach ($package in @("Docker.DockerCLI", "Docker.Buildx", "Docker.DockerCompose")) {
    Write-Host "  Uninstalling $package..." -ForegroundColor Gray
    winget uninstall --id $package --silent 2>$null
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335212) {
        # -1978335212 = not installed
        Write-Warning "Could not uninstall $package (exit code: $LASTEXITCODE)"
    }
}
$pluginsDir = Join-Path $env:USERPROFILE ".docker\cli-plugins"
if (Test-Path $pluginsDir) {
    Remove-Item $pluginsDir -Recurse -Force
    Write-Host "Removed cli-plugins directory." -ForegroundColor Green
}

# Step 6: Deployed scripts in %USERPROFILE%\.docker\
Write-Host "`nStep 6: Removing deployed scripts..." -ForegroundColor Yellow
$dockerDir = Join-Path $env:USERPROFILE ".docker"
@(
    "configure-docker-wsl2-env.ps1",
    "start-docker-wsl2-engine.ps1",
    "update-docker-wsl2-env.ps1",
    "uninstall-docker-wsl2.ps1",
    "uninstall-docker-wsl2-engine.sh"
) | ForEach-Object {
    $path = Join-Path $dockerDir $_
    if (Test-Path $path) {
        Remove-Item $path -Force
        Write-Host "  Removed $path" -ForegroundColor Gray
    }
}

Write-Host "`n=== Uninstall complete ===" -ForegroundColor Green
Write-Host "You may need to open a new terminal for the environment changes to take effect." -ForegroundColor Gray
