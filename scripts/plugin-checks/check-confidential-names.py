#!/usr/bin/env python3
"""Fail when a skill names material its readers cannot see.

Skills often grow from work in projects their later readers have no access to:
a customer's repositories, an employer's internal groups, a colleague's merge
request. Once the skills ship beyond those projects, such names are noise at
best and a leak at worst. This check finds them, from a list the repository
keeps itself in `scripts/plugin-checks/local/confidential-names.json`:

    {
      "rules": "AGENTS.md, *Customer-neutral content*",
      "paths": ["plugins"],
      "exempt": ["plugins/internal-only"],
      "deny": ["acme", "widget(?!s)"],
      "allowed-refs": ["fluxcd/flux2", "typescript-eslint"]
    }

- `deny` — names of projects, products or organizations, as case-insensitive
  regular expressions matched at the start of a word. Each hit is a `NAME`.
- `allowed-refs` — projects whose public issues, merge requests and pull
  requests a skill may cite. Any other `<project>#<n>` or `<project>!<n>` is a
  `REF`.
- `paths` — what is scanned, relative to the repository root (default: those of
  `plugins`, `skills`, `agents` and `commands` that exist).
- `exempt` — paths below those that are not scanned, such as a plugin that
  ships only to the organization the names belong to.
- `rules` — where the repository explains the rule; printed with the findings.

Without that file the check has nothing to look for and passes. A finding is
fixed in the skill: replace the name with a neutral one (`example.com`, Acme,
`<group>/<project>`) and keep the lesson, its date and its versions.

Usage:
    python check-confidential-names.py [REPO_ROOT] [--base REF]   # --base is accepted and ignored

Exit status: 0 = no finding, or no configuration; 1 = at least one finding or
an unreadable configuration.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

CONFIG = Path("scripts") / "plugin-checks" / "local" / "confidential-names.json"
DEFAULT_PATHS = ["plugins", "skills", "agents", "commands"]
TEXT_SUFFIXES = {".md", ".json", ".jsonc", ".yml", ".yaml", ".py", ".sh", ".ps1", ".mjs",
                 ".js", ".ts", ".toml", ".txt", ".env", ".html", ".css", ".astro", ".svelte"}
REF_RE = re.compile(r"(?<![\w./-])([A-Za-z0-9][\w.-]*(?:/[\w.-]+)*)[#!](\d+)\b")


def scanned_files(root: Path, paths: list[str], exempt: list[str]):
    exempt = [e.strip("/") for e in exempt]
    for top in paths:
        base = root / top
        candidates = [base] if base.is_file() else sorted(base.rglob("*")) if base.is_dir() else []
        for path in candidates:
            rel = path.relative_to(root).as_posix()
            if not path.is_file() or "__pycache__" in rel or "/node_modules/" in f"/{rel}":
                continue
            if any(rel == e or rel.startswith(e + "/") for e in exempt):
                continue
            if path.suffix.lower() in TEXT_SUFFIXES or path.name.startswith(".env"):
                yield rel, path


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") else ".")
    config_file = root / CONFIG
    if not config_file.is_file():
        print(f"  OK      no {CONFIG.as_posix()}: no names to look for")
        return 0
    try:
        config = json.loads(config_file.read_text(encoding="utf-8"))
        deny = [str(d) for d in config.get("deny", [])]
        allowed = {str(a) for a in config.get("allowed-refs", [])}
        name_re = re.compile(r"\b(?:" + "|".join(deny) + r")", re.IGNORECASE) if deny else None
    except (OSError, ValueError, re.error) as exc:
        print(f"  BROKEN  {CONFIG.as_posix()}: {exc}")
        return 1
    paths = config.get("paths") or [p for p in DEFAULT_PATHS if (root / p).exists()]
    exempt = config.get("exempt", [])

    findings: list[str] = []
    for rel, path in scanned_files(root, paths, exempt):
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except (UnicodeDecodeError, OSError):
            continue
        for no, line in enumerate(lines, 1):
            if name_re:
                for m in name_re.finditer(line):
                    findings.append(f"  NAME    {rel}:{no}: `{m.group(0)}`")
            for m in REF_RE.finditer(line):
                if m.group(1) not in allowed:
                    findings.append(f"  REF     {rel}:{no}: `{m.group(0)}`")

    if findings:
        print("\n".join(findings))
        rules = config.get("rules")
        print(f"\n{len(findings)} finding(s)" + (f"; the rule: {rules}" if rules else ""))
        return 1
    scope = ", ".join(paths) + (f" (except {', '.join(exempt)})" if exempt else "")
    print(f"  OK      no confidential names in {scope}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
