---
name: maintainer-profile-derivation
description: >-
  Derive a maintainer's judgment profile — the evidence-backed account of how they
  triage a backlog, decide implementation forks, delegate, and report — for use by
  maintainer-triage and maintainer-dispatch. Mines four sources (their typed
  messages across past Claude Code sessions, their codified skills, their codified
  arguments, and the Claude Code insights report) with a fixed rubric, then runs a
  calibration interview from a question catalog, ending with the maintainer triaging a
  real slice of their backlog by hand. Writes the profile and calibration sets to
  maintainer-profiles/ in the user-data directory, or the profile to the project's
  .claude/maintainer-profile.md on request — never into the plugin. Activates when a
  maintainer has no profile yet, when a profile needs a fresh calibration round, or when
  the user asks to derive or refresh a judgment profile — including phrasings like
  "interview me for my judgment profile", "run the maintainer interview", or "interview
  me so you can triage like me".
allowed-tools: ["Read", "Grep", "Glob", "Bash", "Write", "Agent", "AskUserQuestion"]
metadata:
  requires: >-
    maintainer-knowledge
    maintainer-triage
---

# Maintainer Profile Derivation

## Setup

```text
read: skills/maintainer-knowledge/SKILL.md
```

Section 1 there defines what a profile is for and where it lives; §3–§6 define the
vocabulary the profile must feed. The bundled default profile
([`default.md`](../maintainer-knowledge/references/profiles/default.md)) is the shape
reference — same part structure, same evidence discipline.

**What a profile is not.** A personality sketch, a tone guide, or a list of technologies.
A profile is only useful if it answers the questions a supervisor actually faces: how to
decide a worker's fork, what the worker may not decide, how to triage against a release,
what counts as done, what the maintainer had to correct before. A profile that cannot
answer those is a persona and will not survive its first batch.

---

## Input

- The maintainer (name → slug for the file; `git config user.name` by default).
- Access to their session transcripts (`~/.claude/projects/*/*.jsonl` on their machine),
  their skill repositories, their argument/design documents, and — if they have run it —
  the Claude Code insights report (`~/.claude/usage-data/report.html` plus `facets/`).
- Time with the maintainer for the calibration interview (S14 cannot be pre-filled).

---

## Phase 1 — Mine the four sources

Run the four in parallel where possible; each contributes what the others cannot.

1. **What they said.** Extract only human-typed messages from every transcript with
   [`scripts/extract-user-messages.py`](scripts/extract-user-messages.py) (skips tool
   results, system reminders, command noise; one digest per project). Group digests by
   domain and hand each group to a mining agent with the rubric in
   [`references/mining-rubric.md`](references/mining-rubric.md). Corrections the
   maintainer gave an assisting agent are the strongest signal; separate durable
   preferences from one-off instructions; keep verbatim quotes with session ids.
2. **What they codified as procedure.** Their skill library, read *across* skills: knowledge
   architecture, recurring technical values, process doctrine, review rubrics (severity
   scales, finding discipline), what is deliberately not checked. Abstract; do not
   summarize skill by skill.
3. **What they codified as argument.** Their design/decision documents: how they evaluate
   options (load-bearing constraint first, ranked criteria, rejected alternatives with
   comeback conditions), their agentic-workflow doctrine, their writing style for
   decisions.
4. **What was measured.** The insights report and facets: delegation style in numbers,
   friction categories, and — most valuable — the catalog of ways assisting agents failed
   and had to be corrected. Every one becomes a worker guardrail.

Pre-fill from these everything the interview would otherwise ask: release framing,
git/MR hygiene, reporting voice, knowledge routing. The interview is for what only the
maintainer knows.

---

## Phase 2 — Calibration interview

Use [`references/question-catalog.md`](references/question-catalog.md): one objective,
fourteen sub-objectives with success conditions, questions clustered per sub-objective,
★ on the ones that changed the first profile materially. Ask by information gain — a
sub-objective whose success condition is already met from Phase 1 is confirmed in one
question, not re-asked; an open one gets its ★ questions first. Prefer example questions
("give an example where…") over rule questions: the rule usually appears only after the
example is on the table.

**Interview protocol** (the intake-call discipline, not a survey):

- One question at a time. Wait for the answer, acknowledge it in one line, move on.
- At most **one** follow-up per question, and only when the answer is thin. Never two.
- Pre-filled answers are confirmed, not re-asked: *"Your skills/transcripts say X —
  confirm or adjust."* Detailed answers let you skip ahead; don't ask what you already
  know.
