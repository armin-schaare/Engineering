#!/usr/bin/env python3
"""
check-smtp-creds.py — provider-agnostic SMTP pre-flight tester.

Verify an SMTP relay's connection, TLS, AUTH, and (optionally) a real send BEFORE wiring the
credentials into ZITADEL, the Platform Service, or any app. It isolates the two failure modes
that look alike downstream:

  * a bad *credential*  → AUTH fails  ("could not add smtp auth" in ZITADEL)
  * a bad *sender*      → AUTH ok, but the send is rejected ("sender not authenticated")

It is deliberately NOT provider-specific: it just speaks SMTP. Any relay (Brevo, Postmark,
Amazon SES, Mailgun, …) works.

Credentials are read the same way the zitadel-mcp SMTP tools read them — from a gitignored,
per-provider file `~/.secrets/<provider>/.env[.<profile>]` with keys:

    SMTP_HOST, SMTP_PORT, SMTP_USER, SMTP_PASSWORD, SMTP_FROM   ("Name <addr>")

so the password stays out of your shell history and this program's argv. The password is ONLY
read from that file or the SMTP_PASSWORD environment variable — never as a command-line flag.

Usage
-----
    # auto-discover the one ~/.secrets/*/ folder holding .env.<profile> with SMTP_* keys:
    python check-smtp-creds.py --profile <profile>

    # pin the provider folder explicitly (bare name under ~/.secrets, or an absolute path):
    python check-smtp-creds.py --creds-dir brevo --profile <profile>

    # or point at a specific file:
    python check-smtp-creds.py --env-file ~/.secrets/brevo/.env.<profile>

    # also send a real test mail (the authoritative check that the sender is authenticated):
    python check-smtp-creds.py --profile <profile> --to you@example.com

Exit code is 0 only if every attempted stage passed.
"""

from __future__ import annotations

import argparse
import os
import smtplib
import ssl
import sys
from email.message import EmailMessage
from email.utils import parseaddr
from pathlib import Path


# ── creds loading ───────────────────────────────────────────────────────────

SMTP_KEYS = ("SMTP_HOST", "SMTP_PORT", "SMTP_USER", "SMTP_PASSWORD", "SMTP_FROM")


def parse_env_file(path: Path) -> dict[str, str]:
    """Minimal .env parser: KEY=VALUE, ignoring comments/blanks and surrounding quotes."""
    out: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):]
        if "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        out[key] = val
    return out


def looks_like_smtp_env(path: Path) -> bool:
    try:
        return bool(parse_env_file(path).get("SMTP_HOST"))
    except OSError:
        return False


def env_filename(profile: str | None) -> str:
    return f".env.{profile}" if profile else ".env"


def discover_env_file(profile: str | None) -> Path:
    """Scan ~/.secrets/*/ for one .env[.<profile>] that defines SMTP_HOST (mirrors the MCP)."""
    root = Path.home() / ".secrets"
    fname = env_filename(profile)
    if not root.is_dir():
        raise SystemExit(f"error: {root} does not exist — create a ~/.secrets/<provider>/{fname}.")
    matches = [d / fname for d in sorted(root.iterdir()) if d.is_dir() and (d / fname).is_file()
               and looks_like_smtp_env(d / fname)]
    if len(matches) == 1:
        return matches[0]
    if len(matches) > 1:
        folders = ", ".join(m.parent.name for m in matches)
        raise SystemExit(
            f"error: {fname} with SMTP_* keys found in multiple ~/.secrets folders ({folders}). "
            f'pass --creds-dir to pick one (e.g. --creds-dir {matches[0].parent.name}).'
        )
    raise SystemExit(
        f"error: no ~/.secrets/<provider>/{fname} with SMTP_* keys found. "
        f"create one (e.g. ~/.secrets/brevo/{fname}) or pass --env-file / --creds-dir."
    )


def resolve_env_file(args: argparse.Namespace) -> Path:
    if args.env_file:
        return Path(args.env_file).expanduser()
    if args.creds_dir:
        d = Path(args.creds_dir).expanduser()
        if not d.is_absolute():
            d = Path.home() / ".secrets" / args.creds_dir
        return d / env_filename(args.profile)
    return discover_env_file(args.profile)


# ── output helpers ──────────────────────────────────────────────────────────

def ok(msg: str) -> None:
    print(f"  [OK]   {msg}")


def fail(msg: str, detail: str = "") -> "int":
    print(f"  [FAIL] {msg}")
    if detail:
        print(f"         {detail}")
    return 1


# ── main ────────────────────────────────────────────────────────────────────

