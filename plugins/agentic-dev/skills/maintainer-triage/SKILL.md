---
name: maintainer-triage
description: >-
  Triage a project's open issues against the release in preparation the way its
  maintainer would — read-only. Loads the maintainer's judgment profile, builds an
  evidence pack per issue (tracker data, consumer registry, silent fixes since filing),
  issues one of nine verdicts with the evidence each requires, runs a refutation pass on
  the action-driving ones, and proposes a slate of the next 8–10 items with a file-scope
  overlap check and the decision forks the maintainer must answer before dispatch. In
  calibration mode, diffs its verdicts against the maintainer's own hand triage and
  reports which rules were missing. Never labels, closes, or rewrites anything — hands the
  slate to maintainer-sync and maintainer-dispatch. Activates when the user
  asks what to work on next, to triage the backlog, to plan the next release's issues, or
  to calibrate the judgment profile.
allowed-tools: ["Read", "Grep", "Glob", "Bash", "Write", "mcp__claude_ai_gitlab__*", "mcp__claude_ai_github__*"]
metadata:
  requires: >-
    agentic-dev-knowledge
    maintainer-knowledge
---

# Maintainer Triage

## Setup

Read the shared knowledge base, then the maintainer's profile:

```text
read: skills/maintainer-knowledge/SKILL.md
read: the profile resolved per maintainer-knowledge §1 (project → user → bundled default)
```

The verdict taxonomy (§3), the design-settledness check (§4), the consumer-registry rule
(§2) and the slate shape (§5) are defined there; this skill applies them and does not
restate them. Cite the profile section behind every verdict. Say which profile was loaded
(project, user, or the bundled default); on the default, offer
`maintainer-profile-derivation` before Phase 1, unless the maintainer is its author
(knowledge base §1).

**Do not open any calibration set — `<user-data>/maintainer-profiles/calibrations/` or the
bundled `references/calibrations/` — before Phase 2 is complete** —
in any mode. Those files hold the maintainer's own verdicts; reading them first turns a
calibration into a copy and a slate into a leak of their opinions into the evidence.

**This skill is read-only.** It writes only its own artifacts under `.maintainer-work/` in the
repository, kept out of git through the clone's `.git/info/exclude` rather than the shared
`.gitignore`, and never labels, closes, comments on, or
rewrites an issue. Those are `maintainer-sync`'s job, behind the maintainer's
approval of the slate.

---

## Input

- **Repository path** (default: the current working directory). The forge and project are
  detected from the remote URL; the tracker recipe is chosen accordingly.
- **Release** (optional): defaults to the version in the manifest. State it back.
- **Scope** (optional). Any of:
  - an issue range, label, milestone, or "head of the list" cap (default: all open issues; for
    a first run on a large backlog, offer the newest 25 and say so);
  - **`--scope <iids>`** — named issues only, e.g. `--scope 214,220`. Runs Phases 0–2 on those
    and updates only their pool records. This is the normal iteration once a pool exists;
  - **`--stale`** — resolves to the records the pool's staleness rules invalidate (knowledge
    base §5a). Prefer it over re-running everything: it is both cheaper and more honest, since
    it re-derives exactly what changed underneath.
- **Mode:** `slate` (default), `assemble` (Phase 3 only, over the existing pool — no forge
  calls, no judgment), or `calibration <file-or-profile-section>`.

A partial scope still produces a **complete** slate, because Phase 3 assembles from the whole
pool rather than from the run. Never hand a planner a slate built from a partial run.

Confirm before analyzing: the maintainer whose profile applies (from `git config
user.name`; ask if it differs), the release, and the forge.

---

## Prerequisites

- Forge CLI authenticated — run the tracker recipe's preflight first; on failure print the
  re-auth command and stop.
- The repository freshly fetched: `git fetch origin` — verdicts about "already fixed" are
  made against `origin/<base>`, never the checkout.
- `CONSUMERS.md` present if the project serves other teams; if absent, say so and note
  that consumer-driven criticality cannot be graded.

---

## Phase 0 — Frame the release

