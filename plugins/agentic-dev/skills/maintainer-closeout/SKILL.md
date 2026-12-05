---
name: maintainer-closeout
description: >-
  Work through a finished dispatch round's hand-back with the maintainer, in a fresh
  session — re-derive the state of every merge request the round produced, walk the open
  ends one at a time and carry out each disposition (follow-up issue, commit folded into a
  still-open MR, local fix, skill lesson, drop with reason), support the merges in the
  simulated order and re-simulate whenever an MR changes, watch the base branch after each
  merge, ask the codification question, then archive the round and point at the next one.
  Never merges and never spawns workers; every outward-facing action is confirmed first.
  Activates after maintainer-dispatch has handed back, when the user asks to handle the
  hand-back, work through the open ends, close out a round, or merge the round's MRs.
allowed-tools: ["Read", "Grep", "Glob", "Bash", "Write", "Edit", "mcp__claude_ai_gitlab__*", "mcp__claude_ai_github__*"]
metadata:
  requires: >-
    agentic-dev-knowledge
    maintainer-knowledge
    maintainer-dispatch
---

# Maintainer Closeout

The fourth step of the family: `maintainer-triage` → `maintainer-sync` →
`maintainer-dispatch` → **`maintainer-closeout`**. Dispatch ends with merge requests, a
hand-back and a list of open ends, and with its controls torn down. Closeout is what the
maintainer does with that hand-back — the part that feels like "just a few follow-ups" and
is in fact a sequence of outward-facing actions: issues filed, commits pushed to open
merge requests, merges, skill edits.

## Why it is its own session

Closeout starts in a **new** session. Two reasons, one of each tier (knowledge base §8a):

- **Mechanism.** The dispatching session tore its controls down in Phase 6, but still
  carries a dispatch's context: it is a session that knows how to resume workers and push
  to their branches, with nothing left to refuse a force-push. Dispatch's last notice says
  so, and it is not the maintainer's to waive.
- **Attention.** Closeout's inputs are all on disk — the hand-back, the rulings, the
  verification log, the ledger — and on the forge. A fresh session reads them cold, which
  is also the test that the hand-back is self-contained.

**If this session ran `maintainer-dispatch`, stop** and print, filled in:

```text
⚠  This session dispatched the round it is about to close out.

   Its controls were torn down at the end of the dispatch, and it still
   carries the workers' context. Closeout pushes to open merge requests;
   that belongs in a session that never held a dispatch.

→  Start a new session and run /maintainer-closeout there.
   Everything it needs is in <handback path>.
```

A session that merely *reads* the dispatch's files crosses no boundary — that is the normal
input (§8a, "authorship, not existence").

**Closeout needs no dispatch controls**, because it spawns no workers: every mutation is a
single action the maintainer approves before it runs. If a disposition turns out to need
real implementation work — more than a few lines, a new test, a fix round — it is not
closeout's to do. Record it as a one-item dispatch and hand it to `maintainer-dispatch` in
its own session, which installs and proves its controls as always.

---

## Setup

```text
read: skills/maintainer-knowledge/SKILL.md
read: the profile resolved per maintainer-knowledge §1 (project → user → bundled default)
read: .maintainer-work/README.md
read: .maintainer-work/handback-<date>.md
```

If there is no `handback-<date>.md` at the top level of `.maintainer-work/`, there is no round to close
out: stop before writing anything and ask what the maintainer meant (knowledge base §8b).

Read `rulings-<date>.md` and `verification-<date>.md` per item when an item needs them, not
end to end. The dispatch ledger (`internal/dispatch-<date>.jsonl`) names every worktree and
branch.

**In every phase, each time a topic closes,** re-read the `## User notes` of the hand-back and
of the slate, and take up what is there once nothing is left to settle in the conversation
(knowledge base §5b). Waiting for the maintainer to merge does not hold a note back. Re-read
the hand-back before each rewrite as well, and keep what the maintainer wrote in that section.

