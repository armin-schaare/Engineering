#!/usr/bin/env python3
"""Assemble a cloud environment's setup script from its fragments.

Order: forge fragment, personal fragment, project fragment; each optional, at
least one given. Every fragment gets a banner naming its source; the shebang of
the first is kept and all others are dropped, and every `exit 0` but the last
fragment's is removed, so the script ends exactly once. A project fragment's
@FRAGMENT_SHA256@ is replaced by the SHA-256 of the file as committed (LF line
endings), which verify-project-setup.sh compares against.

Usage:
  assemble-setup-script.py --out <setup.sh>
      [--forge <setup-forge.sh> --forge-label "GitLab fragment"]
      [--personal <setup-personal.sh> [--instructions <CLAUDE.md text>]]
      [--project <setup-project.sh> --project-label "order-service"]
"""
import argparse
import hashlib
import pathlib
import sys

RULE = "# " + "=" * 74


def read(path):
    return path.read_text(encoding="utf-8").replace("\r\n", "\n")


def replace_once(src, old, new, what):
    if src.count(old) != 1:
        sys.exit(f"{what}: expected exactly one {old!r}, found {src.count(old)}")
    return src.replace(old, new)


def split_shebang(src):
    if src.startswith("#!"):
        first, rest = src.split("\n", 1)
        return first, rest
    return None, src


def strip_final_exit(src, what):
    lines = src.rstrip("\n").split("\n")
    if lines[-1].strip() != "exit 0":
        sys.exit(f"{what}: does not end in `exit 0`")
    return "\n".join(lines[:-1]).rstrip("\n") + "\n"


def banner(label):
    return f"{RULE}\n# {label}\n{RULE}\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True, type=pathlib.Path)
    ap.add_argument("--forge", type=pathlib.Path)
    ap.add_argument("--forge-label", default="Forge fragment")
    ap.add_argument("--personal", type=pathlib.Path)
    ap.add_argument("--instructions", type=pathlib.Path,
                    help="portable CLAUDE.md text replacing the personal fragment's placeholder")
    ap.add_argument("--project", type=pathlib.Path)
    ap.add_argument("--project-label", default="project")
    a = ap.parse_args()

    fragments = []  # (label, source)
    if a.forge:
        fragments.append((f"{a.forge_label} ({a.forge.parent.parent.name}/templates/{a.forge.name})", read(a.forge)))
    if a.personal:
        src = read(a.personal)
        if a.instructions:
            src = replace_once(
                src,
                "# CLAUDE.md (cloud sessions)\n\n<!-- Replace with the portable parts of your local ~/.claude/CLAUDE.md. -->\n",
                read(a.instructions), "personal fragment")
        fragments.append((f"Personal fragment ({a.personal.parent.parent.name}/templates/{a.personal.name})", src))
    if a.project:
        src = read(a.project)
        digest = hashlib.sha256(a.project.read_bytes().replace(b"\r\n", b"\n")).hexdigest()
        src = replace_once(src, "@FRAGMENT_SHA256@", digest, "project fragment")
        fragments.append((f"Project fragment: {a.project_label} .claude/cloud-environment/{a.project.name} @ {digest[:12]}", src))
    if not fragments:
        sys.exit("no fragment given")

    shebang = None
    parts = []
    for i, (label, src) in enumerate(fragments):
        line, body = split_shebang(src)
        shebang = shebang or line
        if i < len(fragments) - 1:
            body = strip_final_exit(body, label)
        parts.append(banner(label) + body.lstrip("\n"))
    script = (shebang or "#!/bin/bash") + "\n" + "\n".join(parts)
    a.out.write_text(script, encoding="utf-8", newline="\n")
    print(f"{a.out}: {len(fragments)} fragment(s), {len(script)} characters")


if __name__ == "__main__":
    main()
