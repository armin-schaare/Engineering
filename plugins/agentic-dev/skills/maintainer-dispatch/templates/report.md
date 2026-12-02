# Worker report — #[iid] [title]

**Status:** DONE | DONE_WITH_CONCERNS | NEEDS_CONTEXT | BLOCKED

## VERIFIED

Claims backed by a command you ran and its output. One per line; quote the output that proves it.

- `[claim]` — `[command]` → `[decisive output line]`
- Tests: `[command]` → `[N passed, 0 failed]`
- Branch pushed: `git log origin/feat/[iid]-[slug] -1 --format=%h` → `[sha]`
- Signed: `git cat-file commit HEAD` → `gpgsig -----BEGIN [SSH|PGP] SIGNATURE-----` (the header, not `%G?` or `--show-signature`; see the `commit` skill)

## INFERRED

Hypotheses you did not prove. "none" if empty. Nothing here grounds a merge decision.

- `[claim]` — what would confirm it: `[command]`

## Commits

- `[repo]@[sha7]` `[subject]`

## MR

`[MR URL]` — target `[base]`, assignee `[user]`, reviewer `[user]`, `Closes #[iid]`.

## Tests run

`[exact commands]` in `[worktree]`, database `[host:port]`.

## Concerns / Questions

For `DONE_WITH_CONCERNS`: what a reviewer should look at first (a widened type, a defaulted value, a broadened catch — say why it is right, or say you are unsure).

For `NEEDS_CONTEXT`: numbered questions, each with the options you see and the one you would pick if forced, so the supervisor can answer in one word.

For `BLOCKED`: the blocker, what you tried, and what would unblock.
