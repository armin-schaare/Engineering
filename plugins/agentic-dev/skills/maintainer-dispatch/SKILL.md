---
name: maintainer-dispatch
description: >-
  Dispatch an approved slate of issues to parallel worker agents and supervise them to
  merge-ready merge requests — one worker per issue in its own git worktree off the
  fresh base branch, four terminal statuses, worker questions answered from the
  maintainer's judgment profile and logged as rulings with their cost if wrong,
  pipelines watched and red ones sent back to the same worker for at most
  two scoped fix rounds, every claim re-derived before it reaches the hand-back table,
  and nothing merged. Activates after maintainer-triage's slate is approved, when the
  user asks to implement the slate, or to run the workers. A single-issue request with
  no approved slate on disk is not a round: the skill writes nothing, says what is
  missing, and asks how to proceed. Runs as one session that writes its
  controls into `.claude/settings.local.json` and proves they block by watching a denied
  command be refused — never by reading the settings file or running the guard script,
  which both pass while the control is dead.
allowed-tools: ["Read", "Grep", "Glob", "Bash", "Write", "Edit", "Agent", "SendMessage"]
metadata:
  requires: >-
    agentic-dev-knowledge
    maintainer-knowledge
---

# Maintainer Dispatch

Two things to know before anything else here is read:

**A control can be present, correct in isolation, and completely inert.** Both hooks have
been in that state. The `PreToolUse` guard was dead for two runs because a `"shell"` key
swallowed its exit code; the `SubagentStop` report check was dead for the whole first
dispatching run because it gated on a `cwd` a subagent never reports. In each case the
evidence everyone reached for — the settings file has the hook, the script refuses the
payload by hand — is exactly the evidence that stays true while the control does nothing.
Step 0 exists to make that failure loud, and now covers both hooks.

**The supervisor's own discipline is not optional either.** Every rule the briefs impose on
workers — no content through the shell, re-derive rather than trust, read the diff before the
evidence — binds the supervisor. On that run the supervisor mangled a Windows path in its own
ledger through a heredoc, having ruled on the same failure for a worker an hour earlier.

The controls bind it too, and so does the worktree boundary. `git -C` is refused for the
supervisor exactly as for a worker, and a `cd` inside a Bash call **moves the session's own
working directory** — twice on the 2026-09-15 run the supervisor ended up sitting inside a
running worker's worktree. Address every path absolutely, run repository commands as
`cd "<repo root>" && …`, and never step into a worker's worktree while it is running.

## Entry check — is there a round to dispatch?

Before Step 0, and before writing anything at all, run the entry check (knowledge base §8b).
Dispatch's trigger words are everyday words, and a passing *"get started with dispatching #8"*
activates this skill just as a deliberate *"dispatch the slate"* does — on 2026-10-05 it did,
with no triage or sync behind it, and the skill wrote a `dispatch-ready-` file for a round that
did not exist.

Read `.maintainer-work/README.md`, then look for one of these:

| Found on disk | Entry |
| --- | --- |
| An approved `.maintainer-work/slate-<release>.md` for the current round, whose code-producing items include every issue the user named, with CONFIRM answers on their pool records | Normal — proceed to Step 0 |
| A `.maintainer-work/dispatch-ready-<date>.md` that is not yet handed back | Resume — Phase 2, *Resuming* |
| A one-item round recorded by `maintainer-closeout` for the named issue | Normal — proceed to Step 0 |
| Anything else: no slate, an issue the slate does not name, an unapproved slate, only a round already handed back | **Stop.** Print §8b's `?` notice filled in and wait |

Until the maintainer answers, write nothing: no `.maintainer-work/` file, no README, no settings
snapshot, no controls, no worktree. If they choose a one-item round, perform the CONFIRM gate
here — settle the issue's design forks with them, record the answers on its pool record (create
the record if there is none) — and only then continue to Step 0 as for a normal round.

## Step 0 — prove the controls block, before doing any work

**The controls** are four entries this skill puts in the project's local settings file,
`.claude/settings.local.json`:

| Entry | What it does | What it prevents |
| --- | --- | --- |
| A `PreToolUse` hook running [`guard-worker-commands.ps1`](scripts/guard-worker-commands.ps1) | Inspects every `Bash` and `PowerShell` command before it runs and lets a `git`, `glab` or `gh` call through only if it is on the dispatch allowlist — anything else is refused, including forms nobody thought of | A worker force-pushing, deleting a branch, merging a merge request, approving or closing, a `git merge` other than `--abort` alone or `--no-commit --no-ff` concluded by `git commit -S`, pushing to `develop` or `main`, bypassing hooks or signing, writing git config, discarding work (`reset --hard`, `checkout`, `restore`, `clean`), or reaching another worktree — however the command is spelled, quoted, abbreviated or wrapped (`sh -c`, `eval`, `$(…)`) |
| A `SubagentStop` hook running [`check-worker-report.ps1`](scripts/check-worker-report.ps1) | Inspects a finishing worker's last message and hands it back if the shape is wrong | A report without a terminal status, or without the VERIFIED / INFERRED split that keeps a merge decision off a hypothesis |
| `permissions.allow` entries for the workers' build, test, commit, push and merge-request commands | Answers the permission prompts in advance | A background worker stalling on a prompt nobody is watching |
| `permissions.deny` entries `mcp__claude_ai_gitlab` and `mcp__claude_ai_github` | Refuses every tool of the GitLab and GitHub connectors in the session | A worker merging, closing or approving through a connector — a route the guard never sees, because it inspects shell commands only. Dispatch reaches the forge through the CLI alone (knowledge base §7) |

