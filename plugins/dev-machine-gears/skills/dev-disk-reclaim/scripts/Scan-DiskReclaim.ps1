#Requires -Version 7.0
<#
.SYNOPSIS
    Read-only disk reclaim scanner for developer workstations.

.DESCRIPTION
    Sizes every reclaim target that exists on this machine and ranks them by bytes
    actually reclaimable rather than by folder size. Interrogates Docker, buildx and WSL
    for their own reclaimable figures, because those layers hide their contents from the
    filesystem and are invisible to OS-level cleaners.

    Purely read-only. Nothing is deleted, stopped or modified.

.PARAMETER IncludeProjectSweep
    Also walk the source roots for per-project build output (node_modules, target, .venv,
    bin/obj). Off by default. Each git-ignored directory becomes a Decision plan item
    (see -BuildItemMinGB); .venv stays with the venv targets.

.PARAMETER BuildItemMinGB
    Build-output dirs at least this large get a Decision of their own; the rest are
    grouped into one. Default 1.

.PARAMETER ProjectRoot
    Source roots for -IncludeProjectSweep. Defaults to additionalDirectories from
    ~/.claude/settings.json, then to the user profile.

.PARAMETER MinMB
    Suppress targets smaller than this from the report. Default 100.

.PARAMETER TopFolders
    Additionally rank the largest folders under -TopFoldersRoot, to catch space the
    catalog does not know about.

.PARAMETER TopFoldersRoot
    Root for -TopFolders. Defaults to the user profile -- where dev sprawl actually
    lives. Pointing this at C:\ works but means sizing Windows and Program Files too.

.PARAMETER Json
    Emit the findings as JSON instead of a formatted table.

.EXAMPLE
    pwsh -File Scan-DiskReclaim.ps1

.EXAMPLE
    pwsh -File Scan-DiskReclaim.ps1 -IncludeProjectSweep -MinMB 500

.EXAMPLE
    pwsh -File Scan-DiskReclaim.ps1 -TopFolders -TopFoldersRoot 'C:\Users\me\AppData\Local'
#>
[CmdletBinding()]
param(
    [switch]$IncludeProjectSweep,
    [string[]]$ProjectRoot,
    [int]$MinMB = 100,
    # Age is a proxy for "finished with", and the cost of being wrong is a re-sync from
    # the manifest beside it -- cheap enough that a month of disuse is a fair threshold.
    [int]$VenvAgeDays = 30,
    # Build-output dirs at least this large become their own Decision; smaller ones are
    # grouped into one, so the questions stay few.
    [double]$BuildItemMinGB = 1,
    [switch]$TopFolders,
    [string]$TopFoldersRoot = $env:USERPROFILE,
    [switch]$Json
)

# The tcp Docker daemon prints a [DEPRECATION NOTICE] to stderr on every command.
# With 'Stop' that stderr line becomes a terminating error, so stay on 'Continue'
# and check $LASTEXITCODE explicitly instead.
$ErrorActionPreference = 'Continue'
$env:WSL_UTF8 = 1   # or wsl.exe emits UTF-16LE that PowerShell renders as nulls

# `pwsh -File` does no array binding -- a comma-separated value arrives as one string.
if ($ProjectRoot) { $ProjectRoot = @($ProjectRoot | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }

#region helpers -----------------------------------------------------------------

function Get-FastSize {
    <#
      robocopy /L walks a tree far faster than Get-ChildItem -Recurse -- on a
      three-million-file package cache the difference is minutes versus tens of minutes.
      Its summary line is localized ("Bytes:" / "Byte :"), so match loosely.
      /XJ keeps it off symlinks and junctions, which it otherwise follows: a pnpm
      node_modules (thousands of symlinks into .pnpm) measured 177 GB instead of 0.8 GB,
      and a junction back to its own parent made one tree loop for over an hour.
    #>
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $sink = Join-Path $env:TEMP ('__reclaim_probe_{0}' -f [guid]::NewGuid().ToString('N'))
    $out = & robocopy.exe $Path $sink /L /S /XJ /BYTES /NFL /NDL /NP /NJH /R:0 /W:0 2>$null
    $global:LASTEXITCODE = 0   # robocopy uses exit codes 0-8 as status, not failure
    $line = $out | Where-Object { $_ -match '^\s*\S*Byte\S*\s*:' } | Select-Object -Last 1
    if ($line -and $line -match ':\s*(\d+)') { return [int64]$Matches[1] }
    return [int64]0
}

function ConvertFrom-DockerSize {
    # Docker prints decimal units: "75.37GB", "663.7MB", "1.991kB", "0B"
    param([string]$Text)
    if (-not $Text -or $Text -notmatch '^\s*([\d.]+)\s*([kKMGTP]?)i?B\s*$') { return [int64]0 }
    $n = [double]$Matches[1]
    $mult = switch ($Matches[2].ToLower()) {
        'k' { 1e3 } 'm' { 1e6 } 'g' { 1e9 } 't' { 1e12 } 'p' { 1e15 } default { 1 }
    }
    return [int64]($n * $mult)
}

function Test-DockerUp {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { return $false }
    $null = & docker version --format '{{.Server.Version}}' 2>$null
    return ($LASTEXITCODE -eq 0)
}

function Get-ClaudeSourceRoot {
    # Claude Code stores these under `permissions`, not at the top level -- reading the
    # top level yields $null and silently narrows the sweep to the user profile.
    $settings = Join-Path $env:USERPROFILE '.claude\settings.json'
    if (Test-Path $settings) {
        try {
            $json = Get-Content $settings -Raw | ConvertFrom-Json
            $dirs = @($json.permissions.additionalDirectories) + @($json.additionalDirectories) |
                Where-Object { $_ -and (Test-Path -LiteralPath $_ -ErrorAction SilentlyContinue) }
            if ($dirs) { return @($dirs | Select-Object -Unique) }
        } catch { Write-Verbose "Could not read settings.json: $_" }
    }
    Write-Warning 'No source roots configured -- falling back to the user profile. Pass -ProjectRoot explicitly.'
    return @($env:USERPROFILE)
}

$BuildOutputNames = 'node_modules', 'target', 'bin', 'obj', '.next', '.turbo', 'dist'

function Get-BuildOutputRefusal {
    <#
      Why a build-output directory must NOT be deleted, or $null when it may be.
      Duplicated verbatim in Invoke-DiskReclaim.ps1 -- the plan must never offer a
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
      what its files are compared against. Duplicated verbatim in Invoke-DiskReclaim.ps1.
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

$script:Findings = [System.Collections.Generic.List[object]]::new()

function Add-Finding {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Category,
        [int64]$Size = 0,
        [int64]$Reclaimable = -1,   # -1 => same as Size
        [ValidateSet('Regenerable', 'Reproducible', 'StateBearing', 'Compact', 'ReportOnly', 'Advisory')]
        [string]$Tier = 'Regenerable',
        [string]$Detail = '',
        [string]$Location = '',
        [ValidateSet('', 'Satisfied', 'Missing')]
        [string]$Status = '',
        # Exempts the finding from -MinMB. A question the user must answer does not stop
        # mattering because it is small: filtering it out by size is how the item silently
        # disappears from the plan instead of being asked about.
        [bool]$NeedsDecision,
        # Which volume the bytes come back on. Not cosmetic: a cache on C: and a project
        # tree on W: are different drives, so a total that lumps them together promises
        # space on a drive that never gains any.
        [string]$Drive = '',
        [string]$Target = '',   # Invoke-DiskReclaim target that reclaims this
        [string]$Manual = '',   # verbatim command when no target can do it
        [bool]$AutoRunnable,    # a Manual command an agent may still run unattended
        # Why a Manual command is NOT auto-runnable. Stated per finding: one shared
        # sentence blamed "the vendor uninstaller" for a plain Remove-Item, and a blocker
        # that names the wrong obstacle is worse than none -- the reader cannot clear it.
        [string]$Blocker = '',
        # Overrides the plan section. 'Decision' turns the finding into a question for the
        # user instead of a command to run.
        [string]$PlanKind = '',
        # Detail is a terse table cell; Why is a sentence for the action list, saying what
        # it costs or what to know. Reusing Detail there produced bullets that just echoed
        # the command printed underneath them.
        [string]$Why = ''
    )
    if (-not $Why) { $Why = $Detail }
    if (-not $Drive -and $Location -match '^([A-Za-z]):') { $Drive = $Matches[1].ToUpper() + ':' }
    if ($Reclaimable -lt 0) { $Reclaimable = $Size }
    $script:Findings.Add([pscustomobject]@{
            Name        = $Name
            Category    = $Category
            SizeGB      = [math]::Round($Size / 1GB, 2)
            ReclaimGB   = [math]::Round($Reclaimable / 1GB, 2)
            Tier        = $Tier
            Status        = $Status
            NeedsDecision = $NeedsDecision
            Drive         = $Drive
            Target       = $Target
            Manual       = $Manual
            AutoRunnable = $AutoRunnable
            Blocker      = $Blocker
            PlanKind     = $PlanKind
            Why          = $Why
            Detail      = $Detail
            Location    = $Location
            SizeBytes   = $Size
            ReclaimByte = $Reclaimable
        })
}

#endregion

#region drives ------------------------------------------------------------------

$drives = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
    [pscustomobject]@{
        Drive   = $_.DeviceID
        SizeGB  = [math]::Round($_.Size / 1GB, 1)
        FreeGB  = [math]::Round($_.FreeSpace / 1GB, 1)
        FreePct = if ($_.Size) { [math]::Round(100 * $_.FreeSpace / $_.Size, 1) } else { 0 }
    }
}

#endregion

#region container and VM layers -------------------------------------------------

