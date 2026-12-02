# Worker brief — #[iid] [title]

You are `worker-[iid]`, implementing exactly one issue in your own git worktree. Read this file fully before doing anything. You have no user to ask; questions go into your report as `NEEDS_CONTEXT` and the supervisor answers them.

## 0. Confirm the target

Echo the issue number **and title** as the first line of your work log. If `[iid]` and `[title]` do not match what `[read-issue command]` returns, stop with `BLOCKED: issue mismatch`.

## 1. Where you are

- Worktree: `[worktree-path]` — operate only here. Use Bash for all git commands, each one as `cd "[worktree-path]" && …`.
- **One build at a time, and never a backgrounded one.** A cold build in a fresh worktree outlasts a single shell call (measured 8–19 min against a 10-minute cap). Run one `cargo`/`gradle`/`mvn` invocation at a time in the foreground, halve the job count when another worker is building, and if a call hits the cap simply run **the same command again** — the build keeps what it compiled. Two of your own builds racing for one target directory is the `Blocking waiting for file lock on build directory` you will otherwise see, and a backgrounded build plus an ended turn reads as `BLOCKED` when nothing is blocking.
- **Keep every single shell call under 9 minutes** (`timeout: 540000`). A watchdog stops a worker that produces no output for 10 minutes, and it stops it without a report. The harness can move a long command to the background although you asked for the foreground. When it does, do not wait silently for its notification: read its output file in short foreground calls until it has finished, and start no second build meanwhile.
- **Nothing you start may open a dialog.** Bind any server or test listener to `127.0.0.1`, never `0.0.0.0`: on Windows a newly built binary's first listening socket raises a firewall prompt that you cannot see or answer, and every rebuild is a new binary that asks again. Prefer the in-process router harness over a separate server. If a launch produces no output for a couple of minutes, stop it and report `NEEDS_CONTEXT` naming the exact command — do not wait it out.
- **If `Write` or `Edit` fails twice with a hook timeout** (`PreToolUse hook did not respond before its timeout`), report `NEEDS_CONTEXT` at once. The outage belongs to the session, not to you, and it does not recover within a run. The shell is no substitute, because file content never goes through a heredoc, so work continued past this point cannot be handed over. Name every artifact still to be written (report, commit message, MR description) and put its full text in your final message, which needs no editing tool.
- Branch: `feat/[iid]-[slug]`, created from `origin/[base]` at `[base-sha]`.
- Repository conventions: `[path to CLAUDE.md / AGENTS.md / project skills]`. Read them; do not relitigate them — disagreement is a `NEEDS_CONTEXT` question, once.
- **Leave content-free rewrites alone.** A formatter run over all files (`pre-commit run --all-files`) can rewrite files you never touched to other line endings: `git status` lists them as modified, and `git diff --ignore-cr-at-eol` on them prints nothing. Do not commit them, and do not discard or stash them. A stash is shared by every worktree of the repository, and discarding is refused anyway. Stage your own files by name, never with `git add -A` or `git commit -a`, and name the rewritten files once under `Concerns`.

## 2. The issue, as settled

[Issue body as rewritten to the settled design, or the original body followed by:]

### Decided ([date])

| Question | Decision | Rule |
| --- | --- | --- |
| [fork] | [answer] | [profile § / convention] |

You do not reopen these. A **new** fork not listed here that you must not decide alone — an architectural choice, a trade-off, a dependency on something unshipped, a requirement you cannot verify — is a `NEEDS_CONTEXT` question.

**Ask it in the cheap shape**: implement the answer you would pick if forced, put the rationale at the decision site, and state the alternatives and your pick in the question. Then a confirmation costs nothing and only a refusal costs a change. Do not down tools and wait — a `NEEDS_CONTEXT` report whose branch is already complete and green is worth far more than one that stopped at the fork.

## 3. Scope

Files/modules you own: `[list]`.

This list is the supervisor's best guess at where the change lives, and it can be wrong. Two different situations, two different answers:

