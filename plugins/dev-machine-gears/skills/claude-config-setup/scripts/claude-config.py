#!/usr/bin/env python3
"""Survey, capture and switch a computer's Claude Code settings to a claude-config checkout.

  survey  [--checkout DIR]             read-only: what is here, what differs
  capture --checkout DIR               write this computer's settings into the checkout;
                                       never overwrites a file or a value already there
  switch  --checkout DIR [--apply]     preview chezmoi's changes; with --apply, back up
                                       ~/.claude's managed files and apply them

Settings values that may be secret or machine-made (env, hooks, permission rules, unknown
keys) are never copied; only their names are printed. Nor is a marketplace, a plugin settings
file, CLAUDE.md or a user-data file in which something looks like a credential. Needs chezmoi for all but survey.
Exit status: 0 = done, 1 = something needs a decision first, 2 = usage or tool error.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

CLAUDE = Path.home() / ".claude"
TEMPLATES = Path(__file__).resolve().parent.parent / "templates"
LAYOUT = {
    "modify_settings.json.tmpl": "user-home/private_dot_claude/modify_private_settings.json",
    "chezmoi.toml.tmpl": "user-home/.chezmoi.toml.tmpl",
    "link-user-data.ps1.tmpl": "user-home/.chezmoiscripts/run_onchange_after_link-user-data.ps1.tmpl",
    "link-user-data.sh.tmpl": "user-home/.chezmoiscripts/run_onchange_after_link-user-data.sh.tmpl",
    "readme.md": "README.md",
}
COMMON = ("attribution", "outputStyle", "language")
WORKSTATION = (
    "model", "plansDirectory", "remoteControlAtStartup", "inputNeededNotifEnabled",
    "agentPushNotifEnabled", "enabledPlugins",
)
SECRET_KEY = re.compile(
    r"token|secret|passw|passphrase|credential|bearer|cookie|headers|auth(?!or)|(?:api|private|access|signing)[_-]?key|^key$", re.I)
SECRET_VALUE = re.compile(
    r"://(?!git@)[^/\s\"'<>@]+@"  # user or token in a URL; git@ is the plain SSH form
    r"|[?&][\w-]*(?:token|key|secret|sig|signature|password)=[^&\s]"
    r"|\b(?:gh[a-z]_|github_pat_|gl[a-z]{2,6}-|sk-|xox[a-z]-|AKIA)[\w-]{12,}"
    r"|-----BEGIN [A-Z ]*PRIVATE KEY", re.I)
CLOUD_FLAG = '{{- $cloud := eq (env "CLAUDE_CODE_REMOTE") "true" -}}\n'


def text(path: Path) -> str:
    return path.read_bytes().decode("utf-8").replace("\r\n", "\n")


def write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content.encode("utf-8"))


def load(path: Path) -> dict:
    return json.loads(text(path) or "{}") if path.exists() else {}


def suspects(value: object, name: str = "") -> list[str]:
    """Names, never values, of the entries that may hold a credential."""
    if isinstance(value, dict):
        found = []
        for key, sub in value.items():
            path = f"{name}.{key}" if name else str(key)
            found += [path] if SECRET_KEY.search(str(key)) and sub else suspects(sub, path)
        return found
    if isinstance(value, list):
        return sorted({n for sub in value for n in suspects(sub, name)})
    return [name] if isinstance(value, str) and SECRET_VALUE.search(value) else []


def chezmoi() -> str:
    found = shutil.which("chezmoi")
    links = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft/WinGet/Links/chezmoi.exe"
    if not found and links.is_file():  # installed, but this shell's PATH is older
        found = str(links)
    if not found:
        sys.exit("chezmoi is not installed")
    return found


def hostname() -> str:
    # chezmoi's own idea of the name, since its template looks the file up by it
    out = subprocess.run([chezmoi(), "execute-template", "{{ .chezmoi.hostname }}"],
                         capture_output=True, text=True, check=True, cwd=Path.home())
    return out.stdout.strip()


def is_local(marketplace: dict) -> bool:
    return marketplace.get("source", {}).get("source") in ("directory", "file")


def split(settings: dict) -> tuple[dict, dict, dict, list[str]]:
    """This computer's settings as (common, workstation, machine, names left out)."""
    common = {k: settings[k] for k in COMMON if k in settings}
    work = {k: settings[k] for k in WORKSTATION if k in settings}
    machine: dict = {}
    dirs = settings.get("permissions", {}).get("additionalDirectories")
    if dirs:
        machine["permissions"] = {"additionalDirectories": dirs}
    held = []
    for name, entry in settings.get("extraKnownMarketplaces", {}).items():
        if suspects(entry):
            held.append(f"extraKnownMarketplaces.{name} (may hold a credential)")
            continue
        layer = machine if is_local(entry) else work
        layer.setdefault("extraKnownMarketplaces", {})[name] = entry
    left = [k for k in settings if k not in (*COMMON, *WORKSTATION, "permissions", "extraKnownMarketplaces")]
    left += [f"permissions.{k}" for k in settings.get("permissions", {}) if k != "additionalDirectories"]
    left += [f"env.{k}" for k in settings.get("env", {}) if k != "CLAUDE_CONFIG_CHECKOUT"]
    return common, work, machine, sorted([k for k in left if k != "env"] + held)