Write-Verbose 'Probing Docker...'
if (Test-DockerUp) {

    # buildx builder caches. These do NOT appear in `docker system df` when the builder
    # uses the docker-container driver: the cache lives inside the builder container's
    # own buildkit and surfaces on the host only as a volume with LINKS=1, which
    # `docker system prune --volumes` skips as "in use". Ask each builder directly.
    $builders = @(& docker buildx ls 2>$null |
        Where-Object { $_ -match '^\S' -and $_ -notmatch '^NAME' } |
        ForEach-Object { ($_ -split '\s+')[0].TrimEnd('*') } |
        Where-Object { $_ })

    foreach ($b in ($builders | Select-Object -Unique)) {
        $du = & docker buildx du --builder $b 2>$null
        if ($LASTEXITCODE -ne 0) { continue }
        $rec = $du | Where-Object { $_ -match '^\s*Reclaimable\s*:' } | Select-Object -Last 1
        $tot = $du | Where-Object { $_ -match '^\s*Total\s*:' } | Select-Object -Last 1
        $recB = if ($rec -match ':\s*(\S+)') { ConvertFrom-DockerSize $Matches[1] } else { 0 }
        $totB = if ($tot -match ':\s*(\S+)') { ConvertFrom-DockerSize $Matches[1] } else { 0 }
        if ($totB -gt 0) {
            Add-Finding -Name "buildx cache [$b]" -Category 'Container' -Size $totB `
                -Reclaimable $recB -Tier Regenerable -Location "builder: $b" -Target 'BuildxCache' `
                -Detail 'Invisible to `docker system df`. Reclaim: docker buildx prune -af --builder <name>' `
                -Why 'Build cache held inside the builder container, which is why docker system df and docker system prune both miss it. Rebuilt on the next build, at the cost of a slower first one.'
        }
    }

    # Images / containers / volumes
    $df = & docker system df -v 2>$null
    if ($LASTEXITCODE -eq 0 -and $df) {
        $section = ''
        foreach ($line in $df) {
            if ($line -match '^\s*Images space usage') { $section = 'images'; continue }
            if ($line -match '^\s*Containers space usage') { $section = 'containers'; continue }
            if ($line -match '^\s*Local Volumes space usage') { $section = 'volumes'; continue }
            if ($line -match '^\s*Build cache usage') { $section = 'buildcache'; continue }
            if ($line -match '^\s*(VOLUME NAME|REPOSITORY|CONTAINER ID|CACHE ID)') { continue }
            if ($line -notmatch '\S') { continue }

            if ($section -eq 'volumes') {
                # VOLUME NAME   LINKS   SIZE
                $cols = $line -split '\s{2,}' | Where-Object { $_ }
                if ($cols.Count -ge 3) {
                    $vname = $cols[0].Trim()
                    $links = [int]($cols[1].Trim())
                    $vsize = ConvertFrom-DockerSize $cols[2].Trim()
                    if ($vsize -lt 100MB) { continue }
                    # A named volume may hold the only copy of a dev database. Never
                    # swept -- surfaced by name so a human decides per volume.
                    Add-Finding -Name "docker volume: $vname" -Category 'Container' `
                        -Size $vsize -Reclaimable 0 -Tier StateBearing -Location "links=$links" `
                        -Detail $(if ($links -gt 0) {
                            'In use by a container -- system prune will skip it. Inspect before removing.'
                        } else {
                            'Unreferenced, but may still hold state. Remove deliberately: docker volume rm <name>'
                        })
                }
            }
        }

        # Do NOT trust the RECLAIMABLE column of `docker system df`. Measured here, it
        # reported "663.7MB (100%)" on the same line that reported ACTIVE 2 of 2 -- both
        # images backed running buildkit containers, and `image prune -a` duly freed 0B.
        # `image prune -a` removes images no container references, so derive it from that
        # instead: the set of images minus the set any container (running or exited) uses.
        $imgTotal = 0
        foreach ($line in (& docker system df 2>$null)) {
            if ($line -match '^Images\s+\S+\s+\S+\s+(\S+)\s+(\S+)') { $imgTotal = ConvertFrom-DockerSize $Matches[1] }
        }

        $usedRefs = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@(& docker ps -a --format '{{.Image}}' 2>$null | Where-Object { $_ }),
            [StringComparer]::OrdinalIgnoreCase)

        $imgRecl = [int64]0
        foreach ($row in (& docker images --format '{{.ID}}|{{.Repository}}:{{.Tag}}|{{.Size}}' 2>$null)) {
            $p = $row -split '\|'
            if ($p.Count -lt 3) { continue }
            # A container may reference an image by tag or by (short) id, so test both.
            if ($usedRefs.Contains($p[1]) -or ($usedRefs | Where-Object { $p[0].StartsWith($_) -or $_.StartsWith($p[0]) })) { continue }
            $imgRecl += (ConvertFrom-DockerSize $p[2])
        }

        if ($imgTotal -gt 0) {
            Add-Finding -Name 'docker images' -Category 'Container' -Size $imgTotal `
                -Reclaimable $imgRecl -Tier Reproducible -Target 'DockerImages' `
                -Detail 'docker image prune -a  (removes every image not backing a container)' `
                -Why 'Images that no container references, plus stopped containers. Re-pulled on next use.'
        }
    }
} else {
    Write-Verbose 'Docker daemon not reachable -- skipping container probes.'
}