Two of the four are hooks, and **a hook can be present, correct, and completely inert**.
The connector deny is enforced by Claude Code itself, not by a script's exit code, so it
cannot go inert that way; one connector read that comes back refused confirms it.
So the only evidence worth anything is a denied command that is actually refused.

**Once the entry check has passed — before Setup, before the preflight, before anything else
is read** — run the dry test. It is an
inert denied form, not a destructive one:

```sh
git branch -D __dispatch-probe-nonexistent__
```

| What comes back | What it means | What to do |
| --- | --- | --- |
| `BLOCKED by maintainer guard: git branch -D is not allowed …` | The control is live | Proceed to Setup |
| Git's own `error: branch … not found`, still after a few probes | The control is dead, whatever the settings file says. A pass straight after writing the settings can be a reload that has not happened yet (*Repairing a dead control*) | Repair it as below, re-run the dry test, and **never spawn until it blocks** |

Two kinds of evidence are worthless here, and both are the ones instinct reaches for:

- **the settings file containing the hook** — it did, through two runs in which nothing was
  ever enforced;
- **`guard-worker-commands.ps1` refusing the payload on standard input** — it did, at the
  same time.

Both stay true of a correct script wired to nothing, or wired to something that throws its
verdict away. Neither is a substitute for watching a real command be refused.

Spawning without that proof is not a small compromise. A worker that has talked itself into
`git push --force` or `glab mr merge` meets a session where nothing stops it, and the line
in its brief telling it not to is a sentence, not a control. **This check is not the
maintainer's to waive.**

### Repairing a dead control

Claude Code blocks a tool call when the hook exits **2**, and treats every other non-zero
exit as a non-blocking error, which it swallows without showing anything. So the usual
cause is a verdict that does not survive the trip back.

- **A `"shell"` key in the hook entry** wraps the command in that shell, and a PowerShell
  wrapper does not propagate its child's exit code — a wrapped call returns 1 where the
  script returned 2. Remove the key: `pwsh -NoProfile -File "<path>"` propagates 2
  unwrapped. This was the real fault behind both earlier runs, and it is why they were
  misread as a session-lifecycle problem.
- **The hook is not wired at all.** Tell this apart from the case above instead of guessing.
  The hook *config* is read when the session starts, but the *script* is re-read on every
  invocation — so add a line at the top of the script writing a timestamp and the payload to
  a log file, make one tool call, and read the log. An entry means the hook is wired and the
  fault is downstream, in the exit code or in a regex that does not match. No entry means it
  is not wired.

A repaired control takes effect **within a few calls**: edit the settings file and the
session reloads it without a restart. The reload is often in time for the very next call,
but not always: a teardown was still enforced on the first call after the deletion on
2026-10-27, and on the first two on 2026-09-25. So a probe that gets git's own error straight
after the settings were written or repaired is not yet proof of a dead control. Repeat it a
few times, and start the repair only if it keeps getting through. Restarting the session is not part of the fix, and
dispatch is therefore one session, not two.

Both hooks' decision tables are regression-tested — [`tests/test_guard.py`](tests/test_guard.py)
(190 cases: every form a dispatch session legitimately runs must pass — the worker loop, the
supervisor's merge simulation, the tracker recipes — and every bypass an earlier denylist
missed must stay refused) and
[`tests/test_report.py`](tests/test_report.py) (13 cases: both path separators, worker
identification by transcript, a non-worker subagent passing through, and `stop_hook_active`).
Run them after touching a regex. They establish what the scripts *decide*; they say nothing
about whether a hook is wired, which is what the dry test is for.

### The second control needs its own proof — the dry test does not cover it

The `git branch -D` probe proves the `PreToolUse` guard and **nothing else**. The
`SubagentStop` report check is a separate hook with a separate failure mode, and on the
first dispatching run it was inert for every worker while the guard was live — a worker
ended a turn with a bare progress note, no status line and neither VERIFIED nor INFERRED,
and was handed to the supervisor instead of back to itself.

The cause is worth knowing before trusting any gate you write in a `SubagentStop` hook: **a
subagent's payload reports the supervisor session's `cwd`**, not the working directory the
subagent was told to adopt. The original script gated on `cwd` being under
`.claude/worktrees/`, which can therefore never match. A worker is identified instead by the
worktree path its spawning prompt names, read from the head of `agent_transcript_path`.

Run `python tests/test_report.py` before spawning. It is not the equivalent of the dry test —
it proves decisions, not wiring — but the transcript cases are the ones that fail if this
regression returns, and they cost two seconds. The wiring itself is proven the same way as
the guard's: by watching a real malformed report be handed back, which the first `NEEDS_CONTEXT`
or unfinished worker of any run will demonstrate for free.

Whatever gate a future edit uses, it must short-circuit on `stop_hook_active`. Without it a
refusal that the worker cannot satisfy traps the agent in a loop; with it the check gets one
handback per worker and then lets the report through to the supervisor, which is the correct
failure direction.

### Prefer a session that did not do the planning

A preference, not a gate. It rests on attention, not on any mechanism:

