<!--
TEMPLATE — emitted by platform-service-integration-planning (primary trigger, alongside the
plan artifact) or instantiated by platform-service-integration-scaffold Phase 5 as the
idempotent fallback (only if planning wasn't used and no such ADR exists yet).
Save as: adr-{NNN}-subscriptions-on-platform-service.md in the project's ADR directory.
Replace placeholders: {NNN} {app} {YYYY-MM-DD} {trigger} {features} {plans} {model}
  {provisioning-process} {payment-provider} {billing-sync} {deploy step} {pending-invitees}
  ({features}             = the features the app gates on, e.g. myapp:export-models — PS feature FQNs)
  ({plans}                = the app's plans and their feature sets, e.g. myapp:free = [read-models])
  ({model}                = "seat-based" (subscriptions carry a seat limit) or "organization-wide"
                            (numSeats: null, every member has access))
  ({provisioning-process} = what creates and changes subscriptions, e.g. the Stripe webhook worker
                            or an ops script)
  ({payment-provider}     = where owners pay, e.g. Stripe Checkout, or the HubSpot backoffice)
  ({billing-sync}         = how an owner's renewal switch reaches the billing provider, e.g. "the
                            backend cancels at Stripe after the PS call; a nightly reconciler
                            compares getSubscriptions with Stripe")
  ({deploy step}          = the pipeline job that preconfigures the plans and features)
  ({pending-invitees}     = whether a pending invitee may hold a seat)
Set Status to Proposed until the migration ships. Translate to the project's ADR language if
it isn't English. Only relevant if the app sells plans, or gates features on what an
organization subscribed to. Keep "subscriptions" as the term: "licensing" at itemis also names
the older LMX-based machinery of the RCP/desktop tools, which this ADR is not about.
-->

# ADR-{NNN}: Subscriptions on the itemis Platform Service (plans, features, seats)

**Status:** Proposed
**Date:** {YYYY-MM-DD}
**Context:** {trigger — e.g. introducing paid plans, or a local plan/tier column to retire}

> **Scope note:** The Platform Service (PS) principles — the four objects, what the PS enforces
> versus what it only stores, the FQN naming conventions, preconfiguring plans and features,
> the subscription sync from billing, and the seat rules — live in the
> `platform-service-integration-knowledge` skill (§ *Subscriptions*). This ADR records
> **{app}'s** concrete realization.
>
> **Not LMX licensing.** This is the PS-driven subscription model of the web apps. It is
> unrelated to the LMX-based licensing of itemis's RCP/desktop tools; nothing here reads or
> issues LMX licenses.

---

## Context

{app} gates features ({features}) on what an organization has subscribed to. {Describe the
current handling, if any: a `plan`/`tier` column on the tenant, a hard-coded plan→feature table,
seat counts kept in the app's database, billing state mirrored locally.}

The PS already models this:

- **Features.** An instance-wide set of FQN-identified capabilities.
- **Plans.** An instance-wide set of named feature bundles.
- **Subscriptions.** One per organization and plan, carrying the organization's own terms:
  `num_seats`, `expiration_date`, and `active` (auto-renewal). The plan stays the same for everyone.
- **Seat assignments.** One per member and subscription, managed by the organization's owners.

The PS answers feature access per member: only subscriptions that have not expired count, and
under a seat limit only the member's unexpired seats (platform-service#281, #283). Seats and
expiry are set only by a sync from the billing system, on the app's service identity as owner of
the `{app}` namespace (#284); owners may switch renewal (#282). All four ship with PS 1.10.0.
{List the stages still below 1.10.0, which need the bridges below.} The PS does not check the seat
limit when a seat is assigned, accepts seats for non-members, and keeps a member's seats after the
member leaves.

---

## Decision

**Keep the subscription model in the PS, and fill the PS's enforcement gaps in exactly one app
module.**

1. **Plans and features are preconfigured at deploy time.** {app}'s features and plans ({plans})
   are declared in code under the `{app}:` namespace, following the FQN naming conventions, and
   synced onto each PS instance by a declarative script: `POST`, and on `409` `PATCH`. Features go
   first. The script validates the namespace, refuses to remove a feature from a plan without an
   explicit flag, and **never deletes a plan**. It runs in {deploy step}, under the B2-admin
   identity supplied for that run only.
2. **Subscriptions are synced from billing, on the service identity.** Owners buy through
   {payment-provider}; its confirmation reaches {provisioning-process}, which creates the
   subscription with the paid-for seats and period on {app}'s B2-service identity, registered as
   owner of the `{app}` namespace on each stage. {If no billing provider exists yet: a billing stub
   modeled on {payment-provider} stands in, and only its signed webhook writes.} It writes only
   terms taken from the billing record, never from a user request. It names organizations by id,
   stored on the billing record at checkout. {On a stage below PS 1.10.0: the PS takes only the admin plane, so {provisioning-process} runs separately with the
   B2-admin key, outside the web app and worker.} A cancellation is `active: false`, and the subscription runs until it
   expires; `removeSubscription` is ops clean-up only. Changing an existing
   subscription (seat count, expiry, renewal) is an `updateSubscription` call (PS ≥ 1.8.0),
   which keeps the seats; lowering the seat count below the assigned seats is refused, so the
   chosen seats are removed first. {On a stage below 1.8.0: a sync that snapshots the seats,
   deletes, creates and re-applies.} It fails loudly. A `409` on create means "already subscribed". Only `404` means "not
   subscribed".
3. **Seats are managed by organization owners, on their own token (B1).** {app}'s seat module
   fills the gaps before each write:
   - it checks membership, and that the member is a person;
   - it counts seats against `num_seats` (`null` = unlimited: every member has access, no seat
     needed);
   - pending invitees {pending-invitees};
   - an upgrade or downgrade moves the seat make-before-break;
   - removing a member releases their seats first.
4. **Owners switch renewal themselves, and {app} keeps billing in step.** "Cancel" and "resume"
   send `updateSubscription` with `active` alone, on the owner's token (platform-service#282);
   {app}'s owner role carries `pltf:organizations:manage-renewals`. The PS notifies nobody, so
   {billing-sync}. {On a stage below PS 1.10.0: the backend hands the switch to
   {provisioning-process}.}
5. **Feature access is {model}, and the PS answers it.**
   - **Where the answer comes from.** `getAvailableFeaturesWithDetails` on the user's token, which
     counts unexpired subscriptions and, under a seat limit, the member's unexpired seats.
     Plan→feature is never kept in an app table. `active` does not affect access.
   - **Bridge.** {On a stage below PS 1.10.0: the feature access module composes the
     same answer from subscriptions, seats and membership, behind `PS_ENFORCES_FEATURE_ACCESS`.}
   - **How it is resolved.** Once per session, cached next to the app role, and fail closed on a
     PS error.
   - **Features are not permissions.** Using a feature requires both the feature access check and
     the RBAC check.
6. **Every gap-filling check is marked** so it can be deleted once the PS enforces the rule itself
   (the bridges once every stage runs PS 1.10.0, platform-service#281–#284; #104 for the seat
   limit on assignment).

---

## Rationale

- **One source of truth for plan contents.** A plan changed at deploy time takes effect without an
  app release, and cannot disagree with a copy in the app.
- **The billing system stays the source of truth.** The PS mirrors its record, written by a sync on
  a least-privilege identity that reaches only the organizations that granted it; no admin
  credential is needed at runtime.
- **The workarounds are contained.** They live in one module, so retiring them is a deletion, not
  a hunt.

---

## Consequences

**Positive:** plans, subscriptions and seats are visible at the PS; plan changes need no app
release; the app runtime holds no admin credential.

**Accepted trade-offs / new dependencies:**

- **A plan change is instance-wide and immediate.** Removing a feature from a plan takes it away
  from every subscriber at their next check, so it is reviewed and announced like a breaking
  change.
- {Only while a stage runs PS < 1.8.0:} **changing a subscription briefly deletes all its seats**.
  The sync re-applies them, but a crash between the calls leaves the organization without its
  subscription until the next run. `updateSubscription` (PS 1.8.0) ends this trade-off.
- **The seat limit is best-effort.** Count-then-assign is not atomic across concurrent owners.
- **Renewal has two writers.** An owner's switch in {app} and a change at {payment-provider} can
  cross; {billing-sync} settles them, and until it runs the two sides may disagree on whether the
  subscription renews.
- **Feature access is cached per session**, so a downgrade takes effect within one access-token
  lifetime.

---

## References

- `platform-service-integration-knowledge` skill — § *Subscriptions*, and
  `references/plans-and-subscriptions.md`
- `platform-service-integration-scaffold` templates `platform-preconfigure-plans-and-features.ts`,
  `platform-feature-access.ts`, `platform-seat-assignments.ts`
- [platform-service#281](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/281) — expired subscriptions grant nothing (retires part of step 5's bridge)
- [platform-service#282](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/282) — owners switch renewal (retires step 4's bridge)
- [platform-service#283](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/283) — feature access honors seats (retires the rest of step 5's bridge)
- [platform-service#284](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/284) — a service identity syncs subscriptions (retires step 2's admin-plane bridge)
- [platform-service#104](https://gitlab.com/itemis/solutions/pltf/platform-service/-/issues/104) —
  seat-limit enforcement on assignment (retires step 3's limit check)
- [platform-service#234](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/234) — `updateSubscription`, shipped in PS 1.8.0 (retires the snapshot-and-reapply in step 2 once every stage runs it)
- {trigger reference — e.g. the MR/issue that prompted this decision}
