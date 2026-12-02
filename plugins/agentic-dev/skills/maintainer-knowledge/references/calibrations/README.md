# Calibration sets

One file per **maintainer, project and release**, named
`<slug>-<date>-<project>-<release>.md` — the date being that of the first round.
Inside it, one section per calibration round, verbatim, plus the outcomes.

This directory holds only the calibration set of the bundled default profile
(`../profiles/default.md`). A maintainer's own sets live in
`<user-data>/maintainer-profiles/calibrations/`, beside their user profile, and resolve
before this directory (`maintainer-knowledge` §1). Never write one here: an installed
plugin lives in a cache that is overwritten on every update.

A round is one of two kinds and the file must say which, because they are not interchangeable:
an **independent hand triage** (the maintainer's own verdicts, issued without seeing the
skill's — ground truth in the strict sense), or **feedback on the skill's slate** (the skill
issued blind first and the maintainer corrected it — the steady-state operating mode). Outcomes
are appended in date order and may span several rounds, which is why they live beside the rounds
rather than in files of their own.

These files are the ground truth `maintainer-triage` diffs itself against in calibration
mode, and nothing else reads them. They live apart from the profiles so a profile can be
loaded at setup while the maintainer's verdicts stay unseen until the skill has issued its
own; the triage skill is forbidden from opening a calibrations directory before its
Phase 2. `maintainer-profile-derivation` writes a new file to the user location after
every calibration round (S14 of its interview).

A set may be temporarily absent while a calibration run is in progress on the slice it
covers — the profile's heuristics section stays de-numbered for the same reason, so the
run measures judgment rather than recall.
