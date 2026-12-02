#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installs Docker CLI, Buildx, and Compose via WinGet and configures CLI plugins.

.DESCRIPTION
    This script installs Docker CLI tools from WinGet and sets up the cli-plugins
    directory with symbolic links to Buildx and Compose, so they work as Docker
    CLI plugins (docker buildx, docker compose).

.NOTES
    Run this script as Administrator (required for WinGet install and symlinks).
    Part of the docker-wsl2-setup skill.
#>

$ErrorActionPreference = "Stop"

Write-Host "=== Docker CLI Tools Setup ===" -ForegroundColor Cyan

# WinGet package IDs
$packages = @(
    "Docker.DockerCLI",
    "Docker.Buildx",
    "Docker.DockerCompose"
)

# Install packages via WinGet
Write-Host "`nInstalling Docker packages via WinGet..." -ForegroundColor Yellow
foreach ($package in $packages) {
    Write-Host "  Installing $package..." -ForegroundColor Gray
    winget install --id $package --accept-source-agreements --accept-package-agreements --silent
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) {
        # -1978335189 = already installed
        Write-Warning "Failed to install $package (exit code: $LASTEXITCODE)"
    }
}

# Refresh PATH to pick up newly installed binaries
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")

# Create cli-plugins directory
$pluginsDir = Join-Path $env:USERPROFILE ".docker\cli-plugins"
if (-not (Test-Path $pluginsDir)) {
    Write-Host "`nCreating cli-plugins directory..." -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $pluginsDir -Force | Out-Null
}

# Find and link plugins
$plugins = @{
    "docker-buildx" = "docker-buildx.exe"
    "docker-compose" = "docker-compose.exe"
}

Write-Host "`nConfiguring CLI plugins..." -ForegroundColor Yellow
foreach ($plugin in $plugins.GetEnumerator()) {
    $binaryName = $plugin.Key
    $targetName = $plugin.Value
    $targetPath = Join-Path $pluginsDir $targetName

    # Find the binary
    $sourcePath = (Get-Command $binaryName -ErrorAction SilentlyContinue).Source

    if (-not $sourcePath) {
        Write-Warning "Could not find $binaryName in PATH. Skipping."
        continue
    }

    Write-Host "  Found $binaryName at: $sourcePath" -ForegroundColor Gray

    # Remove existing file/link if present
    if (Test-Path $targetPath) {
        Remove-Item $targetPath -Force
    }

    # Create symbolic link
    try {
        New-Item -ItemType SymbolicLink -Path $targetPath -Target $sourcePath -Force | Out-Null
        Write-Host "  Created symlink: $targetPath -> $sourcePath" -ForegroundColor Green
    }
    catch {
        Write-Warning "Failed to create symlink for $binaryName. Falling back to copy."
        Copy-Item $sourcePath $targetPath -Force
        Write-Host "  Copied: $sourcePath -> $targetPath" -ForegroundColor Green
    }
}

# Verify installation
Write-Host "`n=== Verification ===" -ForegroundColor Cyan

Write-Host "`nDocker CLI:" -ForegroundColor Yellow
docker --version

Write-Host "`nDocker Buildx:" -ForegroundColor Yellow
docker buildx version

Write-Host "`nDocker Compose:" -ForegroundColor Yellow
docker compose version

Write-Host "`n=== Setup complete! ===" -ForegroundColor Green
Write-Host "You may need to restart your terminal for PATH changes to take effect." -ForegroundColor Gray
