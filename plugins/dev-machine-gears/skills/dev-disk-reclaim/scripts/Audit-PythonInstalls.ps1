#Requires -Version 7.0
<#
.SYNOPSIS
    Classify every Python interpreter on this machine by its owner, and give each one a
    disposition that does not break the application shipping it.

.DESCRIPTION
    Endpoint scanners (FortiClient, Defender for Endpoint, Qualys) report every python.exe
    on disk with its Win32 FileVersion and the CVEs for that CPython patch level. On a box
    using uv and pre-commit hooks that is easily several hundred "installations", almost
    none of which is an installation in any meaningful sense.

    The list is not actionable as written, and the intuitive fix -- delete the flagged
    python.exe -- breaks applications weeks later, when they first reach a feature that
    needs the interpreter they shipped with.

    The decisive question is never where an interpreter lives but WHO REGENERATES IT.
    This script answers that, and cross-references each version-manager runtime against
    the virtualenvs that depend on it (via the `home =` line in every pyvenv.cfg) so you
    can see what would break before removing anything.

    Purely read-only. Acting on uv's interpreters -- managed runtimes, uv cache and
    builds-v0 entries -- belongs to the python-uv-doctor skill (Repair-PythonUv.ps1); this
    script classifies them and points there.

.PARAMETER Path
    Classify one specific interpreter path -- paste the path straight out of a scanner
    finding to get its disposition without running the full sweep.

.PARAMETER ProjectRoot
    Source roots to scan for .venv backlinks. Defaults to additionalDirectories from
    ~/.claude/settings.json, then to the user profile.

.PARAMETER IncludeCaches
    Also enumerate every interpreter inside uv's archive/build caches individually.
    Slow (minutes) and rarely useful -- by default these are counted, not listed.

.PARAMETER Json
    Emit findings as JSON instead of a formatted report.

.EXAMPLE
    pwsh -File Audit-PythonInstalls.ps1

.EXAMPLE
    pwsh -File Audit-PythonInstalls.ps1 -Path 'C:\Program Files\PostgreSQL\18\pgAdmin 4\python\python.exe'
#>
[CmdletBinding()]
param(
    [string]$Path,
    [string[]]$ProjectRoot,
    [switch]$IncludeCaches,
    [switch]$Json
)

$ErrorActionPreference = 'Continue'

