# Forges

Per-forge mechanics for `renovate-merge`. The sequence, the assessment rules and every lesson
that holds on both forges live in [`../../SKILL.md`](../../SKILL.md); Renovate itself — the
central runner, the opt-in, the Dependency Dashboard, notification mail, promotion branches —
is in the `renovate-knowledge` skill (`dev-essentials` plugin). What genuinely differs per
forge is how each step is carried out, and that is what the files in this folder cover.

Pick the file by the forge the runner serves. A sweep that covers both (a GitLab runner for
one group, a GitHub runner for some accounts) runs the sequence once per forge, with that
forge's file, and reports both in one table.

## Verbs

Each forge file implements these steps under the same headings:

| Step | `SKILL.md` section | [`gitlab.md`](gitlab.md) | [`github.md`](github.md) |
| --- | --- | --- | --- |
| **Setup** | §0 | `glab` installed and logged in | `gh` installed and logged in |
| **Discover** the open Renovate PRs | §1 | Gmail names the projects, `glab mr list` says what is open | `gh search prs --author app/<app-slug>`, per owner; no Gmail |
| **Scope signals** for a scope proposal | §1 | MR assignees, CODEOWNERS, `/members` (direct), clone remotes | PR assignees, CODEOWNERS, `collaborators?affiliation=direct`, clone remotes |
| **Read the policy** and the dashboard | §1, §2 | `glab api …/repository/files/…`, `glab issue` | `gh api …/contents/…`, `gh issue` |
| **Search a repository** for an old field | §2 | `glab api …/search?scope=blobs` | `gh search code` |
| **Merge** | §3 | `glab mr approve` + `glab mr merge` | `gh pr merge --merge`; no approval step |
| **Rerun the runner** to rebase conflicted siblings | §3 | Play the runner's pipeline schedule (`pipeline_schedules/<id>/play`) | `gh workflow run renovate.yml` on the runner repository |
| **Assign and comment** for a hand-off | §3 | `glab api` PUT `assignee_ids`, POST `notes` | `gh pr edit --add-assignee`, `gh pr comment` |
| **Verify** the post-merge pipeline | §4 | `glab ci list/get`, job traces | `gh run list/view` |
| **External statuses** | §4 | GraphQL (`/jobs` does not return them) | `gh pr checks`, the commit status API |
| **Mail** to label | §6 | `from:gitlab@mg.gitlab.com` | `from:notifications@github.com` |
| **Forge-only cases** | — | `enabled: false` orphaned MRs and manual rebuilds | — |

"PR" in `SKILL.md` means a GitLab merge request (`!NNN`) or a GitHub pull request (`#NNN`)
alike.

*To add a forge (Forgejo, Bitbucket, …): copy `github.md`'s headings, fill each verb, and add a
column above.*
