#!/usr/bin/env python3
"""Fail when a tracked file names something its readers must not see.

Text grows from work its later readers have no access to: a customer's
repositories, a firm's clients, an employer's internal groups, a colleague's
merge request. In a skill that ships beyond those projects, a website, public
docs or an open-source repository, such names are noise at best and a leak at
worst. gitleaks stops credentials; this check stops names, from a list the
repository keeps itself in `scripts/name-guard/confidential-names.json`:

    {
      "rules": "AGENTS.md, *Customer-neutral content*",
      "paths": "tracked",
      "exempt": ["plugins/internal-only"],
      "deny": ["acme", "widget(?!s)"],
      "allowed-refs": ["fluxcd/flux2", "typescript-eslint"]
    }

- `deny` — names of projects, products or organizations, as case-insensitive
  regular expressions matched at the start of a word. Each hit is a `NAME`.
- `deny-hmac` — names that must not be written down even in the repository,
  such as the clients of a firm whose client list is confidential. Each entry is
  the hex HMAC-SHA256 of one name, normalized (see below), under a key that is
  kept out of the repository. The check normalizes every run of one to
  `hmac-max-words` words (default 4) of each scanned line the same way, hashes
  it under the same key and reports a match as a `NAME`. The key comes from the
  environment variable named by `hmac-key-env` (default
  `CONFIDENTIAL_NAMES_KEY`), or from the file whose path is in that variable
  with `_FILE` appended. Without a key the hashed names are skipped with a
  warning, except in CI (`CI` set), where a missing key fails the check.
  Where the clear list is at hand too, in the file named by the variable
  `hmac-list-env` (default `CONFIDENTIAL_NAMES_LIST_FILE`), the check also
  fails as `STALE` when `deny-hmac` no longer matches it, so a name added to
  the list but never hashed is caught at the next local run. A repository
  without `deny-hmac` ignores both variables. Set user-wide, they serve one
  list; a second repository with a list of its own names its own variables
  (`hmac-key-env`, `hmac-list-env`).
- `allowed-refs` — projects whose public issues, merge requests and pull
  requests the text may cite. Once the key is there, any other `<project>#<n>`
  or `<project>!<n>` is a `REF`. Without it no reference is checked, since `#`
  and `!` mean other things in most repositories; `"refs": true` or `false`
  overrides that.
- `paths` — what is scanned, relative to the repository root: a list of files
  and directories, or `"tracked"` (the default) for every file git tracks, so a
  new directory is covered without an edit here; narrow it with `exempt`.
- `exempt` — paths below those that are not scanned, such as a plugin that
  ships only to the organization the names belong to. The configuration file
  itself is never scanned.
- `rules` — where the repository explains the rule; printed with the findings.

Normalizing a name or a run of words: Unicode case folding, accents removed,
then every run of characters that are not letters or digits becomes one space
(`Gestion Immobilière` and `gestion-immobiliere` both give
`gestion immobiliere`). `--hash-names FILE` prints the `deny-hmac` list for the
names in FILE, one per line (`#` starts a comment), under the same key; without
FILE it reads the clear list from `hmac-list-env`.

Without the configuration file the check has nothing to look for and passes. A
finding is fixed in the text: replace the name with a neutral one
(`example.com`, Acme, `<group>/<project>`, a sector) and keep the lesson, its
date and its versions.

The script uses the standard library only and installs nothing. It comes from
the git-hooks-knowledge skill (git-essentials plugin) and is copied unchanged:
a wrong rule is fixed there.

Usage:
    python check-confidential-names.py [REPO_ROOT] [--config FILE] [--base REF]   # --base is accepted and ignored
    python check-confidential-names.py --hash-names [FILE] [--config FILE]

`--config` names the configuration file, relative to REPO_ROOT, for a
repository that keeps it elsewhere than the default path.

Exit status: 0 = no finding, or no configuration; 1 = at least one finding, an
unreadable configuration, hashed names without a key in CI, or `deny-hmac`
out of step with the clear list.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

CONFIG = Path("scripts") / "name-guard" / "confidential-names.json"
TEXT_SUFFIXES = {".md", ".json", ".jsonc", ".yml", ".yaml", ".py", ".sh", ".ps1", ".mjs",
                 ".js", ".ts", ".toml", ".txt", ".env", ".html", ".css", ".astro", ".svelte",
                 ".mdx", ".tsx", ".jsx", ".cjs", ".svg", ".xml"}
REF_RE = re.compile(r"(?<![\w./-])([A-Za-z0-9][\w.-]*(?:/[\w.-]+)*)[#!](\d+)\b")
WORD_RE = re.compile(r"[^\W_]+")


def normalize_words(text: str) -> list[str]:
    folded = unicodedata.normalize("NFKD", text.casefold())
    folded = "".join(c for c in folded if not unicodedata.combining(c))
    return WORD_RE.findall(folded)


def digest(key: bytes, words: list[str]) -> str:
    return hmac.new(key, " ".join(words).encode("utf-8"), hashlib.sha256).hexdigest()


def read_key(env: str) -> bytes | None:
    value = os.environ.get(env, "").strip()
    if not value and os.environ.get(env + "_FILE"):
        try:
            value = Path(os.environ[env + "_FILE"]).read_text(encoding="utf-8").strip()
        except OSError:
            value = ""
    return value.encode("utf-8") if value else None


def hash_list(key: bytes, list_file: str) -> set[str]:
    lines = Path(list_file).read_text(encoding="utf-8").splitlines()
    names = [normalize_words(line.split("#", 1)[0]) for line in lines]
    return {digest(key, w) for w in names if w}


def tracked_paths(root: Path) -> list[str]:
    out = subprocess.run(["git", "-C", str(root), "ls-files", "-z"], capture_output=True,
                         check=True).stdout.decode("utf-8")
    return [p for p in out.split("\0") if p]


def option(name: str) -> str | None:
    if name in sys.argv:
        i = sys.argv.index(name)
        return sys.argv[i + 1] if i + 1 < len(sys.argv) else ""
    return None


def scanned_files(root: Path, paths: list[str], exempt: list[str], tracked: bool = False):
    exempt = [e.strip("/") for e in exempt]
    for top in paths:
        base = root / top
        if tracked:
            candidates = [base]
        else:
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
    positional = [a for i, a in enumerate(sys.argv[1:], 1)
                  if not a.startswith("-") and sys.argv[i - 1] not in ("--config", "--base", "--hash-names")]
    if "--hash-names" in sys.argv:
        i = sys.argv.index("--hash-names") + 1
        if i < len(sys.argv) and not sys.argv[i].startswith("-"):
            positional = [a for a in positional if a != sys.argv[i]]
    root = Path(positional[0] if positional else ".")
    given = option("--config")
    config_rel = Path(given or CONFIG)
    config_file = root / config_rel
    hash_names = option("--hash-names")

    if not config_file.is_file():
        if hash_names is not None:
            print(f"  BROKEN  no {config_rel.as_posix()}: it names the key's variable")
            return 1
        print(f"  OK      no {config_rel.as_posix()}: no names to look for")
        return 0
    try:
        config = json.loads(config_file.read_text(encoding="utf-8"))
        deny = [str(d) for d in config.get("deny", [])]
        hashed = {str(h).lower() for h in config.get("deny-hmac", [])}
        max_words = int(config.get("hmac-max-words", 4))
        key_env = str(config.get("hmac-key-env", "CONFIDENTIAL_NAMES_KEY"))
        list_env = str(config.get("hmac-list-env", "CONFIDENTIAL_NAMES_LIST_FILE"))
        allowed = {str(a) for a in config.get("allowed-refs", [])}
        check_refs = bool(config.get("refs", "allowed-refs" in config))
        name_re = re.compile(r"\b(?:" + "|".join(deny) + r")", re.IGNORECASE) if deny else None
    except (OSError, ValueError, re.error) as exc:
        print(f"  BROKEN  {config_rel.as_posix()}: {exc}")
        return 1

    key = read_key(key_env)
    list_file = os.environ.get(list_env, "").strip()
    if hash_names is not None:
        if not key:
            print(f"  BROKEN  no key in ${key_env} or ${key_env}_FILE")
            return 1
        source = hash_names if hash_names and not hash_names.startswith("-") else list_file
        if not source:
            print(f"  BROKEN  no list: give FILE or set ${list_env}")
            return 1
        print(json.dumps(sorted(hash_list(key, source)), indent=2))
        return 0

    notes: list[str] = []
    findings: list[str] = []
    # Only where this repository hashes names: the variables may be set user-wide.
    if hashed and key and list_file:
        try:
            expected = hash_list(key, list_file)
        except OSError as exc:
            print(f"  BROKEN  ${list_env}: {exc}")
            return 1
        if expected != hashed:
            missing, extra = len(expected - hashed), len(hashed - expected)
            findings.append(
                f"  STALE   deny-hmac does not match ${list_env}: {missing} name(s) not hashed, "
                f"{extra} hash(es) of names no longer listed; regenerate with "
                f"`python <this script> --hash-names --config {config_rel.as_posix()}`")
    if hashed and not key:
        if os.environ.get("CI"):
            print(f"  BROKEN  {len(hashed)} hashed name(s) but no key in ${key_env} or ${key_env}_FILE")
            return 1
        notes.append(f"  SKIP    {len(hashed)} hashed name(s): no key in ${key_env} or ${key_env}_FILE")
        hashed = set()

    tracked = config.get("paths", "tracked") == "tracked"
    if tracked:
        try:
            paths = tracked_paths(root)
        except (OSError, subprocess.CalledProcessError) as exc:
            print(f"  BROKEN  `paths: tracked` needs git: {exc}")
            return 1
    else:
        paths = config["paths"]
    exempt = [*config.get("exempt", []), config_rel.as_posix()]

    for rel, path in scanned_files(root, paths, exempt, tracked):
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except (UnicodeDecodeError, OSError):
            continue
        for no, line in enumerate(lines, 1):
            if name_re:
                for m in name_re.finditer(line):
                    findings.append(f"  NAME    {rel}:{no}: `{m.group(0)}`")
            if hashed:
                words = normalize_words(line)
                for i in range(len(words)):
                    for n in range(1, max_words + 1):
                        if i + n <= len(words) and digest(key, words[i:i + n]) in hashed:
                            findings.append(f"  NAME    {rel}:{no}: `{' '.join(words[i:i + n])}` (hashed list)")
            if check_refs:
                for m in REF_RE.finditer(line):
                    if m.group(1) not in allowed:
                        findings.append(f"  REF     {rel}:{no}: `{m.group(0)}`")

    for note in notes:
        print(note)
    if findings:
        print("\n".join(findings))
        rules = config.get("rules")
        print(f"\n{len(findings)} finding(s)" + (f"; the rule: {rules}" if rules else ""))
        return 1
    shown = exempt[:-1]  # the configuration file itself goes unsaid
    scope = ("every tracked file" if tracked else ", ".join(paths)) + (
        f" (except {', '.join(shown)})" if shown else "")
    print(f"  OK      no confidential names in {scope}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
