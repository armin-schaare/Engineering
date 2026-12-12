#Requires -Version 7.0
<#
.SYNOPSIS
    Brings a workstation's Python/uv setup to a known baseline, so that uv stops
    downloading private CPython runtimes that endpoint scanners then flag.

.DESCRIPTION
    Read-only by default: prints what is off and what -Apply would do. With -Apply it
    performs only the steps that are safe unattended, in this fixed order:

      0. System       installs the newest stable CPython minor as the system Python
                      (winget / brew), or patches it; everything below aligns on it
      1. Guard       PIP_REQUIRE_VIRTUALENV=true, persisted for the user
      2. Preference   python-preference = "system" in the user-level uv.toml
      3. Global pin   `uv python pin --global <newest system minor>`
      4. Venvs        rebuilds the uv-locked project venvs named in -RebuildProject;
                      deletes a .venv whose interpreter is gone and that has no uv.lock
      5. Upgrade      `uv python upgrade <minor>` for managed minors still in use
      6. Runtimes     uninstalls managed runtimes nothing points at any more
      7. Cache        `uv cache prune`, unless a process is running out of the cache; then
                      deletes stale leaked build envs (builds-v0\.tmp*), which prune skips

    Never done automatically. A Todo names the one next step; a Decision has real
    alternatives for a human to weigh:

      * Todo: .python-version pins below the system minor (tracked files in someone's
        repo); rewrite chosen ones with -RepinProject.
      * Todo: venv rebuilds. `uv sync` runs the project's build backend and the build
        scripts of its source-only dependencies, so it executes code from that repo --
        rebuild chosen ones with -RebuildProject.
      * Todo: checkouts or forks behind their remote, lock bumps, MCP launchers pinning
        --python, uv tools to move.
      * Decision: working venvs that cannot be rebuilt (no uv.lock).
      * Decision: older system Pythons, which may serve tools outside the scanned roots,
        and dead CLIs of an uninstalled one.
      * anything held by a running process. Processes are named, never killed.

    Runs on Windows, macOS and Linux (PowerShell 7).

.PARAMETER Apply
    Perform the safe steps. Without it nothing is changed.

.PARAMETER ProjectRoot
    Source roots to scan for venvs and pins. Defaults to permissions.additionalDirectories
    from ~/.claude/settings.json.

.PARAMETER RepinProject
    Project directories whose .python-version should be rewritten to the system minor.
    Only directories reported as re-pinnable are accepted.

.PARAMETER RebuildProject
    Project directories whose .venv should be rebuilt on the system Python with
    `uv sync --frozen --python <system minor>` -- or, where requires-python excludes it, on
    the newest managed minor it allows. Only directories reported as rebuildable are accepted.

.PARAMETER ReinstallTool
    Packages from a leftover (uninstalled) Python's site-packages to reinstall as uv tools
    on the system minor. A pre-commit reinstall also re-installs the git hooks that fell
    back to the pre-commit on PATH.

.PARAMETER RemoveLeftover
    Leftover directories of an uninstalled Python to delete. Refused while still on PATH
    or in use.

.PARAMETER NoFetch
    Do not `git fetch` repos with a low pin or a rebuildable venv (nor a fork's GitHub
    parent) before comparing them with their remote; compare against the refs as they are.
    For offline use only -- not to save time on a re-run, which is exactly when the remote
    has just moved. Every git note says whether it was fetched. Never pulls either way.

.PARAMETER Json
    Emit the findings as JSON instead of the console report.

.EXAMPLE
    pwsh -File Repair-PythonUv.ps1
    pwsh -File Repair-PythonUv.ps1 -Apply
    pwsh -File Repair-PythonUv.ps1 -Apply -RepinProject W:\GitHub\dicom-mcp
    pwsh -File Repair-PythonUv.ps1 -Apply -RebuildProject W:\GitHub\dicom-mcp
#>
[CmdletBinding()]
param(
    [switch]$Apply,
    [string[]]$ProjectRoot,
    [string[]]$RepinProject,
    [string[]]$RebuildProject,
    [string[]]$ReinstallTool,
    [string[]]$RemoveLeftover,
    [switch]$NoFetch,
    [switch]$Json
)

