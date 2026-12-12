---
name: github-cloud-environment
description: >-
  Personalizes the Claude Code cloud environment used for GitHub work in Claude Code on
  the web — commits authored as the user while the harness signature keeps verifying,
  attribution trailers and personal CLAUDE.md carried over from the local
  ~/.claude setup through the setup script, and the user's plugins made available
  through the claude.ai account. Sets up either a personal environment or, for a Team or Enterprise Owner, an organization-shared one, and
  optionally a project environment from a setup fragment committed to the project
  (registries, services, toolchains) that it surveys and writes itself. Also verifies an
  existing environment, detects drift from the committed fragment, and explains what the
  GitHub proxy allows (no GraphQL, no tag pushes). Use when cloud-session commits show
  "Claude" as author, carry unwanted trailers, lack the user's skills or plugins, when a
  project needs more than the preinstalled toolchains there, or on first setup.
allowed-tools: ["Bash", "Read", "Write", "Edit", "Grep", "Glob", "AskUserQuestion"]
metadata:
  requires: >-
    cloud-environment-knowledge
    git-essentials:github-knowledge
---

# GitHub Cloud Environment

## Context

GitHub needs no plumbing in a cloud session: the harness clones the repository, and a
**GitHub proxy** holds the user's GitHub credential outside the VM and swaps it in on every
git and API request. What it does not bring is the user: commits are authored as
`Claude <noreply@anthropic.com>`, carry attribution trailers, and the session knows none of
the local `~/.claude` setup — settings, `CLAUDE.md`, skills, plugins.

This skill closes that gap. Everything common to cloud environments — where they are
edited, network secrets vs. environment variables, setup-script caching, what carries over,
identity and signing — is in the `cloud-environment-knowledge` skill; read it first:

```text
read: skills/cloud-environment-knowledge/SKILL.md
```

## Prerequisites

- [ ] Claude Code cloud sessions (Pro, Max, Team, or Enterprise with a Claude Code seat)
- [ ] GitHub connected — the Claude GitHub App from web onboarding, or `/web-setup` from a
      local terminal session (sends the local `gh` token to the claude.ai account); see
      *Choosing the GitHub connection* below before switching between them
- [ ] Ideally run Phase 0 in a **local** session, where the local `~/.claude` and git config
      can be read

### Choosing the GitHub connection

