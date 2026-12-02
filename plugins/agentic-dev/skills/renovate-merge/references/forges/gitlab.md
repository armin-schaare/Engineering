# GitLab

`glab` mechanics for each step of [`../../SKILL.md`](../../SKILL.md). The verbs are listed in
[`index.md`](index.md).

## Setup

This forge is driven through `glab` alone. Check it before anything else:

```bash
glab version
glab auth status
```

If `glab` is missing or not logged in, follow `gitlab-knowledge` § *Setup* (`git-essentials`
plugin): it installs `glab` non-interactively and hands the login to the user.

**On Windows, give `jq` the `-b` flag whenever its output feeds another command.** A native
`jq.exe` ends every line with CRLF, so a Git Bash loop over `jq -r` output carries a trailing
`\r` into the next `glab api` URL, which fails with *"invalid control character in URL"*. One
sweep lost every MR lookup but the last per project to this. `jq -rb` writes plain LF.
*(jq 1.8.2, 2026-11-02.)*

## Discover

**Where the runner gates on a topic, ask GitLab instead of the inbox.** The topic is the opt-in
list, so it names every project the bot may touch, including those whose mail never reached you,
and one group-level call lists every open Renovate MR across them:

```bash
glab api "projects?topic=renovate&membership=true&archived=false&per_page=100" --paginate
glab api "groups/<group>/merge_requests?state=opened&scope=all&per_page=100" --paginate
```

