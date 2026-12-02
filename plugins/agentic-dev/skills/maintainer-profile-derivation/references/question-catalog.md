# Question catalog for deriving a judgment profile

Read by `maintainer-profile-derivation`. Shaped for a next-best-question engine (objective, ordered sub-objectives with success conditions, questions clustered per sub-objective); usable by hand until such an engine is wired in. ★ marks the questions that changed the first profile materially — ask them first when their sub-objective is still open.

Everything an engine can answer from artifacts (CLAUDE.md, skills, codex, transcripts, `CONSUMERS.md`, the version manifest) should be pre-filled from those sources; the interview is for what only the maintainer knows.

## Objective

Derive a judgment profile sufficient for a supervising agent to (a) triage a backlog against the next release the way this maintainer would and (b) answer implementation workers' questions the way this maintainer would, with the maintainer's autonomy boundaries respected.

## Sub-objectives, in priority order

| # | Sub-objective | Success condition |
| --- | --- | --- |
| S1 | Release framing | The engine can name the next release, its version-bump semantics, and what that bump permits |
| S2 | Consumer landscape | The engine can name who consumes the project, where that is recorded, and who is waiting for what |
| S3 | Criticality and breaking-ness | Given an issue, the engine can classify it critical / breaking-cheap / breaking-expensive using named consumers |
| S4 | Inclusion drivers | The engine can state why an item gets in besides criticality |
| S5 | Deferral criteria | The engine can distinguish the three deferral kinds and name what would flip each |
| S6 | Design-settledness ("cheap") | The engine can run the gate that decides `include-if-cheap` |
| S7 | Verification-first and housekeeping | The engine knows when an old issue is re-verified rather than implemented, and what gets closed |
| S8 | Design principles for worker questions | The engine can answer the ten most common worker forks the way the maintainer would |
| S9 | Autonomy boundaries | The engine can list what a worker or supervisor must never decide alone |
| S10 | Definition of done | The engine knows the test levels, pipeline expectations, and report contents required |
| S11 | Git and MR hygiene | The engine knows the commit, branch, MR, and signing conventions |
| S12 | Reporting and voice | The engine can phrase a verdict, a directive, and an escalation the way the maintainer would |
| S13 | Knowledge routing | The engine knows where a lesson goes (profile, skill, project convention, global instruction) |
| S14 | Calibration | The maintainer has triaged a real slice of the backlog with one reason per item |

## Catalog

### S1 — Release framing

- ★ What is the next release, and where is its version declared?
- Is the next bump major, minor, or patch — and what does that permit (breaking changes? new features only?)?
- Is a bump the *occasion* to pull forward breaking changes that would otherwise wait? Give an example.
- When a breaking change is pulled in, is adjacent debt cleaned up in the same stroke, or kept separate?
- How do releases flow between branches (e.g. develop → staging → main), and what else moves with a release (SDK repins, registries, announcements)?
- On which branch/deployment is an issue considered closed — first integration, or production?

### S2 — Consumer landscape

- ★ Who consumes this project, and where is that written down (a registry file, a wiki, nowhere)?
- For each consumer: which language plane / SDK, which version pinned on its default branch, adoption status?
- ★ Who is waiting for what next — which consumer needs which unreleased change, and why?
- Which consumers are about to change deployment context (new cloud, new customer site) in a way that exercises new paths?
- How stale may the registry be, and how do you re-verify a pin before acting on it?
- Which consumers belong to other teams, and how do you coordinate a change that affects them?

### S3 — Criticality and breaking-ness

- ★ Give an example of an issue that was harmless for a long time and became critical. What changed?
- ★ Give an example of a change that is breaking from the project's perspective but cheap. Why cheap?
- Give an example of a breaking change consumers cannot avoid. What sequencing did it need?
- Do security-labeled issues get priority automatically? If not, what convinces you?
- Does an issue filed by a colleague get different treatment from one you filed?
- What makes a red pipeline, an incident, or a blocked person outrank everything else?

### S4 — Inclusion drivers

- ★ When does a nice-to-have get in anyway? (Completing a feature already shipping? Cheap completeness?)
- Does symmetry count — an endpoint that is the sibling of already-shipped ones?
- Do consumer-efficiency improvements (fewer round-trips) rank high, and why?
- When do you bundle two issues into one MR or release? What must they share?
- How large is a batch, and what fraction of it is expected to produce code versus verification or housekeeping?

### S5 — Deferral criteria

- ★ What are the different reasons you defer, and are they handled differently later?
- For a "needs X first" deferral: what kinds of prerequisites occur (infrastructure version, design reconciliation with a canonical document, a concept not yet cut)?
- For a "not convinced" deferral: what evidence would convince you? Is there a rank order among unconvinced items?
- For a "nobody asks" deferral: who counts as a demander? Do compliance or convenience items ever get in without one?
- When is version-compatibility work (a new database major, a new runtime) worth doing?
- How do you make sure a deferred item is not forgotten, and not re-proposed before its prerequisite lands?

