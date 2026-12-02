"""Extract human-typed user messages from Claude Code session transcripts.

Writes one digest .md per project directory, containing per-session user messages
in chronological order. Skips tool results, system reminders, and command noise.
"""
import json
import os
import sys
from pathlib import Path

PROJECTS_DIR = Path(r"C:\Users\steph\.claude\projects")
OUT_DIR = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".") / "digests"
OUT_DIR.mkdir(parents=True, exist_ok=True)

SKIP_PREFIXES = (
    "<local-command",
    "<command-name>",
    "<command-message>",
    "Caveat: The messages below",
    "<system-reminder>",
    "<task-notification",
    "[Request interrupted by user for tool use]",
)
MAX_MSG_CHARS = 4000

def extract_text(content):
    """Return the human-typed text of a user message, or None."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        texts = []
        for item in content:
            if not isinstance(item, dict):
                continue
            if item.get("type") == "tool_result":
                return None  # tool result turn, not a human message
            if item.get("type") == "text":
                texts.append(item.get("text", ""))
        return "\n".join(texts) if texts else None
    return None

def clean(text):
    # strip system-reminder blocks embedded in otherwise human messages
    while "<system-reminder>" in text:
        start = text.find("<system-reminder>")
        end = text.find("</system-reminder>", start)
        if end == -1:
            text = text[:start]
            break
        text = text[:start] + text[end + len("</system-reminder>"):]
    return text.strip()

for proj_dir in sorted(PROJECTS_DIR.iterdir()):
    if not proj_dir.is_dir():
        continue
    jsonl_files = sorted(proj_dir.glob("*.jsonl"), key=lambda p: p.stat().st_mtime)
    if not jsonl_files:
        continue
    out_lines = []
    total_msgs = 0
    for jf in jsonl_files:
        session_msgs = []
        try:
            with open(jf, encoding="utf-8", errors="replace") as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        obj = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if obj.get("type") != "user":
                        continue
                    if obj.get("isMeta"):
                        continue
                    msg = obj.get("message") or {}
                    if msg.get("role") != "user":
                        continue
                    text = extract_text(msg.get("content"))
                    if not text:
                        continue
                    text = clean(text)
                    if not text:
                        continue
                    if any(text.startswith(p) for p in SKIP_PREFIXES):
                        continue
                    if len(text) > MAX_MSG_CHARS:
                        text = text[:MAX_MSG_CHARS] + " …[truncated]"
                    ts = obj.get("timestamp", "")[:16]
                    session_msgs.append(f"[{ts}] {text}")
        except OSError:
            continue
        if session_msgs:
            total_msgs += len(session_msgs)
            out_lines.append(f"\n\n## Session {jf.stem} ({len(session_msgs)} messages)\n")
            out_lines.append("\n\n---\n\n".join(session_msgs))
    if out_lines:
        out_file = OUT_DIR / f"{proj_dir.name}.md"
        out_file.write_text(
            f"# User messages: {proj_dir.name} ({total_msgs} messages)\n" + "".join(out_lines),
            encoding="utf-8",
        )
        print(f"{proj_dir.name}: {total_msgs} messages -> {out_file.stat().st_size // 1024} KB")