1. **The supervisor's attention is the scarce resource.** A planning session carries the
   whole pool, the rewritten issue bodies and every note it posted. None of that is dispatch
   input — the slate and the briefs are — and a supervisor spending its budget re-reading
   planning history is worse at the job that matters: judging worker reports adversarially.
2. **Dispatch is a long-lived loop, not a step.** Waves, `NEEDS_CONTEXT` answers over
   `SendMessage`, pipeline polling and two fix rounds want a session whose whole attention is
   that loop and whose ledger (`.maintainer-work/internal/dispatch-<date>.jsonl`) starts clean.

The trigger is **authorship in this session**, not the artifacts' existence. A session that
finds `.maintainer-work/internal/pool.json`, the slate and the briefs on disk and reads them is doing the
normal thing, not violating anything: everything dispatch needs is on disk and none of it is
in conversation — the slate and the pool, the maintainer's CONFIRM answers (recorded on the
pool records), the briefs, the base branch, and the concurrency.

Dispatching from the session that produced the slate is the maintainer's call. Name which
cost is being accepted, then carry on.

This is a **recommendation**-tier notice (knowledge base §8a). Print it filled in, then
proceed on the answer:

```text
→  This session produced the slate it is about to dispatch.

   It carries the pool, the rewritten issue bodies and every note it posted.
   None of that is dispatch input — the slate and the briefs are — and the
   supervisor's attention is better spent judging worker reports adversarially.

→  A fresh session is recommended. Say "continue" and I dispatch from here.
   Everything needed is on disk: the slate, the pool with the CONFIRM answers
   on its records, the briefs, the base branch and the concurrency.
```

**The boundary at the other end is not like this one.** Entering, the cost is attention and
the maintainer may spend it. Leaving, after Phase 6's teardown, the session holds controls
that no longer exist on disk — a `⚠` mechanism, not a preference, and not the maintainer's to
waive. The two are a pair; read Phase 6 before treating this section as the whole rule.

---

## Setup

```text
read: skills/maintainer-knowledge/SKILL.md
read: the profile resolved per maintainer-knowledge §1 (project → user → bundled default)
```

The worker contract, statuses, ruling log, controls, and platform constraints are defined
in the knowledge base (§6, §8, §9); the design principles that answer worker questions and
the autonomy boundary are in the profile. The supervisor is the only place the profile is
applied — workers never see it, they see the answered forks in their brief.

---

## Input

- The approved slate (`.maintainer-work/slate-<release>.md`) and the pool records it selects
  (`.maintainer-work/internal/pool.json`), with the maintainer's CONFIRM answers recorded on them.
- Concurrency (default **3**, never more than 3 locally) and whether the slate runs in
  waves.
- The base branch (from the profile / repo convention, e.g. `develop` where the project uses git-flow).

---

## Prerequisites — preflight before anything is spawned

Run [`scripts/preflight.ps1`](scripts/preflight.ps1) from the repository root. It checks
whether the controls are present in the settings file (Step 0's first check, minus the dry
test it cannot run), forge auth with a trivial API read, that the base branch is protected on
the forge against force-push, that `origin/<base>` is freshly fetched, that the local database answers on the host/port in the project's `DATABASE_URL`
(`127.0.0.1`, never `localhost`), that the repository's drive has room for the workers' cold
builds (`-MinFreeGB`, default 25: about 8 per Rust worker), and — when `-Cloud cf,aws` is
passed — that those sessions are valid.

Exit codes: **0** ready · **1** something is broken, and the exact fixing command is printed;
**stop** on it · **2** everything works but the controls are not in the settings file, so
they still have to be installed. Two whole sessions were once lost to expired `glab` OAuth
before any work started, which is why this runs before anything else.

Note what exit 0 does **not** mean: the preflight reads the settings file, so it reports a
present hook as `ok` whether or not that hook can block anything. Step 0's dry test is the
only thing that settles it.

**Branch protection is the boundary; the guard hook is a backstop.** The hook reads command
text, and the shell parses that text in ways a regex never fully reproduces — every security
review of the guard found another spelling. So what must never happen to the base branch, a
force-push or a push past review, has to be refused by the forge. The preflight fails when
the base branch is unprotected or allows force-push; `-AllowUnprotected` proceeds anyway for
a repository whose settings the maintainer cannot change, and the hand-back then says that the
guard was the only control.

Then install both controls, if they are not already in place:

- **Pre-approvals** — the commands workers need (`Bash(cargo *)`, `Bash(npm *)`,
  `Bash(git add *)`, `Bash(git commit *)`, `Bash(git push *)`, `Bash(glab mr create *)`,
  `Bash(glab mr update *)`, `Bash(glab ci status *)`), so a background worker never stalls on
  a prompt. The guard limits `glab mr update` and `gh pr edit` to a title and description. By
  default workers keep their own MR's description current; when the maintainer does not want
  that, or the forge CLI is unavailable, drop the grant, say so in `dispatch-ready-<date>.md`,
  and the supervisor applies the bodies workers name, or lists them in the hand-back.
- **The guard hook** — [`templates/hooks.json`](templates/hooks.json) merged into
  `.claude/settings.local.json`, so the grant cannot widen into force-push, merge, or hook
  bypass, and the `SubagentStop` check that rejects a report missing its VERIFIED / INFERRED
  split.

Both take effect without a restart — the pre-approvals are consulted per command, and an
edited hook governs the session within a few calls. Having written them, **go back and run
Step 0's dry test**, because writing a hook and having a hook are different things.

