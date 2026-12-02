#!/usr/bin/env pwsh
<#
.SYNOPSIS
SubagentStop hook: reject a worker report that lacks the mandatory structure.

.DESCRIPTION
Reads the hook payload from stdin and inspects last_assistant_message. A worker's final
message must carry a terminal status (DONE, DONE_WITH_CONCERNS, NEEDS_CONTEXT, BLOCKED)
and both a VERIFIED and an INFERRED section — the split that keeps the supervisor from
grounding a merge decision on a hypothesis. Missing any of them exits 2, which sends the
message back to the worker and keeps it running.

Only applies to workers. The payload carries agent_id and agent_type but no agent name, and
its cwd is the supervisor session's, not the subagent's — so a worker is recognized by the
worktree path its spawning prompt names, read from the head of agent_transcript_path. Other
subagents pass through, and so does the stop that follows a handback, which is what keeps a
refusal from becoming a loop.

Wire it in .claude/settings.local.json — see ../templates/hooks.json.
#>
$ErrorActionPreference = 'Continue'

$raw = [Console]::In.ReadToEnd()
if (-not $raw) { exit 0 }
try { $payload = $raw | ConvertFrom-Json } catch { exit 0 }

# One handback per worker, never a loop: on the stop that follows a handback the runtime sets
# stop_hook_active, and a check that refuses again there can keep an agent from ever finishing.
if ($payload.stop_hook_active) { exit 0 }

# Identify a worker by its own transcript, not by cwd. A subagent's payload carries the
# *session's* cwd — the supervisor's repository root — whatever working directory the subagent
# was told to adopt, so the cwd can never distinguish a worker from any other subagent, and a
# gate on it silently passes every report through (observed 2026-09-09: cwd was the repository
# root for a worker whose report carried no status line at all). The worker's transcript does
# distinguish it: the spawning prompt names the worktree path and is at the head of the file.
$isWorker = [string]$payload.cwd -match '[\\/]\.claude[\\/]worktrees[\\/]'
if (-not $isWorker) {
    $tp = [string]$payload.agent_transcript_path
    if ($tp -and (Test-Path -LiteralPath $tp)) {
        $head = Get-Content -LiteralPath $tp -TotalCount 40 -ErrorAction SilentlyContinue
        # Path separators arrive JSON-escaped in the transcript, so accept one or two backslashes.
        if ($head -match '\.claude[\\/]{1,2}worktrees[\\/]{1,2}') { $isWorker = $true }
    }
}
if (-not $isWorker) { exit 0 }

$msg = [string]$payload.last_assistant_message
$missing = @()
if ($msg -notmatch '\b(DONE_WITH_CONCERNS|DONE|NEEDS_CONTEXT|BLOCKED)\b') { $missing += 'a terminal status line (DONE | DONE_WITH_CONCERNS | NEEDS_CONTEXT | BLOCKED)' }
if ($msg -notmatch '(?m)^#+\s*VERIFIED\b|\bVERIFIED:') { $missing += 'a VERIFIED section (claim + the command and output that proves it)' }
if ($msg -notmatch '(?m)^#+\s*INFERRED\b|\bINFERRED:') { $missing += 'an INFERRED section (hypotheses, or "none")' }

if ($missing.Count -gt 0) {
    [Console]::Error.WriteLine("Report rejected by maintainer check — missing: " + ($missing -join '; ') + ". Rewrite your final message per the 'Report format' section of your brief (.maintainer-work/internal/briefs/<iid>.md), then stop again.")
    exit 2
}
exit 0