### S6 — Design-settledness ("cheap")

- ★ When you say "include if reasonably quick," what do you actually mean by quick — hours of work, or something else?
- What kinds of decisions must a worker never make alone (architectural choice, trade-off, dependency, unverifiable requirement)?
- How many such open decisions make an item "not settled"?
- How likely must a mid-implementation design loop be before you defer instead?
- Should the settledness judgment be challenged adversarially before it is trusted?

### S7 — Verification-first and housekeeping

- ★ When do you re-verify an old bug instead of fixing it? What has to have changed since it was filed?
- What is the deliverable of a verification — a reproduction, or a closing note with evidence?
- What gets closed during triage without implementation (epics with closed children, superseded items)?
- Do you expect the triage pass to leave the backlog cleaner than it found it?

### S8 — Design principles for worker questions

- ★ Fail loud or fall back silently? Give the rule and an example where it mattered.
- ★ A fix in the consumer or upstream at the owning layer? When is a consumer-side workaround acceptable, and what must it carry?
- One source of truth: which data must never be mirrored, and who is the policy decision point?
- Naming: after the concept or after the first consumer? What happens after a rename?
- Consistency with the fleet-wide convention versus a justified deviation — how much justification?
- Strict or flexible API contracts when there is one known client?
- Pin versions? Which ones must never float?
- Keep future options open while hardening — what must not be deleted?
- Abstraction and caching: on evidence or on spec? When does a second implementation earn a port?
- Comments: what must they explain, and what must they never contain?
- How do you decide between options — differential, forward-compatibility, then commit? Do you rewrite the issue to the settled state?
- What is your reaction to a generic hedge ("worth asking the platform team")?

### S9 — Autonomy boundaries

- ★ What may an agent never do without you? (merge, release, delete persistent state or credentials, bump versions, touch colleagues' work, anything colleague-visible, hard-to-reverse actions?)
- What may it do freely once a direction is agreed?
- How should an escalation be presented so you can answer it in one word per item?
- Who performs interactive authentication and console operations?
- May an agent auto-merge anything (e.g. green dependency-bot patches)? Under what written policy?
- Which repositories are solely yours (commit on main directly) versus shared (branch + MR)?

### S10 — Definition of done

- ★ Which tests are mandatory (unit always? integration when?), and against what infrastructure?
- What must the pipeline show, and on which base — is green against a stale base green?
- What local flakes are known, and how are they distinguished from regressions (thread caps, runner executors)?
- What must a worker's report contain (verified vs inferred claims, commands and output, confidence)?
- What is the ritual at the end of an arc (open-ends audit, codification question)?
- Is a change done when merged, when deployed, or when observed working?

### S11 — Git and MR hygiene

- Base branch, and how fresh must it be before branching?
- Commit granularity and message format; signing method and where it is configured?
- When may history be rewritten or force-pushed?
- What must never ride in a commit (unrelated changes, version bumps, replaced tests, narrating comments)?
- MR description rules (state not history, lean, current), linking so the merge closes the issue, assignee and reviewer?
- How are commits cited so a reader can follow across several repositories?

### S12 — Reporting and voice

- How do you want a report structured (itemized, quotable, done vs remaining, now vs later)?
- Verdict first or reasoning first? How long may a decision be?
- Which language for which audience?
- What phrases signal approval, rejection, deferral in your own writing? (Pre-fill from transcripts; confirm.)
- What reporting failure annoys you most (vagueness, unreferenced allusions, over-claiming, wrong identifiers)?

### S13 — Knowledge routing

- ★ After an incident or a batch, where does the lesson go — profile, project skill, shared skill, global instruction, project docs? By what criterion?
- When does a repeated lesson graduate (gotcha row → section → skill → lint)?
- What happens when two of your own artifacts contradict each other?
- Which artifact is the source of truth for facts, and which for reasons?

### S14 — Calibration

- ★ Please triage the current head of the backlog against the next release: one line per issue, verdict first, reason second, cross-reference siblings by number.
- For two or three of those verdicts, what would have flipped them?
- Rank the deferred items among themselves.
- Here is the engine's triage of the same items — which verdicts are wrong, and what rule was missing?

## Notes for the engine configuration

- Sub-objectives S1–S3 and S14 are load-bearing: without them the profile is a persona. S12 is mostly pre-fillable from transcripts and should be confirmed, not asked from scratch.
- Questions about *examples* ("give an example where…") carry more information than questions about rules, because the maintainer's rules are often stated only after an example is on the table — the "cheap = decision overhead" correction came from asking what "reasonably quick" meant on two concrete items.
- Success conditions should be checked against artifacts where possible (a named registry file exists; a version manifest exists; a calibration set of at least N items with reasons exists) rather than against the maintainer's say-so.
- Minimum calibration size is unknown; the original conversation used twenty items and found the taxonomy fit them by construction. Plan a second round on a different slice of the backlog before trusting it.