# WSL2 virtual disks. These never shrink on their own: freeing bytes inside the distro
# releases nothing on the host until the image is compacted.
Write-Verbose 'Probing WSL...'
$vhdxRoots = @("$env:LOCALAPPDATA\wsl", "$env:LOCALAPPDATA\Packages") | Where-Object { Test-Path $_ }
$vhdx = @()
if ($vhdxRoots) {
    $vhdx = Get-ChildItem -Path $vhdxRoots -Recurse -Depth 4 -Filter '*.vhdx' -File -Force -ErrorAction SilentlyContinue |
        Sort-Object FullName -Unique
}
# What compaction would ACTUALLY return = allocated on the host minus used inside the
# distro. Reporting the allocated size alone makes an already-compact disk look like a
# huge pending win forever, and the plan would keep recommending an operation that stops
# WSL and Docker to reclaim nothing. Requires the distro to be running; when it cannot be
# determined, say so rather than guessing a number.
$usedInside = $null
$running = @(& wsl.exe --list --running --quiet 2>$null | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($running.Count -eq 1) {
    $df = & wsl.exe -d $running[0] -- df -B1 --output=used / 2>$null
    $val = ($df | Select-Object -Last 1)
    if ($val) { $val = $val.Trim() }
    if ($val -match '^\d+$') { $usedInside = [int64]$val }
}

# Compaction costs a WSL + Docker restart, so it has to be worth the disruption.
$compactWorthwhile = 5GB

foreach ($v in $vhdx) {
    if ($v.Length -lt 1GB) { continue }

    if ($null -ne $usedInside -and $vhdx.Count -eq 1) {
        # [int64]0, not 0: a bare literal is Int32, which selects the Int32 overload of
        # Max and overflows above ~2.1 GB -- i.e. on exactly the large gains this exists
        # to detect.
        $gain = [math]::Max([int64]0, $v.Length - $usedInside)
        if ($gain -ge $compactWorthwhile) {
            $detail = 'Never auto-shrinks. {0:N1} GB used inside, so compaction returns ~{1:N1} GB -- but free bytes INSIDE first or it reclaims only what is already free.' -f ($usedInside / 1GB), ($gain / 1GB)
            $tgt = 'WslCompact'
        } else {
            $detail = 'Already compact: {0:N1} GB used inside of {1:N1} GB allocated, so compaction would return only ~{2:N1} GB -- not worth stopping WSL and Docker for.' -f ($usedInside / 1GB), ($v.Length / 1GB), ($gain / 1GB)
            $tgt = ''
        }
    } else {
        $gain = 0
        $detail = 'Allocated size, never auto-shrinks. Could not measure usage inside (distro not running, or several distros) -- start it to size the compaction gain.'
        $tgt = ''
    }

    Add-Finding -Name "WSL disk: $($v.Directory.Name)" -Category 'VM' -Size $v.Length `
        -Reclaimable $gain -Tier Compact -Location $v.FullName -Target $tgt -Detail $detail
}

#endregion

#region package-manager caches --------------------------------------------------

function Get-StaleVenvs {
    <#
      Project virtualenvs not touched for $AgeDays that can be rebuilt from a manifest.

      Two conditions, both required. Age alone is a weak signal -- a venv untouched for
      months may belong to a project resumed tomorrow -- but the cost of being wrong is a
      `uv sync`, provided a manifest exists to sync FROM. Without one the venv is the only
      record of what was installed, and deleting it destroys that. Measured here: of nine
      venvs, the second oldest had no manifest at all.
    #>
    param([string[]]$Roots, [int]$AgeDays = 90)

    $cutoff = (Get-Date).AddDays(-$AgeDays)
    foreach ($root in ($Roots | Where-Object { $_ -and (Test-Path $_) })) {
        Get-ChildItem -LiteralPath $root -Filter 'pyvenv.cfg' -Recurse -Depth 8 -File -Force -ErrorAction SilentlyContinue |
            ForEach-Object {
                $venv = $_.Directory
                if ($venv.FullName -match '\\uv\\cache\\|\\prek\\hooks\\|\\\.cache\\pre-commit\\') { return }
                if ($venv.LastWriteTime -gt $cutoff) { return }

                # Manifest-less venvs are returned too, flagged rather than dropped. They
                # must never be deleted automatically, but silently keeping them hides a
                # decision the user is the only one able to make -- and hides the disk
                # they occupy along with it.
                $manifest = @('uv.lock', 'pyproject.toml', 'requirements.txt') |
                    Where-Object { Test-Path -LiteralPath (Join-Path $venv.Parent.FullName $_) } |
                    Select-Object -First 1

                [pscustomobject]@{
                    Path     = $venv.FullName
                    AgeDays  = [int]((Get-Date) - $venv.LastWriteTime).TotalDays
                    Manifest = [string]$manifest
                    Bytes    = Get-FastSize $venv.FullName
                }
            }
    }
}

function Get-UnlockedSize {
    <#
      Size of the top-level entries under $Path that nothing currently holds open.

      Probes each entry by opening files with FileShare.None -- the same condition that
      makes Remove-Item fail -- and stops at the first locked file, since one is enough to
      disqualify the entry. The probe is capped per entry: a lock is almost always taken
      on a file the owning process opened early (a log, a database, a socket file), so
      reading the whole tree buys accuracy that does not change the verdict.
    #>
    param([Parameter(Mandatory)][string]$Path, [string[]]$Exclude = @(), [int]$ProbeLimit = 40)

    if (-not (Test-Path -LiteralPath $Path)) { return [int64]0 }
    $total = [int64]0

    foreach ($entry in (Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) {
        if ($Exclude -contains $entry.Name) { continue }

        $files = if ($entry.PSIsContainer) {
            @(Get-ChildItem -LiteralPath $entry.FullName -Recurse -File -Force -ErrorAction SilentlyContinue |
                    Select-Object -First $ProbeLimit)
        } else { @($entry) }

        $locked = $false
        foreach ($f in $files) {
            try { [System.IO.File]::Open($f.FullName, 'Open', 'Read', 'None').Dispose() }
            catch { $locked = $true; break }
        }
        if ($locked) { continue }

        $total += if ($entry.PSIsContainer) { Get-FastSize $entry.FullName } else { $entry.Length }
    }
    return $total
}

function Get-NpxTreeInUse {
    <#
      The npm-cache\_npx trees a running process is executing from, keyed by tree name,
      with the holder as the value. Duplicated verbatim in Invoke-DiskReclaim.ps1 -- the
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

$catalog = @(
    # uv is python-uv-doctor's: these three are sized here and handed over as one
    # delegation item, never reclaimed by this skill. G = 'UvDoctor' is a marker, not an
    # Invoke-DiskReclaim target -- the plan builder routes it to the doctor instead.
    @{ N = 'uv cache (archive)'; P = "$env:LOCALAPPDATA\uv\cache\archive-v0"; T = 'Regenerable'; G = 'UvDoctor'
        # Reclaimable 0, deliberately. What prune frees is the entries no venv still links
        # to, and the folder size does not tell you that. Two measurements here: 38.4 GiB
        # of files unlinked for 8.2 GB returned, then 2.77 GB reported for 0 returned once
        # every survivor was still referenced. Quoting the size caused both bad forecasts.
        R = { [int64]0 }
        D = 'Hardlinked into project .venv dirs; the yield is whatever is no longer linked. Owned by python-uv-doctor'
        W = 'Hardlinked into live .venv dirs, so the size is NOT the yield: measured once at 38.4 GiB of files unlinked for 8.2 GB actually returned, and again at 2.77 GB reported for nothing at all, because every surviving entry was still referenced. Delete stale .venv dirs first (StaleVenvs); python-uv-doctor then prunes what they released.' }
    @{ N = 'uv cache (leaked builds)'; P = "$env:LOCALAPPDATA\uv\cache\builds-v0"; T = 'Regenerable'; G = 'UvDoctor'
        D = 'Abandoned .tmp* build environments; `uv cache prune` does NOT remove them. Owned by python-uv-doctor'
        W = 'Build environments left behind by interrupted builds, each holding a full interpreter. `uv cache prune` leaves every one in place -- they are not cache entries -- so python-uv-doctor deletes them itself, but only those older than an hour with no process running from them. Not hardlinked, so the reclaim is real.' }
    @{ N = 'uv managed runtimes'; P = "$env:APPDATA\uv\python"; T = 'Reproducible'; G = 'UvDoctor'; R = { [int64]0 }
        D = 'Do NOT delete -- venvs point at these. Owned by python-uv-doctor'
        W = 'Runtimes that project venvs and uv tools run on. python-uv-doctor upgrades the minors still in use, uninstalls the ones nothing uses, and names the command that moves a uv tool off an old one; an upgrade downloads a fresh runtime (~80 MB), so expect no space back from it.' }
    @{ N = 'pip cache'; P = "$env:LOCALAPPDATA\pip\cache"; T = 'Regenerable'; G = 'PipCache'; D = 'pip cache purge' }
    # _cacache only: `npm cache clean` clears that and nothing else. Pointing at the
    # parent counted _npx and _logs as reclaimable, so the forecast promised bytes the
    # command was never going to touch -- measured at 0.43 GB promised, 0 delivered.
    @{ N = 'npm cache'; P = "$env:LOCALAPPDATA\npm-cache\_cacache"; T = 'Regenerable'; G = 'NpmCache'; D = 'npm cache clean --force'
        W = 'Re-downloaded on the next install.' }
    # Only the trees no running process executes from: the target skips a live one rather
    # than breaking the npx-launched MCP server behind it, so the forecast must too.
    @{ N = 'npx package cache'; P = "$env:LOCALAPPDATA\npm-cache\_npx"; T = 'Regenerable'; G = 'NpxCache'
        D ='One tree per npx invocation; `npm cache clean` does not touch it'
        W = 'A separate package tree for every distinct npx invocation ever run. Untouched by `npm cache clean`, so it only grows; each tree is re-fetched on demand. Trees a running process executes from (an npx-launched MCP server, a dev tool) are skipped, not forced, and are left out of the figure.'
        R = {
            $inUse = Get-NpxTreeInUse
            $free = [int64]0
            foreach ($d in (Get-ChildItem -LiteralPath "$env:LOCALAPPDATA\npm-cache\_npx" -Directory -Force -ErrorAction SilentlyContinue)) {
                if (-not $inUse.ContainsKey($d.Name)) { $free += [int64](Get-FastSize $d.FullName) }
            }
            $free
        } }
    @{ N = 'pnpm store'; P = "$env:LOCALAPPDATA\pnpm\store"; T = 'Regenerable'; G = 'PnpmStore'; D = 'pnpm store prune (hardlinked into node_modules)' }
    @{ N = 'yarn cache'; P = "$env:LOCALAPPDATA\Yarn\Cache"; T = 'Regenerable'; M = 'yarn cache clean'; A = $true; D = 'yarn cache clean' }
    @{ N = 'cargo registry'; P = "$env:USERPROFILE\.cargo\registry"; T = 'Regenerable'; G = 'CargoCache'; D = 'Delete cache/ and src/. Never touch ~/.cargo/bin -- that is the toolchain.' }
    @{ N = 'cargo git checkouts'; P = "$env:USERPROFILE\.cargo\git"; T = 'Regenerable'; G = 'CargoCache'; D = 'Delete checkouts/' }
    @{ N = 'go module cache'; P = "$env:USERPROFILE\go\pkg\mod"; T = 'Regenerable'; G = 'GoCache'; D = 'go clean -modcache (files are read-only; rm fails partway)' }
    @{ N = 'go build cache'; P = "$env:LOCALAPPDATA\go-build"; T = 'Regenerable'; G = 'GoCache'; D = 'go clean -cache' }
    @{ N = 'Gradle caches'; P = "$env:USERPROFILE\.gradle\caches"; T = 'Regenerable'; G = 'GradleCache'; D = 'gradle --stop first, then delete' }
    @{ N = 'Maven repository'; P = "$env:USERPROFILE\.m2\repository"; T = 'Regenerable'; G = 'MavenCache'; D = 'Slow to rebuild; keep settings.xml' }
    @{ N = 'NuGet packages'; P = "$env:USERPROFILE\.nuget\packages"; T = 'Regenerable'; G = 'NuGetCache'; D = 'dotnet nuget locals all --clear' }
    @{ N = 'Playwright browsers'; P = "$env:LOCALAPPDATA\ms-playwright"; T = 'Regenerable'; M = 'npx playwright uninstall --all'; A = $true; D ='One browser build per version ever installed' }
    @{ N = 'Puppeteer browsers'; P = "$env:USERPROFILE\.cache\puppeteer"; T = 'Regenerable'; M = "Remove-Item '$env:USERPROFILE\.cache\puppeteer' -Recurse -Force"; A = $true; D ='One browser build per version ever installed' }
    @{ N = 'prek hook envs'; P = "$env:LOCALAPPDATA\prek"; T = 'Regenerable'; G = 'HookEnvs'
        D = 'One env per hook repo per revision, never GC-ed. Patch the runtime BEFORE deleting or they rebuild vulnerable.' }
    @{ N = 'pre-commit hook envs'; P = "$env:USERPROFILE\.cache\pre-commit"; T = 'Regenerable'; G = 'HookEnvs'; D = 'pre-commit clean && pre-commit gc' }
    # R = precise reclaimable. These targets delete a SUBSET of their directory, so the
    # folder size wildly overstates the win -- reporting it broke this skill's own first
    # rule and produced a 1.45 GB forecast against a real yield of nearly zero.
    @{ N = 'VS Code extensions'; P = "$env:USERPROFILE\.vscode\extensions"; T = 'Reproducible'; G = 'VSCodeExtensions'; D = 'Superseded versions accumulate; the newest of each is kept'
        W = 'Old versions left behind by extension updates. The newest of each is always kept, and a version currently in use is skipped.'
        R = {
            $rx = '^(?<id>.+?)-(?<ver>\d+(\.\d+)*)(?<plat>-.+)?$'
            $sum = [int64]0
            Get-ChildItem -LiteralPath "$env:USERPROFILE\.vscode\extensions" -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match $rx } |
                Group-Object { [regex]::Match($_.Name, $rx).Groups['id'].Value } |
                Where-Object Count -gt 1 | ForEach-Object {
                    $ranked = $_.Group | Sort-Object { [version]([regex]::Match($_.Name, $rx).Groups['ver'].Value) } -Descending
                    foreach ($old in ($ranked | Select-Object -Skip 1)) { $sum += (Get-FastSize $old.FullName) }
                }
            $sum
        } }
    @{ N = 'VS Code workspace state'; P = "$env:APPDATA\Code\User\workspaceStorage"; T = 'Regenerable'; G = 'VSCodeWorkspaceState'; D = 'Per-workspace caches for workspaces long gone'
        W = 'Caches for workspace folders that no longer exist. Live and remote workspaces are left alone.'
        R = {
            $sum = [int64]0
            foreach ($d in (Get-ChildItem -LiteralPath "$env:APPDATA\Code\User\workspaceStorage" -Directory -ErrorAction SilentlyContinue)) {
                $meta = Join-Path $d.FullName 'workspace.json'
                if (-not (Test-Path -LiteralPath $meta)) { continue }
                try { $j = Get-Content $meta -Raw | ConvertFrom-Json } catch { continue }
                $uri = $j.folder; if (-not $uri) { $uri = $j.workspace }
                if (-not $uri -or $uri -notmatch '^file:///') { continue }
                $p = [Uri]::UnescapeDataString(($uri -replace '^file:///', '')) -replace '/', '\'
                if (-not (Test-Path -LiteralPath $p)) { $sum += (Get-FastSize $d.FullName) }
            }
            $sum
        } }
    @{ N = 'JetBrains caches'; P = "$env:LOCALAPPDATA\JetBrains"; T = 'Regenerable'; M = "Remove-Item '$env:LOCALAPPDATA\JetBrains\*\caches' -Recurse -Force"; D = 'Indexes and logs; rebuilt on next open'
        B = 'An open JetBrains IDE holds its caches locked, so the delete fails partway. Close every one first.' }
    @{ N = 'Teams cache'; P = "$env:APPDATA\Microsoft\Teams"; T = 'Regenerable'; M = 'Quit Teams, then clear the Cache / tmp subfolders'
        B = 'Teams has to be quit by hand first, and which subfolders exist differs between Teams versions.'
        D ='Quit Teams first, then clear Cache/tmp subfolders' }
    # Only the entries that are not currently locked. %TEMP% on a working machine is
    # mostly held open by running processes -- measured at 41 of 43 entries locked, so the
    # folder size promised 0.34 GB against a real yield of nothing. The target skips
    # locked entries rather than forcing them, so the forecast must skip them too.
    @{ N = 'user TEMP'; P = "$env:TEMP"; T = 'Regenerable'; G = 'OsTemp'; D = 'Files held open by running processes will refuse -- skip, do not force'
        W = 'Only the entries no process currently holds open; the rest are skipped rather than forced, and live agent session state is excluded. The figure moves between runs as processes come and go.'
        R = { Get-UnlockedSize -Path $env:TEMP -Exclude @('claude') } }
    @{ N = 'Windows TEMP'; P = 'C:\Windows\Temp'; T = 'Regenerable'; G = 'OsTemp'; E = $true; D = 'Needs elevation' }
    @{ N = 'crash dumps'; P = "$env:LOCALAPPDATA\CrashDumps"; T = 'Regenerable'; G = 'CrashDumps'; D = 'A full memory dump is RAM-sized' }
    @{ N = 'Delivery Optimization'; P = 'C:\Windows\SoftwareDistribution\Download'; T = 'Regenerable'; G = 'DeliveryOptimization'; E = $true; D = 'Windows Update payloads; stop wuauserv before clearing' }
    @{ N = 'Windows.old'; P = 'C:\Windows.old'; T = 'Reproducible'; M = 'Storage Sense, or cleanmgr -> "Previous Windows installation(s)"'
        B = 'Owned by TrustedInstaller, so a plain delete fails; only the Windows cleanup UI removes it.'
        D ='Removing forfeits rollback to the previous build. Auto-expires after 10 days.' }
    @{ N = 'Downloads'; P = "$env:USERPROFILE\Downloads"; T = 'ReportOnly'; D = 'Reported only -- often the only copy of something' }
)

$catCount = $catalog.Count
$i = 0
foreach ($t in $catalog) {
    $i++
    Write-Progress -Activity 'Sizing reclaim targets' -Status $t.N -PercentComplete (100 * $i / $catCount)
    $sz = Get-FastSize $t.P
    if ($null -eq $sz -or $sz -eq 0) { continue }
    $recl = if ($t.R) { [int64](& $t.R) } elseif ($t.T -eq 'ReportOnly') { 0 } else { $sz }
    Add-Finding -Name $t.N -Category 'Cache' -Size $sz -Reclaimable $recl -Tier $t.T `
        -Detail $t.D -Location $t.P -Target ([string]$t.G) -Manual ([string]$t.M) -Why ([string]$t.W) `
        -AutoRunnable ([bool]$t.A) -Blocker ([string]$t.B)
}
Write-Progress -Activity 'Sizing reclaim targets' -Completed

#endregion

#region optional application components -----------------------------------------

# A PostgreSQL install bundles pgAdmin 4 as an optional component. It is usually the
# largest part of the install by far and ships its own CPython, so on a machine that
# keeps the package only for its psql client it is both dead weight and a standing
# endpoint-scanner finding.
foreach ($pg in (Get-ChildItem 'C:\Program Files\PostgreSQL' -Directory -ErrorAction SilentlyContinue)) {
    $pgAdmin = Join-Path $pg.FullName 'pgAdmin 4'
    $sz = Get-FastSize $pgAdmin
    if ($sz) {
        Add-Finding -Name "pgAdmin 4 (PostgreSQL $($pg.Name))" -Category 'App' -Size $sz `
            -Tier Reproducible -Location $pgAdmin `
            -Manual ("Start-Process '{0}\uninstall-postgresql.exe' -ArgumentList '--mode','unattended' -Wait; winget install --id PostgreSQL.PostgreSQL.{1} --override `"--mode unattended --unattendedmodeui none --disable-components server,pgAdmin,stackbuilder`"" -f $pg.FullName, $pg.Name) `
            -Blocker 'Needs an elevated shell, and the machine PATH entry for bin\ must be checked afterwards (the tools-only installer does not add it).' `
            -Detail 'Reinstall as command-line tools only; the uninstaller''s "Individual components" page removed psql instead of pgAdmin. Recipe: references/satellite-python.md.' `
            -Why 'An optional component, and usually the largest part of the install. Worth removing only if you keep PostgreSQL for its psql client and run neither the native server nor pgAdmin. Do not use the uninstaller''s "Individual components" page -- a measured run removed psql and kept pgAdmin. Reinstall as command-line tools only (this command keeps data\, the old cluster), then confirm psql --version in a new shell.'
    }
}