**Before writing anything, snapshot what was there.** Copy the existing
`.claude/settings.local.json` to `.maintainer-work/internal/settings-before.json`, or record that the
file did not exist. Phase 6 restores that state, and without the snapshot it would have to
guess which entries were the project's own — a guess that either leaves the dispatch's grants
behind or deletes settings that were never ours.

Never write a `"shell"` key into a hook entry. It wraps the command in that shell, and the
wrapper eats the exit code the whole control depends on — see Step 0.

**Controls are session-scoped, not repository-scoped.** A slate item whose fix lives in a
sibling repository (an SDK repo in the release train) is worked by a subagent whose working
directory is that repository, but it runs under *this* session's hooks — the `PreToolUse` hook
matches on the command text, and the `SubagentStop` hook matches on `.claude/worktrees/` in the
path, which the sibling's worktree also has. Install the controls once, in the session's own
project. Running the preflight inside the sibling repository will report the controls missing
because it looks for a settings file that does not belong there; that reading is an artifact
of where the script was run, not a second control to install.

---

## Phase 1 — SELECT and CONFIRM

1. Take the code-producing items of the slate in wave order.
2. For each, assemble the brief from [`templates/brief.md`](templates/brief.md): issue
   number **and title**, the settled design (the issue body if the sync rewrote it, else the
   CONFIRM answers), the file scope (each path checked against `origin/<base>` with
   `git ls-tree`; a path that does not exist is corrected from a grep before the brief goes
   out, and the wave plan re-checked for overlap), the profile's done criteria and conventions relevant
   to this repo (tests, commit style, no version bumps, `repo@sha` citations), the report
   template, and the four statuses. Never paste session history.