# `pwsh -File` does no array binding -- a comma-separated value arrives as one string.
if ($ProjectRoot) { $ProjectRoot = @($ProjectRoot | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }

function Get-ClaudeSourceRoot {
    <#
      Claude Code stores these under `permissions`, not at the top level. Reading the top
      level yields $null and silently falls back to the user profile -- which misses every
      repo on another drive, so venv backlinks come back as zero and a live runtime looks
      like an orphan. Check both, and say so when falling back.
    #>
    $settings = Join-Path $env:USERPROFILE '.claude\settings.json'
    if (Test-Path $settings) {
        try {
            $json = Get-Content $settings -Raw | ConvertFrom-Json
            $dirs = @($json.permissions.additionalDirectories) + @($json.additionalDirectories) |
                Where-Object { $_ -and (Test-Path -LiteralPath $_ -ErrorAction SilentlyContinue) }
            if ($dirs) { return @($dirs | Select-Object -Unique) }
        } catch { Write-Verbose "Could not read settings.json: $_" }
    }
    Write-Warning 'No source roots configured -- falling back to the user profile. Repos on other drives will be missed; pass -ProjectRoot explicitly.'
    return @($env:USERPROFILE)
}

#region classification ----------------------------------------------------------

function Get-PythonClass {
    <#
      Ordered most-specific first. Returns the class, the disposition, and the action.
      Location is deliberately NOT the discriminator: the most disposable interpreters on
      a dev box live in AppData, and so do the most load-bearing.
    #>
    param([Parameter(Mandatory)][string]$FullPath)

    $p = $FullPath.ToLowerInvariant()

    switch -Regex ($p) {
        '\\windowsapps\\' {
            return @{ Class = 'ExecutionAliasStub'; Rank = 5
                Disposition = 'Not an interpreter'
                Action      = 'Zero-byte reparse point to the Store installer. Turn off under Settings > Apps > App execution aliases.' }
        }
        '\\uv\\cache\\builds-v0\\' {
            return @{ Class = 'RegenerableToolEnv'; Rank = 3
                Disposition = 'Hand to python-uv-doctor'
                Action      = 'Leaked uv build environment from an interrupted operation. `uv cache prune` does NOT remove it; python-uv-doctor deletes those older than 1 h with no process running from them.' }
        }
        '\\uv\\cache\\' {
            return @{ Class = 'RegenerableToolEnv'; Rank = 3
                Disposition = 'Hand to python-uv-doctor'
                Action      = 'uv package cache entry. python-uv-doctor prunes the cache when entries are unreferenced.' }
        }
        '\\prek\\hooks\\' {
            return @{ Class = 'RegenerableToolEnv'; Rank = 3
                Disposition = 'Delete freely'
                Action      = 'prek hook env. PATCH THE RUNTIME FIRST (python-uv-doctor), then: prek cache clean' }
        }
        '\\\.cache\\pre-commit\\' {
            return @{ Class = 'RegenerableToolEnv'; Rank = 3
                Disposition = 'Delete freely'
                Action      = 'pre-commit hook env. PATCH THE RUNTIME FIRST, then: pre-commit clean && pre-commit gc' }
        }
        '\\uv\\tools\\' {
            return @{ Class = 'RegenerableToolEnv'; Rank = 3
                Disposition = 'Reinstallable'
                Action      = 'uv-installed tool env. Moving it onto a patched runtime is python-uv-doctor''s: it names the command (plain `uv tool upgrade --all` leaves the interpreter pinned).' }
        }
        '\\(uv\\python|\.pyenv\\pyenv-win\\versions|hatch\\env)\\' {
            return @{ Class = 'RuntimeManagerOwned'; Rank = 2
                Disposition = 'NEVER delete by hand'
                Action      = 'Version-manager runtime. uv-managed: python-uv-doctor upgrades the minors in use and uninstalls what nothing uses. pyenv/Hatch: patch through that manager.' }
        }
        '\\\.venv\\|\\venv\\|\\\.tox\\|\\\.nox\\' {
            return @{ Class = 'ProjectVirtualEnv'; Rank = 3
                Disposition = 'Delete freely'
                Action      = 'Project virtualenv. Restored by: uv sync (delete these BEFORE python-uv-doctor prunes the uv cache -- they hardlink into it)' }
        }
        '\\(programs\\python\\python\d+|program files\\python\d+)\\' {
            return @{ Class = 'PrimaryManagedInstall'; Rank = 1
                Disposition = 'Keep and upgrade'
                Action      = 'Primary install. Patch with: winget upgrade Python.Python.3.xx' }
        }
        '\\program files( \(x86\))?\\|\\programdata\\' {
            return @{ Class = 'AppBundledInterpreter'; Rank = 4
                Disposition = 'NEVER delete the file'
                Action      = 'Private interpreter of an installed app. Upgrade the host app, or uninstall the optional component through the vendor uninstaller.' }
        }
        default {
            return @{ Class = 'Unclassified'; Rank = 6
                Disposition = 'Investigate'
                Action      = 'Identify the owning application before touching it.' }
        }
    }
}

function Get-OwningApp {
    # Walk up from an app-bundled interpreter to the plausible product root, so the
    # report names the app to upgrade rather than the folder to delete.
    param([string]$FullPath)
    $parts = $FullPath -split '\\'
    $idx = [array]::IndexOf($parts, ($parts | Where-Object { $_ -match '^Program Files' } | Select-Object -First 1))
    if ($idx -ge 0 -and $parts.Count -gt ($idx + 1)) {
        return ($parts[($idx + 1)..([math]::Min($idx + 2, $parts.Count - 2))] -join ' / ')
    }
    return Split-Path (Split-Path $FullPath -Parent) -Leaf
}

function New-PythonFinding {
    param([System.IO.FileInfo]$File)
    $c = Get-PythonClass $File.FullName
    [pscustomobject]@{
        Version     = $File.VersionInfo.ProductVersion
        FileVersion = $File.VersionInfo.FileVersion
        Class       = $c.Class
        Rank        = $c.Rank
        Disposition = $c.Disposition
        Action      = $c.Action
        Owner       = if ($c.Class -eq 'AppBundledInterpreter') { Get-OwningApp $File.FullName } else { '' }
        Path        = $File.FullName
    }
}

#endregion

#region single-path mode --------------------------------------------------------

if ($Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Warning "Not found: $Path  (already removed, or the scanner report is stale)"
        $c = Get-PythonClass $Path
        [pscustomobject]@{ Path = $Path; Class = $c.Class; Disposition = $c.Disposition; Action = $c.Action } |
            Format-List | Out-String | Write-Host
        return
    }
    New-PythonFinding (Get-Item -LiteralPath $Path) | Format-List | Out-String -Width 160 | Write-Host
    return
}