$ErrorActionPreference = 'Continue'
# `pwsh -File` does no array binding -- a comma-separated value arrives as one string.
if ($ProjectRoot) { $ProjectRoot = @($ProjectRoot | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
if ($RepinProject) { $RepinProject = @($RepinProject | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
if ($RebuildProject) { $RebuildProject = @($RebuildProject | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
if ($ReinstallTool) { $ReinstallTool = @($ReinstallTool | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
if ($RemoveLeftover) { $RemoveLeftover = @($RemoveLeftover | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }

if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
    throw 'uv is not on PATH. Install it first (Windows: winget install astral-sh.uv; macOS: brew install uv).'
}

$UserHome = [Environment]::GetFolderPath('UserProfile')
$PathCmp = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$Findings = [System.Collections.Generic.List[object]]::new()

function Add-Finding {
    # Status: OK | Fix (Apply does it) | Done (Apply did it) | Todo (one known next step the
    # script will not take on its own: a flag to pass, a checkout to update, a command to
    # run) | Decision (real alternatives only the user can weigh) | Blocked | Failed
    param([string]$Step, [string]$Status, [string]$Subject, [string]$Detail, [string]$Path)
    $Findings.Add([pscustomobject]@{ Step = $Step; Status = $Status; Subject = $Subject; Detail = $Detail; Path = $Path })
}

function Resolve-RealPath {
    <#
      uv publishes an unversioned alias (cpython-3.12-...) as a junction/symlink to the
      versioned runtime, and a venv records whichever path it was handed. Canonicalize
      before comparing, or a live runtime reads as having no dependents.
    #>
    param([string]$P)
    if (-not $P) { return $P }
    try {
        $item = Get-Item -LiteralPath $P -Force -ErrorAction Stop
        $target = $item.ResolveLinkTarget($true)
        $full = if ($target) { $target.FullName } else { $item.FullName }
        return $full.TrimEnd([IO.Path]::DirectorySeparatorChar)
    } catch { return $P.TrimEnd([IO.Path]::DirectorySeparatorChar) }
}

function Test-Under([string]$Child, [string]$Parent) {
    if (-not $Child -or -not $Parent) { return $false }
    $p = $Parent.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    return ($Child + [IO.Path]::DirectorySeparatorChar).StartsWith($p, $PathCmp)
}

function Get-Minor([string]$V) {
    if ($V -match '^\s*(\d+)\.(\d+)') { return [version]"$($Matches[1]).$($Matches[2])" }
}

function Test-MinorAllowed {
    # Rough PEP 440 check of a requires-python spec against a minor -- enough to tell
    # ">=3.10,<3.14" apart from ">=3.12". An unparsable clause is treated as allowing.
    param([string]$Spec, [version]$Minor)
    if (-not $Spec) { return $true }
    foreach ($clause in $Spec -split ',') {
        if ($clause -notmatch '^\s*(<=|<|>=|>|==|~=|!=)\s*(\d+)\.(\d+)') { continue }
        $op = $Matches[1]; $v = [version]"$($Matches[2]).$($Matches[3])"
        $ok = switch ($op) {
            '<'  { $Minor -lt $v }
            '<=' { $Minor -le $v }
            '>'  { $Minor -ge $v }   # >3.12 still admits 3.12.x patch releases
            '>=' { $Minor -ge $v }
            '==' { $Minor -eq $v }
            '~=' { $Minor -ge $v }
            '!=' { $true }
        }
        if (-not $ok) { return $false }
    }
    return $true
}

function Test-RegularFile([string]$P) {
    <#
      Repo files are untrusted input. A symlink in a clone could point a read at a network
      share (leaking the NTLM hash) or a write at any file the user can modify, so only a
      plain file counts. Attributes describe the entry itself and never follow a link.
    #>
    $a = [int][IO.FileInfo]::new($P).Attributes
    if ($a -eq -1) { return $false }
    return -not ($a -band ([int][IO.FileAttributes]::ReparsePoint -bor [int][IO.FileAttributes]::Directory))
}

function Get-RequiresPython([string]$Dir) {
    $pp = Join-Path $Dir 'pyproject.toml'
    if (-not (Test-RegularFile $pp)) { return $null }
    $m = Select-String -LiteralPath $pp -Pattern '^\s*requires-python\s*=\s*["'']([^"'']+)' | Select-Object -First 1
    if ($m) { return $m.Matches[0].Groups[1].Value }
}

function Get-ClaudeSourceRoot {
    # Claude Code keeps these under `permissions`; check both levels.
    $settings = Join-Path $UserHome '.claude/settings.json'
    if (Test-Path $settings) {
        try {
            $j = Get-Content $settings -Raw | ConvertFrom-Json
            $dirs = @($j.permissions.additionalDirectories) + @($j.additionalDirectories) |
                Where-Object { $_ -and (Test-Path -LiteralPath $_ -ErrorAction SilentlyContinue) }
            if ($dirs) { return @($dirs | Select-Object -Unique) }
        } catch { Write-Verbose "Could not read settings.json: $_" }
    }
    Write-Warning 'No source roots configured -- scanning the home directory only. Pass -ProjectRoot to cover other drives.'
    return @($UserHome)
}

function Find-Files {
    <#
      Breadth-first walk that skips trees which never hold a project venv or pin
      (node_modules, .git, build output) and does not descend into a venv once found.
      Get-ChildItem -Recurse spends minutes in node_modules for nothing.
    #>
    param([string[]]$Roots, [string]$Name, [int]$MaxDepth = 8)
    $skip = 'node_modules', '.git', 'target', '.tox', '.nox', '__pycache__', '.mypy_cache', '.cache', 'site-packages', 'AppData', 'Library'
    $queue = [System.Collections.Generic.Queue[object]]::new()
    foreach ($r in $Roots) { if (Test-Path -LiteralPath $r) { $queue.Enqueue(@($r, 0)) } }
    while ($queue.Count) {
        $dir, $depth = $queue.Dequeue()
        $hit = Join-Path $dir $Name
        if (Test-RegularFile $hit) {
            $hit
            if ($Name -eq 'pyvenv.cfg') { continue }
        }
        if ($depth -ge $MaxDepth) { continue }
        try {
            foreach ($d in [IO.Directory]::EnumerateDirectories($dir)) {
                $leaf = [IO.Path]::GetFileName($d)
                if ($skip -contains $leaf) { continue }
                $attr = [IO.File]::GetAttributes($d)
                if ($attr -band [IO.FileAttributes]::ReparsePoint) { continue }
                $queue.Enqueue(@($d, ($depth + 1)))
            }
        } catch { }
    }
}

function Read-PyvenvCfg([string]$Cfg) {
    <#
      A pyvenv.cfg can sit in a cloned repo, so its `home` is untrusted. A UNC home
      (\\host\share, //host, \\?\UNC\...) is never touched: on Windows even a Test-Path on
      it opens an SMB connection that hands that host the user's NTLM hash. It is moved to
      `unc-home` and `home` is dropped, so nothing downstream dereferences it.
    #>
    $h = @{}
    if (-not (Test-RegularFile $Cfg)) { return $h }
    foreach ($line in Get-Content -LiteralPath $Cfg -ErrorAction SilentlyContinue) {
        if ($line -match '^\s*([\w-]+)\s*=\s*(.*?)\s*$') { $h[$Matches[1]] = $Matches[2] }
    }
    if ($h['home'] -and -not (Test-LocalOnlyPath $h['home'])) { $h['unc-home'] = $h['home']; $h.Remove('home') }
    return $h
}

function Test-LocalOnlyPath([string]$P, [int]$Depth = 0) {
    <#
      True when $P can be dereferenced without reaching the network. Windows reads any
      two-separator prefix as UNC, mixed slashes included (\/host, /\host). A local-looking
      path can still lead there through a symlink in a cloned repo, so every existing
      component is checked as a link -- reading a link's target does not follow it.
    #>
    # Allowlist, not a denylist of UNC spellings: PowerShell also reaches a share through
    # forms like FileSystem::\\host\share, and a raw link target may read UNC\host\share.
    # Only an absolute local path is accepted; a venv home is never anything else.
    $localAbs = if ($IsWindows) { '^[A-Za-z]:[\\/]' } else { '^/(?!/)' }
    if ($Depth -gt 8 -or $P -notmatch $localAbs) { return $false }
    $cur = [IO.Path]::GetPathRoot($P)
    foreach ($part in $P.Substring($cur.Length) -split '[\\/]' | Where-Object { $_ }) {
        $cur = Join-Path $cur $part
        # Attributes and LinkTarget both describe the entry itself, never what it points at.
        $fi = [IO.DirectoryInfo]::new($cur)
        if ([int]$fi.Attributes -eq -1) { return $true }
        if ($fi.LinkTarget) {
            $t = $fi.LinkTarget
            # A relative target (no drive, no separator prefix, no provider) resolves next to the link.
            if ($t -notmatch '^([A-Za-z]:|[\\/]|[\w.]+::|UNC[\\/])') { $t = Join-Path (Split-Path $cur -Parent) $t }
            if (-not (Test-LocalOnlyPath $t ($Depth + 1))) { return $false }
        }
    }
    return $true
}

function Get-GitDir([string]$Dir) {
    # The repo's .git entry, found by walking up -- without running git, which would read
    # the repo's config (and follow its includes) just to answer this, and without
    # following links: a .git symlink to \\host\share is reported, never dereferenced.
    if (-not (Test-LocalOnlyPath $Dir)) { return }
    $d = $Dir
    while ($d) {
        $g = Join-Path $d '.git'
        if ([int][IO.FileInfo]::new($g).Attributes -ne -1) { return $g }
        $p = Split-Path $d -Parent
        if (-not $p -or $p -eq $d) { break }
        $d = $p
    }
}

function Invoke-RepoGit {
    <#
      git pinned to the repo Get-RepoTrust vetted: --git-dir and --work-tree name it, so git
      runs no discovery of its own. Discovery is where a parser differential hides -- git
      skips a .git it deems invalid and keeps walking up, possibly to a repo whose config
      was never read.

      Pass a pathspec separator quoted, as '--': PowerShell swallows a bare -- in a call to a
      script function, and git then reads the paths as revisions -- failing outright when a
      path such as .python-version does not exist.
    #>
    param($T)
    # Refuses anything not vetted, so no caller can slip an unchecked repo through.
    if (-not $T -or -not $T.Safe -or -not $T.GitDir) { $global:LASTEXITCODE = 1; return }
    git --git-dir="$($T.GitDir)" --work-tree="$($T.Root)" -C $T.Root @args
}

function Get-RepoTrust {
    <#
      Every git command run inside a repo reads its .git/config, and keys there can run
      commands (a credential helper `!cmd`, core.gitProxy, core.alternateRefsCommand, a
      remote's vcs helper, filter and diff drivers) or reach a UNC share (include.path,
      core.worktree, core.excludesFile, objects/info/alternates). .git/config does not
      travel with a clone, but it does with an archived repo.

      So the repo is vetted before git ever runs in it, and only by reading files: .git
      and every git dir it leads to must be plain and local; alternates must be local;
      and every config key must be on an ALLOWLIST of keys that only store data. A
      denylist of dangerous keys is never complete -- git keeps adding command-running
      ones -- so an unknown key fails closed: the repo is reported and left alone.
      Every git call is then pinned to this git dir (Invoke-RepoGit). Returns $null
      outside a repo.
    #>
    param([string]$Proj)
    $g = Get-GitDir $Proj
    if (-not $g) { return $null }
    if ($RepoTrustCache.ContainsKey($g)) { return $RepoTrustCache[$g] }
    $why = @()
    $root = Split-Path $g -Parent
    $gd = $g
    $attr = [int][IO.FileInfo]::new($g).Attributes
    if ($attr -band [int][IO.FileAttributes]::ReparsePoint) {
        $why += '.git is a link'; $gd = $null
    } elseif (-not ($attr -band [int][IO.FileAttributes]::Directory)) {
        # A worktree or submodule: .git is a file naming the real git dir.
        $line = if (Test-RegularFile $g) { Get-Content -LiteralPath $g -TotalCount 1 }
        $gd = if ($line -match '^gitdir:\s*(.+?)\s*$') { $Matches[1] }
        if ($gd -and -not [IO.Path]::IsPathRooted($gd)) { $gd = [IO.Path]::GetFullPath((Join-Path $root $gd)) }
        if (-not $gd -or -not (Test-LocalOnlyPath $gd)) { $why += "gitdir is not a local path ($line)"; $gd = $null }
    } elseif (-not (Test-LocalOnlyPath $g)) {
        $why += '.git is not a local path'; $gd = $null
    }
    $files = @(); $common = $gd
    if ($gd) {
        $files += @('config', 'config.worktree' | ForEach-Object { Join-Path $gd $_ })
        $cd = Join-Path $gd 'commondir'
        if ([int][IO.FileInfo]::new($cd).Attributes -ne -1) {
            $c = if (Test-RegularFile $cd) { (Get-Content -LiteralPath $cd -TotalCount 1).Trim() }
            if ($c -and -not [IO.Path]::IsPathRooted($c)) { $c = [IO.Path]::GetFullPath((Join-Path $gd $c)) }
            if ($c -and (Test-LocalOnlyPath $c)) { $files += Join-Path $c 'config'; $common = $c } else { $why += "commondir is not a plain local path ($c)" }
        }
        foreach ($alt in 'objects/info/alternates', 'objects/info/http-alternates') {
            $af = Join-Path $common $alt
            if ([int][IO.FileInfo]::new($af).Attributes -eq -1) { continue }
            if (-not (Test-RegularFile $af)) { $why += "$alt is a link"; continue }
            $bad = @(Get-Content -LiteralPath $af | Where-Object { $_ -and $_ -notmatch '^\s*#' } |
                     Where-Object { $alt -like '*http-*' -or -not (Test-LocalOnlyPath $(if ([IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path (Join-Path $common 'objects') $_ })) })
            if ($bad) { $why += "$alt names a non-local object store" }
        }
    }
    # Keys that only store data. Matched case-insensitively against git's own key
    # spelling (section.subsection.key, section and key lowercased by git).
    # core.hooksPath and core.fsmonitor are allowed because the GIT_CONFIG_* guards
    # override them for every call (husky sets hooksPath in many repos).
    $allowed = '^(' + (@(
        'core\.(repositoryformatversion|filemode|bare|logallrefupdates|symlinks|ignorecase|precomposeunicode|autocrlf|eol|safecrlf|longpaths|quotepath|untrackedcache|checkstat|trustctime|commitgraph|multipackindex|preloadindex|compression|loosecompression|splitindex|sparsecheckout|sparsecheckoutcone|hookspath|fsmonitor|abbrev|whitespace|warnambiguousrefs|deltabasecachelimit|packedgitlimit|packedgitwindowsize|bigfilethreshold)'
        # Tool bookkeeping that only stores data: gh, glab, VS Code, GitKraken.
        'remote\..+\.(url|pushurl|fetch|push|prune|prunetags|tagopt|mirror|skipdefaultupdate|skipfetchall|gh-resolved|glab-resolved-(head|base)|promisor|partialclonefilter)'
        'branch\..+\.(remote|merge|rebase|pushremote|description|vscode-merge-base|github-pr-owner-number|github-pr-base-branch|gk-[a-z-]+)'
        'user\.(name|email|signingkey|useconfigonly)'
        '(commit|tag)\.gpgsign'
        'gpg\.format'
        'pull\.(rebase|ff)'
        'push\.(default|autosetupremote|followtags|recursesubmodules)'
        'fetch\.(prune|prunetags|writecommitgraph|parallel|recursesubmodules)'
        'init\.defaultbranch'
        'extensions\.(worktreeconfig|objectformat|preciousobjects|partialclone|refstorage|noop)'
        'lfs\.(repositoryformatversion|locksverify|allowincompletepush|.+\.access|.+\.locksverify)'
        'merge\.(conflictstyle|ff|renamelimit)'
        'rebase\.(autosquash|autostash|updaterefs)'
        'rerere\.(enabled|autoupdate)'
        'diff\.(algorithm|colormoved|renames|renamelimit|mnemonicprefix|submodule)'
        'color\..+'
        'i18n\.(commitencoding|logoutputencoding)'
        'gc\.(auto|autodetach|autopacklimit|writecommitgraph|reflogexpire|reflogexpireunreachable)'
        'maintenance\.(auto|strategy|repo)'
        'status\.(showuntrackedfiles|submodulesummary|relativepaths)'
        'submodule\..+\.(url|active|branch|shallow|ignore|fetchrecursesubmodules)'
        'submodule\.(active|recurse)'
        'feature\.(manyfiles|experimental)'
        'index\.(version|threads|skiphash|sparse)'
        'pack\.(threads|windowmemory|writereverseindex)'
        'advice\..+'
    ) -join '|') + ')$'
    foreach ($f in $files | Where-Object { [int][IO.FileInfo]::new($_).Attributes -ne -1 }) {
        if (-not (Test-RegularFile $f)) { $why += "$(Split-Path $f -Leaf) is a link"; continue }
        # --file reads only this file; --no-includes keeps its include paths unread; and the
        # call is pinned to an empty private dir, so git's startup discovery cannot read the
        # config of whatever repo the script was started in before --file takes over.
        $keys = @(git --git-dir="$NeutralDir" -C $NeutralDir config --file $f --no-includes --name-only --list 2>$null)
        if ($LASTEXITCODE -ne 0) { $why += "$(Split-Path $f -Leaf) does not parse"; continue }
        $hits = @($keys | Where-Object { $_ -notmatch $allowed } | Sort-Object -Unique)
        if ($hits) { $why += "$(Split-Path $f -Leaf) sets $(($hits | Select-Object -First 6) -join ', ')$(if ($hits.Count -gt 6) { ', ...' })" }
    }
    $trust = [pscustomobject]@{ GitDir = $gd; CommonDir = $common; Root = $root; Safe = -not $why; Why = $why -join '; ' }
    $RepoTrustCache[$g] = $trust
    return $trust
}

function Get-OriginOwner([string]$Proj) {
    # Owner segment only. A URL that does not parse yields nothing rather than itself,
    # since it may carry an embedded token (https://user:token@host/...).
    $t = Get-RepoTrust $Proj
    if (-not $t -or -not $t.Safe) { return }
    $url = Invoke-RepoGit $t remote get-url origin 2>$null | Select-Object -First 1
    # Plain name characters only: the owner reaches gh as an argument and a regex, and a
    # remote URL is repo config -- `--web` or `-R=...` as an owner must not survive.
    if ($url -match '[:/]([A-Za-z0-9][A-Za-z0-9._-]{0,99})/[^/:@]+?(\.git)?/?$') { return $Matches[1] }
}

function Get-GitHubSlug([string]$Url) {
    <#
      owner/repo of a github.com remote, or nothing. Anchored at the start, so
      https://evil.example/github.com/x/y does not pass, and limited to GitHub's own name
      characters, so the slug can be neither an option (`-X`) nor a path that walks the
      API elsewhere (`x/y/../../user`, `x/y?per_page=`) once it reaches `gh api repos/...`.
    #>
    if ($Url -match '^(?:https://github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/([A-Za-z0-9._-]{1,100}?)(?:\.git)?/?$' -and
        $Matches[2] -notin '.', '..') { "$($Matches[1])/$($Matches[2])" }
}

function Get-ToolRequiresPython([string]$Tool) {
    # Requires-Python of a uv tool's main package, read from its installed METADATA. The
    # tool env is uv's own (uv tool dir), so its files are not repo input.
    $receipt = Join-Path $UvToolDir "$Tool/uv-receipt.toml"
    $pkg = if (Test-RegularFile $receipt) { Select-String -LiteralPath $receipt -Pattern 'requirements\s*=\s*\[\{\s*name\s*=\s*"([^"]+)"' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -First 1 }
    if (-not $pkg) { $pkg = $Tool }
    $norm = $pkg -replace '[-.]+', '_'
    $sites = @(Join-Path $UvToolDir "$Tool/Lib/site-packages") + @(Get-ChildItem (Join-Path $UvToolDir "$Tool/lib") -Directory -Filter 'python*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'site-packages' })
    $meta = $sites | ForEach-Object { Get-ChildItem -LiteralPath $_ -Directory -Filter "$norm-*.dist-info" -ErrorAction SilentlyContinue } |
            ForEach-Object { Join-Path $_.FullName 'METADATA' } | Where-Object { Test-RegularFile $_ } | Select-Object -First 1
    if ($meta) { Select-String -LiteralPath $meta -Pattern '^Requires-Python:\s*(.+?)\s*$' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -First 1 }
}

function Get-ProcessUnder([string[]]$Dirs) {
    Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $p = $_.Path
        $p -and ($Dirs | Where-Object { Test-Under $p $_ })
    }
}

function Get-CheckoutState {
    <#
      What a project's checkout says can be stale: the pin may be an uncommitted local edit,
      and the branch may be behind work already pushed from another machine -- a re-pin or
      venv rebuild done there. Judging such a checkout repeats or undoes that work, so
      pins and rebuilds are assessed against the remote too. Fetches every remote once per
      repo per run (non-interactively) unless -NoFetch; never pulls, since the working tree
      is the user's and may hold work in progress.

      A fork is judged against its parent as well. A fork that is merely behind upstream
      on its pin, pyproject.toml or uv.lock needs a resync, not a local re-pin or lock
      bump that upstream has already made. The parent is the `upstream` remote, or -- when
      there is none -- the GitHub parent `gh` reports, fetched into the private ref
      refs/python-uv-doctor/parent (no remote is added, no branch touched).
    #>
    param([string]$Proj)
    $key = Resolve-RealPath $Proj
    if ($CheckoutCache.ContainsKey($key)) { return $CheckoutCache[$key] }
    $state = $null
    $trust = Get-RepoTrust $Proj
    if ($trust -and -not $trust.Safe) {
        # Judged as stale so nothing downstream acts on a checkout it could not inspect.
        $state = [pscustomobject]@{
            Untrusted = $trust.Why; PinStatus = $null; Upstream = $null; Behind = 0; Changed = @(); Defaults = @()
            Parent = $null; ParentBehind = 0; ParentChanged = @(); MissedPrs = @(); FetchNote = ' (no git run in this repo)'
            Ahead = 0; ForkRemote = $null; ForkRemoteBehind = $null
        }
    } elseif ($trust -and (Invoke-RepoGit $trust rev-parse --is-inside-work-tree 2>$null)) {
        $fetchFailed = $false
        if (-not $NoFetch) {
            Invoke-RepoGit $trust fetch --all --quiet --no-recurse-submodules 2>$null
            $fetchFailed = $LASTEXITCODE -ne 0
        }
        $parentRef = $null; $parentName = $null; $parentSlug = $null
        $hasGh = [bool](Get-Command gh -ErrorAction SilentlyContinue)
        if (@(Invoke-RepoGit $trust remote 2>$null) -contains 'upstream') {
            $parentRef = Invoke-RepoGit $trust symbolic-ref --quiet --short 'refs/remotes/upstream/HEAD' 2>$null
            if (-not $parentRef) { $parentRef = @('upstream/main', 'upstream/master') | Where-Object { Invoke-RepoGit $trust rev-parse --verify --quiet $_ 2>$null } | Select-Object -First 1 }
            $parentName = $parentRef
            $parentSlug = Get-GitHubSlug (Invoke-RepoGit $trust remote get-url upstream 2>$null | Select-Object -First 1)
        } elseif ($hasGh -and ($originSlug = Get-GitHubSlug (Invoke-RepoGit $trust remote get-url origin 2>$null | Select-Object -First 1))) {
            $parent = gh api "repos/$originSlug" --method=GET --jq 'if .parent then .parent.full_name + " " + .parent.default_branch else empty end' 2>$null
            if ($parent -match '^([\w.-]+/[\w.-]+) ([\w./-]+)$') {
                $parentSlug = $Matches[1]
                $parentName = "$($Matches[1]) (GitHub parent, no upstream remote)"
                if (-not $NoFetch) {
                    Invoke-RepoGit $trust fetch --quiet --no-tags --no-write-fetch-head "https://github.com/$($Matches[1]).git" "+refs/heads/$($Matches[2]):refs/python-uv-doctor/parent" 2>$null
                    if ($LASTEXITCODE -ne 0) { $fetchFailed = $true }
                }
                if (Invoke-RepoGit $trust rev-parse --verify --quiet 'refs/python-uv-doctor/parent' 2>$null) { $parentRef = 'refs/python-uv-doctor/parent' }
            }
        }
        $parentBehind = if ($parentRef) { [int](Invoke-RepoGit $trust rev-list --count "HEAD..$parentRef" 2>$null) } else { 0 }
        $parentChanged = if ($parentBehind) { @(Invoke-RepoGit $trust diff --name-only "HEAD...$parentRef" '--' .python-version pyproject.toml uv.lock 2>$null) } else { @() }
        <#
          The fork's own PRs that the parent merged but the fork never took back. The usual
          trap: the fork carries its own copy of the PR's commits, so it looks current, while
          the parent's merge (often with a regenerated uv.lock) sits unmerged -- and every
          fix judged from the fork redoes or conflicts with it. gh's mergeCommit covers
          merge, squash and rebase merges; without gh, GitHub's merge subject is the fallback.
        #>
        $missedPrs = @()
        $openPrs = @()
        $forkRefsWithParent = @()
        if ($parentBehind) {
            # Whether the resync already happened elsewhere (another machine): any branch on
            # the fork's own remote that contains the parent. Said either way in the note.
            $forkRefsWithParent = @(Invoke-RepoGit $trust for-each-ref --contains $parentRef --format='%(refname:short)' refs/remotes/origin 2>$null |
                Where-Object { $_ -and $_ -ne 'origin/HEAD' -and $_ -ne 'origin' })
        }
        if ($parentBehind) {
            $owner = Get-OriginOwner $Proj
            $missing = {
                param($oid)
                Invoke-RepoGit $trust merge-base --is-ancestor $oid $parentRef 2>$null
                if ($LASTEXITCODE -ne 0) { return $false }
                Invoke-RepoGit $trust merge-base --is-ancestor $oid HEAD 2>$null
                return $LASTEXITCODE -ne 0
            }
            if ($parentSlug -and $owner -and $hasGh) {
                # Values bound with `=`, so neither can be read as a flag of its own.
                $missedPrs = @(gh pr list --repo=$parentSlug --author=$owner --state=merged --limit=50 --json=number,mergeCommit --jq '.[] | select(.mergeCommit) | "\(.number) \(.mergeCommit.oid)"' 2>$null |
                    Where-Object { $_ -match '^(\d+) ([0-9a-f]{40})$' -and (& $missing $Matches[2]) } | ForEach-Object { "#$(($_ -split ' ')[0])" })
                <#
                  The user's own open PRs to the parent that touch the interpreter files. A
                  resync or re-pin may already be in flight there -- or overtaken: measured,
                  a fork's FastMCP 4 + Python 3.14 PR sat open and conflicting after the
                  parent merged its own FastMCP 4 migration, crediting that PR, and kept its
                  Python cap. The PR then needs rebasing onto the parent and shrinking to
                  what the parent lacks, or closing, before the fork is resynced.
                #>
                $openPrs = @(gh pr list --repo=$parentSlug --author=$owner --state=open --limit=50 --json=number,title,mergeable,files --jq '.[] | select(any(.files[]; .path | test("^(pyproject\\.toml|uv\\.lock|\\.python-version)$"))) | "#\(.number) (\(.mergeable | ascii_downcase)): \(.title)"' 2>$null |
                    Where-Object { $_ -match '^#\d+ \(' })
            } elseif ($owner) {
                $missedPrs = @(Invoke-RepoGit $trust log --merges --format='%s' "HEAD..$parentRef" 2>$null |
                    Where-Object { $_ -match "^Merge pull request (#\d+) from $([regex]::Escape($owner))/" } | ForEach-Object { $Matches[1] })
            }
        }
        $up = Invoke-RepoGit $trust rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null
        $behind = if ($up) { [int](Invoke-RepoGit $trust rev-list --count "HEAD..$up" 2>$null) } else { 0 }
        $changed = if ($behind) { @(Invoke-RepoGit $trust diff --name-only "HEAD...$up" '--' .python-version pyproject.toml uv.lock 2>$null) } else { @() }
        $defaults = foreach ($r in @(Invoke-RepoGit $trust remote 2>$null) | Where-Object { $_ -in 'upstream', 'origin' }) {
            $ref = Invoke-RepoGit $trust symbolic-ref --quiet --short "refs/remotes/$r/HEAD" 2>$null
            if (-not $ref) { $ref = @("$r/main", "$r/master") | Where-Object { Invoke-RepoGit $trust rev-parse --verify --quiet $_ 2>$null } | Select-Object -First 1 }
            if (-not $ref) { continue }
            $rp = Invoke-RepoGit $trust show "${ref}:.python-version" 2>$null | Select-Object -First 1
            $db = [int](Invoke-RepoGit $trust rev-list --count "HEAD..$ref" 2>$null)
            <#
              What the default branch changed in the interpreter files since this checkout
              forked off it. A feature branch level with its own tracking branch still
              misses a re-pin or lock bump that landed on the default branch after it
              forked -- and it may have no pin of its own to compare. The tracking branch
              is skipped: $changed already covers it.
            #>
            $dc = if ($db -and $ref -ne $up) { @(Invoke-RepoGit $trust diff --name-only "HEAD...$ref" '--' .python-version pyproject.toml uv.lock 2>$null) } else { @() }
            [pscustomobject]@{ Ref = $ref; Pin = $(if ($rp) { $rp.Trim() }); Behind = $db; Changed = $dc }
        }
        $ahead = if ($up) { [int](Invoke-RepoGit $trust rev-list --count "$up..HEAD" 2>$null) } else { 0 }
        $forkRemote = @($defaults | Where-Object { $_.Ref -like 'origin/*' })[0].Ref
        $forkRemoteBehind = if ($parentRef -and $forkRemote -and $forkRemote -ne $parentRef) { [int](Invoke-RepoGit $trust rev-list --count "$forkRemote..$parentRef" 2>$null) }
        $state = [pscustomobject]@{
            PinStatus = Invoke-RepoGit $trust status --porcelain --ignore-submodules=all '--' .python-version 2>$null
            Upstream = $up; Behind = $behind; Ahead = $ahead; Changed = $changed; Defaults = @($defaults)
            ForkRemote = $forkRemote; ForkRemoteBehind = $forkRemoteBehind
            Parent = $parentName; ParentBehind = $parentBehind; ParentChanged = $parentChanged; MissedPrs = $missedPrs
            OpenPrs = $openPrs; ForkRefsWithParent = $forkRefsWithParent
            # Said either way, so a reader never has to ask whether the remote was looked at.
            FetchNote = $(if ($NoFetch) { ' (NOT fetched: -NoFetch; remote state may be stale)' }
                          elseif ($fetchFailed) { ' (fetch failed; remote state as of the last fetch)' }
                          else { ' (fetched just now)' })
        }
    }
    $CheckoutCache[$key] = $state
    return $state
}

function Get-StaleCheckoutNote {
    # Why a rebuild of this checkout would build the wrong thing, or $null.
    param($State)
    if (-not $State) { return $null }
    $why = @(
        if ($State.Untrusted) { "its git config runs commands or reaches the network on its own ($($State.Untrusted)), so the doctor ran no git here -- inspect that config" }
        if ($State.Changed) { "checkout is $($State.Behind) behind $($State.Upstream), which changes $($State.Changed -join ', ')$(if ($State.Ahead) { " -- and $($State.Ahead) ahead of it, so it has diverged: the remote branch was rewritten or those commits are unpushed; compare before resetting" })" }
        foreach ($d in $State.Defaults | Where-Object Changed) {
            "$($d.Ref) changed $($d.Changed -join ', ') since this branch forked off it ($($d.Behind) commits not on this branch$(if ($d.Pin) { "; it pins $($d.Pin)" }))"
        }
        if ($State.ParentChanged) { Get-ForkNote $State }
    )
    if ($why) { "$($why -join '; ')$($State.FetchNote)" }
}

function Get-ForkNote {
    # A fork behind its parent on the files that decide the interpreter: resync, do not patch.
    param($State)
    if ($State -and $State.ParentChanged) {
        <#
          Behind the parent is measured from HEAD, so a stale checkout of a fork that is
          itself current reads as a fork to resync. Measured: dicom-mcp's origin/master
          held all of upstream/master while the local master, left behind by a rewrite of
          the remote branch, was 9 behind it -- the fix was the checkout, not the fork.
        #>
        # Plain words with the real names: "parent" alone reads as jargon. $State.Parent is
        # the forked-from project's branch as fetched (upstream/main), the fork is origin.
        $p = $State.Parent
        $files = $State.ParentChanged -join ', '
        if ($State.ForkRemoteBehind -eq 0) {
            "this checkout lacks $($State.ParentBehind) commit(s) of $p (the project this fork was forked from), which change $files, but your fork's $($State.ForkRemote) already has them -- update the checkout from $($State.ForkRemote); the fork itself is in sync"
        } else {
            # Said either way, so nobody has to wonder whether it was done on another machine.
            $elsewhere = if ($State.ForkRefsWithParent) { " Already done from another machine: your fork's $(($State.ForkRefsWithParent) -join ', ') contains all of $p -- switch to or merge that branch instead of syncing again." }
                         elseif ($State.ForkRemote) { " Not done from another machine either: no branch of your fork on origin contains all of $p yet." }
            $prs = if ($State.OpenPrs) { " Your open pull request(s) to that project touch these files: $(($State.OpenPrs) -join '; ') -- settle them first: rebase onto $p and keep only what it lacks, or close." }
            "your fork lacks $($State.ParentBehind) commit(s) of $p (the project it was forked from), which change $files -- sync the fork with $p first; a local re-pin or lock bump may redo what $p already did.$elsewhere$prs"
        }
    }
}

function Get-NoInstallPackage {
    # "name version" of the locked package a failed `uv sync` could not install, or $null.
    param($Out)
    $text = $Out -join "`n"
    if ($text -match 'Failed to build `([^`=]+)==([^`]+)`') { return "$($Matches[1]) $($Matches[2])" }
    if ($text -match 'Distribution `([^`=]+)==([^`\s]+)[^`]*` can''t be installed') { return "$($Matches[1]) $($Matches[2])" }
}

$LockBlockerCache = @{}
function Get-LockBlocker {
    <#
      Whether the lock can be installed on a minor at all, asked before a rebuild or
      re-pin is offered. A lock written for the previous minor often pins a package with
      no wheel for the new one. Measured after the 3.15 switch: pywin32 311 (cp310-cp314
      only) made every "rebuildable" MCP server venv fail its rebuild, and a re-pin left
      the project unable to sync at all, while pywin32 312 already had the wheel.
      --dry-run plans the install from the lock and builds nothing, so no code of the
      repo runs; --no-python-downloads keeps the question from fetching a runtime.
    #>
    param([string]$Proj, [string]$Minor)
    if (-not $Minor -or -not (Test-RegularFile (Join-Path $Proj 'uv.lock'))) { return $null }
    $key = "$(Resolve-RealPath $Proj)|$Minor"
    if (-not $LockBlockerCache.ContainsKey($key)) {
        $out = uv sync --frozen --dry-run --no-python-downloads --directory $Proj --python $Minor 2>&1
        $LockBlockerCache[$key] = if ($LASTEXITCODE -ne 0) { Get-NoInstallPackage $out }
    }
    $LockBlockerCache[$key]
}

function Get-LockSourceBuild {
    <#
      Locked packages that ship wheels, but none for this minor: a sync builds them from
      source, and a compiled one usually refuses a minor newer than its release (PyO3,
      Cython). The dry run cannot see this, since an sdist counts as installable.
      Measured after the 3.15 switch: with pywin32 bumped, the same rebuilds failed next
      on rpds-py 0.30.0, then on watchfiles 1.1.1 -- one package per round, where the
      lock names them all at once. Not a blocker by itself: pyyaml 6.0.3 was on the list
      and built. Markers are not evaluated, so a package for another platform can show
      up; bumping it is harmless.
    #>
    param([string]$Proj, [string]$Minor)
    $lock = Join-Path $Proj 'uv.lock'
    if (-not $Minor -or -not (Test-RegularFile $lock)) { return }
    $n = ([version]$Minor).Minor
    $seen = foreach ($block in (Get-Content -LiteralPath $lock -Raw) -split '(?m)^\[\[package\]\]') {
        $wheels = @([regex]::Matches($block, '/([^/"]+)\.whl"') | ForEach-Object { $_.Groups[1].Value })
        if (-not $wheels -or $block -notmatch '(?m)^name = "([^"]+)"') { continue }
        $name = $Matches[1]
        $fits = $wheels | Where-Object {
            $tags = $_ -split '-'
            $py = $tags[-3] -split '\.'; $abi = $tags[-2]
            ($py -match '^py3') -or ($py -contains "cp3$n") -or
            ($abi -eq 'abi3' -and ($py | Where-Object { $_ -match '^cp3(\d+)$' -and [int]$Matches[1] -le $n }))
        }
        [pscustomobject]@{ Name = $name; Version = $(if ($block -match '(?m)^version = "([^"]+)"') { $Matches[1] }); Fits = [bool]$fits }
    }
    # A lock can hold two versions of a package, split by Python version: the older one
    # serves the older minors and is no finding when the newer one fits this minor.
    foreach ($g in $seen | Group-Object Name) {
        if (-not ($g.Group | Where-Object Fits)) { "$($g.Name) $(($g.Group.Version) -join '/')" }
    }
}

$PinnerCache = @{}
function Get-ExactPinner {
    <#
      Locked packages whose locked release requires $Name with `==`. Bumping $Name alone
      then resolves to the same version, so the bump has to name the pinner. Measured:
      pydantic 2.11.5 requires pydantic-core==2.33.2, so `uv lock --upgrade-package
      pydantic-core` left 2.33.2 (no 3.15 wheel, PyO3 0.24 refuses the build) in place.
      uv.lock records a dependency's name, not its specifier, so the specifier comes from
      PyPI's JSON API for the locked release; nothing of the repo runs. Only packages
      locked from pypi.org are asked. Offline, or on another index, no pinner is named.
    #>
    param([string]$Lock, [string]$Name)
    $norm = { param($n) ($n -replace '[-_.]+', '-').ToLowerInvariant() }
    $want = & $norm $Name
    foreach ($block in (Get-Content -LiteralPath $Lock -Raw) -split '(?m)^\[\[package\]\]') {
        if ($block -notmatch '(?m)^source = \{ registry = "https://pypi\.org/simple" \}') { continue }
        if ($block -notmatch '(?ms)^dependencies = \[(.*?)^\]') { continue }
        $deps = @([regex]::Matches($Matches[1], 'name = "([^"]+)"') | ForEach-Object { & $norm $_.Groups[1].Value })
        if ($want -notin $deps) { continue }
        if ($block -notmatch '(?m)^name = "([^"]+)"') { continue }
        $dep = $Matches[1]
        if ($block -notmatch '(?m)^version = "([^"]+)"') { continue }
        $key = "$dep==$($Matches[1])"
        if (-not $PinnerCache.ContainsKey($key)) {
            $PinnerCache[$key] = try { @((Invoke-RestMethod "https://pypi.org/pypi/$dep/$($Matches[1])/json" -TimeoutSec 10).info.requires_dist) } catch { @() }
        }
        $exact = $PinnerCache[$key] | Where-Object {
            $_ -match '^\s*([A-Za-z0-9][A-Za-z0-9._-]*)\s*(\[[^\]]*\])?\s*\(?\s*===?\s*[^,;]+\)?\s*(;|$)' -and (& $norm $Matches[1]) -eq $want
        }
        if ($exact) { $dep }
    }
}

function Get-UpgradeCommand {
    # `uv lock --upgrade-package ...` for these packages plus whatever pins one of them exactly.
    param([string]$Proj, [string[]]$Names)
    $lock = Join-Path $Proj 'uv.lock'
    $pinners = if (Test-RegularFile $lock) {
        foreach ($n in $Names) { foreach ($p in Get-ExactPinner $lock $n) { [pscustomobject]@{ Pinner = $p; Of = $n } } }
    }
    $all = @($Names) + @($pinners.Pinner) | Where-Object { $_ } | Select-Object -Unique
    $why = if ($pinners) { " ($(($pinners | ForEach-Object { "$($_.Pinner) pins $($_.Of) exactly" }) -join '; '))" }
    "uv lock $(($all | ForEach-Object { "--upgrade-package $_" }) -join ' ')$why"
}

function Get-SourceBuildNote {
    param([string]$Proj, [string]$Minor)
    $pkgs = @(Get-LockSourceBuild $Proj $Minor)
    if ($pkgs) {
        "; its lock has no $Minor wheel for $($pkgs -join ', ') -- a sync builds them from source, and a compiled one usually refuses a new minor; bump them first: $(Get-UpgradeCommand $Proj @($pkgs | ForEach-Object { $_.Split(' ')[0] })) (an uncommitted lock change)"
    }
}

function Get-LockBlockerNote {
    param([string]$Proj, [string]$Blocker, [string]$Minor)
    $remedy = if ($fork = Get-ForkNote (Get-CheckoutState $Proj)) { $fork }
              else { "move it forward: $(Get-UpgradeCommand $Proj @($Blocker.Split(' ')[0])) in that project (an uncommitted lock change; it helps once a release with a $Minor wheel exists)" }
    "uv.lock pins $Blocker, which has no $Minor wheel and does not build -- $remedy"
}

function Get-PrunePreview {
    <#
      `uv cache prune` has no dry run, so count what it would remove: buckets of an older
      layout version (wheels-v5 beside wheels-v6), cached environments, and archives no
      cache entry links to. A link is a symlink on Unix and, on Windows, a small file
      holding `archive-v0/<id>`. If no link is found at all although archives exist, the
      layout is one this does not understand -- report the prune as needed rather than
      claiming every archive is unused.
    #>
    param([string]$Cache)
    $buckets = @(Get-ChildItem -LiteralPath $Cache -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object Name -match '^(.+)-v(\d+)$' |
        ForEach-Object { [pscustomobject]@{ Dir = $_; Name = $Matches[1]; V = [int]$Matches[2] } })
    $current = $buckets | Group-Object Name | ForEach-Object { $_.Group | Sort-Object V -Descending | Select-Object -First 1 }
    $old = @($buckets | Where-Object { $_ -notin $current })
    $envs = @($current | Where-Object Name -eq 'environments' | ForEach-Object { Get-ChildItem -LiteralPath $_.Dir.FullName -Force -ErrorAction SilentlyContinue })
    $archiveDir = ($current | Where-Object Name -eq 'archive').Dir
    $archives = if ($archiveDir) { @(Get-ChildItem -LiteralPath $archiveDir.FullName -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object Name) } else { @() }
    # A source build keeps one dir per revision beside a pointer file (revision.rev/.http)
    # naming the current one; the others are dangling, and so are the archives only they link.
    $dangling = @(foreach ($b in $current | Where-Object Name -eq 'sdists') {
        Get-ChildItem -LiteralPath $b.Dir.FullName -Recurse -Force -File -Include revision.rev, revision.http -ErrorAction SilentlyContinue | ForEach-Object {
            $ptr = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($_.FullName))
            Get-ChildItem -LiteralPath $_.DirectoryName -Directory -Force | Where-Object { -not $ptr.Contains($_.Name) } | ForEach-Object FullName
        }
    })
    $refs = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($b in $current | Where-Object { $_.Name -notin 'archive', 'builds' }) {
        foreach ($f in Get-ChildItem -LiteralPath $b.Dir.FullName -Recurse -Force -ErrorAction SilentlyContinue) {
            if ($dangling -and ($dangling | Where-Object { Test-Under $f.FullName $_ })) { continue }
            if ($f.LinkType) {
                $t = $f.LinkTarget
                if ($t -match 'archive-v\d+[\\/]([\w-]+)[\\/]?$') { [void]$refs.Add($Matches[1]) }
            } elseif (-not $f.PSIsContainer -and $f.Length -gt 0 -and $f.Length -lt 256) {
                $txt = [IO.File]::ReadAllText($f.FullName)
                if ($txt -match '^\s*archive-v\d+[\\/]([\w-]+)\s*$') { [void]$refs.Add($Matches[1]) }
            }
        }
    }
    $unknown = $archives.Count -and -not $refs.Count
    $unref = if ($unknown) { 0 } else { @($archives | Where-Object { -not $refs.Contains($_) }).Count }
    $parts = @(
        if ($old) { "$($old.Count) outdated bucket(s) ($(($old.Dir.Name) -join ', '))" }
        if ($envs) { "$($envs.Count) cached environment(s)" }
        if ($dangling) { "$($dangling.Count) dangling source revision(s)" }
        if ($unref) { "$unref unreferenced archive(s)" }
        if ($unknown) { 'archives whose references this preview cannot read' }
    )
    [pscustomobject]@{
        Total = $old.Count + $envs.Count + $dangling.Count + $unref + [int]$unknown
        Summary = "removes $($parts -join ', ')"
    }
}

#region discovery ------------------------------------------------------------------

if (-not $ProjectRoot) { $ProjectRoot = Get-ClaudeSourceRoot }
$UvPythonDir = Resolve-RealPath ((uv python dir 2>$null) | Select-Object -Last 1)
$UvBinDir = Resolve-RealPath ((uv python dir --bin 2>$null) | Select-Object -Last 1)
$UvCacheDir = (uv cache dir 2>$null) | Select-Object -Last 1
$UvToolDir = (uv tool dir 2>$null) | Select-Object -Last 1
$UvConfigDir = if ($IsWindows) { Join-Path $env:APPDATA 'uv' }
               elseif ($env:XDG_CONFIG_HOME) { Join-Path $env:XDG_CONFIG_HOME 'uv' }
               else { Join-Path $UserHome '.config/uv' }

$CheckoutCache = @{}
$RepoTrustCache = @{}
# An empty dir of our own to pin config-parsing git calls to. A fresh random name, created
# here -- New-Item fails rather than reuse one someone planted in a shared temp dir.
$NeutralDir = Join-Path ([IO.Path]::GetTempPath()) "python-uv-doctor-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $NeutralDir -ErrorAction Stop | Out-Null
# Inherited repo-pinning variables would override the --git-dir each call names.
Remove-Item env:GIT_DIR, env:GIT_WORK_TREE, env:GIT_COMMON_DIR, env:GIT_INDEX_FILE, env:GIT_OBJECT_DIRECTORY, env:GIT_ALTERNATE_OBJECT_DIRECTORIES, env:GIT_CEILING_DIRECTORIES -ErrorAction SilentlyContinue
# Fetches must fail rather than prompt for credentials.
$env:GIT_TERMINAL_PROMPT = '0'; $env:GCM_INTERACTIVE = 'never'
<#
  The script runs git in repos it did not set up. Environment-scoped config outranks
  every config file, so these guards hold for every git call below, in vetted repos too:
    * core.fsmonitor / core.hooksPath -- commands on status and on ref updates. The hooks
      dir is one nobody else can populate (/tmp is shared on Unix, so not the temp dir).
    * protocol.* -- transports by allowlist, https and ssh only: shuts ext:: (runs a
      command), file:// and path remotes (a \\host\share remote hands its host the NTLM
      hash) and git:// (core.gitProxy runs a command).
    * submodule recursion -- fetch recurses on demand by default and status inspects
      submodule worktrees, each running git under a submodule config
      (.git/modules/<name>/config) that Get-RepoTrust never read.
    * auto-gc and maintenance -- a fetch may spawn them, with their own command hooks.
#>
$GitGuards = [ordered]@{
    'core.fsmonitor'           = 'false'
    'core.hooksPath'           = $(if ($IsWindows) { Join-Path $env:LOCALAPPDATA 'python-uv-doctor\no-hooks' } else { '/dev/null' })
    'protocol.allow'           = 'never'
    'protocol.https.allow'     = 'always'
    'protocol.ssh.allow'       = 'always'
    'fetch.recurseSubmodules'  = 'false'
    'submodule.recurse'        = 'false'
    'gc.auto'                  = '0'
    'maintenance.auto'         = 'false'
}
function Set-GitGuard {
    # Writes the guards as GIT_CONFIG_* -- all of them, or all but the named keys.
    param([string[]]$Except)
    Get-ChildItem env:GIT_CONFIG_KEY_*, env:GIT_CONFIG_VALUE_* -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item "env:$($_.Name)" }
    $i = 0
    foreach ($k in $GitGuards.Keys | Where-Object { $_ -notin $Except }) {
        Set-Item "env:GIT_CONFIG_KEY_$i" $k; Set-Item "env:GIT_CONFIG_VALUE_$i" $GitGuards[$k]; $i++
    }
    $env:GIT_CONFIG_COUNT = "$i"
}
Set-GitGuard
if (-not $env:GIT_SSH_COMMAND) { $env:GIT_SSH_COMMAND = 'ssh -o BatchMode=yes -o ConnectTimeout=10' }

function Get-PythonInventory {
    $installed = @(uv python list --only-installed --output-format json 2>$null | ConvertFrom-Json)
    $script:systemPy = @($installed | Where-Object {
        $_.path -and -not (Test-Under (Resolve-RealPath $_.path) $UvPythonDir) -and
        $_.path -notmatch 'WindowsApps' -and $_.implementation -eq 'cpython' -and $_.version -notmatch '[a-z]' -and
        # Another app's private uv runtime (registered under PEP 514 as Astral/CPython...):
        # not a system Python, and not ours to touch -- dev-disk-reclaim's territory.
        $_.path -notmatch '[\\/]cpython-\d+\.\d+[^\\/]*[\\/]' -and
        # uv's bin-dir trampolines (python3.11.exe) -- possibly written by such an app's uv.
        -not ($UvBinDir -and (Test-Under (Resolve-RealPath $_.path) $UvBinDir))
    } | Sort-Object { [version]$_.version } -Descending | Sort-Object { Resolve-RealPath $_.path } -Unique |
        Sort-Object { [version]$_.version } -Descending)
    $script:managed = $installed | Where-Object { $_.path -and (Test-Under (Resolve-RealPath $_.path) $UvPythonDir) } |
        ForEach-Object {
            $real = Resolve-RealPath (Split-Path (Resolve-RealPath $_.path) -Parent)
            if (-not $IsWindows -and (Split-Path $real -Leaf) -eq 'bin') { $real = Split-Path $real -Parent }
            [pscustomobject]@{ Key = $_.key; Version = $_.version; Dir = $real }
        } | Sort-Object Dir -Unique
    $script:SystemMinor = if ($systemPy) { Get-Minor $systemPy[0].version }
    # Without a system Python the newest managed minor is the best baseline available.
    $script:BaselineMinor = if ($SystemMinor) { $SystemMinor } elseif ($managed) { ($managed | ForEach-Object { Get-Minor $_.Version } | Sort-Object -Descending)[0] }
}
Get-PythonInventory

#endregion

#region 0. system Python -----------------------------------------------------------

<#
  Everything below aligns on the newest system minor, so that minor has to be current
  first: a system Python that is a minor behind, or a patch behind on its minor, is what
  the scanner flags next. The target is the newest stable CPython minor uv knows of
  (its download list follows python.org within days); the patch is whatever the package
  manager ships, which can trail uv's by one -- uv's is not the bar for a system install.
#>
$latestMinor = @(uv python list --only-downloads --output-format json 2>$null | ConvertFrom-Json |
    Where-Object { $_.implementation -eq 'cpython' -and $_.variant -eq 'default' -and $_.version -notmatch '[a-z]' } |
    ForEach-Object { Get-Minor $_.version } | Sort-Object -Descending)[0]
$wingetArgs = @('-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
$pkgId = if ($latestMinor) { if ($IsWindows) { "Python.Python.$latestMinor" } elseif ($IsMacOS) { "python@$latestMinor" } }
$hasPm = if ($IsWindows) { [bool](Get-Command winget -ErrorAction SilentlyContinue) } elseif ($IsMacOS) { [bool](Get-Command brew -ErrorAction SilentlyContinue) } else { $false }
$sysNow = if ($systemPy) { "$($systemPy[0].version) ($($systemPy[0].path))" } else { 'none' }

# uv lists a new minor days to weeks before winget/brew package it (measured: uv had 3.15.0
# while winget's newest was Python.Python.3.14). Until then the install cannot succeed, so
# stay on the system minor and keep only its patch current.
if ($hasPm -and $SystemMinor -and $SystemMinor -lt $latestMinor) {
    $shipped = if ($IsWindows) {
        (winget show --id $pkgId -e --accept-source-agreements --disable-interactivity 2>&1) -and $LASTEXITCODE -eq 0
    } else { $null = brew info $pkgId 2>&1; $LASTEXITCODE -eq 0 }
    if (-not $shipped) {
        Add-Finding 'System' 'OK' "system Python -> $latestMinor" "uv offers $latestMinor, but the package manager has no $pkgId yet -- staying on $SystemMinor; re-run once it ships"
        $latestMinor = $SystemMinor
        $pkgId = if ($IsWindows) { "Python.Python.$latestMinor" } else { "python@$latestMinor" }
    }
}

if (-not $latestMinor) {
    Add-Finding 'System' 'Failed' 'newest CPython minor' 'uv python list --only-downloads returned nothing -- offline? Later steps align on the installed system Python as is.'
} elseif ($SystemMinor -and $SystemMinor -gt $latestMinor) {
    Add-Finding 'System' 'OK' "system Python $($systemPy[0].version)" "ahead of uv's newest stable minor $latestMinor"
} elseif (-not $SystemMinor -or $SystemMinor -lt $latestMinor) {
    $cmd = if ($IsWindows) { "winget install --id $pkgId --scope user" } elseif ($IsMacOS) { "brew install $pkgId" } else { "your distro's python$latestMinor package (or deadsnakes)" }
    if (-not $hasPm) {
        Add-Finding 'System' 'Todo' "system Python -> $latestMinor" "currently: $sysNow -- install $latestMinor ($cmd), then re-run"
    } elseif ($Apply) {
        $out = if ($IsWindows) { winget install --id $pkgId --scope user @wingetArgs 2>&1 } else { brew install $pkgId 2>&1 }
        $ok = $LASTEXITCODE -eq 0
        Get-PythonInventory
        if ($ok -and $SystemMinor -eq $latestMinor) {
            Add-Finding 'System' 'Done' "system Python $($systemPy[0].version)" "installed with $cmd (was: $sysNow); every step below aligns on $latestMinor"
        } else {
            Add-Finding 'System' 'Failed' $cmd "$(($out | Select-Object -Last 2) -join ' ') -- uv does not see a system $latestMinor yet; later steps align on $(if ($SystemMinor) { $SystemMinor } else { 'nothing' })"
        }
    } else {
        Add-Finding 'System' 'Fix' "system Python -> $latestMinor" "currently: $sysNow, a minor behind -- $cmd; every step below then aligns on $latestMinor"
    }
} elseif ($hasPm) {
    # On the newest minor: keep its patch current. Older system minors are step 6's.
    if ($IsWindows) {
        $avail = (winget list --id $pkgId -e --upgrade-available --accept-source-agreements --disable-interactivity 2>&1) -match [regex]::Escape($pkgId)
        $cmd = "winget upgrade --id $pkgId"
    } else {
        $avail = [bool](brew outdated $pkgId 2>$null)
        $cmd = "brew upgrade $pkgId"
    }
    if (-not $avail) {
        Add-Finding 'System' 'OK' "system Python $($systemPy[0].version)" "newest minor; no newer patch from the package manager"
    } elseif ($Apply) {
        $out = if ($IsWindows) { winget upgrade --id $pkgId @wingetArgs 2>&1 } else { brew upgrade $pkgId 2>&1 }
        $ok = $LASTEXITCODE -eq 0
        Get-PythonInventory
        Add-Finding 'System' ($(if ($ok) { 'Done' } else { 'Failed' })) "system Python $($systemPy[0].version)" "$(if ($ok) { "patched with $cmd (was: $sysNow)" } else { ($out | Select-Object -Last 2) -join ' ' })"
    } else {
        Add-Finding 'System' 'Fix' "system Python $($systemPy[0].version)" "a newer $latestMinor patch is available -- $cmd"
    }
} else {
    Add-Finding 'System' 'OK' "system Python $($systemPy[0].version)" "newest minor; patch level is the OS package manager's"
}

#endregion

#region 1. guard -------------------------------------------------------------------

$guardName = 'PIP_REQUIRE_VIRTUALENV'
if ($IsWindows) {
    $guardOk = [Environment]::GetEnvironmentVariable($guardName, 'User') -eq 'true'
    $guardWhere = 'user environment'
} else {
    $profiles = @('.profile', '.zshenv') | ForEach-Object { Join-Path $UserHome $_ }
    $guardOk = -not ($profiles | Where-Object { -not ((Test-Path $_) -and (Select-String -LiteralPath $_ -Pattern "^\s*export\s+$guardName=true" -Quiet)) })
    $guardWhere = '~/.profile and ~/.zshenv'
}
if ($guardOk) {
    Add-Finding 'Guard' 'OK' $guardName "set in $guardWhere"
} elseif ($Apply) {
    if ($IsWindows) {
        [Environment]::SetEnvironmentVariable($guardName, 'true', 'User')
    } else {
        foreach ($f in $profiles) {
            if ((Test-Path $f) -and (Select-String -LiteralPath $f -Pattern "^\s*export\s+$guardName=true" -Quiet)) { continue }
            Add-Content -LiteralPath $f -Value "`n# python-uv-doctor: block bare pip installs outside a virtualenv`nexport $guardName=true"
        }
    }
    $env:PIP_REQUIRE_VIRTUALENV = 'true'
    Add-Finding 'Guard' 'Done' $guardName "set in $guardWhere (new shells pick it up)"
} else {
    Add-Finding 'Guard' 'Fix' $guardName "not set in $guardWhere -- a bare pip install lands in a global site-packages"
}

#endregion

#region 2. preference --------------------------------------------------------------

$uvToml = Join-Path $UvConfigDir 'uv.toml'
$tomlText = if (Test-Path -LiteralPath $uvToml) { Get-Content -LiteralPath $uvToml -Raw } else { '' }
$prefRx = '(?m)^\s*python-preference\s*=\s*"([^"]*)"\s*$'
$curPref = if ($tomlText -match $prefRx) { $Matches[1] } else { $null }
if (-not $SystemMinor) {
    $hint = if ($IsWindows) { 'winget install Python.Python.3.14' } elseif ($IsMacOS) { 'brew install python' } else { 'your distro package manager' }
    Add-Finding 'Preference' 'Todo' 'no system Python' "uv has nothing to prefer over its own downloads. Install one ($hint), then re-run."
} elseif ($curPref -eq 'system') {
    Add-Finding 'Preference' 'OK' 'python-preference = "system"' $uvToml
} elseif ($Apply) {
    $new = if ($curPref) { $tomlText -replace $prefRx, 'python-preference = "system"' }
           else { "python-preference = `"system`"`n" + $tomlText }
    New-Item -ItemType Directory -Force -Path $UvConfigDir | Out-Null
    [IO.File]::WriteAllText($uvToml, ($new.TrimEnd() + "`n"))
    Add-Finding 'Preference' 'Done' 'python-preference = "system"' "$uvToml (was: $(if ($curPref) { $curPref } else { 'unset = managed' }))"
} else {
    Add-Finding 'Preference' 'Fix' 'python-preference' "is '$(if ($curPref) { $curPref } else { 'managed (default)' })': any downloaded runtime wins over system Python $SystemMinor"
}

#endregion

#region 3. global pin --------------------------------------------------------------

$globalPinFile = Join-Path $UvConfigDir '.python-version'
$curPin = if (Test-Path -LiteralPath $globalPinFile) { (Get-Content -LiteralPath $globalPinFile -TotalCount 1).Trim() }
if (-not $BaselineMinor) {
    Add-Finding 'GlobalPin' 'Todo' 'no Python at all' 'Install a system Python first.'
} elseif ($curPin -and (Get-Minor $curPin) -eq $BaselineMinor) {
    Add-Finding 'GlobalPin' 'OK' "global pin $curPin" $globalPinFile
} elseif ($Apply) {
    $out = uv python pin --global "$BaselineMinor" 2>&1
    if ($LASTEXITCODE -eq 0) { Add-Finding 'GlobalPin' 'Done' "global pin $BaselineMinor" "was: $(if ($curPin) { $curPin } else { 'none' })" }
    else { Add-Finding 'GlobalPin' 'Failed' 'uv python pin --global' ($out -join ' ') }
} else {
    Add-Finding 'GlobalPin' 'Fix' "global pin -> $BaselineMinor" "currently: $(if ($curPin) { $curPin } else { 'none' }) -- uvx/uv run outside a project pick whatever is newest-managed"
}

#endregion

#region 4. venvs -------------------------------------------------------------------

$venvCfgs = @(Find-Files -Roots $ProjectRoot -Name 'pyvenv.cfg')
$venvs = foreach ($cfg in $venvCfgs) {
    $c = Read-PyvenvCfg $cfg
    $venvDir = Split-Path $cfg -Parent
    $proj = Split-Path $venvDir -Parent
    $homeReal = Resolve-RealPath $c['home']
    $isManaged = Test-Under $homeReal $UvPythonDir
    $unc = $c['unc-home']
    $broken = -not ($c['home'] -and (Test-Path -LiteralPath $c['home']))
    $minor = Get-Minor ($c['version_info'] ?? $c['version'])
    # On a system Python older than the newest one -- the scanner flags that interpreter too.
    $oldSystem = -not $isManaged -and -not $broken -and $minor -and $SystemMinor -and $minor -lt $SystemMinor
    $pinFile = Join-Path $proj '.python-version'
    $pin = if (Test-RegularFile $pinFile) { (Get-Content -LiteralPath $pinFile -TotalCount 1).Trim() }
    $req = Get-RequiresPython $proj
    $lock = Test-RegularFile (Join-Path $proj 'uv.lock')
    $replaceable = $SystemMinor -and (Test-MinorAllowed $req $SystemMinor) -and
                   (-not $pin -or (Get-Minor $pin) -eq $SystemMinor)
    <#
      A capped project (requires-python excludes the system minor) legitimately stays on a
      managed runtime, but on the newest minor it allows and through uv's minor alias. A
      venv whose home is an exact-patch dir (cpython-3.13.16-...) never follows `uv python
      upgrade`, so it alone keeps the old patch installed once a newer one is there.
      Measured: Zammad-MCP's .venv held 3.13.16 after 3.13.17 arrived for a uv tool.
    #>
    $target = if ($replaceable) { $SystemMinor }
              elseif (($isManaged -or $broken) -and $SystemMinor -and -not $pin) {
                  foreach ($m in $SystemMinor.Minor..8) { if (Test-MinorAllowed $req ([version]"3.$m")) { [version]"3.$m"; break } }
              }
    $patch = if (($c['version_info'] ?? $c['version']) -match '^\s*(\d+\.\d+\.\d+)') { [version]$Matches[1] }
    $onOldPatch = $isManaged -and $target -and $minor -eq $target -and $patch -and
                  (Split-Path ($c['home'] -replace '[\\/](bin|Scripts)$', '') -Leaf) -match '^[a-z]+-\d+\.\d+\.\d+' -and
                  ($managed | Where-Object { (Get-Minor $_.Version) -eq $minor -and [version]$_.Version -gt $patch })
    # A broken venv whose requires-python excludes the system minor goes to the newest
    # minor the spec allows too, whatever its dead home was: measured, a venv left on an
    # uninstalled system 3.14 by a project capped at <3.14 was otherwise only reported,
    # and the next `uv run` rebuilt it on whichever older managed runtime was installed.
    $capped = ($isManaged -or $broken) -and $target -and -not $replaceable -and ($broken -or $minor -lt $target -or $onOldPatch)
    # A broken venv is rebuilt only where a healthy one would be: on the minor its pin and
    # requires-python allow. Rebuilt on the system minor against a lower pin, the next uv
    # command in the project replaces it and downloads the pinned minor -- the very runtime
    # this script exists to keep away.
    $rebuild = -not $unc -and ((Split-Path $venvDir -Leaf) -eq '.venv') -and $lock -and ((($broken -or $isManaged -or $oldSystem) -and $replaceable) -or $capped -or
                ($broken -and -not $SystemMinor -and -not $pin))
    # A rebuild from a checkout behind its upstream builds the old lock, and may redo a
    # rebuild or re-pin already pushed from another machine. Update first. A venv kept on
    # a managed runtime or an older system Python by its cap or pin is checked too: the
    # remote may have lifted that cap already (Zammad-MCP: origin/main dropped `<3.14`
    # while the checkout, diverged by a force-push, still had it).
    $staleNote = if ($rebuild -or ($lock -and ($isManaged -or $oldSystem))) { Get-StaleCheckoutNote (Get-CheckoutState $proj) }
    [pscustomobject]@{
        Venv = $venvDir; Project = $proj; Home = $c['home']; HomeReal = $homeReal; Managed = $isManaged; Broken = $broken; OldSystem = $oldSystem
        Minor = $minor; Pin = $pin; Requires = $req; Locked = $lock; Stale = $staleNote; Unc = $unc; Capped = $capped
        Target = $(if ($replaceable -or $capped) { $target }); OnOldPatch = $onOldPatch
        Rebuild = $rebuild -and -not $staleNote
    }
}

# A rebuild runs the project's build code, so only projects the user named are rebuilt.
$rebuildWanted = @($RebuildProject | Where-Object { $_ } | ForEach-Object { Resolve-RealPath $_ })
$rebuildable = @($venvs | Where-Object Rebuild | ForEach-Object { Resolve-RealPath $_.Project })
# A venv already on a live non-managed interpreter is where a rebuild would leave it,
# e.g. when -RebuildProject is repeated on a second run.
$settled = @($venvs | Where-Object { (Split-Path $_.Venv -Leaf) -eq '.venv' -and -not $_.Managed -and -not $_.Broken -and -not $_.OldSystem } |
             ForEach-Object { Resolve-RealPath $_.Project })
foreach ($rp in $RebuildProject | Where-Object { $_ -and (Resolve-RealPath $_) -notin $rebuildable }) {
    if ((Resolve-RealPath $rp) -in $settled) { Add-Finding 'Venv' 'OK' $rp 'already on a system Python; nothing to rebuild' $rp }
    else { Add-Finding 'Venv' 'Failed' $rp 'not reported as rebuildable; left unchanged' $rp }
}

foreach ($v in $venvs | Where-Object { $_.Managed -or $_.Broken -or $_.OldSystem }) {
    $why = if ($v.Broken) { 'interpreter is gone' } elseif ($v.OldSystem) { "on system $($v.Minor), older than $SystemMinor" }
           elseif ($v.OnOldPatch) { "on uv-managed $($v.Minor) through an exact-patch home, older than the installed newest patch; requires-python '$($v.Requires)' excludes $SystemMinor" }
           elseif ($v.Capped) { "on uv-managed $($v.Minor); requires-python '$($v.Requires)' excludes $SystemMinor but allows $($v.Target)" }
           else { "on uv-managed $($v.Minor)" }
    $onText = if ($v.Broken -and -not $SystemMinor) { 'a fresh runtime' } elseif ($v.Capped) { "uv-managed $($v.Target) (minor alias, follows uv python upgrade)" } else { "system $SystemMinor" }
    if (-not $v.Rebuild) {
        $isDotVenv = (Split-Path $v.Venv -Leaf) -eq '.venv'
        if ($v.Broken -and -not $v.Unc -and $isDotVenv -and -not $v.Locked) {
            <#
              Its interpreter is gone, so it runs nothing, and with no uv.lock there is
              nothing to rebuild it from faithfully: delete it. The project recreates it
              from its own requirements when next worked on. Never through a link: a
              recursive delete must not reach outside the project.
            #>
            $item = Get-Item -LiteralPath $v.Venv -Force -ErrorAction SilentlyContinue
            if ($item.LinkType) { Add-Finding 'Venv' 'Decision' $v.Venv "$why; no uv.lock, but .venv is a $($item.LinkType) to $($item.Target) -- inspect it; not deleted" $v.Venv; continue }
            if (-not $Apply) { Add-Finding 'Venv' 'Fix' $v.Venv "$why; no uv.lock to rebuild it from -- delete the dead venv" $v.Venv; continue }
            $holders = @(Get-ProcessUnder @($v.Venv))
            if ($holders) { Add-Finding 'Venv' 'Blocked' $v.Venv "in use by PID $(($holders.Id) -join ', ') ($(($holders.ProcessName | Sort-Object -Unique) -join ', '))" $v.Venv; continue }
            Remove-Item -LiteralPath $v.Venv -Recurse -Force -ErrorAction SilentlyContinue
            $gone = -not (Test-Path -LiteralPath $v.Venv)
            Add-Finding 'Venv' $(if ($gone) { 'Done' } else { 'Failed' }) $v.Venv "$why; no uv.lock -- $(if ($gone) { 'deleted the dead venv' } else { 'could not delete all of the dead venv' })" $v.Venv
            $v.HomeReal = $null
            continue
        }
        $reason = if ($v.Unc) { "home is not a plain local path ($($v.Unc)), not followed -- inspect this venv, it may be planted" }
                  elseif ($v.Stale) { "$($v.Stale) -- bring the checkout up to date (pull, merge the default branch or switch to it, or resync the fork), then re-run" }
                  elseif (-not $isDotVenv) { 'not a project .venv' }
                  elseif (-not $v.Locked) { 'no uv.lock -- cannot be rebuilt faithfully; delete it by hand if unused' }
                  elseif ($v.Pin -and $v.Broken) { "pinned to $($v.Pin) by .python-version, so a rebuild on $SystemMinor would be replaced by the next uv command here -- settle the project's Pin finding first, then re-run" }
                  elseif ($v.Pin) { "pinned to $($v.Pin) by .python-version" }
                  elseif ($v.Broken) { "requires-python '$($v.Requires)' excludes $SystemMinor -- recreate it with uv sync in the project, which fetches a runtime the project allows" }
                  else { "requires-python '$($v.Requires)' excludes $SystemMinor" }
        $status = if ($v.Stale -or ($v.Broken -and $isDotVenv -and -not $v.Unc)) { 'Todo' }
                  elseif ($v.Broken -or -not $v.Locked) { 'Decision' } else { 'OK' }
        Add-Finding 'Venv' $status $v.Venv "$why; kept: $reason" $v.Venv
        continue
    }
    $tgt = if ($v.Target) { "$($v.Target)" } elseif ($SystemMinor) { "$SystemMinor" }
    if ($blocker = Get-LockBlocker $v.Project $tgt) {
        # Not rebuildable after all, so it also keeps counting as a user of its interpreter.
        $v.Rebuild = $false
        Add-Finding 'Venv' 'Todo' $v.Venv "$why; kept: $(Get-LockBlockerNote $v.Project $blocker $tgt); then re-run with -RebuildProject" $v.Venv
        continue
    }
    if ((Resolve-RealPath $v.Project) -notin $rebuildWanted) {
        $owner = Get-OriginOwner $v.Project
        Add-Finding 'Venv' 'Todo' $v.Venv "$why; rebuildable on $onText$(if ($owner) { " (origin owner: $owner)" }) -- uv sync runs this repo's build code; pass -RebuildProject to rebuild$(Get-SourceBuildNote $v.Project $tgt)" $v.Venv
        continue
    }
    if (-not $Apply) {
        Add-Finding 'Venv' 'Fix' $v.Venv "$why; rebuild with uv sync on $onText$(Get-SourceBuildNote $v.Project $tgt)" $v.Venv
        continue
    }
    $holders = @(Get-ProcessUnder @($v.Venv))
    if ($holders) {
        Add-Finding 'Venv' 'Blocked' $v.Venv "in use by PID $(($holders.Id) -join ', ') ($(($holders.ProcessName | Sort-Object -Unique) -join ', '))" $v.Venv
        continue
    }
    # Move aside rather than delete, so a failed sync can put it back.
    $bak = "$($v.Venv).bak-$(Get-Date -Format yyyyMMddHHmmss)"
    try { Move-Item -LiteralPath $v.Venv -Destination $bak -ErrorAction Stop }
    catch { Add-Finding 'Venv' 'Blocked' $v.Venv "could not move aside: $($_.Exception.Message)" $v.Venv; continue }
    # Name the minor: with an older system Python still installed, uv's own pick could be it.
    # A bare minor (never a patch) is also what makes uv record its minor alias as home.
    $pyArgs = if ($v.Target) { @('--python', "$($v.Target)") } elseif ($SystemMinor) { @('--python', "$SystemMinor") } else { @() }
    <#
      Without the git guards: uv checks a git dependency out of its own cache with a local
      `git clone <cache db> <checkout>`, which protocol.allow=never refuses ("transport
      'file' not allowed"). Measured on a dev dependency from a git source. The guards
      protect the script's own git calls in the scanned repos; this clone runs in uv's
      cache, and the user already consented to this sync running the project's code.
    #>
    Get-ChildItem env:GIT_CONFIG_KEY_*, env:GIT_CONFIG_VALUE_* -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item "env:$($_.Name)" }
    Remove-Item env:GIT_CONFIG_COUNT -ErrorAction SilentlyContinue
    try { $out = uv sync --frozen --directory $v.Project @pyArgs 2>&1; $syncExit = $LASTEXITCODE }
    finally { Set-GitGuard }
    if ($syncExit -eq 0) {
        Remove-Item -LiteralPath $bak -Recurse -Force -ErrorAction SilentlyContinue
        $newCfg = Read-PyvenvCfg (Join-Path $v.Venv 'pyvenv.cfg')
        $newMinor = Get-Minor $newCfg['version_info']
        Add-Finding 'Venv' 'Done' $v.Venv "rebuilt: $($v.Minor) -> $newMinor$(if ($v.Capped) { ' through the minor alias' }) (default groups only; re-add extras with uv sync --all-extras if used)" $v.Venv
        <#
          The new home, not none: step 6 counts it as a user. A rebuild onto a managed
          runtime (a capped project's newest allowed minor) needs that runtime kept.
          Measured: with the home cleared, the same run uninstalled the cpython-3.13 it
          had just rebuilt a capped venv on, and the next uv command rebuilt it on 3.12.
        #>
        $v.Home = $newCfg['home']; $v.HomeReal = Resolve-RealPath $newCfg['home']
    } else {
        if (Test-Path -LiteralPath $v.Venv) { Remove-Item -LiteralPath $v.Venv -Recurse -Force -ErrorAction SilentlyContinue }
        Move-Item -LiteralPath $bak -Destination $v.Venv
        # The usual cause: the lock pins a package with no wheel for the new minor whose
        # source build refuses it (pydantic-core 2.33 -> PyO3 0.24 caps at 3.13).
        $pkg = Get-NoInstallPackage $out
        $hint = if ($pkg) { "; $(Get-LockBlockerNote $v.Project $pkg $tgt), then rebuild$(Get-SourceBuildNote $v.Project $tgt)" }
        # uv ends with a `hint:` line; the cause is in its `error:` and `fatal:` lines.
        $cause = @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^(error|fatal):' })
        $cause = if ($cause) { $cause -join ' ' } else { ($out | Select-Object -Last 2) -join ' ' }
        Add-Finding 'Venv' 'Failed' $v.Venv "uv sync failed, original restored$hint$(if (-not $pkg) { ": $cause" })" $v.Venv
    }
}

#endregion

#region 5. upgrade managed runtimes still in use ----------------------------------

# Runs after the rebuilds on purpose: upgrading a minor that step 4 just moved every
# venv off would download a patch release only for step 6 to uninstall it again.
#
# Only an env whose home is uv's minor alias (cpython-3.13-...) follows an upgrade. One
# built from an exact-patch pin records the versioned dir (cpython-3.13.15-...) and stays
# put, so upgrading for it downloads a runtime nothing uses -- which step 6 then removes
# on the next run. Its lever is the pin, not the upgrade. A minor whose installed patch
# is already the newest uv knows of needs no upgrade either.
$toolCfgs = if ($UvToolDir -and (Test-Path $UvToolDir)) { @(Find-Files -Roots @($UvToolDir) -Name 'pyvenv.cfg' -MaxDepth 2) } else { @() }
$managedUsers = @(
    $venvs | Where-Object { $_.Managed -and $_.HomeReal -and -not $_.Rebuild } |
        ForEach-Object { [pscustomobject]@{ By = $_.Venv; Home = $_.Home; Minor = $_.Minor } }
    $toolCfgs | ForEach-Object {
        $c = Read-PyvenvCfg $_
        if (Test-Under (Resolve-RealPath $c['home']) $UvPythonDir) {
            [pscustomobject]@{ By = "uv tool $(Split-Path (Split-Path $_ -Parent) -Leaf)"; Home = $c['home']; Minor = Get-Minor $c['version_info'] }
        }
    }
) | Where-Object Minor
$inUseMinors = foreach ($m in @($managedUsers.Minor | Sort-Object -Unique)) {
    $installedTop = @($managed | Where-Object { (Get-Minor $_.Version) -eq $m } | Sort-Object { [version]$_.Version } -Descending)[0]
    # Same implementation/platform/variant as the installed runtime: compare keys past the version.
    $suffix = if ($installedTop) { $installedTop.Key -replace '^[^-]+-[\d.]+', '' }
    $latest = @(uv python list "$m" --all-versions --output-format json 2>$null | ConvertFrom-Json |
        Where-Object { $suffix -and $_.key.EndsWith($suffix) -and $_.version -notmatch '[a-z]' } |
        Sort-Object { [version]$_.version } -Descending)[0]
    if ($installedTop -and $latest -and [version]$latest.version -le [version]$installedTop.Version) {
        Add-Finding 'Upgrade' 'OK' "managed $m" "already on the newest patch, $($installedTop.Version)"
        continue
    }
    $users = @($managedUsers | Where-Object Minor -eq $m)
    $aliasUsers = @($users | Where-Object { (Split-Path ($_.Home -replace '[\\/](bin|Scripts)$', '') -Leaf) -match '^[a-z]+-\d+\.\d+-' })
    if (-not $aliasUsers) {
        $newer = if ($latest) { "$($latest.version) is out, but " } else { '' }
        Add-Finding 'Upgrade' 'OK' "managed $m" "$($newer)no upgrade: every user pins an exact patch and would stay put ($(($users.By | Select-Object -First 3) -join '; ')) -- the lever is that project's pin"
        continue
    }
    $m
}
if ($inUseMinors) {
    $minorArgs = @($inUseMinors | ForEach-Object { "$_" })
    if ($Apply) {
        $out = uv python upgrade @minorArgs 2>&1
        if ($LASTEXITCODE -eq 0) { Add-Finding 'Upgrade' 'Done' "uv python upgrade $minorArgs" (($out | Select-Object -Last 2) -join ' ') }
        else { Add-Finding 'Upgrade' 'Failed' "uv python upgrade $minorArgs" (($out | Select-Object -Last 3) -join ' ') }
    } else {
        Add-Finding 'Upgrade' 'Fix' "uv python upgrade $minorArgs" 'patches the managed minors venvs or uv tools still run on'
    }
}

#endregion

#region pins -----------------------------------------------------------------------

$pins = @(Find-Files -Roots $ProjectRoot -Name '.python-version' -MaxDepth 4)
$repinnable = @{}
$alreadyPinned = @{}
foreach ($pf in $pins) {
    $proj = Split-Path $pf -Parent
    $pin = (Get-Content -LiteralPath $pf -TotalCount 1).Trim()
    $pm = Get-Minor $pin
    if ($SystemMinor -and $pm -and $pm -ge $SystemMinor) { $alreadyPinned[(Resolve-RealPath $proj)] = $pin }
    if (-not $SystemMinor -or -not $pm -or $pm -ge $SystemMinor) { continue }
    $req = Get-RequiresPython $proj
    $st = Get-CheckoutState $proj
    $notes = @()
    $stale = $false
    if ($st.Untrusted) { $notes += "git config not trusted: $($st.Untrusted)"; $stale = $true }
    elseif ($st) {
        if ($st.PinStatus -match '^\?\?') { $notes += 'pin is an untracked local file'; $stale = $true }
        elseif ($st.PinStatus) { $notes += "pin is an uncommitted local edit (committed: $((Invoke-RepoGit (Get-RepoTrust $proj) show 'HEAD:.python-version' 2>$null | Select-Object -First 1)))"; $stale = $true }
        if ($st.Changed -contains '.python-version') { $notes += "$($st.Upstream) changes the pin, checkout $($st.Behind) behind"; $stale = $true }
        foreach ($d in $st.Defaults) {
            $notes += "$($d.Ref) pins $(if ($d.Pin) { $d.Pin } else { 'nothing' })$(if ($d.Behind) { ", checkout $($d.Behind) behind" })"
            if (-not $d.Pin -or (Get-Minor $d.Pin) -gt $pm) { $stale = $true }
        }
        if ($st.ParentBehind -and -not $st.ParentChanged) { $notes += "fork's parent $($st.Parent) is $($st.ParentBehind) ahead, without pin/lock changes" }
    }
    $gitNote = if ($notes) { " [$($notes -join '; ')$($st.FetchNote)]" } else { '' }
    if ($stale) {
        # Checked before requires-python: a legitimate cap must not hide a stale pin.
        Add-Finding 'Pin' 'Todo' $proj "pins $pin locally, but the checkout is not what the repo pins$gitNote -- revert the pin (git checkout -- .python-version) and/or update the checkout, then re-run; do not re-pin" $proj
        continue
    }
    $fork = Get-ForkNote $st
    if ($fork) {
        # Upstream may already have re-pinned, or moved the lock past what blocks the system minor.
        Add-Finding 'Pin' 'Todo' $proj "pins $pin; $fork$gitNote -- do not re-pin before that" $proj
        continue
    }
    if (-not (Test-MinorAllowed $req $SystemMinor)) {
        Add-Finding 'Pin' 'OK' $proj "pins $pin; requires-python '$req' excludes $SystemMinor, so a managed runtime is legitimate here$gitNote" $proj
        continue
    }
    if ($blocker = Get-LockBlocker $proj "$SystemMinor") {
        Add-Finding 'Pin' 'Todo' $proj "pins $pin; a re-pin to $SystemMinor would leave this project unable to sync: $(Get-LockBlockerNote $proj $blocker "$SystemMinor")$gitNote -- do not re-pin before that" $proj
        continue
    }
    $repinnable[(Resolve-RealPath $proj)] = $pf
    $owner = Get-OriginOwner $proj
    Add-Finding 'Pin' 'Todo' $proj "pins $pin, though requires-python '$req' allows $SystemMinor$(if ($owner) { " (origin owner: $owner)" }) -- any uv command here downloads $pm$gitNote$(Get-SourceBuildNote $proj "$SystemMinor")" $proj
}
foreach ($rp in $RepinProject) {
    $key = Resolve-RealPath $rp
    if ($alreadyPinned.ContainsKey($key)) {
        Add-Finding 'Pin' 'OK' $rp "already pins $($alreadyPinned[$key]); nothing to re-pin" $rp
        continue
    }
    if (-not $repinnable.ContainsKey($key)) {
        Add-Finding 'Pin' 'Failed' $rp 'not reported as re-pinnable; left unchanged' $rp
        continue
    }
    if ($Apply) {
        # Re-checked at write time: the file may have been swapped for a link since the scan.
        if (-not (Test-RegularFile $repinnable[$key])) { Add-Finding 'Pin' 'Failed' $rp '.python-version is no longer a plain file; left unchanged' $rp; continue }
        [IO.File]::WriteAllText($repinnable[$key], "$SystemMinor`n")
        Add-Finding 'Pin' 'Done' $rp "re-pinned to $SystemMinor (uncommitted change; recreate its venv with uv sync)" $rp
    } else {
        Add-Finding 'Pin' 'Fix' $rp "would re-pin to $SystemMinor" $rp
    }
}

#endregion

#region forks ----------------------------------------------------------------------

<#
  Only repos the steps above already inspected -- those with a low pin or a rebuild
  candidate, i.e. a finding -- are judged here; no repo is fetched or queried for this
  alone. That is deliberate: git and gh run inside a repo only where the doctor has
  something to fix there, which keeps both the attack surface and the run time small.
  It is also where a missed realignment matters -- the fix about to be judged.
#>
$repoRoots = @($CheckoutCache.Keys | Where-Object { $CheckoutCache[$_] } | ForEach-Object {
        $t = Get-RepoTrust $_
        if ($t) { [pscustomobject]@{ Root = $t.Root; Proj = $_ } }
    } | Sort-Object Root -Unique)
foreach ($rr in $repoRoots) {
    $root = $rr.Root
    $st = $CheckoutCache[$rr.Proj]
    if ($st.Untrusted) {
        Add-Finding 'Git' 'Todo' $root "its git config runs commands or reaches the network on its own ($($st.Untrusted)), so the doctor ran no git here -- inspect .git/config; if the keys are yours, this repo is simply skipped" $root
        continue
    }
    if (-not $st -or -not $st.MissedPrs) { continue }
    # The fork's remote already holds the parent: only the checkout is behind, and its
    # venv and pin findings say so.
    if ($st.ForkRemoteBehind -eq 0) { continue }
    $files = if ($st.ParentChanged) { ", among them changes to $($st.ParentChanged -join ', ')" } else { '' }
    Add-Finding 'Fork' 'Todo' $root "not realigned with its parent $($st.Parent) since it merged your PR(s) $($st.MissedPrs -join ', '): $($st.ParentBehind) commit(s) behind$files$($st.FetchNote) -- merge the parent into the fork's default branch (check git merge-tree --write-tree --name-only HEAD <parent> first; hand conflicts to the user), push, then re-run" $root
}

#endregion

#region MCP launchers --------------------------------------------------------------

$mcpConfigs = @(
    Join-Path $UserHome '.claude.json'
    Join-Path $UserHome '.claude/settings.json'
    if ($IsWindows) { Join-Path $env:APPDATA 'Claude/claude_desktop_config.json' }
    elseif ($IsMacOS) { Join-Path $UserHome 'Library/Application Support/Claude/claude_desktop_config.json' }
    else { Join-Path $UserHome '.config/Claude/claude_desktop_config.json' }
) + @(Get-ChildItem (Join-Path $UserHome '.claude/plugins') -Recurse -Filter '.mcp.json' -File -ErrorAction SilentlyContinue | ForEach-Object FullName)
foreach ($f in $mcpConfigs | Where-Object { $_ -and (Test-Path -LiteralPath $_) }) {
    $hits = Select-String -LiteralPath $f -Pattern '"(--python|-p)"\s*,\s*"(3\.\d+)|"UV_PYTHON"\s*:\s*"([^"]+)' -AllMatches
    foreach ($h in $hits) {
        $ver = $h.Matches[0].Groups[2].Value + $h.Matches[0].Groups[3].Value
        if ($SystemMinor -and (Get-Minor $ver) -lt $SystemMinor) {
            Add-Finding 'McpLauncher' 'Todo' $f "line $($h.LineNumber) pins Python $ver -- each launch keeps that runtime alive" $f
        }
    }
}

#endregion

#region 6. orphaned runtimes -------------------------------------------------------

# Re-audit now: which runtimes qualify depends on what step 4 just rebuilt.
$backlinks = @($venvs | Where-Object { $_.HomeReal -and -not ($_.Rebuild -and -not $Apply) } | ForEach-Object { [pscustomobject]@{ Home = $_.HomeReal; By = $_.Venv } }) +
             @($toolCfgs | ForEach-Object { [pscustomobject]@{ Home = Resolve-RealPath (Read-PyvenvCfg $_)['home']; By = "uv tool $(Split-Path (Split-Path $_ -Parent) -Leaf)" } })
if ($Apply) { $managed = @(uv python list --only-installed --output-format json 2>$null | ConvertFrom-Json) |
    Where-Object { $_.path -and (Test-Under (Resolve-RealPath $_.path) $UvPythonDir) } | ForEach-Object {
        $real = Resolve-RealPath (Split-Path (Resolve-RealPath $_.path) -Parent)
        if (-not $IsWindows -and (Split-Path $real -Leaf) -eq 'bin') { $real = Split-Path $real -Parent }
        [pscustomobject]@{ Key = $_.key; Version = $_.Version; Dir = $real } } | Sort-Object Dir -Unique }

function Get-ToolMove {
    # Where each uv tool can move: the newest minor its own Requires-Python allows.
    param([string[]]$Tool)
    foreach ($t in $Tool) {
        $spec = Get-ToolRequiresPython $t
        $target = foreach ($m in $SystemMinor.Minor..8) { if (Test-MinorAllowed $spec ([version]"3.$m")) { "3.$m"; break } }
        [pscustomobject]@{ Tool = $t; Target = $target; Spec = $spec; Running = @(Get-ProcessUnder @(Join-Path $UvToolDir $t)) }
    }
}

function Get-ToolMoveText {
    # The upgrade commands for those moves. -Stay names a minor the tools are already on:
    # a tool capped at it has nowhere to go and is said to stay.
    param($Moves, [string]$Stay)
    $go = @($Moves | Where-Object { $_.Target -and $_.Target -ne $Stay })
    $cmds = $go | Group-Object Target | ForEach-Object { "uv tool upgrade $(($_.Group.Tool) -join ' ') --python $($_.Name)" }
    $notes = @(
        foreach ($mv in $go | Where-Object { $_.Spec -and $_.Target -ne "$SystemMinor" }) { "$($mv.Tool) requires-python '$($mv.Spec)'" }
        foreach ($mv in $Moves | Where-Object { $_.Target -and $_.Target -eq $Stay }) { "$($mv.Tool) requires-python '$($mv.Spec)' caps it at $Stay -- it stays" }
        foreach ($mv in $Moves | Where-Object { -not $_.Target }) { "$($mv.Tool): no minor its requires-python allows -- leave it" }
        foreach ($mv in $Moves | Where-Object Running) { "$($mv.Tool) is running (PID $(($mv.Running.Id) -join ', ')) -- quit its host app first" }
    )
    "$(if ($cmds) { "move them with: $($cmds -join '; ') (naming the minor is what rebuilds the env; plain --all upgrades packages only)" } else { 'none of them can move' })$(if ($notes) { "; $($notes -join '; ')" })"
}

foreach ($rt in $managed) {
    $users = @($backlinks | Where-Object { $_.Home -and (Test-Under $_.Home $rt.Dir) })
    $rtMinor = Get-Minor $rt.Version
    # A managed baseline (no system Python) must keep its newest runtime.
    $isBaseline = -not $SystemMinor -and $rtMinor -eq $BaselineMinor -and
                  -not ($managed | Where-Object { (Get-Minor $_.Version) -eq $rtMinor -and [version]$_.Version -gt [version]$rt.Version })
    <#
      A runtime held ONLY by uv tool environments stays until the tools move. Plain
      `uv tool upgrade --all` does not move them: measured, it upgraded all 78 packages of
      a tool and left it on the same 3.12.12, still pinning that runtime. Only naming the
      minor rebuilds the env. A Decision, not a Fix: moving a tool to another interpreter
      can break it, so -Apply never does it.
    #>
    $toolOnly = $users -and -not ($users | Where-Object { $_.By -notlike 'uv tool *' })
    if ($toolOnly -and $SystemMinor -and $rtMinor -ne $SystemMinor -and -not $isBaseline) {
        <#
          One target per tool, from its own Requires-Python -- never a blanket --all to the
          system minor. Measured: mcp-zammad caps at <3.14, so `--all --python 3.14` would
          have failed it; its move is to the newest minor it allows (3.13), which shares the
          runtime a capped project venv already keeps. A running tool is named: its upgrade
          fails until its host app (often Claude Desktop) quits.
        #>
        $moves = @(Get-ToolMove @($users.By | Sort-Object -Unique | ForEach-Object { $_ -replace '^uv tool ', '' }))
        # A tool already on the newest patch of the newest minor its requires-python allows
        # has nowhere to move; `uv tool upgrade --python <that minor>` would rebuild it onto
        # this same runtime. On an older patch, that same command does move it.
        $newestPatch = -not ($managed | Where-Object { (Get-Minor $_.Version) -eq $rtMinor -and [version]$_.Version -gt [version]$rt.Version })
        if ($newestPatch -and -not ($moves | Where-Object { -not $_.Target -or [version]$_.Target -ne $rtMinor })) {
            Add-Finding 'Runtime' 'OK' $rt.Key "kept, used by $(($users.By | Sort-Object -Unique) -join '; ') -- already the newest minor allowed by requires-python $(($moves | ForEach-Object { "'$($_.Spec)'" } | Sort-Object -Unique) -join ', ')" $rt.Dir
            continue
        }
        Add-Finding 'Runtime' 'Todo' $rt.Key "kept only by $(($users.By | Sort-Object -Unique) -join '; ') -- $(Get-ToolMoveText $moves), then re-run" $rt.Dir
        continue
    }
    if ($users -or $isBaseline) {
        $by = if ($users) { "used by $($users.Count): $(($users.By | Select-Object -First 3) -join '; ')$(if ($users.Count -gt 3) { '; ...' })" } else { 'baseline runtime' }
        Add-Finding 'Runtime' 'OK' $rt.Key "kept, $by" $rt.Dir
        continue
    }
    # A process launched through the alias reports the alias path, not the runtime's.
    $aliases = @(Get-ChildItem $UvPythonDir -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.LinkType -and (Resolve-RealPath $_.FullName) -eq $rt.Dir } | ForEach-Object FullName)
    $procs = @(Get-ProcessUnder (@($rt.Dir) + $aliases))
    if ($procs) {
        Add-Finding 'Runtime' 'Blocked' $rt.Key "no venv uses it, but PID $(($procs.Id | Sort-Object -Unique) -join ', ') ($(($procs.ProcessName | Sort-Object -Unique) -join ', ')) runs on it -- close that app (often an MCP server in Claude Desktop or an editor), then re-run" $rt.Dir
    } elseif ($Apply) {
        $out = uv python uninstall $rt.Key 2>&1
        if ($LASTEXITCODE -eq 0) { Add-Finding 'Runtime' 'Done' $rt.Key 'uninstalled (uv re-downloads on demand)' $rt.Dir }
        else { Add-Finding 'Runtime' 'Failed' $rt.Key (($out | Select-Object -Last 2) -join ' ') $rt.Dir }
    } else {
        Add-Finding 'Runtime' 'Fix' $rt.Key 'nothing uses it (after the venv rebuilds) -- uv python uninstall' $rt.Dir
    }
}

function Get-LeftoverCli {
    # Console scripts of a site-packages, grouped by the package that owns them --
    # the package name is what `uv tool install` takes, the script name what repos call.
    # Defined above the older-system-Python loop, its first caller: a script-level call
    # only sees functions defined earlier in the file.
    param([string]$Dir)
    $site = Join-Path $Dir 'Lib\site-packages'
    $live = @(Get-ChildItem (Join-Path $Dir 'Scripts') -Filter '*.exe' -File -ErrorAction SilentlyContinue | ForEach-Object BaseName)
    Get-ChildItem $site -Directory -Filter '*.dist-info' -ErrorAction SilentlyContinue | ForEach-Object {
        $ep = Join-Path $_.FullName 'entry_points.txt'
        if (-not (Test-Path -LiteralPath $ep)) { return }
        $inSection = $false
        $names = foreach ($line in Get-Content -LiteralPath $ep) {
            if ($line -match '^\s*\[(.+)\]') { $inSection = $Matches[1] -eq 'console_scripts'; continue }
            if ($inSection -and $line -match '^\s*([\w.-]+)\s*=') { $Matches[1] }
        }
        $names = @($names | Where-Object { $_ -in $live -and $_ -notmatch '^(pip|pip3(\.\d+)?|uv|uvx|uvw)$' })
        if ($names) { [pscustomobject]@{ Package = ($_.Name -replace '-[^-]+\.dist-info$', ''); Scripts = $names } }
    }
}

<#
  An older system minor is flagged just like a managed runtime, but it is not uv's to
  remove: it may serve tools outside the scanned roots (py -3.12, a pgAdmin plugin, a
  script with a shebang). A Decision, never -Apply. Only interpreters a package manager
  installed for the user are offered; an OS-owned one (/usr/bin, Xcode) is left alone.
#>
foreach ($sp in $systemPy | Where-Object { $SystemMinor -and (Get-Minor $_.version) -lt $SystemMinor }) {
    $m = Get-Minor $sp.version
    $dir = Resolve-RealPath (Split-Path (Resolve-RealPath $sp.path) -Parent)
    if (-not $IsWindows -and (Split-Path $dir -Leaf) -eq 'bin') { $dir = Split-Path $dir -Parent }
    $cmd = if ($IsWindows) { "winget uninstall --id Python.Python.$m -e" }
           elseif ($IsMacOS -and $sp.path -match '^/(opt/homebrew|usr/local)/') { "brew uninstall python@$m" }
    if (-not $cmd) { continue }
    $users = @($backlinks | Where-Object { $_.Home -and (Test-Under $_.Home $dir) })
    <#
      uv tools are named in full with their move: no other finding lists the tools on a
      system Python, and they are the users a venv rebuild never reaches. Measured: of 15
      users of system 3.14, four were tools (pre-commit among them) hidden behind "...".
    #>
    $venvUsers = @($users | Where-Object { $_.By -notlike 'uv tool *' })
    $tools = @($users.By | Where-Object { $_ -like 'uv tool *' } | Sort-Object -Unique | ForEach-Object { $_ -replace '^uv tool ', '' })
    $by = if ($users) {
        @(
            if ($venvUsers) { "$($venvUsers.Count) venv(s): $(($venvUsers.By | Select-Object -First 3) -join '; ')$(if ($venvUsers.Count -gt 3) { '; ...' }) -- rebuild those first" }
            if ($tools) { "$($tools.Count) uv tool(s): $($tools -join ', ') -- $(Get-ToolMoveText (Get-ToolMove $tools) "$m"), and smoke-test each" }
        ) -join '; ' | ForEach-Object { "still used by $_; " }
    } else { 'no scanned venv uses it (after the rebuilds) -- ' }
    <#
      Globally pip-installed packages go with the interpreter, and so do their console
      scripts on PATH. Measured: uv itself was a `pip install uv` into system 3.12, so
      uninstalling 3.12 would have removed the very tool this script drives.
    #>
    $onPath = @(Get-Command uv, uvx -All -CommandType Application -ErrorAction SilentlyContinue | Where-Object { Test-Under $_.Source $dir })
    # Read from its site-packages on disk rather than by running `python -m pip list`:
    # nothing here needs to execute an interpreter to learn what is installed in it.
    $globals = @(Get-LeftoverCli $dir | ForEach-Object Package)
    $carry = @(
        if ($onPath) { "uv ITSELF runs from it ($($onPath[0].Source)) -- install standalone uv first (winget install astral-sh.uv), or the uninstall removes uv" }
        if ($globals) { "$($globals.Count) globally pip-installed package(s) with console scripts go with it ($(($globals | Select-Object -First 8) -join ', ')$(if ($globals.Count -gt 8) { ', ...' })) -- move the CLIs you use to uv tool install --python $SystemMinor" }
    )
    $carryNote = if ($carry) { " BEFORE removing: $($carry -join '; ')." } else { '' }
    Add-Finding 'Runtime' 'Decision' "system Python $($sp.version)" "older than system $SystemMinor; $($by)remove with: $cmd (check for other users first: py -$m, scheduled tasks, app plugins).$carryNote" $dir
}

<#
  An uninstalled system Python leaves Lib\ and Scripts\ behind when anything was
  pip-installed into it, and the installer does not take its PATH entries back.
  Measured: winget uninstall Python.Python.3.12 left 454 MB and a Scripts\ dir first on
  PATH, whose pip-installed uv.exe (a native binary, so still working) shadowed the
  standalone uv, while pre-commit.exe & co. pointed at a python.exe that was gone.
#>
function Get-CliUsage {
    <#
      Where a CLI is still called: a script, CI file, task runner or MCP config that runs
      it, in the scanned roots or the Claude configs. pyproject.toml is not searched -- a
      dependency is not a call. pre-commit is judged by its own config files and by the
      installed git hooks that fall back to the pre-commit on PATH: a hook whose
      INSTALL_PYTHON is gone, or lacks pre_commit, runs whatever `pre-commit` PATH yields.
    #>
    param([string[]]$Names, [string[]]$Roots, [string[]]$ExtraFiles)
    # Local callers only: CI runners (.github/workflows, .gitlab-ci.yml) bring their own
    # Python, and package.json names Node tools that share names (dotenv). A name counts
    # only in command position -- line start, after ; | & ( $( or a backtick, or as an
    # MCP "command" -- so `uv run fastmcp`, which uses the project venv's copy, does not.
    $files = @(Get-ChildItem $Roots -Recurse -Depth 3 -File -Force -ErrorAction SilentlyContinue -Include `
        *.ps1, *.psm1, *.sh, *.bash, *.cmd, *.bat, Makefile, justfile, Taskfile.yml, tox.ini, noxfile.py,
        .mcp.json, mcp.json, tasks.json |
        Where-Object { $_.FullName -notmatch '[\\/](\.venv|venv|node_modules|\.git|site-packages|dist|build)[\\/]' } |
        # A symlinked file in a clone could point the read at a share; only plain files.
        ForEach-Object FullName | Where-Object { Test-RegularFile $_ })
    $files += @($ExtraFiles | Where-Object { $_ -and (Test-RegularFile $_) })
    $usage = @{}
    foreach ($n in $Names) { $usage[$n] = [System.Collections.Generic.List[string]]::new() }
    if ($files) {
        $rx = '(?:^\s*(?:-\s+|\$\s+|@?)|[;|&(`]\s*|\$\(\s*|"command"\s*:\s*"|\bexec\s+)(' + (($Names | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(\.exe)?(?=[\s"'';)|&]|$)'
        foreach ($hit in Select-String -LiteralPath $files -Pattern $rx -AllMatches -ErrorAction SilentlyContinue) {
            foreach ($m in $hit.Matches) { if (-not $usage[$m.Groups[1].Value].Contains($hit.Path)) { $usage[$m.Groups[1].Value].Add($hit.Path) } }
        }
    }
    [pscustomobject]@{ Usage = $usage; PreCommit = $(if ('pre-commit' -in $Names) { Get-PreCommitHook $Roots }) }
}

function Test-UsesPrek {
    # Whether a repo runs its hooks with prek rather than pre-commit. Both read the same
    # .pre-commit-config.yaml, so the config alone does not tell; the dev dependencies,
    # a prek.toml, the contributing guide or prek's own hook moved aside do.
    param([string]$Dir, [string]$LegacyText)
    if ($LegacyText -match 'File generated by prek') { return $true }
    if (Test-RegularFile (Join-Path $Dir 'prek.toml')) { return $true }
    $py = Join-Path $Dir 'pyproject.toml'
    if ((Test-RegularFile $py) -and (Select-String -LiteralPath $py -Pattern '["'']prek(?=[\s"''<>=~!;\[]|$)' -Quiet)) { return $true }
    $cg = Join-Path $Dir 'CONTRIBUTING.md'
    (Test-RegularFile $cg) -and [bool](Select-String -LiteralPath $cg -Pattern '\bprek install\b' -Quiet)
}

function Get-PreCommitHook {
    <#
      Repos with a pre-commit config; those whose pre-commit hook cannot run on its own
      recorded interpreter (gone, or without pre_commit); and those that run their hooks
      with prek but whose hook is not a working prek one. A prek hook has no
      INSTALL_PYTHON, so it must never be judged by pre-commit's template: measured, a
      fresh prek hook was reported as broken and `pre-commit install` was offered over it.
      Run over a prek hook, that install moves prek's hook to pre-commit.legacy and calls
      it from its own; on Windows pre-commit cannot start that `#!/bin/sh` script
      ("Executable `/bin/sh` not found"), so every commit fails. It is also the runner
      drift python-project-audit reports.
    #>
    param([string[]]$Roots)
    $cfgs = @(Get-ChildItem $Roots -Depth 2 -Filter '.pre-commit-config.yaml' -File -Force -ErrorAction SilentlyContinue)
    $prekOnPath = [bool](Get-Command prek -CommandType Application -ErrorAction SilentlyContinue)
    $prek = [System.Collections.Generic.List[object]]::new()
    $fallback = @(foreach ($c in $cfgs) {
        # Through the vetted git dir, never <repo>\.git\hooks directly: a .git symlink to
        # \\host\share would be followed on the way to the hook, and Test-RegularFile only
        # inspects the last component. Hooks live in the common dir of a worktree.
        $t = Get-RepoTrust $c.DirectoryName
        if (-not $t -or -not $t.Safe -or -not $t.CommonDir) { continue }
        $hook = Join-Path $t.CommonDir 'hooks/pre-commit'
        if (-not (Test-LocalOnlyPath $hook) -or -not (Test-RegularFile $hook)) { continue }
        $hookText = Get-Content -LiteralPath $hook -Raw
        $legacy = Join-Path $t.CommonDir 'hooks/pre-commit.legacy'
        $legacyText = if ((Test-LocalOnlyPath $legacy) -and (Test-RegularFile $legacy)) { Get-Content -LiteralPath $legacy -Raw }
        if ($hookText -match 'File generated by prek') {
            # Same caution as INSTALL_PYTHON below: the path is never touched unless local.
            $pp = if ($hookText -match '(?m)^PREK="([^"\r\n]*)"') { $Matches[1] }
            $live = $prekOnPath -or ($pp -and (Test-LocalOnlyPath $pp) -and (Test-Path -LiteralPath $pp -PathType Leaf))
            if (-not $live) { $prek.Add([pscustomobject]@{ Root = $c.DirectoryName; Why = 'its prek hook names a prek that is gone, and no prek is on PATH'; Legacy = $null; LegacyIsPrek = $false }) }
            continue
        }
        if (Test-UsesPrek $c.DirectoryName $legacyText) {
            # `prek install -f` overwrites the hook and removes pre-commit.legacy, so both
            # must be positively a generator's: pre-commit's header in the hook, prek's in
            # the legacy file -- the header line itself, not the phrase anywhere in it.
            # A hand-written hook or another tool's shim (husky, lefthook) is never replaced.
            $isPreCommit = $hookText -match '(?m)^# File generated by pre-commit: https://pre-commit\.com\s*$'
            $legacyIsPrek = $legacyText -match '(?m)^# File generated by prek: https://github\.com/j178/prek\s*$'
            $why = if (-not $isPreCommit) { "the repo runs its hooks with prek, but its pre-commit hook is neither prek's nor pre-commit's generated one" }
                   else { "pre-commit's hook is installed, though the repo runs its hooks with prek$(if ($legacyIsPrek) { "; it calls prek's own hook as pre-commit.legacy, which pre-commit cannot start on Windows (/bin/sh)" })" }
            $prek.Add([pscustomobject]@{ Root = $c.DirectoryName; Why = $why; Legacy = $(if ($legacyText) { $legacy }); LegacyIsPrek = $legacyIsPrek; Foreign = -not $isPreCommit; Hook = $hook })
            continue
        }
        $ip = Select-String -LiteralPath $hook -Pattern "^INSTALL_PYTHON='?([^'\r\n]*)" | ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -First 1
        # The path comes from a file in someone's repo: never run it, and never touch it
        # unless it is local -- a Test-Path on \\host\share alone hands that host the NTLM
        # hash. Every path derived from it below is checked the same way before use.
        if ($ip -and -not (Test-LocalOnlyPath $ip)) { continue }
        # Test-LocalOnlyPath vetted every link on the way, so following one is safe now --
        # and a POSIX venv's bin/python is a link.
        if (-not $ip -or -not (Test-Path -LiteralPath $ip -PathType Leaf)) { $c.DirectoryName; continue }
        $envRoot = Split-Path (Split-Path $ip -Parent) -Parent
        $libDir = Join-Path $envRoot 'lib'
        $site = @(Join-Path $envRoot 'Lib/site-packages') +
                @(if (-not $IsWindows -and (Test-LocalOnlyPath $libDir)) { Get-ChildItem -LiteralPath $libDir -Directory -Filter 'python*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'site-packages' } })
        $marker = $site | ForEach-Object { Join-Path $_ 'pre_commit/__init__.py' } | Where-Object { (Test-LocalOnlyPath $_) -and (Test-RegularFile $_) }
        if (-not $marker) { $c.DirectoryName }
    })
    [pscustomobject]@{ Configs = $cfgs.Count; Fallback = $fallback; Prek = $prek }
}

<#
  A dir the scanner found before, which a later run must still see after its PATH
  entries are gone: the standard per-user and all-users install roots are scanned too.
#>
if ($IsWindows) {
    $pathScopes = @{ User = [Environment]::GetEnvironmentVariable('Path', 'User'); Machine = [Environment]::GetEnvironmentVariable('Path', 'Machine') }
    $candidates = @($pathScopes.Values | ForEach-Object { $_ -split ';' } | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') } |
                    Where-Object { $_ -match '\\Python3\d+(\\Scripts)?$' } | ForEach-Object { $_ -replace '\\Scripts$', '' }) +
                  @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Programs\Python'), $env:ProgramFiles -Directory -Filter 'Python3*' -ErrorAction SilentlyContinue | ForEach-Object FullName)
    $orphans = @($candidates | Sort-Object -Unique | Where-Object { (Test-Path -LiteralPath $_) -and -not (Test-Path -LiteralPath (Join-Path $_ 'python.exe')) })
    $reinstallWanted = @($ReinstallTool | Where-Object { $_ })
    $removeWanted = @($RemoveLeftover | Where-Object { $_ } | ForEach-Object { Resolve-RealPath $_ })
    foreach ($o in $orphans) {
        $leaf = Split-Path $o -Leaf
        $isOrphanEntry = { param($e) $e -and (($e.TrimEnd('\') -replace '\\Scripts$', '') -eq $o) }
        $entries = @(foreach ($scope in 'User', 'Machine') { $pathScopes[$scope] -split ';' | Where-Object { & $isOrphanEntry $_ } | ForEach-Object { [pscustomobject]@{ Scope = $scope; Entry = $_ } } })

        # 1. PATH: unattended once uv lives somewhere else too -- the leftover uv.exe still
        # runs, so dropping it is safe only when the standalone one takes over.
        $uvs = @(Get-Command uv -All -CommandType Application -ErrorAction SilentlyContinue)
        $uvElse = @($uvs | Where-Object { -not (Test-Under $_.Source $o) })
        $shadowNote = if ($uvs -and (Test-Under $uvs[0].Source $o)) { "uv resolves to its leftover $($uvs[0].Source)$(if ($uvElse) { ", shadowing $($uvElse[0].Source)" })" } else { $null }
        if ($entries) {
            if (-not $uvElse -and ($uvs | Where-Object { Test-Under $_.Source $o })) {
                Add-Finding 'Leftover' 'Todo' "$leaf on PATH" "interpreter uninstalled, but uv runs only from its leftover $($uvs[0].Source) -- install standalone uv (winget install astral-sh.uv), then re-run" $o
            } elseif ($entries | Where-Object Scope -eq 'Machine') {
                Add-Finding 'Leftover' 'Todo' "$leaf on PATH" "interpreter uninstalled, but the machine PATH still lists $(($entries | Where-Object Scope -eq 'Machine').Entry -join '; ') -- remove from an elevated shell$(if ($shadowNote) { "; $shadowNote" })" $o
            } elseif ($Apply) {
                $kept = ($pathScopes.User -split ';' | Where-Object { $_ -and -not (& $isOrphanEntry $_) }) -join ';'
                [Environment]::SetEnvironmentVariable('Path', $kept, 'User')
                $env:PATH = ($env:PATH -split ';' | Where-Object { $_ -and -not (& $isOrphanEntry $_) }) -join ';'
                $now = @(Get-Command uv -All -CommandType Application -ErrorAction SilentlyContinue)[0]
                Add-Finding 'Leftover' 'Done' "$leaf off PATH" "removed from the user PATH: $($entries.Entry -join '; ') (new shells pick it up); uv now resolves to $($now.Source)" $o
            } else {
                Add-Finding 'Leftover' 'Fix' "$leaf off PATH" "interpreter uninstalled, but the user PATH still lists $($entries.Entry -join '; ')$(if ($shadowNote) { " -- $shadowNote" }) -- drop the entries" $o
            }
        }

        # 2. Dead CLIs: which still have callers. Reinstalled as uv tools only on request.
        $clis = @(Get-LeftoverCli $o)
        if ($clis) {
            $u = Get-CliUsage -Names @($clis.Scripts) -Roots $ProjectRoot -ExtraFiles $mcpConfigs
            $have = @(uv tool list 2>$null | Where-Object { $_ -match '^(\S+) v' } | ForEach-Object { $Matches[1] })
            $rows = foreach ($c in $clis) {
                $callers = @($c.Scripts | ForEach-Object { $u.Usage[$_] } | Where-Object { $_ } | Sort-Object -Unique)
                $ev = @(
                    if ($c.Scripts -contains 'pre-commit' -and $u.PreCommit) {
                        "$($u.PreCommit.Configs) .pre-commit-config.yaml"
                        if ($u.PreCommit.Fallback) { "hooks falling back to PATH in $(($u.PreCommit.Fallback | ForEach-Object { Split-Path $_ -Leaf }) -join ', ')" }
                    }
                    if ($callers) { "called in $($callers.Count) file(s): $(($callers | Select-Object -First 2) -join '; ')$(if ($callers.Count -gt 2) { '; ...' })" }
                )
                [pscustomobject]@{ Package = $c.Package; Scripts = $c.Scripts; Evidence = $ev; Installed = $c.Package -in $have }
            }
            # PEP 508 names only: the name comes from a dist-info dir on disk, and one spelled
            # like an option (--with=...) must never reach uv's command line.
            foreach ($row in $rows | Where-Object { $_.Package -in $reinstallWanted -and -not $_.Installed -and $_.Package -match '^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?$' }) {
                if (-not $Apply) { Add-Finding 'Leftover' 'Fix' "uv tool install $($row.Package)" "on Python $SystemMinor" $o; continue }
                $out = uv tool install --python "$SystemMinor" $row.Package 2>&1
                $row.Installed = $LASTEXITCODE -eq 0
                Add-Finding 'Leftover' ($(if ($row.Installed) { 'Done' } else { 'Failed' })) "uv tool install $($row.Package)" (($out | Select-Object -Last 1) -join ' ') $o
            }
            $used = @($rows | Where-Object { $_.Evidence -and -not $_.Installed })
            $unused = @($rows | Where-Object { -not $_.Evidence -and -not $_.Installed })
            if ($used -or $unused) {
                $u1 = ($used | ForEach-Object { "$($_.Package) [$($_.Evidence -join '; ')]" }) -join ' | '
                Add-Finding 'Leftover' 'Decision' "$leaf CLIs" "$($rows.Count) package(s) with console scripts, now dead.$(if ($used) { " STILL CALLED: $u1." }) Not called anywhere scanned: $(($unused.Package | Select-Object -First 12) -join ', ')$(if ($unused.Count -gt 12) { ', ...' }) -- reinstall the wanted ones with -ReinstallTool <package>,<package> (uv tool install --python $SystemMinor)" $o
            }
        }

        # 3. The directory itself, once nothing on PATH points into it and the user said so.
        $mb = [int]((Get-ChildItem $o -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1MB)
        $stillOnPath = @(([Environment]::GetEnvironmentVariable('Path', 'User') + ';' + [Environment]::GetEnvironmentVariable('Path', 'Machine')) -split ';' | Where-Object { & $isOrphanEntry $_ })
        $procs = @(Get-ProcessUnder @($o))
        if ((Resolve-RealPath $o) -notin $removeWanted) {
            Add-Finding 'Leftover' 'Todo' "$leaf directory" "$o ($mb MB): Lib\ and Scripts\ of an uninstalled interpreter -- delete with -RemoveLeftover $o once the CLIs you want are reinstalled" $o
        } elseif ($stillOnPath -or $procs) {
            Add-Finding 'Leftover' 'Blocked' "$leaf directory" "not deleted: $(if ($stillOnPath) { "still on PATH ($($stillOnPath -join '; '))" } else { "PID $(($procs.Id) -join ', ') runs from it" })" $o
        } elseif ($Apply) {
            Remove-Item -LiteralPath $o -Recurse -Force -ErrorAction SilentlyContinue
            Add-Finding 'Leftover' ($(if (Test-Path -LiteralPath $o) { 'Failed' } else { 'Done' })) "$leaf directory" "$(if (Test-Path -LiteralPath $o) { 'could not delete all of' } else { 'deleted' }) $o ($mb MB)" $o
        } else {
            Add-Finding 'Leftover' 'Fix' "$leaf directory" "would delete $o ($mb MB)" $o
        }
    }
}

<#
  pre-commit hooks record the interpreter they were installed with. One whose
  INSTALL_PYTHON lacks pre_commit fails outright -- the hook template falls back to the
  pre-commit on PATH only when that interpreter is missing -- and one pointing at a moved
  or rebuilt venv depends on whatever PATH yields, which after an uninstall may be a dead
  launcher. Checked on every run, not only next to a leftover: a venv rebuild that drops
  the dev group breaks the hook just the same. Once a live pre-commit is on PATH,
  re-installing records its interpreter. That runs with the script's git guards lifted,
  since pre-commit refuses to install while core.hooksPath is set.
#>
$pc = @(Get-Command pre-commit -All -CommandType Application -ErrorAction SilentlyContinue | Where-Object {
        # Not a launcher left in the Scripts\ of an uninstalled Python.
        -not ($_.Source -match '[\\/]Python3\d+[\\/]Scripts[\\/]' -and -not (Test-Path -LiteralPath (Join-Path (Split-Path (Split-Path $_.Source)) 'python.exe')))
    })[0]
$hookState = Get-PreCommitHook $ProjectRoot
foreach ($r in $hookState.Fallback) {
    $name = Split-Path $r -Leaf
    $t = Get-RepoTrust $r
    if (-not $t) { continue }
    if (-not $t.Safe) {
        Add-Finding 'Hooks' 'Todo' "pre-commit hook in $name" "its hook is broken, but its git config is not trusted ($($t.Why)), so pre-commit install is not run here -- inspect .git/config" $r
    } elseif (-not $pc) {
        Add-Finding 'Hooks' 'Todo' "pre-commit hook in $name" "its INSTALL_PYTHON is gone or lacks pre_commit, and no working pre-commit is on PATH -- reinstall it (uv tool install --python $SystemMinor pre-commit), then re-run" $r
    } elseif (-not $Apply) {
        Add-Finding 'Hooks' 'Fix' "pre-commit hook in $name" "its INSTALL_PYTHON is gone or lacks pre_commit -- re-install with $($pc.Source)" $r
    } else {
        # Lift core.hooksPath alone -- every other guard stays, so this call cannot run a
        # command the repo's own config planted. Pinned like Invoke-RepoGit: pre-commit's own
        # git calls honor GIT_DIR/GIT_WORK_TREE.
        Set-GitGuard -Except 'core.hooksPath'
        $env:GIT_DIR = $t.GitDir; $env:GIT_WORK_TREE = $t.Root
        try {
            Push-Location $r
            $hout = & $pc.Source install 2>&1
            $ok = $LASTEXITCODE -eq 0
        } finally {
            Pop-Location
            Remove-Item env:GIT_DIR, env:GIT_WORK_TREE -ErrorAction SilentlyContinue
            Set-GitGuard
        }
        Add-Finding 'Hooks' ($(if ($ok) { 'Done' } else { 'Failed' })) "pre-commit hook in $name" (($hout | Select-Object -Last 1) -join ' ') $r
    }
}

<#
  A repo that runs its hooks with prek gets prek's hook back, the way its contributing
  guide installs it (`prek install -f`), never pre-commit's. `-f` also removes a
  pre-commit.legacy, which prek would otherwise keep running after its own hooks
  (git-hooks-knowledge, prek). One left by a pre-commit install over prek is prek's own
  old hook and may go; one that is not prek's is someone's own hook, so prek install
  is not run over it.
#>
$prekExe = @(Get-Command prek -All -CommandType Application -ErrorAction SilentlyContinue)[0]
foreach ($p in $hookState.Prek) {
    $r = $p.Root
    $name = Split-Path $r -Leaf
    $t = Get-RepoTrust $r
    if (-not $t) { continue }
    if (-not $t.Safe) {
        Add-Finding 'Hooks' 'Todo' "prek hook in $name" "$($p.Why), but its git config is not trusted ($($t.Why)), so prek install is not run here -- inspect .git/config" $r
    } elseif ($p.Foreign) {
        Add-Finding 'Hooks' 'Todo' "prek hook in $name" "$($p.Why) -- inspect $($p.Hook); if nothing in it is wanted, prek install -f" $r
    } elseif ($p.Legacy -and -not $p.LegacyIsPrek) {
        Add-Finding 'Hooks' 'Todo' "prek hook in $name" "$($p.Why); its pre-commit.legacy is not prek's -- inspect $($p.Legacy), then prek install -f" $r
    } elseif (-not $prekExe) {
        Add-Finding 'Hooks' 'Todo' "prek hook in $name" "$($p.Why), and no prek is on PATH -- install it (uv tool install prek), then re-run" $r
    } elseif (-not $Apply) {
        Add-Finding 'Hooks' 'Fix' "prek hook in $name" "$($p.Why) -- re-install with $($prekExe.Source) install -f$(if ($p.Legacy) { ', which also removes the legacy hook' })" $r
    } else {
        Set-GitGuard -Except 'core.hooksPath'
        $env:GIT_DIR = $t.GitDir; $env:GIT_WORK_TREE = $t.Root
        try {
            Push-Location $r
            $hout = & $prekExe.Source install -f 2>&1
            $ok = $LASTEXITCODE -eq 0
        } finally {
            Pop-Location
            Remove-Item env:GIT_DIR, env:GIT_WORK_TREE -ErrorAction SilentlyContinue
            Set-GitGuard
        }
        Add-Finding 'Hooks' ($(if ($ok) { 'Done' } else { 'Failed' })) "prek hook in $name" (($hout | Select-Object -Last 1) -join ' ') $r
    }
}

#endregion

#region 7. cache -------------------------------------------------------------------

if ($UvCacheDir -and (Test-Path $UvCacheDir)) {
    $cacheProcs = @(Get-ProcessUnder @($UvCacheDir))
    # Counted first: the preview only reads the cache, and a running uvx MCP server blocks
    # a prune, not a count. Measured: right after a prune, every run reported the cache
    # as Blocked by the session's own MCP servers without saying what was left to prune.
    $pv = Get-PrunePreview $UvCacheDir
    if ($pv.Total -eq 0) {
        Add-Finding 'Cache' 'OK' 'uv cache prune' "nothing to prune$(if ($cacheProcs) { " ($(($cacheProcs.Id | Sort-Object -Unique).Count) process(es) run from the cache)" })"
    } elseif ($cacheProcs) {
        Add-Finding 'Cache' 'Blocked' 'uv cache prune' "$($pv.Summary) -- but PID $(($cacheProcs.Id | Sort-Object -Unique) -join ', ') ($(($cacheProcs.ProcessName | Sort-Object -Unique) -join ', ')) run from the cache and hold its lock -- these are uvx/uv run MCP servers; close their host app, then re-run"
    } else {
        if ($Apply) {
            $out = uv cache prune 2>&1
            Add-Finding 'Cache' ($(if ($LASTEXITCODE -eq 0) { 'Done' } else { 'Failed' })) 'uv cache prune' (($out | Select-Object -Last 1) -join ' ')
        } else {
            Add-Finding 'Cache' 'Fix' 'uv cache prune' $pv.Summary
        }
    }

    <#
      A build env (builds-v0\.tmp*) is a temp dir uv deletes when the build ends. One whose
      uv was killed, or whose delete hit a file another process held, stays behind -- and
      `uv cache prune` never sees it, because it is not a cache entry. Its Scripts\python.exe
      carries the runtime's version resource, so the scanner flags it even after the runtime
      is uninstalled. A young one may be another uv's build in progress, so only stale ones go.
    #>
    $buildTmps = @(Get-ChildItem (Join-Path $UvCacheDir 'builds-v0') -Directory -Force -Filter '.tmp*' -ErrorAction SilentlyContinue)
    $stale = @($buildTmps | Where-Object LastWriteTime -lt (Get-Date).AddHours(-1))
    $young = $buildTmps.Count - $stale.Count
    $youngNote = if ($young) { "; $young younger than 1 h left alone (may be a build in progress)" } else { '' }
    $held = @($stale | Where-Object { $d = $_.FullName; $cacheProcs | Where-Object { Test-Under $_.Path $d } })
    $free = @($stale | Where-Object { $_ -notin $held })
    if ($held) {
        $hp = @($cacheProcs | Where-Object { $p = $_.Path; $held | Where-Object { Test-Under $p $_.FullName } })
        Add-Finding 'Cache' 'Blocked' "$($held.Count) builds-v0\.tmp* build envs" "PID $(($hp.Id | Sort-Object -Unique) -join ', ') ($(($hp.ProcessName | Sort-Object -Unique) -join ', ')) run from them -- let the build finish or close its host app, then re-run"
    }
    if ($free) {
        $minors = @($free | ForEach-Object { Get-Minor (Read-PyvenvCfg (Join-Path $_.FullName 'pyvenv.cfg'))['version_info'] } |
                    Where-Object { $_ } | Sort-Object -Unique | ForEach-Object { "$_" })
        $on = if ($minors) { " (python.exe of $($minors -join ', '))" } else { '' }
        if ($Apply) {
            $failed = @($free | Where-Object {
                Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
                Test-Path -LiteralPath $_.FullName
            })
            if ($failed) {
                Add-Finding 'Cache' 'Failed' "$($failed.Count) of $($free.Count) leaked builds-v0\.tmp* build envs" "could not delete $(($failed.Name) -join ', ') -- a file is held open, often by the endpoint scanner itself; re-run later$youngNote"
            } else {
                Add-Finding 'Cache' 'Done' "$($free.Count) leaked builds-v0\.tmp* build envs$on" "deleted$youngNote"
            }
        } else {
            Add-Finding 'Cache' 'Fix' "$($free.Count) leaked builds-v0\.tmp* build envs$on" "left behind by aborted builds; uv cache prune does not remove them -- delete$youngNote"
        }
    } elseif ($young) {
        Add-Finding 'Cache' 'OK' 'builds-v0\.tmp* build envs' "none stale$youngNote"
    }
}

#endregion

#region report ---------------------------------------------------------------------

Remove-Item -LiteralPath $NeutralDir -Force -ErrorAction SilentlyContinue

if ($Json) {
    [pscustomobject]@{
        Applied = [bool]$Apply; SystemMinor = "$SystemMinor"; BaselineMinor = "$BaselineMinor"
        ProjectRoot = $ProjectRoot; Findings = $Findings
    } | ConvertTo-Json -Depth 5
    return
}

$colors = @{ OK = 'DarkGray'; Fix = 'Yellow'; Done = 'Green'; Todo = 'White'; Decision = 'Cyan'; Blocked = 'Magenta'; Failed = 'Red' }
Write-Host "`nPython/uv doctor -- $(if ($Apply) { 'APPLIED' } else { 'report only (pass -Apply to fix)' })"
Write-Host "System Python: $(if ($systemPy) { "$($systemPy[0].version) ($($systemPy[0].path))" } else { 'none' })   Roots: $($ProjectRoot -join ', ')`n"
foreach ($f in $Findings) {
    Write-Host ("  {0,-10} {1,-11} {2}" -f "[$($f.Status)]", $f.Step, $f.Subject) -ForegroundColor $colors[$f.Status]
    if ($f.Detail) { Write-Host "             $($f.Detail)" -ForegroundColor DarkGray }
}
$open = $Findings | Group-Object Status | ForEach-Object { "$($_.Count) $($_.Name)" }
Write-Host "`n$($open -join ', ')"

#endregion