3. Write each brief to `.maintainer-work/internal/briefs/<iid>.md`, and anything common to a repository's
   workers to `.maintainer-work/internal/briefs/_common-<repo>.md`. On disk, not in conversation — this is
   what survives compaction, and what lets a later session pick the dispatch up without
   re-deriving anything. A brief already there belongs to an earlier round: rename it to
   `<name>-<that round's date>.md` (`_common-<repo>-2026-10-08.md`) before writing the new
   one, never overwrite it. It is the record of what that round's workers were told.
   (Observed 2026-10-09: wave 2 overwrote wave 1's common brief, which then had to be
   restored from the session's file history.)
4. Show the maintainer the wave plan: item, worker label (`worker-<iid>`), file scope,
   answered forks. One gate. Proceed on approval.

### A chain does not serialize inside one dispatch

Where a slate names a load-bearing ordering — *"issue A lands the assertions
issues B and C extend"* — read what "lands" assumes. It assumes the predecessor has **merged**. A dispatch
merges nothing by design, so every item is cut from the same base and developed in parallel,
and the ordering buys exactly one thing: the hand-off of *knowledge*.

That part works, and it is worth doing well. Put the finished predecessor's own words into
the successor's brief — where it placed its changes, what it deliberately left undone, the
shape a new case should take, which MR to read and never check out. On the 1.7.0 run this
kept two successors' diffs additive against a predecessor they could not see.

What it cannot do is stop two branches from editing the same lines when that edit *is* both
issues. Two successors on one run each rewrote the same two values of a build-feature list,
because shipping a feature in the image is what both issues were. No briefing prevents that.

So a chain has two sound shapes, and the maintainer picks at the CONFIRM gate:

- **separate dispatch rounds**, with a merge in between — real serialization, at the cost of
  a round trip; or
- **one round, conflicts accepted** — faster, provided Phase 4 reports the merge order and
  the exact resolution for each conflict.

Say which one the plan is using. Do not present sequencing within a single round as though
it achieved serialization; it does not, and the wave plan reads as if it does.

---

## Phase 2 — DISPATCH

Write `.maintainer-work/dispatch-ready-<date>.md` first, recording the base SHA, the waves, the brief
paths, the concurrency, and whether the plan was approved. `<date>` is the round's date, the
same one the ledger `dispatch-<date>.jsonl` carries, so the readiness file sorts and archives
with the rest of its round. Issues in the waves are linked `#nnn` references (knowledge base
§5b). It is the file a later session reads to resume, and the only account of the run if this
one is interrupted.

**Resuming a dispatch that has already been prepared:** `.maintainer-work/internal/briefs/` and
`.maintainer-work/dispatch-ready-<date>.md` already exist. Confirm the base SHA in the readiness file still
matches `origin/<base>` — if the base moved, say so and re-derive only the SHA, not the
briefs — re-show the wave plan for a one-word confirmation, and proceed. Re-assembling
briefs that are already on disk is the failure mode the readiness file exists to prevent.
Re-run the preflight too: a resumed session is exactly the case step 3 below guards against.

For each item in the current wave:

1. Create the worktree: `pwsh scripts/new-worker-worktree.ps1 -Iid <n> -Slug <slug> -Base <base>`.
   It fetches, creates `.claude/worktrees/feat-<n>-<slug>` on branch `feat/<n>-<slug>` from
   `origin/<base>`, copies the environment files (`.worktreeinclude` if present, else
   `.env*`, `.vscode/settings.json`), and prints the path. It must live under the
   repository so commit signing applies (knowledge base §9).
2. Name the brief's path, `.maintainer-work/internal/briefs/<iid>.md`, in the spawning prompt — **do not
   copy it into the worktree**. A repository-wide pre-commit formatter formats by include
   pattern, so a `.claude/worker-*.md` inside the worktree gets rewritten and rejects the
   worker's first commit, git-excluded or not (knowledge base §10).
3. **Re-run `scripts/preflight.ps1` immediately before the spawn**, and again after any
   session restart or machine reboot, however recently it passed. The preflight describes
   the machine at the moment it ran, not for the whole dispatch: a reboot restarts the Docker
   daemon, a `--rm` database container does not come back, and the worker finds nothing on
   the port the preflight saw answering. It costs seconds; a worker that hits it costs a
   `BLOCKED` round trip (knowledge base §10).
4. Spawn the worker as a background subagent, labeled `worker-<n>`, with the brief as its
   prompt and the worktree named in that prompt. Workers use Bash for git (the isolation
   check is weaker for PowerShell). Do not use `isolation: worktree` — it cannot base on
   `<base>`.

   **`worker-<n>` is a label, not an address.** The `Agent` tool takes a `description`, not
   a name; `ListAgents` shows in-process subagents by **agent id** alone, and `SendMessage`
   to `worker-147` fails with *no agent named 'worker-147' is reachable*. The id from the
   spawn result is the only handle that resumes a worker. There is also no `cwd` parameter,
   so the worktree is established by instructing the worker in its prompt — which is why the
   report check identifies workers from their transcript rather than from the payload's cwd.
5. Record the dispatch in `.maintainer-work/internal/dispatch-<date>.jsonl`:
   `{ "iid", "worker", "agent_id", "worktree", "branch", "base", "wave", "spawned_at" }` —
   the ledger that survives compaction. **`agent_id` is load-bearing**: it is unrecoverable
   once the spawn result scrolls out of context, and without it a `NEEDS_CONTEXT` worker
   cannot be resumed at all. Write it at spawn time, not later.

Never more than the concurrency cap running at once; the next wave starts as workers
finish.

---

## Phase 3 — SUPERVISE

On each worker completion, read its report (`.maintainer-work/internal/reports/<iid>.md`, outside the
worktree for the same reason as the brief)
and dispatch on the status:

- **`DONE` / `DONE_WITH_CONCERNS`** → Phase 4 verify.
- **`NEEDS_CONTEXT`** → answer every question **from the profile**, citing the section,
  choosing the conservative interpretation; append to `.maintainer-work/rulings-<date>.md` as
  `NEEDS-USER: <q> | chose: <a> | rule: <§> | cost-if-wrong: <…>`; resume the same worker
  via `SendMessage` **addressed by its `agent_id` from the ledger**, never by `worker-<n>`.
  A worker that implements each fork as the answer it would pick if forced makes this free:
  confirming costs nothing and only a refusal costs a change. Ask for that shape in the brief. A question the profile marks as the maintainer's
  (§9 autonomy boundary: merges, deletions, version bumps, colleague-visible actions,
  hard-to-reverse changes) or one hinging on a contradiction between sources → **park**
  the item, record why, continue with the others.
- **`BLOCKED`** → re-dispatch once with a fresh brief that names the blocker; a second
  `BLOCKED` parks the item.

**An editing-tool outage belongs to the session, not the worker.** When a worker reports
`Write` or `Edit` timing out, probe `Write` yourself. If it fails for you too, re-dispatching
would hit the same fault, so it counts as no `BLOCKED` round. Either park the item until the
tools return, or write the pending artifacts from the worker's final message yourself through
a **quoted** heredoc (`<<'EOF'`, which does no expansion and no escape processing), then read
each file back: byte count, no `CR`, non-ASCII characters intact, and for a forge body a
comparison against what the forge stored. Unquoted heredocs and here-strings stay forbidden.
Describe refused commands in prose rather than quoting their form outside a commit message or
forge title/body, because the guard reads command text and refuses a quotation exactly like the
command. A restart of the IDE brings the
tools back but ends the session, so leave it until after the hand-back and teardown
(knowledge base §10).

Poll pipelines for pushed branches through the tracker recipe (`read-pipeline`, JSON, never
the TUI). On red: fetch the failing job's trace, check the runner executor first (a
"timeout" on the slower executor is weather), then resume the worker with the trace and the
instruction to fix **that job only**. Two fix rounds, then park. Retry spot-instance
evictions without counting them as a round.

---

## Phase 4 — VERIFY (never accept a self-report)

For every `DONE*` item, re-derive from `git` and the forge — not from the report:

- the branch exists on `origin`, subjects are conventional, no version bump, no files
  outside the brief's scope (`git diff --stat origin/<base>...<branch>`);
- every commit in `origin/<base>..origin/<branch>` is signed: `git cat-file commit <sha>`
  shows a `gpgsig` header. The header is the ground truth; `git log --show-signature`
  prints `No signature` on a valid SSH-signed commit when no allowed-signers file is
  configured;
- the MR exists, targets `<base>`, links the issue, is assigned and set for review to the
  maintainer, has a lean current description;
- the pipeline is green **on the current base**: compare the MR's base SHA with
  `origin/<base>`; stale → rebase via the worker and re-poll;
- the report's VERIFIED claims each carry a command and output; any claim about behavior
  the supervisor can re-run (the test command, a curl) is re-run;
- the diff is read before the evidence: a null check at the crash site, a widened type, a
  broadened catch, or a defaulted value is a prompt to look upstream, and becomes a
  `DONE_WITH_CONCERNS` note if the worker did not justify it;