Keep the MRs whose `source_branch` starts with `renovate/`. On 2026-10-24 the inbox held no bot
mail from the last 120 days, while this listed **163 open MRs in 28 projects**. So when the
group is shared, filter the list through the user's repositories file before assessing
(`SKILL.md` §1, *Keep to the user's scope*). The author field is no guide to
what the bot still manages either. MRs authored by `ghost1`, the placeholder GitLab puts in for
a deleted user (here an earlier runner token), were still being rebased by the current bot,
going by `updated_at`. They are live, not orphans.

The inbox route below remains for runners without a topic gate.

> **Why two steps:** the Gmail inbox is an unreliable source of truth for what is open. A single MR generates many emails (created → assigned → repeated "pushed new commits" as Renovate re-bumps the version → approved → merged), plus `renovate-runner` CI-pipeline notifications. Weeks-old "created" emails routinely refer to MRs that are long since merged or superseded. **Use Gmail only to discover which *projects* Renovate posts to; use `glab` for the authoritative open/closed state.**

First, enumerate the projects from Gmail. Search for the MR-creation emails, with the display
name the runner posts as (its service account, or the bot of its group access token):

```text
from:gitlab@mg.gitlab.com ("<runner account name> created a merge request" OR "RENOVATE_GITLAB_ACCESS_TOKEN created a merge request")
```

For a fuller sweep that also catches projects whose creation email scrolled out of the primary search, use:

```text
from:gitlab@mg.gitlab.com (renovate OR "merge request") newer_than:120d
```

From the MR URLs in the email bodies, collect the distinct **full project paths**, e.g.:

- `acme/platform/infra/cluster-infra`
- `acme/it/deployments-aws`

> Read one thread per project (full content) if you need the exact path — it appears in the `view it on GitLab` URL.

Then ask GitLab directly for the open MRs in each project:

```bash
glab mr list --repo <PROJECT_PATH>
```

Identify the Renovate MRs by their **source branch prefix `renovate/`** (shown as `← (renovate/...)`). Everything else (feature/fix/draft branches, human authors) is **not** Renovate — leave it alone.

> **Gotchas learned the hard way:**
>
> - `glab mr list --author RENOVATE_GITLAB_ACCESS_TOKEN` fails with *"Failed to find user by name"*: a group access token's bot is not resolvable as a user. A runner that posts as a service account is resolvable, but filter by the `renovate/` branch prefix all the same: it holds for any runner identity, and MRs opened by an earlier identity's bot may still be around.
> - `--source-branch-regex` is **not** a valid flag. Just list all open MRs and filter by the `← (renovate/...)` branch in the output.

For each open Renovate MR, note: project path, MR number, source branch, and the package/version change from the matching email's release-notes table.

## Scope signals

The four ownership signals of `SKILL.md` §1, per project. Pass `-b` to `jq` on Windows
(*Setup*).

1. **Assignees and reviewers** come with the group-level MR listing in *Discover*, so they
   cost no extra call:

   ```bash
   jq -rb '.[] | select(.source_branch|startswith("renovate/")) | "\(.references.full) \([.assignees[].username]) \([.reviewers[].username])"'
   ```

2. **CODEOWNERS**: GitLab reads `CODEOWNERS`, `docs/CODEOWNERS` and `.gitlab/CODEOWNERS`,
   on the default branch (`glab api "projects/<URL_ENCODED_PATH>" | jq -r .default_branch`).
   An entry may name a group (`@<group>/<subgroup>`), which counts when the user is a
   member of it: `glab api "groups/<URL_ENCODED_GROUP>/members/all?query=<username>"`.

   ```bash
   glab api "projects/<URL_ENCODED_PATH>/repository/files/.gitlab%2FCODEOWNERS/raw?ref=<DEFAULT_BRANCH>"
   ```

3. **Direct membership**: `/members` returns direct members only, while `/members/all` adds
   everyone who inherits access from a parent group. Group Owners inherit Owner everywhere,
   so only the direct list is a signal. Maintainer is access level 40, Owner 50.

   ```bash
   glab api "projects/<URL_ENCODED_PATH>/members?query=<username>" | jq -rb '.[].access_level'
   ```

4. **Local clone**: list the `origin` of every checkout one level under the user's working
   directories, and match `…:<PROJECT_PATH>.git`.

   ```bash
   for d in <ROOT>/*/; do git -C "$d" remote get-url origin 2>/dev/null; done
   ```

## Read the policy and the dashboard

Fetch the config without cloning (Renovate accepts several filenames — `renovate.json5`, `renovate.json`, `.gitlab/renovate.json`, or a `renovate` key in `package.json`):

```sh
glab api "projects/<URL_ENCODED_PATH>/repository/files/renovate.json5?ref=<DEFAULT_BRANCH>" | jq -r .content | base64 -d
```

The Dependency Dashboard is an issue:

```sh
glab issue list --repo <PROJECT_PATH> --search "Dependency Dashboard"
glab issue view <IID> --repo <PROJECT_PATH>
```

**Ticking a dashboard checkbox** is an edit of the issue description: each entry is a line
`- [ ] <!-- approve-branch=renovate/… -->title` (`unlimit-branch=` under Rate-Limited,
`retry-branch=` under Errored, `create-all-rate-limited-prs` for the whole rate-limited
set), and the bot acts on `- [x]` at its next run. Read the description, replace `- [ ]`
by `- [x]` on the chosen lines only, selected by the marker comment and title, and write it
back as a JSON body, which keeps the rest byte for byte (`gitlab-knowledge`):

```bash
glab api "projects/<URL_ENCODED_PATH>/issues/<IID>" | jq -r .description   # read
glab api -X PUT "projects/<URL_ENCODED_PATH>/issues/<IID>" --input body.json -H "Content-Type: application/json"   # {"description": "…"}
```

Never tick `approve-all-pending-prs`. *(Ticked on five dashboards, 2026-11-16.)*

## Search a repository

Repo scan (primary — no clone needed):

```bash
glab api "projects/<URL_ENCODED_PATH>/search?scope=blobs&search=<OLD_FIELD>"
```

Fallback on a local clone: `grep -rn '<OLD_FIELD>' --include=*.yaml`.

## Merge

For each safe MR, approve then merge. Use `--yes` to avoid the interactive confirmation prompt, and `--squash=false` to preserve the merge commit:

```bash
glab mr approve <MR_NUMBER> --repo <PROJECT_PATH>
glab mr merge <MR_NUMBER> --repo <PROJECT_PATH> --squash=false --yes
```

If the merge fails with 405, check `detailed_merge_status` — it likely needs approval first (run `glab mr approve` then retry merge).

**`unchecked` right after a sibling merge is transient.** Merging one MR makes GitLab re-evaluate
every other open MR of the project, and for a minute or so their `detailed_merge_status` reads
`unchecked`. Wait and re-read it before deciding anything; when it settles, a lockfile-only
sibling may turn into `conflict`. Leave that one to the bot, which rebases conflicted branches
on its next run, unless the repo is `enabled: false` (below); start that run now rather than
waiting for the schedule (*Rerun the runner*). *(Both seen on 2026-10-24.)*

**A `conflict` can outlive the conflict.** After a conflicted Renovate branch was rebuilt by hand
on the target branch and force-pushed, its MR still read `conflict`, with a green pipeline on the
new head. Ask GitLab to recompute before believing it:

```bash
glab api "projects/<URL_ENCODED_PATH>/merge_requests/<IID>?with_merge_status_recheck=true"
```

`git merge-tree --write-tree origin/<target> origin/<branch>` settles it locally too. When the
bot is not due to run soon, rebuilding such a branch is cheap: it is one anchored edit of the
line the earlier merge moved, on a fresh branch from the target, pushed with
`--force-with-lease=<branch>:<old-sha>`. *(2026-10-24, two MRs in a CI template project.)*

> The `✓ Pipeline succeeded` line printed by `glab mr merge` refers to the **MR's own** pipeline, not the post-merge pipeline on the target branch. Verify the latter in the next step.

## Rerun the runner

A GitLab runner is a project that runs Renovate from a pipeline schedule (one ran every three
hours). Its path comes from the *Runners* list of the user's repositories file
(`renovate-knowledge` → *The repositories file*); URL-encode it for the API (`/` → `%2F`).
**Play that schedule** to run it now:

```bash
glab api "projects/<url-encoded runner path>/pipelines?per_page=3"   # nothing running?
sid=$(glab api "projects/<url-encoded runner path>/pipeline_schedules" | jq -rb '.[] | select(.active) | .id' | head -1)
glab api -X POST "projects/<url-encoded runner path>/pipeline_schedules/$sid/play"
```

It is a full run: every project with the `renovate` topic, like a scheduled run, which is
harmless, only slower than one project would be. Two routes look right and are not:

- **A pipeline started through the API** (`POST …/pipeline`) skips the real run where the
  Renovate job runs for the sources `schedules` and `web` only, as in `renovate-runner-setup`'s
  template, because an API pipeline's source is `api`. On one runner it ran only a test job, a
  dry run limited to the runner's own group, which succeeded in three minutes and changed
  nothing.
- **Limiting the run with `RENOVATE_EXTRA_FLAGS`** (`--autodiscover-filter`) is refused: the
  project accepts no pipeline variables from anyone below its minimum role, group Owner rights
  included, and `glab ci run --variables` already splits the value on commas.

*(All three found on 2026-11-16.)*

## Assign and comment

A hand-off replaces the assignees, so a Renovate config's `assignees` (often the user and a
colleague) do not leave the user on an MR they handed over. The user id comes from
`glab api "users?username=<username>"`, and the list goes in as JSON, because `glab api`
rejects a bracketed field name such as `-f assignee_ids[]=…`:

