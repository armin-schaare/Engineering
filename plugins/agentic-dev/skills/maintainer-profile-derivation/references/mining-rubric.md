# Mining rubric for transcript digests

Hand this to each mining agent together with one domain's digest files (a project group:
backend service, application, infrastructure, tooling, web). The agent reads every file in
full and reports findings in the categories below. Distinguish (a) durable preferences —
recurring, or stated as rules — from (b) one-off situational instructions; report (b) only
when it reveals a general pattern.

## Categories

1. **Architecture and design** — patterns favored or rejected: API design, error handling,
   module layout, abstractions, when to generalize vs keep specific, schema decisions,
   security posture.
2. **Code quality bar** — what gets nitpicked or corrected: naming, comments, duplication,
   dead code, formatting, doc style.
3. **Bug-fixing methodology** — root cause vs symptom, evidence standards, when a fix or a
   workaround is acceptable.
4. **Testing** — unit vs integration expectations, when tests are mandatory, structure.
5. **Git/MR workflow** — branching, commit granularity and messages, MR descriptions, CI
   expectations, review process.
6. **Triage and prioritization** — how they decide what is next; scope discipline
   (splitting, deferring, filing follow-ups); what makes something urgent.
7. **Decision-making style** — how trade-offs are resolved, risk tolerance, when they say
   no or later, what gets approved vs pushed back.
8. **Corrections given to the assistant** — recurring things they had to correct. The
   strongest signal for what an imitating agent must get right.
9. **Autonomy boundaries** — what they want to be consulted on vs decided silently.
10. **Communication and reporting style** — verbosity, structure, language per audience.

## Per finding

- The preference as a crisp actionable rule, phrased as an instruction to an agent
  imitating the maintainer.
- One or two short verbatim quotes with the session id.
- Recurrence: once / a few times / consistently.

Order by strength of evidence within each category. Close with a **voice** section: how
the maintainer phrases decisions and feedback — tone, directness, typical phrasings,
approval and rejection markers, how they quote and respond.

## Extraction script contract

`scripts/extract-user-messages.py <out-dir>` reads `~/.claude/projects/*/*.jsonl`, keeps
only `type: user` records whose content is human-typed text (drops tool results,
`isMeta`, system reminders, local-command noise, task notifications), truncates each
message at 4,000 characters, and writes one `<project>.md` digest per project with
messages grouped per session in chronological order. Roughly 0.5–1% of the transcript
volume survives, which is what makes whole-corpus mining affordable.