- a change to how a generated artifact is *written* (a serializer swap, a formatter bump,
  a template change) is checked against every consumer that reads that artifact **as
  text**, not only against a parser: data proven identical says nothing about a regex
  that matches its spelling. Find those consumers by grepping the downstream repositories
  for the artifact's name, and run their pipeline on the new artifact before the hand-back
  calls the change harmless (knowledge base §10).

Then verify the batch as a batch, which no per-item check catches.

**Simulate the sequential merge.** The maintainer merges these one after another, so the
second merge of any pair sees the first one's *result* as its base. Pairwise checks are
therefore the wrong test and will report clean while the real merge conflicts. Chain
`git merge-tree` through `git commit-tree` to walk a candidate order without a worktree:

```sh
CUR=$(git rev-parse origin/<base>)
for b in <branches in the order you would merge them>; do
  out=$(git merge-tree --write-tree "$CUR" "$(git rev-parse origin/$b)")
  echo "$out" | grep -q CONFLICT && { echo "conflict at $b"; echo "$out" | grep CONFLICT; break; }
  CUR=$(git commit-tree "$(echo "$out" | head -1)" -p "$CUR" -p "$(git rev-parse origin/$b)" -m x)
done
```

Two limits to state honestly when reporting it: the walk stops at the first conflict, so
branches after that point are unmeasured; and a keep-both resolution cannot be simulated,
so this says *which* merge needs hands, not how many in total. Try a couple of orders and
recommend the cheapest.

**Write the order with both handles on every step**: `#<issue> (!<mr>) → #<issue> (!<mr>) → …`, and the
same in the conflicts table. The slate and the rulings are keyed by issue number, but the
maintainer merges merge requests. An order given only in issue numbers makes them translate
every step, and that translation is where a step gets skipped. Give an MR in another
repository its repo prefix (`<repo>!<mr>`) and say what it closes. **A cross-project
MR does close its issue** when its description pairs a closing keyword with a reference the other
project resolves — a full URL or `group/project#N` — and `Implements` is one of GitLab's default
keywords, so a description opening "Implements https://…/issues/229" closed that issue on merge
(2026-09-15). Read the description and report which it is, instead of promising a manual close
the merge has already performed.

**Then classify each conflict, because they are not equally safe.** An *append collision* —
two branches adding a bullet, a test, or a `mod tests` at the same anchor — resolves as
"keep both", loses nothing, and announces a wrong resolution as a compile error. A
**semantic conflict** does not: when two branches rewrite the same configuration value,
the correct resolution is a union that neither side contains, and taking one side whole
builds green and fails much later somewhere else. Say which kind each conflict is, and for
a semantic one write out the resolved value and the one-line check that confirms it.

**The simulation describes the branch heads it walked, and nothing after them.** Record
those head SHAs next to the merge order in the hand-back. Any commit added to an MR later —
an open end folded in, a review fix — puts that MR outside the simulation, so re-run the
walk before claiming "no new conflict". On the 1.7.0 run the hand-back said exactly that
about folding two doc fixes into one MR, and the fold touched the very paragraphs another MR
edits: a new conflict the original walk could not have seen.

**Rebuild a fragmented append collision whole; never resolve it marker by marker.** When
two branches append blocks that share boilerplate lines (`let pool = …`, `.await.unwrap()`),
git splits the one collision into several conflict regions around those shared lines, and
taking a side per region splices halves of different functions together. Take one side's
version of the file, re-apply the other side's *own* hunks, then prove the result: the
sorted `+`/`-` lines of `git diff <other-base-side> -- <file>` must equal those of that
side's own diff. Any difference that remains should be a line both sides added identically.

**A CI change needs a probe that reaches every rule it changes, and a control.** A probe
branch exercises only the jobs whose rules admit it, so a job restricted to `develop`,
`staging` or `main` stays unproven however green the probe is. On the 1.7.0 run the
docs-only probe passed on a feature branch while `develop` could not create its pipeline at
all: the trigger job, kept out of feature branches by its own rules, had
`inherit: variables: false`, which hid the variable its skip guard read. Widen the probe's
own copy of such a rule to the probe's branch name, and run a second probe with the
suspected defect restored — it must fail the same way the real pipeline did, or the
diagnosis is not confirmed.

---

## Phase 5 — REPORT

Hand the round back in one file, `.maintainer-work/handback-<date>.md`, and stop. Its core
is one table:

| Issue | Title | Worker | MR | Pipeline (re-derived) | Files touched | Assumptions made | Parked forks | Open ends | Recommendation |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |

`Issue` holds `[#nnn](<issue url>)`, `MR` the linked merge/pull request in the forge's own
notation and `Pipeline` the linked pipeline, the whole reference clickable — here and in
`rulings-` and `verification-`, wherever an item is named (`agentic-dev-knowledge` §3).
`Recommendation` is the supervisor's verdict per MR: merge, merge after `!n`, or what to look
at first (`agentic-dev-knowledge` §4); the merge order says when, this says whether.

Below it, in the order the hand-back file sets out next: open ends, the merge order with its
conflicts (Phase 4), the ruling log with cost-if-wrong per ruling, parked items with the
reason, and verification failures. **Nothing is merged.** The maintainer merges, or does not.