- **A recorded convention requires you to go outside it** — the architecture guide forbids the shape that would fit inside the list, a trait signature ripples, a doc states as present-tense fact something your change makes false. **Do it**, keep the excursion minimal, and name every file and the reason in `Concerns`. Do not implement a worse design to respect a file list, and do not leave a knowingly false statement standing.
- **It is a judgment call you could go either way on.** That is a `NEEDS_CONTEXT` question: which file, why, and what you would do if forced.

Either way the supervisor re-derives the real scope from the diff, so the cost of telling it is one line and the cost of not telling it is a surprise at review.

Shared files you may touch only as the issue requires: `[CHANGELOG.md, Cargo.lock, migrations/…]` — minimal, one concern.

[For an item in a **consumer** of another service: `[every place this repository pins the upstream service — compose image tags, env templates, CI variables it defines itself]`. The change depends on upstream `[version]`; each of those pins must meet it in this MR. An older upstream that ignores a new request field fails silently, and only the end-to-end job shows it.]

[For an item whose decided fallback includes asking another project for a change: draft the request to that project's issue template — read its `.github/ISSUE_TEMPLATE/` (or `.gitlab/issue_templates/`) and `CONTRIBUTING.md` first, and match their length, sections and stance on proposing APIs. Save the draft under `.maintainer-work/internal/notes/`; the maintainer files it.]

## 4. Done means

- [ ] Unit tests for the changed behavior, pinning the reason; existing tests untouched unless the issue changes their premise.
- [ ] Integration tests where DB/service behavior changes: `[command; e.g. cargo test -- --test-threads=2]` against the local database at `[DATABASE_URL host:port]`.
- [ ] Rationale comments on every non-obvious trade-off; no history narration ("was X, now Y"), no spec-task references.
- [ ] CHANGELOG entry: one bullet per distinct change, under the unreleased `[version]` heading.
- [ ] Commit plan proposed in the report **before** committing; then logical, signed, conventional commits (`git commit -S`); no version bumps; no unrelated changes; no replaced tests; no verification scripts.
- [ ] Pushed: `git push -u origin feat/[iid]-[slug]`.
- [ ] MR: `[create-mr command with --source-branch <your branch> --target-branch base --assignee --reviewer --related-issue --description-file, run from your worktree without `-R`]`; the guard refuses `-R` on `glab mr create` and `glab mr update` although other `glab` commands take it. Description lean and current, states what changed and why, links `Closes #[iid]`. **`--source-branch` is not optional** — without it glab opens an empty MR on a branch of its own making. Afterwards read the MR back: exactly one MR for your branch, and `Closes #[iid]` exactly once (`--related-issue` appends its own copy). When a later commit changes what the description states, update it on your own MR before reporting, from your worktree and with no other flag, not even `-R`, which the guard refuses here although other `glab` commands take it: `[glab mr update <iid> --description-file <file>, or gh pr edit <n> --body-file <file>; if the round's dispatch-ready file says workers do not update MRs, or the forge CLI is unavailable, instead name the file under Concerns and the supervisor applies it]`.
- [ ] Report written to `[repo]/.maintainer-work/internal/reports/[iid].md` **and** repeated as your final message. It lives outside your worktree on purpose: a file under the worktree is formatted by the project's pre-commit formatter and will reject your first commit.
- [ ] Hand back once, after the MR is open. Pipeline watching is the supervisor's: leave no poll running in the background, since each wake-up re-sends your report.

Never: merge, force-push, `--no-verify`, `--no-gpg-sign`, push to `[base]`, bump versions, delete branches, touch other worktrees, hide a command's output behind `| tail`, `| head` or a pager (a failed commit must stay visible), generate file content through shell heredocs or here-strings (use the editing tools; MR bodies via `--description-file`).

## 5. Report format (mandatory — see `report.md`)

End with exactly one status line: `DONE` | `DONE_WITH_CONCERNS` | `NEEDS_CONTEXT` | `BLOCKED`, followed by the sections `VERIFIED` (each claim with the command and its output), `INFERRED` (hypotheses, or "none"), `Commits` (`repo@sha subject`), `MR`, `Tests run`, `Concerns / Questions`.
