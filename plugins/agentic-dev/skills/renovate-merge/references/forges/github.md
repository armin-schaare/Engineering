# GitHub

`gh` mechanics for each step of [`../../SKILL.md`](../../SKILL.md), for a self-hosted runner
that acts as a GitHub App (`renovate-runner-setup`, `dev-essentials` plugin). The verbs are
listed in [`index.md`](index.md). Discovery by app author, the merge without an approval
step and run verification are *verified 2026-10-24*.

## Setup

```bash
gh --version
gh auth status
```

If `gh` is missing or not logged in, follow `github-knowledge` § *Setup* (`git-essentials`
plugin).

Two facts come from the **runner**, never from this file: the **app slug** the bot posts as,
and the **owners** it serves. Read them from the runner repository — its README names the app,
and its workflow's matrix lists the owners:

```bash
gh api -H "Accept: application/vnd.github.raw" repos/<runner-owner>/renovate-runner/contents/.github/workflows/renovate.yml
```

If the README does not name the app, take the slug from any Renovate PR's author: the login
`<app-slug>[bot]` searches as `app/<app-slug>`.

## In a cloud session

`gh pr`, `gh issue`, `gh search prs` and `gh run view --log-failed` do not work as written
below: the proxy blocks GraphQL and the host that serves Actions logs. Use REST through
`gh api`, for the repositories attached to the session:

| Step | Call |
| --- | --- |
| Discover | `repos/<owner>/<repo>/pulls?state=open` per repository, keeping the app's login `<app-slug>[bot]` |
| Read a PR | `repos/<owner>/<repo>/pulls/<n>`, and `/files` below it |
| Checks | `repos/<owner>/<repo>/commits/<sha>/check-runs` and `/status` |
| Merge | `gh api --method PUT repos/<owner>/<repo>/pulls/<n>/merge -f merge_method=merge -f sha=<head sha>` |
| Rerun the runner | `gh api --method POST repos/<runner-owner>/renovate-runner/actions/workflows/renovate.yml/dispatches -f ref=<default branch>` |
| Verify | `repos/<owner>/<repo>/actions/runs?branch=<base>` |
| Config audit: Dependabot settings, updates held without a release date | The "Renovate audit" annotation of each job of the runner's latest completed run on its default branch: `repos/<runner-owner>/renovate-runner/actions/runs/<run-id>/jobs` for the job ids, then `repos/<runner-owner>/renovate-runner/check-runs/<job-id>/annotations` |

The annotation has one line per repository with Renovate enabled. `unknown` in it means the
value could not be read, never that it is fine; a repository without a line was not checked.
The runner publishes it only if its workflow has that step (`scripts/report-audit.sh` in the
runner repository). *(Read from a run of four jobs and eight repositories, 2026-12-29.)*

The `sha` in the merge call is the head whose checks and diff were read, so a push in
between makes the merge fail instead of landing unread. The proxy also refuses tag pushes
and branch deletions. *(Merges through this route verified 2026-12-28.)*

## Discover

**No Gmail needed.** GitHub's search returns exactly the open PRs the app authored, across an
owner's repositories, so the inbox is not even a discovery aid here:

```bash
gh search prs --author app/<app-slug> --state open --owner <owner> --json repository,number,title,url
```

Run it once per owner the runner serves. Every hit is Renovate's (the bot authors nothing
else). `gh search prs` has no `headRefName` field — asking for it fails with *Unknown JSON
field* — so read the branch from `gh pr view` below; it starts with `renovate/`. An empty
result is only an all-clear if the same search without `--state open` returns the bot's
merged PRs, which proves the slug is right. *(2026-10-26.)*

For each PR, note: repository, number, base branch and the package/version change, which
Renovate writes into the PR body's table:

```bash
gh pr view <n> -R <owner>/<repo> --json baseRefName,body,files,mergeable,statusCheckRollup
```

## Scope signals

The four ownership signals of `SKILL.md` §1, per repository. *Not yet run on GitHub.*