1. Read the version manifest and CHANGELOG head. Echo: *"Release in preparation: `<x.y.z>`,
   a `<minor|major|patch>` bump — breaking changes `<permitted|not permitted>`."*
2. Read `CONSUMERS.md` in full. Extract: each consumer, plane, pin, adoption status, and
   every "requires / waiting for" statement. This is the demander list.
3. Read the profile's release-framing and triage sections (in the bundled default and any
   profile derived from its shape: §7 and §22) and keep them open.

---

## Phase 1 — Evidence pack per issue

For each issue in scope, assemble (through the tracker recipe verbs):

- number, title, author, age, labels, milestone, assignee, last update
- body and comments (summarized; quote any explicit consumer or deadline)
- award emoji count, linked issues, related MRs (open or merged)
- **consumer touch:** which registry entries mention the surface the issue touches
  (grep `CONSUMERS.md` for endpoint, error code, SDK plane, feature name)
- **silent-fix check:** `git log origin/<base> --since=<issue created> --grep=<keywords>`
  and merged MRs referencing the issue — an old bug may already be gone
- **child issues:** for epics, whether every child is closed — **and whether anything else in
  scope belongs under the epic**, which decides between closing it and re-parenting it (Phase 2)
- **breaking-ness:** if the change is breaking from the project's view, which registered
  consumers exercise the affected surface (see knowledge base §2)

Do not skip the silent-fix and consumer-touch steps for old issues — they decide between
`verify-still-valid`, `close`, and implementation, and they are where the maintainer's own
triage found its surprises.

---

## Phase 2 — Verdict per issue

Apply the taxonomy. For every issue, produce:

```text
#<n> <verdict> — <one-line reason> [profile §x; evidence: <what from the pack>]
```

Rules that trip agents, from the calibration set:

- A security label earns nothing by itself; without a demonstrated exploit path or a
  demander it is `defer-not-convinced`, ranked above pure ideas.
- An old bug is never `include` without a confirmed reproduction — it is
  `verify-still-valid`.
- `include-if-cheap` requires the design-settledness check written out: list the
  decisions a worker would face; if more than a couple are unanswered from issue +
  profile, downgrade to `defer-prerequisite` and name the question.
- A companion of already-shipped endpoints, or a cheap completion of a feature already
  landing this release, is `include` even when nobody asked.
- An issue's author is a demander. `defer-no-demander` needs either no ask at all, or a
  last ask three months old or more in which the next move was the asker's. Say who would
  have to ask. An ask that waits for the maintainer's own answer never goes stale.
- A demander whose ask leaves open whether or what to build is `clarify`, not a deferral.
  Name the open questions; the reply that settles them goes on the slate as tracker-only
  work, and its substance becomes a CONFIRM item.
- `close` requires the two-source rule: never on a changelog line or a comment alone —
  confirm in the code or the merged MR that the cause is gone.
- **An umbrella whose children are all closed is only closable if the domain is actually
  finished.** Before issuing `close`, sweep the rest of the pool — not just this run's scope —
  for open work in the epic's domain. If any exists, the epic is its **parent**, not a
  candidate for closure: link the item under it, and close both in the same act when the child
  lands. Closing the epic and leaving the work loose discards the one structure that keeps the
  remaining scope visible on the tracker rather than only in a slate.

  Two traps here:

  - **A child issue's own claim about the epic is not evidence.** A child that declares itself
    new scope rather than part of the epic is asserting a structural decision that is the
    maintainer's to make. Judge the containment from the
    subject matter, then **fix the contradicting sentence in place** in the child's body when
    the issue is rewritten to its settled state (profile §3.1) — do not leave the two artifacts
    disagreeing.
  - **Re-parenting invalidates the close's own evidence.** "All children closed" stops being
    true the moment the new child is linked, so the verdict becomes a **gated** `close`,
    executed at the end of the child's wave, not now. Record it as two distinct sync
    actions — link now, close later — because the first is easy to lose when only the second
    is written down.

