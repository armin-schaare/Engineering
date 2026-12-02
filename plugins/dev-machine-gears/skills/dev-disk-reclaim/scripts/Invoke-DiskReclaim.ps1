#Requires -Version 7.0
<#
.SYNOPSIS
    Execute disk reclaim for explicitly named targets.

.DESCRIPTION
    Every target is opt-in by name. There is deliberately no "clean everything" switch:
    the targets differ by regeneration cost, several of them can hold the only copy of
    something, and a single flag that mixes those tiers is how a space sweep becomes a
    data loss.

    Run Scan-DiskReclaim.ps1 first -- the ranking is different on every machine, and the
    expensive operations are worth spending on the large targets, not the visible ones.

    Ordering rules the caller is responsible for:
      * Anything living INSIDE the WSL2 disk must be freed before WslCompact.
      * Project .venv dirs hardlink into the uv cache -- run StaleVenvs before handing the
        cache to python-uv-doctor, or its prune frees far less than the cache's size.

    Nothing here touches uv itself: the uv cache, its leaked builds-v0 build environments,
    uv-managed runtimes and the pip guard belong to the python-uv-doctor skill
    (Repair-PythonUv.ps1). Scan-DiskReclaim.ps1 sizes them and hands them over.

.PARAMETER Target
    One or more target names. Run with -ListTargets to see them all.

.PARAMETER Interactive
    Menu-driven walkthrough instead of named targets.

.PARAMETER ListTargets
    Print the available target names and what each one does, then exit.

.PARAMETER ResetBase
    For ComponentStore only: also pass /ResetBase to Dism. Reclaims more, but makes every
    currently installed update permanently non-removable. Off by default.

.EXAMPLE
    pwsh -File Invoke-DiskReclaim.ps1 -Target BuildxCache,NpmCache -WhatIf

.EXAMPLE
    pwsh -File Invoke-DiskReclaim.ps1 -Target WslCompact
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string[]]$Target,
    [switch]$Interactive,
    [switch]$ListTargets,
    [switch]$ResetBase,
    [string[]]$ProjectRoot,
    [int]$VenvAgeDays = 30,
    # Exact venv paths for -Target SelectedVenvs. Explicit by design: these are the ones
    # with no manifest, so the guard that protects them cannot also authorise them -- only
    # a human naming each path can.
    [string[]]$VenvPath,
    # Exact build-output dirs for -Target SelectedBuildOutput, as the scan's Decision items
    # name them. Each is re-checked before deletion: git-ignored, no tracked file, not in use.
    [string[]]$BuildPath,
    # Exact stray project copies for -Target SelectedStrayCopies. Re-checked: no .git,
    # directly under a source root, a same-named git repo under another root.
    [string[]]$StrayPath
)

# The tcp Docker daemon writes a [DEPRECATION NOTICE] to stderr on every command; under
# 'Stop' that line becomes a terminating error. Stay on 'Continue' and check exit codes.
$ErrorActionPreference = 'Continue'
$env:WSL_UTF8 = 1

# `pwsh -File script.ps1 -Target A,B,C` hands the whole thing over as one string --
# -File does no array binding. Split so both invocation styles behave the same.
if ($Target) { $Target = @($Target | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
if ($StrayPath) { $StrayPath = @($StrayPath | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().Trim("'", '"') } | Where-Object { $_ }) }
if ($BuildPath) { $BuildPath = @($BuildPath | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().Trim("'", '"') } | Where-Object { $_ }) }

#region helpers -----------------------------------------------------------------

function Test-Elevated {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-FreeBytes {
    param([string]$Drive = 'C:')
    (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$Drive'").FreeSpace
}

function Write-Step {
    param([string]$Text)
    Write-Host ''
    Write-Host "  == $Text" -ForegroundColor Cyan
}

function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments, [string]$What)
    if (-not (Get-Command $Exe -ErrorAction SilentlyContinue)) {
        Write-Host "     skipped -- $Exe not installed" -ForegroundColor DarkGray
        return
    }
    # Assigned first, tested second -- never `if (-not ShouldProcess) { return }`. In a
    # host that cannot prompt (an agent's shell) ShouldProcess THROWS, the whole `if` is
    # abandoned, and execution falls through to the command: the guard fails open. An
    # aborted assignment leaves $go at $false instead, so the command is skipped.
    $go = $false
    $go = $PSCmdlet.ShouldProcess($What, "$Exe $($Arguments -join ' ')")
    if (-not $go) { return }
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { Write-Warning "$Exe exited with $LASTEXITCODE" }
}