#endregion

#region enumeration -------------------------------------------------------------

$found = [System.Collections.Generic.List[object]]::new()

function Add-Probe {
    param([string]$Root, [int]$Depth = 4)
    if (-not (Test-Path -LiteralPath $Root)) { return }
    Get-ChildItem -LiteralPath $Root -Filter 'python.exe' -Recurse -Depth $Depth -File -Force -ErrorAction SilentlyContinue |
        ForEach-Object { $found.Add((New-PythonFinding $_)) }
}

Write-Verbose 'Probing managed installs and runtimes...'
Add-Probe "$env:LOCALAPPDATA\Programs\Python" 2
Add-Probe "$env:APPDATA\uv\python" 2
Add-Probe "$env:USERPROFILE\.pyenv" 4
Add-Probe "$env:APPDATA\uv\tools" 3

Write-Verbose 'Probing hook environments...'
Add-Probe "$env:LOCALAPPDATA\prek\hooks" 3
Add-Probe "$env:USERPROFILE\.cache\pre-commit" 4

Write-Verbose 'Probing app-bundled interpreters (this is the slow one)...'
Add-Probe 'C:\Program Files' 6
Add-Probe 'C:\Program Files (x86)' 6

Write-Verbose 'Probing execution-alias stubs...'
Add-Probe "$env:LOCALAPPDATA\Microsoft\WindowsApps" 1

# uv caches hold hundreds of interpreters and dominate a scanner's count. Counting the
# containing directories is instant; enumerating each exe takes minutes and changes no
# decision, since the disposition is identical for all of them.
$cacheCounts = @{}
foreach ($c in @{ 'uv archive cache' = "$env:LOCALAPPDATA\uv\cache\archive-v0"
                  'uv build cache'   = "$env:LOCALAPPDATA\uv\cache\builds-v0" }.GetEnumerator()) {
    if (Test-Path -LiteralPath $c.Value) {
        $cacheCounts[$c.Key] = (Get-ChildItem -LiteralPath $c.Value -Directory -Force -ErrorAction SilentlyContinue).Count
        if ($IncludeCaches) { Add-Probe $c.Value 3 }
    }
}

#endregion

#region venv backlinks ----------------------------------------------------------

if (-not $ProjectRoot) { $ProjectRoot = Get-ClaudeSourceRoot }