**If the Claude GitHub App is already connected, do not run `/web-setup`.** Check under
GitHub → **Settings → Applications → Installed GitHub Apps → Claude → Configure** that
**Repository access** covers the private repositories cloud sessions should work on ("All
repositories", or each one selected), and add any that are missing there. That is all.

Run `/web-setup` only when the App cannot cover a repository — typically one in an
organization where you may not install apps. The rest of this section explains which app
is meant and what changes if you switch.

Anthropic publishes two GitHub Apps, and both can show up under **Installed GitHub Apps**:

| GitHub App | What it is | Relevant here? |
| --- | --- | --- |
| **Claude** ([github.com/apps/claude](https://github.com/apps/claude)) | The **Claude GitHub App** — clone and push for cloud sessions, Auto-fix, projects, `@claude` in issues and PRs | **Yes** — "the App" in this skill always means this one |
| **Claude Github MCP Connector** | Backs the GitHub **connector** on claude.ai (MCP tools for issues and PRs) | No — it gives cloud sessions no clone or push access, and `/web-setup` does not touch it |

The account holds **one** GitHub credential for cloud sessions. `/web-setup` **replaces**
the Claude GitHub App's credential rather than adding to it, and says so before continuing
("Continuing replaces your authentication credential for cloud sessions").

| | Claude GitHub App | `/web-setup` (local `gh` token) |
| --- | --- | --- |
| Repositories reachable | Public ones, plus private ones the App is installed on | Whatever the `gh` token can reach — no App install needed |
| Workflow files | Covered by the App's permissions | Needs the token's **`workflow` scope** |
| Auto-fix, projects | Yes | Still need the Claude GitHub App installed on each repository |

If you do switch, check the local token's scopes first and add `workflow` if missing:

```bash
gh auth status            # lists "Token scopes"
gh auth refresh -s workflow
```

Without `workflow`, GitHub rejects every push that touches `.github/workflows/`, and pushes
to very large repositories can be rejected while GitHub checks them for workflow changes.
If `/web-setup` has already run without the scope, refresh it and run `/web-setup` again.
To go back to the Claude GitHub App, reconnect it at
[claude.ai/plugins](https://claude.ai/plugins) (**Connectors** filter).

## Instructions

The personal-customization steps are the same on every forge and live in the knowledge
skill (*Personal customizations*). This skill adds what is specific to GitHub: which
environment, the GitHub side of verification, and how commits land on the default branch.

### Phase 0 — Gather Config

Ask the first two questions with `AskUserQuestion` before anything else, and say back what
the answers change:

- **Which shape?** Personal (recommended) or organization-shared — knowledge skill,
  *Environment shape*. Explain the differences from its table in a few lines. On GitHub the
  credential stays each member's own in both shapes, so what an organization-shared
  environment gives up is the personal part: no `GIT_AUTHOR_*`, no personal fragment, and
  only an Owner can change it. An organization-shared run skips everything personal below
  and in Phase 2.
- **For which scope?** Personal settings for every repository, or one project. A project
  environment adds the project fragment: run *Surveying a project* (knowledge skill) in
  the project's local clone and show the findings before writing anything. If the project
  already commits `.claude/cloud-environment/setup-project.sh`, use it as it is — the survey then
  only checks it for gaps — and propose edits to the committed file, not to the
  environment's copy. A private dependency outside the project gets its own read-only
  credential (knowledge skill, *Dependency credentials*) — on GitHub a fine-grained token
  with read access to that one repository or package.
- **Personal customizations** (personal shape only) — *Gathering* in the knowledge skill:
  author identity (an email verified on the user's **GitHub** account), attribution,
  personal instructions.
- **Which environment.** One run of this skill sets up or reconfigures **one**
  environment. Claude cannot list or edit environments, so ask which one.
  `AskUserQuestion`, single choice:
  - **Default** — applies to every cloud session that does not pick another environment;
    recommended for purely personal settings, never for a project environment;
  - **An existing custom environment** — one not already used for GitLab or anything
    else; ask for its name. A GitLab environment is personalized by
    `gitlab-cloud-environment`;
  - **A new environment** — `GitHub (personal)`, or for a project its name, unqualified:
    `GitHub · <project>` (knowledge skill, *Naming*). An organization-shared one is
    created by the Owner on the **Cloud environments** admin page.

  To personalize another environment, run the skill again for it — environments do not
  inherit from each other.

### Phase 1 — Build the Setup Script

*Building the setup script* in the knowledge skill. GitHub needs no forge fragment — `gh`,
`git` and the proxy are already there — so the script is the personal fragment (personal
shape) followed by the project's committed `.claude/cloud-environment/setup-project.sh` (project
scope); on an existing environment both are appended to what runs there. A project
fragment the survey produced is written into the project's clone first, as
`.claude/cloud-environment/`, copied from the knowledge skill's `templates/project/` and filled in, for the
user to review and commit through the project's usual pull request; it is assembled from
that file. Because GitHub clones the repository at session start, a SessionStart hook in
the project's `.claude/settings.json` can run `start-services.sh` instead of the session
being told to.

### Phase 2 — Configure the Environment

Open the chosen environment's dialog — in the Claude Desktop app's **Code** tab or at
claude.ai/code, which manage the same environments (knowledge skill, *Creating and editing an
environment*) — and set:

- **Network access** — the default level is enough; GitHub goes through its own proxy
  whatever the level. A project environment adds the hosts the project's `README.md`
  lists, with package managers allowed.
- **Network secrets** — none for GitHub. The agent proxy never attaches a secret to GitHub;
  the GitHub proxy already does.
- **Environment variables** — the last row of the dialog:

  ```text
  GIT_AUTHOR_NAME=<name from Phase 0>
  GIT_AUTHOR_EMAIL=<email from Phase 0>
  ```

  Leave them out in an organization-shared environment, where one author would be
  credited with everyone's commits. Add every credential the project's `README.md` names,
  and every name in the project fragment's `CLOUD_ENV_REQUIRED_VARS`.

  Do not add `GH_TOKEN`: a real token is readable by every user of the environment and
  still hits the GraphQL block below; unset, it reads as the placeholder `proxy-injected`
  and the proxy fills in the real credential.
- **Setup script** — the Phase 1 script, replacing the old content.

Save.

### Phase 3 — Bring the Plugins

Once per claude.ai account, not per environment — knowledge skill, *Plugins*. Skip this
phase if the account already has the plugins.

### Phase 4 — Verify

In a **new** session started in the environment, with a repository chosen in the **Repo**
selector under the prompt field — in an environment set up for one project (named
`GitHub · <repo>`), that repository; otherwise any GitHub repository. The session clones it at startup and its proxy credentials
cover it; without a selection the session has no repository to work in:

```bash
bash <skill-dir>/scripts/verify-github-environment.sh --author-email <email>
```

It checks the GitHub side — proxy placeholder token, REST access to the session's
repository, the GitHub remote — and then runs the personal checks (knowledge skill,
*Verifying*, which also covers the check on one real commit); `--no-personal` skips them in
an organization-shared environment. For a project environment add `--repo <clone>`
(`--repo .` for the session's own repository): it then runs `verify-project-setup.sh` —
drift against the committed fragment, the declared variables, and the project's own
`verify.sh`, which it executes, so it never runs without the flag. What GitHub adds to the commit check:

- the signature as GitHub sees it:
  `gh api repos/{owner}/{repo}/commits/<sha> --jq .commit.verification` must show
  `"verified": true, "reason": "valid"`;
- on github.com: the user as author and Claude as committer, badge **Verified** — or
  **Partially verified** if the user has vigilant mode on (*Signed Commits*).

## Signed Commits

GitHub verifies the harness signature against the committer, so with only `GIT_AUTHOR_*`
set it stays valid (knowledge skill, *Being the author without breaking the signature*).
GitHub shows such a commit as "*user* authored and claude committed", and under **vigilant
mode** (GitHub → Settings → SSH and GPG keys) as **Partially verified**: the signature is
valid, but it proves the committer, not the author's consent. `GIT_COMMITTER_*` or
signing turned off both end in **Unverified** under vigilant mode.

A commit that shows only the user and **Verified** is made when the branch lands on the
default branch (knowledge skill, *Landing session commits on the default branch*). On
GitHub:

### Route 1 — pull request, squash-merged on github.com (preferred)

When the session opens a pull request against the default branch, **squash-merge it on
github.com**. GitHub creates the squash commit itself and signs it with its own web-flow
key, so it shows the user and **Verified** whatever the branch commits carried. Not the
other two merge methods:

- **Rebase and merge** adds the branch commits "without commit signature verification":
  GitHub rewrites them and cannot sign on the committer's behalf
  ([merge methods](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/about-merge-methods-on-github)).
- **Create a merge commit** brings the branch commits into the default branch unchanged,
  each still "claude committed".

To leave the session no other way onto the default branch, configure the repository:

1. **Settings → General → Pull Requests**: allow **squash merging** only.
2. **Settings → Rules → Rulesets → New branch ruleset**, target the default branch,
   enforcement **Active**: **Restrict deletions**, **Block force pushes**, and **Require a
   pull request before merging** with **Allowed merge methods** set to **Squash**.
   Optionally **Require signed commits** — harness-signed branch commits pass it, and the
   squash commit is signed by GitHub.
3. Keep the **bypass list empty** if the user also merges through pull requests. A bypass
   for the user's role can extend to pushes the Claude GitHub App makes on the user's
   behalf; whether it does is not yet verified (repository `CLAUDE.md`).

A direct `git push` to the default branch from a session is then rejected by GitHub, and
the session has to open a pull request — with the built-in GitHub tools or the connector,
since `gh pr create` hits the proxy's GraphQL block.

**Steps 2 and 3 need a paid plan for private repositories.** GitHub documents rulesets for
the Team and Enterprise plans. *Observed* (2026-10): on a private repository of a free
organization or of a personal account, a ruleset can be saved but shows "won't be
enforced" until the owner moves to GitHub Team; public repositories enforce it. Without
enforcement, step 1 still works on every plan — it limits the merge button to squash —
and the **Cloud sessions** section of the environment's `CLAUDE.md` is the only thing
keeping sessions off the default branch: a rule the session follows, not one GitHub
enforces.

### Route 2 — take the branch in locally and re-sign

For a repository the user merges into the default branch from a local checkout — typically
one they solely own and push to directly: *Local re-sign, step by step* in the knowledge
skill. Route 1's ruleset would block that local push too unless the user's role is on the
bypass list, so here the **Cloud sessions** section of the environment's `CLAUDE.md` is
what keeps sessions off the default branch.

## Handing Work Back

Where a session publishes a handoff file (knowledge skill, *Handing work back from a
session*): a **comment on the pull request** the session opened, through REST — `gh pr
comment` uses GraphQL, which the proxy blocks:

```bash
python3 -c 'import json,sys; print(json.dumps({"body": "<!-- claude-handoff -->\n" + open(sys.argv[1], encoding="utf-8").read()}))' \
  handoff-<topic>.md > handoff.json
gh api repos/{owner}/{repo}/issues/<pr>/comments --method POST --input handoff.json
```

The marker on the first line is how `maintainer-closeout` finds handoffs among the
comments. Without a pull request — a repository the user lands locally (*Route 2*) — post
the same body as a comment on the branch's head commit
(`repos/{owner}/{repo}/commits/<sha>/comments`). Whoever applies it edits the comment to
say so; the comment stays as the record.

Not a gist: a **secret gist is unlisted, not private** — anyone with the URL can read it,
and a handoff names internal paths and plans. GitHub has no private equivalent of a GitLab
snippet. The gist API is also not a repository endpoint, which the proxy may refuse
(*unverified*).

## What the GitHub Proxy Allows

| Operation | Works? | Use instead |
| --- | --- | --- |
| `git clone`, `fetch`, branch `push` | Yes | — |
| Tag pushes, branch deletions | **No** — the proxy rejects them | Create tags and delete branches on github.com or locally |
| `gh api repos/{owner}/{repo}/...` (REST) | Yes, for repositories attached to the session | — |
| `gh pr ...`, `gh issue ...` | **No** — they use GraphQL, which the proxy blocks with a 403 | Built-in GitHub tools, the GitHub connector, or `gh api` REST calls (`github-knowledge` skill, `git-essentials` plugin) |
| API calls for a repository not attached to the session | **No** — 403 `is not enabled for this session` | Attach the repository when starting the session |
| Projects v2 | **No** — GraphQL only | — |

## Loop Exit Conditions

- ✅ `verify-github-environment.sh` exits 0 and a real commit shows the user as author,
  `"verified": true` through the REST API (**Verified**, or **Partially verified** under
  vigilant mode, on github.com), with the expected trailers
- ❌ A personal check fails (author, trailers, plugins) → knowledge skill,
  *Troubleshooting*
- ❌ REST check fails with 403 `is not enabled for this session` → the repository is not
  attached to the session; start one on it

## Known Gotchas

Common to every cloud environment: knowledge skill, *Common gotchas* and
*Troubleshooting*. GitHub-specific:

| Symptom | Cause | Fix |
| --- | --- | --- |
| `gh pr create` fails with a GraphQL 403 | The proxy blocks GraphQL | Use the built-in tools, the connector, or `gh api` |
| `git push --tags` rejected | The proxy accepts branch pushes only | Tag on github.com or locally |
| Push rejected for a change under `.github/workflows/` | Connected through `/web-setup` with a `gh` token lacking the `workflow` scope | `gh auth refresh -s workflow`, then `/web-setup` again |
| A private repository no longer appears after `/web-setup` | `/web-setup` replaced the Claude GitHub App credential; access now follows the token | Widen the token, or reconnect the Claude GitHub App at claude.ai/plugins (**Connectors** filter) |
| Commits credited to nobody on GitHub | `GIT_AUTHOR_EMAIL` not verified on the GitHub account | Use a verified address, or the account's `noreply` address |