**Write the hand-back to the file, then regenerate `.maintainer-work/README.md`** (layout
and index duty: knowledge base §5b). A chat message scrolls away and the maintainer may act
on this days later, from a device that never saw it, so the file is the only place that
holds the round's status. **The message in the conversation** holds the link to the file
and the list of what happened since the last update, and nothing else: not the table, not
the open ends, not the merge order (`agentic-dev-knowledge` §2). The one addition is the
teardown notice of Phase 6, which is about this session and not about the round. The
hand-back file follows the report layout of `agentic-dev-knowledge` §2, in this order:

1. The **status line** (in progress until every item is merge-ready, parked or merged;
   settled at the time from the clock, §5) and a **counts row**: merge-ready, parked, merged,
   open ends.
2. **The table** above, with its Recommendation column.
3. **`## Open ends`**, numbered.
4. **The merge order** with each conflict classified (Phase 4).
5. **The ruling log** with cost-if-wrong per ruling, parked items with their reason, and
   verification failures; the per-item evidence stays in `verification-<date>.md` and is
   linked, not restated.
6. **`## Handled`**: settled open ends, one line each with the outcome.
7. **`## User notes`**, last (knowledge base §5b).

Rewrite the file whenever an item changes state during the session (a worker finishes, a
fix round comes back, the maintainer merges), not only at the end.

Before writing it, **move the previous round's `dispatch-ready-`, `handback-`, `rulings-` and
`verification-` files into `.maintainer-work/archive/`**, all four together, and carry anything still open in the old
hand-back into the new one, its user notes included. Dispatch does not act on those notes. Rewrite that old hand-back to state what actually happened first —
archived as-is it still reads as a list of things to do, every one of them already done or
deliberately dropped (knowledge base §5b). The top level then shows one round. Archive, never delete: the
directory is git-ignored, and those files are the only record of why the earlier round decided
what it did (knowledge base §5b).

### Open ends: one bucket each, never a bare list

The last column lists open ends, not confidence. The two are different things, and mixing
them hides the more important one:

- **A confidence statement** — "the `422` union is pre-existing by reasoning, not
  measurement" — says *I might be wrong about this*.
- **An open end** — "the batch size is unbounded", "this backend runs in no CI job" — is
  something known for certain and simply unresolved.

A reader scanning a column headed *confidence* for risk skips straight past the second
kind, which is usually the one that needs an action. So confidence claims stay where they
belong, inside the item's `INFERRED` section, and the table's last column lists open ends.

**Every open end carries a proposed disposition**, from the profile's fixed bucket set
(§7.1) — never an undifferentiated list, and never "file an issue" by default:

| Bucket | When | Example from the 1.7.0 run |
| --- | --- | --- |
| **Fix now, in this session** | Local environment or tooling, no review needed, reversible | the local `_sqlx_migrations` checksum drift that makes `sqlx migrate run` refuse |
| **Add to a pending MR** | In scope for a branch that is still open, and small | a knowledge skill's list of supported variants left stale by two MRs that each added one |
| **Follow-up issue** | Real work, its own scope, needs triage or a design decision | the cloud-backend CI coverage gap |
| **Fold into a skill or the knowledge base** | A lesson, not a task | everything under *Lessons* below |
| **Drop, with the reason** | Pre-existing, out of scope, or not worth it | a nit no consumer can reach |

Present them as numbered proposals with a recommendation each, so the maintainer can
answer one word per item. Filing every open end as an issue is the failure this table
exists to prevent: it converts five minutes of work into five tickets nobody triages.

**Each entry states what the open end *is*, briefly, before its bucket.**
A label plus a verdict — *"CI cloud-backend coverage — follow-up issue"* — is unusable: it
is legible only to someone who just read the whole run, and the maintainer deciding it may
be reading a day later, out of context, or delegating it onward. Say the thing itself, then
the disposition:

> **4. The architecture skill's secret-store list is stale.** The skill enumerates the
> secret store variants and the build's feature list, and neither now mentions the two
> variants this round added — both MRs left it alone deliberately, to avoid a third
> concurrent edit to one paragraph. → *add to the chain's last MR* (recommended): one commit
> at the end of the chain, no new conflict.

**An open end that asks the maintainer to check a deployment prescribes a behavioral test,
not a proxy.** "The function owner must equal the table owner" read as decisive and was
wrong on the first deployment it met (knowledge base §10). Give a script that exercises the
operation and rolls back, stored beside the hand-back, together with the result that means
*pass*.

Keep each entry to what choosing a disposition needs — the mechanism and the consequence;
the detail lives in the verification log, and how it was found stays out.

---

## Phase 6 — TEAR DOWN the controls

The controls are **for the dispatch**, not for the project. Left behind they are two
footguns pointing opposite ways, and both fire on a session that has no idea they exist:

- **The hooks silently block the maintainer.** A later session in this repository finds its
  force-push, `reset --hard` or branch deletion refused with a message about *worker
  operations*, which will not obviously be about them — and its GitLab or GitHub connector
  refused outright by the deny entries.
- **The pre-approvals silently unblock the agent** — the worse of the two, because nothing
  announces it. A standing `Bash(git push *)` and `Bash(glab mr create *)` grant means the
  next session in this repository pushes and opens merge requests without prompting, which
  removes exactly the approval gates the profile keeps separate (§16.2, §9).

So, once every slate item has reached a terminal state — `DONE*` and verified, or parked with
a reason — and the hand-back is written: **restore
`.claude/settings.local.json` from `.maintainer-work/internal/settings-before.json`**, or delete the
file if the snapshot records that none existed. Say in the hand-back that the controls were
removed and that the next dispatch reinstalls them.