def main(argv: list[str] | None = None) -> int:
    # Portable console output: some Windows terminals default to cp1252 and choke on non-ASCII.
    try:
        sys.stdout.reconfigure(encoding="utf-8")  # type: ignore[union-attr]
    except (AttributeError, ValueError):
        pass

    p = argparse.ArgumentParser(
        description="Provider-agnostic SMTP pre-flight tester (connect -> TLS -> auth -> optional send).",
        epilog="The password is read only from the creds file or $SMTP_PASSWORD -- never as a flag.",
    )
    p.add_argument("--profile", help="select ~/.secrets/<provider>/.env.<profile> (omit for the base .env)")
    p.add_argument("--creds-dir", help="provider folder: a bare name under ~/.secrets, or an absolute path")
    p.add_argument("--env-file", help="explicit path to the creds file (overrides discovery)")
    p.add_argument("--to", help="send a real test mail to this address (authoritative sender check)")
    p.add_argument("--host", help="override SMTP_HOST")
    p.add_argument("--port", type=int, help="override SMTP_PORT (default 587)")
    p.add_argument("--user", help="override SMTP_USER")
    p.add_argument("--from", dest="sender", help="override SMTP_FROM (\"Name <addr>\")")
    p.add_argument("--no-tls", action="store_true", help="skip STARTTLS (plain; not for 465)")
    p.add_argument("--timeout", type=int, default=20, help="socket timeout in seconds (default 20)")
    args = p.parse_args(argv)

    env_file = resolve_env_file(args)
    if not env_file.is_file():
        return fail(f"creds file not found: {env_file}")
    creds = parse_env_file(env_file)

    host = args.host or creds.get("SMTP_HOST")
    port = args.port or int(creds.get("SMTP_PORT") or 587)
    user = args.user or creds.get("SMTP_USER")
    sender = args.sender or creds.get("SMTP_FROM")
    # Password: file first, then environment. NEVER from argv.
    password = creds.get("SMTP_PASSWORD") or os.environ.get("SMTP_PASSWORD")

    missing = [k for k, v in (("SMTP_HOST", host), ("SMTP_USER", user), ("SMTP_PASSWORD", password))
               if not v]
    if missing:
        return fail(f"missing {', '.join(missing)} in {env_file} (or $SMTP_PASSWORD).")

    use_tls = not args.no_tls
    implicit_tls = port == 465  # SMTP_SSL from the first byte

    print(f"SMTP pre-flight -- creds: {env_file}")
    print(f"  host={host}:{port}  user={user}  tls={'implicit(465)' if implicit_tls else use_tls}")
    print(f"  from={sender or '(unset)'}" + (f"  send-to={args.to}" if args.to else "  (no send; pass --to to send)"))
    print("stages:")

    ctx = ssl.create_default_context()
    server: smtplib.SMTP | None = None
    try:
        # 1) connect (+ implicit TLS on 465)
        try:
            if implicit_tls:
                server = smtplib.SMTP_SSL(host, port, timeout=args.timeout, context=ctx)
            else:
                server = smtplib.SMTP(host, port, timeout=args.timeout)
            server.ehlo()
            ok(f"connected to {host}:{port}")
        except (OSError, smtplib.SMTPException) as e:
            return fail(f"connect to {host}:{port}", str(e))

        # 2) STARTTLS (skip on implicit TLS or --no-tls)
        if use_tls and not implicit_tls:
            try:
                server.starttls(context=ctx)
                server.ehlo()
                ok("STARTTLS negotiated")
            except smtplib.SMTPException as e:
                return fail("STARTTLS", str(e))
        elif implicit_tls:
            ok("implicit TLS (465)")
        else:
            print("  [skip] TLS (--no-tls)")

        # 3) AUTH — the credential check
        try:
            server.login(user, password)
            ok(f"authenticated as {user}")
        except smtplib.SMTPAuthenticationError as e:
            return fail("auth (wrong/stale/truncated user or password -- not the account login password)",
                        f"{e.smtp_code} {e.smtp_error.decode(errors='replace') if isinstance(e.smtp_error, bytes) else e.smtp_error}")
        except smtplib.SMTPException as e:
            return fail("auth", str(e))

        # 4) send — the sender-authentication check (optional)
        if args.to:
            if not sender:
                return fail("cannot send: SMTP_FROM is unset (need a From address).")
            name, addr = parseaddr(sender)
            if not addr:
                return fail(f"cannot parse a From address from SMTP_FROM={sender!r}")
            msg = EmailMessage()
            msg["From"] = sender
            msg["To"] = args.to
            msg["Subject"] = "check-smtp-creds.py test message"
            msg.set_content(
                "This is a test message from check-smtp-creds.py confirming the SMTP relay accepts this "
                f"credential and sender.\n\nFrom: {sender}\nRelay: {host}:{port}\n"
            )
            try:
                server.send_message(msg)
                ok(f"sent test mail from {addr} to {args.to} (check the inbox / relay logs)")
            except smtplib.SMTPSenderRefused as e:
                return fail(f"send refused for sender {addr} — domain likely not authenticated",
                            f"{e.smtp_code} {e.smtp_error.decode(errors='replace') if isinstance(e.smtp_error, bytes) else e.smtp_error}")
            except smtplib.SMTPException as e:
                return fail("send", str(e))
    finally:
        if server is not None:
            try:
                server.quit()
            except smtplib.SMTPException:
                pass

    print("\nRESULT: all attempted stages passed"
          + ("." if args.to else " (auth only — pass --to to also test a real send)."))
    return 0


if __name__ == "__main__":
    sys.exit(main())