---

## Phase 0 — Re-derive the state (read-only)

The hand-back is a snapshot, and it may be days old. Before acting on any line of it,
re-derive from the forge and git, for every MR in its table:

- merged, open or closed; the head SHA, compared with the head the hand-back's merge
  simulation walked; the current pipeline and its status;
- the base branch's tip (`git ls-remote origin refs/heads/<base>`), compared with the base
  the round was cut from;
- anything new on each MR since the hand-back — commits, review comments, a changed
  description.

- **handoffs** a cloud-session worker published for work it could not do where it ran
  (`cloud-environment-knowledge`, *Handing work back from a session*): on GitLab a private
  project snippet linked from an MR note, read with `glab api
  "projects/:id/snippets/<id>/raw"`; on GitHub a PR comment, or a comment on the branch's
  head commit, whose first line is `<!-- claude-handoff -->`. Each handoff becomes an open
  end of its own in Phase 1, whether or not the hand-back lists it, and its outcome
  includes the cleanup the forge skill names (delete the snippet, mark the comment
  applied), confirmed first.

Report it as one short table: `Issue | MR | State | Head vs simulated | Pipeline | Changed
since hand-back | Handoffs`. Every difference is a finding, stated before anything else: a head that
moved puts that MR outside the merge simulation; a moved base means pipelines were green on
a stale base.

**A moved base can also have settled open ends.** Read what landed
(`git log <round base>..origin/<base>` and its `--stat`) against every open end before
presenting them in Phase 1. Another session may have fixed one in parallel, and the open end
then comes up as *drop, fixed by `<MR>`*, checked against the fix, not recommended from the
hand-back's stale text. On 2026-09-30 a parallel session merged an MR that
replaced the very launcher that one open end proposed a follow-up issue for.

Forge reads go through the tracker recipe (knowledge base §7). **Never read a CI/CD
variable's value to learn a deployment's state** — a deployed image tag stored as a
variable is in a secret store as far as the rules are concerned (global CLAUDE.md). Ask the
maintainer for the value, or read it from a place that is not a secret store.

---

## Phase 1 — Open ends, one at a time