function Resolve-RealPath {
    <#
      uv publishes an unversioned alias directory (cpython-3.13-...) as a JUNCTION to the
      fully-versioned one (cpython-3.13.13-...), and venvs record whichever path uv handed
      them. Comparing the raw strings therefore reports a live runtime as having zero
      dependents -- which would advise uninstalling an interpreter that a dozen venvs are
      pointing at. Canonicalize both sides before matching.
    #>
    param([string]$P)
    if (-not $P) { return $P }
    try {
        $item = Get-Item -LiteralPath $P -Force -ErrorAction Stop
        $target = $item.ResolveLinkTarget($true)
        if ($target) { return $target.FullName.TrimEnd('\') }
        return $item.FullName.TrimEnd('\')
    } catch { return $P.TrimEnd('\') }
}

# Coverage decides how much a zero backlink count is worth, so widen it deliberately:
#
#   * Depth 8, not 4. A venv nested in an example or sub-package sits deeper than four
#     levels -- measured here, depth 4 found 8 of the 9 venvs actually present.
#   * The user profile, always. Tooling parks venvs outside any configured source root
#     (~/.claude/... is one), and a venv missed is a runtime wrongly called an orphan.
#
# Getting the right answer from an incomplete scan is luck, not evidence.
$scanRoots = @($ProjectRoot) + @($env:USERPROFILE) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique

Write-Verbose 'Scanning pyvenv.cfg backlinks...'
$backlinks = @{}
$venvCount = 0
$cfgFiles = @(foreach ($root in $scanRoots) {
        Get-ChildItem -LiteralPath $root -Filter 'pyvenv.cfg' -Recurse -Depth 8 -File -Force -ErrorAction SilentlyContinue
    }) | Sort-Object FullName -Unique   # roots can overlap; a double count would inflate backlinks

# Cache and hook environments are NOT dependents. uv's own builds-v0/archive-v0 entries
# each contain a pyvenv.cfg, so once the scan reaches into the profile they swamp the
# count -- measured here at 1052 "venvs", of which a runtime installed minutes earlier
# appeared to have 752 dependents. A cache entry pointing at a runtime is not a reason to
# keep it; it disappears with the cache.
$cfgFiles = @($cfgFiles | Where-Object {
        $_.FullName -notmatch '\\uv\\cache\\|\\prek\\hooks\\|\\\.cache\\pre-commit\\|\\\.tox\\|\\\.nox\\'
    })

$venvCount = $cfgFiles.Count
foreach ($cfg in $cfgFiles) {
    $m = Select-String -LiteralPath $cfg.FullName -Pattern '^home\s*=\s*(.+?)\s*$' | Select-Object -First 1
    if (-not $m) { continue }
    # NB: not $home -- that is a read-only automatic variable, and assigning to it
    # silently drops every backlink.
    $venvHome = Resolve-RealPath $m.Matches.Groups[1].Value
    if (-not $backlinks.ContainsKey($venvHome)) {
        $backlinks[$venvHome] = [System.Collections.Generic.List[string]]::new()
    }
    $backlinks[$venvHome].Add($cfg.FullName)
}

# Map alias junctions back to the runtime they point at, so the report can say how a
# runtime is being reached.
$aliases = @{}
$uvPythonRoot = "$env:APPDATA\uv\python"
if (Test-Path $uvPythonRoot) {
    Get-ChildItem -LiteralPath $uvPythonRoot -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.LinkType } | ForEach-Object {
            $real = Resolve-RealPath $_.FullName
            if (-not $aliases.ContainsKey($real)) { $aliases[$real] = [System.Collections.Generic.List[string]]::new() }
            $aliases[$real].Add($_.Name)
        }
}

# Backlinks per version-manager runtime, for triage: a runtime with backlinks is
# load-bearing, and removing it leaves every dependent venv with a dangling `home` and a
# .venv that will not start. Whether one WITHOUT backlinks can go is python-uv-doctor's
# call -- it also counts uv tool environments, running processes and the baseline minor,
# none of which this view sees.
$runtimes = @($found | Where-Object Class -eq 'RuntimeManagerOwned' | ForEach-Object {
        $dir = Resolve-RealPath (Split-Path $_.Path -Parent)
        $links = $(if ($backlinks.ContainsKey($dir)) { $backlinks[$dir].Count } else { 0 })
        [pscustomobject]@{
            Runtime   = Split-Path $dir -Leaf
            Version   = $_.Version
            Backlinks = $links
            ReachedAs = if ($aliases.ContainsKey($dir)) { $aliases[$dir] -join ', ' } else { '(direct)' }
            Verdict   = if ($links -gt 0) { "IN USE by $links venv(s) -- never delete" }
                        else { 'no venv backlinks -- python-uv-doctor decides' }
            Path      = $dir
        }
    }) | Sort-Object Path -Unique

#endregion

#region report ------------------------------------------------------------------

if ($Json) {
    [pscustomobject]@{
        ScannedAt    = (Get-Date).ToString('o')
        Interpreters = $found
        Runtimes     = $runtimes
        CacheCounts  = $cacheCounts
    } | ConvertTo-Json -Depth 6
    return
}

Write-Host ''
Write-Host '  SATELLITE PYTHON AUDIT' -ForegroundColor Cyan
Write-Host ('  ' + ('-' * 78)) -ForegroundColor DarkGray
Write-Host ''

# Grouped by Class AND Action: one class can hold several owners (prek hooks,
# pre-commit envs and uv tools are all regenerable but are cleared by different
# commands), and showing the first item's action for all of them misdirects.
foreach ($grp in ($found | Group-Object Class, Action | Sort-Object { ($_.Group | Select-Object -First 1).Rank })) {
    $first = $grp.Group | Select-Object -First 1
    $d = $first.Disposition
    $a = $first.Action
    Write-Host ("  {0}  ({1})" -f $first.Class, $grp.Count) -ForegroundColor Yellow
    Write-Host ("     -> {0}" -f $d) -ForegroundColor $(if ($d -match 'NEVER|UPGRADE') { 'Red' } else { 'Green' })
    Write-Host ("     {0}" -f $a) -ForegroundColor DarkGray
    $grp.Group | Sort-Object Path |
        Select-Object @{N = 'Ver'; E = { $_.Version } }, @{N = 'App'; E = { $_.Owner } }, Path |
        Format-Table -AutoSize | Out-String -Width 190 | Write-Host
}

if ($cacheCounts.Count) {
    Write-Host '  Counted, not listed (identical disposition for every entry):' -ForegroundColor Yellow
    $cacheCounts.GetEnumerator() | ForEach-Object {
        Write-Host ("     {0,-20} ~{1} entries   -> python-uv-doctor" -f $_.Key, $_.Value) -ForegroundColor DarkGray
    }
    Write-Host '     These dominate an endpoint scanner''s interpreter count.' -ForegroundColor DarkGray
    Write-Host ''
}

if ($runtimes) {
    Write-Host '  VERSION-MANAGER RUNTIMES -- venv backlinks; python-uv-doctor decides removal' -ForegroundColor Cyan
    $runtimes | Sort-Object Backlinks | Format-Table Runtime, Version, Backlinks, ReachedAs, Verdict -AutoSize |
        Out-String -Width 190 | Write-Host
}

Write-Host '  ORDER MATTERS -- patch the sources, UN-PIN the old runtimes, then collect:' -ForegroundColor Cyan
Write-Host '    1. winget upgrade Python.Python.3.xx   # primary install'                -ForegroundColor Green
Write-Host '    2. python-uv-doctor                    # uv runtimes, cache and pins'    -ForegroundColor Green
Write-Host '    3. winget upgrade <app>                # each app-bundled interpreter'   -ForegroundColor Green
Write-Host '    4. UN-PIN: an old runtime is removable only once nothing points at it.'  -ForegroundColor Green
Write-Host '         project venv -> delete it, or `uv sync` to rebuild on the new one'  -ForegroundColor Green
Write-Host '         uv tool env  -> the command python-uv-doctor names'                  -ForegroundColor Green
Write-Host '         hook env     -> prek cache clean / pre-commit gc'                   -ForegroundColor Green
Write-Host '    5. python-uv-doctor again              # collects what step 4 released'  -ForegroundColor Green
Write-Host ''
Write-Host '  Step 4 is the one people skip, and it is why a runtime stays IN USE after' -ForegroundColor DarkGray
Write-Host '  an upgrade: the patched version is installed alongside, but every existing' -ForegroundColor DarkGray
Write-Host '  env still points at the old one.'                                          -ForegroundColor DarkGray
Write-Host ''
Write-Host '  Deleting derived envs without step 2 is a loop: they rebuild vulnerable.'  -ForegroundColor DarkGray
Write-Host '  Never resolve a finding by adding a scanner exclusion -- see'              -ForegroundColor DarkGray
Write-Host '  references/satellite-python.md.'                                           -ForegroundColor DarkGray
Write-Host ''

#endregion
