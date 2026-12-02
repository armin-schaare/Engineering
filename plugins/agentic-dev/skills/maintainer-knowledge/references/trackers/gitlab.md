# Tracker recipe: GitLab

Maps the forge verb set (knowledge base §7) to `glab` and to the tools of the GitLab
connector, with the gotchas that bite agents. Which of the two a skill uses is set in
knowledge base §7, *Route: connector or CLI*. Detect with `git remote get-url origin` matching `gitlab.com` or
any `gitlab.*`. For a self-managed instance set `GITLAB_HOST`. The general GitLab
mutation rules (what the MCP tools can change, edit in place, JSON bodies, `DELETE`
verification) live in the `gitlab-knowledge` skill (`git-essentials` plugin); this file
adds the verb set. Connector tool names are those of the claude.ai GitLab connector
(`mcp__claude_ai_gitlab__*`, prefix omitted below).

Sources: the `glab` bundled skill
(<https://github.com/gitlabhq/cli/blob/main/internal/commands/skills/bundled/assets/glab/SKILL.md>),
the GitLab MCP tool list (<https://docs.gitlab.com/user/model_context_protocol/mcp_server_tools/>),
and the `refine-issue` GitLab recipe (<https://github.com/TitusKirch/skills/blob/main/skills/work/refine-issue/trackers/gitlab.md>).

## Preflight

```sh
glab auth status                      # must show a logged-in host; expired OAuth is the #1 session killer
glab api user --silent                # trivial read; proves the token works, prints nothing
```

On failure stop and print the re-auth command: `glab auth login --hostname gitlab.com`.
If `glab` is missing altogether, install it as in `gitlab-knowledge` § *Setup*.

## Verbs

| Verb | Command / tool | Notes |
| --- | --- | --- |
| `list-issues` | `glab issue list --output json --per-page 100 --page N` | Paginates at 20 by default and truncates silently — always pass `--per-page`. Add `--milestone`, `--label`, `--assignee` as needed. **`--label a,b` is AND**, not OR. Negative label filtering is not supported — filter locally. No field selector; read the JSON |
| `read-issue` | `glab issue view <iid> --output json --comments` | Comments included only with `--comments`. Award emoji: `glab api "projects/:id/issues/<iid>/award_emoji"`. Related MRs: `glab api "projects/:id/issues/<iid>/related_merge_requests"`. Linked issues: `glab api "projects/:id/issues/<iid>/links"` |
| `read-pipeline` | `glab ci status --output json` (branch) | **`glab ci view` is an interactive TUI and blocks; `glab ci trace` streams until the job ends.** Poll status as JSON instead. Runner: `glab api projects/:id/jobs/<job_id>` → `.runner.description` |
| `create-mr` | `glab mr create --source-branch <branch> --target-branch <base> --assignee <user> --reviewer <user> --related-issue <iid> --remove-source-branch --title "…" --description-file <file> --yes` | **`--source-branch` is not optional.** Combined with `--related-issue` and without it, glab creates a *new* branch named from the issue title at the base's head and opens an **empty** MR from it, leaving a stray MR that says `Closes #N` and would close the issue with nothing done (two workers hit this on 2026-09-15). `--related-issue` also appends **its own** `Closes #N`, so a description file that already carries the line produces two — read the description back and strip the duplicate — and it forces the MR to **Draft**, which the maintainer must undo before merging. Use `Refs #N` in the body when the MR must not close the issue. Body always from a file |
| `post-note` | `glab api "projects/:id/issues/<iid>/notes" --method POST -H "Content-Type: application/json" --input <json-file>` | Never inline a multi-line body. **`--input` alone sends no `Content-Type` and fails with HTTP 415** — the header is not optional. Build the JSON with a real serializer, never by string-formatting. `--field`/`-F` *does* expand a leading `@` as a filename (`glab api --help`: "If the value starts with `@`, the rest of the value is interpreted as a filename to read the value from"; verified 2026-09-15 — `-F description=@file` stored the file's 5310 characters). The `@` rule is documented for `--field` only, not for `--raw-field`/`-f`. Prefer `--input <json-file>` with the header anyway for note and description bodies: it round-trips Markdown and non-ASCII exactly, and one form for every body is one fewer thing to get wrong |
| `apply-labels` | `glab issue update <iid> --label a --unlabel b` | **Scoped labels (`triage::x`) auto-replace** any other `triage::*` on the item — apply, don't unlabel first. Resolve labels against the project *and* its group |
| `set-milestone` | `glab issue update <iid> --milestone "<title>"` | Milestone by title |
| `update-issue` | `glab api "projects/:id/issues/<iid>" --method PUT -H "Content-Type: application/json" --input <json-file>` | No `--description-file` on `issue update`, and `-d "$(cat <file>)"` puts the body through the shell. Send a JSON payload instead. Read the current body first, and edit it with **anchored transforms that refuse to write unless every anchor matches** |
| `close-issue` | `glab issue close <iid>` after `post-note` | Close only after the note that states the reason and evidence |
| project id | `glab api "projects/:fullpath"` or `glab repo view --output json` | `:id` in `glab api` resolves from the current repo |
| link URLs | issue `https://<host>/<group>/<project>/-/issues/<iid>` · MR `https://<host>/<group>/<project>/-/merge_requests/<iid>` | For the linked `#nnn` / `!nnn` references in maintainer-facing files (knowledge base §5b). `<group>/<project>` is the remote path; `web_url` on any issue/MR JSON confirms it |

## Connector (interactive skills)

| Verb | Connector tool | Notes |
| --- | --- | --- |
| `list-issues` | `list_work_items(project_id, state: "opened", types: ["ISSUE"], first: 100)`, then `after: <endCursor>` | Rows carry identifying fields only — labels, milestone and assignees come from `get_work_item`. For a whole backlog the CLI is cheaper: one call returns every field |
| `read-issue` | `get_work_item(work_item_iid, include: ["notes"])`, then `include: ["related_merge_requests"]` | One facet per call |
| `read-pipeline` | `get_merge_request(include: ["pipelines"])` · `get_pipeline(include: ["jobs"], job_status: "failed")` · `get_job(include: ["log"])` | The log pages with `byte_offset` / `byte_limit` |
| `create-mr` | `save_merge_request(source_branch, target_branch, title, description, assignees, reviewers, remove_source_branch: true)` | `source_branch` is required, so the empty-MR trap of `glab mr create --related-issue` cannot arise; put `Closes #N` or `Refs #N` in the description yourself |
| `post-note` | `save_note` | For short notes; a long body goes through the CLI from a file |
| `apply-labels` | `save_work_item(work_item_iid, add_labels, remove_labels)` | Scoped labels auto-replace here too |
| `set-milestone` | `save_work_item(work_item_iid, milestone: "<title>")` | |
| `update-issue` | — | CLI only (knowledge base §7) |
| `close-issue` | `save_note`, then `save_work_item(work_item_iid, state: "closed")` | Note first, as on the CLI |

## Gotchas

- **A merge request closes an issue in another project**, as long as its description pairs a closing keyword with a reference the other project resolves — a full URL, or `group/project#N`. GitLab's default keywords include `Closes`, `Fixes` and **`Implements`**, so an MR whose description opens "Implements https://…/issues/229" closes that issue on merge even though it lives in a different repository (observed 2026-09-15: a client-SDK repository's MR closing an issue in the service's repository). Say what an MR closes and check the wording; do not assume a cross-project reference is inert.
- Group-level work items (epics) want full URLs, not `#123` — `#123` is project-scoped.
- `glab issue list --search` is project-scoped; search open *and* closed (`--all`) before filing anything new.
- Issue descriptions and notes are Markdown rendered with single newlines as `<br>` — never hard-wrap bodies.
- MR pipelines: read `.status` and `.ref`/`.sha`; a green pipeline on a stale base is not green — compare the MR's `diff_refs.base_sha` with the current base head.
- `EvictionByEvictionAPI` in a job log is a spot-instance eviction, not a failure to diagnose: retry.
- **Reading `glab` JSON through Python's `sys.stdin` decodes as cp1252 on Windows** and turns every em dash into `â€”`, silently. Read `sys.stdin.buffer.read().decode('utf-8')`, and check a round-tripped body for `â€` before trusting a rewrite.
- **There is no Issue → Issue parent/child link.** The hierarchy is Epic → Issue → Task, so two plain `ISSUE` work items cannot be parented — check `.type` via `glab api "projects/:id/issues/<iid>"` before promising a "child".
- **Where epics are not used, issue links are the right model, not a consolation prize.** `POST projects/:id/issues/<parent>/links` with `link_type=is_blocked_by` reads correctly on the tracker, carries the gating a close depends on, and matches how such an umbrella already relates its other children.
- **An umbrella's body list is what a reader scans, not its links** — add the new child there too, and tick what has landed. Converting the umbrella to an Epic work item is worth *offering* where a real hierarchy would help, but it changes the item's type: leave that to the maintainer.
