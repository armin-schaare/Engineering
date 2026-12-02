# Calibration set: default profile — Rust backend service, minor release

Two hand-triage rounds against the same release, in one file because the calibration outcomes now
span both: the union run triaged slices A and B together and has no natural home in either half
alone.

The project is a Rust backend service consumed by other teams' apps, with generated client SDKs
that version and ship with it; the release is a minor bump. Issues are identified by slice and
position (`#A1` … `#A20`, `#B1` … `#B12`) and described by their subject, because the original
backlog is private. The verdicts, the maintainer's reasons and the diffs are kept as they were.

The two rounds are different **kinds** of ground truth and are not interchangeable:

- **Slice A** is an independent hand triage — the maintainer's own verdicts, issued without seeing
  the skill's. Ground truth in the strict sense.
- **Slice B** ran in the designed order instead: `maintainer-triage` issued its verdicts blind
  first, and the maintainer responded. The response is **feedback on the skill's slate** —
  corrections and confirmations per item — which is the workflow's steady-state operating mode.

Profile: [`../profiles/default.md`](../profiles/default.md) — its §22 holds the heuristics derived
from these rounds. `maintainer-triage` must **not** open this file before it has issued its own
verdicts (Phase 2); the diff is only meaningful if the skill's verdicts came from the profile and
the evidence pack alone.

---

## Slice A — independent hand triage, head of the backlog (2026-08-30)

Verdict first, one-line reason, siblings by number.

| Issue | Verdict | The maintainer's reason |
| --- | --- | --- |
| #A1 Client SDK collapses error bodies by an enumerated status-code list | **critical, include** | breaking, and we're bumping the minor version, so good occasion; potential opportunity to clean up odd "workarounds" in the Java/Kotlin generators |
| #A2 build: ship a cloud-provider SDK feature in the server image | **critical, include** | so far not critical (the service never made that provider's SDK calls in production), but this changes once two downstream apps use service-managed secrets *and* get deployed to that cloud — currently ongoing at customer sites |
| #A3 test(ci): `local-dev` feature never tested, only one of two prod guardrails asserted | **nice-to-have, include anyway** | not too expensive; finishes up a new feature already implemented otherwise and shipping anyway |
| #A4 SBOM upload rejects more than one SBOM — fix the CI template base, not the consumers | **defer** | needs infra work beforehand (a Dependency-Track upgrade) and conceptual refinement (how to use its projects/subprojects) that should be settled before implementation |
| #A5 HTTP-client major bump — TLS trust store and crypto provider change | **include or defer** | include only if reasonably quick; currently not critical, no vulnerabilities on the current major |
| #A6 Idea: type-enforced active-membership gate | **defer** | just an idea noted down; needs further reflection/refinement before committing |
| #A7 Security: harden pending-user INSERT (SECURITY DEFINER path) | **defer** | probably more important than #A6, but still not convinced we really need this |
| #A8 Security: SECURITY DEFINER helpers EXECUTE-able by PUBLIC (filed by a colleague) | **defer** | same as #A7 |
| #A9 Add an MCP server surface to the service | **defer** | would be nice at some point; design/refinement work needed on how to cut MCP tools/resources (not necessarily REST API 1:1); no must for the upcoming release |
| #A10 Server-side sorting of member/user query responses | **defer** | pure convenience |
| #A11 Audit trail for secret access | **defer** | data protection, will come into the picture at some point, but currently nobody urges us |
| #A12 Secret store integration and lifecycle (epic) | **close?** | all sub-issues seem closed, so this could simply be closed as well |
| #A13 Service should be faster for many resources (bug, months old) | **verify still valid** | several improvements since (e.g. avoiding multiple DB connections per request); the problem may have gone away |
| #A14 Include number of members when fetching organization(s) | **include if not too much effort/overhaul** | very useful to avoid excessive API calls on the consumer side |
| #A15 Postgres 18 compatibility | **defer** | Postgres 17 (already supported) is still very common |
| #A16 POST bulk-fetch profile endpoint for users | **include** | would be cool; companion of other bulk-fetch endpoints (resource members and permissions) already shipped |
| #A17 Frequent timeouts for the subscriptions request (old bug) | **verify still valid** | same reasoning as #A13 |
| #A18 API access auth for users and third-party services | **defer** | reconciliation with the design work in the service-to-service and programmatic API access wiki page necessary beforehand |
| #A19, #A20 (compliance/reporting items) | **defer** | same reasoning as #A11 |