```bash
glab api -X PUT "projects/<URL_ENCODED_PATH>/merge_requests/<IID>" -F 'assignee_ids=[<USER_ID>]'
```

Post a comment from a JSON file, which round-trips Markdown exactly:

```bash
glab api -X POST "projects/<URL_ENCODED_PATH>/merge_requests/<IID>/notes" --input note.json -H "Content-Type: application/json"
```

## Verify

```bash
glab ci list --repo <PROJECT_PATH> --ref <TARGET_BRANCH> --per-page 8
glab ci get  --repo <PROJECT_PATH> --pipeline-id <FAILED_PIPELINE_ID>
```

For a failed job, inspect `allow_failure` and the log tail (the `$pid` variable name is reserved in PowerShell — use `$plid` or similar in loops):

```bash
glab api "projects/<URL_ENCODED_PATH>/pipelines/<ID>/jobs?per_page=100"
glab api "projects/<URL_ENCODED_PATH>/jobs/<JOB_ID>/trace"
```

## External statuses

The `/jobs` endpoint above is **not exhaustive**. A pipeline can also carry *commit statuses* posted over the API by outside tools, which GitLab groups into a synthetic `external` stage. They fail the pipeline exactly like a job, but `/jobs` never returns them, at any `scope[]`, and `/bridges` is empty too. The same grouped MR showed `status: failed`, `yaml_errors: null`, seven jobs all `success`, and nothing anywhere to explain it.

Reach for GraphQL, which does return them:

