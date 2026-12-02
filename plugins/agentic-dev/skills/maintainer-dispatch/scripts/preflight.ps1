#!/usr/bin/env pwsh
<#
.SYNOPSIS
Preflight for maintainer-dispatch: fail fast, before any worker is spawned.

.DESCRIPTION
Checks the things whose absence has killed whole sessions before any work started:
the dispatch controls being present in the settings file, forge authentication (with a
trivial API read, not just `auth status`), the base branch being protected on the forge
against force-push, a freshly fetched base branch, the local database answering on the
host/port the project's DATABASE_URL names, and optionally cloud CLI sessions. Every
failure prints the exact command or setting that fixes it.

Branch protection is the real boundary. The local guard hook reads command text, and the
shell parses that text differently in ways a regex never fully reproduces, so the guard is
a backstop that catches mistakes. What must not happen to the base branch — a force-push,
a direct push past review — is refused by the forge itself or not at all.

Exit codes:
  0  ready to spawn (subject to the in-session dry test the caller still must run)
  1  something is broken; the fix is printed
  2  everything works, but the controls are not in .claude/settings.local.json yet: install
     them now, in this session, then prove them with the dry test (a denied command must be
     refused) before spawning anything.

Exit 2 is not a failure, and it does not need a second session: both the hook config and the
hook script are read live, so an edit governs the session within a few calls (knowledge
base §10). A dry test that gets through straight after the write is repeated a few times
before the control is treated as dead.

Deliberately checks 127.0.0.1 semantics: a DATABASE_URL naming `localhost` is reported
as a defect, because on this machine's WSL2-rootless-Docker setup every new connection to
`localhost` stalls ~21 s on IPv6 before falling back.

.PARAMETER Base
Base branch the workers branch from. Default: develop.

.PARAMETER Cloud
Comma-separated cloud CLIs whose sessions must be valid: cf, aws, stackit.

.PARAMETER MinFreeGB
Free space required on the repository's drive, for the workers' cold builds. Default: 25,
sized for three Rust workers (each worktree's target/ reaches 4-8 GB). Scale it with the
round: about 8 per Rust worker.

.PARAMETER AllowUnprotected
Proceed although the base branch is not protected against force-push on the forge — for a
repository whose settings the maintainer cannot change. The guard hook is then the only
control, and the hand-back has to say so.
#>
[CmdletBinding()]
param(
    [string]$Base = 'develop',
    [string[]]$Cloud = @(),
    [double]$MinFreeGB = 25,
    [switch]$AllowUnprotected
)

$ErrorActionPreference = 'Continue'
$failures = @()
$setupRun = $false

function Fail([string]$what, [string]$fix) {
    $script:failures += "$what`n    fix: $fix"
    Write-Host "  FAIL  $what" -ForegroundColor Red
}
function Ok([string]$what) { Write-Host "  ok    $what" -ForegroundColor Green }

# --- controls ----------------------------------------------------------------------------
# Presence in the file is all a script can see, and presence is not enforcement: a wrapper
# shell that swallows the hook's exit code, or a regex that never matches, leaves the entry
# looking correct while nothing blocks. Only the caller's in-session dry test settles it
# (`git branch -D <nonexistent>` must come back refused).
$settings = '.claude/settings.local.json'
if ((Test-Path $settings) -and (Select-String -Path $settings -Pattern 'guard-worker-commands' -Quiet)) {
    Ok 'deny hook present in .claude/settings.local.json (the in-session dry test still decides)'
} else {
    $script:setupRun = $true
    Write-Host '  setup deny hook not in .claude/settings.local.json - this is a SETUP RUN' -ForegroundColor Cyan
}
if (-not $script:setupRun) {
    $connectorDeny = (Select-String -Path $settings -Pattern '"mcp__claude_ai_gitlab' -Quiet) -and
                     (Select-String -Path $settings -Pattern '"mcp__claude_ai_github' -Quiet)
    if ($connectorDeny) { Ok 'connector deny entries present (dispatch reaches the forge through glab/gh only)' }
    else { Fail 'permissions.deny lacks the GitLab/GitHub connector entries' 'add "mcp__claude_ai_gitlab" and "mcp__claude_ai_github" to permissions.deny (templates/hooks.json)' }
}

# --- forge -------------------------------------------------------------------------------
$remote = (git remote get-url origin 2>$null)
if (-not $remote) { Fail 'not inside a git repository with an origin remote' 'cd to the repository root' }
elseif ($remote -match 'gitlab') {
    & glab auth status 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail 'glab is not authenticated' 'glab auth login --hostname gitlab.com' }
    else {
        & glab api user --silent 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Fail 'glab token is present but the API read failed (expired OAuth?)' 'glab auth login --hostname gitlab.com' }
        else { Ok 'glab authenticated and API reachable' }
    }
} elseif ($remote -match 'github') {
    & gh auth status 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail 'gh is not authenticated' 'gh auth login' }
    else {
        & gh api user --silent 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Fail 'gh token present but the API read failed' 'gh auth login' }
        else { Ok 'gh authenticated and API reachable' }
    }
} else { Fail "unrecognized forge in remote '$remote'" 'add a tracker recipe for this forge first' }