def add_missing(layer: dict, new: dict, where: str, conflicts: list[str]) -> bool:
    """Add new's keys to layer (maps one level deep); a differing value is a conflict."""
    changed = False
    for key, value in new.items():
        if key not in layer:
            layer[key] = value
            changed = True
        elif isinstance(value, dict) and isinstance(layer[key], dict):
            for sub, v in value.items():
                if sub not in layer[key]:
                    layer[key][sub] = v
                    changed = True
                elif layer[key][sub] != v:
                    conflicts.append(f"{where}: {key}.{sub} differs from this computer's")
        elif layer[key] != value:
            conflicts.append(f"{where}: {key} differs from this computer's")
    return changed


def plugin_files() -> list[Path]:
    """Plugin settings in ~/.claude, not Claude Code's own settings.local.json."""
    found = [*CLAUDE.glob("*.local.json"), *CLAUDE.glob("*.local.md")]
    return sorted(p for p in found if p.name != "settings.local.json")


def data_files(root: Path) -> list[Path]:
    return [p.relative_to(root) for p in sorted(root.rglob("*")) if p.is_file() and p.name != "desktop.ini"]


def linked(checkout: Path | None) -> bool:
    data = CLAUDE / "user-data"
    return bool(checkout) and data.exists() and data.resolve() == (checkout / "user-data").resolve()


def compare_data(checkout: Path) -> tuple[list[Path], list[Path]]:
    """user-data files the checkout lacks, and those that differ from it."""
    here, there = CLAUDE / "user-data", checkout / "user-data"
    if not here.exists() or linked(checkout):
        return [], []
    names = data_files(here)
    same = lambda n: (here / n).read_bytes().replace(b"\r\n", b"\n") == (there / n).read_bytes().replace(b"\r\n", b"\n")
    return ([n for n in names if not (there / n).exists()],
            [n for n in names if (there / n).exists() and not same(n)])


def survey(checkout: Path | None) -> int:
    settings = load(CLAUDE / "settings.json")
    common, work, machine, left = split(settings)
    print("common:       ", ", ".join(common) or "-")
    print("workstation:  ", ", ".join(work) or "-")
    print("this computer:", ", ".join(f"{k}.{s}" for k, v in machine.items() for s in v) or "-")
    print("not managed:  ", ", ".join(left) or "-")
    print("CLAUDE.md:    ", "yes" if (CLAUDE / "CLAUDE.md").exists() else "no")
    print("plugin files: ", ", ".join(p.name for p in plugin_files()) or "-")
    data = CLAUDE / "user-data"
    print("user-data:    ", "link into the checkout" if linked(checkout) else f"{len(data_files(data))} file(s)" if data.exists() else "-")
    env = settings.get("env", {}).get("CLAUDE_CONFIG_CHECKOUT")
    print("checkout set: ", env or "-")
    if checkout and checkout.exists():
        missing, differ = compare_data(checkout)
        for name in missing:
            print(f"  only here: user-data/{name.as_posix()}")
        for name in differ:
            print(f"  differs:   user-data/{name.as_posix()}")
    return 0


