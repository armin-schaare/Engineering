<#
.SYNOPSIS
    Reports whether the deployed Docker WSL2 helper scripts match the skill's assets.

.DESCRIPTION
    Editing a file under the skill's assets\ folder does not touch the copy already
    deployed to %USERPROFILE%\.docker (or to ~/.docker inside the distro) — only a
    run of install-docker-wsl2-windows-integration.ps1 re-copies them. A machine can
    therefore sit on an outdated helper indefinitely, with nothing to indicate it.
    This script makes that answerable in one command.

    Compares, by content hash:
      - every assets\*.ps1 against %USERPROFILE%\.docker\<name>
      - assets\uninstall-docker-wsl2-engine.sh against ~/.docker/<name> in the distro

    Exit code is 0 when everything matches and 1 when anything is missing or stale,
    so it can gate a script or a CI check.

.PARAMETER Fix
    Re-copy any missing or outdated script instead of only reporting it.

.PARAMETER Distro
    Name of the WSL2 distribution hosting the Docker engine.
    Defaults to the current WSL default distro. Pass -SkipWsl to ignore the distro.

.PARAMETER SkipWsl
    Skip the WSL-side check (useful when the distro is stopped).

.NOTES
    No administrator privileges required.
    Part of the docker-wsl2-setup skill.
#>

param(
    [switch]$Fix,
    [string]$Distro = "",
    [switch]$SkipWsl
)

$ErrorActionPreference = "Stop"

$dockerDir = Join-Path $env:USERPROFILE ".docker"
$assetsDir = Join-Path $PSScriptRoot "..\assets"
$engineAsset = "uninstall-docker-wsl2-engine.sh"

$stale   = 0
$checked = 0

Write-Host "Comparing deployed scripts against the skill's assets..." -ForegroundColor Yellow
Write-Host "  assets:   $((Resolve-Path $assetsDir).Path)" -ForegroundColor Gray
Write-Host "  deployed: $dockerDir" -ForegroundColor Gray
Write-Host ""

# Windows side: every assets\*.ps1 belongs in %USERPROFILE%\.docker.
foreach ($asset in Get-ChildItem (Join-Path $assetsDir "*.ps1")) {
    $checked++
    $target = Join-Path $dockerDir $asset.Name
    if (-not (Test-Path $target)) {
        Write-Host "  MISSING  $($asset.Name)" -ForegroundColor Red
        $stale++
        if ($Fix) {
            Copy-Item $asset.FullName $target -Force
            Write-Host "           -> deployed" -ForegroundColor Green
        }
    } elseif ((Get-FileHash $asset.FullName).Hash -ne (Get-FileHash $target).Hash) {
        Write-Host "  STALE    $($asset.Name)" -ForegroundColor Red
        $stale++
        if ($Fix) {
            Copy-Item $asset.FullName $target -Force
            Write-Host "           -> updated" -ForegroundColor Green
        }
    } else {
        Write-Host "  OK       $($asset.Name)" -ForegroundColor Green
    }
}

# WSL side: the engine uninstaller lives in the distro, so compare hashes across
# the boundary rather than copying the file out.
$enginePath = Join-Path $assetsDir $engineAsset
if (-not $SkipWsl -and (Test-Path $enginePath)) {
    if (-not $Distro) {
        # wsl.exe writes UTF-16LE, which PowerShell reads as one character per byte:
        # every other character is a NUL that Trim() keeps, so "Ubuntu" arrives as
        # "U`0b`0u`0n`0t`0u" and no distro of that name exists. Strip the NULs.
        $Distro = (wsl.exe -l -q 2>$null | ForEach-Object { ($_ -replace "`0", "").Trim() } | Where-Object { $_ } | Select-Object -First 1)
    }
    if ($Distro) {
        $checked++
        # Hash the asset the same way the distro will, so the two are comparable.
        # WSL mounts drives lowercase (/mnt/w), so the drive letter must be lowered —
        # "/mnt/W/..." simply does not exist and would silently yield an empty hash.
        $wslAssetPath = [regex]::Replace(
            ($enginePath -replace '\\', '/'),
            '^([A-Za-z]):',
            { "/mnt/" + $args[0].Groups[1].Value.ToLower() })
        $localHash = (wsl.exe -d $Distro -- bash -lc "md5sum < '$wslAssetPath' 2>/dev/null | cut -d' ' -f1") 2>$null
        $remoteHash = (wsl.exe -d $Distro -- bash -lc "md5sum < ~/.docker/$engineAsset 2>/dev/null | cut -d' ' -f1") 2>$null
        $localHash  = ("$localHash").Trim()
        $remoteHash = ("$remoteHash").Trim()

        if (-not $remoteHash) {
            Write-Host "  MISSING  $engineAsset (in $Distro)" -ForegroundColor Red
            $stale++
            if ($Fix) { Write-Host "           -> re-run scripts\install-docker-wsl2-engine.sh in the distro to redeploy" -ForegroundColor Yellow }
        } elseif ($localHash -and $localHash -ne $remoteHash) {
            Write-Host "  STALE    $engineAsset (in $Distro)" -ForegroundColor Red
            $stale++
            if ($Fix) { Write-Host "           -> re-run scripts\install-docker-wsl2-engine.sh in the distro to redeploy" -ForegroundColor Yellow }
        } elseif (-not $localHash) {
            Write-Host "  SKIPPED  $engineAsset (could not read the asset from $Distro)" -ForegroundColor Yellow
        } else {
            Write-Host "  OK       $engineAsset (in $Distro)" -ForegroundColor Green
        }
    } else {
        Write-Host "  SKIPPED  $engineAsset (no WSL distro found)" -ForegroundColor Yellow
    }
}

Write-Host ""
if ($stale -eq 0) {
    Write-Host "All $checked deployed script(s) are up to date." -ForegroundColor Green
    exit 0
}

if ($Fix) {
    Write-Host "$stale of $checked script(s) were out of date and have been refreshed." -ForegroundColor Green
    Write-Host "Anything reported for the distro needs the engine script re-run inside WSL." -ForegroundColor Gray
    exit 0
}

Write-Host "$stale of $checked deployed script(s) are missing or out of date." -ForegroundColor Red
Write-Host "Refresh them with:" -ForegroundColor Yellow
Write-Host "  powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Fix" -ForegroundColor Yellow
exit 1
