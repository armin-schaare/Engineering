#Requires -Version 7.0
<#
.SYNOPSIS
    Report -- and optionally remove -- packages that have accumulated in a global Python
    installation instead of being installed into a project virtualenv.

.DESCRIPTION
    Packages land in a global site-packages when `pip install` runs without an active
    venv. They are invisible to disk cleaners, they shadow project dependencies in
    confusing ways, and every one of them adds to the CVE surface an endpoint scanner
    reports against that interpreter.

    Reports by default. Removal requires -Execute, because the operation is
    `pip uninstall -y` against an auto-generated list and a mistargeted run wipes a
    working environment.

    The sweep treats the symptom. The cause -- nothing blocks a bare `pip install`
    outside a venv -- is fixed by PIP_REQUIRE_VIRTUALENV, which the python-uv-doctor
    skill owns and sets (Repair-PythonUv.ps1, step 1). This script only reports it.

    SAFETY -- what this refuses to touch, and why:

      * Virtualenvs. An environment whose sys.prefix differs from sys.base_prefix is a
        project venv; its packages ARE the project. This is the failure mode of the
        naive version of this script, which targets sys.executable and therefore wipes
        whichever venv happened to be active when it ran.
      * uv tool environments (%APPDATA%\uv\tools\*). The installed packages there are
        the tools themselves -- clearing them uninstalls the tool.
      * Application-bundled interpreters (Program Files, ProgramData). Their packages
        are part of the shipped application.

    Auto-discovery therefore targets only primary managed installs. Anything else must
    be named explicitly with -Interpreter.

.PARAMETER Interpreter
    Explicit python.exe paths. Defaults to discovered primary managed installs.

.PARAMETER Keep
    Packages to preserve. The default keeps the installer toolchain and the launchers
    that other tooling depends on -- removing pipx or virtualenv orphans everything
    installed through them.

.PARAMETER Execute
    Actually uninstall. Without it, this reports and changes nothing.

.PARAMETER Json
    Machine-readable output.

.EXAMPLE
    pwsh -File Clear-GlobalPythonPackages.ps1

.EXAMPLE
    pwsh -File Clear-GlobalPythonPackages.ps1 -Execute
#>
[CmdletBinding()]
param(
    [string[]]$Interpreter,
    [string[]]$Keep = @('pip', 'uv', 'setuptools', 'wheel', 'pipx', 'virtualenv', 'packaging'),
    [switch]$Execute,
    [switch]$Json
)

$ErrorActionPreference = 'Continue'

# `pwsh -File` does no array binding, so a comma-separated value arrives as one string.
# Split -Keep, whose elements are package names and cannot contain a comma. Do NOT split
# -Interpreter: a filesystem path legitimately can, and -File cannot pass space-bearing
# paths as an array regardless -- use `pwsh -Command` with a real array for those.
if ($Keep) { $Keep = @($Keep | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
$keepSet = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@($Keep | ForEach-Object { $_.ToLowerInvariant() }),
    [StringComparer]::OrdinalIgnoreCase)

#region interpreter discovery and vetting ---------------------------------------

function Get-InterpreterFacts {
    <#
      Ask the interpreter about itself rather than inferring from its path. sys.prefix
      vs sys.base_prefix is the only reliable venv test -- a venv can live anywhere, and
      a path-shaped guess gets it wrong in both directions.
    #>
    param([Parameter(Mandatory)][string]$Exe)

    $probe = @'
import json, sys, site, sysconfig
print(json.dumps({
    "executable": sys.executable,
    "version": sys.version.split()[0],
    "is_venv": sys.prefix != sys.base_prefix,
    "base_prefix": sys.base_prefix,
    "purelib": sysconfig.get_paths().get("purelib"),
    "usersite": site.getusersitepackages() if site.ENABLE_USER_SITE else None,
}))
'@
    $out = & $Exe -c $probe 2>$null
    $failed = ($LASTEXITCODE -ne 0)
    # A Store execution-alias stub exits nonzero here. Do not let that leak into the
    # script's own exit code -- the skip is already reported.
    $global:LASTEXITCODE = 0
    if ($failed -or -not $out) { return $null }
    try { return $out | ConvertFrom-Json } catch { return $null }
}

function Test-Sweepable {
    param([Parameter(Mandatory)]$Facts)

    # Specific owners first, so the reason names the actual thing being protected. The
    # generic venv test below is the robust catch-all -- these envs are venvs too, and
    # would otherwise all be reported as "project" environments.
    $p = $Facts.executable.ToLowerInvariant()
    if ($p -match '\\windowsapps\\') { return @{ Ok = $false; Why = 'Store execution-alias stub, not an interpreter' } }
    if ($p -match '\\uv\\tools\\') { return @{ Ok = $false; Why = 'uv tool env -- its packages ARE the tool; python-uv-doctor handles uv tools' } }
    if ($p -match '\\prek\\hooks\\|\\\.cache\\pre-commit\\') { return @{ Ok = $false; Why = 'hook env -- regenerated; clear it with the HookEnvs target instead' } }
    if ($p -match '\\program files( \(x86\))?\\|\\programdata\\') { return @{ Ok = $false; Why = 'app-bundled interpreter -- its packages are part of the application' } }
    if ($Facts.is_venv) { return @{ Ok = $false; Why = 'virtualenv -- its packages are the project' } }
    return @{ Ok = $true; Why = '' }
}

if (-not $Interpreter) {
    $Interpreter = @(
        Get-ChildItem "$env:LOCALAPPDATA\Programs\Python" -Filter 'python.exe' -Recurse -Depth 2 -File -Force -ErrorAction SilentlyContinue
        Get-ChildItem 'C:\Program Files' -Filter 'python.exe' -Depth 1 -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Directory.Name -match '^Python\d+$' }
    ) | Select-Object -ExpandProperty FullName -Unique
    if (-not $Interpreter) { Write-Warning 'No primary managed Python install found.'; }
}

