"""Command-line interface of [distribution-name]."""

import argparse
from importlib.metadata import version


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(prog="[command]", description="[One-sentence description]")
    parser.add_argument("--version", action="version", version=version("[distribution-name]"))
    commands = parser.add_subparsers(dest="command", required=True)

    commands.add_parser("serve", help="run the application")

    args = parser.parse_args(argv)
    if args.command == "serve":
        raise SystemExit("serve is not implemented yet")
