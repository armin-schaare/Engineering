---
name: gitlab-cloud-environment
description: >-
  Sets up a Claude Code cloud environment that makes GitLab work in Claude Code on the
  web — creates the access token, installs glab, and wires git push credentials, so any
  GitLab project can be cloned, changed and pushed without per-repository
  configuration. The GitLab connector is available as well and needs none of this
  setup, but it only covers issue, MR and pipeline work through MCP — it cannot clone
  or push. Sets up either a personal environment or, for a Team or Enterprise Owner, an
  organization-shared one, and optionally a project environment from a setup fragment
  committed to the project (registries, services, toolchains) that it surveys and writes
  itself. Also verifies an existing environment, detects drift from the committed
  fragment, and diagnoses why GitLab access is failing in a cloud session. Use when GitLab
  work in Claude Code on the web needs setting up, when a project needs more than glab in
  a cloud session, when glab or GITLAB_TOKEN is missing there, or when git push to GitLab
  fails there.
allowed-tools: ["Bash", "Read", "Write", "Edit", "Grep", "Glob", "AskUserQuestion"]
metadata:
  requires: >-
    cloud-environment-knowledge
    maintainer-knowledge
    git-essentials:gitlab-knowledge
---

# GitLab Cloud Environment

## Context

Claude Code on the web clones and pushes through a GitHub harness only — "repository
cloning and pull request creation require GitHub"
([docs](https://code.claude.com/docs/en/claude-code-on-the-web)). A GitLab project gets no
clone-on-start and no push credentials, and the container has no `glab`.

Two things close the gap, and they do different jobs:

- **The GitLab connector** — the GitLab plugin of the Anthropic Directory, connected once
  in Claude Desktop (`git-essentials` plugin, `CONNECTORS.md`). It covers issue, MR and
  pipeline work through MCP, and its traffic goes through Anthropic's servers, so it needs
  no network allowlist entry.
- **A cloud environment** — this skill. It adds what a connector cannot: `git clone` and
  `git push` against GitLab, and `glab` for the operations that belong on the CLI
  (description edits, deletions, headless runs — `gitlab-knowledge` skill, `git-essentials`
  plugin).

The gap is closed at the **cloud environment** layer, not per repository. A repository's
`.claude/settings.json` hook only fires for that one repository — useless for the GitLab
project you clone next week. An environment carries its configuration into every session
started in it, whatever the repository, so it is configured once and then simply selected.

Everything common to cloud environments — where sessions start and environments are
edited, network secrets vs. environment variables, setup-script caching, what of the local
setup carries over, git identity and signing — is in the `cloud-environment-knowledge`
skill. Read it first:

```text
read: skills/cloud-environment-knowledge/SKILL.md
```

| Layer | Carries | Runs |
| --- | --- | --- |
| **Setup script** (environment) | `glab`, git credential helper, personal customizations | As root, before Claude Code launches, once per environment build |
| **Environment variables** (environment) | `GITLAB_TOKEN`, optionally `GITLAB_HOST`, `GIT_AUTHOR_*` and dependency credentials | Read into every session when Claude Code starts in the VM |
| ~~Network secrets~~ (environment) | — see *Why the token is not a network secret* | — |
| ~~SessionStart hook~~ (repository) | — | After Claude Code launches, one repository only |

The token must **not** go in the setup script: its writes are baked into a long-lived
snapshot. It goes in Environment variables, and the credential helper reads it at push time.

### Why the token is not a network secret

Network secrets (Pro and Max plans) keep a key out of the VM entirely and are the right
home for an API key. They do not fit the GitLab token yet:

- **git needs Basic credentials.** A secret injected as an API header authenticates
  GitLab's REST API, not git — Anthropic documents a 401 on clone and push for exactly that
  setup ([Connect GitLab](https://claude.com/docs/claude-tag/admins/connections/gitlab)).
  Clone and push are the reason this skill exists.
- **One secret per host.** Two secrets on `gitlab.com`, one for the API and one for git,
  are not both sent.
- **A header secret could break the credential helper.** A secret on `gitlab.com` is added
  to git's requests too; if the agent proxy replaces git's own `Authorization` header,
  push fails. Do not combine a network secret on the GitLab host with `GITLAB_TOKEN` until
  that is verified.

For API-only work the GitLab connector already keeps the token out of the session. Whether
a single **Basic**-type secret (`oauth2` and the token) serves both git and `glab` is an
open verification in the repository `CLAUDE.md`; if it does, it replaces `GITLAB_TOKEN`.

## Prerequisites

- [ ] Claude Code cloud sessions (Pro, Max, Team, or Enterprise with a Claude Code seat)
- [ ] A GitLab account on GitLab 19.2 or later (fine-grained personal access tokens), or,
      for an organization-shared environment, the Maintainer role to create a project or
      group access token
- [ ] For self-managed GitLab: the instance hostname, reachable from the internet

## Instructions

### Phase 0 — Gather Config

Ask the user with `AskUserQuestion`, the first two questions before anything else, and say
back what the answers change:

- **Which shape?** Personal (recommended) or organization-shared — knowledge skill,
  *Environment shape*. Explain the differences from its table in a few lines: who sets it
  up, that an organization-shared environment pushes as one token's bot user and carries no
  personal customizations, and that only an Owner can create or change it. An
  organization-shared run skips everything personal below and in Phase 2 (the personal
  fragment, the user's own `GIT_AUTHOR_*` and `GIT_COMMITTER_*`) and needs a token that
  belongs to nobody in particular (*Which token?*).
- **For which scope?** GitLab in general, or one project. A project environment adds the
  project fragment: run *Surveying a project* (knowledge skill) in the project's local
  clone and show the findings before writing anything. If the project already commits
  `.claude/cloud-environment/setup-project.sh`, use it as it is — the survey then only checks it
  for gaps — and propose edits to the committed file, not to the environment's copy.
- **Which GitLab?** `gitlab.com` (default) or a self-managed host. Self-managed changes two
  things later: `GITLAB_HOST` and the network access level.
- **Which token?** Follows from the shape. A personal environment takes a **fine-grained
  personal access token** limited to the projects in play (Phase 1): any member can create
  one for themselves, it acts as them, and it reaches nothing else. A legacy personal access
  token cannot be limited to projects, and a project or group access token needs the
  Maintainer role to create and acts as a bot user, so neither fits a personal environment.
  An organization-shared environment needs one identity that belongs to nobody in
  particular: a **project or group access token**, a **service account**, or a user
  account kept for automation (Phase 1 compares them). Each passes the push rules once the
  environment commits as that account (*Identity and Signing on GitLab*).
- **Personal customizations** (personal shape only) — *Gathering* in the knowledge skill
  (*Personal customizations*): author identity (an email verified on the user's **GitLab**
  account), attribution, personal instructions. If the user already has them on
  **Default**, they are repeated here: a session runs in one environment only.
- **Dependency credentials** (project scope) — one read-only credential per private
  dependency the survey found outside the project (knowledge skill, *Dependency
  credentials*). On GitLab, a dependency hosted on the same instance is usually covered by
  adding its project to the fine-grained token (Phase 1), and then needs no variable of its
  own. A separate credential is needed only where the user cannot read the dependency
  themselves, or in an organization-shared environment: a **deploy token** with
  `read_repository` on a registry index, or `read_package_registry` on a package registry,
  is the narrowest. Name each variable, never ask for its value.

Do not ask for the token itself — it is pasted into the browser, never into this
conversation.

### Phase 1 — Create the Token

#### Personal environment: a fine-grained personal access token

[Fine-grained personal access tokens](https://docs.gitlab.com/auth/tokens/fine_grained_access_tokens/)
(generally available since GitLab 19.2, every tier) are limited twice: to the groups and
projects selected, and to the permissions granted on them. A request passes only if both
the token and its owner may make it, so the token never exceeds the user's own role.

GitLab → avatar → **Edit profile** → **Access** → **Personal access tokens** →
**Generate token** → **Fine-grained token**, then:

1. **Name** and **Description** — propose both, filled in, so the token list later says
   what each token is for and where it lives. The name says where it is used and what it
   reaches; the description lists what it allows, on which paths, and which environment
   holds it:
   - Name: `Claude cloud env · <environment name without "GitLab · ">`, e.g.
     `Claude cloud env · order-service`.
   - Description, at most 255 characters (GitLab cuts the rest): `Claude Code cloud env
     "<environment name>": push, MRs, notes, pipelines on <project path>; clone of
     <dependency path>; handoff snippets.`
2. **Expiration date** — pick a date explicitly in the date picker, one the user is
   willing to renew. Neither keep the prefilled default nor clear the field: either way the
   token comes out valid for one day only (observed on gitlab.com, 2026-10-27), and the
   environment breaks the next morning. Check the expiry in the token list after
   generating it. A token that came out with one day is repaired by **Rotate** in that
   list, which asks for a new expiration date and keeps name, projects and permissions;
   rotation issues a new value, so paste it into `GITLAB_TOKEN` again. The environment needs the new value pasted in when the token expires,
   and an expired token fails every check in Phase 3.
3. **Group and project access** → **Only specific groups or projects I have access to** →
   **Add group or project**: the project, plus every same-instance dependency the survey
   found (a private registry index, a submodule). Adding a group includes its subgroups
   and projects, so prefer projects. For GitLab in general rather than one project, add the
   group the work happens in.
4. **Add resource permissions** — resources sit in categories in the left panel (or find
   them with the search box); tick each, then pick its permissions in the right panel:

| Tab | Category › resource | Permissions | Used by |
| --- | --- | --- | --- |
| Group and project | Repository › Code | Download, Push | `git clone`, `git fetch`, `git push` |
| Group and project | Repository › Merge Request | Create, Read, Update | `glab mr create`, `view`, `update` |
| Group and project | Project Planning › Work Item | Create, Read, Update | Notes on merge requests and issues, and editing them in place; the docs file MR notes here, not under Merge Request or the Note category |
| Group and project | CI/CD › Pipeline | Read | `glab ci status`, pipeline lists |
| Group and project | CI/CD › Job | Read, Run | Job logs (`glab ci trace`); Run retries a job (`glab ci retry`), e.g. one lost to a runner eviction |
| Group and project | CI/CD › Job Artifact | Read | Job artifacts, such as a test or security-scanning report (`glab job artifact`) |
| Group and project | Projects › Project | Read | `GET /projects/:id`, which `glab` calls to resolve the project for most commands, and the verify script |
| Group and project | Project Features › Snippet | Create, Read, Update | The handoff, a **project** snippet (*Handing Work Back*); a Snippet permission on the User tab covers personal snippets only |
| User | System Access › User | Read | `glab api user`, `glab auth status`, the verify script |
| Global | User | Read | `glab mr create --assignee`, which looks the user up through `GET /users`; GitLab's denial calls it an *instance* permission, and the User tab's User: Read does not cover it (observed 2026-10) |

Not needed: Repository › Code › Read, which covers only semantic code search and the
commit feeds, not git — Download is what clones. The Note category holds saved replies
and vulnerability notes, not comments.

The permissions apply to every selected group and project alike, so a read-only
dependency also receives Push; the user's own role on it still decides, and on a
dependency they can only read, that is a clone. When the session needs more (labels,
issues, branches through the API), a denied call names the missing resource and
permission, for example `[Project: Read]`, and its scope: *project* permissions sit on the
Group and project tab, *instance* permissions on the Global tab. A fine-grained token's
name and permissions cannot be edited after creation: **Duplicate** it in the token list.
The form starts with the description and permissions copied and the name with ` (copy)`
appended; delete that suffix before creating the token, since the name cannot be changed
afterwards either. Add the permission, set an explicit expiration date, paste the new value
into `GITLAB_TOKEN`, then **Revoke** the old token.

#### Organization-shared environment: an account that belongs to nobody

GitLab offers three kinds of account a shared environment can push as:

| Account | Created by | Reaches | Signed commits show **Verified** | Seat |
| --- | --- | --- | --- | --- |
| **Project or group access token** (its bot user) | A Maintainer: project or group → **Settings → Access tokens**, role **Developer**, scopes `api` and `write_repository` | That one project or group | No: it cannot sign in to register a key | None |
| **Service account** (project or group level) | An Owner: **Settings → Service accounts → Add service account**, then a **Developer** membership in each project or group the work spans, and its token under **⋮ → Manage access tokens** with the same two scopes | Exactly its memberships, which an Owner can widen or narrow without re-cutting the token | Only for commits signed with its own key, as for a user account: it cannot sign in, but its own `api` token registers the public key with `POST /user/gpg_keys` (`renovate-runner-setup` → *The GPG key goes on through the API*; verified 2026-11-07). A session's harness-signed commits stay **Unverified** either way | None |
| **User account** kept for automation (such as a CI agent account) | Registered like a person, with a mailbox the team controls; its fine-grained token as in the personal case | Its memberships | Only for commits signed with its own key, registered on GitLab | A paid seat, unless on the Free plan |

Recommend the access token when everything the environment touches lies in one project or
group, and a service account as soon as it spans several — counting the project's private
dependencies the survey found, such as a registry index in an unrelated group. A service
account takes a role per membership (**Developer** on the project, **Reporter** on a
dependency it only reads), so one token replaces the separate dependency credential an
access token would need (knowledge skill, *Dependency credentials*). A user account buys nothing in a cloud session: the harness
signs with Anthropic's key, and the account's own key never goes into an environment
everyone who picks it can read, so its session commits are **Unverified** like any other.
**Verified** commits come from landing the work, not from the session (knowledge skill,
*Landing session commits on the default branch*).

Same name and description pattern as above either way. The environment's commits carry the
account's identity (Phase 2); read it once with the new token, before pasting it into the
environment:

```bash
GITLAB_TOKEN=<token> glab api user | jq -r '.name, .commit_email // .email'
```

It answers the account's name and a GitLab `noreply` address — for a bot user
`group_<id>_bot_<hash>@noreply.gitlab.com`, for a service account
`service_account_group_<id>_<hash>@noreply.gitlab.com` unless an email was set on it.

Note the path of the project or group the token reaches; it names the environment in
Phase 2.

### Phase 2 — Create the Environment

Always a **new, dedicated** environment — never add the GitLab setup to **Default** or to
an environment built with `github-cloud-environment`. The token sits in Environment
variables, readable in every session of the environment it is on, so it belongs only where
GitLab work is chosen (knowledge skill, *The Default environment*).

Add the environment — in the Claude Desktop app's **Code** tab or at claude.ai/code, which
manage the same environments (knowledge skill, *Creating and editing an environment*) — and
fill in the dialog:

**Name** — what the token reaches, not just the forge: the environment works only where
its token does, so a bare `GitLab` promises more than it delivers. A project environment is
named after the project, unqualified (knowledge skill, *Naming*): `GitLab ·
order-service`. Otherwise use the full path of the group or subgroup the token was
created for — `GitLab · acme/platform` — and add the host for self-managed
(`GitLab · git.example.com · acme`). Rename the environment if the token is ever re-cut
for a different scope.

An organization-shared environment is created on the **Cloud environments** admin page
instead of the selector, with the same fields; the Owner does it, and members only select
it.

**Network access** — the restricted level (German UI: *Eingeschränkt*) with package managers
allowed, and `gitlab.com` among the allowed domains — or the self-managed instance's
hostname instead — plus every host the project's `README.md` lists. Leaving package
managers off cuts the setup script off from the registries it installs from. Listing
`gitlab.com` explicitly is cheap insurance: whether the restricted level reaches it without
an entry is unverified (knowledge skill, *The environment dialog*).

**Network secrets** — leave empty for the GitLab host (see *Why the token is not a network
secret*).

**Environment variables** — the last row of the dialog, `.env` format, one pair per line:

```text
GITLAB_TOKEN=<the token from Phase 1>
GITLAB_HOST=gitlab.example.com
GIT_AUTHOR_NAME=<your name>
GIT_AUTHOR_EMAIL=<an email verified on your GitLab account>
GIT_COMMITTER_NAME=<your name>
GIT_COMMITTER_EMAIL=<the same verified email>
```

Omit `GITLAB_HOST` for gitlab.com. Values take no quotes, spaces included. The
`GIT_COMMITTER_*` lines make the user the committer as well: GitLab's push rules check the
committer, and the harness's `Claude <noreply@anthropic.com>` fails them (*Identity and
Signing on GitLab*). An organization-shared environment sets all four lines to its token's
bot user — the name and `noreply` address from Phase 1 — never to one person's identity
for everyone. Add every credential the
project's `README.md` names as required for this shape, and every name in the project
fragment's `CLOUD_ENV_REQUIRED_VARS`. Warn the user, once: **anyone who uses this
environment can read these values**, and so can Claude in any session that runs there — in
an organization-shared environment, everyone in the organization who picks it. That is why
the token should be as narrowly scoped as the work allows.

**Setup script** — `templates/setup-forge.sh` from this skill's directory is the forge
fragment; combine it with the personal fragment (personal shape) and the project's
committed `.claude/cloud-environment/setup-project.sh` (project scope) as *Building the setup
script* in the knowledge skill describes — forge, personal, project, in that order. A
project fragment the survey produced is written into the project's clone first, as
`.claude/cloud-environment/`, copied from the knowledge skill's `templates/project/` and filled in, for the
user to review and commit through the project's usual merge request; it is assembled from
that file. For
self-managed GitLab, change the `GITLAB_HOST` default on the line marked in the script
before pasting: the setup script cannot rely on reading the environment variable, so the
host is written into the script itself. The script pins a `glab` release by version and SHA-256; to move to a newer
release, update both from the release's checksums file.

Then select **Create environment**.

### Phase 3 — Verify

The environment only takes effect in a session started **after** it was saved. Have the
user start a **new** session, selecting the new environment in the same selector, and leave
the **Repo** selector under the prompt field empty: it lists GitHub repositories only, and
a session starts without one. Then run:

```bash
bash <skill-dir>/scripts/verify-gitlab-environment.sh
```

Add `--project <group>/<project>` to also prove an end-to-end API read against a real
project. For a project environment, clone the project first and add `--repo <clone>`: the
script then runs `verify-project-setup.sh` from the knowledge skill — drift against the
committed fragment, the declared variables, and the project's own `verify.sh`. Skip the
personal checks in an organization-shared environment with `--no-personal`.

The script checks, in order: cloud session, `glab` installed, `GITLAB_TOKEN` set, the
token actually authenticating, and git credentials answering for the host. It then runs the
personal checks (knowledge skill, *Verifying*, which also covers the check on one real
commit). It exits non-zero if any check fails, and each failure prints what to fix.

What GitLab adds to the commit check: author and committer are both the user, and the
commit page shows **Unverified** for the harness signature, with *Different user's
signature* in its popover (*Identity and Signing on GitLab*) — expected. Plugins come from the claude.ai account, not the environment (knowledge
skill, *Plugins*).

The distinction that matters: *token is set* and *token works* are separate checks. An
expired or wrongly-scoped token passes the first and fails the second.

### Phase 4 — Work with a GitLab Project

Session startup clones GitHub repositories only — the **Repo** selector under the prompt
field offers no GitLab project, and is left empty — so clone GitLab projects by hand:

```bash
git clone https://<host>/<group>/<project>.git
cd <project>
```

From there `glab` works as it does locally, `git push` uses the credential helper, and the
GitLab connector serves issue and MR work where it is enabled on the session. Which of the
two to use for what is set out in the `gitlab-knowledge` skill (`git-essentials` plugin);
for the maintainer skills' verb-by-verb mapping, read:

```text
read: skills/maintainer-knowledge/references/trackers/gitlab.md
```

## Handing Work Back

Where a session publishes a handoff file (knowledge skill, *Handing work back from a
session*): a **private project snippet** in the project the session worked on, linked from
a note on its merge request. A snippet is versioned, survives the merge request, and is
visible only to project members:

```bash
glab snippet create -R <group>/<project> --title "Handoff: <topic>" \
  --filename handoff-<topic>.md --visibility private handoff-<topic>.md
```

The command prints the snippet's URL; post it as a note on the merge request (or on the
issue, when there is none) with one line saying what the handoff is for. Never `public`
or `internal`: a handoff names internal paths and plans. Whoever applies it —
`maintainer-closeout` reads it with `glab api "projects/:id/snippets/<id>/raw"` — deletes
the snippet afterwards (`glab api --method DELETE "projects/:id/snippets/<id>"`),
confirmed first like any deletion, and says so in the merge request note. If snippets are
disabled on the project, or the token lacks Snippet: Create (`insufficient_granular_scope`),
fall back to the note itself, with the file in a `<details>` block, and report the denial.

## Identity and Signing on GitLab

The harness identity and the outside-the-VM signing key are in the knowledge skill (*Git
identity and commit signing*). What differs on GitLab: the signing key belongs to
Anthropic and is registered on GitLab to an account that is not the committer's, so GitLab
shows every harness-signed commit as **Unverified**, with *Different user's signature* in
the badge's popover, whoever the committer is (observed 2026-10). That frees the committer: on GitHub it must
stay `Claude` for the signature to verify, on GitLab nothing is lost by changing it.

GitLab groups commonly preset these **push rules** (Premium/Ultimate; group → Settings →
Repository → *Pre-defined push rules*, inherited by new projects). A push from a session
passes them only with the committer set:

| Push rule | Checks | A session commit passes it with |
| --- | --- | --- |
| Reject unverified users | The **committer** email is one of the pusher's verified emails | `GIT_COMMITTER_EMAIL` = a verified email of the token's owner |
| Reject inconsistent user name | The **author** name matches the pusher's GitLab account name | `GIT_AUTHOR_NAME` = that account name, exactly |
| Check whether the commit author is a GitLab user | The **author** email belongs to a GitLab user | `GIT_AUTHOR_EMAIL` = a verified email |
| Reject unsigned commits | The commit carries a signature | The harness signature — signed is enough; GitLab accepts a signature it cannot verify and badges it **Unverified** (observed) |

Without `GIT_COMMITTER_*` the first rule rejects the push:
`You cannot push commits for 'noreply@anthropic.com'. You can only push commits if the
committer email is one of your own verified emails.` Set the committer in Environment
variables (Phase 2), never in the session — a session that hits this rule stops and
reports it. Keep signing on: turning it off fails the fourth rule, and the
`GIT_CONFIG_*` override that would do it has no place in a GitLab environment either.

Reading a project's push rules needs Push Rule: Read on a fine-grained token; the session
does not need it, and the rejection message names the rule that fired.

Two different things are called *verified* here, and they are independent. A **verified
email** belongs to the account: the push rules check the committer's and author's emails
against the pusher's account. A **Verified** badge belongs to the signature: it needs the
signing key registered on GitLab. A commit can pass the first and still be badged
**Unverified**, which is exactly what a session commit is.

**Organization-shared** environments push as the token's account — a bot user or a
service account — so the same rules apply, and it passes them the same way:
`GIT_AUTHOR_*` and `GIT_COMMITTER_*` set to the account's name and its `noreply` address,
which GitLab confirms for the account when it creates it. Renovate's group-token bot pushes
signed commits with an unknown key into projects with all four rules on (observed
2026-10, badged **Unverified**); a session's harness-signed commits land the same way. A
service account passes likewise: Renovate running as a group service account
pushed into projects with all four rules on (observed 2026-11-08, badged
**Verified** because its own key is registered on it; a session's commits would carry the
harness signature instead). A user account kept for automation does no better in a session (Phase 1,
*Organization-shared environment*).

Do not move a personal signing key into the environment. Verified commits come from how
the work lands on the default branch (knowledge skill, *Landing session commits on the
default branch*). On GitLab:

- **Local re-sign** — the reliable route: *Local re-sign, step by step* in the knowledge
  skill. With the local key registered on GitLab, every commit is **Verified** with the
  user as author and committer.
- **Squash on merge** — GitLab signs the commits it creates in merge requests only when
  web-based signing is on (GitLab.com: the group or project setting **Sign web-based
  commits**, generally available since 18.10; self-managed: an instance signing key, on
  by default since 17.0). A signed web commit names an instance address such as
  `GitLab <noreply@gitlab.com>` as committer. Whether the **squash commit** is among the
  signed ones is not documented and not yet verified (repository `CLAUDE.md`).
- **Not the UI rebase** — GitLab cannot re-sign the commits it rewrites, so they lose
  their signatures.

To keep sessions off the default branch by configuration rather than by the **Cloud
sessions** rule alone, use **protected branches** (Settings → Repository → Protected
branches; available on every tier, Free included). Protection checks the role of whoever
pushes, and in a session that is the identity behind `GITLAB_TOKEN`:

- protect the default branch (and other release branches) with **Allowed to push and
  merge** set to **Maintainers** or **No one**;
- a **project or group access token with the Developer role** (organization-shared) can
  push feature branches and open merge requests, but not push to the protected branch. A
  **personal** token, fine-grained or not, carries its owner's role, so a Maintainer's
  token pushes straight past the protection; in a personal environment of a Maintainer,
  the **Cloud sessions** rule is what keeps the session off the default branch;
- to land merge requests as squash commits, set **Settings → Merge requests → Squash
  commits when merging** to **Require**.

**Reject unsigned commits** does not deliver verified commits either: it accepts the
harness signature GitLab cannot verify, so it only guarantees a signature is present.

## Loop Exit Conditions

- ✅ `verify-gitlab-environment.sh` exits 0 in a session started in the environment
- ❌ A personal check fails (author, trailers, plugins) → knowledge skill,
  *Troubleshooting*
- ❌ `glab` missing after a new session → the setup script did not run; see the caching
  gotcha below
- ❌ Token authenticates but `git push` is rejected → the token lacks Code: Push on the
  project (fine-grained) or `write_repository` (project or group token), or a network
  secret on the GitLab host is overriding git's credentials — remove it
- ❌ `git push` answers `You cannot push commits for 'noreply@anthropic.com'` → the
  committer is still the harness; add `GIT_COMMITTER_NAME` and `GIT_COMMITTER_EMAIL` to the
  environment's variables and start a new session
- ❌ A `glab` or API call answers `Access denied: … requires … [<Resource>: <Permission>]` →
  add that permission to the fine-grained token; its value does not change
- ❌ GitLab host unreachable → it is missing from the network access page's allowed
  domains; add it
- ❌ Same check fails 3+ times after fixes → have the user re-read the environment dialog
  values aloud; a trailing space or a quoted token is the usual cause

## Known Gotchas

Common to every cloud environment (caching, five-minute limit, values read at VM start):
knowledge skill, *Common gotchas* and *Troubleshooting*. GitLab-specific:

| Symptom | Cause | Fix |
| --- | --- | --- |
| `git push` prompts for a password | `GITLAB_HOST` in the setup script does not match the remote's host | Align the host in the script, force a cache rebuild |
| `git push` gets 401 although the token works with `glab` | A network secret on the GitLab host replaces git's credentials | Delete the secret; keep `GITLAB_TOKEN` |
| Token visible to anyone in the environment | Environment variables are not secrets, by design | Limit the token to the projects in play (fine-grained, or a project or group token); never a legacy personal access token; rotate on expiry |
| `glab ci view` hangs | It is an interactive TUI | Use `glab ci status --output json` |

## Limits Worth Stating Up Front

Tell the user these once, at the end, so the environment is not mistaken for full parity:

- **No MR creation from the session harness.** `glab mr create` and the connector work; the
  web UI's PR button is GitHub-only.
- **No clone-on-start.** GitLab projects are cloned by hand (Phase 4).
- **No MR or pipeline event wakes.** GitHub PRs can wake a session on CI failure; GitLab
  cannot. Poll with `/loop` or a routine if that matters.
- **Commits are committed by Claude** and signed by a key GitLab does not know. See
  *Identity and Signing on GitLab* above.
