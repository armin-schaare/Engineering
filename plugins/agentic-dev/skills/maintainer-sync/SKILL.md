---
name: maintainer-sync
description: >-
  Apply an approved triage slate to the forge, gated item by item — the only
  maintainer skill that applies the triage slate to issues (maintainer-closeout files
  follow-ups from a dispatch round's hand-back). Reads the approved selection from the triage
  pool (`.maintainer-work/internal/pool.json`) that maintainer-triage maintains, shows a dry-run
  table, then applies verdict labels (scoped
  triage::{verdict} family once it exists), milestones, prerequisite and demander notes on
  deferred items, rewrites issue bodies in place to the settled design,
  files follow-up issues, and closes housekeeping items — each close individually
  confirmed, each mutation logged. Activates only after the maintainer has approved a
  slate; never runs unprompted.
allowed-tools: ["Read", "Bash", "Write", "mcp__claude_ai_gitlab__*", "mcp__claude_ai_github__*"]
metadata:
  requires: >-
    maintainer-knowledge
    maintainer-triage
  suggests: >-
    maintainer-dispatch
---

# Maintainer Sync

## Session boundary

**Coming from triage — only when the slate has not been reviewed yet.** If this session also
ran `maintainer-triage` **and** the maintainer has not engaged with the slate item by item in
it (no CONFIRM answered, no verdict overruled), say so and recommend a fresh session before
applying anything; proceed here if the maintainer prefers. The cost then is that approval
and application blur into one continuous act: the maintainer never gets to read the slate
cold, which is the whole point of the gate between the two skills.

When the maintainer *has* answered the briefs in this session, that gate has been passed, and
no notice is printed (`maintainer-triage`, *Session boundary*). Continuing here is then the
better choice: the session holds the evidence the settled issue bodies are written from, and
the dry run below gates every mutation again.

**Going to dispatch — recommend a fresh session, but it is not a rule.** When the round
finishes, recommend starting `maintainer-dispatch` in a new session and say why: a sync
session carries the whole pool, the rewritten bodies and every note it posted, none of which
is dispatch input, and dispatch is a long-lived supervision loop that wants its attention on
worker reports. A fresh supervisor also has to answer workers' questions from the briefs,
the profile and the ruling log alone, which keeps every ruling traceable; a supervisor that
remembers the triage answers from memory, and the answer never reaches the log. This holds
even when the maintainer reviewed the slate in the triage session, which is why this
boundary, unlike the one coming from triage, does not lapse. It is still an argument about
attention and traceability, not a mechanism — dispatch installs its
own controls and proves them in the same session, so continuing here costs context, not
safety. Everything dispatch needs is on disk anyway — the slate, the pool with the CONFIRM
answers recorded on its records, the base branch — so the restart is cheap. Proceed here if
the maintainer prefers, naming the cost.

The trigger in both directions is **authorship in this session** (coming from triage, only
while the slate is still unreviewed), not the artifacts' existence: a fresh session reading `.maintainer-work/internal/pool.json` and the slate off disk is the normal
input, not a violation.

Both are **recommendation**-tier notices (knowledge base §8a) — an argument about attention,
never a mechanism, so the maintainer may spend it either way. Print them filled in.

Coming from triage, before applying anything:

```text
→  This session also ran the triage that produced the slate.

   It carries an evidence pack per issue; the sync needs only the approved
   slate. More importantly, approval and application blur into one act —
   you never get to read the slate cold, which is the point of this gate.

→  A fresh session is recommended. Say "continue" and I proceed here.
   .maintainer-work/slate-<release>.md is the whole input either way.
```

Going to dispatch, when the round finishes:

```text
→  The sync applied <N> mutations to <M> issues. Dispatch is next.

   This session carries the pool, the rewritten bodies and every note it
   posted — none of it dispatch input. Dispatch is a long-lived supervision
   loop that wants its attention on worker reports.

→  Start maintainer-dispatch in a new session. Say "continue" to run it here.
   Everything it needs is on disk: the slate, the pool with the CONFIRM
   answers on its records, and the base branch.
```

Dispatch installs and proves its own controls in whichever session it runs, so continuing
here costs context, not safety — that is exactly what keeps this a `→` and not a `⚠`.

---

## Setup

```text
read: skills/maintainer-knowledge/SKILL.md
```

Tracker recipe per the detected forge (knowledge base §7). This skill runs **only** on an
explicit request after `maintainer-triage` has produced a slate the maintainer has
approved — approval of the slate is not approval of every mutation; closes and body
rewrites are confirmed per item below.

---

## Input

Run the entry check first (knowledge base §8b): if there is no slate the maintainer approved,
or the issues the user named are not in it, write and mutate nothing — say what is missing and
ask whether to triage first or settle the items here.

- **The pool (`.maintainer-work/internal/pool.json`)** and the maintainer's approval message (which items, which
  CONFIRM answers). Apply only the records the approval names — the pool holds every issue ever
  triaged, not a batch, so an approved slate is a *selection over* it and never the whole file.