# --- base branch protection on the forge --------------------------------------------------
# Readable with the maintainer's normal token. GitLab: the protected-branch entry itself.
# GitHub: classic protection (its details need admin rights) or a ruleset blocking
# non-fast-forward pushes (readable by anyone who can read the repo).
function Unprotected([string]$what, [string]$fix) {
    if ($AllowUnprotected) {
        Write-Host "  warn  $what - proceeding (-AllowUnprotected): the guard hook is the only control" -ForegroundColor Yellow
    } else { Fail $what $fix }
}
if ($remote -match 'gitlab') {
    $enc = [uri]::EscapeDataString($Base)
    $pb = & glab api "projects/:id/protected_branches/$enc" 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $pb) {
        Unprotected "origin/$Base is not a protected branch on GitLab" "Settings > Repository > Protected branches: protect '$Base' (allowed to push: No one or Maintainers; allowed to force push: off)"
    } else {
        $pbj = $pb | ConvertFrom-Json
        if ($pbj.allow_force_push) {
            Unprotected "origin/$Base is protected but allows force-push" "Settings > Repository > Protected branches: turn off 'Allowed to force push' for '$Base'"
        } else { Ok "origin/$Base protected on GitLab, force-push off" }
    }
} elseif ($remote -match 'github') {
    $enc = [uri]::EscapeDataString($Base)
    $classic = (& gh api "repos/{owner}/{repo}/branches/$enc" --jq '.protected' 2>$null) -eq 'true'
    $rules = @(& gh api "repos/{owner}/{repo}/rules/branches/$enc" --jq '.[].type' 2>$null)
    $forceAllowed = $null
    if ($classic) {
        $fp = & gh api "repos/{owner}/{repo}/branches/$enc/protection" --jq '.allow_force_pushes.enabled' 2>$null
        if ($LASTEXITCODE -eq 0) { $forceAllowed = ($fp -eq 'true') }
    }
    if (-not $classic -and $rules -notcontains 'non_fast_forward') {
        Unprotected "origin/$Base is not protected on GitHub" "Settings > Branches (or Rules > Rulesets): protect '$Base' - block force pushes, require a pull request before merging"
    } elseif ($rules -contains 'non_fast_forward' -or $forceAllowed -eq $false) {
        Ok "origin/$Base protected on GitHub, force-push blocked"
    } elseif ($forceAllowed) {
        Unprotected "origin/$Base is protected but allows force pushes" "Settings > Branches: edit the rule for '$Base' and turn off 'Allow force pushes'"
    } else {
        # Classic protection exists, but reading its details needs admin rights.
        Write-Host "  warn  origin/$Base protected on GitHub; force-push setting not readable without admin rights - confirm it is off" -ForegroundColor Yellow
    }
}

# --- base branch -------------------------------------------------------------------------
& git fetch origin $Base --quiet 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "could not fetch origin/$Base" "git fetch origin $Base (check network / branch name)" }
else {
    $age = git log -1 --format=%cr "origin/$Base" 2>$null
    Ok "origin/$Base fetched (tip committed $age)"
}

