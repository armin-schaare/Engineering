# claude-config

My Claude Code settings, shared by my machines and by cloud sessions. [chezmoi](https://chezmoi.io) applies what belongs in `~/.claude`; skills that know this repository read the rest straight from this checkout.

| Path | Holds | Reaches Claude through |
| --- | --- | --- |
| `user-data/` | Data the skills maintain, one folder per topic | The skills read and write it here; `~/.claude/user-data` is a link to it |
| `plugin-settings/<plugin>.json` | Plugin settings valid on every machine | The skills read it here |
| `plugin-settings/<hostname>/<plugin>.json` | Keys that differ per machine, such as folder paths; they win over the shared file | The skills read it here |
| `user-settings/common.json` | `settings.json` keys for every machine and cloud session | `chezmoi apply` merges them into `~/.claude/settings.json` |
| `user-settings/workstation.json`, `user-settings/machines/<hostname>.json` | The same for my computers only, and for one computer | `chezmoi apply` |
| `user-settings/cloud.json` | The same for cloud sessions only | `chezmoi apply` |
| `user-home/private_dot_claude/CLAUDE.md.tmpl` | `~/.claude/CLAUDE.md`; parts in `if not $cloud` stay out of cloud sessions | `chezmoi apply` |

**Never put a secret here.** Credentials stay in `~/.secrets/`, the keyring or an environment's variables.

## Changing a setting

Edit the file here, not the one in `~/.claude`, then run `chezmoi diff` and `chezmoi apply`, commit and push. On another machine, `chezmoi update` pulls and applies.

The merge into `settings.json` leaves every key alone that no file here names, such as the permission rules Claude Code adds. Lists are united, so removing an entry here does not remove it from a machine that already has it; delete it there as well. A plugin is turned off everywhere by setting it to `false`.

## Setting up a computer

Run `/claude-config-setup` (plugin `dev-machine-gears`) in Claude Code on that computer. It clones this repository, captures what only that computer has, and switches `~/.claude` over after a backup.

## Cloud sessions

Attach this repository to the session, install chezmoi in the environment's setup script, and run this first in the session:

```bash
chezmoi init --apply --source <checkout>
```

Sessions there read this repository and never change it.