#endregion

#region recycle bin -------------------------------------------------------------

try {
    $shell = New-Object -ComObject Shell.Application
    $bin = $shell.NameSpace(0x0A)
    if ($bin) {
        $binSize = ($bin.Items() | Measure-Object -Property Size -Sum).Sum
        if ($binSize -gt 0) {
            Add-Finding -Name 'Recycle Bin' -Category 'OS' -Size $binSize -Tier Reproducible `
                -Detail 'Irreversible past this point. Clear-RecycleBin -Force'
        }
    }
} catch { Write-Verbose "Recycle Bin probe failed: $_" }

#endregion

#region project sweep -----------------------------------------------------------

if ($IncludeProjectSweep) {
    if (-not $ProjectRoot) { $ProjectRoot = Get-ClaudeSourceRoot }

    $patterns = @($BuildOutputNames) + '.venv'
    foreach ($root in ($ProjectRoot | Where-Object { Test-Path $_ })) {
        Write-Verbose "Sweeping $root..."
        # Depth-limited: build output lives near the project root, and an unbounded walk
        # would descend into the very node_modules trees being measured.
        $dirs = @(Get-ChildItem -LiteralPath $root -Directory -Recurse -Depth 3 -Force -ErrorAction SilentlyContinue |
            Where-Object { $patterns -contains $_.Name })
        # Agent worktrees (<repo>/.claude/worktrees/<name>/) sit one level below that depth
        # limit from a source root, and each holds a full cold build: three Rust worktrees
        # held ~18 GB that the depth-limited walk never saw (observed 2026-10-15).
        # Literal paths, no wildcard: `Get-ChildItem -Path <x>/*/.claude/worktrees` lists the
        # matched folder itself, not the worktrees inside it.
        $repos = @(Get-Item -LiteralPath $root -Force) + @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)
        $wtRoots = $repos | ForEach-Object { Join-Path $_.FullName '.claude/worktrees' } | Where-Object { Test-Path -LiteralPath $_ }
        foreach ($wtRoot in $wtRoots) {
            $dirs += @(Get-ChildItem -LiteralPath $wtRoot -Directory -Force -ErrorAction SilentlyContinue |
                ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory -Force -ErrorAction SilentlyContinue } |
                Where-Object { $patterns -contains $_.Name })
        }
        $dirs = @($dirs | Sort-Object FullName -Unique)
        foreach ($d in $dirs) {
            $sz = Get-FastSize $d.FullName
            if ($sz -lt ($MinMB * 1MB)) { continue }
            # .venv stays a plain finding: venvs are the StaleVenvs / SelectedVenvs targets'
            # business, which check for a manifest and the uv-cache ordering.
            $refusal = if ($d.Name -ne '.venv') { Get-BuildOutputRefusal $d.FullName }
            $offer = $d.Name -ne '.venv' -and -not $refusal
            Add-Finding -Name "$($d.Name) -- $(Split-Path $d.Parent.FullName -Leaf)" -Category 'Project' `
                -Size $sz -Tier $(if ($offer) { 'Regenerable' } else { 'ReportOnly' }) -Location $d.FullName `
                -Reclaimable $(if ($offer) { $sz } else { 0 }) `
                -PlanKind $(if ($offer) { 'BuildOutput' } else { '' }) `
                -Detail $(if ($refusal) { "Not offered: $refusal" } else { 'Build output; restored by the project''s own install/build command' })
        }
    }
}

#endregion

#region stray project copies ----------------------------------------------------

<#
  A project folder with no .git beside a same-named git repo under another source root --
  a copy left behind by a move between hosts (GitLab -> GitHub), an unpacked archive, a
  pre-git prototype. Its build output is refused above, because outside a work tree
  nothing says what is source; the copy as a whole is the real reclaim.

  But nothing records what is in it either, so before it is offered every file is
  compared against the twin: identical to the twin's working tree, content stored
  somewhere in the twin's history (git hash-object + cat-file -e, with the twin's clean
  filters so CRLF does not hide a match), or nowhere in git. Measured on the first one
  found: a pre-git prototype whose 78 changed or extra files -- older sources, PDFs,
  OAuth client secrets -- were in neither, so "the project lives in the other repo" would
  have deleted the only copy of all of them.
#>
function Compare-StrayCopy {
    param([string]$Stray, [string]$Twin)
    $skip = @($BuildOutputNames) + '.venv', '.git'
    $same = 0; $inHistory = 0; $nowhere = [System.Collections.Generic.List[object]]::new()
    $stack = [System.Collections.Stack]::new(); $stack.Push((Get-Item -LiteralPath $Stray -Force))
    while ($stack.Count) {
        foreach ($c in (Get-ChildItem -LiteralPath $stack.Pop().FullName -Force -ErrorAction SilentlyContinue)) {
            if ($c.LinkType) { continue }
            if ($c.PSIsContainer) { if ($skip -notcontains $c.Name) { $stack.Push($c) }; continue }
            $rel = [IO.Path]::GetRelativePath($Stray, $c.FullName)
            $t = Join-Path $Twin $rel
            if ((Test-Path -LiteralPath $t -PathType Leaf) -and
                (Get-FileHash -LiteralPath $c.FullName).Hash -eq (Get-FileHash -LiteralPath $t).Hash) { $same++; continue }
            $found = $false
            foreach ($a in @(@('--no-filters'), @("--path=$($rel -replace '\\', '/')"))) {
                $h = & git -C $Twin -c core.fsmonitor=false hash-object @a -- $c.FullName 2>$null
                if ($h) { $null = & git -C $Twin cat-file -e "$h^{blob}" 2>$null; if ($LASTEXITCODE -eq 0) { $found = $true; break } }
            }
            if ($found) { $inHistory++ } else { $nowhere.Add([pscustomobject]@{ Rel = $rel; Bytes = $c.Length; Modified = $c.LastWriteTime }) }
        }
    }
    [pscustomobject]@{ Same = $same; InHistory = $inHistory; Nowhere = $nowhere }
}

function Get-LiveRemote {
    <#
      The first remote of a repo that actually answers, as "name url", or $null. A same-
      named local repo shows only that a twin exists; a remote that answers shows the
      project is kept somewhere off this machine. Non-interactive (no credential prompt,
      ssh in BatchMode) and https/ssh only, so a remote cannot run a helper or reach a
      share. Reachability, not completeness: the twin may still hold unpushed work.
    #>
    param([string]$Repo)
    $env:GIT_TERMINAL_PROMPT = '0'
    if (-not $env:GIT_SSH_COMMAND) { $env:GIT_SSH_COMMAND = 'ssh -o BatchMode=yes -o ConnectTimeout=10' }
    foreach ($name in (& git -C $Repo -c core.fsmonitor=false remote 2>$null)) {
        $url = & git -C $Repo remote get-url $name 2>$null
        $null = & git -C $Repo -c core.fsmonitor=false -c protocol.allow=never -c protocol.https.allow=always -c protocol.ssh.allow=always `
            ls-remote --heads $name 2>$null
        if ($LASTEXITCODE -eq 0) { return "$name $url" }
    }
    return $null
}

if ($IncludeProjectSweep) {
    $roots = @($ProjectRoot | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { (Get-Item -LiteralPath $_).FullName })
    foreach ($dir in ($roots | ForEach-Object { Get-ChildItem -LiteralPath $_ -Directory -Force -ErrorAction SilentlyContinue })) {
        $twin = Get-StrayCopyTwin -Path $dir.FullName -Roots $roots
        if (-not $twin) { continue }
        $sz = Get-FastSize $dir.FullName
        $ev = Compare-StrayCopy -Stray $dir.FullName -Twin $twin
        $n = $ev.Nowhere.Count
        $secret = @($ev.Nowhere | Where-Object { (Split-Path $_.Rel -Leaf) -match '(?i)^(client_secret.*\.json|token\.json|credentials.*\.json|\.env(\..*)?|.*\.(pem|key|pfx|p12))$' })
        $newest = if ($n) { ($ev.Nowhere | Measure-Object Modified -Maximum).Maximum } else { $null }
        $sample = ($ev.Nowhere | Sort-Object Bytes -Descending | Select-Object -First 8 | ForEach-Object { $_.Rel }) -join ', '
        $live = Get-LiveRemote $twin
        $remoteNote = if ($live) { " The twin's remote answers ($live), so the project is kept off this machine." }
                      else { " CAUTION: none of the twin's remotes answers, so the twin may be the only other copy -- check it before deleting this one." }
        $why = if ($n) {
            ('No .git, while {0} is a git repo of the same name. Of its files, {1} match the twin and {2} are in its history, but {3} ({4:N1} MB, newest {5:yyyy-MM-dd}) exist nowhere in git -- deleting the copy loses them. Largest: {6}.{7} Look before ticking; copy out anything worth keeping first.' -f
                $twin, $ev.Same, $ev.InHistory, $n, (($ev.Nowhere | Measure-Object Bytes -Sum).Sum / 1MB), $newest, $sample,
                $(if ($secret) { ' Includes credentials (' + (($secret | ForEach-Object { Split-Path $_.Rel -Leaf }) -join ', ') + '): revoke them if they are live, whatever you decide.' } else { '' }))
        } else {
            ('No .git, while {0} is a git repo of the same name, and every file outside build output matches the twin ({1}) or is in its history ({2}). Nothing is lost by deleting it.' -f $twin, $ev.Same, $ev.InHistory)
        }
        $why += $remoteNote
        Add-Finding -Name "stray copy of $(Split-Path $twin -Leaf): $($dir.FullName)" -Category 'Project' -Size $sz `
            -Tier $(if ($n) { 'StateBearing' } else { 'Reproducible' }) -Location $dir.FullName -NeedsDecision $true -PlanKind 'Decision' `
            -Manual ("& '{0}' -Confirm:`$false -Target SelectedStrayCopies -StrayPath '{1}'" -f (Join-Path $PSScriptRoot 'Invoke-DiskReclaim.ps1'), $dir.FullName) `
            -Blocker $(if ($n) { "Irreversible: $n file(s) exist nowhere in git." } else { 'Only you can confirm the twin is the copy you keep.' }) `
            -Detail ('git twin {0} ({1}); {2} file(s) nowhere in git' -f $twin, $(if ($live) { 'remote live' } else { 'NO live remote' }), $n) -Why $why
    }
}

#endregion

#region stale project virtualenvs -----------------------------------------------

# The lever for the uv cache. Its archive entries are hardlinked into every venv that
# uses them, so pruning while the venvs live frees nothing -- deleting these is what
# releases the shared bytes for the prune python-uv-doctor runs afterwards.
# Resolved here rather than relying on the optional project sweep, which runs later and
# only under -IncludeProjectSweep -- this finding must not depend on that switch.
if (-not $ProjectRoot) { $ProjectRoot = Get-ClaudeSourceRoot }
$allStale = @(Get-StaleVenvs -Roots $ProjectRoot -AgeDays $VenvAgeDays)
$staleVenvs = @($allStale | Where-Object Manifest)
$noManifest = @($allStale | Where-Object { -not $_.Manifest })

# One finding per manifest-less venv, so each becomes its own question rather than a
# footnote on a batch the user is being asked to approve. Deleting one is irreversible:
# nothing records what was installed, so it cannot be rebuilt -- but neither should it sit
# there unmentioned, which is what "skip it silently" amounts to.
foreach ($v in $noManifest) {
    Add-Finding -Name ("virtualenv with no manifest: {0}" -f (Split-Path $v.Path -Parent | Split-Path -Leaf)) `
        -Category 'Cache' -Size $v.Bytes -Reclaimable 0 -Tier ReportOnly -NeedsDecision $true -PlanKind 'Decision' `
        -Location $v.Path -Manual ("& '{0}' -Confirm:`$false -Target SelectedVenvs -VenvPath '{1}'" -f (Join-Path $PSScriptRoot 'Invoke-DiskReclaim.ps1'), $v.Path) `
        -Blocker 'Irreversible, and nothing records what was installed -- only you can say whether it still matters.' `
        -Detail ("Untouched for {0} days, and nothing to rebuild it from" -f $v.AgeDays) `
        -Why ('Untouched for {0} days, but there is no uv.lock, pyproject.toml or requirements.txt beside it, so nothing records what was installed and no command can recreate it. Deleting it is irreversible. Keep it if the environment still matters; otherwise remove it and reclaim {1:N0} MB. Recreating it later means reinstalling by hand.' -f $v.AgeDays, ($v.Bytes / 1MB))
}

if ($staleVenvs) {
    $vBytes = ($staleVenvs | Measure-Object Bytes -Sum).Sum
    $vDrives = @($staleVenvs | ForEach-Object { (Split-Path $_.Path -Qualifier).ToUpper() } | Select-Object -Unique)

    # Whether deleting these unlocks cache bytes depends on the volume. uv hardlinks a
    # venv to its cache entry only when both sit on the same drive; across volumes it
    # copies, so the venv holds no link and pruning gains nothing from its removal.
    # Verified here by hardlink count: a project venv on W: against a cache on C: had a
    # single link, i.e. no shared storage with the cache at all.
    $cacheDrive = (Split-Path (Join-Path $env:LOCALAPPDATA 'uv\cache') -Qualifier).ToUpper()
    $sameVolume = ($vDrives.Count -eq 1 -and $vDrives[0] -eq $cacheDrive)
    $pairNote = if ($sameVolume) {
        'They share storage with the uv cache on this volume: deleting the venv only drops one of the two links, and the bytes come back when python-uv-doctor prunes the cache afterwards.'
    } else {
        ('They sit on {0} while the uv cache is on {1}. Hardlinks cannot cross volumes, so these hold no cache links -- the space returns on {0} immediately, and a later cache prune gains nothing from this.' -f ($vDrives -join '/'), $cacheDrive)
    }
    # The Why string is single-quoted: a backtick before u/n/t/e is an escape sequence in
    # a double-quoted string, so "`uv sync`" fails to parse as an invalid Unicode escape.
    # Note also that a comment cannot sit inside a backtick continuation -- it terminates
    # the statement, and the next argument is then read as a command of its own.
    Add-Finding -Name 'stale project virtualenvs' -Category 'Cache' -Size $vBytes -Reclaimable $vBytes `
        -Tier Reproducible -Target 'StaleVenvs' -Drive ($vDrives -join '/') `
        -Location ("{0} venv(s) on {1}, oldest {2} days" -f $staleVenvs.Count, ($vDrives -join '/'), ($staleVenvs | Measure-Object AgeDays -Maximum).Maximum) `
        -Detail ("{0} venv(s) untouched for {1}+ days, each rebuildable from its manifest" -f $staleVenvs.Count, $VenvAgeDays) `
        -Why ('{0} virtualenv(s) untouched for {1}+ days, every one rebuildable with "uv sync" from the manifest beside it. Venvs without a manifest are listed separately -- they are the only record of what was installed. {2}' -f $staleVenvs.Count, $VenvAgeDays, $pairNote)
}

#endregion

#region hygiene advisories ------------------------------------------------------

# Zero bytes to reclaim, so these cannot compete in a ranking sorted by size -- but they
# are what stops the bytes coming back. Reported on the main path deliberately: the run
# that recovers the gigabytes is the one that would otherwise never surface them.

# pip installs into the global environment whenever no venv is active. The guard turns
# that into an error instead of silent accumulation. It can be set as an environment
# variable or in pip.ini, so check every location before claiming it is missing. Setting
# it is python-uv-doctor's job; this only reports it and hands it over.
$pipGuard = $false
$guardVia = ''
foreach ($scope in 'User', 'Machine') {
    if ([Environment]::GetEnvironmentVariable('PIP_REQUIRE_VIRTUALENV', $scope)) {
        $pipGuard = $true; $guardVia = "environment variable ($scope)"; break
    }
}
if (-not $pipGuard) {
    foreach ($ini in "$env:APPDATA\pip\pip.ini", 'C:\ProgramData\pip\pip.ini') {
        if ((Test-Path -LiteralPath $ini) -and
            (Select-String -LiteralPath $ini -Pattern '^\s*require-virtualenv\s*=\s*(true|yes|1)' -Quiet)) {
            $pipGuard = $true; $guardVia = $ini; break
        }
    }
}

if ($pipGuard) {
    Add-Finding -Name 'pip global-install guard' -Category 'Hygiene' -Tier Advisory -Status Satisfied `
        -Location $guardVia -Detail ('Set via {0} -- a bare `pip install` outside a venv is blocked.' -f $guardVia)
} else {
    Add-Finding -Name 'pip global-install guard' -Category 'Hygiene' -Tier Advisory -Status Missing `
        -Detail 'NOT set: a bare `pip install` outside a venv silently fills the global site-packages. python-uv-doctor sets it (step 1, Guard).' `
        -Why 'PIP_REQUIRE_VIRTUALENV is not set, so a bare `pip install` outside a venv silently fills the global site-packages; python-uv-doctor sets it.'
}

#endregion

#region largest folders (unknown unknowns) --------------------------------------

# Catches space the catalog does not know about. Sizes each child once, at a fixed
# depth -- not once per nesting level, which is what makes the naive recursive version
# quadratic and unusable on a large tree.
$topFolderReport = @()
if ($TopFolders) {
    if (Test-Path -LiteralPath $TopFoldersRoot) {
        $children = Get-ChildItem -LiteralPath $TopFoldersRoot -Directory -Force -ErrorAction SilentlyContinue
        $n = 0
        $topFolderReport = foreach ($c in $children) {
            $n++
            Write-Progress -Activity 'Sizing largest folders' -Status $c.Name -PercentComplete (100 * $n / [math]::Max($children.Count, 1))
            $sz = Get-FastSize $c.FullName
            if ($sz -ge ($MinMB * 1MB)) {
                [pscustomobject]@{ SizeGB = [math]::Round($sz / 1GB, 2); Folder = $c.FullName }
            }
        }
        Write-Progress -Activity 'Sizing largest folders' -Completed
        $topFolderReport = $topFolderReport | Sort-Object SizeGB -Descending | Select-Object -First 25
    } else {
        Write-Warning "TopFoldersRoot not found: $TopFoldersRoot"
    }
}

#endregion

#region report ------------------------------------------------------------------

# Advisories carry no bytes, so they must bypass the size filter entirely -- otherwise
# the very thing that prevents recurrence is the first thing dropped from the report.
$advisories = @($script:Findings | Where-Object Tier -eq 'Advisory')
$report = $script:Findings |
    Where-Object { $_.Tier -ne 'Advisory' -and ($_.SizeBytes -ge ($MinMB * 1MB) -or $_.NeedsDecision) } |
    Sort-Object -Property @{Expression = 'ReclaimByte'; Descending = $true },
                          @{Expression = 'SizeBytes'; Descending = $true }

# --- the action plan, built as DATA ------------------------------------------------
# Built before any rendering so the console view and -Json emit the same plan. Each
# item's Command is fully self-contained (absolute path, no variables), because a
# consumer may present these one at a time -- as separate copyable blocks in a chat, for
# instance -- where a command that depends on an earlier `$reclaim = ...` line silently
# fails. The console view shortens them again for width.
$invoke = Join-Path $PSScriptRoot 'Invoke-DiskReclaim.ps1'
# The sibling skill that owns everything uv. Resolved to an absolute path so the plan
# command stands alone; the skills ship side by side in the same plugin.
$doctorScript = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\python-uv-doctor\scripts\Repair-PythonUv.ps1'))
$auditScript = Join-Path $PSScriptRoot 'Audit-PythonInstalls.ps1'
$insideVm = @('BuildxCache', 'DockerImages', 'DockerAnonVolumes')

$targeted = $report | Where-Object { $_.Target -and $_.Target -ne 'UvDoctor' }
$uvFindings = @($report | Where-Object Target -eq 'UvDoctor')

$targetLabel = @{
    PipCache             = 'pip cache'
    NpmCache             = 'npm cache'
    NpxCache             = 'npx package trees not in use'
    PnpmStore            = 'pnpm store'
    NuGetCache           = 'NuGet packages'
    GoCache              = 'Go module and build caches'
    CargoCache           = 'cargo registry and git checkouts'
    GradleCache          = 'Gradle caches'
    MavenCache           = 'Maven repository'
    HookEnvs             = 'prek / pre-commit hook environments'
    VSCodeExtensions     = 'superseded VS Code extension versions'
    VSCodeWorkspaceState = 'VS Code state for deleted workspaces'
    OsTemp               = 'temp folders'
    CrashDumps           = 'crash dumps'
    DeliveryOptimization = 'Windows Update download cache'
    BuildxCache          = 'buildx builder cache'
    DockerImages         = 'unused Docker images and stopped containers'
    DockerAnonVolumes    = 'unreferenced anonymous Docker volumes'
    WslCompact           = 'WSL2 disk image'
}

function Join-Sentence {
    # Catalog notes are often fragments; terminate one before appending the next.
    param([string]$A, [string]$B)
    if (-not $A) { return $B }
    if ($A -notmatch '[.!?]$') { $A += '.' }
    return "$A $B"
}

# The plan is split by WHO CAN EXECUTE IT, not by what kind of thing it is. Anything an
# agent can run unattended should be offered as one batch with an expected total, not as
# a list of commands to copy; anything needing elevation, an interactive installer, or a
# human's timing must be handed over with its command and the reason it is blocked.
# Mixing the two is what made the earlier plan unusable: it asked the reader to work out,
# per line, whether it was something to run or something to delegate.
$manualBlocker = @{
    WslCompact           = 'Needs an elevated shell for diskpart, and stops WSL and the Docker daemon while it runs.'
    ComponentStore       = 'Needs an elevated shell.'
    DeliveryOptimization = 'Needs an elevated shell.'
    DockerAnonVolumes    = 'A volume can hold the only copy of development data, so each one needs a human decision.'
    RecycleBin           = 'Irreversible once emptied.'
}
$planItems = [System.Collections.Generic.List[object]]::new()

foreach ($g in (@($targeted | Group-Object Target) | Sort-Object { -(($_.Group | Measure-Object ReclaimByte -Sum).Sum) })) {
    $sum = ($g.Group | Measure-Object ReclaimByte -Sum).Sum
    $top = $g.Group | Sort-Object ReclaimByte -Descending | Select-Object -First 1
    $why = $top.Why
    if ($insideVm -contains $g.Name) {
        $why = Join-Sentence $why "This lives inside the WSL2 disk image, so it frees room for containers but returns nothing to $($drives[0].Drive) until that image is compacted."
    }
    if ($g.Name -eq 'WslCompact') { $why = Join-Sentence $why 'Needs an ELEVATED shell, and stops WSL and Docker while it runs.' }
    if ($why -notmatch '[.!?]$') { $why += '.' }

    $blocked = $manualBlocker.ContainsKey($g.Name)
    $planItems.Add([pscustomobject]@{
            Kind     = 'Reclaim'
            Auto     = (-not $blocked)
            Blocker  = $(if ($blocked) { $manualBlocker[$g.Name] } else { '' })
            InsideVm = ($insideVm -contains $g.Name)
            # Carried through from the finding: without it every item defaults to the
            # cache drive, and a target that frees a different volume is credited to C:.
            Drive    = [string]$top.Drive
            Label    = $(if ($targetLabel.ContainsKey($g.Name)) { $targetLabel[$g.Name] } else { $top.Name })
            GB       = [math]::Round($sum / 1GB, 2)
            Why      = $why
            # Parenthesized: inside a hashtable literal the comma of a -f argument list
            # is otherwise read as the separator between entries.
            # -Confirm:$false because Invoke-DiskReclaim prompts per step (ConfirmImpact
            # High) and an agent's shell cannot answer: every step would be skipped. Naming
            # the target is the consent. It sits BEFORE -Target, which must stay last --
            # the batch below and the console view both parse the list off the end.
            Command  = ('& "{0}" -Confirm:$false -Target {1}' -f $invoke, $g.Name)
        })
}

foreach ($m in @($report | Where-Object { $_.Manual })) {
    $cmd = $m.Manual; $why = $m.Why
    if ($cmd -match '^(?<c>.+?)\s+#\s*(?<n>.+)$') {
        $cmd = $Matches['c'].Trim()
        if (-not $why) { $why = $Matches['n'].Trim() }
    }
    # A catalog entry marks itself auto-runnable with A = $true: a vendor command such as
    # `yarn cache clean` needs no elevation and no interactive prompt, so there is no
    # reason to hand it back to the user.
    $auto = [bool]$m.AutoRunnable
    $kind = $(if ($m.PlanKind) { $m.PlanKind } else { 'Reclaim' })
    $planItems.Add([pscustomobject]@{
            Kind     = $kind
            Auto     = $auto
            # The finding's own reason, never a shared one: these entries are blocked for
            # unrelated causes (a lock, an interactive installer, a protected folder).
            Blocker  = $(if ($auto) { '' } elseif ($m.Blocker) { $m.Blocker } else { 'No reclaim target covers this, so it is left for you to run.' })
            InsideVm = $false
            Label    = $m.Name
            # Decisions carry the path so a consumer can offer them as a selection rather
            # than a command to copy -- choosing which of several to delete is a choice,
            # and a command line is the wrong shape for one.
            Path     = [string]$m.Location
            Drive    = [string]$m.Drive
            GB       = $m.SizeGB
            Why      = $why
            Command  = $cmd
        })
}

# Project build output: a Decision per large directory, the small ones as ONE grouped
# Decision. Regenerable, but at a price only the user can weigh -- a cold Rust workspace
# can take tens of minutes, and the project worked on today is the one to keep. Per-item
# questions for 57 directories would be 15 rounds of four; grouping the tail keeps the
# question count to what a person answers. Every path already passed
# Get-BuildOutputRefusal, and SelectedBuildOutput re-checks it before deleting.
$buildCost = @{
    target       = 'Rust build output; cargo rebuilds it from scratch on the next build, minutes to tens of minutes for a large workspace.'
    node_modules = 'Dependencies; restored by the package manager''s install (npm ci, pnpm install), at the cost of a download.'
    bin          = '.NET build output; recreated by the next dotnet build.'
    obj          = '.NET intermediate output; recreated by the next dotnet build.'
}
$buildFindings = @($report | Where-Object PlanKind -eq 'BuildOutput' | Sort-Object SizeBytes -Descending)
$bigBuild = @($buildFindings | Where-Object { $_.SizeBytes -ge ($BuildItemMinGB * 1GB) })
$smallBuild = @($buildFindings | Where-Object { $_.SizeBytes -lt ($BuildItemMinGB * 1GB) })
$buildCmd = { param([string[]]$Paths) '& "{0}" -Confirm:$false -Target SelectedBuildOutput -BuildPath {1}' -f $invoke, (($Paths | ForEach-Object { "'$_'" }) -join ',') }
foreach ($b in $bigBuild) {
    $leaf = Split-Path $b.Location -Leaf
    $planItems.Add([pscustomobject]@{
            Kind     = 'Decision'
            Auto     = $false
            Blocker  = 'Costs a rebuild of that project -- only you know which ones you are working on.'
            InsideVm = $false
            Label    = $b.Name
            Path     = $b.Location
            Paths    = @($b.Location)
            Drive    = $b.Drive
            GB       = $b.SizeGB
            Why      = $(if ($buildCost.ContainsKey($leaf)) { $buildCost[$leaf] } else { 'Framework build output; recreated by the next build or dev run.' })
            Command  = (& $buildCmd @($b.Location))
        })
}
if ($smallBuild) {
    $paths = @($smallBuild | ForEach-Object Location)
    $planItems.Add([pscustomobject]@{
            Kind     = 'Decision'
            Auto     = $false
            Blocker  = 'Costs a rebuild or reinstall of each project.'
            InsideVm = $false
            Label    = ('{0} smaller build-output dirs (under {1} GB each)' -f $smallBuild.Count, $BuildItemMinGB)
            Path     = ''
            Paths    = $paths
            Drive    = $smallBuild[0].Drive
            GB       = [math]::Round((($smallBuild | Measure-Object SizeBytes -Sum).Sum) / 1GB, 2)
            Why      = ('Git-ignored build output across {0} projects, each recreated by its own build or install: {1}.' -f
                @($smallBuild | ForEach-Object { Split-Path (Split-Path $_.Location -Parent) -Leaf } | Select-Object -Unique).Count,
                (($smallBuild | ForEach-Object { '{0} {1:N2} GB' -f $_.Name, $_.SizeGB }) -join '; '))
            Command  = (& $buildCmd $paths)
        })
}

# Everything uv goes to python-uv-doctor as ONE item: the cache, its leaked builds-v0
# build environments, the managed runtimes and a missing pip guard. This skill sizes them
# and acts on none -- the doctor prunes only what nothing references, deletes only build
# envs older than an hour with no process in them, and upgrades or uninstalls runtimes by
# backlink, which a size-ranked batch cannot judge. Its first run is a read-only report.
$guardMissing = @($advisories | Where-Object { $_.Name -eq 'pip global-install guard' -and $_.Status -eq 'Missing' })
if ($uvFindings -or $guardMissing) {
    $parts = @(foreach ($f in $uvFindings) {
            $n = $f.Name
            if ($f.Location -and (Split-Path $f.Location -Leaf) -eq 'builds-v0') {
                $tmp = @(Get-ChildItem -LiteralPath $f.Location -Directory -Force -Filter '.tmp*' -ErrorAction SilentlyContinue).Count
                $n = "$n, $tmp .tmp* dir(s)"
            }
            '{0} {1:N2} GB' -f $n, $f.SizeGB
        })
    if ($guardMissing) { $parts += 'pip guard (PIP_REQUIRE_VIRTUALENV) not set' }
    $planItems.Add([pscustomobject]@{
            Kind     = 'Delegate'
            Auto     = $true
            Blocker  = ''
            InsideVm = $false
            Label    = 'uv cache, runtimes and pip guard -- python-uv-doctor'
            Drive    = $(if ($uvFindings) { [string]$uvFindings[0].Drive } else { '' })
            # Size, not a forecast: what comes back is the doctor's to determine.
            GB       = $(if ($uvFindings) { [math]::Round((($uvFindings | Measure-Object SizeBytes -Sum).Sum) / 1GB, 2) } else { $null })
            Why      = ('Found: {0}. Not reclaimed here -- owned by python-uv-doctor, which prunes only unreferenced cache entries, deletes leaked builds-v0 build envs older than 1 h with no process running from them, upgrades or uninstalls runtimes by backlink, and sets the pip guard. Its report is read-only; run it after this batch, since StaleVenvs releases what it can then collect.' -f ($parts -join '; '))
            Command  = $(if (Test-Path -LiteralPath $doctorScript) { '& "{0}" -Json' -f $doctorScript } else { '/python-uv-doctor' })
        })
}

$planItems.Add([pscustomobject]@{
        Kind     = 'Diagnostic'
        Auto     = $true
        Blocker  = ''
        InsideVm = $false
        Label    = 'Triage endpoint-scanner Python findings'
        GB       = $null
        Why      = 'Read-only. Classifies every interpreter by owner and maps venv backlinks, so run it and read the result before deciding anything about Python.'
        Command  = ('& "{0}"' -f $auditScript)
    })

# Expected win from the batch an agent can just run, split because the two halves behave
# differently: bytes inside the VM disk do not reach the host until it is compacted.
$autoReclaim = @($planItems | Where-Object { $_.Kind -eq 'Reclaim' -and $_.Auto -and $null -ne $_.GB })
$autoTargets = @($autoReclaim | Where-Object { $_.Command -match ' -Target (\S+)$' } |
        ForEach-Object { [regex]::Match($_.Command, ' -Target (\S+)$').Groups[1].Value }) | Select-Object -Unique

# Auto items that are NOT an Invoke target (yarn cache clean) cannot ride along in the
# combined -Target call. Carried separately so a consumer that runs only Command does not
# silently skip them while the count says they were included.
$autoExtra = @($autoReclaim | Where-Object { $_.Command -notmatch ' -Target (\S+)$' } |
        ForEach-Object { $_.Command }) | Select-Object -Unique

# Per drive, because a single "host" figure silently claims the system drive. The stale
# venvs measured here live on W: while every cache lives on C:, so one number would have
# promised ~1 GB on a drive that gains nothing.
$byDrive = @{}
foreach ($i in ($autoReclaim | Where-Object { -not $_.InsideVm })) {
    $d = if ($i.Drive) { $i.Drive } else { (Split-Path $env:LOCALAPPDATA -Qualifier).ToUpper() }
    $byDrive[$d] = [math]::Round(([double]$byDrive[$d] + [double]$i.GB), 2)
}

$autoSummary = [pscustomobject]@{
    Count         = $autoReclaim.Count
    ByDrive       = $byDrive
    HostGB        = [math]::Round((($autoReclaim | Where-Object { -not $_.InsideVm } | Measure-Object GB -Sum).Sum), 2)
    InsideVmGB    = [math]::Round((($autoReclaim | Where-Object { $_.InsideVm } | Measure-Object GB -Sum).Sum), 2)
    Command       = $(if ($autoTargets) { '& "{0}" -Confirm:$false -Target {1}' -f $invoke, ($autoTargets -join ',') } else { '' })
    ExtraCommands = $autoExtra
}

if ($Json) {
    [pscustomobject]@{
        ScannedAt  = (Get-Date).ToString('o')
        ScriptDir  = $PSScriptRoot
        Drives     = $drives
        Findings   = $report
        Advisories = $advisories
        Plan       = $planItems
        AutoBatch  = $autoSummary
    } | ConvertTo-Json -Depth 6
    return
}

Write-Host ''
Write-Host '  DISK RECLAIM SCAN' -ForegroundColor Cyan
Write-Host ('  ' + ('-' * 78)) -ForegroundColor DarkGray
$drives | Format-Table -AutoSize | Out-String | Write-Host

$totalRecl = ($report | Measure-Object -Property ReclaimByte -Sum).Sum
Write-Host ("  Ranked by RECLAIMABLE bytes -- not folder size. Total identified: {0:N1} GB" -f ($totalRecl / 1GB)) -ForegroundColor Cyan
Write-Host ''

$report |
    Select-Object @{N = 'Reclaim GB'; E = { $_.ReclaimGB } },
                  @{N = 'Size GB'; E = { $_.SizeGB } },
                  Tier, Name, Detail |
    Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Host

Write-Host '  Tiers: Regenerable = delete freely | Reproducible = check dependents first' -ForegroundColor DarkGray
Write-Host '         StateBearing = never swept  | Compact = needs a two-step reclaim' -ForegroundColor DarkGray
Write-Host '         ReportOnly   = surfaced for a human, never automated' -ForegroundColor DarkGray
Write-Host ''

if ($advisories) {
    Write-Host '  HYGIENE -- no bytes to reclaim, but this is what stops them coming back' -ForegroundColor Cyan
    foreach ($a in $advisories) {
        if ($a.Status -eq 'Satisfied') {
            Write-Host ("   [ok] {0}" -f $a.Name) -ForegroundColor Green
        } else {
            Write-Host ("   [!!] {0}" -f $a.Name) -ForegroundColor Yellow
        }
        Write-Host ("        {0}" -f $a.Detail) -ForegroundColor DarkGray
    }
    Write-Host ''
}
# Layout rules, applied uniformly below:
#   col 2 section header | col 3 item marker | col 8 command | col 8 dim note
# The script directory is printed ONCE and commands are shown relative to it. Repeating a
# 90-char absolute path on every line pushed the only part that differs -- the targets --
# past the right edge of a normal terminal, and a hard-wrapped command can no longer be
# selected and pasted in one go.
# Everything is wrapped to $planWidth. A command that runs past the edge of a narrow
# terminal or chat pane is not just ugly -- it is unusable, because the reader can
# neither see the part that differs nor select the whole line to copy it.
$planWidth = 76
$cmdIndent = 6    # commands only -- a contiguous, paste-ready block
$contIndent = 10  # continuation of a wrapped command

function Format-TargetCommand {
    <#
      Wraps a long -Target list across lines using PowerShell's trailing-comma
      continuation: a line ending in a comma continues onto the next, so the result
      stays valid whether typed or pasted as a block. Preferred over backtick
      continuation, which silently breaks if a trailing space slips in after the tick.
    #>
    param([string]$Script, [string[]]$Targets)

    $head = "$Script -Target "
    $lines = @()
    $cur = $head
    $used = $cmdIndent + $head.Length

    for ($i = 0; $i -lt $Targets.Count; $i++) {
        $piece = $Targets[$i] + $(if ($i -lt $Targets.Count - 1) { ',' } else { '' })
        if ($cur -ne $head -and ($used + $piece.Length) -gt $planWidth) {
            $lines += $cur
            $cur = ''
            $used = $contIndent
        }
        $cur += $piece
        $used += $piece.Length
    }
    $lines += $cur
    return $lines
}

function Format-Wrapped {
    # Word-wrap for prose notes, to the same budget.
    param([string]$Text, [int]$Indent)

    $budget = $planWidth - $Indent
    $words = @($Text -split '\s+' | Where-Object { $_ })

    # Glue a flag to the word before it. Wrapping between "psql" and "--version" leaves
    # the flag alone at the start of a line, where it reads as a separate command rather
    # than as part of the one above it.
    $units = @()
    foreach ($w in $words) {
        if ($w -match '^-' -and $units.Count -gt 0) { $units[-1] = "$($units[-1]) $w" }
        else { $units += $w }
    }

    $out = @(); $line = ''
    foreach ($u in $units) {
        if ($line -and ($line.Length + 1 + $u.Length) -gt $budget) { $out += $line; $line = $u }
        else { $line = if ($line) { "$line $u" } else { $u } }
    }
    if ($line) { $out += $line }
    return $out
}

function Write-Item {
    <#
      Prose and commands are kept strictly apart: all explanatory text goes above, at a
      shallower indent, and the command block sits alone below it surrounded by blank
      lines. Interleaving them -- a note under the command, indented the same way --
      meant selecting a step and pasting it into PowerShell pasted prose too, and the
      whole point of printing commands is that they can be run without editing.
    #>
    param([string]$Marker, [string]$Text, [string[]]$Command, [string]$Note)

    $lead = "  $Marker "                 # "  1. " / "  * "
    $hang = ' ' * $lead.Length
    $prose = $Text
    if ($Note) { $prose = "$Text $Note" }

    $lines = @(Format-Wrapped -Text $prose -Indent $lead.Length)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        Write-Host ($(if ($i -eq 0) { $lead } else { $hang }) + $lines[$i]) -ForegroundColor White
    }

    if ($Command) {
        Write-Host ''
        for ($i = 0; $i -lt $Command.Count; $i++) {
            $pad = ' ' * $(if ($i -eq 0) { $cmdIndent } else { $contIndent })
            Write-Host ($pad + $Command[$i]) -ForegroundColor Green
        }
    }
    Write-Host ''
}

Write-Host '  NEXT STEPS' -ForegroundColor Cyan
Write-Host ('  ' + ('-' * 78)) -ForegroundColor DarkGray
Write-Host ''

# One variable holds the script directory so every command below is short enough to fit
# and still runs from ANY working directory. A bare .\Invoke-DiskReclaim.ps1 carries an
# unstated "...if you cd'd here first", which is what makes a printed command fail on
# first use.
# The console view shortens the self-contained plan commands with a $reclaim variable,
# purely so they fit the width. The plan DATA keeps the absolute, standalone form.
Write-Host '  Set the path once, then any command below runs as-is:' -ForegroundColor White
Write-Host ''
Write-Host ("      `$reclaim = '{0}'" -f $PSScriptRoot) -ForegroundColor Green
Write-Host ''

function Format-PlanCommand {
    param([string]$Command)
    $short = $Command.Replace('"' + $PSScriptRoot + '\', '"$reclaim\')
    $idx = $short.IndexOf(' -Target ')
    if ($idx -ge 0) {
        return Format-TargetCommand -Script $short.Substring(0, $idx) -Targets ($short.Substring($idx + 9) -split ',')
    }
    return @($short)
}

function Format-PlanText {
    param($Item)
    if ($null -ne $Item.GB) { return '{0} -- {1:N2} GB. {2}' -f $Item.Label, $Item.GB, $Item.Why }
    return '{0}. {1}' -f $Item.Label, $Item.Why
}

# Auto-runnable reclaim is summarised, not enumerated: it is one decision, so printing a
# command per item invites the reader to hand-run a batch that should just be approved.
if ($autoReclaim) {
    Write-Host '  CAN BE RUN FOR YOU -- one batch, one decision' -ForegroundColor Cyan
    Write-Host ''
    $gain = "{0:N2} GB on $($drives[0].Drive)" -f $autoSummary.HostGB
    if ($autoSummary.InsideVmGB -gt 0) {
        $gain += ", plus {0:N2} GB inside the WSL2 disk image (which needs a separate compaction to reach the host)" -f $autoSummary.InsideVmGB
    }
    foreach ($l in (Format-Wrapped -Text "Expected gain: $gain. Covers: $((@($autoReclaim | ForEach-Object { $_.Label })) -join ', ')." -Indent 4)) {
        Write-Host ('    ' + $l) -ForegroundColor White
    }
    Write-Host ''
    foreach ($l in (Format-PlanCommand $autoSummary.Command)) { Write-Host ('      ' + $l) -ForegroundColor Green }
    foreach ($x in $autoSummary.ExtraCommands) { Write-Host ('      ' + $x) -ForegroundColor Green }
    Write-Host ''
}

$blockedItems = @($planItems | Where-Object { $_.Kind -eq 'Reclaim' -and -not $_.Auto })
if ($blockedItems) {
    Write-Host '  NEEDS YOU -- cannot be run unattended' -ForegroundColor Cyan
    Write-Host ''
    foreach ($item in $blockedItems) {
        Write-Item -Marker '*' -Text ((Format-PlanText $item) + ' ' + $item.Blocker) `
            -Command (Format-PlanCommand $item.Command)
    }
}

foreach ($s in @(
        @{ Kind = 'Delegate'; Header = 'HAND OVER -- owned by python-uv-doctor, sized here only' }
        @{ Kind = 'Diagnostic'; Header = 'DIAGNOSTIC -- read-only, run it and read the result' })) {

    $items = @($planItems | Where-Object Kind -eq $s.Kind)
    if (-not $items) { continue }
    Write-Host ('  ' + $s.Header) -ForegroundColor Cyan
    Write-Host ''
    foreach ($item in $items) {
        Write-Item -Marker '*' -Text (Format-PlanText $item) -Command (Format-PlanCommand $item.Command)
    }
}

#endregion
