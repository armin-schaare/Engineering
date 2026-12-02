#!/usr/bin/env pwsh
<#
.SYNOPSIS
Create a worker's git worktree from the freshly fetched base branch.

.DESCRIPTION
Exists because Claude Code's own `isolation: worktree` can only base a worktree on the
remote default branch or the current head — never on a named branch such as develop —
and because the worktree must live under the repository so that the per-directory
`includeIf` in ~/.gitconfig keeps commit signing in force. Also copies the environment
files the runtime's `.worktreeinclude` processing would have carried over, since that
processing is bypassed here.

Prints the absolute worktree path on the last line; the caller passes it to the worker.

.PARAMETER Iid
Issue number.

.PARAMETER Slug
Short kebab-case slug for the branch name.

.PARAMETER Base
Base branch. Default: develop.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][int]$Iid,
    [Parameter(Mandatory)][string]$Slug,
    [string]$Base = 'develop'
)

$ErrorActionPreference = 'Stop'

$root = (git rev-parse --show-toplevel).Trim()
if (-not $root) { throw 'not inside a git repository' }
Set-Location $root

$branch = "feat/$Iid-$Slug"
$dir = Join-Path $root ".claude/worktrees/feat-$Iid-$Slug"

if (Test-Path $dir) { throw "worktree directory already exists: $dir (a previous worker for #$Iid? remove it with 'git worktree remove' first)" }
if (git show-ref --verify --quiet "refs/heads/$branch") { throw "branch $branch already exists locally; choose another slug or delete it" }

git fetch origin $Base --quiet
git worktree add $dir -b $branch "origin/$Base" | Out-Null

# Carry over the untracked environment the runtime would have copied.
$include = Join-Path $root '.worktreeinclude'
$files = @()
if (Test-Path $include) {
    $files = Get-Content $include | Where-Object { $_ -and -not $_.StartsWith('#') }
} else {
    $files = @('.env', '.env.local', '.vscode/settings.json')
}
foreach ($f in $files) {
    $src = Join-Path $root $f
    if (Test-Path $src) {
        $dst = Join-Path $dir $f
        New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
        Copy-Item $src $dst -Force
    }
}

# The signing configuration must apply here, or every worker commit lands unsigned.
$fmt = git -C $dir config --get gpg.format
$key = git -C $dir config --get user.signingkey
if (-not $key) { Write-Warning "no user.signingkey resolves inside $dir — commits here would be UNSIGNED; check the includeIf paths in ~/.gitconfig" }
else { Write-Host "signing: $(if ($fmt) { $fmt } else { 'openpgp' }) with $key" }

Write-Host "branch:  $branch (from origin/$Base)"
Write-Host $dir