#endregion

#region inspection --------------------------------------------------------------

function Get-SitePackagesSize {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return [int64]0 }
    $sink = Join-Path $env:TEMP ('__pkg_probe_{0}' -f [guid]::NewGuid().ToString('N'))
    $out = & robocopy.exe $Path $sink /L /S /BYTES /NFL /NDL /NP /NJH /R:0 /W:0 2>$null
    $global:LASTEXITCODE = 0
    $line = $out | Where-Object { $_ -match '^\s*\S*Byte\S*\s*:' } | Select-Object -Last 1
    if ($line -and $line -match ':\s*(\d+)') { return [int64]$Matches[1] }
    return [int64]0
}

$results = foreach ($exe in $Interpreter) {
    if (-not (Test-Path -LiteralPath $exe)) { continue }

    $facts = Get-InterpreterFacts $exe
    if (-not $facts) {
        Write-Warning "Could not query $exe -- skipped."
        continue
    }
    $vet = Test-Sweepable $facts

    # `pip list` rather than `pip freeze`: freeze omits pip/setuptools/wheel by default
    # and emits non-`==` lines for editable and direct-URL installs, which a naive
    # `"==" in line` filter then silently drops. The JSON listing has neither problem.
    $pkgs = @()
    $raw = & $exe -m pip list --format=json 2>$null
    if ($LASTEXITCODE -eq 0 -and $raw) {
        try { $pkgs = @($raw | ConvertFrom-Json) } catch { $pkgs = @() }
    }
    $removable = @($pkgs | Where-Object { -not $keepSet.Contains($_.name) })

    [pscustomobject]@{
        Executable = $facts.executable
        Version    = $facts.version
        Sweepable  = $vet.Ok
        Skipped    = $vet.Why
        SiteMB     = [math]::Round((Get-SitePackagesSize $facts.purelib) / 1MB, 1)
        Total      = $pkgs.Count
        Removable  = @($removable | Select-Object -ExpandProperty name)
        Purelib    = $facts.purelib
    }
}

#endregion

#region removal -----------------------------------------------------------------

if ($Execute) {
    foreach ($r in ($results | Where-Object Sweepable)) {
        if (-not $r.Removable) {
            Write-Host "  $($r.Executable): already clean" -ForegroundColor DarkGray
            continue
        }
        $before = Get-SitePackagesSize $r.Purelib
        Write-Host "  Uninstalling $($r.Removable.Count) package(s) from $($r.Executable)" -ForegroundColor Yellow
        & $r.Executable -m pip uninstall -y @($r.Removable)
        if ($LASTEXITCODE -ne 0) { Write-Warning "pip uninstall exited with $LASTEXITCODE" }
        $after = Get-SitePackagesSize $r.Purelib
        Write-Host ("     freed {0:N1} MB" -f (($before - $after) / 1MB)) -ForegroundColor Green
    }
}

#endregion

#region report ------------------------------------------------------------------

if ($Json) {
    [pscustomobject]@{
        ScannedAt   = (Get-Date).ToString('o')
        Interpreters = $results
        GuardSet    = [bool]([Environment]::GetEnvironmentVariable('PIP_REQUIRE_VIRTUALENV', 'User'))
    } | ConvertTo-Json -Depth 6
    return
}

Write-Host ''
Write-Host '  GLOBAL PYTHON PACKAGES' -ForegroundColor Cyan
Write-Host ('  ' + ('-' * 78)) -ForegroundColor DarkGray
Write-Host ''

foreach ($r in $results) {
    Write-Host ("  {0}  (Python {1})" -f $r.Executable, $r.Version) -ForegroundColor Yellow
    if (-not $r.Sweepable) {
        Write-Host ("     SKIPPED -- {0}" -f $r.Skipped) -ForegroundColor Red
        Write-Host ''
        continue
    }
    Write-Host ("     site-packages {0} MB, {1} package(s) installed, {2} removable" -f `
            $r.SiteMB, $r.Total, $r.Removable.Count) -ForegroundColor DarkGray
    if ($r.Removable) {
        Write-Host ('     ' + ($r.Removable -join ', ')) -ForegroundColor DarkGray
    } else {
        Write-Host '     clean -- nothing but the keep-list' -ForegroundColor Green
    }
    Write-Host ''
}

$guard = [Environment]::GetEnvironmentVariable('PIP_REQUIRE_VIRTUALENV', 'User')
if ($guard) {
    Write-Host '  PIP_REQUIRE_VIRTUALENV is set -- global installs are blocked by default.' -ForegroundColor Green
} else {
    Write-Host '  PIP_REQUIRE_VIRTUALENV is NOT set. Re-accumulation is only a matter of time;' -ForegroundColor Yellow
    Write-Host '  python-uv-doctor (Repair-PythonUv.ps1 -Apply) sets it -- the cause, not the symptom.' -ForegroundColor Yellow
}

if (-not $Execute) {
    Write-Host ''
    Write-Host '  Report only. Add -Execute to uninstall.' -ForegroundColor Cyan
}
Write-Host ''

#endregion
