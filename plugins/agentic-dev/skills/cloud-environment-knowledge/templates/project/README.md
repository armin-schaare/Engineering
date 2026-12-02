<!-- markdownlint-disable MD033 -->

# Cloud environment for <project>

<!--
Template: cloud-environment-knowledge/templates/project/README.md. Replace every
<placeholder>, delete what does not apply (each "<forge: ...>" note says which
forge a line is for), and remove this comment and the markdownlint line at the top,
which is there only because the unfilled placeholders look like HTML. Keep the sections in this order:
"Environment dialog" follows the dialog row by row, top to bottom.
-->

What a [Claude Code cloud session](https://code.claude.com/docs/en/claude-code-on-the-web) needs to build, test and push <project>, kept here so that every team member sets up the same environment instead of rediscovering it. The `<forge>-cloud-environment` skill (`agentic-dev` plugin) sets the environment up from these files and verifies it; this README is what it and a person need to know.

| File | What it is |
| --- | --- |
| `setup-project.sh` | The project fragment of the environment's setup script: <what it provisions>. Not pasted as it is |
| `setup.sh` | Git-ignored. The assembled script one member pastes into their environment's **Setup script** field; it holds their personal fragment, so it is never committed |
| `start-services.sh` | Starts <services> and <brings their state up to date>. Run once per session from the repository root, after cloning, and again after <pulling changes that need it> |
| `verify.sh` | The project's own checks, run by the skill's verify script |

## Shape

- **Personal** (recommended): each member creates their own environment, with their own <forge: GitLab — fine-grained personal access token in `GITLAB_TOKEN`, and> `GIT_AUTHOR_*`, so commits are authored <forge: GitLab — and pushed> as them.
- **Organization-shared**: an Owner of the claude.ai Team or Enterprise organization creates it once on the **Cloud environments** admin page. <forge: GitLab — It pushes as <a project access token's bot user (Developer), plus a read-only credential for each private dependency outside the project | a service account that is a Developer of <project> and a Reporter of each private dependency, so one token covers them all> — the `gitlab-cloud-environment` skill (Phase 1) compares the two. Author and committer are that account's name and `noreply` address, since GitLab push rules check them, and> there is no per-person author or personal setup.

## Environment dialog

The sections below follow the dialog from top to bottom. It is opened from the environment selector in the Claude Desktop app's **Code** tab or at claude.ai/code, which manage the same environments.

### Name

`<Forge> · <project>`.

### Network access

<The level> (German UI: _<label>_), with package managers allowed (_Paketmanager zulassen_: <the registries it covers for this project>) and these allowed domains, one per line:

```text
<host>
```

<One clause per host saying what reaches it.> <forge: GitLab — list `gitlab.com` (or the self-managed host).>

### Network secrets

<None, or each secret with its hosts.> <forge: GitLab — never one on the GitLab host: it would replace the credentials git pushes with (`gitlab-cloud-environment` skill, _Why the token is not a network secret_).>

### Setup script

The contents of `setup.sh` in this folder, which the `<forge>-cloud-environment` skill assembles for you with `cloud-environment-knowledge/scripts/assemble-setup-script.py`; never edit it, nor the environment's copy. It consists of <forge: GitLab — the GitLab fragment (`gitlab-cloud-environment/templates/setup-forge.sh`), then> your personal fragment (personal environments only), then `setup-project.sh` with its hash placeholder filled in with the SHA-256 of that file as committed. `setup-project.sh` is changed through the same skill, which re-assembles `setup.sh` in the same run; paste the new `setup.sh` into the environment. Once that change is on `<base branch>`, every other member's environment runs an older fragment until they let the skill re-assemble theirs; the verify script reports that drift in their next session.

### Environment variables

Credentials and the commit author details; their values must be passed in as environment variables, never committed. Everything else, such as <each non-secret value, and the config file it goes into>, is set by the setup script.

| Variable | Required | Value and reach |
| --- | --- | --- |
| <forge: GitLab — `GITLAB_TOKEN`> | Always | Personal: a fine-grained personal access token on this project <and each same-instance dependency>, permissions as in the `gitlab-cloud-environment` skill (Phase 1). Organization-shared: <a project access token, Developer, or the service account's token>, `api` + `write_repository` |
| `<DEPENDENCY_TOKEN>` | Only when <condition — on GitLab: when the token's account cannot read the dependency (you, or a project access token)> | <What it must reach, and the narrowest credential that does> |
| `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`<forge: GitLab — , `GIT_COMMITTER_NAME`, `GIT_COMMITTER_EMAIL`> | <forge: GitHub — Only in personal environments><forge: GitLab — Always> | The member's name and an email verified on their <Forge> account<forge: GitLab — , the same in both pairs, since GitLab push rules check the committer's email; organization-shared: the token's account's name and `noreply` address> |

Ready to paste into the dialog's field, which takes `.env` lines; replace the `<…>` values. A personal environment:

```dotenv
<forge: GitLab — GITLAB_TOKEN=<fine-grained personal access token on <project> <and its dependencies>>>
GIT_AUTHOR_NAME=<your name>
GIT_AUTHOR_EMAIL=<an email verified on your <Forge> account>
<forge: GitLab — GIT_COMMITTER_NAME=<your name>>
<forge: GitLab — GIT_COMMITTER_EMAIL=<the same verified email>>
```

An organization-shared environment:

```dotenv
<forge: GitLab — GITLAB_TOKEN=<project access token or service account token: api + write_repository>>
<DEPENDENCY_TOKEN>=<read-only credential on <dependency> — only with a project access token>
<forge: GitLab — GIT_AUTHOR_NAME=<the account's name>>
<forge: GitLab — GIT_AUTHOR_EMAIL=<its …@noreply.gitlab.com address>>
<forge: GitLab — GIT_COMMITTER_NAME=<the same name>>
<forge: GitLab — GIT_COMMITTER_EMAIL=<the same address>>
```

<forge: GitLab — `glab api user | jq -r '.name, .commit_email // .email'`, run with the new token as `GITLAB_TOKEN`, prints the account's name and address.>

## Verifying

In a new session started in the environment, after cloning and running `start-services.sh`:

```bash
bash <<forge>-cloud-environment skill>/scripts/verify-<forge>-environment.sh --repo . <forge: GitLab — --project <group>/<project>>
```

Add `--no-personal` in an organization-shared environment.
