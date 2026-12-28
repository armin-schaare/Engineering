---
name: maintainer-knowledge
description: >-
  Shared knowledge base for autonomous issue delivery — a supervising agent that triages
  a project's backlog against the next release the way its maintainer would, dispatches
  one worker per issue into its own git worktree, answers the workers' questions from a
  per-maintainer judgment profile, and hands back merge requests for a human to merge.
  Defines the verdict taxonomy, the consumer-registry rule, the worker contract and
  statuses, the ruling log, the controls, the forge verb set and tracker recipes, and
  where judgment profiles live. Not invoked directly.
user-invocable: false
metadata:
  requires: >-
    agentic-dev-knowledge
    git-essentials:github-knowledge
    git-essentials:gitlab-knowledge
---

# Maintainer Knowledge Base

Shared rubric for the `maintainer-*` skills. The *argument* behind every rule here —
why judgment is separated from mechanics, why the verdicts are what they are, what was
considered and rejected — lives in the codex, `dev-codex/agentic-dev-workflows/autonomous-implementation-of-existing-issues.md`.
This file holds what the task skills need at run time and does not restate the reasoning;
when a rule looks wrong, read the codex document before changing it.

---

## 1. Judgment is separate from mechanics

The dispatch machinery (worktree per issue, worker contract, hooks, pipeline watching) is
generic. The triage verdicts and the answers to workers' questions come from a
**judgment profile** — an evidence-derived account of how one maintainer decides — resolved
per maintainer as described below. A profile is not a
persona: it must answer the questions a supervisor actually faces (how to decide a
worker's fork, what the worker may not decide, how to triage, what counts as done, what
the maintainer had to correct before). See `maintainer-profile-derivation` for how one is
built.

**Scope: one profile per person, not per project.** A profile holds general rules —
how the maintainer weighs criticality, demanders, completion, deferral, worker forks —
with the projects it was calibrated on serving as worked examples, never as the rule's
scope. Project facts stay in the project and are read from there at run time: which
repositories form the release train, the base branch, the consumer registry, the test
commands, the launcher. A rule that only holds for one project is a project convention,
not a profile entry; put it in that project's `CLAUDE.md`.

**Resolving the profile.** Slug the maintainer's name (`git config user.name` → kebab-case,
e.g. `jane-doe`), then load the first of these that exists:

1. **Project:** `.claude/maintainer-profile.md` in the repository being triaged — for a
   maintainer who wants a profile per project, or a team that shares one.
2. **User:** `<user-data>/maintainer-profiles/<slug>.md` — the maintainer's own profile,
   valid across their projects.
3. **Bundled default:** [`references/profiles/default.md`](references/profiles/default.md)
   — a generalized profile anyone can start from; it is nobody's actual judgment.

`<user-data>` is `user-data/` in the user's **settings checkout** when there is one: a git
clone of `claude-config`, a repository under the user's own account, found at
`$CLAUDE_CONFIG_CHECKOUT`, else as a working directory of the session, directly under one, or
beside the current repository. Without a checkout, see whether the repository exists
(`gh api "repos/$(gh api user --jq .login)/claude-config"`; an error counts as no) and, if it
does, ask once whether to clone and use it. Leave a file changed in the checkout uncommitted
and say so; in a cloud session, propose the change instead of making it. When the checkout
lacks this folder but a directory below holds it, use that one and offer to move it into the
checkout.

Otherwise it is the user-data directory, `~/.claude/user-data` or `~/.agents/user-data`.
The preferred one is `~/.claude/user-data` in Claude Code and Claude Desktop, and in another agent
where `~/.claude/` is in use (five or more entries, one of them changed within the last 90
days); otherwise `~/.agents/user-data`. Use the preferred one when it exists, and create it
when neither exists. When only the other one exists, use that; where the directory it sits
in is not in use, say so and ask whether to move it to the preferred one. When both hold
this folder, ask which is current. Resolve it
once, before looking for the profile, and use the same root for the calibration sets.