**Refutation pass.** For every `critical-include`, `include-if-cheap`, and `close`, spend
one paragraph trying to refute the verdict (wrong consumer? design fork hiding? fixed only
partially?). Default to downgrading when the refutation lands. Record what was refuted and
what survived.

---

## Phase 3 — Assemble the slate (from the pool, not from the run)

Runs over **every** record in the pool, including ones this run did not touch — otherwise a
two-issue iteration would silently produce a two-issue release plan. It reads records only and
makes no forge calls, so it is cheap enough to re-run after every iteration, and it can be
invoked on its own with `assemble`.

1. Select 8–10 items in this order: `critical-include`, `include`, surviving
   `include-if-cheap`, then `verify-still-valid`, `clarify` and `close` as the housekeeping share.
2. **File-scope overlap check:** for each code-producing item, list the modules it will
   touch (from the issue and a quick grep). Serialize or drop overlapping pairs; say which.
2a. **Assign waves under the concurrency cap.** A wave is a **dispatch batch, not a planning
   round** — the whole slate is approved at one gate, and waves only set the order and
   concurrency in which `maintainer-dispatch` spawns workers. Two constraints, and both bind:
   a wave may contain no pair that the overlap check serialized, **and** no more than the
   2–3 concurrent local workers of knowledge base §6. Count only code-producing items against
   the cap; `close`, `clarify` and `verify-still-valid` items are tracker or reproduction work and spawn
   no worker. An over-wide wave is not caught downstream — dispatch silently throttles it, so
   the plan then describes something other than what runs. Phase 4 fixes how the result is
   rendered.
3. **Decision forks:** for each code item, list the foreseeable forks a worker will hit
   (naming, error shape, migration expand/contract, SDK compatibility). Answer the ones
   the profile settles, citing the section; the rest become CONFIRM questions for the
   maintainer, each as a decision brief: what, why now, options, recommendation.
4. **Deferred items:** for each `defer-*`, the prerequisite or demander that would flip it,
   and whether a linked issue/comment should record it (proposal only — the sync applies it).
5. Order within bands and say why.

---

## Phase 4 — Output

Update the pool and write the human slate; show the second:

- **`.maintainer-work/internal/pool.json`** — the artifact (knowledge base §5a). One record per issue keyed by
  `iid`, **updated in place**: rows this run judged are replaced, rows it did not touch are
  left alone, and nothing is deleted. Each record holds
  `{ "iid", "title", "verdict", "reason", "profile_ref", "evidence": [...], "refuted",
  "consumers": [...], "forks": [...], "file_scope": [...], "slate", "wave", "flip" }` plus the
  provenance block `{ "triaged_at", "base_sha", "profile_sha", "registry_sha",
  "issue_updated_at" }`.

  `file_scope` is a **list of paths**, not prose — Phase 3's overlap check is computed from it,
  so a record without it cannot be assembled against. Every path in it must exist on the base
  (`git ls-tree -r --name-only origin/<base> -- <path>` prints something), found by grep for
  the symbols the change touches, not written from where the change sounds like it lives: a
  scope naming a directory that does not exist overlaps with nothing, so the check passes
  pairs it should have serialized. (Observed 2026-10-15: an issue's scope named
  `src/persistence/`; the code was in `src/db/` and `src/business_logic/persistence.rs`.) Record any maintainer ruling on the
  record itself; per §5a it outranks a later machine verdict until the prerequisite it names
  has landed.

  Append a `delta` block naming what this run changed: rows added, verdicts changed with their
  previous value, and rows that went stale but were not re-judged.