Resulting batch for the release: three firm includes (#A1, #A2, #A16), one cheap completion
(#A3), two effort-conditional includes (#A5, #A14), two re-verifications (#A13, #A17), one
housekeeping close (#A12). That is ~9 items — consistent with the "next 8 to 10" target — of
which only about six produce code.

---

## Slice B — feedback on the skill's slate (2026-08-30)

The skill issued its verdicts blind first; this is the maintainer's response to that slate,
paraphrased only where the original named private repositories, products or customers.

> #B1: How do other bulk-fetch endpoints handle such situations (e.g. the resource-members bulk-fetch endpoint)? Should follow the same strategy instead of reinventing the wheel if applicable.
>
> #B2: Can't be closed IMO, the service-account issues only provide the prerequisites to some extent but not yet the full implementation and integration with the two downstream apps targeted here, delta analysis + rewrite is the next logical step here, so looks pretty much like what you meant with (b). Rewrite question: no content change, I only updated the link to the wiki page as the wiki had been reorganized.
>
> #B3: (a)
>
> #B4: Find and link to MR (or issue) by which this has been fixed.
>
> #B5: Demander check is nonsense here, this is more of a service-driven REST design consolidation motivation; not sure that all mentioned items are fully justified, so would say verify-still-valid and rewrite-to-what-makes-sense.
>
> #B6: Same here, consumers typically don't care about tech debt left behind in the service; would double check if still required or already superseded (not by asking, they don't answer, but by inspecting their code) and remove rather sooner than later if the second is the case.
>
> #B7: The customer this was for is off the table, would move that deeply into the backlog and only get back at it when any other customer asks for it.
>
> #B8: You need to follow up the complete chain: our CRUD library's MR depends on an upstream sqlx PR which has been superseded by another PR which has been merged, and we do need to check if there is an sqlx release that includes it, if we consume it in the CRUD library, and if we consume that library release in the service. So if there is an sqlx release that does include the merged PR, we should open a corresponding integration issue to switch the CRUD library to it and consume the resulting new library release in the service.
>
> #B9: Not convinced at all — user/admin/service — scope of endpoints may change over time (see a preconfiguration read shifting from public to authenticated just recently), and it would be much harder to handle such adjustments across split SDKs.
>
> #B10: This is used by the tests mainly, and could make sense if there are connection-to-transaction adaptations before using the read-only persistence layer all over the place.
>
> #B11: defer-no-demander correct, but "second live axum service in the group" not — the shared API-structure crate already exists and is used by the service. The demander would be a resumption of a sync service which is currently dormant.
>
> #B12: "A second persistence backend, or an in-memory test exposing a private field": not at all, this is more of a data-protection sort of issue (acceptance criterion 1 is load-bearing here actually), would say verify-if-still-valid and do it if so and not too much of an effort.

### Rules this round produced

All folded into the profile's §22:

1. Demander-test carve-outs: the project's own API-consistency/tech-debt items, and data-protection correctness of an already-served surface (§22.8).
2. Close only when the whole scope is gone; partial delivery → delta analysis + rewrite to the residue; closing notes link the fixing MR (§22.10).
3. Walk a prerequisite's MR/PR chain to the end — supersessions, merges, releases, consumption — before it counts as still-blocking (§22.6).
4. The endpoint family is the design authority: sibling behavior settles forks before they become CONFIRM questions (§22.4).
5. Consumer facts are verified by inspecting the consumer's code, never by asking (§22.2).

---

## Calibration outcomes

### 2026-08-30 — slice A, first blind run

Caveat recorded by the run itself: this slice overlaps the profile's §22 examples (de-numbered paraphrases), so part of the agreement measures recall. The fresh judgment calls are #A1 (filed the day before) and the #A8 finding (a migration in this release).

| # | Maintainer | Skill | Match | Hypothesis where they differ |
| --- | --- | --- | --- | --- |
| A1 | critical-include | include | ✗ band | Skill reasoned "SDK repo, no service code" and dropped a band. Missing rule: the release is the service's *release train* — the SDK version is the service version — so an item whose fix lives in the SDK repo is graded like a service item, and a breaking fix in a minor-bump window is critical (§22.1) |
| A2 | critical-include | critical-include | ✓ | |
| A3 | include | include | ✓ | |
| A4 | defer-prerequisite | defer-prerequisite | ✓ | |
| A5 | include-if-cheap | defer-prerequisite | ✓ resolved by evidence | The maintainer's verdict was conditional; the skill checked the package registry and found a needed dependency still alpha — the condition failed. Working as designed, not a profile gap |
| A6 | defer (idea, needs reflection) | defer-not-convinced | ✓ | |
| A7 | defer-not-convinced | defer-not-convinced | ✓ | |
| A8 | defer-not-convinced ("same as A7") | include-if-cheap | ✗ band | Skill found half the change already landed in the release (a migration dropped one of two symmetric halves) and applied "finish what is already shipping" (§22.3). Open ruling for the maintainer: does completion override an unconvinced stance when half has shipped? |
| A9 | defer-prerequisite | defer-prerequisite | ✓ | |
| A10 | defer (pure convenience) | defer-prerequisite | ✓ band, ✗ kind | Skill found a downstream app as a registered demander and named an unsettled contract. Missing rule: a *demander* counts only when waiting on the item for a release, not when they would merely like it — a wish keeps convenience at `defer-no-demander` (§22.8) |
| A11 | defer-no-demander | defer-no-demander | ✓ | |
| A12 | close | close | ✓ | |
| A13 | verify-still-valid | verify-still-valid | ✓ | |
| A14 | include-if-cheap | include-if-cheap | ✓ | |
| A15 | defer (PG17 still common) | defer-no-demander | ✓ | |
| A16 | include | include | ✓ | |
| A17 | verify-still-valid | verify-still-valid | ✓ | |
| A18 | defer-prerequisite | defer-prerequisite | ✓ | |
| A19 | defer-no-demander | defer-no-demander | ✓ | |
| A20 | defer-no-demander ("same as A11") | defer-prerequisite | ✓ band, ✗ kind | Skill found the logic shipped and only the REST cut undefined; the maintainer grouped it with the reporting items. Either kind defers; no rule change, note the evidence |

Result: 15 exact, 2 resolved or differing only in the deferral kind on evidence the maintainer did not have in hand, 1 kind difference exposing a missing rule (#A10), 2 band disagreements (#A1 missing rule; #A8 open ruling). Proposed profile edits: §22.1 release-train scope; §22.8 strict definition of *demander*.

**Later ruling:** the maintainer ruled in the skill's favor on #A8 — completion overrides an unconvinced stance when half of a symmetric change has already landed. That row is therefore superseded rather than wrong, and §22.3 records the ruling.

### 2026-08-30 — slice B

Of 20 items, 9 stood unchanged; the maintainer touched 11 — 4 verdict changes (#B2 close → verify-still-valid + rewrite; #B5 defer-not-convinced → verify-still-valid + rewrite; #B12 defer-no-demander → include-if-cheap; #B7 defer-prerequisite → defer-no-demander, deep backlog) and 7 evidence or reason corrections. The skill then verified every correction against code and forge history (bulk-fetch family tests, the fixing MR for #B4, the full sqlx chain to its consumed release, the downstream UUID call site) and updated the slate and planning queue accordingly.

### 2026-09-03 — slice A, second round (profile updated since)

Re-run of the same twenty issues after the profile absorbed the slice B rules. The skill text itself had not changed. Run blind through Phase 2 by a fresh agent with no access to this directory or the project's `.triage/`, then diffed.

Only six rows moved; the other fourteen agree in both runs.

| # | Maintainer | Run 1 (2026-08-30) | Run 2 (2026-09-03) | |
| --- | --- | --- | --- | --- |
| A10 | defer-no-demander | defer-prerequisite ✗ | defer-no-demander ✓ | **fixed** — §22.8's strict demander test |
| A20 | defer-no-demander | defer-prerequisite ✗ | defer-no-demander ✓ | **fixed** — §22.10's partial-delivery rule |
| A1 | critical-include | include ✗ | include-if-cheap ✗✗ | **regressed** a further band |
| A2 | critical-include | critical-include ✓ | include-if-cheap ✗✗ | **regressed** from an exact match |
| A14 | include-if-cheap | include-if-cheap ✓ | include ✗ | diverged upward on stronger evidence than the hand triage had |
| A8 | defer-not-convinced | include-if-cheap ✗ | include-if-cheap ✗ | superseded — see the ruling above |

**15 exact in both runs**; 16 in both against current ground truth. The headline did not move — the composition did. The two rules derived from slice B closed exactly the two gaps they were written for, and three new misses appeared, all through one rule and all in the same direction.

**§22.2 was over-applied.** "Verify consumer facts by reading the consumer's code" was being used to *demote* items whose case never rested on a consumer. On #A1 the maintainer's reason was a release-window argument that names no consumer at all. On #A2 the check came back empty only because `CONSUMERS.md` omitted five deployment-side repositories — Helm charts, Docker-Compose stacks and a cloud infra repo — so the run read a **registry gap as an absence of fact**.

Two fixes followed, and they are independent: the registry gained a **Deployment vehicles** section (the project's `CONSUMERS.md`), and the profile gained **§22.2b**, in the same round that produced this record.

### 2026-09-05 — union run, both slices plus newer issues, profile carrying §22.2b

First run over both slices at once (45 open issues), so that Phase 3's cross-item work — slate selection, file-scope overlap, waves — was done across all candidates rather than per slice.

Against slice A's hand triage: **15 exact, 16 counting #A8 as superseded** — the same headline for the third time, with the composition shifted again.

| # | Maintainer | Run 3 (2026-09-05) | |
| --- | --- | --- | --- |
| A2 | critical-include | **critical-include ✓** | recovered from run 2's two-band demotion |
| A14 | include-if-cheap | **include-if-cheap ✓** | recovered, and on better evidence: a per-organization `COUNT` on a list endpoint under RLS risks the very N+1 shape #A13 is about |
| A1 | critical-include | include ✗ | improved from two bands to one, but still short |
| A3 | include | include-if-cheap ✗ | **new miss** — downgraded on a CI-cost fork the maintainer waved through as "not too expensive" |
| A20 | defer-no-demander | defer-prerequisite ✗ | **new miss** — §22.6 fired where §22.10 had last round |

**Which clause of §22.2b actually did the work.** The *scope* half, not the coverage half. By this run the registry already carried the vehicles section, so the run had positive evidence that deployments to that cloud exist and cited three of them. What remained empty were two genuine negatives — no chart configures a secret store at all, and the named downstream driver has not begun adopting the SDK — and under the pre-guard reading those would have demoted the item again. §22.2b's first guard stopped them, because #A2's case is a shipping-matrix defect plus a release-window argument, not a consumer-driven one. The registry fix and the profile guard therefore did **different** jobs: the registry supplied what to find, the guard stopped the leftover absence from overriding a non-consumer argument.

Slice B churned hard — 12 of 16 verdict changes were there, as expected of records that predated both fixes. #B12 moved from `include-if-cheap` to `defer-not-convinced` on the finding that the masking is enforced by the DB view, and is now carried as a constraint on #A16's brief rather than as a standalone item.

**Two residual gaps, neither yet ruled on:**

1. **#A1 — §22.1 does not reach `critical`.** The maintainer's reason is pure release-window urgency ("breaking, and we're bumping the minor version, so good occasion"), naming no consumer. §22.1 as written justifies pulling such an item in, which the skill reads as `include`. Whether the window alone can make an item *critical* is unstated.
2. **#A3 — cost caution.** The skill downgrades on a CI-cost fork the maintainer treats as noise ("not too expensive"). §22.5 makes design-settledness the gate and says implementation effort is nearly irrelevant; it does not say how to weigh a *running-cost* fork.