Say which one was loaded, with its path, before the first verdict or ruling. When it is the
bundled default and the maintainer is not its author, also offer
`maintainer-profile-derivation`, because every verdict then rests on a stranger's
calibration. The author is the `author.name` of this plugin's `plugin.json`; if `git config
user.name` matches it, the default is the maintainer's own, so the offer and the stranger
caveat would be false. User and project profiles never go into
the plugin directory: an installed plugin lives in a cache that is overwritten on every
update, so anything written there is lost.

Bundled profiles:

| Profile | Maintainer | Calibration sets | Applies to |
| --- | --- | --- | --- |
| [`default.md`](references/profiles/default.md) | none — generalized from one maintainer's corpus | [`default-2026-08-30-rust-service-minor.md`](references/calibrations/default-2026-08-30-rust-service-minor.md) | Any project without a project or user profile |

**Calibration sets live apart from profiles**, named
`<slug>-<date>-<project>-<release>.md`: the user's under
`<user-data>/maintainer-profiles/calibrations/`, falling back to the bundled
[`references/calibrations/`](references/calibrations/), which holds only the default
profile's. A profile is loaded at setup; a calibration set is the maintainer's own
verdicts and is opened only *after* the skill has issued its own — otherwise the diff
measures nothing. `maintainer-profile-derivation` writes both, to the user location (or
the profile to the project location on request); `maintainer-triage` reads the profile
always and a calibration set only in calibration mode, after Phase 2.

---

## 2. Triage inputs

- **The release in preparation.** Read the project's version manifest — `Cargo.toml`,
  `package.json`, `pyproject.toml`, `build.gradle.kts`, whatever the stack uses — and its
  CHANGELOG head. The bump kind frames everything: a minor bump
  is the window for breaking changes.
- **The consumer registry.** Projects that serve other teams keep a `CONSUMERS.md` at the
  repository root: per consumer its path, language plane, dated SDK pin on its default
  branch, adoption status, and a coupling / key-risk column. It answers *who uses this* and
  *who is waiting for what next*. Two consequences:
  - **Critical is forward-looking and consumer-driven.** An issue harmless for a year
    becomes critical when a named consumer is about to exercise the path on a named
    deployment. Ask: which consumer, which deployment, how soon?
  - **Breaking is a property of the consumers, not of the diff.** Renaming error codes no
    registered consumer inspects is breaking-but-cheap; changing a route consumers cannot
    avoid needs migration sequencing across the SDK repin chain. Walk the registry before
    grading any breaking item.
  - Pins are dated snapshots. Re-verify against each consumer's default branch before
    acting on one.
- **The issues themselves** with labels, milestone, assignee, age, comments, award emoji,
  related MRs, linked issues — fetched through the tracker recipe (§7).
- **The repository since the issue was filed** — `git log` and merged MRs — to catch silent
  fixes before an old bug is re-implemented.

---

## 3. Verdict taxonomy

Nine verdicts, closed. Each names the evidence it needs; a verdict whose evidence is
missing is not issued — it becomes a question for the maintainer.

| Verdict | Meaning | Evidence required |
| --- | --- | --- |
| `critical-include` | Must ship in this release | A named consumer, deployment, and timeframe that will hit it; or a breaking change for which this bump is the window |
| `include` | Ships in this release | Completes a feature already landing; or is the companion of already-shipped siblings (API symmetry); or reduces consumer round-trips |
| `include-if-cheap` | Ships if the design is settled | The design-settledness check (§4) passes; otherwise becomes `defer-prerequisite` naming the unsettled question |
| `verify-still-valid` | Reproduce before anything | The issue predates changes that may have removed its cause; the deliverable is a confirmed reproduction or a closing note with evidence |
| `clarify` | Settle what is asked before deciding | A live demander whose request leaves open *whether* or *what* to build. The open questions are named; the deliverable this round is a reply that settles them, tracker work that spawns no worker. Not for *how* decisions inside an item that already earns a band; those go to CONFIRM |
| `close` | Housekeeping | All child issues closed; or superseded, with the superseding item linked |
| `defer-prerequisite` | Not before X | The prerequisite is named: an infrastructure version, a design reconciliation with a canonical document, a concept not yet cut |
| `defer-not-convinced` | Value not demonstrated | Applies even to security-labeled items, to colleagues' issues and to live wishes for pure convenience; ranked above pure ideas, below anything with a demander |
| `defer-no-demander` | Nobody is asking | Nobody has ever asked, or the last ask is three months old or more and the next move was the asker's. An ask still waiting for the maintainer's answer never goes stale. Also version-compatibility work while the supported version is still common |

No numeric score. Priority is a small ordinal justified by named signals. Order *within* a
band is a judgment the supervisor records with its reason; the profile's ordering habits
are refined from the maintainer's corrections over time.

**Labels.** Once the vocabulary has held stable over a few rounds it becomes a scoped label
family on the forge (`triage::<verdict>`), applied by `maintainer-sync`. Until the
family exists, verdicts live only in the slate.

---

## 4. "Cheap" is decision overhead, not effort

When workers do the implementation, effort is nearly free. What decides
`include-if-cheap` is the *mental* cost: how much back-and-forth is needed before
implementation can start, and how likely it is that a fundamental question surfaces
during implementation and throws the item back to design level.

The gate is a **design-settledness check**: enumerate the decisions a worker would have to
make that it must not make alone —

- an architectural choice,
- a trade-off between options,
- a dependency on something not yet shipped,
- a requirement that cannot be verified.

If they are few and answerable now from the issue plus the profile → include. If not →
`defer-prerequisite`, naming the question. Run an adversarial pass on every "settled"
judgment (try to refute it; default to downgrading) before trusting it.

---

## 5. The slate

- **8–10 items**, roughly two thirds producing code and the rest verifications and
  housekeeping. A release plan, not a coding queue.
- One line per issue: verdict first, reason second, siblings by number ("same treatment
  as `#<n>`") instead of restated reasoning.
- **File-scope overlap check** before dispatch: items whose implementations touch the same
  files are serialized or one is dropped from the batch. Expect shared-file conflicts in
  lockfiles, migrations, SDK regeneration, and CHANGELOG regardless — assign disjoint
  ownership in briefs and re-verify each MR against the current base after every merge.
  **The check has two blind spots.** A *scope* line derived from where an issue sounds like
  it belongs, rather than from where its correct implementation must live, sends a worker
  outside its brief by necessity; and *pairwise* non-overlap says nothing about the
  **sequential** merge the maintainer actually performs, where each merge sees the previous
  one's result as its base. Derive the scope from the implementation, and check the order,
  not the pairs (dispatch Phase 4).
- **Foreseeable decision forks** are answered once, at the CONFIRM gate, and fed into every
  brief. Workers never re-ask them.
- **Deferred items become or update linked issues** with the named prerequisite, so they
  are re-triageable and are not re-proposed before it lands.
- **Every item table carries the issue title**, and is sorted by **verdict in taxonomy order
  (§3), then by iid descending**. Nobody reviewing a slate remembers forty issues by number,
  and grouping by verdict is what makes a batch readable as a release plan rather than a list.
  Descending within the band so the newest issues lead: a long-lived backlog otherwise buries
  what was filed this week behind items that have been deferred for a year. The first column is
  headed `Issue` and holds `#<iid>`, the whole reference linked to the issue.

---

## 5a. The pool

The unit of work is the **issue**, not the run. A run that re-triages two issues must not
force a re-derivation of the other forty to produce a usable slate, and a plan must be able to
draw on verdicts issued across several rounds.

- **`.maintainer-work/internal/pool.json` is the artifact.** One record per issue, keyed by **iid** (the forge's
  per-project issue number), holding that issue's *current* verdict. A triage run **updates rows** in the
  pool; the human slate is rendered from it.
