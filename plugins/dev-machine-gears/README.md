# dev-machine-gears

Keep a developer workstation in shape — Docker without Docker Desktop on Windows/WSL2, PowerShell launchers for Compose stacks, disk-space reclaim, a baseline Python/uv setup, and Claude Code settings shared between machines.

## Skills

| Skill | Description |
| --- | --- |
| [`/claude-config-setup`](skills/claude-config-setup/SKILL.md) | Set up a computer's Claude Code settings from one private git repository, claude-config, so every machine and cloud session shares them: installs chezmoi, creates the repository from this computer's ~/.claude or joins an existing one, captures what only this computer has (additional directories, local marketplaces, folder paths), then after a backup merges the shared keys into settings.json, assembles CLAUDE.md and links the user-data directory into the checkout. Never copies permission rules, hooks or environment values, and leaves keys it does not manage alone. Safe to re-run. Windows, macOS and Linux. Use when setting up Claude Code on a new computer, when settings, CLAUDE.md or skill data should follow the user between computers and cloud sessions, or when two computers have drifted apart; invoke with /claude-config-setup. |
| [`/dev-disk-reclaim`](skills/dev-disk-reclaim/SKILL.md) | Reclaim disk space on a developer workstation that is running out — the areas OS cleaners handle (temp dirs, Recycle Bin, Windows component store, crash dumps) and the larger ones they miss: container build caches, Docker volumes, the WSL2 VHDX and package-manager caches (cargo, npm, Gradle, Go). Ranks targets by bytes actually reclaimable, states the regeneration cost of each deletion, and compacts virtual disks so the host drive gets the space back; sizes the uv cache and runtimes and hands them to python-uv-doctor. Also triages extra Python installs that endpoint scanners such as FortiClient flag, without breaking the app that ships them. Use when a drive is full or nearly full, when Docker or the WSL disk image has grown large, or when an endpoint scanner flags Python installs; invoke with /dev-disk-reclaim. |
| [`/docker-compose-powershell-launcher`](skills/docker-compose-powershell-launcher/SKILL.md) | Write, translate or fix a PowerShell launcher for a Docker Compose stack on Windows — a thin `compose.ps1` pass-through wrapper or a larger start-up orchestrator — that works on both Docker Desktop and bare Docker CLI + WSL2: backend detection, bind-mount path conversion, Compose command selection, readiness detection, access banners, failed-container reporting, profile-aware `down` and env-file-aware `restart`. Use when the user wants a `.ps1` equivalent of a bash `docker compose up` script, Windows support for a Compose start script, or a launcher that misbehaves on Windows. |
| [`/docker-wsl2-setup`](skills/docker-wsl2-setup/SKILL.md) | Sets up Docker and Docker Compose on Windows without Docker Desktop — Docker CLI, Compose and Buildx via WinGet, rootless dockerd in WSL2 as the engine, `DOCKER_HOST=tcp://127.0.0.1:2375`, and the lingering, idle-timeout and logon-task settings that keep the daemon running unattended. Also diagnoses and repairs an existing setup: daemon unreachable or dying when the last WSL terminal closes, a stale WSL IP or slow `localhost` in `DOCKER_HOST`, silent `docker run` output, failing image pulls, connection resets during long test runs, and a native PostgreSQL shadowing a container port. Use when installing Docker on Windows without Docker Desktop or troubleshooting this WSL2 Docker setup. |
| [`/python-uv-doctor`](skills/python-uv-doctor/SKILL.md) | Bring a workstation's Python/uv setup to a known baseline so uv stops downloading private CPython runtimes that endpoint scanners such as FortiClient then flag: installs or patches the newest stable CPython minor as the system Python, blocks bare `pip install` outside a venv (PIP_REQUIRE_VIRTUALENV), makes uv prefer the system Python, pins it globally, rebuilds project venvs stranded on uv-managed runtimes or an older system Python, uninstalls runtimes nothing uses, and prunes the uv cache. Reports — never edits — project `.python-version` pins and MCP launchers that keep an old runtime alive. Windows, macOS and Linux. Use when uv keeps downloading Python runtimes, a scanner flags a uv-managed interpreter, to find which project or MCP launcher holds an old runtime, or to check a machine's Python/uv setup; invoke with /python-uv-doctor. |

## Other agents

The skills follow the open [Agent Skills](https://agentskills.io) format, so agents other than Claude can use them too. Copy the folders under [`skills/`](skills/) into the skills directory your agent reads: `~/.agents/skills/` is read by Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode. To update, copy them again.

- **Skill names** carry no plugin prefix. Invoke a skill by its bare name, in your agent's own syntax.
- **Dependencies** are not installed for you: copy the skills of the plugins under [Dependencies](#dependencies) as well.

## Dependencies

Installed automatically with this plugin:

- [`dev-essentials`](../dev-essentials/README.md)