function Get-NpxTreeInUse {
    <#
      The npm-cache\_npx trees a running process is executing from, keyed by tree name,
      with the holder as the value. Duplicated verbatim in Scan-DiskReclaim.ps1 -- the
      forecast and the deletion must agree on what counts as in use.

      Read off the command line, not probed with file locks: node reads a .js file and
      closes it, so a live npx-launched MCP server holds almost nothing open, a lock probe
      calls its tree free, and deleting it breaks the server at its next lazy require().
      Every process is checked, not only node.exe -- a tree can ship a native binary.
    #>
    $inUse = @{}
    foreach ($p in (Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)) {
        foreach ($m in [regex]::Matches("$($p.ExecutablePath) $($p.CommandLine)", '[\\/]_npx[\\/](?<tree>[^\\/"\s]+)')) {
            $inUse[$m.Groups['tree'].Value] = '{0} [{1}]' -f $p.Name, $p.ProcessId
        }
    }
    return $inUse
}

function Get-ClaudeSourceRoot {
    # Duplicated verbatim from Scan-DiskReclaim.ps1 -- the two scripts are standalone by
    # design, and they must agree on which roots they consider, or the forecast would
    # cover a different set of projects than the deletion does.
    #   NB: Claude Code stores these under `permissions`, not at the top level; reading
    #   the top level yields $null and silently narrows the sweep to the user profile.
    $settings = Join-Path $env:USERPROFILE '.claude\settings.json'
    if (Test-Path $settings) {
        try {
            $json = Get-Content $settings -Raw | ConvertFrom-Json
            $dirs = @($json.permissions.additionalDirectories) + @($json.additionalDirectories) |
                Where-Object { $_ -and (Test-Path -LiteralPath $_ -ErrorAction SilentlyContinue) }
            if ($dirs) { return @($dirs | Select-Object -Unique) }
        } catch { Write-Verbose "Could not read settings.json: $_" }
    }
    return @()
}

$BuildOutputNames = 'node_modules', 'target', 'bin', 'obj', '.next', '.turbo', 'dist'

function Get-BuildOutputRefusal {
    <#
      Why a build-output directory must NOT be deleted, or $null when it may be.
      Duplicated verbatim in Scan-DiskReclaim.ps1 -- the plan must never offer a
      directory the deletion would then refuse.

      Git decides, not the name: `bin`, `dist` and even `target` are tracked source in
      some repos. Ignored and holding no tracked file is the bar; outside a work tree
      there is no record of what is source, so the answer is no. fsmonitor is off because
      a repo's config could otherwise run a command on every git call.
    #>
    param([Parameter(Mandatory)][string]$Path)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item -or -not $item.PSIsContainer) { return 'not a directory' }
    if ($item.LinkType) { return "a $($item.LinkType), not a directory of its own" }
    if ($BuildOutputNames -notcontains $item.Name) { return "'$($item.Name)' is not a build-output name" }
    $parent = $item.Parent.FullName
    $null = & git -C $parent -c core.fsmonitor=false check-ignore -q -- $item.Name 2>$null
    switch ($LASTEXITCODE) {
        0 { }
        1 { return 'not ignored by git -- may be source' }
        default { return 'not inside a git work tree -- nothing says it is build output' }
    }
    $tracked = & git -C $parent -c core.fsmonitor=false ls-files -- $item.Name 2>$null | Select-Object -First 1
    if ($tracked) { return "holds tracked files ($tracked)" }
    $prefix = $item.FullName.TrimEnd('\') + '\'
    $holder = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } |
        Select-Object -First 1
    if ($holder) { return "in use by $($holder.Name) [$($holder.ProcessId)]" }
    return $null
}

$ProjectMarkers = 'package.json', 'Cargo.toml', 'pyproject.toml', 'go.mod', 'pom.xml', 'build.gradle', 'build.gradle.kts', '.gitignore'