```sh
glab api graphql -f query='
{ project(fullPath:"<PROJECT_PATH>") {
    pipeline(iid:"<PIPELINE_IID>") { status
      jobs { nodes { name status allowFailure stage { name } } }
      stages { nodes { name status } } } } }'
```

A failed stage named `external` holding a job named for a tool rather than for anything in `.gitlab-ci.yml` is the signature. Note the query takes the **pipeline IID**, not the global id the REST endpoints use.

## Mail

Search a resolved MR's threads by its number as the subject spells it, `(!NNN)`, with the
project name:

```text
from:gitlab@mg.gitlab.com subject:"<project>" subject:"(!<NNN>)"
```

A bare `"!<NNN>"` matches other projects' MRs with the same number and the longer numbers
that start with it, and several of them joined with `OR` inside `{…}` groups returned 242
threads for 30 MRs. Leave out threads that already carry the label (`-label:Done`), so a
repeated pass finds only the new ones. *(2026-11-16.)*

Fallback search for the whole deletable set, right after a run that left no Renovate MR open:

```text
from:gitlab@mg.gitlab.com ("<runner account name>" OR "RENOVATE_GITLAB_ACCESS_TOKEN" OR "renovate-runner")
```

A runner that moves from a group access token to a service account (one did on 2026-11-07) posts under the service account's name from then on; mails from before the switch name the group access token's bot, `RENOVATE_GITLAB_ACCESS_TOKEN`. Keep both names in the searches until those mails are gone.

## `enabled: false` — a dormant repo leaves orphaned MRs, and merging them is manual labor

A project parked with `"enabled": false` (one did on going dormant) is still discovered by the central runner, which then skips it. The MRs Renovate opened *before* the switch stay open forever: nothing rebases them, nothing closes them, and nothing supersedes them. So this is the one case where the open list is not a queue of work the bot is managing — it is a fossil.

That changes three things at once:

- **The bot will not rebase.** Every other section of this skill assumes a stale branch eventually gets refreshed. Here it never does, so *you* rebase (`glab mr rebase <IID> --repo <PROJECT>`) or the MR is unmergeable forever.
- **The merges serialize, for a second reason.** `SKILL.md` §3 already says to pace merges on an expensive pipeline. On top of that, a project with `merge_method: rebase_merge` **and** `only_allow_merge_if_pipeline_succeeds` forces a strict chain: each merge puts the remaining branches back into `need_rebase`, so it is rebase → wait for green → merge, once per MR. Check both before estimating the work:

  ```sh
  glab api "projects/<URL_ENCODED_PATH>" | jq '{merge_method, only_allow_merge_if_pipeline_succeeds}'
  ```

- **The server-side rebase can simply fail.** Once several dependency MRs have landed, a lockfile conflict makes GitLab give up with `merge_error: "Rebase failed: Rebase locally, resolve all conflicts, then push the branch."` At that point the MR has to be rebuilt by hand.

**Rebuilding a Renovate MR by hand — keep the ranges.** Reconstruct on the current target branch rather than merging into the stale branch, then reproduce only what the original intended. The trap is that the obvious command overshoots: `pnpm update` (and `npm update`) **rewrites every caret range in the manifest**, while Renovate deliberately leaves ranges alone and moves only the lockfile resolution. Restore the manifest and regenerate if that happens — a correct result keeps the old specifier beside the new version:

```yaml
'@playwright/test':
  specifier: ^1.60.0   # unchanged, as Renovate would leave it
  version: 1.62.1      # moved
```

Prove the scope before pushing, rather than trusting the diff's size: extract the resolved versions of the root importer's direct dependencies from the lockfile before and after, and diff those sets. That is what tells you "19 devDependencies moved, no production dependency changed" — a claim a 2 000-line lockfile diff cannot support on inspection.

Because there is no bot to reopen it, prefer a **new branch plus a replacement MR** over force-pushing the `renovate/*` branch, then close the original as superseded. Nothing will recreate it, so nothing is lost — and a force-push that goes wrong here is unrecoverable by the usual "wait for the next Renovate run" fallback.

Finally, say plainly in the report that merging into a dormant repo does not wake it. Deploy jobs stay gated and Renovate stays off; only the reactivation procedure (`RESUME.md`, or the equivalent) changes that.
