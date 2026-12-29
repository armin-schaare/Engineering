# claude-config

My Claude Code settings, shared by my machines and by cloud sessions. [chezmoi](https://chezmoi.io) applies what belongs in `~/.claude`; skills that know this repository read the rest straight from this checkout.

## Folders

Each folder has one purpose, and that decides where a value goes:

- a key of Claude Code's own `settings.json`: `user-settings/`
- a value that only the skills of one plugin read: `plugin-settings/`
- records that skills add to as they work: `user-data/`
- a file that has to lie in the home directory: `user-home/`

### `user-settings/`: how Claude Code behaves

Keys of Claude Code's own `settings.json`, such as the model or the enabled plugins. `chezmoi apply` merges them into `~/.claude/settings.json`; no skill reads them here. A key that Claude Code does not know has no effect, so a plugin's values do not belong here.

| Path | Applies to |
| --- | --- |
| `common.json` | Every computer and cloud session |
| `workstation.json` | My computers only |
| `machines/<hostname>.json` | One computer |
| `cloud.json` | Cloud sessions only |

### `plugin-settings/`: what the skills of a plugin need to know

A few fixed keys per plugin, such as folder paths or spreadsheet IDs. I edit them, or a skill does when I agree. The skills read them straight from this checkout; Claude Code and chezmoi ignore them. Which keys a plugin knows is in that plugin's README.

| Path | Applies to |
| --- | --- |
| `<plugin>.json` | Every machine |
| `<hostname>/<plugin>.json` | One machine, for what differs there, such as folder paths; its keys win over the shared file |

### `user-data/`: what the skills have recorded

Data that grows as the skills work, one folder per topic and not per plugin, because several skills may use it. The skills read and write it here; `~/.claude/user-data` is a link to it.

| Path | Holds |
| --- | --- |
| `<topic>/` | What the skills record about that topic |

### `user-home/`: files that belong in the home directory

The source directory of chezmoi (`.chezmoiroot` points to it). `chezmoi apply` writes its files to the home directory.

| Path | Becomes |
| --- | --- |
| `private_dot_claude/CLAUDE.md.tmpl` | `~/.claude/CLAUDE.md`; parts in `if not $cloud` stay out of cloud sessions |
| `private_dot_claude/modify_private_settings.json` | The script that merges `user-settings/` into `~/.claude/settings.json` |
| `.chezmoiscripts/` | Scripts that create the link `~/.claude/user-data` |
| `.chezmoi.toml.tmpl` | The chezmoi configuration of the machine |

## No secrets

**Never put a secret here.** Credentials stay in `~/.secrets/`, the keyring or an environment's variables.

## Changing a setting

Edit the file here, not the one in `~/.claude`. For `user-settings/` and `user-home/`, run `chezmoi diff` and `chezmoi apply`; `plugin-settings/` and `user-data/` take effect at once. Then commit and push. On another machine, `chezmoi update` pulls and applies.

The merge into `settings.json` leaves every key alone that no file here names, such as the permission rules Claude Code adds. Lists are united, so removing an entry here does not remove it from a machine that already has it; delete it there as well. A plugin is turned off everywhere by setting it to `false`.

## Setting up a computer

Run `/claude-config-setup` (plugin `dev-machine-gears`) in Claude Code on that computer. It clones this repository, captures what only that computer has, and switches `~/.claude` over after a backup.

## Cloud sessions

Attach this repository to the session, install chezmoi in the environment's setup script, and run this first in the session:

```bash
chezmoi init --apply --source <checkout>
```

Sessions there read this repository and never change it.