function Get-StrayCopyTwin {
    <#
      For a directory directly under a source root that looks like a project but is not
      under git: the same-named git repo under another source root, or $null. That twin
      is what makes the directory a stray copy rather than a project of its own -- and
      what its files are compared against. Duplicated verbatim in Scan-DiskReclaim.ps1.
    #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Roots)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item -or -not $item.PSIsContainer -or $item.LinkType) { return $null }
    if (Test-Path -LiteralPath (Join-Path $item.FullName '.git')) { return $null }
    $parent = $item.Parent.FullName.TrimEnd('\')
    if (-not ($Roots | Where-Object { $_.TrimEnd('\') -eq $parent })) { return $null }
    if (-not ($ProjectMarkers | Where-Object { Test-Path -LiteralPath (Join-Path $item.FullName $_) })) { return $null }
    $null = & git -C $item.FullName -c core.fsmonitor=false rev-parse --is-inside-work-tree 2>$null
    if ($LASTEXITCODE -eq 0) { return $null }
    $global:LASTEXITCODE = 0   # "not a work tree" is the expected answer, not a failure
    foreach ($r in $Roots) {
        if ($r.TrimEnd('\') -eq $parent) { continue }
        $twin = Join-Path $r $item.Name
        if (Test-Path -LiteralPath (Join-Path $twin '.git')) { return (Get-Item -LiteralPath $twin -Force).FullName }
    }
    return $null
}

function Clear-DirectoryContents {
    <#
      Deletes the contents of a directory, not the directory itself. Files held open by a
      running process are skipped and reported -- never forced, since forcing here means
      fighting a process that is legitimately using the file.
    #>
    param([Parameter(Mandatory)][string]$Path, [string]$What, [string[]]$Exclude = @())

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Host "     skipped -- not present: $Path" -ForegroundColor DarkGray
        return
    }
    if (-not $PSCmdlet.ShouldProcess($Path, "Delete contents ($What)")) { return }

    $locked = 0; $removed = 0; $kept = 0
    Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | ForEach-Object {
        if ($Exclude -contains $_.Name) { $kept++; return }
        try {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop
            $removed++
        } catch {
            $locked++
        }
    }
    $msg = "     removed $removed entries, $locked in use (skipped)"
    if ($kept) { $msg += ", $kept excluded" }
    Write-Host $msg -ForegroundColor DarkGray
}

#endregion

#region targets -----------------------------------------------------------------

$Targets = [ordered]@{

    OsTemp = @{
        Desc = 'User %TEMP% and C:\Windows\Temp (the latter needs elevation)'
        Run  = {
            # %TEMP% is not only stale junk: agent harnesses keep LIVE session state
            # there. Clearing it wholesale deletes the scratch and task-output files of
            # the very session doing the cleaning, which surfaces as tool output
            # vanishing mid-command. Those directories are small; excluding them costs
            # nothing and keeps the running session intact.
            $liveState = @('claude', 'claude-code', '.claude')
            Clear-DirectoryContents -Path $env:TEMP -What 'user temp' -Exclude $liveState
            if (Test-Elevated) {
                Clear-DirectoryContents -Path 'C:\Windows\Temp' -What 'windows temp'
            } else {
                Write-Host '     C:\Windows\Temp skipped -- needs an elevated session' -ForegroundColor Yellow
            }
        }
    }

    RecycleBin = @{
        Desc = 'Empty the Recycle Bin (irreversible)'
        Run  = {
            if ($PSCmdlet.ShouldProcess('Recycle Bin', 'Empty (irreversible)')) {
                Clear-RecycleBin -Force -ErrorAction SilentlyContinue
                Write-Host '     emptied' -ForegroundColor DarkGray
            }
        }
    }

    CrashDumps = @{
        Desc = 'User crash dumps and C:\Windows\Memory.dmp (a full dump is RAM-sized)'
        Run  = {
            Clear-DirectoryContents -Path "$env:LOCALAPPDATA\CrashDumps" -What 'crash dumps'
            if ((Test-Elevated) -and (Test-Path 'C:\Windows\Memory.dmp')) {
                if ($PSCmdlet.ShouldProcess('C:\Windows\Memory.dmp', 'Delete')) {
                    Remove-Item 'C:\Windows\Memory.dmp' -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    ComponentStore = @{
        Desc = 'Dism component cleanup (elevated). -ResetBase reclaims more but makes installed updates non-removable'
        Run  = {
            if (-not (Test-Elevated)) { Write-Warning 'Needs an elevated session -- skipped.'; return }
            $dismArgs = @('/Online', '/Cleanup-Image', '/StartComponentCleanup')
            if ($ResetBase) {
                Write-Host '     /ResetBase: installed updates become permanently non-removable' -ForegroundColor Yellow
                $dismArgs += '/ResetBase'
            }
            Invoke-Native -Exe 'Dism.exe' -Arguments $dismArgs -What 'Windows component store'
        }
    }

    DeliveryOptimization = @{
        Desc = 'Windows Update download cache (elevated)'
        Run  = {
            if (-not (Test-Elevated)) { Write-Warning 'Needs an elevated session -- skipped.'; return }
            if ($PSCmdlet.ShouldProcess('SoftwareDistribution\Download', 'Stop wuauserv, clear, restart')) {
                Stop-Service wuauserv -Force -ErrorAction SilentlyContinue
                Clear-DirectoryContents -Path 'C:\Windows\SoftwareDistribution\Download' -What 'WU cache'
                Start-Service wuauserv -ErrorAction SilentlyContinue
            }
            if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
                Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue
            }
        }
    }

    SelectedVenvs = @{
        Desc = 'Delete exactly the venvs named in -VenvPath (for manifest-less ones a human chose)'
        Run  = {
            if (-not $VenvPath) {
                Write-Host '     nothing selected -- pass -VenvPath with the paths to delete' -ForegroundColor Yellow
                return
            }
            $freed = [int64]0
            foreach ($p in $VenvPath) {
                if (-not (Test-Path -LiteralPath $p)) {
                    Write-Host ("     not found, skipped: {0}" -f $p) -ForegroundColor Yellow
                    continue
                }
                # Refuse anything that is not actually a virtualenv. -VenvPath is typed or
                # pasted by hand, and a mistyped path here deletes a source tree.
                if (-not (Test-Path -LiteralPath (Join-Path $p 'pyvenv.cfg'))) {
                    Write-Host ("     REFUSED -- no pyvenv.cfg, this is not a virtualenv: {0}" -f $p) -ForegroundColor Red
                    continue
                }
                if ($PSCmdlet.ShouldProcess($p, 'Delete selected virtualenv (irreversible -- no manifest)')) {
                    $sz = 0
                    try { $sz = (Get-ChildItem $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch {}
                    Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
                    if (-not (Test-Path -LiteralPath $p)) {
                        $freed += $sz
                        Write-Host ("     removed {0}" -f $p) -ForegroundColor DarkGray
                    }
                }
            }
            Write-Host ("     freed {0:N2} GB" -f ($freed / 1GB)) -ForegroundColor DarkGray
        }
    }

    SelectedBuildOutput = @{
        Desc = 'Delete exactly the build-output dirs named in -BuildPath (git-ignored, no tracked files, not in use)'
        Run  = {
            if (-not $BuildPath) {
                Write-Host '     nothing selected -- pass -BuildPath with the dirs to delete' -ForegroundColor Yellow
                return
            }
            $freed = [int64]0
            foreach ($p in $BuildPath) {
                # Re-checked here, not trusted from the scan: the paths may be typed by hand,
                # and a mistyped one must not delete a source tree.
                $refusal = Get-BuildOutputRefusal $p
                if ($refusal) {
                    Write-Host ("     REFUSED -- {0}: {1}" -f $refusal, $p) -ForegroundColor Red
                    continue
                }
                if ($PSCmdlet.ShouldProcess($p, 'Delete build output (regenerated by the project''s build or install)')) {
                    $drive = Split-Path $p -Qualifier
                    $before = Get-FreeBytes $drive
                    # A pnpm node_modules is mostly symlinks; Remove-Item -Recurse deletes a
                    # link without descending into its target.
                    Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
                    if (Test-Path -LiteralPath $p) {
                        Write-Host ("     partly removed (files in use?): {0}" -f $p) -ForegroundColor Yellow
                    } else {
                        Write-Host ("     removed {0}" -f $p) -ForegroundColor DarkGray
                    }
                    $freed += [math]::Max(0, (Get-FreeBytes $drive) - $before)
                }
            }
            Write-Host ("     freed {0:N2} GB" -f ($freed / 1GB)) -ForegroundColor DarkGray
        }
    }

    SelectedStrayCopies = @{
        Desc = 'Delete exactly the stray project copies named in -StrayPath (no .git, a same-named git repo under another source root)'
        Run  = {
            if (-not $StrayPath) {
                Write-Host '     nothing selected -- pass -StrayPath with the copies to delete' -ForegroundColor Yellow
                return
            }
            $roots = @($(if ($ProjectRoot) { $ProjectRoot } else { Get-ClaudeSourceRoot }) |
                Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { (Get-Item -LiteralPath $_).FullName })
            foreach ($p in $StrayPath) {
                # The scan showed the user which files exist nowhere in git; this re-check
                # only guards against a path that is not a stray copy at all.
                $twin = Get-StrayCopyTwin -Path $p -Roots $roots
                if (-not $twin) {
                    Write-Host ("     REFUSED -- not a stray copy (needs: no .git, directly under a source root, a same-named git repo under another root): {0}" -f $p) -ForegroundColor Red
                    continue
                }
                $prefix = (Get-Item -LiteralPath $p).FullName.TrimEnd('\') + '\'
                $holder = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
                    Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } |
                    Select-Object -First 1
                if ($holder) { Write-Host ("     REFUSED -- in use by {0} [{1}]: {2}" -f $holder.Name, $holder.ProcessId, $p) -ForegroundColor Red; continue }
                if ($PSCmdlet.ShouldProcess($p, "Delete stray copy (git twin: $twin) -- irreversible")) {
                    $drive = Split-Path $p -Qualifier
                    $before = Get-FreeBytes $drive
                    Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
                    if (Test-Path -LiteralPath $p) { Write-Host ("     partly removed (files in use?): {0}" -f $p) -ForegroundColor Yellow }
                    else { Write-Host ("     removed {0}" -f $p) -ForegroundColor DarkGray }
                    Write-Host ("     freed {0:N2} GB" -f ([math]::Max(0, (Get-FreeBytes $drive) - $before) / 1GB)) -ForegroundColor DarkGray
                }
            }
        }
    }

    StaleVenvs = @{
        Desc = 'Project virtualenvs untouched for -VenvAgeDays that can be rebuilt from a manifest (run BEFORE python-uv-doctor prunes the uv cache)'
        Run  = {
            $roots = if ($ProjectRoot) { $ProjectRoot } else { Get-ClaudeSourceRoot }
            if (-not $roots) { Write-Host '     no source roots configured -- skipped' -ForegroundColor Yellow; return }

            $cutoff = (Get-Date).AddDays(-$VenvAgeDays)
            $freed = [int64]0; $kept = 0
            foreach ($root in ($roots | Where-Object { Test-Path $_ })) {
                foreach ($cfg in (Get-ChildItem -LiteralPath $root -Filter 'pyvenv.cfg' -Recurse -Depth 8 -File -Force -ErrorAction SilentlyContinue)) {
                    $venv = $cfg.Directory
                    if ($venv.FullName -match '\\uv\\cache\\|\\prek\\hooks\\|\\\.cache\\pre-commit\\') { continue }
                    if ($venv.LastWriteTime -gt $cutoff) { continue }

                    # No manifest, no deletion: the venv would be the only record of what
                    # was installed, and nothing could rebuild it.
                    $manifest = @('uv.lock', 'pyproject.toml', 'requirements.txt') |
                        Where-Object { Test-Path -LiteralPath (Join-Path $venv.Parent.FullName $_) } |
                        Select-Object -First 1
                    if (-not $manifest) {
                        $kept++
                        Write-Host ("     kept (no manifest to rebuild from): {0}" -f $venv.FullName) -ForegroundColor Yellow
                        continue
                    }

                    $age = [int]((Get-Date) - $venv.LastWriteTime).TotalDays
                    if ($PSCmdlet.ShouldProcess($venv.FullName, "Delete stale venv ($age days, rebuild: uv sync)")) {
                        $sz = 0
                        try { $sz = (Get-ChildItem $venv.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch {}
                        Remove-Item -LiteralPath $venv.FullName -Recurse -Force -ErrorAction SilentlyContinue
                        if (-not (Test-Path -LiteralPath $venv.FullName)) {
                            $freed += $sz
                            Write-Host ("     removed {0} ({1} days, rebuild with: uv sync)" -f $venv.FullName, $age) -ForegroundColor DarkGray
                        }
                    }
                }
            }
            Write-Host ("     freed {0:N2} GB from venvs; {1} kept for lack of a manifest" -f ($freed / 1GB), $kept) -ForegroundColor DarkGray
            # What these venvs pinned -- uv cache entries and uv-managed runtimes -- is
            # python-uv-doctor's to collect. It re-audits when it runs, so it sees what was
            # just released; a scan taken before this ran cannot have.
            if ($freed -gt 0) {
                Write-Host '     these released uv cache links and runtime backlinks -- run python-uv-doctor' -ForegroundColor DarkGray
                Write-Host '     (Repair-PythonUv.ps1) next; it decides what of the cache and runtimes can go' -ForegroundColor DarkGray
            }
        }
    }

    PipCache  = @{ Desc = 'pip download/wheel cache'; Run = { Invoke-Native -Exe 'pip' -Arguments @('cache', 'purge') -What 'pip cache' } }
    NpmCache  = @{ Desc = 'npm cache'; Run = { Invoke-Native -Exe 'npm' -Arguments @('cache', 'clean', '--force') -What 'npm cache' } }
    NpxCache = @{
        Desc = 'npx package trees (npm-cache\_npx), one per distinct npx invocation -- trees a running process uses are skipped'
        Run  = {
            # `npm cache clean` never touches _npx, so it only grows. Unlike the uv cache
            # the trees are independent of each other, so a live one costs only itself:
            # skip it and take the rest, rather than refusing the whole target.
            $npx = Join-Path $env:LOCALAPPDATA 'npm-cache\_npx'
            if (-not (Test-Path -LiteralPath $npx)) {
                Write-Host '     no _npx directory -- nothing to do' -ForegroundColor DarkGray
                return
            }
            $inUse = Get-NpxTreeInUse
            $removed = 0; $skipped = 0; $freed = [int64]0
            foreach ($d in (Get-ChildItem -LiteralPath $npx -Directory -Force -ErrorAction SilentlyContinue)) {
                # The tree's own manifest names what it holds; the directory name is a hash.
                $pkg = try {
                    ((Get-Content -LiteralPath (Join-Path $d.FullName 'package.json') -Raw -ErrorAction Stop |
                        ConvertFrom-Json).dependencies.PSObject.Properties.Name) -join ', '
                } catch { '' }
                $label = if ($pkg) { "$($d.Name) ($pkg)" } else { $d.Name }

                if ($inUse.ContainsKey($d.Name)) {
                    $skipped++
                    Write-Host ("     in use (skipped): {0} -- {1}" -f $label, $inUse[$d.Name]) -ForegroundColor Yellow
                    continue
                }
                if ($PSCmdlet.ShouldProcess($d.FullName, "Delete npx package tree $label")) {
                    $sz = (Get-ChildItem -LiteralPath $d.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
                    Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
                    if (Test-Path -LiteralPath $d.FullName) {
                        # No command line named it, yet something holds a file in it open.
                        Write-Warning "partly removed, a file is locked: $label -- close what uses it and re-run"
                    } else {
                        $removed++; $freed += $sz
                    }
                }
            }
            Write-Host ("     removed {0} tree(s), {1} in use (skipped); freed {2:N2} GB" -f $removed, $skipped, ($freed / 1GB)) -ForegroundColor DarkGray
        }
    }
    PnpmStore = @{ Desc = 'pnpm content-addressed store (hardlinked into node_modules)'; Run = { Invoke-Native -Exe 'pnpm' -Arguments @('store', 'prune') -What 'pnpm store' } }
    NuGetCache = @{ Desc = 'NuGet global packages and http cache'; Run = { Invoke-Native -Exe 'dotnet' -Arguments @('nuget', 'locals', 'all', '--clear') -What 'NuGet caches' } }

    GoCache = @{
        Desc = 'Go module and build caches (module files are read-only -- must use go clean)'
        Run  = {
            Invoke-Native -Exe 'go' -Arguments @('clean', '-modcache') -What 'go module cache'
            Invoke-Native -Exe 'go' -Arguments @('clean', '-cache') -What 'go build cache'
        }
    }

    CargoCache = @{
        Desc = 'Cargo registry cache/src and git checkouts (never ~/.cargo/bin -- that is the toolchain)'
        Run  = {
            foreach ($sub in '.cargo\registry\cache', '.cargo\registry\src', '.cargo\git\checkouts') {
                Clear-DirectoryContents -Path (Join-Path $env:USERPROFILE $sub) -What "cargo $sub"
            }
        }
    }

    GradleCache = @{
        Desc = 'Gradle caches and daemon dirs (stops daemons first; keeps gradle.properties)'
        Run  = {
            Invoke-Native -Exe 'gradle' -Arguments @('--stop') -What 'gradle daemons'
            Clear-DirectoryContents -Path "$env:USERPROFILE\.gradle\caches" -What 'gradle caches'
            Clear-DirectoryContents -Path "$env:USERPROFILE\.gradle\daemon" -What 'gradle daemon logs'
        }
    }

    MavenCache = @{
        Desc = 'Maven local repository (keeps settings.xml; slow to rebuild)'
        Run  = { Clear-DirectoryContents -Path "$env:USERPROFILE\.m2\repository" -What 'maven repository' }
    }

    HookEnvs = @{
        Desc = 'prek and pre-commit hook environments -- patch the runtime FIRST or they rebuild vulnerable'
        Run  = {
            Write-Host '     patch the runtimes first (python-uv-doctor), or the rebuilt envs carry the same CVEs' -ForegroundColor Yellow
            if (Get-Command prek -ErrorAction SilentlyContinue) {
                Invoke-Native -Exe 'prek' -Arguments @('cache', 'clean') -What 'prek cache'
            } else {
                Clear-DirectoryContents -Path "$env:LOCALAPPDATA\prek\hooks" -What 'prek hook envs'
            }
            if (Get-Command pre-commit -ErrorAction SilentlyContinue) {
                Invoke-Native -Exe 'pre-commit' -Arguments @('clean') -What 'pre-commit envs'
                Invoke-Native -Exe 'pre-commit' -Arguments @('gc') -What 'pre-commit gc'
            } else {
                Clear-DirectoryContents -Path "$env:USERPROFILE\.cache\pre-commit" -What 'pre-commit envs'
            }
        }
    }

    GlobalPythonPackages = @{
        Desc = 'Packages installed into a global Python instead of a venv (refuses venvs, tool envs, app-bundled interpreters)'
        Run  = {
            $helper = Join-Path $PSScriptRoot 'Clear-GlobalPythonPackages.ps1'
            if (-not (Test-Path -LiteralPath $helper)) { Write-Warning "Not found: $helper"; return }
            if ($PSCmdlet.ShouldProcess('global Python site-packages', 'pip uninstall non-essential packages')) {
                & $helper -Execute
            } else {
                & $helper   # under -WhatIf the report is still the useful output
            }
        }
    }

    VSCodeExtensions = @{
        Desc = 'Superseded extension VERSIONS only -- the newest of each extension is always kept'
        Run  = {
            $root = "$env:USERPROFILE\.vscode\extensions"
            if (-not (Test-Path -LiteralPath $root)) { Write-Host '     skipped -- not present' -ForegroundColor DarkGray; return }

            # Directory names are "<publisher>.<name>-<version>[-<platform>]". Group by
            # id, keep the highest version, drop the rest. Compare parsed [version]
            # objects, not strings -- "2.1.9" sorts above "2.1.10" lexically.
            $rx = '^(?<id>.+?)-(?<ver>\d+(\.\d+)*)(?<plat>-.+)?$'
            $groups = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match $rx } |
                Group-Object { [regex]::Match($_.Name, $rx).Groups['id'].Value } |
                Where-Object Count -gt 1

            if (-not $groups) { Write-Host '     nothing superseded -- every extension has one version' -ForegroundColor Green; return }

            foreach ($g in $groups) {
                $ranked = $g.Group | Sort-Object { [version]([regex]::Match($_.Name, $rx).Groups['ver'].Value) } -Descending
                $keep = $ranked[0]
                Write-Host ("     {0}: keeping {1}" -f $g.Name, $keep.Name) -ForegroundColor DarkGray
                foreach ($old in ($ranked | Select-Object -Skip 1)) {
                    if ($PSCmdlet.ShouldProcess($old.FullName, 'Delete superseded extension version')) {
                        try {
                            Remove-Item -LiteralPath $old.FullName -Recurse -Force -ErrorAction Stop
                            Write-Host ("       removed {0}" -f $old.Name) -ForegroundColor DarkGray
                        } catch {
                            Write-Host ("       in use, skipped {0}" -f $old.Name) -ForegroundColor Yellow
                        }
                    }
                }
            }
        }
    }

    VSCodeWorkspaceState = @{
        Desc = 'Per-workspace caches whose workspace folder no longer exists (live workspaces untouched)'
        Run  = {
            $root = "$env:APPDATA\Code\User\workspaceStorage"
            if (-not (Test-Path -LiteralPath $root)) { Write-Host '     skipped -- not present' -ForegroundColor DarkGray; return }

            $stale = 0; $live = 0
            foreach ($d in (Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
                $meta = Join-Path $d.FullName 'workspace.json'
                if (-not (Test-Path -LiteralPath $meta)) { continue }   # no metadata: leave alone
                try { $json = Get-Content $meta -Raw | ConvertFrom-Json } catch { continue }

                $uri = $json.folder; if (-not $uri) { $uri = $json.workspace }
                if (-not $uri) { continue }

                # Only a file: URI names something Test-Path can check. Remote workspaces
                # (vscode-remote://wsl+…, ssh-remote, dev-container, Codespaces) live on
                # the other side of a connection, so a local existence test always fails
                # and would condemn a perfectly live workspace. Absence of proof is not
                # proof of absence -- keep anything we cannot verify.
                if ($uri -notmatch '^file:///') {
                    $live++
                    Write-Verbose "keeping unverifiable remote workspace: $uri"
                    continue
                }

                # "file:///w%3A/GitLab/foo" -> "w:\GitLab\foo"
                $path = [Uri]::UnescapeDataString(($uri -replace '^file:///', '')) -replace '/', '\'
                if (Test-Path -LiteralPath $path) { $live++; continue }

                $stale++
                if ($PSCmdlet.ShouldProcess($d.FullName, "Delete cache for missing workspace $path")) {
                    Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            Write-Host "     $stale stale removed, $live live workspaces kept" -ForegroundColor DarkGray
        }
    }

    BuildxCache = @{
        Desc = 'buildx builder caches -- invisible to `docker system df`, frequently the single largest item'
        Run  = {
            $builders = @(& docker buildx ls 2>$null |
                Where-Object { $_ -match '^\S' -and $_ -notmatch '^NAME' } |
                ForEach-Object { ($_ -split '\s+')[0].TrimEnd('*') } |
                Where-Object { $_ } | Select-Object -Unique)
            if (-not $builders) { Write-Host '     no builders found' -ForegroundColor DarkGray; return }
            foreach ($b in $builders) {
                Write-Host "     builder: $b" -ForegroundColor DarkGray
                Invoke-Native -Exe 'docker' -Arguments @('buildx', 'prune', '-af', '--builder', $b) -What "buildx cache [$b]"
            }
        }
    }

    DockerImages = @{
        Desc = 'Unused images and stopped containers (does NOT touch volumes)'
        Run  = {
            Invoke-Native -Exe 'docker' -Arguments @('container', 'prune', '-f') -What 'stopped containers'
            Invoke-Native -Exe 'docker' -Arguments @('image', 'prune', '-af') -What 'unused images'
            Invoke-Native -Exe 'docker' -Arguments @('builder', 'prune', '-af') -What 'default-driver build cache'
        }
    }

    DockerAnonVolumes = @{
        Desc = 'Unreferenced ANONYMOUS volumes only. Named volumes are never swept -- remove those one at a time'
        Run  = {
            Write-Host '     named volumes are excluded; list them with: docker system df -v' -ForegroundColor DarkGray
            Invoke-Native -Exe 'docker' -Arguments @('volume', 'prune', '-f') -What 'anonymous volumes'
        }
    }

    WslCompact = @{
        Desc = 'Compact the WSL2 VHDX -- run ONLY after freeing bytes inside the distro'
        Run  = {
            if (-not (Test-Elevated)) { Write-Warning 'diskpart needs an elevated session -- skipped.'; return }

            $roots = @("$env:LOCALAPPDATA\wsl", "$env:LOCALAPPDATA\Packages") | Where-Object { Test-Path $_ }
            $disks = @(Get-ChildItem -Path $roots -Recurse -Depth 4 -Filter '*.vhdx' -File -Force -ErrorAction SilentlyContinue |
                Sort-Object FullName -Unique | Where-Object { $_.Length -gt 1GB })
            if (-not $disks) { Write-Host '     no WSL VHDX over 1 GB found' -ForegroundColor DarkGray; return }

            Write-Host '     stopping WSL (this also stops any Docker daemon running inside it)' -ForegroundColor Yellow
            if ($PSCmdlet.ShouldProcess('WSL', 'wsl --shutdown')) { & wsl.exe --shutdown }

            foreach ($d in $disks) {
                $before = $d.Length
                # Same fail-closed shape as Invoke-Native, for the same reason.
                $go = $false
                $go = $PSCmdlet.ShouldProcess($d.FullName, "compact vdisk ({0:N1} GB allocated)" -f ($before / 1GB))
                if (-not $go) { continue }

                $script = @"
select vdisk file="$($d.FullName)"
attach vdisk readonly
compact vdisk
detach vdisk
exit
"@
                $tmp = Join-Path $env:TEMP ("compact_{0}.txt" -f [guid]::NewGuid().ToString('N'))
                Set-Content -LiteralPath $tmp -Value $script -Encoding ascii
                Write-Host "     compacting $($d.Name) -- this takes minutes on a large image" -ForegroundColor DarkGray
                & diskpart.exe /s $tmp | Out-Null
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue

                $after = (Get-Item -LiteralPath $d.FullName).Length
                Write-Host ("     {0}: {1:N1} GB -> {2:N1} GB  (reclaimed {3:N1} GB)" -f `
                        $d.Name, ($before / 1GB), ($after / 1GB), (($before - $after) / 1GB)) -ForegroundColor Green
            }

            Write-Host '     restart the distro when ready; confirm the daemon with: docker version' -ForegroundColor Yellow
        }
    }
}

#endregion

#region entry points ------------------------------------------------------------

if ($ListTargets) {
    Write-Host ''
    Write-Host '  AVAILABLE TARGETS' -ForegroundColor Cyan
    Write-Host ''
    foreach ($k in $Targets.Keys) {
        Write-Host ("  {0,-22} {1}" -f $k, $Targets[$k].Desc)
    }
    Write-Host ''
    Write-Host '  There is no -All switch by design: these differ by regeneration cost.' -ForegroundColor DarkGray
    Write-Host ''
    return
}

function Invoke-Target {
    param([string]$Name)
    if (-not $Targets.Contains($Name)) {
        Write-Warning "Unknown target '$Name'. Run with -ListTargets."
        return
    }
    Write-Step "$Name -- $($Targets[$Name].Desc)"
    & $Targets[$Name].Run
}

if ($Interactive) {
    $keys = @($Targets.Keys)
    while ($true) {
        Write-Host ''
        Write-Host '  ==========================================' -ForegroundColor Cyan
        Write-Host '   Interactive disk reclaim' -ForegroundColor Cyan
        Write-Host '  ==========================================' -ForegroundColor Cyan
        Write-Host ("  Free on C:  {0:N1} GB" -f ((Get-FreeBytes) / 1GB))
        Write-Host ''
        for ($i = 0; $i -lt $keys.Count; $i++) {
            Write-Host ("  {0,2}) {1,-22} {2}" -f ($i + 1), $keys[$i], $Targets[$keys[$i]].Desc)
        }
        Write-Host '   0) Quit'
        Write-Host ''
        $choice = Read-Host '  Select'
        if ($choice -eq '0') { break }
        $idx = 0
        if ([int]::TryParse($choice, [ref]$idx) -and $idx -ge 1 -and $idx -le $keys.Count) {
            Invoke-Target $keys[$idx - 1]
            Read-Host '  Enter to continue'
        } else {
            Write-Host '  Invalid selection.' -ForegroundColor Yellow
        }
    }
    return
}

if (-not $Target) {
    Write-Host ''
    Write-Host '  No -Target given. Use -ListTargets to see them, or -Interactive.' -ForegroundColor Yellow
    Write-Host '  Run Scan-DiskReclaim.ps1 first to find out which ones are worth it.' -ForegroundColor Yellow
    Write-Host ''
    return
}

# Measure every fixed drive, not just C:. Targets do not all free the system drive --
# stale project virtualenvs live wherever the source tree does, and reporting only C:
# showed "reclaimed 0.0 GB" for a target that had just freed a gigabyte on another volume.
$fixedDrives = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object -ExpandProperty DeviceID)
$before = @{}; foreach ($d in $fixedDrives) { $before[$d] = Get-FreeBytes -Drive $d }

foreach ($t in $Target) { Invoke-Target $t }

$after = @{}; foreach ($d in $fixedDrives) { $after[$d] = Get-FreeBytes -Drive $d }

Write-Host ''
$totalFreed = 0
foreach ($d in ($fixedDrives | Sort-Object)) {
    $delta = $after[$d] - $before[$d]
    $totalFreed += $delta
    # Skip drives that did not move, so the summary stays about what actually changed.
    if ([math]::Abs($delta) -lt 10MB) { continue }
    Write-Host ("  Free on {0}  {1:N1} GB -> {2:N1} GB   (reclaimed {3:N1} GB)" -f `
            $d, ($before[$d] / 1GB), ($after[$d] / 1GB), ($delta / 1GB)) -ForegroundColor Green
}
if ([math]::Abs($totalFreed) -lt 10MB) {
    Write-Host ("  No drive moved by more than 10 MB (net {0:N2} GB)." -f ($totalFreed / 1GB)) -ForegroundColor Yellow
}
Write-Host ''
Write-Host '  A target that reported far more than it returned was hardlink-bound --' -ForegroundColor DarkGray
Write-Host '  the remaining links are still on disk. That is a finding, not a failure.' -ForegroundColor DarkGray
Write-Host ''

#endregion
