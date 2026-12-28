---
name: cloud-environment-knowledge
description: >-
  Shared knowledge for Claude Code cloud environments — where cloud sessions start, where
  environments are created and edited, what each field of the environment dialog does,
  how setup scripts are cached, what of a local setup reaches a cloud session (settings,
  CLAUDE.md, skills, plugins), the git identity and commit signing of cloud sessions, and
  how session commits land verified on the default branch. Holds the forge-independent
  steps for choosing an environment's shape (personal or organization-shared), for
  project environments (surveying what a project needs, the committed project fragment,
  drift checks), for personal customizations (gathering, building the setup script,
  verifying, troubleshooting), and for handing work a session cannot do back to the
  user; ships the setup-script fragments and verify scripts. Not invoked directly.
user-invocable: false
---

# Cloud Environment Knowledge

What GitHub and GitLab cloud environments have in common. The forge skills —
`github-cloud-environment` and `gitlab-cloud-environment` — add only what is specific to
their forge and point here for the rest.

Primary sources: [Use Claude Code in the cloud](https://code.claude.com/docs/en/claude-code-on-the-web)
and [Configure cloud environments](https://code.claude.com/docs/en/cloud-environments).
Statements marked *observed* come from inspecting cloud sessions, not from the docs.

## Where cloud sessions start

A cloud session runs on an Anthropic-managed VM (Ubuntu 24.04, x86_64) in a **cloud
environment**, the saved configuration of network access, secrets, variables and setup
script. The same environments apply on every surface:

| Surface | How to start a cloud session | Where the environment is picked |
| --- | --- | --- |
| Browser, [claude.ai/code](https://claude.ai/code) | Type the task in the message box | The **cloud button showing the environment's name**, in the row above the message box |
| Desktop app, **Code** tab | Same message box | The environment button left of the repository and branch chips. Its menu lists **Local**, **Cloud**, **Remote Control**, **WSL** and **SSH**; only **Cloud** starts a cloud session |
| Claude mobile app, **Code** tab | Same | Same selector |
| Terminal | `claude --cloud "<task>"` from a GitHub checkout | `/remote-env` saves the default as `remote.defaultEnvironmentId` in local user settings; it cannot create or edit environments |
| Routines | Each run is a cloud session | The routine's own environment setting |

On localized UIs the labels are translated — German shows **Lokal**, **Cloud**,
**Fernsteuerung**, and **Cloud-Umgebung hinzufügen…** for *Add cloud environment*.

### The Default environment

Onboarding creates **Default**: the trusted default network access, no secrets, no variables, no
setup script. With only Default, every session runs in it. With several environments, the
selector's current pick is used for sessions started by hand, and a project's threads use
the environment set in the project.

Adding configuration to **Default** applies it to every session that does not pick another
environment — the right home for personal customizations that should hold everywhere. A
**separate environment** is the right home for anything with a credential or a narrower
network policy, so that it is only present where it was chosen.

Environments do not inherit from each other: a session runs in **exactly one**, so
personal customizations on Default are absent from a session started in a custom
environment. Put them on every environment in use, each with one combined setup script —
forge fragment first, then the personal fragment, then a project fragment if the
environment has one (*Building the setup script*).

### Creating and editing an environment

**Where:** the **Code** tab of the Claude Desktop app, or [claude.ai/code](https://claude.ai/code)
in the browser — either one. Environments belong to the claude.ai account, so both show
and edit the same environments, and one created in either is selectable in the other and
from the mobile app. Say which surfaces work whenever you send the user to the dialog:
the same is **not** true of every setting that looks alike in the two. Plugins are the
counterexample — the Desktop app's **Plugins** page in its **Code** tab also shows that
computer's local marketplaces, which never reach a cloud session, while claude.ai's
manages only the account's (*Plugins*) — so a user who learned that difference will rightly ask before assuming
environments behave the same.

There is **no settings page and no direct URL** for environments, and personal environments
do not appear in claude.ai account settings. Everything goes through the selector:

1. Open the selector (table above) and select **Cloud**.
2. **Add cloud environment** to create one, or hover an existing environment and select the
   **gear icon** on its right to edit it.
3. Fill in the dialog and save.

Environments cannot be deleted, only **archived** (edit → **Archive**). Archiving stops new
sessions; running sessions keep working, and network secrets stay attached in them — delete
secrets before archiving.

On Team and Enterprise, an Owner can create **organization-shared environments** on the
**Cloud environments** admin page; they appear under **Organization** in the selector and
open read-only for members.

## Environment shape: personal or organization-shared

The forge skills ask this **first**, before anything else, because it decides who runs the
skill, which credential the environment holds, and whether a personal fragment exists at
all. State the shape back once it is chosen, and say which of the steps below it skips.

| | **Personal** (recommended for individuals) | **Organization-shared** |
| --- | --- | --- |
| Who sets it up | Each member, in their own selector | An Owner (Team or Enterprise) on the **Cloud environments** admin page; members see it read-only under **Organization** |
| GitLab credential | The member's own fine-grained personal access token, limited to the projects in play; pushes as the member | One **project or group access token** or **service account** token (Developer role) for everyone; every session pushes as that account |
| GitHub credential | The member's own, through the GitHub proxy | The same — the proxy authenticates the session's own user in either shape (*unverified* for organization-shared environments) |
| Author of session commits | The member, through `GIT_AUTHOR_*` (on GitLab also the committer, `GIT_COMMITTER_*`) | Nobody in particular: a shared `GIT_AUTHOR_*` would credit one person with everyone's commits, so it stays unset and the harness's `Claude` is the author — on GitLab the token's account instead, as author and committer, where push rules check them. The forge records who merged |
| Personal fragment | Yes (attribution, personal `CLAUDE.md`) | **None** — one script serves everyone. Rules that must hold for every session (the **Cloud sessions** section) move into the project fragment |
| Changes | The member edits their own | Only an Owner; everyone else asks |
| Network secrets | Pro and Max | Not available on Team or Enterprise — environment variables only |

Recommend **personal** unless the person is an Owner setting up a team that accepts the
bot identity in exchange for zero per-member setup. Both shapes use the same committed
project fragment (*Project environments*), so a team can start personal and move to
organization-shared later without rewriting it.

## The environment dialog

The fields in the order the dialog shows them — the same when adding and when editing an
environment. *Observed* (2026-10, German UI): each field after **Name** is a row that opens
a page of its own, and a row's summary shows its current state (for example
*Eingeschränkt · 1 Domain · Paketmanager aktiviert*). Keep any write-up of an environment
in this order, so a reader can follow it down the dialog.

| Field | What it carries | Visible to |
| --- | --- | --- |
| **Name** | Label in the selector | — |
| **Network access** | A level picked from a list, with **allowed domains** (one per line, `*.example.com` for subdomains) and an **allow package managers** checkbox. The docs name the levels **None**, **Trusted**, **Full** and **Custom**; the German UI shows a restricted level, *Eingeschränkt*, which carries its own domain list. The English labels of the current dialog are unverified — name the level by what it does and quote the label the user sees | — |
| **Network secrets** | API keys the agent proxy attaches to requests for listed hosts | Nobody — values cannot be viewed after saving and never enter the VM |
| **Setup script** | Bash run as root before Claude Code launches; its filesystem writes are snapshotted | Everyone who uses the environment |
| **Environment variables** | `.env` lines, read into the process environment of every session | **Everyone who uses the environment**, and Claude in every session there |

Keep **Environment variables** for credentials. A setup script cannot export anything into
a session — its process ends before Claude Code starts — but a non-secret value a tool reads
from its environment can usually go into a config file the script writes, which the
snapshot keeps: Cargo's `[env]` table for a database URL, a tool's own config file,
`/etc/environment` only as a last resort. The dialog then holds what must stay out of the
snapshot — and the author (*Being the author without breaking the signature*).

**Environment variables** is the last row, its own page like the others; its summary reads
*Keine für diese Umgebung* (*none for this environment*) until something is set.

### Network secrets vs. environment variables

These are two fields, not one renamed field. Pick per value:

- **Network secrets** — Pro and Max plans only, not yet on Team or Enterprise. Each secret
  has a name, **Allowed websites** (hosts; a
  leading `*.` matches subdomains), a **Credential type** (default **Bearer**; also **Basic**
  and others) and the header that carries the key. Secrets cannot be edited — delete and
  re-add. Requests to a secret's hosts are allowed even if the network access level would
  block them.
- **Environment variables** — every plan. For non-secret values (hosts, git identity,
  timeouts), and for any credential a network secret cannot serve.

A network secret is **never** attached to:

- **GitHub** — the GitHub proxy authenticates GitHub instead.
- **The Anthropic API and public package registries** — npm, JSR, PyPI, crates.io, Go proxy.
- **Setup-script requests** — the agent proxy connects only once Claude Code launches, so a
  setup script must not depend on a secret.
- **Anything that is not an HTTP header on an HTTPS request to a listed host.** A secret
  injected as an API header does not make `git` over HTTPS work against a host that wants
  Basic credentials for git — Anthropic documents exactly this for GitLab: the token
  "authenticates GitLab API requests, not git", and clone or push gets a 401
  ([Connect GitLab](https://claude.com/docs/claude-tag/admins/connections/gitlab)).

Two secrets whose hosts overlap get only one sent. To confirm a secret works, start a
session and call the API with `curl`: it answers as if the key were sent, and the key is
not in `env` or on disk.

## Setup scripts and caching

- Runs as root, before Claude Code launches, on the first session of an environment build.
- **Exit zero** or no session in the environment starts — guard non-critical steps with
  `|| true` and end with `exit 0`.
- **Under roughly five minutes**, or the environment is not cached and the script runs on
  every session.
- The filesystem is then **snapshotted** and reused. Packages, files and Docker images
  persist; running processes do not. That snapshot is also why **no credential belongs in
  the script**: it would be baked into a long-lived image readable by every user of the
  environment.
- The script reruns when the script or the allowed hosts change, and when the cache expires
  after about seven days. It does **not** rerun when an idle VM is restored, so a changed
  script reaches a running session only after its VM is reclaimed — start a new session.
- Environment variables are re-read whenever Claude Code starts in the VM (new session, VM
  restored after idle, VM rebuilt). A new value reaches an existing session only then.

Setup script vs. a repository's SessionStart hook: the setup script provisions the VM for
every repository in the environment; a hook in a repository's `.claude/settings.json` runs
for that repository only (and not at all in a session with several repositories).

## What carries over from a local setup

Cloud sessions start from a fresh clone. What is configured only on the local machine does
not come along ([table](https://code.claude.com/docs/en/cloud-environments#what-carries-over-from-your-setup)):

| Local item | In a cloud session? | Route |
| --- | --- | --- |
| Repo `CLAUDE.md`, `.claude/rules/`, `.claude/skills/`, `.claude/agents/`, `.claude/commands/` | Yes | Part of the clone |
| Repo `.claude/settings.json` (hooks, permissions, `attribution`) | Yes, single-repository sessions only | Commit it |
| `~/.claude/settings.json` | **No** — "not read" | Setup-script fragment (below), or commit keys to the repository |
| `~/.claude/CLAUDE.md` | No | Setup script writes `/root/.claude/CLAUDE.md` — the documented route |
| `~/.claude/skills/` | No | Add the skill on claude.ai (**Plugins** → **Skills** filter); cloud sessions load account skills |
| Plugins installed locally, or enabled in repo `enabledPlugins` | **No** | claude.ai account plugins (below) |
| Organization server-managed settings | Yes | Fetched at session start |
| `claude mcp add` servers (local/user scope) | No | Commit a project `.mcp.json` |

### Plugins

A cloud session has no plugin browser and installs neither locally installed plugins nor
the ones a repository enables. The route is the **claude.ai account** — set up **once per
account**, not per environment: account plugins reach sessions in every environment.

**There are two plugin sets, and only one reaches a cloud session.** The split is not
Desktop versus claude.ai but **account versus local Claude Code** (*observed* 2026-10). Both
claude.ai and the Desktop app have two tabs, **Claude** and **Code**:

| Where the **Plugins** page is opened | Shows |
| --- | --- |
| claude.ai, in both of its tabs; the Desktop app's **Claude** tab | The **account** set: plugins from the Anthropic Directory and from marketplaces added to the account — the same list in all of these |
| The Desktop app's **Code** tab | The account set **plus** that computer's local Claude Code plugins: an **In diesem Projekt** (*In this project*) section, and plugins from marketplaces Claude Code added locally (`claude plugin marketplace add`, local paths included), mixed into the same sections |

A cloud session gets the **account** set only — connector plugins (**GitLab**, **GitHub**)
included. A plugin installed locally, through the CLI or listed only in the Desktop **Code**
tab, never reaches it, however alike the pages look. So add what a cloud session needs on
the account; which set a plugin installed from the Desktop **Code** tab lands in is
unverified, so do not install it there. The account set also reaches local Claude Code
(below), so one account install serves every surface.

1. Open [claude.ai/plugins](https://claude.ai/plugins) (or **Plugins** in the left sidebar of
   the Desktop app's **Claude** tab, which manages the same set). claude.ai
   cannot read a local clone and takes a marketplace from its remote repository.
2. **Add** → **Add marketplace** → **Add from a repository**, enter the GitHub `owner/repo`
   or the Git URL and select **Sync** (private GitHub repositories are accepted through the
   account's GitHub connection; GitLab and Bitbucket only when public), or **Add** →
   **Upload plugin** with a zip of the plugin folder. If the marketplace was added earlier,
   sync it by hand first (**Add** → **Manage marketplaces**), and reinstall plugins already added that have changed since (below).
3. Under **From your marketplaces**, select **Show all** (the filter icon narrows the list
   to one marketplace), open each plugin wanted and select **Add** (*Hinzufügen*), dependencies
   included (a plugin's `plugin.json` lists them under `dependencies`). An umbrella
   plugin that only declares the others as dependencies adds nothing on claude.ai
   (below); skip it.

Account plugins also sync into **local** terminal sessions as `<name>@synced`. Where the same
plugin is installed from a local marketplace too, the local copy wins by name and the
synced copy is reported as not loaded — expected, not an error.

Account plugins are documented to sync into terminal sessions (as `<name>@synced`) and
sessions of the Desktop app's **Claude** tab; for cloud sessions the docs state only that **account skills** load. So a
plugin's skills arrive, and whether its hooks, agents and MCP servers load there too must
be checked in a session (`verify-personal-setup.sh` lists what synced). *Observed*
(2026-10): account plugins land in `~/.claude/plugins/synced/<account-id>/<plugin>/` and
their skills load. Locally, that folder holds exactly the account set: `.marketplaces.json`
lists the account's marketplaces (`scope: account`, plus the Anthropic Directory as
`scope: default`), `manifest.json` the plugins with their versions, and each plugin sits
next to a `<plugin>.meta.json` naming its server-side id and marketplace. A suffix such as
`agentic-dev~g3` is a generation counter from reinstalls. Locally installed plugins live
elsewhere (`~/.claude/plugins/marketplaces/`, `installed_plugins.json`) and are not
synced anywhere. Connector plugins enabled on the account (`github`, `gitlab`) sync too,
as a folder named by an ID that holds only an MCP config — the name is in its
`.claude-plugin/plugin.json`. Hooks and agents are still unchecked, because no plugin tried
so far ships any.

*Observed* on claude.ai (2026-10), where it differs from the CLI:

- **Dependencies are not installed.** Adding a plugin that declares `dependencies` — an
  umbrella plugin, say — lists those plugins under the account's plugins marked
  **Disabled** (*Deaktiviert*), but does not install them, and their detail page offers no
  enable switch. Open each one and select **Add** (*Hinzufügen*); the CLI installs them for
  you.
- **Installed plugins do not follow the marketplace.** With automatic sync on, new
  commits were not picked up, and a manual marketplace sync did not refresh installed
  plugins either — they stayed stale. To bring a change into cloud sessions: sync the
  marketplace by hand, then **uninstall and reinstall every changed plugin**. The
  plugins' `version` was not bumped in these changes; whether a bump makes installed
  plugins update on their own is unverified.
- **A plugin removed upstream is not replaced in place.** When a marketplace splits or
  renames a plugin, the old install stays as it was; uninstall it and install the new
  ones.

Fallback when an account plugin does not load in full: have the setup script place the
plugin directories on disk and set `CLAUDE_CODE_PLUGIN_DIRS` (colon-separated paths) in
Environment variables — plugins loaded that way count as `@inline`. A private repository
then needs a read-only token at setup time, which can only be an environment variable
(network secrets are not attached to setup-script requests). Simpler where it suffices: attach
the plugin repository to the session and have it read the skill files from the clone
(*Attaching a repository*).

## Personal customizations

What makes a session work as the user would: author identity, attribution trailers,
personal instructions. The steps below are the same on every forge; the forge skills call
them from their own phases and add only what differs (which environment, the forge
fragment, how the forge shows the signature).

`templates/setup-personal.sh` is a **fragment** appended to an environment's setup script
(or used alone where no forge fragment is needed). It writes:

- **Attribution** into `/root/.claude/settings.json`, merged so keys written by the harness
  survive. The docs say a cloud session does not read *your machine's* user settings; a file
  the setup script writes into the VM is a different file, and Claude Code honors it there
  (*observed* 2026-10: no `Co-Authored-By` or `Claude-Session:` trailer on a cloud-session
  commit). Committing the same keys to a repository's `.claude/settings.json` works too.
- **`/root/.claude/CLAUDE.md`** — the documented way to carry personal instructions. It
  always contains the template's **Cloud sessions** section, which keeps sessions off the
  default branch (*Landing session commits on the default branch*).

Author identity is not in the fragment — it goes in Environment variables (*Being the
author without breaking the signature*).

### Gathering

Run this in a **local** session, where the local `~/.claude` and git config can be read.
Collect without asking for anything that can be read:

- **Author identity.** `git config --global user.name` and `user.email`. Confirm with
  `AskUserQuestion` — the email must be one verified on the user's account **on the
  forge**, or the forge cannot credit the commits.
- **Attribution.** Three independent keys
  ([settings reference](https://code.claude.com/docs/en/settings-reference)) — emptying
  `commit` alone still leaves the session link:

  | Key | Effect |
  | --- | --- |
  | `attribution.commit: ""` | No `Co-Authored-By` trailer |
  | `attribution.pr: ""` | No attribution line in PR/MR descriptions |
  | `attribution.sessionUrl: false` | No `Claude-Session:` trailer and no session link in PR bodies — separate key |

  Derive the values from the local `~/.claude/settings.json`, **projected to the keys at
  the source** — that file can hold an `env` block with tokens; never print it whole:

  ```bash
  python3 -c 'import json,pathlib; d=json.loads((pathlib.Path.home()/".claude/settings.json").read_text()); print(json.dumps({"attribution": d.get("attribution", {})}, indent=2))'
  ```

  Machine-bound settings (`permissions.additionalDirectories`, hooks with local paths,
  `statusLine`, `env` credentials) are not carried.
- **Personal instructions.** The setup script reads nothing from the local machine — the
  agreed text is written into its heredoc. Read `~/.claude/CLAUDE.md`; if there is none,
  the heredoc keeps only the **Cloud sessions** section. Otherwise propose the portable
  subset: keep language, writing, git and review rules; drop sections about the local
  machine (Docker daemons, Windows paths, native services, local directories). Reword
  local rules that contradict the **Cloud sessions** section — a "commit to `main`
  directly" rule for the user's own repositories becomes "on the local machine", or
  sessions push straight to `main` and skip both landing routes. Show the proposal and
  let the user cut or add.

### Building the setup script

1. Start from `templates/setup-personal.sh`. Keep, change or delete the attribution block
   (deleting it keeps the default trailers), and replace the `CLAUDE.md` placeholder with
   the agreed text — or delete just the placeholder, keeping **Cloud sessions**.
2. Combine it with what the environment already runs — **one combined script per
   environment**, in this order, each later fragment's body appended without its shebang
   and its final `exit 0`, so only the last `exit 0` remains:
   - the forge fragment (the GitLab skill's `setup-forge.sh`), if the forge has one;
   - the personal fragment (personal environments only) — it **creates**
     `/root/.claude/CLAUDE.md`;
   - the project fragment (project environments only) — it **appends** to that file, so
     it goes last;
   - never paste over an **existing** environment's script: ask the user to paste the
     current script into the conversation (environment scripts carry no secrets by
     design), append the body, and drop any section it duplicates, such as an older
     attribution block.

   Include the fragment even without other personal customizations — its **Cloud
   sessions** section is what keeps sessions off the default branch. An
   organization-shared environment has no personal fragment; there the project
   fragment's own **Cloud sessions** block carries the rule.
   For a project fragment, replace `@FRAGMENT_SHA256@` in the assembled copy (never in
   the committed file) with the output of `sha256sum .claude/cloud-environment/setup-project.sh`.
   `scripts/assemble-setup-script.py` does all of this — order, banners, shebang,
   `exit 0`, the instructions and the hash — so run it rather than splicing by hand.
3. Run `bash -n` on the result (a parse-only syntax check) and write it where the user
   can open it: for a project environment `.claude/cloud-environment/setup.sh` in the
   project's clone, which the folder's `.gitignore` keeps out of version control because it
   holds the member's personal fragment; otherwise a scratch file. Give them the path — they paste it into the **Setup script** field;
   Claude cannot reach the dialog.

In **Environment variables**, add the two `GIT_AUTHOR_*` lines to whatever the environment
already holds. Changes apply only to sessions started afterwards.

### Verifying

In a **new** session started in the environment — picked in the selector first, since no
script can tell which environment it runs in — the forge skill's verify script runs
`scripts/verify-personal-setup.sh`. It checks: running in a cloud session, the attribution
keys in `/root/.claude/settings.json`, a user `CLAUDE.md`, the author and committer
identities (`--author-email` to match the author), commit signing, and which plugins
synced from the account. Report its output; do not paraphrase a failure as success.

Then confirm on one real commit, pushed to a scratch branch:

- `git log -1 --format='%an <%ae> | %cn <%ce> | %G?'` — the author is the user, the
  committer is Claude. Ignore `%G?`: git in the VM has no `gpg.ssh.allowedSignersFile`, so
  it prints `N` with an `allowedSignersFile needs to be configured` error even for a signed
  commit. How the forge sees the signature is in the forge skill.
- No `Co-Authored-By` or `Claude-Session:` trailer if attribution was disabled.
- Delete the scratch branch afterwards on the forge's website or locally — the GitHub proxy
  rejects branch deletions from a session.

Ask the user which skills they expect (for example `/maintainer-triage`) to confirm the
plugins.

### Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Author is still Claude | `GIT_AUTHOR_*` missing, or the session predates the change | Add the variables; start a new session |
| Signature no longer valid on GitHub | `GIT_COMMITTER_*` is set, or a tool used the author as committer | Remove it from a GitHub environment — only the author is set there |
| GitLab push rejected: `You cannot push commits for 'noreply@anthropic.com'` | The committer is the harness; a push rule wants a verified email | Set `GIT_COMMITTER_*` in the GitLab environment; start a new session |
| Trailers present although the settings file has the keys | User settings written into the VM are not honored | Commit `attribution` to the repository's `.claude/settings.json`; record the result in the repository `CLAUDE.md` |
| Skills present, a plugin's hooks or agents missing | Account plugins load only partly | `CLAUDE_CODE_PLUGIN_DIRS` fallback (*Plugins*) |
| Personal settings missing in one environment | They sit on another environment | Repeat the steps for this environment — environments do not inherit |

### Attaching a repository

**A private GitHub repository a session needs besides its own is attached, not cloned with a
token.** The session then has several repositories: each is cloned at the start, and the GitHub
proxy serves git and API requests for all of them, so no credential enters the environment.

| Started from | How to attach |
| --- | --- |
| claude.ai/code, Desktop **Code** tab | Select it in the **Repo** selector before sending the first message (that the selector takes several is unverified; the docs only say that sessions with several repositories exist) |
| A scheduled task | List each one among the task's repositories; every run clones them |
| A project thread | Added in the project's settings, or by the thread itself when its task needs one |
| `claude --cloud` | Not possible: one repository per session |

What it does not do, where a read-only token as an environment variable stays the route:

- **Nothing is attached while the setup script runs**, so a file the environment build needs
  cannot come from there.
- **It is not read-only.** The proxy lets the session push branches to every attached
  repository; protect the default branch where that matters.
- **It covers GitHub only.** A GitLab dependency goes on the token (*Dependency credentials*).
- A session with several repositories does not run their SessionStart hooks, so the prompt or
  `CLAUDE.md` has to name the first command.

### Settings from a `claude-config` repository

A user who keeps settings in a private `claude-config` repository
(`claude-plugin-knowledge`, *Where skills keep the user's data*) brings them into a cloud
session in two parts, because a setup script runs before any repository is cloned:

1. **Setup script:** set `INSTALL_CHEZMOI=true` in the personal fragment, which installs
   [chezmoi](https://chezmoi.io), the tool that merges the repository's settings into
   `~/.claude`. Keep the fragment's attribution block and `CLAUDE.md`: they are in place
   before Claude Code starts, which nothing applied later can promise.
2. **Session:** attach the repository (above) beside the ones to work on, and begin with
   `chezmoi init --apply --source <checkout>`. Skills find the checkout among the session's
   working directories and read `user-data/` and `plugin-settings/` from it.

Sessions read the repository and propose changes to it; they do not push to it. *Written
2026-12-28, not yet run in a cloud session:* whether a GitLab environment's session can attach
a GitHub repository, and which settings take effect when applied after the start, are open.

## Project environments

A *project environment* is this skill's term, not a type or setting in the environment
dialog: an ordinary environment, named after one project (`GitHub · <repo>`,
`GitLab · <project>`), whose setup script includes that project's committed fragment.

An environment set up for the forge alone works for any repository whose build needs
nothing beyond the VM's preinstalled toolchains and public registries. Many need more: a
private package registry, a database the build itself queries, a pinned toolchain. Those
needs are **the project's**, identical for every member, so they live in the project
rather than in each person's head. `templates/project/` holds a template for every committed
file, under the name it gets in the project — copy the folder, then fill it in from the
survey:

```text
.claude/cloud-environment/
  setup-project.sh     the project fragment, committed
  setup.sh             the assembled script to paste, one member's own; git-ignored by the .gitignore below
  .gitignore           /setup.sh
  start-services.sh    starts the services a session needs; processes are not snapshotted
  verify.sh            project-specific checks, run by scripts/verify-project-setup.sh
  README.md            the files, the shape(s), then the environment dialog row by row in its order, and how to verify
```

Values never go into these files; each member (or the Owner, for an organization-shared
environment) enters them in the dialog. The committed `setup-project.sh` is the source of truth,
and the environment's **Setup script** field holds an assembled copy of it — a setup script
cannot fetch it itself: it runs before anything is cloned, and a private repository would
need a credential at setup time.

### Surveying a project

Before writing the fragment, read the repository for what a session will need. Report each
finding with the file that shows it; a need without evidence is a question for the user.

| Look in | For | Becomes |
| --- | --- | --- |
| `.cargo/config.toml` `[registries]`, `registry =` in `Cargo.toml`; `.npmrc` scoped registries; `[[tool.uv.index]]`, `pip.conf`; Gradle/Maven `repositories` with credentials | Private package registries | Registry configuration in `setup-project.sh`, the token as a variable (`CARGO_REGISTRIES_<NAME>_TOKEN`, `NPM_TOKEN`, `UV_INDEX_<NAME>_PASSWORD`, …); the registry host among the network access page's allowed domains |
| A registry index or a git dependency in another private repository | Access beyond the project | Where the forge token can be limited per project (GitLab fine-grained tokens), the dependency's project added to it; otherwise a **separate read-only credential** (a deploy token, a read-only access token) rather than widening the push token — see below |
| CI `services:` (GitLab `.gitlab-ci.yml`, GitHub workflow `services:`), compose files | Services the tests need | Packages installed in `setup-project.sh`, started per session by `start-services.sh`. Prefer native packages; use Docker only if `docker info` succeeds in a session of the environment |
| Tests that start containers themselves (testcontainers, a Docker client in test code) | Suites that need a Docker daemon | Nothing to install: the cloud container has no Docker daemon (observed 2026-10, `/var/run/docker.sock` missing). Name the suites in the session's `CLAUDE.md` block in `setup-project.sh`, so a session reads their failure as expected and leaves them to CI, and report it as information in `verify.sh` |
| Formatter configs (`dprint.json`, `.prettierrc`, `rustfmt.toml` with nightly-only options) and the CI job that checks formatting | The formatter CI enforces, and the toolchain it runs | The formatter and its toolchain in `setup-project.sh` (dprint with nightly rustfmt, for example), any plugin host among the allowed domains, and a line in the session's `CLAUDE.md` block naming the command to format with |
| Compile-time database access — sqlx macros without committed `.sqlx/` offline data, jOOQ or similar code generation against a live schema | A database needed **to build**, not only to test | The database in `setup-project.sh` and `start-services.sh`, migrations applied by `start-services.sh` |
| `rust-toolchain.toml`, `.nvmrc`, `.python-version`, `.tool-versions`, `engines` | Toolchain pins | Installed in `setup-project.sh` when the preinstalled version does not match |
| A launcher the project documents for local development (`tools/`, `Makefile`, `justfile`) | How the project expects services to be started | Reused by `start-services.sh` where it runs on Linux without Docker Desktop |

### Dependency credentials

Keep the forge credential as narrow as the work. A token limited to a list of projects —
a GitLab fine-grained personal access token — takes a same-instance dependency as one more
project on that list: it can push there only if its owner can, and a member who can only
read the index gets a clone. A token that cannot be limited that way would reach a whole
group or every membership once widened, so the dependency gets its own read-only
credential instead — scoped to that repository or registry, one more variable, every
credential at its purpose. An organization-shared environment's project or group access token has no access
outside its project or group, so it needs the separate credential — unless the
environment pushes as a GitLab service account, which can be made a read-only member of
the dependency's project instead. Name each
credential in `README.md` with what it reaches, which role or scope it needs, and in which
shape it is required.

### Naming

`<Forge> · <project>`, unqualified — `GitLab · order-service`. The project already says
what the environment is for. Add a group only to tell apart two projects of the same name.

### Drift

`templates/project/setup-project.sh` records the SHA-256 of the committed file into the VM
(`/var/lib/claude-cloud-environment/<project>.sha256`); the forge skill replaces the
fragment's `@FRAGMENT_SHA256@` with `sha256sum .claude/cloud-environment/setup-project.sh` when it
assembles the script. `scripts/verify-project-setup.sh --repo <clone>` compares the two,
checks that every name in `CLOUD_ENV_REQUIRED_VARS` is set (lengths only), and runs the
project's `verify.sh`. Drift is fixed by re-assembling and re-pasting, never by editing
the environment's copy: the next person to assemble would undo it.

## Handing work back from a session

A session sometimes finds work it cannot do from where it runs: a change in a repository
the environment cannot push to (a GitLab environment and a skill repository on GitHub), a
step that needs the local machine. It writes that work into a **handoff file** and
publishes it where the user, or `maintainer-closeout`, will find it — never only in the
conversation, which nobody reads later.

The file is Markdown named `handoff-<topic>.md` and states the target (repository, branch,
path), what to change and why, the proposed text or diff, and how to verify it. Where it is
published is per forge (forge skills, *Handing work back*); in both cases a note on the
merge or pull request links it, and whoever applies it records that it was applied.

## Git identity and commit signing

*Observed* in cloud sessions (2026-09; the docs say only that "git credentials and signing
keys stay outside the sandbox"):

- `~/.claude/session-start-git-identity.sh`, a harness hook, re-asserts **global**
  `user.name Claude` and `user.email noreply@anthropic.com` on every session start. A setup
  script cannot win against it — the hook runs later.
- Commits are **SSH-signed by a key held outside the VM** (`gpg.ssh.program` points at an
  out-of-sandbox binary; the in-VM public key file is empty). That key belongs to the
  `noreply@anthropic.com` identity.

So **no personal signing key is needed, and none should be added**: a private key in the
environment would sit in a field every user of the environment, and Claude in every
session, can read, and network secrets cannot sign anything locally.

### Being the author without breaking the signature

Git environment variables take precedence over git config, which the hook writes. Set
**only the author** in Environment variables:

```text
GIT_AUTHOR_NAME=Your Name
GIT_AUTHOR_EMAIL=you@example.com
```

They stay variables although they are not secret, as the one exception to keeping
Environment variables for credentials: the dialog is where a person checks whose name a
session commits under, and the same two lines serve every environment. git's
`author.name`/`author.email` keys, written by the personal fragment, would work as well
by git's precedence, but whether the harness hook leaves them alone is unverified.

The commit is then *authored* by you — credited to you in history and contribution graphs —
and *committed* by `Claude <noreply@anthropic.com>`, which is the identity the signing key
belongs to. Forges verify a signature against the **committer**, so it keeps verifying —
*observed* on GitHub (2026-10), with one caveat in the GitHub skill (*vigilant mode*).

Whether the committer is set too is the **forge's** call, made in the environment's
variables and never inside a session:

- **GitHub** — do **not** set `GIT_COMMITTER_*`: a committer that no longer matches the key
  turns a valid signature into an unverifiable one.
- **GitLab** — set `GIT_COMMITTER_NAME` and `GIT_COMMITTER_EMAIL` to the author's values.
  GitLab knows Anthropic's key only as another account's, so the signature is **Unverified**
  (*Different user's signature*) either way, and
  the common *Reject unverified users* push rule accepts only a committer email verified
  on the pusher's account (GitLab skill, *Identity and Signing on GitLab*).

An environment used for both forges follows GitHub's rule and cannot push to a GitLab
project with that push rule; keep the forges in separate environments. `git var GIT_AUTHOR_IDENT` and
`git var GIT_COMMITTER_IDENT` show the effective identities in a session.

### Landing session commits on the default branch

A commit made in a cloud session **never looks like a local one**: the committer is
`Claude`, and no setting inside the session changes that without losing the signature. A
forge verifies the **committer**, against keys registered **on the forge** — and the
harness key is Anthropic's. Making the user the committer (`GIT_COMMITTER_*`) leaves a
signature that matches nobody; turning signing off leaves none. Either way the commit is
not verified as the user's.

A commit that shows only the user, verified, is made **outside the session**, when the
work lands on the default (or any protected) branch. Two routes, on either forge:

| Route | When | How | Result |
| --- | --- | --- | --- |
| **Forge-side squash** | The session opens a pull/merge request | Squash-merge it in the forge's web UI | One commit created and signed by the forge — GitHub: verified, user shown; GitLab: see the forge skill |
| **Local re-sign** | The user lands the branch from a local checkout, typically in a repository they solely own | *Local re-sign, step by step* below | Every commit authored and committed by the user, signed with the user's local key — verified on both forges |

Neither forge can re-sign commits it **rebases**: GitHub's *Rebase and merge* and GitLab's
UI rebase both leave the rewritten commits unsigned. A plain merge commit carries the
session commits into history unchanged.

Both routes need a session that pushes a **branch**, never the default branch. The
**Cloud sessions** section of the fragment's `CLAUDE.md` says so in every environment;
branch protection on the forge enforces it, but would block the user's own push in the
local route too. Where protection is available differs: GitLab protects branches on every
tier, and checks the role of the token the session pushes with; GitHub enforces rulesets on
private repositories only on paid organization plans. Forge-side squash and its branch
protection are in the forge skills.

#### Local re-sign, step by step

Once the session has finished its work and pushed its branch, in a local checkout:

```bash
git fetch origin
git switch -c <branch> origin/<branch>
git rebase --exec 'git commit --amend --no-edit -S' origin/<default>
git switch <default> && git merge --ff-only <branch> && git push origin <default>
git push origin --delete <branch>
```

Each amend keeps the user as author, makes the local identity the committer and signs with
the local key. `--no-edit` keeps the messages; review them before the push, the last point
they can change. Landing is a merge and a push, so it needs the user's explicit go-ahead
like any other.

**The route that does not exist** is a personal signing key in the environment.
Environment variables are readable by Claude in every session, and whoever holds the key
can make commits the forge verifies in the user's name — the one thing commit signing is
there to prevent. Accept the badge a session commit gets and fix it at landing time
instead.

## Common gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| Setup-script change has no effect | Cached environment; idle-restored VMs skip the script | Start a new session; any script edit forces a rebuild |
| Setup script runs every session | Over ~5 minutes, not cached | Shorten it; move slow work to a background SessionStart hook |
| Every session fails to start | Setup script exited non-zero | `\|\| true` on non-critical steps, `exit 0` at the end |
| No **Network secrets** section | Team or Enterprise plan | Use an environment variable |
| New variable not picked up | Read only when Claude Code starts in the VM | New session |
| A secret shows **Not sent** | Overlapping hosts or a blocked host | Read the note under it; one secret per host |
| `/config` in the browser changes nothing | It opens claude.ai settings there | Set a variable on the environment or commit to repo settings |
| A local skill or plugin is missing | Local `~/.claude` does not reach the cloud | Enable it on the claude.ai account |
| A synced plugin is "not loaded" locally | The same plugin is installed from a local marketplace | Expected — the local copy wins |
| The project's scheduled secret scan reports `Password in URL` in `.claude/cloud-environment/`, days after those files merged | The fragment spells out the session's local database URL. It guards nothing, but the scanner reads commit history, so a marker added later or a rewrite of the line does not clear the finding | Avoid the literal where you can. Otherwise put `gitleaks:allow` on the line in the commit that introduces it. Once it is published, use the project's scanner filter, scoped to the rule and the directory (observed 2026-11-01 on one project) |