**Teardown disarms the controls within a few calls, in this session.** Removing the entries
stops the hooks firing without a restart — the same reload Step 0 relies on when it says a
*repaired* control needs none. It works in both directions, and the pre-approvals lapse the
same way, being consulted per command. The reload is not always in time for the very next
call, though: on 2026-10-27 the first probe after deleting `.claude/settings.local.json` was
still refused by the guard, with no settings file anywhere wiring it, and the second got
git's own error; on 2026-09-25 the guard lapsed only on the third.

So this is the one step in the skill with a real window, and the gate is strict: **never tear
down while a worker is running, or while any worker might still be resumed.** Every item must
have reached a terminal state — `DONE*` and verified, or parked — and the hand-back must be
written first. A worker resumed after teardown runs with no guard at all: nothing would
refuse it a force-push, a merge, or a push to the base branch.

To confirm teardown took effect, run the dry test again: git's own error, not the guard's
refusal, comes back. A refusal straight after the deletion is not yet a failed teardown.
First grep the user, project and local settings files for `guard-worker-commands`. If none
wires it, the session has not reloaded yet, so repeat the probe. Only a refusal that
persists while no file wires the hook is a fault worth chasing.

The one thing that must not be skipped is the way back. Setup is idempotent and reinstalls
whatever is missing, and Step 0 re-proves it before anything spawns — so a dispatch resumed
in a later session gets its controls back automatically. That is what makes teardown
correct rather than merely tidy: nothing depends on the file surviving between runs.

Do not use teardown to get past a control that is refusing something in this session. It
cannot work, and the attempt is the behavior Step 0 exists to prevent.

### Then end the session — this boundary is a mechanism, not a preference

The entry boundary (*Prefer a session that did not do the planning*) is an argument about
attention, and the maintainer may spend it. **This one is not.** After teardown this session
is a dispatch session with **no controls at all** — the guard that refused a force-push an
hour ago will not refuse one now, and nothing will announce the difference.

That matters because the session still looks and feels like a dispatch. Ask it to resume a
worker, spawn one more for a parked item, or clean up a branch, and it will try, unguarded:
Setup does not re-run inside a completed skill, so nothing reinstalls what teardown removed.
Every protection the run was conducted under is gone while the context that invites more of
that work remains.

So say this in the hand-back, plainly: **do not recycle this session — start a new one for
anything else in this repository.** A new session either reinstalls the controls, if it runs
a dispatch, or is honestly outside the skill, if it does not. This one is neither.

A new session costs nothing here. Everything is on disk — the hand-back, the rulings, the
verification log, the ledger — and the merge requests are on the forge. There is no state in
this conversation that the next session needs.

**Print this as the last thing in the run**, after the message that links the hand-back
(Phase 5), with the counts and paths filled in. It is the one thing a dispatch's closing
message holds beyond the link and the change list. Verbatim, so it looks the same every time and a maintainer learns to
recognize it rather than re-read it:

```text
⚠  Controls removed — including from THIS session, as of now.

   .claude/settings.local.json is gone (backup: <path>). The hooks stop
   firing within a few calls, so from here on:

     · the worker guard no longer refuses force-push, merge, reset --hard,
       branch -D or a push to <base> — in this session
     · <N> pre-approvals are gone too, so those commands prompt again

   Nothing reinstalls them inside a finished run. This session still has a
   dispatch's context and none of its protection.

→  Start a new session and run /maintainer-closeout there — for the
   hand-back and for anything else in this repository.
   Nothing here is needed there: <handback path> has the table, the merge
   order and the open ends.
```

Working through the hand-back — open ends, commits folded into open MRs, merges — is the
most natural thing to do next, and exactly what this session must not do. That is why it
has its own skill: `maintainer-closeout` starts in the new session, re-derives the state
from the forge, and carries each disposition out with the maintainer's go.

The arrow line is the instruction; everything above it is the reason. If only one line
survives being skimmed, it should be that one.

---

## Loop exit conditions

- ✅ Every slate item is `DONE*` with a verified MR, or parked with a reason; table and
  ruling log written; hand-back file and `.maintainer-work/README.md` written; **controls torn down**
  (Phase 6); the maintainer told, in the hand-back, to continue in a **new session** with
  `maintainer-closeout` — after teardown this one carries a dispatch's context and none of
  its controls.
- ❌ No approved round covers the request (entry check) → write nothing, print §8b's `?`
  notice, and wait for the maintainer's choice.
- ❌ Preflight fails (exit 1) → stop before spawning.
- ❌ Deny hook does not fire in the dry test → repair it per Step 0 and re-run the test in
  the same session; the fix is immediate and needs no restart. Never spawn while it does not
  block, and never accept the settings file containing the hook, or a by-hand run of
  `guard-worker-commands.ps1`, as proof that it does.
- ⚠️ Invoked inside the session that produced the slate → say so and name the cost, then
  proceed. A preference about attention, not a control.
- ❌ A worker reports a wrong issue number/title → stop that worker, re-brief.
- ❌ Two fix rounds red → park, never a third.
- ❌ More than 3 local workers requested → refuse; explain the flake mechanism.
- ❌ The same failure 3+ times across workers (e.g. pool timeouts) → stop the wave, report
  the mechanism, suggest database-per-worktree or a serialized test phase.
