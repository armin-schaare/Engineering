---
name: claude-config-setup
description: >-
  Set up a computer's Claude Code settings from one private git repository, claude-config, so
  every machine and cloud session shares them: installs chezmoi, creates the repository from
  this computer's ~/.claude or joins an existing one, captures what only this computer has
  (additional directories, local marketplaces, folder paths), then after a backup merges the
  shared keys into settings.json, assembles CLAUDE.md and links the user-data directory into
  the checkout. Never copies permission rules, hooks or environment values, and leaves keys it
  does not manage alone. Safe to re-run. Windows, macOS and Linux. Use when setting up Claude
  Code on a new computer, when settings, CLAUDE.md or skill data should follow the user between
  computers and cloud sessions, or when two computers have drifted apart; invoke with
  /claude-config-setup.
---

# Claude Config Setup

Puts one computer on the user's `claude-config` repository. The first run creates the
repository; a run on any further computer joins it. What the repository holds and who reads
it is in its own README ([`templates/readme.md`](templates/readme.md)); how skills find the
checkout is in `claude-plugin-knowledge` (`skill-crafting` plugin), *Where skills keep the
user's data*.

Run it in Claude Code **on the computer to set up**, never in a cloud session: there the
repository is attached and applied instead (`cloud-environment-knowledge`, `agentic-dev`
plugin, *Settings from a `claude-config` repository*).

## 1. Survey

```bash
python <skill-dir>/scripts/claude-config.py survey
gh api "repos/$(gh api user --jq .login)/claude-config" --jq '[.full_name, .private] | @tsv'
```

The survey prints names, never values. Tell the user in a few lines what would be shared, what
stays on this computer, and which of two cases applies:

- **The repository exists:** this computer joins it.
- **It does not:** ask whether to create `<login>/claude-config` as a **private** repository,
  and where to clone it (default: beside their other checkouts). If a public repository of
  that name exists, stop: these settings name customers, projects and paths.

## 2. Install chezmoi and get the checkout

| System | Install |
| --- | --- |
| Windows | `winget install --id twpayne.chezmoi --exact` |
| macOS | `brew install chezmoi` |
| Linux | The distribution's package, or a release from `twpayne/chezmoi` checked against its checksums file |

Clone the existing repository, or `git init -b main` an empty directory for a new one. In an
existing checkout, `git pull` first, and stop if it has uncommitted changes that are not
this skill's.

## 3. Capture this computer

```bash
python <skill-dir>/scripts/claude-config.py capture --checkout <checkout>
```

It adds what is missing and overwrites nothing. A `DECIDE` line names a value on which this
computer and the checkout disagree, or a file held back because something in it looks like a
credential. For the first kind, compare the two values yourself unless the name suggests a
secret. For the second, copy the file by hand without the credential, which stays in the
computer's own file. Ask about all of them at once; the checkout's value wins on
the next apply, so a value meant for this computer alone goes into
`user-settings/machines/<hostname>.json`. Then finish by hand what needs judgment:

- **`CLAUDE.md`, new repository:** wrap every section that holds only on the user's computers
  (local paths, Docker, native services, "push to main directly") in
  `{{ if not $cloud -}}` … `{{ end -}}`, and end with the *Cloud sessions* section of
  `cloud-environment-knowledge`'s personal fragment inside `{{ if $cloud }}` … `{{ end -}}`.
  Add a short section saying these files are changed in the checkout, not in `~/.claude`.
- **`CLAUDE.md`, joining:** compare this computer's file with the preview of step 4. Move rules
  only it has into the template, behind
  `{{ if eq .chezmoi.hostname "<hostname>" -}}` when they hold there only.
- **`README.md`, new repository:** the script writes it from the template. In its `user-data/`
  table, replace the `<topic>/` row with one row per folder the checkout has there, saying
  what the folder holds; keep the row while there is none. Leave the rest as it is, so that
  every `claude-config` repository reads the same.
- **Plugin settings:** the script copies each `~/.claude/<plugin>.local.json` whole to
  `plugin-settings/<hostname>/<plugin>.json`, and names each older `<plugin>.local.md`, whose
  front matter you write there as JSON. Move keys that hold everywhere into
  `plugin-settings/<plugin>.json`, and delete from the computer's file every key whose
  value equals the shared one.
- **Not taken:** names the script left out. A marketplace marked as possibly holding a
  credential (a token in its URL, a `headers` map) stays on the computer as well. Permission rules, hooks and `env` stay on the
  computer; offer to add another key only when its value is neither secret nor local.

Before the first commit, scan the checkout for credentials, and read what is about to be
committed.

## 4. Preview, then switch

```bash
python <skill-dir>/scripts/claude-config.py switch --checkout <checkout>
python <skill-dir>/scripts/claude-config.py switch --checkout <checkout> --apply
```

The first command changes nothing. Expect `settings.json` to show mostly reordered keys and one
new `env.CLAUDE_CONFIG_CHECKOUT`; `CLAUDE.md` must show only intended changes. Show the user a
summary and get a yes before `--apply`, which backs up to `~/claude-config-backup-<time>`,
applies, and replaces `~/.claude/user-data` with a link into the checkout. It refuses while a
`user-data` file here is missing from the checkout or differs from it.

`~/.claude/<plugin>.local.json` and `.local.md` files stay where they are, for plugins that do not know the
checkout; skills that do prefer the checkout's.

## 5. Commit and verify

With the user's go, commit and push the checkout (new repository:
`gh repo create claude-config --private --source <checkout> --push`). Then check:

- `chezmoi status` prints nothing, and `survey --checkout <checkout>` says *link into the
  checkout*.
- `settings.json` still has as many `permissions.allow` rules as the backup.
- In a **new** session, a skill that reads user data names a path in the checkout.

## Later

- **Change a setting:** edit the checkout, `chezmoi diff`, `chezmoi apply`, commit, push.
- **Take over changes from another computer:** `chezmoi update`.
- **Remove a list entry or a map key:** removing it from the checkout does not remove it from
  computers that have it; delete it there too, or set a plugin to `false`.
- **Undo:** remove the `user-data` link (the link, not its target), and copy the backup back.
