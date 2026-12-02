#!/bin/bash
#
# Starts what a cloud session needs to build and test <project>: <the services
# setup-project.sh provisions>, ready for use. Running processes are not part of
# the environment snapshot, so this runs once per session, from the repository
# root, and again after pulling changes that need it (new migrations, say).
# Safe to rerun. The project fragment's CLAUDE.md section tells the session to
# run it.
#
# Delete this file, and the CLAUDE.md section in setup-project.sh, if the
# project needs no services in a session.

set -euo pipefail

cd "$(dirname "$0")/../.."

# Non-secret values the tools below read, with the same defaults the setup
# script writes into tool config (e.g. a local database URL).
# export DATABASE_URL="${DATABASE_URL:-postgres://user:password@127.0.0.1:5432/db}"

# --- 1. start each service ---------------------------------------------------
# Native packages, not containers: start them the way the package does, e.g.
#   pg_ctlcluster "$(ls /usr/lib/postgresql | sort -V | tail -1)" main start

# --- 2. wait until each answers ----------------------------------------------
# A service accepts connections before it accepts work; poll with its own
# readiness check and fail with a clear message instead of letting the build
# fail later on a confusing error, e.g.
#   for _ in $(seq 1 30); do pg_isready -h 127.0.0.1 -q && break; sleep 1; done
#   pg_isready -h 127.0.0.1 -q || { echo "PostgreSQL did not become ready" >&2; exit 1; }

# --- 3. bring its state up to date -------------------------------------------
# Migrations, seed data, generated code the build depends on, e.g.
#   sqlx database create && sqlx migrate run --source migrations

echo "<services> ready."
