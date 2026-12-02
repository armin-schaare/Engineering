#!/usr/bin/env python3
"""Regression test for the SubagentStop report check's decision table.

Exit 2 hands the report back to the worker and keeps it running; exit 0 lets it stop.
Covers both path separators, because a worker is recognized by a worktree path and
dispatch is meant to run on Linux as well as Windows.

A subagent's payload reports the SUPERVISOR SESSION's cwd, never the working directory
the subagent was told to adopt, so cwd alone cannot identify a worker — a check gating on
it passes every worker report through (observed 2026-09-09, the whole point of the
transcript cases below).

Proves decisions, not wiring — see the note in test_guard.py.

Run:  python tests/test_report.py    (needs pwsh on PATH; works on Windows and Linux)
"""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

CHECK = Path(__file__).resolve().parent.parent / "scripts" / "check-worker-report.ps1"

WT_WIN = r"W:\GitLab\example-service\.claude\worktrees\feat-213-local-dev"
WT_POSIX = "/srv/runner/example-service/.claude/worktrees/feat-213-local-dev"
OUTSIDE = r"W:\GitLab\example-service"

GOOD = """DONE

## VERIFIED
- both guardrails asserted — `cargo test --test ci_guardrails` -> 2 passed

## INFERRED
- none
"""
GOOD_INLINE = "BLOCKED\nVERIFIED: nothing to verify\nINFERRED: the runner image lacks pwsh"

PROSE = "I fixed the thing and pushed the branch."

# A worker transcript's head: the spawning prompt names the worktree, JSON-escaped.
TRANSCRIPT_WORKER = (
    '{"type":"user","message":{"role":"user","content":"You are `worker-213`. '
    'Your working directory is `W:\\\\GitLab\\\\example-service\\\\.claude\\\\worktrees'
    '\\\\feat-213-local-dev`."}}\n'
)
TRANSCRIPT_OTHER = (
    '{"type":"user","message":{"role":"user","content":"Search the repo for callers of foo."}}\n'
)

CASES = [
    # (label, cwd, last_assistant_message, expected exit, extra payload fields)
    ("well-formed report, windows worktree", WT_WIN, GOOD, 0, {}),
    ("well-formed report, posix worktree", WT_POSIX, GOOD, 0, {}),
    ("inline VERIFIED:/INFERRED: form", WT_WIN, GOOD_INLINE, 0, {}),
    ("missing INFERRED", WT_WIN, "DONE\n## VERIFIED\n- ran the tests\n", 2, {}),
    ("missing VERIFIED", WT_WIN, "DONE\n## INFERRED\n- none\n", 2, {}),
    ("missing status", WT_WIN, "## VERIFIED\n- ran it\n## INFERRED\n- none\n", 2, {}),
    ("empty message", WT_WIN, "", 2, {}),
    ("prose only, no structure", WT_WIN, PROSE, 2, {}),
    ("malformed, no cwd match and no transcript", OUTSIDE, "all done!", 0, {}),
    # The regression that mattered: a real worker's payload carries the SUPERVISOR's cwd,
    # so the worktree is only visible in its own transcript. Gating on cwd alone let this
    # exact report — no status, no VERIFIED, no INFERRED — stop unchallenged.
    ("malformed, supervisor cwd, worker transcript", OUTSIDE, PROSE, 2,
     {"agent_transcript_path": "@WORKER"}),
    ("well-formed, supervisor cwd, worker transcript", OUTSIDE, GOOD, 0,
     {"agent_transcript_path": "@WORKER"}),
    # A non-worker subagent must still pass through untouched.
    ("malformed, supervisor cwd, non-worker transcript", OUTSIDE, PROSE, 0,
     {"agent_transcript_path": "@OTHER"}),
    # One handback, never a loop: on the stop that follows a refusal the runtime sets this.
    ("malformed in a worktree but stop_hook_active", WT_WIN, PROSE, 0,
     {"stop_hook_active": True}),
]


def verdict(cwd, message, extra, tmp):
    payload = {"hook_event_name": "SubagentStop", "cwd": cwd, "last_assistant_message": message}
    for key, value in extra.items():
        if value == "@WORKER":
            value = str(_transcript(tmp, "worker", TRANSCRIPT_WORKER))
        elif value == "@OTHER":
            value = str(_transcript(tmp, "other", TRANSCRIPT_OTHER))
        payload[key] = value
    p = subprocess.run(
        ["pwsh", "-NoProfile", "-File", str(CHECK)],
        input=json.dumps(payload), capture_output=True, text=True,
    )
    return p.returncode, p.stderr.strip()


def _transcript(tmp, name, body):
    path = Path(tmp) / f"{name}.jsonl"
    if not path.exists():
        path.write_text(body, encoding="utf-8")
    return path


def main():
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        for label, cwd, msg, want, extra in CASES:
            code, _ = verdict(cwd, msg, extra, tmp)
            ok = code == want
            print(f"  {'ok  ' if ok else 'FAIL'} exit={code} (want {want})  {label}")
            if not ok:
                failures.append((label, code, want))
    print(f"\n{len(CASES)} cases, {len(failures)} failure(s)")
    for label, code, want in failures:
        print(f"  FAIL {label}: exit={code} want={want}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