- Verdicts in the pool may come from different rounds. Before applying one, check its
  provenance (knowledge base §5a): a record whose `base_sha`, `registry_sha` or `profile_sha`
  has since moved is stale, and a stale verdict is re-triaged rather than applied. A maintainer
  ruling recorded on a record outranks a later machine verdict until its prerequisite lands.
- Whether the `triage::*` scoped label family exists on the project (`glab label list` /
  `gh label list`). If not, do not create it unprompted — labels are applied only once the
  taxonomy has held stable; propose creation and skip the label step otherwise.

---

## Phase 1 — Dry run

Build and show a table before touching anything:

| Issue | Action | Detail | Require per-item confirmation |
| --- | --- | --- | --- |
| [#219](https://gitlab.com/<group>/<project>/-/issues/219) | label | `triage::critical-include` | no |
| [#198](https://gitlab.com/<group>/<project>/-/issues/198) | note | prerequisite: Dependency-Track 4.8.0 + DT project/subproject concept | no |
| [#156](https://gitlab.com/<group>/<project>/-/issues/156) | close | all children closed — evidence: … | **yes** |
| [#147](https://gitlab.com/<group>/<project>/-/issues/147) | rewrite body | settled design folded in: behavior gains …, acceptance criterion … corrected | **yes** |

Every issue and merge/pull request reference is a link, the whole reference clickable, in the
forge's own notation (knowledge base §5b).

Pre-flight each item's current state (`read-issue`) — an issue closed or relabeled since
the slate was produced is skipped and reported, not overwritten.

---

## Phase 2 — Apply, in this order per item

1. **Labels and milestone** (`apply-labels`, `set-milestone`). Scoped labels replace
   their sibling automatically on GitLab; remove the previous one explicitly on GitHub.
2. **Notes on deferred items** (`post-note`, body from a file): one paragraph stating the
   verdict, the named prerequisite or missing demander, and what would flip it. State,
   not history — no "this was previously…". A `clarify` item gets the maintainer's reply
   from its answered CONFIRM item instead, posted as written and approved.
3. **Body rewrites** (`update-issue`), per-item confirmed: the issue must describe the
   *settled* design so workers and reviewers do not relitigate it. Fold each answered fork
   into the section it belongs to (problem, behavior or design, acceptance criteria) and
   write it in the present tense, as if the issue had always read that way. Add no dated
   `Decided` block or status section and no "settled, do not reassess" markers: a
   description states the current state, and the history of how it got there belongs in a
   comment, which the forge dates for you. Read the current body first; the rewrite is a merge, not a replacement:
   change the sentences a decision contradicts, and leave the rest as written.
   **Whose description it is decides whether it may be rewritten at all.** The
   maintainer's own issue is rewritten in place to its settled state, their earlier words
   included, because a description states the current state. Someone else's issue on a
   **public** repository is never rewritten: the settled design goes into a comment instead.
   On an internal repository, ask first and rewrite only on the maintainer's explicit say-so.
   Check the issue's author in the pre-flight, not from memory.
4. **Follow-up issues** for items the slate splits off, searched open *and* closed first,
   linked to their parent (`Refs #N`), assigned to the maintainer when they asked for it.
5. **Closes** (`close-issue`), per-item confirmed, always preceded by a note with the
   evidence (the merged MR, the commit, the superseding issue). Closing on a changelog
   line alone is forbidden.

Every mutation is appended to `.maintainer-work/internal/sync-<date>.log` as
`<timestamp> <verb> #<iid> <detail> <result-url>`.

---

## Loop exit conditions

- ✅ Every approved item applied or explicitly skipped with a reason; log written; the
  maintainer shown the final table with result URLs.
- ✅ Dispatch recommended in a fresh session, with the reason given; continued here only on
  the maintainer's say-so, with the cost named.
- ❌ Slate older than the issue's last update → skip that item, report it.
- ❌ A close or rewrite not individually confirmed → not performed.
- ❌ Label family absent → labels skipped, creation proposed, everything else applied.
- ❌ The same tracker call fails 3+ times → stop, explain, suggest manual intervention.