1. **Assignees and reviewers** of the open Renovate PRs: `gh search prs` returns assignees
   (add `assignees` to its `--json` list); requested reviewers need
   `gh pr view <n> -R <owner>/<repo> --json reviewRequests`.
2. **CODEOWNERS**: GitHub reads `.github/CODEOWNERS`, `CODEOWNERS` and `docs/CODEOWNERS`,
   first match wins. A team entry (`@org/team`) counts when the user belongs to the team:
   `gh api orgs/<org>/teams/<team>/memberships/<username>`.

   ```bash
   gh api -H "Accept: application/vnd.github.raw" repos/<owner>/<repo>/contents/.github/CODEOWNERS
   ```

3. **Direct collaborator**: `affiliation=direct` leaves out access through the
   organization or a team. A repository under the user's own account is theirs by
   definition.

   ```bash
   gh api "repos/<owner>/<repo>/collaborators?affiliation=direct" --jq '.[] | select(.login=="<username>") | .role_name'
   ```

4. **Local clone**: as on GitLab, match the `origin` of the checkouts under the user's
   working directories against `<owner>/<repo>`.

## Read the policy and the dashboard

Fetch the config without cloning. The raw media type returns the file itself, so no base64
decoding is needed, in bash and PowerShell alike:

```bash
gh api -H "Accept: application/vnd.github.raw" repos/<owner>/<repo>/contents/renovate.json5
```

Try `renovate.json`, `.github/renovate.json5` and `.github/renovate.json` when that one is a
404. The default branch, which is where Renovate reads the config: `gh repo view
<owner>/<repo> --json defaultBranchRef`.

The Dependency Dashboard is an issue titled "Dependency Dashboard":

```bash
gh issue list -R <owner>/<repo> --search "Dependency Dashboard in:title" --state open
gh issue view <n> -R <owner>/<repo>
```

**Ticking a dashboard checkbox** is an edit of the issue body, with the same line format and
markers as on GitLab ([`gitlab.md`](gitlab.md), same heading). Replace `- [ ]` by `- [x]` on
the chosen lines and write the body back as JSON:

```bash
gh api repos/<owner>/<repo>/issues/<n> --jq .body                      # read
gh api -X PATCH repos/<owner>/<repo>/issues/<n> --input body.json     # {"body": "…"}
```

*(Ticked on three dashboards, 2026-11-16.)*

## Search a repository

```bash
gh search code '<OLD_FIELD>' --repo <owner>/<repo>
```

Code search indexes the default branch only; for a field on another branch, search a local
clone (`grep -rn '<OLD_FIELD>' --include=*.yaml`).

## Merge

```bash
gh pr checks <n> -R <owner>/<repo>
gh pr merge <n> -R <owner>/<repo> --merge
```

- **There is no approval step.** Without branch protection, nothing requires an approval, and
  branch protection and rulesets are not available for private repositories on the free plan.
  Read `gh pr checks` yourself before merging, because nothing else will refuse a red PR.
- **An empty `gh pr checks` is not a green one.** Where the workflows run on `push` to the
  base branch only (a publish workflow, typically), a PR carries no checks at all, and the
  first build of the bump is the post-merge publish. For anything beyond a patch, check out
  the PR head in a worktree and run the workflow's own steps (`npm ci`, its checks, the
  build) before merging, and suggest the PR check that `renovate-onboarding` recommends
  (`renovate-knowledge` → *A PR without checks has passed nothing*). A major whose breakage sits in a plain-JavaScript script (a Zod 3
  → 4 bump broke a `.mjs` that read `_def`) passes `tsc` and fails only that script's step.
- Where the repository has *Automatically delete head branches* off
  (`gh api repos/<owner>/<repo> --jq .delete_branch_on_merge`), add `--delete-branch`, or the
  merged branch stays behind; the config audit reports the setting
  (`renovate-onboarding` step 4).
- `--merge` keeps the merge commit, as the GitLab route does; use the repository's own method
  instead if it allows only squash or rebase (`gh repo view --json mergeCommitAllowed`).