def capture(checkout: Path) -> int:
    host = hostname()
    fresh = not (checkout / ".chezmoiroot").exists()
    wrote: list[str] = []
    conflicts: list[str] = []

    def put(rel: str, content: str) -> None:
        if not (checkout / rel).exists():
            write(checkout / rel, content)
            wrote.append(rel)

    put(".chezmoiroot", "user-home\n")
    put(".gitattributes", "* text=auto eol=lf\n")
    for source, target in LAYOUT.items():
        put(target, text(TEMPLATES / source))
    put("user-settings/cloud.json", "{}\n")

    common, work, machine, left = split(load(CLAUDE / "settings.json"))
    for rel, new in (("user-settings/common.json", common), ("user-settings/workstation.json", work),
                     (f"user-settings/machines/{host}.json", machine)):
        layer = load(checkout / rel)
        if add_missing(layer, new, rel, conflicts) or not (checkout / rel).exists():
            write(checkout / rel, json.dumps(layer, indent=2, ensure_ascii=False) + "\n")
            wrote.append(rel)

    if (CLAUDE / "CLAUDE.md").exists():
        rules = text(CLAUDE / "CLAUDE.md")
        if fresh and "{{" in rules:
            conflicts.append("CLAUDE.md contains '{{': write user-home/private_dot_claude/CLAUDE.md.tmpl by hand, escaping it")
        elif fresh and SECRET_VALUE.search(rules):
            conflicts.append("CLAUDE.md may hold a credential: not copied")
        elif fresh:
            put("user-home/private_dot_claude/CLAUDE.md.tmpl", CLOUD_FLAG + rules)
    for path in plugin_files():
        name = path.name.split(".local.")[0] + ".json"
        if path.suffix == ".json":
            values = load(path)
            shared, own = load(checkout / "plugin-settings" / name), checkout / "plugin-settings" / host / name
            if shared == values or own.exists():
                continue
            if found := suspects(values):
                conflicts.append(f"{path.name}: not copied, may hold a credential: {', '.join(found)}")
            else:
                put(f"plugin-settings/{host}/{name}", text(path))
        elif not (checkout / "plugin-settings" / host / name).exists():
            conflicts.append(f"{path.name}: write its keys as JSON to plugin-settings/{host}/{name}")

    missing, differ = compare_data(checkout)
    for name in missing:
        content = text(CLAUDE / "user-data" / name)
        if SECRET_VALUE.search(content):
            conflicts.append(f"user-data/{name.as_posix()}: not copied, may hold a credential")
        else:
            put(f"user-data/{name.as_posix()}", content)
    conflicts += [f"user-data/{n.as_posix()}: this computer's copy differs from the checkout's" for n in differ]

    for rel in wrote:
        print("wrote    ", rel)
    if left:
        print("not taken", ", ".join(left))
    for line in conflicts:
        print("DECIDE   ", line)
    return 1 if conflicts else 0


def switch(checkout: Path, apply: bool) -> int:
    missing, differ = compare_data(checkout)
    if missing or differ:
        for name in (*missing, *differ):
            print(f"DECIDE    user-data/{name.as_posix()} is not in the checkout as it is here")
        if apply:
            return 1
    exe = chezmoi()
    source = ["--source", str(checkout)]
    if not apply:
        return subprocess.run([exe, *source, "diff", "--exclude", "scripts", "--no-pager"]).returncode
    if subprocess.run([exe, "init", *source]).returncode:
        return 2
    status = subprocess.run([exe, "status"], capture_output=True, text=True)
    if status.returncode == 0 and not status.stdout.strip() and linked(checkout):
        print("nothing to change: ~/.claude already follows", checkout)
        return 0
    backup = Path.home() / f"claude-config-backup-{datetime.datetime.now():%Y-%m-%d-%H%M%S}"
    backup.mkdir(mode=0o700)  # a copy of settings.json can hold credentials
    for path in (CLAUDE / "settings.json", CLAUDE / "CLAUDE.md", *plugin_files()):
        if path.exists():
            shutil.copy2(path, backup / path.name)
    data = CLAUDE / "user-data"
    moved = data.exists() and not linked(checkout)
    if moved:
        shutil.move(str(data), str(backup / "user-data"))
    print("backup   ", backup)
    code = subprocess.run([exe, "apply", "--force"]).returncode
    if code:
        if moved and not data.exists():
            shutil.move(str(backup / "user-data"), str(data))
        print("chezmoi failed; user-data is back in place, the other originals are in the backup")
        return 2
    if not linked(checkout):
        print("~/.claude/user-data does not lead to the checkout")
        return 1
    print("applied   ~/.claude now follows", checkout)
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=("survey", "capture", "switch"))
    ap.add_argument("--checkout", type=Path)
    ap.add_argument("--apply", action="store_true")
    args = ap.parse_args()
    if args.command == "survey":
        return survey(args.checkout)
    if not args.checkout or not args.checkout.is_dir():
        ap.error("--checkout must name an existing directory")
    checkout = args.checkout.resolve()
    (checkout / "user-data").mkdir(exist_ok=True)
    return capture(checkout) if args.command == "capture" else switch(checkout, args.apply)


if __name__ == "__main__":
    sys.exit(main())
