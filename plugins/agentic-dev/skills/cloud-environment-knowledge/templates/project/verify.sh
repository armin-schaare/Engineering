#!/bin/bash
#
# <project>'s own checks for its cloud environment, run from the repository
# root by cloud-environment-knowledge's verify-project-setup.sh (with --repo)
# after start-services.sh. One line per check; exits non-zero if any fails, and
# never prints a credential's value.

set -uo pipefail

failures=0
pass() { printf '  ✅ %s\n' "$*"; }
fail() { printf '  ‼️  %s\n' "$*"; failures=$((failures + 1)); }

# Check what the project's build actually depends on, each against its source
# of truth in the repository rather than a value repeated here. Typical checks:

# 1. Toolchain matches CI — read the version from the CI file, compare with the
#    installed one, and name the variable in setup-project.sh to update.

# 2. Every tool the setup script installs is on PATH.

# 3. Every service start-services.sh starts answers, and its state is current
#    (e.g. applied migrations == migration files).

# 4. Every private dependency is reachable with the credentials configured
#    (e.g. `git ls-remote <index> HEAD`), and every allowed domain the README
#    lists answers (`curl -s -o /dev/null -w '%{http_code}'`, anything but 000).

exit $((failures > 0))