- Where branch protection *does* exist and requires a review, the merge is refused; ask the
  user rather than approving the bot's PR as them.
- **A merge can stick on GitHub's side.** A Renovate PR once failed in the web UI ("The server
  is currently unable to perform this operation"), through `gh pr merge` ("Merge already in
  progress") and through `PUT /pulls/<n>/merge` (500, then 502), while the PR read
  `mergeable_state: clean` and githubstatus.com reported no incident. Retrying does not
  help within the hour. Do not route around it with a local merge pushed to the base
  branch: that is a direct push the session may refuse, and it is the user's call. Report
  it and offer the local merge. *(2026-11-16.)*

## Rerun the runner

The runner's workflow has a `workflow_dispatch` trigger, and one run covers every account in
its matrix. Check that no run is in progress, start one, and wait for it:

```bash
gh run list -R <runner-owner>/renovate-runner --limit 1 --json status --jq '.[0].status'
gh workflow run renovate.yml -R <runner-owner>/renovate-runner
gh run list -R <runner-owner>/renovate-runner --event workflow_dispatch --limit 1 --json status,conclusion
```

A run takes about three minutes for three accounts. *(Verified 2026-11-16: two
conflicted PRs rebased by the run.)*

## Assign and comment

A hand-off replaces the assignees. Remove the ones Renovate set, then add the named person:

```bash
gh pr view <n> -R <owner>/<repo> --json assignees --jq '[.assignees[].login]|join(",")'
gh pr edit <n> -R <owner>/<repo> --remove-assignee <current,...> --add-assignee <username>
gh pr comment <n> -R <owner>/<repo> --body-file note.md
```

*Not yet run against a real hand-off.*

## Verify

```bash
gh run list -R <owner>/<repo> --branch <base> --limit 8
gh run view <run-id> -R <owner>/<repo> --log-failed
```

`gh run view <run-id> --json jobs` gives each job's conclusion; a job marked
`continue-on-error` does not fail the run, the GitHub counterpart of `allow_failure`.

A run shown as `cancelled` right after a back-to-back merge is usually the workflow's
`concurrency` group making way for the next merge's run, not a failure. Judge the branch
by the latest run, which builds both merges.

## External statuses

Commit statuses posted by outside tools (Renovate's `renovate/artifacts` among them) are not
workflow runs, so `gh run list` does not show them. `gh pr checks` lists check runs and commit
statuses together; for a commit already merged, read the combined status:

```bash
gh api repos/<owner>/<repo>/commits/<sha>/status --jq '.statuses[] | {context, state, description}'
```

## Mail

Gmail is **optional** on GitHub: discovery does not need it, and only §6's labeling does. Mail
arrives only for watched repositories (`renovate-knowledge` → *Notifications*). A PR's threads
carry the repository and number in the subject (`[<owner>/<repo>] … (PR #NNN)`; the dashboard's
creation mail reads `… Dependency Dashboard (Issue #NNN)`):

```text
from:notifications@github.com "<owner>/<repo>" "#<NNN>"
```

An empty result for a resolved PR usually means the user deleted the thread already: Gmail
search leaves out Trash unless `includeTrash` is set. Report it as "already deleted", not as
a missing notification, and don't rewrite the query to chase it. The query above found the
thread again the moment it was restored. *(2026-11-02.)*

Fallback search for the whole deletable set, right after a run that left no Renovate PR open:

```text
from:notifications@github.com "<app-slug>"
```

It matches every mail the bot causes, PRs and dashboard creations alike *(verified 2026-10-24:
all four of a first run's mails)*. A dashboard creation thread is safe to label `Done` too; the
dashboard itself stays open.

A PR you merged yourself leaves its thread at the one creation mail: GitHub sends no mail about
your own actions, so "merged" never arrives to tell the threads apart. Label by the PRs this
sweep resolved, not by waiting for a merge notification. *(Labeling verified 2026-10-24: four
threads, one `label_thread` call each.)*