- Capture the maintainer's **own words** — the profile quotes them as evidence, so an
  answer paraphrased into generic prose loses exactly what makes it a profile. When an
  answer comes back generic ("clean code", "good tests"), that is the shallow-interview
  signal: return to an example question for the same sub-objective before moving on.
- The overlay rule from Phase 1 applies in the interview too: collect only what is
  *personal*. An answer that restates a project convention or a platform fact is
  recorded as a pointer to where that fact lives, never transcribed into the profile.

**S14 is mandatory and cannot be skipped:** the maintainer triages the head of their real
backlog by hand — verdict first, one-line reason, siblings by number — against the named
next release. Twenty items was enough once; the minimum is unknown, so plan a second
round on a different slice before trusting the profile.

The catalog is shaped for a next-best-question engine (objective → sub-objectives with
measurable success → scored question selection with a justification trail); until such an
engine is wired in, the skill plays that role by hand and says which sub-objective each
question serves.

---

## Phase 3 — Synthesize

Write the profile with the reference profile's part structure to the user location,
`<user-data>/maintainer-profiles/<slug>.md` (`<user-data>` as `maintainer-knowledge` §1 resolves it) — or, when the maintainer wants it per project
(or for a team that shares one), to that repository's `.claude/maintainer-profile.md`.
Ask which when it is not obvious. **Never write into the plugin directory**
(`maintainer-knowledge/references/`): an installed plugin lives in a cache that every
update overwrites, so a profile written there is silently lost. The resolution order that
reads these locations back is `maintainer-knowledge` §1.

- **Part I** (from what they said): identity and context; architecture and design
  principles; quality bar; bug-fixing methodology; testing and verification; git/MR
  workflow; triage and prioritization; decision-making style; autonomy boundaries;
  communication style; an operational per-issue template.
- **Part II** (from what they codified): how they evaluate options; knowledge
  architecture; agentic-pipeline doctrine; review rubric; process doctrine; tensions
  found inside their own corpus.
- **Part III** (measured): delegation pattern; agent failure modes as worker guardrails.
- **Part IV** (calibration): the heuristics derived from the hand triage and the verdict
  taxonomy mapping — **but not the verdicts themselves**. The hand triage goes verbatim
  into its own file, `<user-data>/maintainer-profiles/calibrations/<slug>-<date>-<project>-<release>.md`,
  which the profile links to. The two are separated so the triage skill can load the
  profile at setup and still issue its own verdicts before seeing the maintainer's.

Every rule states its evidence (quote + source, or "stated on the calibration round");
one-off instructions are excluded; contradictions inside the maintainer's corpus are
listed, not silently resolved. State, not history — the profile describes the maintainer
as they decide now.

---

## Phase 4 — Check (rollout Phase 0 of the workflow)

Hand the profile to `maintainer-triage` in calibration mode against the S14 slice.
Every disagreement must trace to a missing or misapplied rule; if it cannot, the profile
is a persona — go back to Phase 1 for the sub-objective concerned. Record the calibration
outcome at the end of the profile.

---

## The test

A good derivation, measured on its output rather than its effort:

1. Every sub-objective's success condition is met, or the profile records it as an open
   question — none silently skipped.
2. Every rule carries its evidence: a verbatim quote with a source, or "stated on the
   calibration round". A rule with no evidence is deleted, not kept on plausibility.
3. The profile contains the maintainer's own phrasings, not survey-speak. **Failure
   condition:** if a section reads like generic engineering-management prose ("values
   clean code", "prefers thorough testing"), the interview went too shallow there —
   return to Phase 2 with example questions before shipping.
4. The calibration set exists as its own file, with at least one round of twenty items.
5. Phase 4 ran: the triage skill reproduces the calibration verdicts, or every
   disagreement traces to a named missing rule.
6. Nothing project-specific is stated as a rule — spot-check five rules against a second
   project of the same maintainer and confirm they still make sense there.

## Loop exit conditions

- ✅ Profile written with all four parts, evidence per rule, and a calibration table; the
  triage skill reproduces the S14 verdicts or every disagreement is explained.
- ❌ No transcript or artifact access → Phase 1 is partial; say which sources are missing
  and mark the affected sub-objectives as interview-only.
- ❌ Maintainer declines S14 → stop; a profile without a calibration set is not shipped.
- ❌ The same sub-objective still open after its ★ questions → ask for an example rather
  than a rule; if still open, record it as an open question in the profile.