# --- database ----------------------------------------------------------------------------
$dbUrl = $env:DATABASE_URL
if (-not $dbUrl -and (Test-Path .vscode/settings.json)) {
    # Wherever the key sits in the settings tree (extraEnv, terminal env, …), the value is
    # the first "DATABASE_URL": "…" pair — a text match beats guessing the nesting.
    $m = Select-String -Path .vscode/settings.json -Pattern '"DATABASE_URL"\s*:\s*"([^"]+)"' | Select-Object -First 1
    if ($m) { $dbUrl = $m.Matches[0].Groups[1].Value }
}
if (-not $dbUrl -and (Test-Path .env)) {
    $line = Select-String -Path .env -Pattern '^DATABASE_URL=' | Select-Object -First 1
    if ($line) { $dbUrl = ($line.Line -split '=', 2)[1].Trim('"', "'") }
}
if ($dbUrl) {
    if ($dbUrl -match '@([^:/]+):(\d+)/') {
        $dbHost = $Matches[1]; $dbPort = [int]$Matches[2]
        if ($dbHost -eq 'localhost') { Fail "DATABASE_URL uses 'localhost' (~21 s IPv6 stall per connection on this setup)" 'replace localhost with 127.0.0.1 in DATABASE_URL' }
        # TcpClient rather than Test-NetConnection: the cmdlet is Windows-only, and dispatch
        # has to run on a Linux runner too. Connect with an explicit timeout so an unreachable
        # host fails in two seconds instead of waiting out the OS default.
        $client = $null; $tcpOk = $false
        try {
            $client = [System.Net.Sockets.TcpClient]::new()
            $tcpOk = $client.ConnectAsync($dbHost, $dbPort).Wait(2000) -and $client.Connected
        } catch { $tcpOk = $false } finally { if ($client) { $client.Dispose() } }
        if ($tcpOk) { Ok "database answers on ${dbHost}:${dbPort}" }
        else { Fail "nothing listens on ${dbHost}:${dbPort}" 'start the local database with the project''s launcher script or compose file (with a WSL2-hosted Docker daemon, WSL2 must be up)' }
    } else { Fail "could not parse host:port from DATABASE_URL" 'check the URL shape' }
} else { Write-Host '  skip  no DATABASE_URL found (env, .vscode/settings.json, .env)' -ForegroundColor Yellow }

# --- disk space --------------------------------------------------------------------------
# Every worker builds in its own worktree, cold: a Rust worktree's target/ grows to 4-8 GB,
# and a build that runs out of space fails as a compile error the worker then chases
# (observed 2026-10-15: three workers, ~18 GB, one build died with "no space on device").
try {
    $root = [System.IO.Path]::GetPathRoot((Get-Location).Path)
    $freeGB = [math]::Round(([System.IO.DriveInfo]::new($root)).AvailableFreeSpace / 1GB, 1)
    if ($freeGB -lt $MinFreeGB) {
        Fail "only $freeGB GB free on $root (need $MinFreeGB GB for the round's worktree builds)" 'free space first: cargo clean in an earlier round''s worktrees (.claude/worktrees/*), which keeps the worktrees; the dev-disk-reclaim skill for everything else; or pass -MinFreeGB for a smaller round'
    } else { Ok "$freeGB GB free on $root" }
} catch { Write-Host "  skip  free disk space not readable: $($_.Exception.Message)" -ForegroundColor Yellow }

# --- cloud sessions ----------------------------------------------------------------------
foreach ($c in $Cloud) {
    switch ($c.Trim().ToLower()) {
        'cf'      { & cf target 2>&1 | Out-Null;          if ($LASTEXITCODE -ne 0) { Fail 'cf session invalid' 'cf login --sso' } else { Ok 'cf session valid' } }
        'aws'     { & aws sts get-caller-identity 2>&1 | Out-Null; if ($LASTEXITCODE -ne 0) { Fail 'aws session invalid' 'aws sso login' } else { Ok 'aws session valid' } }
        'stackit' { & stackit auth get-access-token 2>&1 | Out-Null; if ($LASTEXITCODE -ne 0) { Fail 'stackit session invalid' 'stackit auth login' } else { Ok 'stackit session valid' } }
        default   { Fail "unknown cloud '$c'" 'use cf, aws, or stackit' }
    }
}

# --- verdict -----------------------------------------------------------------------------
if ($failures.Count -gt 0) {
    Write-Host "`nPreflight failed ($($failures.Count)):" -ForegroundColor Red
    $failures | ForEach-Object { Write-Host "  - $_" }
    exit 1
}
if ($setupRun) {
    Write-Host "`nPreflight passed - CONTROLS NOT INSTALLED YET." -ForegroundColor Cyan
    Write-Host "  Everything needed works, but .claude/settings.local.json does not yet hold"
    Write-Host "  the two hooks - the one that refuses a worker's denied git and forge commands,"
    Write-Host "  and the one that hands back a malformed report. Snapshot the existing file (or"
    Write-Host "  record that there is none), write the controls, and then run the dry test in"
    Write-Host "  THIS session: a denied command must come back refused. An edited hook governs"
    Write-Host "  the session within a few calls, so no restart and no second session is"
    Write-Host "  needed; if the first probe gets through, repeat it a few times before repairing."
    exit 2
}
Write-Host "`nPreflight passed." -ForegroundColor Green
exit 0
