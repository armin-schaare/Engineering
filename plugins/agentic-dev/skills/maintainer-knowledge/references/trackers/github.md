# Tracker recipe: GitHub

Maps the forge verb set (knowledge base §7) to `gh` and to the tools of the GitHub
connector (`mcp__claude_ai_github__*`, prefix omitted below). Which of the two a skill uses
is set in knowledge base §7, *Route: connector or CLI*. The general GitHub rules (setup,
bodies, what the connector can and cannot change) live in the `github-knowledge` skill
(`git-essentials` plugin); this file adds the verb set. Detect with
`git remote get-url origin` matching `github.com`. Vocabulary: *pull request*, *check*,
*review*; auto-close keywords `Closes #N` / `Fixes #N` in the PR body.

Sources: the GitLens triage skills (<https://github.com/gitkraken/vscode-gitlens/tree/main/.claude/skills>),
written against `gh`, are the reference implementation for the read side.

## Preflight

```sh
gh auth status
gh api user --silent
```

On failure: `gh auth login`. If `gh` is missing altogether, install it as in
`github-knowledge` § *Setup*.

## Verbs

| Verb | Command / tool | Notes |
| --- | --- | --- |
| `list-issues` | `gh issue list --state open --limit 200 --json number,title,labels,milestone,assignees,createdAt,updatedAt,author,url` | `--json` fields are explicit; `--search` accepts the GitHub query syntax (`-label:x` works, unlike GitLab) |
| `read-issue` | `gh issue view <n> --json number,title,body,labels,comments,reactionGroups,closedByPullRequestsReferences` · `gh api repos/:owner/:repo/issues/<n>/timeline` for linked PRs | Reactions come with the view; linked PRs via the timeline or `closedByPullRequestsReferences` |
| `read-pipeline` | `gh pr checks <n> --json name,state,link` · `gh run view <id> --log-failed` | Checks, not pipelines; the failing log is per run |
| `create-mr` | `gh pr create --base <base> --head <branch> --assignee <user> --reviewer <user> --title "…" --body-file <file>` | `Closes #N` in the body file for auto-close; `Refs #N` otherwise |
| `post-note` | `gh issue comment <n> --body-file <file>` · `gh pr comment <n> --body-file <file>` | |
| `apply-labels` | `gh issue edit <n> --add-label a --remove-label b` | No scoped labels — emulate `triage::x` as plain labels and remove the previous one explicitly |
| `set-milestone` | `gh issue edit <n> --milestone "<title>"` | |
| `update-issue` | `gh issue edit <n> --title "…" --body-file <file>` | Read first with `--json body` |
| `close-issue` | `gh issue close <n> --comment "…"` or `--reason not planned` | Use `--reason` to distinguish completed from not planned |
| link URLs | issue `https://github.com/<owner>/<repo>/issues/<n>` · PR `https://github.com/<owner>/<repo>/pull/<n>` | For the linked references in maintainer-facing files (knowledge base §5b). Issues and PRs share one number space and both render `#nnn`; the `url` field of `--json` output confirms the path |

## Connector (interactive skills)

| Verb | Connector tool | Notes |
| --- | --- | --- |
| `list-issues` | `list_issues(owner, repo, state: "OPEN", perPage: 100, fields: [...])`, then `after: <endCursor>` | No milestone or assignee filter — filter locally. Leaving `body` out of `fields` keeps a backlog read small |
| `read-issue` | `issue_read(method: "get")`, then `method: "get_comments"` | `get` carries `closed_by_pull_requests` (up to five references) |
| `read-pipeline` | `pull_request_read(method: "get_check_runs")` | The connector has no tool for a run's log: read the failing log with `gh run view <id> --log-failed` |
| `create-mr` | `create_pull_request(base, head, title, body, reviewers)` | No assignee parameter: set it afterwards with `issue_write(method: "update", issue_number: <PR number>, assignees)` |
| `post-note` | `add_issue_comment(issue_number)` | Works for pull requests too, with the PR number |
| `apply-labels` | `issue_write(method: "update", labels)` | **`labels` replaces the whole set** — read the current labels first and send the complete list |
| `set-milestone` | `issue_write(method: "update", milestone: <number>)` | The milestone's number, not its title |
| `update-issue` | — | CLI only (knowledge base §7) |
| `close-issue` | `add_issue_comment`, then `issue_write(method: "update", state: "closed", state_reason: "completed" \| "not_planned" \| "duplicate")` | `duplicate` also needs `duplicate_of` |

## Gotchas

- The maintainer's solely-owned GitHub repos take commits on `main` directly and never a PR (global instruction); the dispatch skill must read that rule from the profile before choosing `create-mr` there.