Present the hand-back's open ends as numbered items, each with what it **is**, briefly, and
its recommended disposition, so the maintainer answers with one word each.
The maintainer may answer with a question instead ("explain", "don't get what the problem
is"). Answer those first, from re-derived facts, then ask for the disposition again. Do
not re-recommend from memory, and do not argue a recommendation the maintainer has already
declined.

Then carry out each disposition. **Each outward-facing action is confirmed before it runs,
and verified after it runs.**

| Disposition | What closeout does | Verified by |
| --- | --- | --- |
| **Follow-up issue** | Write the body to a scratch file with `Write` — current state, every term glossed, no hard wraps (global CLAUDE.md) — then create it with the JSON-payload form (`glab api "projects/:id/issues" --method POST -H "Content-Type: application/json" --input <json-file>`, `gitlab-knowledge` § *Sending a body*) | The stored body read back and compared with the file byte for byte; the link recorded in the hand-back |
| **Add to a pending MR** | Edit in that MR's worktree (from the ledger), or recreate one from `origin/<branch>` if it is gone. Commit signed with the message from a `Write`-written file (`git commit -S -F <file>`), push without force, update the MR description from its file as a JSON payload (`glab api "projects/:id/merge_requests/<iid>" --method PUT -H "Content-Type: application/json" --input <json-file>`) | New head signed; description read back; **merge simulation re-run** (Phase 2); the new pipeline polled to its end |
| **Fix now (local)** | Diagnose on the machine, then either do it or give the maintainer copy-paste commands in the OS-native shell, starting with checking out the base branch and pulling it | The maintainer's output, or a re-run of the failing command |
| **Fold into a skill or the knowledge base** | Edit the owning skill in its repository, working tree only; run that skill's tests | Tests green; commit and push asked for separately (global CLAUDE.md) |
| **Check after deploy** | Write the check into `.maintainer-work/README.md`'s *Carried over* table, with the stage and the behavioral test (§10, "prescribe the behavior, not a proxy") | Nothing to verify now; it is a reminder |
| **Drop** | Record the reason in the hand-back | — |

Three rules that come from real runs:

- **A question to a colleague does not wait for the merges.** A note that challenges an open
  MR's design, or points its author at a helper this round adds, can go out as soon as the
  maintainer approves it. Waiting only delays an answer the next round may need. Name a
  helper as arriving with its MR ("once `#<n>` has merged"), not as already on the base. On
  2026-10-09 the maintainer posted such a note on a colleague's PR before the round's merges,
  although the hand-back had scheduled it for after them.
- **Put a fold where the topic already is.** A registry line about the same change goes
  onto the MR that already edits that registry, not into a new MR: one reviewer context, no
  second conflict in the same file.
- **"Is it safe to merge X given what stage S runs?" is answered from the image, not from
  the version number.** Resolve the deployed tag (`<version>-<sha>-<pipeline>-<channel>`)
  to its commit and test ancestry: `git merge-base --is-ancestor <change> <sha>` for each
  change that matters, plus the migrations present at that commit. A `1.8.0-…-sand` build
  can predate half of 1.8.0; on 2026-09-29 exactly that made a downstream app's merge safe on
  preview that the version number alone said was not.

After each disposition, move that open end from the hand-back's `## Open ends` to its
`## Handled` (knowledge base §5b), reduced to its **outcome** (the issue link, the commit, the
reason), as state, not history (profile §3.1).

---

## Phase 2 — Merges

**Closeout never merges.** The maintainer merges, in the order the hand-back gives, with
both handles on every step (`#<issue> (!<mr>)`).

Before the first merge and after **every** change to an MR in the chain, re-run the
sequential merge simulation from `maintainer-dispatch` Phase 4 over the *current* heads, and
record the heads it walked in the hand-back. Report which step needs hands and the
classified resolution (append collision → keep both; semantic → the resolved value and its
check).

After each merge the maintainer reports:

1. fetch, confirm the MR merged and what the base branch's tip is now;
2. re-simulate the remaining MRs against the new tip;
3. watch the base branch's pipeline for that merge to its end. **A red base branch is
   priority zero** (profile §7.3): stop the merge sequence and diagnose it before anything
   else merges.

A branch that must be rebased to resolve a conflict needs a force-push. Closeout offers the
rebase with the exact resolution, and runs the force-push only on the maintainer's explicit
go for that branch (profile §6.3). Resolving in the forge's web editor is the alternative
that needs no force-push.

Issues the MRs close: check after each merge that they closed, and that a cross-project
reference closed nothing it should not (dispatch Phase 4).

---

## Phase 3 — Codification

Ask the codification question the profile ends every arc with (§7.9, §10): *anything worth
draining into the skills from this round?* Offer the candidates the round produced — the
hand-back's lesson-type open ends, and anything this closeout session learned — each routed
to its owner: a gotcha row in `maintainer-knowledge` §10, a line in a brief template, a
guard rule plus its test case, a project skill, or the project memory.

Edits to skills stay in the working tree, and the tests of whatever was touched are run
(`tests/test_guard.py`, `tests/test_report.py`, the frontmatter linter). Commit and push
are asked for separately.

---

## Phase 4 — Archive and the next round

When every item of the round is merged or deliberately dropped:

1. **Rewrite the hand-back to its outcome** — what merged where, which recommendations
   were not followed and what that cost, what stayed unverified (knowledge base §5b). Settle
   its user notes first; a note the maintainer defers moves to the slate's section.
2. **Move the round's top-level files into `.maintainer-work/archive/`**, all together:
   `dispatch-ready-`, `handback-`, `rulings-`, `verification-<date>.md`. Never delete them.
3. **Regenerate `.maintainer-work/README.md`**: what is current, what is carried over (deploy
   checks, release steps), and what the archived round was.
4. **Worktrees.** The round's worktrees under `.claude/worktrees/` are local state whose
   branches have merged. List them, and remove them on one batched confirmation. A worktree
   whose branch has not merged stays, unless it holds nothing but content-free changes
   (`git diff --ignore-cr-at-eol` prints nothing) and its branch is on the remote. Hand the
   removal to the maintainer as copy-paste commands in the OS-native shell, after showing
   that the changes are empty. Do not run it yourself: the auto-mode classifier refuses
   `git worktree remove --force` and `git stash drop` as irreversible local destruction,
   whatever the maintainer approved (observed 2026-10-09).
5. **Point at the next round.** If the slate has a wave that waited for these merges (a
   later round cut from the new base), recommend `maintainer-dispatch` in a new session,
   with the recommendation notice (§8a).

---

## Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| The hand-back's pipeline column says green, and the MR is red | A commit folded in during closeout started a new pipeline; the column describes the old head | Every commit closeout pushes updates that row to `PENDING (head <sha>)` until the new pipeline ends |
| `glab issue create` prints a `/-/work_items/<n>` URL | GitLab's work-items UI; the number is the issue iid | Link it as printed, or as `/-/issues/<n>`; both resolve |
| A body read back through `glab api … \| python` raises `UnicodeEncodeError` or shows mojibake | Piped stdin is decoded as cp1252 on Windows | Read `sys.stdin.buffer` and decode UTF-8 explicitly |
| Every `Bash` and `Edit` call fails with *"The server-side auto mode classifier gave no verdict"* | An outage of the harness's safety classifier, not of the tools | Retry once; continue with `Read` / `Grep`; come back when a later call gets a verdict (knowledge base §10) |
| The re-simulation fails with `expected commit type, but the object dereferences to tree type` on its second step | The chain fed the tree that `git merge-tree --write-tree` prints straight into the next merge; it merges commits only | Use the recipe from `maintainer-dispatch` Phase 4 as written: wrap each step's tree in `git commit-tree` with both parents before the next merge |
| The resolution taken "in marker order" puts a block under the wrong heading, although the simulation's markers showed the right order | A local `git merge` and `git merge-tree` draw the conflict hunks around different lines: in the simulation both sides were one bullet each, locally one side held a bullet plus the next section's heading and bullet (observed 2026-10-16) | Resolve by content, never by marker position: name the final order of the blocks ("rustls bullet, then `deleteUser` bullet, then `## Breaking changes`"), build it from the two sides explicitly, and check the result with `git diff origin/<base> -- <file>`, which must show only the MR's own lines |
| The maintainer resolves an append collision in GitLab's *Resolve conflicts* editor, and the kept blocks come out in the reverse of the merge order | The editor shows the MR's source branch above the target branch, the reverse of the markers a local merge of the branch into the base writes | Give the resolution as the final text in merge order ("`#<first>`'s bullet, then `#<second>`'s"), not as "ours first"; after the commit, read the file back on the new head: no markers, no doubled blank lines, and the diff against the base is only the MR's own files |
| The maintainer runs the `git stash drop stash@{0}` closeout gave them in PowerShell, sees no error, and the stash is still listed | PowerShell parses `@{0}` as an empty hashtable literal before git sees the argument, so git receives a different argument and drops nothing | Quote every stash reference closeout hands over: `git stash drop 'stash@{0}'`. Afterwards confirm with `git stash list` rather than trusting a silent exit (observed 2026-10-09) |
| A read-back through Git Bash fails with `FileNotFoundError` on a file the same command just wrote to `/tmp` | Git Bash maps `/tmp` to its own directory, and native Windows Python resolves `/tmp/…` to `C:\tmp\…`, which does not exist | Write read-back files to the session's scratchpad directory and pass its Windows path to Python (observed 2026-10-09) |
| A title created through the forge API is missing its apostrophe (`document's` stored as `documents`), and the body sent in the same call is intact | The JSON payload was built inline: a Python `-c` string inside a PowerShell argument, where the `''` meant as an escape for PowerShell reached Python as string concatenation. The body came from a file and was never quoted | Write the whole payload, title included, to a JSON file with `Write` and pass it with `--input`. Read the title back as well as the body; the byte-for-byte check covers only what it compares (observed 2026-10-09) |
| A lesson-type open end names a cause ("the guard refuses X"), and the fold built on it would change the wrong rule | The hand-back's lesson is the dispatching session's reading of a refusal, written down mid-round; nobody re-ran it | Reproduce it before folding: replay the refused command from the dispatch transcript against the current script. On 2026-10-15 "the guard refuses a shell variable in a `glab api` endpoint" was in fact a `2>/dev/null` read as a second endpoint |
| A next-in-order MR's pipeline is green but ran on an older base, and closeout recommends re-running it before the merge | With merged-results pipelines off (`merge_pipelines_enabled: false`), an MR pipeline is a branch pipeline on the MR's head commit. A re-run tests the same commit again, without what has landed on the base since (observed 2026-11-02) | Read the pipeline's `ref` and the project's `merge_pipelines_enabled` before recommending anything. The combined tree is tested by the base branch's pipeline after the merge, which closeout watches anyway, or by merging the base into the branch. Where the diff cannot change a test outcome and the simulation is clean, merge and watch the base |
| A colleague's release-preparation MR sits in the merge order, and merging it would cut the release before the slate's last wave | The hand-back lists every open MR that the round's merges interact with, but it does not compare them with the slate. A release-prep MR (version bump, dated changelog heading) or a release MR to the next branch ends the release whatever the slate still plans (observed 2026-11-02: merging two such MRs in order would have shipped the next minor release without the slate's last wave, which held a downstream consumer's only prerequisite) | In Phase 0, list open release-prep and release MRs and set them against the slate's remaining waves and their demanders. Ask the maintainer whether the release waits before presenting such an MR as the next merge |
| The maintainer asks whether a tool "is configured like" another project (e.g. Renovate emailing them) | The answer is in both projects' configs, not in how the tool usually behaves | Read both configs and compare the one setting that decides it (for Renovate emails: `assignees`, plus `assignAutomerge` for self-merging MRs) |
| A local fix runs a project script that the base branch replaced long ago, and the step after it fails (observed 2026-11-02: a `.bat` database launcher set `DATABASE_URL` only inside its own `cmd`, so the `sqlx migrate run` that followed in PowerShell found no database URL) | Closeout built the commands from the maintainer's checkout, which was on a feature branch six weeks behind the base. Its scripts and migrations were that branch's, not the base's | The commands start by checking out the base branch and pulling it: check `git status` and the current branch, then `git switch <base>` and `git pull --ff-only`. If the checkout holds uncommitted work or an unpushed branch, say so and let the maintainer choose before switching |

---

## Loop exit conditions

- ✅ Every open end has an outcome recorded in the hand-back; every user note is settled or
  deferred; every MR of the round is merged
  or deliberately dropped; the base branch is green; the round is archived and
  `.maintainer-work/README.md` regenerated; the next round, if any, is pointed at.
- ⏸ Some MRs are still unmerged because the maintainer is not ready: the hand-back states
  where each stands, and a later closeout session resumes from Phase 0.
- ❌ Invoked in the session that ran `maintainer-dispatch` → print the notice and stop.
- ❌ A red base branch after a merge → stop the merge sequence; diagnose first.
- ❌ A disposition needs implementation work beyond a few lines → hand it to
  `maintainer-dispatch` as a one-item round; closeout spawns no workers.
- ❌ The same failure three times (a push, an API call, a pipeline) → stop and report the
  mechanism.