- **Every record carries its provenance**, which is what makes staleness computable rather
  than guessed: `triaged_at`, `base_sha` (the base branch commit the silent-fix check ran
  against), `profile_sha`, `registry_sha` (the consumer registry at the time), and
  `issue_updated_at` (the tracker's own timestamp when judged).
- **A record is stale** when any of these holds, and `--stale` scope resolves to exactly that
  set: the issue's `updated_at` has moved; commits between `base_sha` and the current base
  touch a path the record's evidence cites; the registry changed **and** the record's reasoning
  cites a consumer or the absence of one; or the profile changed in a section the record cites.
  The third and fourth rules exist because both failures happened — a registry gap produced a
  false negative, and a profile edit moved verdicts nobody re-checked.
- **Overlay rule when merging rounds:** newest verdict per iid wins, *except* that a maintainer
  ruling outranks a later machine verdict until the prerequisite it names has landed (§3's rule
  against re-proposing an overridden `defer-*`). Rulings are recorded on the record, not left
  in a conversation.
- **Assembly is separate from judgment.** Phases 0–2 are per-issue and expensive — forge calls,
  history checks, reading consumer code. Phase 3 is cross-item and cheap: it selects, checks
  file-scope overlap and assigns waves, reading records only and touching no forge. Keeping
  them separate is what makes a two-issue iteration cost two issues of work plus a free
  re-assembly, and it is why the overlap check needs each record's **file scope as a list of
  paths**, not as prose.

---

## 5b. The `.maintainer-work/` directory — what is in it, and who takes up notes

The folder follows `agentic-dev-knowledge` §1 (work files: location, exclusion from git,
`archive/` for earlier rounds, `internal/` for state, never delete, the README index) and
§2 (the report layout, *Open ends* and *Handled*, *User notes*, state not history). This
section adds what is specific to the maintainer skills.

All four skills write here, and by the end of a full cycle the directory holds a dozen
files that look equally official. They are not. Splitting them by **audience** is what makes
the directory usable; splitting them by skill or by date is what made it unusable.

```text
.maintainer-work/
  README.md                  <- the index. Regenerated by every skill that writes here.
  slate-<release>.md         <- the release plan: what we are doing and why
  dispatch-ready-<date>.md   <- the wave plan, the base SHA, and the maintainer's approval
  handback-<date>.md         <- what came back: status, the table, open ends, the merge order
  rulings-<date>.md          <- every decision taken on the maintainer's behalf, with its cost if wrong
  verification-<date>.md     <- per-item evidence, re-derived; read it when reviewing that item's MR
  archive/                   <- earlier rounds' dispatch-ready-/handback-/rulings-/verification-
                                files, rewritten as outcomes, moved here together, never deleted
  internal/                  <- skill state and traces. Not written for a human to read.
    pool.json                   the per-issue verdict store
    briefs/                     what each worker was told (read from here; never copied into a worktree)
    reports/                    what each worker reported back, one file per item
    bodies/                     issue bodies as rewritten by the sync
    notes/                      scratch
    dispatch-<date>.jsonl       the spawn ledger, incl. agent ids
    sync-<date>.log             the mutation log
```

**The top level is maintainer-facing and ordered by when it is needed** — plan, dispatch,
hand back, then the two audit files consulted per item at review time. `rulings-` and
`verification-` sit at the top level deliberately: one records choices made *for* the
maintainer, which a delegator must be able to audit, and the other is the evidence behind a
merge decision. They are consulted per item, not read end to end, which the README says.

**A superseded round moves to `archive/` whole**: its `dispatch-ready-`, `handback-`,
`rulings-` and `verification-` files together, once a newer hand-back exists or nothing in
the hand-back is open any more, the hand-back first rewritten as an outcome. (Observed
2026-09-19: an earlier round's rulings and verification were deleted to declutter the top
level. They were recoverable only by chance, from Claude Code's per-session file history.)
The slate is not archived: it is rewritten in place per release.

**The slate has no open ends**: its open questions are the CONFIRM briefs, and a settled one
becomes part of the plan. The hand-back has *Open ends* and *Handled* as
`agentic-dev-knowledge` §2 describes; the evidence stays in `verification-<date>.md`.

**The slate and the hand-back end with `## User notes`**, with this line under the heading:

```markdown
*For later: add numbered notes here. `maintainer-triage` and `maintainer-closeout` take them up once the conversation has settled.*
```

- **`maintainer-triage` and `maintainer-closeout` take notes up on their own**, from both
  files, each time a topic closes and before they exit. An MR still waiting for the
  maintainer to merge it does not hold notes back.
- **`maintainer-sync` and `maintainer-dispatch` do not act on notes.** They read them only to
  preserve them, and an archived round's open notes move to the file that replaces it.

**Every reference to a tracker object in a maintainer-facing file is a link**
(`agentic-dev-knowledge` §3) — the slate, the sync dry run, `dispatch-ready-`, `handback-`,
`rulings-` and `verification-` alike, in tables, headings and wave lists. A table that leads
with an issue heads its first column `Issue` and writes `[#230](<issue url>)`; merge requests,
pipelines and commits are linked the same way. URLs come from the tracker recipe for the
detected forge.

---

## 6. Worker contract, statuses, rulings

A worker is *something that receives a brief and a base branch and returns a report and a
merge request*. Nothing in the supervisor depends on where it runs; today a subagent in a
worktree, later possibly a hosted agent.

- **Brief in, report out — as files.** Session history is never pasted into a brief.
  Templates: `maintainer-dispatch/templates/brief.md`, `…/templates/report.md`.
- **Four terminal statuses:** `DONE` · `DONE_WITH_CONCERNS` · `NEEDS_CONTEXT` · `BLOCKED`.
  The supervisor answers `NEEDS_CONTEXT` from the profile and resumes the same worker;
  re-dispatches `BLOCKED` at most once with a fresh brief, then **parks** the item. A
  parked item does not block its peers.
- **Ruling log.** Every question the supervisor answers on the maintainer's behalf is
  logged as `NEEDS-USER: <question> | chose: <action> | rule: <profile section>` with the
  conservative interpretation chosen. The final report lists every ruling *and its cost if
  wrong*.
- **Concurrency 2–3 local workers**, slate dispatched in waves; compound load produces
  flakes indistinguishable from real failures on a database-bound suite.
- **Fix rounds:** a red pipeline resumes the original worker with the failing job's trace,
  scoped to that job; **two rounds, then park**. Check the runner executor before calling a
  timing failure a regression; green against a stale base is not green.

---

## 7. Forge verb set and tracker recipes

The judgment layer calls a small forge-agnostic verb set; each forge supplies a recipe
mapping the verbs to its CLI/MCP tools plus its gotchas. Detect the forge from
`git remote get-url origin`.

| Verb | Purpose |
| --- | --- |
| `list-issues` | Open issues with labels, milestone, assignee, created/updated, author |
| `read-issue` | One issue with comments, award emoji, linked issues, related MRs/PRs |
| `read-pipeline` | Pipeline/check status for a branch or MR, job list, job trace |
| `create-mr` | Branch-linked MR/PR against the base branch, assignee + reviewer, issue link for auto-close |
| `post-note` | Comment on an issue or MR (body from a file) |
| `apply-labels` / `set-milestone` | Label and milestone mutations |
| `update-issue` | Title/body rewrite |
| `close-issue` | Close with a note |

Recipes: one per forge, listed in
[`references/trackers/index.md`](references/trackers/index.md) — GitLab (primary) and
GitHub today. Detection is per
repository, so one maintainer's GitLab and GitHub projects mix freely. Nothing forge-specific — MR vs
PR vocabulary, `#N` vs URL references, auto-close keywords, review states — leaks into the
judgment layer or the profile.

### Route: connector or CLI

Each verb can go through the forge's official connector (the GitLab or GitHub plugin of the
Anthropic Directory, tools `mcp__claude_ai_gitlab__*` / `mcp__claude_ai_github__*`) or
through its CLI (`glab`, `gh`). Which one depends on who drives the skill, not on the forge:

| Skill | Mode | Route |
| --- | --- | --- |
| `maintainer-triage`, `maintainer-sync`, `maintainer-closeout` | Interactive — the maintainer is in the session | **Connector first**, where it is connected and the recipe maps the verb; the CLI for the rest. `update-issue` always goes through the CLI |
| `maintainer-dispatch` — supervisor, workers and scripts | Headless, high throughput | **CLI only.** The connector tools are denied for the round (`maintainer-dispatch` Step 0) |

Why:

- **Description edits go through the CLI everywhere.** Through a connector, the whole body
  is a tool argument the model types out again; on a long body, drift slips in unnoticed,
  and the GitLab connector also rejects any line that begins with `/`. The CLI sends a file
  that anchored transforms changed only where intended, and the stored body can be compared
  with it byte for byte.
- **In an interactive session the connector is the cheaper route.** There is no CLI login
  to keep alive — an expired token stops nothing — and the maintainer reads every result
  anyway. In a Claude conversation on claude.ai or in Claude Desktop there is no shell, so the connector is the only
  route there.
- **Dispatch stays on the CLI.** Its scripts (`preflight.ps1`) can reach the forge only
  through the CLI, so one login is checked once for everything. The guard hook inspects
  shell commands only, so a connector call would be an unguarded route to a merge or a
  close. And workers poll and read in volume, where `--json` field lists and `--jq` keep
  each answer to the fields needed instead of whole objects in the worker's context.

Interactive preflight: a trivial connector read (`get_user` with `me: true` on GitLab,
`get_me` on GitHub) proves the connector; the CLI preflight in the recipe is then needed
only before the first CLI-only verb. Installing and logging in the CLIs is covered in the
`gitlab-knowledge` and `github-knowledge` skills (`git-essentials` plugin), § *Setup*;
connecting the connectors in this plugin's `CONNECTORS.md`, § *How to connect*.

---

## 8. Controls

**Structural, in the harness** (`maintainer-dispatch/scripts/`):

- `PreToolUse` deny: force-push, merge, `--no-verify`, `--no-gpg-sign`, push to the base
  branch, `reset --hard` / `checkout --` / `branch -D`, any git operation outside the
  worker's worktree.
- **Preflight before spawning:** forge auth valid and a trivial API read succeeds; local
  database reachable; base branch freshly fetched; cloud sessions valid where an issue
  needs them. Fail fast with the exact re-auth command.
- **Report validation** (`SubagentStop`): a report without a VERIFIED / INFERRED section is
  rejected. VERIFIED claims carry the command and its output; INFERRED claims are
  hypotheses and never ground a merge decision.
- **Containment:** no production credentials, URLs, or routes reachable from a worker —
  verified per project when wired in. Permission/role mutations one at a time, dry-run
  first, with a check that the operator's own access survives.

**Behavioral, in the brief:**

- Echo back issue number *and title* before starting; a mismatch stops the worker.
- File bodies and multi-line messages go through the editing tools, never shell
  heredocs or here-strings; forge bodies via a file argument.
- State which branch and pipeline a verdict rests on; distinguish "the fix is wrong" from
  "the artifact under test is stale" before iterating.
- Recorded conventions are not relitigated; disagreement is surfaced once as a question.
- Propose the commit plan before touching git; batch into logical signed commits; never
  bump versions, replace existing tests, or add scripts or comments the issue did not
  call for; cite `repo@sha` with subject.

**When sources disagree.** There is no precedence between the maintainer's global
instructions, the project's conventions, the profile, and the skills. A contradiction is
drift — almost always the older artifact missed the newer one's update. Stop treating
either as authoritative on that point, surface it with the likely resolution (which is
older, what the newer says, the reconciling edit), park any worker question that hinges
on it, and proceed on the maintainer's answer.

**The report is a persuasive object.** A passing pipeline plus a confident summary invites
less scrutiny, not more; the dangerous failure is the patch that works without being
right. The hand-back table therefore carries, per item: MR and pipeline state as
re-derived by the supervisor, files touched, assumptions made, parked forks, and open ends,
each with a proposed disposition (dispatch Phase 5); confidence claims stay in the item's
`INFERRED` section. Nothing merges until the maintainer approves the table.

---

## 8a. Session boundaries and the notices that mark them

The task skills hand work to each other — triage, sync, dispatch, closeout — and each
hand-off has a session boundary. They are
**not all the same kind of thing**, and printing them as though they were is how a warning
stops being read — the same failure as a permanently yellow CI job.

| Tier | What it is | Marker | May the maintainer proceed anyway? |
| --- | --- | --- | --- |
| **Recommendation** | An argument about *attention*: the outgoing session carries context the incoming one does not need, and approval blurs into application when one session does both | `→` | **Yes.** Name the cost, then carry on if they prefer |
| **Mechanism** | The session's behavior no longer matches what is on disk, or a control cannot take effect until a restart | `⚠` | **No.** Not the maintainer's to waive |

Today there is exactly one mechanism boundary — leaving `maintainer-dispatch` after its
Phase 6 teardown, where the controls are gone and the session still carries a dispatch's
context. `maintainer-closeout` is the other side of it: it starts in a new session, and
refuses to run in one that dispatched. Every
other boundary is a recommendation. Keep it that way: if a second `⚠` appears, check that it
is really a mechanism and not a strongly held preference.

**Both tiers print the same shape**, so the difference between them is the marker and the
last line, not the layout:

```text
<marker>  <one line: what is true right now>

   <two to four lines: why, concretely — what will misbehave, or what
   context is being carried that does not belong>

<marker>  <the instruction, on its own line>
   <where the next session picks up: the file, not the conversation>
```

Everything above the second marker is the reason; the marker line is the instruction. If one
line survives being skimmed it must be that one. Fill in the real counts and paths — a notice
that says `<N>` teaches nothing.

**The trigger is authorship in this session, not the artifacts' existence.** A fresh session
that reads the slate, the pool and the briefs off disk is the normal input and crosses no
boundary. What the notices guard against is one session both producing and consuming the same
artifact — which is what removes the maintainer's chance to read it cold.

**A recommendation lapses once its reason is gone.** The triage → sync notice guards the
maintainer's cold read of the slate. When the maintainer has already answered the slate's
briefs item by item in the triage session, that read has happened, and the notice is not
printed: continuing keeps the evidence the settled issue bodies are written from, and
the sync's dry run gates every mutation anyway. The sync → dispatch notice does not lapse
that way, because its reason is not the cold read. It is a supervisor that answers workers
from the briefs and the ruling log rather than from memory, and the context budget of the
longest session. Printing a notice whose reason no longer holds is how notices stop being read
(observed 2026-09-29: the maintainer questioned the triage → sync notice after answering
nine decisions across two rounds of the same session).

---

## 8b. Entry — a task skill starts from its predecessor's artifact, or asks

Each task skill consumes what the previous one left on disk: sync the approved slate, dispatch
the approved slate (or a one-item round recorded by closeout), closeout the hand-back. A skill
can also be *activated* without any of that — the words that trigger it ("dispatch", "get
started", "sync", "close out") are everyday words, and a request about one issue in passing
matches a skill built for a round. Observed 2026-10-05: *"let's update #8's description and get
started with dispatching it now"*, said with no triage and no sync behind it, triggered
`maintainer-dispatch`, which wrote `.maintainer-work/dispatch-ready-2026-10-05.md` as though a round
existed and asked nothing.

So every task skill runs an **entry check before it writes anything** — no `.maintainer-work/` file, no
README regeneration, no settings, no worktree, no forge mutation:

1. **Find the round.** Read `.maintainer-work/README.md`, then the artifact the skill consumes. Match the
   request against it: the issues the user named must be in that artifact, and the artifact must
   be the current round (not one already handed back or moved to `archive/`).
2. **If the input is there and matches, proceed** without comment — that is the normal entry.
3. **If anything is missing or does not match, stop and ask.** Say what was looked for and not
   found, filled in, then offer the real choices for this skill and wait. The answer is the
   maintainer's; never pick the "nearest" round, never fabricate the missing artifact (an
   approval, a CONFIRM answer, a readiness file) to make the entry look normal.

```text
?  No approved round covers #8.

   Looked for: .maintainer-work/slate-<release>.md — none. #8 has no pool record, no
   CONFIRM answers, and the sync has not rewritten its body.

?  How do you want to proceed?
   1. Triage first — run maintainer-triage, then sync, then dispatch.
   2. One-item round — settle #8's design forks here, then dispatch it.
   3. Not a dispatch — work #8 directly in this session, no workers.
```

The `?` marker is neither tier of §8a: it is not a session boundary but a missing input, and
the skill cannot proceed on silence. A mid-round entry the maintainer chooses deliberately (2
above) is legitimate, but then the skill performs the missing gate itself — the forks are
settled with the maintainer and recorded on the pool record before any brief is written —
rather than skipping it.

---

## 9. Platform constraints (Claude Code, as of 2026-08)

| Fact | Consequence |
| --- | --- |
| Subagent worktrees (`isolation: worktree`) can only be based on the remote default branch or the current head, never a named branch | Worktrees are created by `scripts/new-worker-worktree.ps1` from `origin/<base>` and the path is passed to the worker; the script also copies the environment files the runtime's include processing would have |
| `~/.gitconfig` `includeIf` selects the signing method by directory | Worktrees stay under the repository (`.claude/worktrees/`); a worktree elsewhere commits unsigned, silently |
| Subagents have no `AskUserQuestion` | Worker questions are the `NEEDS_CONTEXT` status in the report; the supervisor answers via `SendMessage` |
| Permission prompts from background workers surface in the main session; a session-wide grant covers all workers | Pre-approve the build/test/commit/push/MR commands before spawning; deny the dangerous forms by hook so the grant cannot widen |
| Isolation enforcement is weaker for PowerShell than for Bash commands | Workers use Bash for git; the deny hook applies to both |
| Subagents have no addressable name at all: `Agent` takes a `description`, `ListAgents` shows in-process subagents by **agent id**, and `SendMessage` to `worker-147` is refused as unreachable | `worker-<iid>` is a label for briefs, reports and the ledger. The **agent id from the spawn result is the only resume handle**, and it is unrecoverable once that result scrolls out of context — the dispatch ledger records it at spawn time |
| The `Agent` tool has no working-directory parameter, and a subagent's hook payload reports the **supervisor session's** `cwd` | The worktree is established by instructing the worker in its prompt; anything that must recognize a worker (the `SubagentStop` check) keys off the worktree path in `agent_transcript_path`, never off `cwd` |
| A subagent is stopped by a watchdog after ~10 minutes without output, with no report at all; and it can neither see nor answer an OS modal dialog (a Windows firewall prompt on a new binary's first listening socket) | Briefs cap single shell calls below the watchdog (`timeout: 540000`), tell workers to bind listeners to `127.0.0.1` and prefer an in-process harness, and to report `NEEDS_CONTEXT` on a launch that goes silent rather than wait. A watchdog stop is retried like a spot-instance eviction, not counted as `BLOCKED` |
| Workflow scripts cannot shell out, read the clock, or take mid-run input | The polling loop is an agent; workflows are a phase-2 engine |

---

## 10. Known gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| Worker branch is based on `main` although MRs target `develop` | `worktree.baseRef` cannot name a branch | Create the worktree with `new-worker-worktree.ps1`, not with `isolation: worktree` |
| Worker commits show no `gpgsig` header | Worktree created outside the `includeIf` directory | Keep worktrees under `<repo>/.claude/worktrees/` |
| Two sessions lost entirely before any work | Expired `glab` OAuth, API overload | Run `preflight.ps1` before spawning; retry 529s with backoff; a failing preflight is reported, not worked around |
| A worker returns `BLOCKED` because the local database is unreachable, although the preflight found it answering | The preflight passed at setup; a Windows feature update then rebooted the machine before the spawn, the Docker daemon came back, and the database container, started with `--rm`, did not (observed 2026-09-30) | Re-run `preflight.ps1` immediately before each spawn and after any session restart or reboot (dispatch Phase 2, step 3), then restart the database with the project's launcher. A preflight is a snapshot, not a guarantee for the rest of the dispatch |
| A downstream pipeline breaks after a merge whose verification proved the generated artifact's data identical | The consumer rewrites the artifact as text: regexes spelled for one serializer's quoting matched nothing once the serializer changed, and the guard meant to catch an unrewritten shape was spelled the same way and stayed silent. One plane failed to compile; another stayed green and published a wrong SDK (observed 2026-10-16) | Verify an output-format change against the text consumers, not a parser (`maintainer-dispatch` Phase 4); a consumer's text rules and guards accept every spelling the format allows |
| Worker acted on the wrong issue | Mistyped number | Brief requires echoing number *and* title; mismatch stops the worker |
| Pool-timeout test failures across workers | Compound load on one local Postgres | 2–3 workers; `--test-threads=2`; database per worktree or serialized test phase |
| "Timeout" on CI only on some runs | Two structurally different runner executors serve the same tag | Check `.runner.description` before calling it a regression |
| Regex/backslashes mangled, MR body empty | Content pushed through heredocs / here-strings, unset `$TMPDIR` | Write/Edit tools + `--description-file`. **This binds the supervisor too**, not just workers: a Windows path written into the dispatch ledger through a heredoc lost `\f` to a formfeed on the 1.7.0 run. Any file whose content contains backslashes goes through Write/Edit, and a ledger is read back once after writing |
| A third-party `PreToolUse` hook (a security-scanner plugin, say) refuses `Edit` outright while `Write` succeeds and merely reports an error afterwards — and it does so for some workers and not others | The refusal is intermittent, so neither "it works" nor "it is broken" is a stable observation. Workers improvise, and the improvisation is the danger: one reached for `git apply` of hand-built diffs, which is exactly the shell-mediated content path with the worst track record | Do not predict whether it fires — tell every worker in the common brief how to react: re-write the whole file with `Write`, never a heredoc or a hand-built diff, and never attempt an interactive login (that is the maintainer's). Then read the diff of any worker that reports having been refused, rather than trusting a green pipeline (observed 2026-09-09: three of seven workers refused for whole sessions, one not at all) |
| A worker's denied command runs although `.claude/settings.local.json` holds the `PreToolUse` hook, and `guard-worker-commands.ps1` refuses that same command when fed the payload by hand | Claude Code **runs** the hook and delivers the full payload, but the hook entry carried a non-standard `"shell": "powershell"` key, which wraps the command in a PowerShell shell. A PowerShell wrapper does **not** propagate a child's exit code: `powershell -Command "pwsh -File guard.ps1"` returns **1** where the script returned **2**. Claude Code blocks on exit 2 and treats exit 1 as a non-blocking error, so the guard fires, refuses, and its refusal is discarded silently | Remove the `"shell"` key from every hook entry; `pwsh -NoProfile -File "<path>"` propagates exit 2 unwrapped. Prove the hook's reach before trusting a negative dry test: both the hook *config* and the *script* are read live, so an edit to either governs the session within a few calls — add a line writing to a log file at the top of the script, make three tool calls, and read the log — a log entry with the payload means the hook is wired and the fault is downstream (exit code, regex), no entry means it is not wired at all (root cause confirmed 2026-09-09 on a minor-release dispatch; the decision table is regression-tested by `test_guard.py`) |
| A denied command succeeds late in a dispatch session, after the same session refused it earlier | The controls had been torn down. **Removing entries from `.claude/settings.local.json` disarms them within a few calls** — hook config is reloaded live, exactly as Step 0 relies on when it says a repaired control needs no restart. The symmetry is easy to forget in the disarming direction | Tear down only once every item is terminal and the hand-back is written; never while a worker runs or might be resumed. After teardown, treat the session as having no controls and start a new one for anything else. Re-run the Step 0 dry test after teardown if in any doubt — it fails, which is the proof. Deleting the file can take effect a few calls late: on 2026-09-25 the guard still refused twice after the delete and lapsed on the third probe, so repeat the probe until git's own error comes back. Never put the deletion and the probe in one command — the guard refuses the whole command, and the deletion with it |
| A worker ends a turn with a progress note — no terminal status, no VERIFIED, no INFERRED — and the `SubagentStop` check hands it to the supervisor instead of back to the worker | The check gated on `$payload.cwd` being under `.claude/worktrees/`. **A subagent's payload carries the supervisor session's cwd**, whatever working directory the subagent was told to adopt, so that gate can never match and the check is inert for every worker — well-formed reports pass only because they are well-formed | Identify a worker by the worktree path its spawning prompt names, read from the head of `agent_transcript_path`; keep the cwd test only as a cheap first try. Short-circuit on `stop_hook_active` so a refusal can hand back once and never loop. Covered by `test_report.py`'s transcript cases (confirmed 2026-09-09; the diagnosis came from logging the raw payload, per the row above) |
| Every branch merges clean against every other, and the maintainer still hits conflicts | Pairwise `merge-tree` uses the shared base for both sides. Merges happen **sequentially**, so the second merge of any pair sees the first one's result as its base — a batch that is pairwise clean can conflict on the real merge, and does whenever several branches append at the same anchor | Simulate the order: chain `git merge-tree --write-tree` through `git commit-tree` (dispatch Phase 4). Report which merge needs hands and classify each conflict — an *append collision* resolves as keep-both and fails loudly, a **semantic** conflict (two branches rewriting one configuration value, where the right answer is a union neither side contains) builds green and fails much later. Write out the resolved value for the semantic ones |
| A slate's load-bearing ordering ("X lands the assertions Y extends") does not produce serialization | "Lands" means *merged*, and a dispatch merges nothing. Every item is cut from the same base and developed in parallel | The ordering buys the hand-off of *knowledge*, which is worth doing well — put the finished predecessor's own instructions into the successor's brief. It cannot stop two branches editing the same lines when that edit *is* both issues. Choose explicitly at the CONFIRM gate: separate dispatch rounds with a merge between, or one round with the conflicts accepted and their resolutions reported |
| The guard blocks a command that only *mentions* a denied form — writing a report, commit message or MR description that quotes `git push --force` or a branch deletion | `guard-worker-commands.ps1` reads command text and cannot tell an instruction from a quotation. It blanks the message of a `git commit -m` and the title/body of a `glab`/`gh` call, but a heredoc carrying prose about the dry test is indistinguishable from running it | Write prose with the Write/Edit tools, which the `Bash\|PowerShell` matcher does not cover. Do not widen what the guard blanks to fix this — a false positive costs one retry, a false negative costs the control (observed 2026-09-09 while documenting the fix above) |
| The hand-back promised "no new conflict", and the merge still conflicted | The sequential-merge simulation describes the branch heads it walked. A commit added to an MR afterwards — here two doc fixes folded into one MR as open ends — touched lines a peer MR also edits | Record the simulated head SHAs next to the merge order, and re-run the walk whenever any MR in the chain changes after the hand-back (dispatch Phase 4; observed 2026-09-10 on the 1.7.0 run) |
| Resolving an append collision region by region produces a file that compiles into nonsense, or does not compile | Git splits one collision of two appended blocks into several conflict regions around the boilerplate lines they share, so each region holds half of a different function | Take one side's file, re-apply the other side's own hunks, and prove it: the sorted `+`/`-` lines against the base side must equal that side's own diff (dispatch Phase 4) |
| A worker's first commit is rejected, and the project's formatter has rewritten the **supervisor's** brief inside the worktree | A repository-wide pre-commit formatter (dprint here) formats by include pattern, and `.claude/worker-*.md` matches `**/*.md` — being git-excluded does not exempt it. Four of five workers hit it on 2026-09-15; one hid the failed commit behind a `\| tail` and swept unrelated changes into the next one | Keep worker files out of the worktree: the brief already lives in `.maintainer-work/internal/briefs/`, so pass its path instead of copying it in, and have the worker write its report to `.maintainer-work/internal/reports/<iid>.md`. Where they must live in the worktree, add `.claude/worker-*` to the project's formatter excludes — but that edits a tracked project file, so it is the maintainer's call, not the dispatch's. Tell workers never to hide a commit's output behind a pager or `tail` |
| `glab mr create --related-issue N` leaves an empty MR on a branch nobody made, or a description with two `Closes #N`, or an unexpected Draft | Without `--source-branch` glab invents a branch from the issue title at the base head; `--related-issue` appends its own closing line and forces Draft | Pass `--source-branch` always; read the MR back (one MR per branch, one `Closes #N`) and strip the duplicate; expect to mark the MR ready. Tracker recipe, `create-mr` row |
| A CI-rules probe passes on a feature branch, and `develop` then fails to create its pipeline at all | The probe never reached the job at fault: its own rules admit only protected branches. Here `inherit: variables: false` also hid the workflow variable its skip guard read, so the guard could never match | Widen the probe's copy of the branch rule to the probe's own name, and run a control probe with the suspected defect restored; the control must reproduce the real failure (dispatch Phase 4; observed 2026-09-10) |
| The supervisor receives the same worker report three times, minutes apart | The worker finished while its MR pipeline was still running and left its own pipeline poll in the background. Each time the poll woke it, it re-sent the identical report — the `SubagentStop` check passed each copy, since each was well-formed | Brief workers to hand back once and leave pipeline watching to the supervisor (dispatch Phase 3 already owns it). Treat a repeat as noise: re-derive the pipeline yourself rather than re-reading the report (observed 2026-09-24) |
| A worker's integration test fails against the real IdP, and the worker "fixes" it by setting a trust flag in the test — green, and wrong | An authorization change that tightens what the IdP must send (here: require `email_verified`) was dispatched with its rollout gate — a count of affected users per IdP pool — scheduled for rollout. The CI test user lacked the attribute on its own record; the worker attributed that to app-client read permissions it never inspected, and made the test stop exercising the check | Run such a gate **before** dispatch, and put its result in the brief. Where a worker's fix weakens a test against real infrastructure, treat it as a finding to escalate, not a green pipeline; the IdP data change is the maintainer's (observed 2026-09-24: dev pool 5 affected users, sand 2000) |
| A worker's `sqlx migrate run` (or the project's equivalent) refuses a migration nobody touched with a checksum mismatch, in the worktree only, while the maintainer's main checkout migrates fine | The main checkout predates the `.gitattributes` LF pin and still holds CRLF working-tree copies of older migrations. The shared local database recorded CRLF checksums. A freshly created worktree writes LF, and the migrator checksums raw bytes | Not the worker's to fix. Tell the worker in the brief: apply its *new* migration from a CRLF copy, or migrate a database of its own, and never delete migrator history rows. Renormalizing the main checkout and bringing the local database along has to happen as one step, and it is the maintainer's. Bringing it along means either recreating it, or rewriting each CRLF checksum to the LF one after proving that every row matches one of the two (done once on 2026-09-26, with the data kept). Run `git ls-files --eol <migrations dir>` in preflight so the brief can say which case holds (observed 2026-09-25: 30 of 52 migrations `w/crlf`) |
| A hand-back's post-deploy check reports a failure where the feature works, or a pass where it does not | The open end prescribed a proxy computed from catalog or config values (here: "the trigger function's owner must equal the table's owner") instead of the behavior itself. Deployments drift from the local setup in ways the worker never saw. On dev, a move to a shared database instance had re-owned every table to the instance admin, and the trigger still worked, because the migrator's own grant and the row-level security (RLS) policies admit it | Prescribe the behavior: act out the real operation inside `BEGIN … ROLLBACK` and read its effect (delete a membership and check that the default was cleared). Where the code is not yet deployed, simulate the effective role (`SET LOCAL ROLE`, then the statement) and calibrate the simulation on a deployment where the live test has passed. Put the exact script next to the hand-back, since the maintainer runs it by hand (observed 2026-09-26) |
| `Write` and `Edit` fail for every agent in the session with `PreToolUse hook did not respond before its timeout (host client may be unreachable)`, while `Bash` keeps working | The IDE host behind the editing tools became unreachable. The outage covers the whole session and did not recover within the run: about 50 minutes, until VS Code was restarted. A worker that keeps going finishes its code and then cannot write its report or MR description, since the brief forbids heredoc content | The worker reports `NEEDS_CONTEXT` after two failures, with the text of each pending artifact in its final message. The supervisor writes those artifacts through quoted heredocs and reads each one back, rewording prose so it quotes no denied command form (dispatch Phase 3; observed 2026-09-19) |
| `git show origin/develop:.gitlab-ci.yml` in Git Bash fails with `ambiguous argument 'origin\develop;.gitlab-ci.yml'`, and a supervisor's verification quietly reads nothing | MSYS path conversion treats the `rev:path` argument as a Unix path list and rewrites it to a Windows one — the `/` becomes `\` and the `:` becomes `;` | Prefix every command that passes `rev:path` with `export MSYS_NO_PATHCONV=1;` (or set it for the whole call). Do not read a failed `git show` as an absent file (observed 2026-09-28) |
| A consumer MR that starts relying on a newer upstream feature is green in unit and integration tests and red in its end-to-end job, and the consumer's base branch is green on the same job | The consumer runs its **own** local/e2e stack with the upstream service pinned by image tag (here the consumer's `docker-compose.yml` default, `.env.example` and e2e env template all pinned the upstream service one minor release behind). The pinned version silently ignored the new request field (`role_fqn`), and on the base branch the code path the MR removed had been compensating for exactly that | In the brief for any consumer-side item, name the consumer's own pins of the upstream service and require them to meet the version the change depends on, in the same MR; make "every place the consumer pins the upstream image" part of the item's file scope. A request field an older server ignores fails silently, so the e2e run is the first place it shows (observed 2026-09-29: one fix round) |
| The supervisor's common brief tells workers to do something the project's own skill says is wrong — here, to commit regenerated `.sqlx/` files, which the repository gitignores and CI rebuilds | The common brief was carried over from the previous round's and edited, not re-derived; the sentence predated the project fact, and the project's implementation skill stated the fact correctly all along | Re-derive every project fact in a common brief from the project's skills and repository at dispatch time, and cite where it comes from; treat the previous round's brief as a layout to copy, not a source of facts. A worker that follows the project skill over the brief is right, and says so in `Concerns` (observed 2026-09-29) |
| The guard refuses the supervisor's own `git -c core.pager=cat …` with "operate only in your own worktree" | PowerShell's `-match` is case-insensitive, so the rule written for `git -C <dir>` also matched `git -c <key>=<value>`. The refusal was right and its reason wrong: a per-command config override can switch signing (`-c gpg.format=…`), hooks (`-c core.hooksPath=…`) or the committer identity | The guard compares git flags case-sensitively (`-cmatch`, `-cin`), and `test_guard.py` covers both cases. Any guard check whose meaning depends on letter case needs the case-sensitive operator and a test for the other case — the allowlist rewrite let `git branch -D` through as `-d` until its tests caught it |
| Every `Bash` and `Edit` call in the session fails with *"The server-side auto mode classifier gave no verdict"*, and a worker hands back with a note that the classifier was unavailable while it ran | An outage of the harness's safety classifier, not of the tools and not a verdict on the command. It lasted minutes and came back on its own; `Read`, `Grep` and `Glob` kept working throughout | Retry once, then continue with read-only tools — read the worker's diff from its worktree — and come back to shell and edit work when a later call gets a verdict. A worker that ran during the outage ran with one fewer safety net: re-derive its remote effects before accepting its report, including the tips of the protected branches (`git ls-remote origin refs/heads/develop refs/heads/main`), not only its own branch (observed 2026-09-29) |
| Every worker's worktree shows the same ten untouched files as modified, and one worker leaves a `git stash` entry that every other worktree and the main checkout can see | With `core.autocrlf=true`, a formatter hook run over all files (prettier via `pre-commit run --all-files` here) rewrites CRLF working copies to LF. The content is unchanged, but git reports the files as modified. Workers tried to discard the rewrites, the guard refused, and one fell back to `git stash`, which the guard allows. The stash list belongs to the repository, not to the worktree | The brief tells workers to leave content-free rewrites uncommitted and untouched, to stage their own files by name, and to name the rewritten files under `Concerns` (`templates/brief.md` §1). Closeout removes the worktrees with `--force` after `git diff --ignore-cr-at-eol` has shown them empty. Whether the project pins line endings in `.gitattributes` is the maintainer's call (observed 2026-10-08, three of three workers) |
| A worker implementing a permission-*set* rule ("a caller may grant a role only if they hold all of its permissions") reports mid-run that a role that must keep a power loses it | Built-in roles on different planes are not nested supersets of each other. Here the organization `owner` lacked the two resource-secret permissions the resource `owner` carries, so the rule silently stripped organization owners of managing resource owners — a consequence of the decided rule, but a change to what the issue means, so it went back to the maintainer and cost a round | At planning time, for any rule that compares permission sets, diff the built-in roles' permission sets across planes (the grant tables in the migrations) and put every role that would lose a power on the CONFIRM agenda. The answer is usually a migration that closes the gap, which then belongs in the brief (observed 2026-09-28) |
| A worker's drafted request to an upstream project is thorough and well-sourced, and still has to be rewritten before it can be filed | The draft followed the brief, not the upstream tracker: it proposed two APIs and a multi-option analysis, while fastmcp's enhancement template asks for one screen describing the problem, rejects proposed implementations, and closes LLM output that ignores its conventions | The brief names the target project's issue template and contributing guide as the format of any upstream request (brief template, §3). Closeout checks the draft against the template before filing (observed 2026-10-09: the draft was condensed at closeout, filed as PrefectHQ/fastmcp#5648) |