- **`.maintainer-work/slate-<release>.md`** (e.g. `slate-0.7.0.md`) — the human slate: release line,
  demander summary, the slate table, **the waves section**, the CONFIRM questions as numbered
  decision briefs the maintainer can answer one word each, the deferred list with flips, and the
  housekeeping list. One slate per release, named by the release it plans rather than by a date:
  the file is rewritten in place every round, so a date in its name would only say when the plan
  was started, and reads as a stale file once later rounds have rewritten it.

  **The waves section is mandatory**, directly under the slate table, and always has both
  halves — a one-line reminder of what a wave is (a dispatch batch, not a planning round: the
  slate is approved at one gate, and waves set the order and concurrency of worker spawning,
  capped per Phase 3 step 2a), then this table:

  ```text
  Wave | Workers | Tracker-only
  ```

  Workers are the code-producing iids; tracker-only holds the `close`, `clarify` and `verify-still-valid`
  items of that wave, which spawn no worker. Follow it with one short paragraph naming **which
  orderings are load-bearing and why** — the file each serialized chain contends on, and any
  generator or migration that must land before its dependents — plus the shared files (lockfile,
  CHANGELOG, SDK regeneration) handled by disjoint ownership rather than by serialization.

  A per-item `Wave` column alone does not carry this: it shows each item's number but not who
  runs beside it, so neither the concurrency nor the reason for the ordering is visible. The
  table is what makes the batch checkable against the cap at a glance.

  **Every item table** — the slate, the decision forks, the deferred list, the housekeeping
  list — carries the issue **title** and is sorted by **verdict in taxonomy order (§3), then iid
  descending** so the newest issues lead their band rather than being buried behind long-lived
  backlog items:

  ```text
  Issue | Title | Verdict | Reason | Profile § | Wave | Overlaps
  ```

  Nobody reviewing a slate remembers forty issues by number, and grouping by verdict is what
  makes the batch read as a release plan instead of a list.

  **The first column of every item table is headed `Issue` and holds the issue reference with its
  `#`, the whole reference being the link** — `[#230](https://gitlab.com/<group>/<project>/-/issues/230)`,
  built from the tracker recipe's issue URL for the detected forge. The decision-forks table
  follows the same pattern (`Issue | Fork | Settled by`), one row per fork, repeating the linked
  reference on each row. A slate is read in a browser or an editor preview, where a number the
  reader has to copy into a tracker search is a round trip per issue.

  **The slate is state, not history** (profile §3.1). It describes the plan as it stands now,
  in the present tense, as if it had always read that way. All change-narration is a defect:
  no "your ruling", no "I claimed X, which was wrong", no "withdrawn", no "answered this
  round", no per-round section headings. A verdict that moved is simply the verdict; a
  conclusion that was corrected is simply the current conclusion, stated without its
  predecessor. Rewrite the release's slate file in place across rounds rather than appending to it —
  the round's diff lives in the pool's `delta` block, which is where history belongs.

  The one exception is a **single compact section at the top**, after the release line, saying
  what changed since the last run: items delivered or closed, verdicts that moved, items added
  to or held from the slate, whether every CONFIRM is answered, and the standing "nothing has
  been changed on the forge". A moving backlog is normal, so keep it to a few bullets and never
  frame it as an event. Those two statements go **there and nowhere else** in the document.

  **Edits to the maintainer-facing skills stay out of the slate** — the profile, the knowledge
  base, this skill. They are the triage machinery's own business and the maintainer reviews them
  in their own repository. Edits to the *target project's* skills are part of the work the slate
  covers and belong in it, since they ship with the release.

  **The slate follows the report rules of `agentic-dev-knowledge`** where they apply to a plan:
every reference a link (§3), every time from the clock (§5), and the compact "what changed"
section at the top as the one exception to state, not history (§2).

**The slate ends with the `## User notes` section** (knowledge base §5b). Re-read the file
  before each rewrite, and keep what the maintainer wrote there.

Then stop. Say plainly: *nothing has been changed on the forge; approve the slate (or
answer the briefs) to proceed to `maintainer-sync` and `maintainer-dispatch`.*

Once the maintainer has answered the briefs, and again after each topic that follows, re-read
the `## User notes` of the slate and of a top-level hand-back, and take up what is there
(knowledge base §5b).

---

## Calibration mode (rollout Phase 0)

Given the maintainer's own hand triage — a calibration file resolved per
`maintainer-knowledge` §1 (`<user-data>/maintainer-profiles/calibrations/`, else the bundled
`references/calibrations/`, whose `default-2026-08-30-rust-service-minor.md` belongs to
the default profile) or a file the user names — run
Phases 0–2 on the same issues and the same release **without opening that file**, then
open it and diff. When no calibration file exists for the slice — the honest case for a
slice the profile's own examples already cover — run Phases 0–2 **first**, write the
verdicts, and only then ask the maintainer to triage the same slice by hand; their
answers become a new calibration file in `<user-data>/maintainer-profiles/calibrations/` and
the diff follows. A profile's §22 draws its worked examples from its first calibration
round, so re-running on that slice measures recall, not judgment; a fresh slice is what
Phase 0 needs. The bundled default's set describes a backlog you cannot open, so it serves
as a worked example of the method, never as a slice to re-run.

Diff table:

| # | Maintainer | Skill | Match | If not: missing rule or wrong evidence? |
| --- | --- | --- | --- | --- |

Report agreement count, every disagreement with a hypothesis (a rule the profile lacks, a
rule misapplied, evidence the skill did not fetch), and the proposed profile edit for
each. Do not edit the profile; the maintainer decides. Phase 0 exits when every item
agrees or every disagreement has a documented reason the profile was wrong.

---

## Session boundary — going to the sync

The slate is a proposal, and the gate after it is the maintainer reading it **cold**. A
session that both produced the slate and then applies it removes that gate: approval and
application become one continuous act, and the reader who approves is the one who just spent
an hour arguing themselves into it.

That gate exists to be passed once, not to be passed in a particular session. It **has been
passed** when the maintainer has engaged with the slate item by item in this session:
answered its CONFIRM briefs, overruled a verdict, or sent it back for another round.
Everything the sync then does is mechanical application of those answers, and the sync's own
dry run gates each mutation again, every close individually. A fresh session at that point
buys no cold read. It only discards the evidence the sync needs to write the issue bodies in
their settled state: the file and line citations, the consumer findings, the forks with their
answers.

So the notice depends on whether the gate has been passed:

- **Not yet passed**, meaning the slate has just been written and no brief has been answered
  in this session: print the notice below, a **recommendation**-tier notice (knowledge base
  §8a), filled in.
- **Passed:** print no boundary notice. Say in one line that every CONFIRM is answered and
  that the sync can follow here, and continue to `maintainer-sync` when the maintainer
  says so.

```text
→  Slate written: <N> items, <M> producing code. Nothing has been mutated.

   This session carries an evidence pack per issue and the reasoning behind
   every verdict. The sync needs only the approved slate — and if I apply it
   here, you never get to read it cold, which is what this gate is for.

→  Read .maintainer-work/slate-<release>.md, then start maintainer-sync in a new
   session. Say "continue" and I apply it here instead.
```

The trigger is **authorship in this session without the maintainer's item-by-item review**,
not the slate's existence: a fresh session reading the slate off disk is the sync's normal
input and crosses nothing. And the answer is the maintainer's — this is attention and gate
hygiene, never a mechanism.

This relaxation is specific to triage → sync. Sync → dispatch keeps its
recommendation whether or not the maintainer has engaged, for reasons that are not about a
cold read (`maintainer-sync`, *Session boundary*).

---

## Loop exit conditions

- ✅ Slate written, every verdict carrying its evidence and profile reference, CONFIRM
  briefs listed, nothing mutated on the forge.
- ✅ The sync boundary notice printed, with the slate path and the item counts filled in —
  or, when every CONFIRM was answered in this session, the one line saying the sync can
  follow here.
- ✅ Calibration: diff table produced with a hypothesis per disagreement.
- ✅ No open question left and `## User notes` re-read: every note is settled or deferred by
  the maintainer.
- ❌ No profile for the maintainer → stop; offer `maintainer-profile-derivation`.
- ❌ Forge preflight fails → stop with the re-auth command.
- ❌ Any verdict without its required evidence → it is a question, not a verdict; list it
  under CONFIRM instead of guessing.
- ❌ The same tracker call fails 3+ times → stop, explain, suggest manual intervention.
