# Plans, features, subscriptions and seats — API reference

The contract behind § *Subscriptions* in the knowledge base
([`../SKILL.md`](../SKILL.md)). That section says what to build and why. This file is the lookup
table: endpoints, SDK methods, authorization, error codes, and what happens to dependent data when
something is deleted.

Verified against the platform-service source at release **1.9.0** and the `/openapi.json`
contract of release **1.10.0**, and the TypeScript SDK `@itemis-solutions/platform-client-sdk@1.7.0`
(method names follow the operation ids). Entries marked **(#281)**, **(#282)**, **(#283)** or
**(#284)** describe behavior that platform-service
[#281](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/281),
[#282](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/282),
[#283](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/283) and
[#284](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/284) introduced in
1.10.0; *Through 1.9.0* notes say what older versions do. The knowledge base names the bridge for
a stage still below 1.10.0. Re-check the enforcement column of the knowledge-base table against
the PS version each stage runs.

---

## Object model

| Object | Key | Fields | Constraints |
| --- | --- | --- | --- |
| Feature | `fqn` | `name`, `description` | instance-wide |
| Plan | `fqn` | `name`, `description` (PS ≥ 1.10.0; empty until set), `feature_fqns` (a set) | instance-wide; many-to-many with features; no price, quota or seat field |
| Subscription | `id` (UUID) | `organization_id`, `plan_fqn`, `active` (required; the auto-renewal flag), `expiration_date?`, `num_seats?` | **unique `(organization_id, plan_fqn)`**; `num_seats`: `null` = unlimited; since 1.8.0 a negative value is refused (`422 INVALID_NUM_SEATS`), rows stored earlier with `-1` stay; `expiration_date`: `null` = never expires |
| Seat assignment | `(subscription_id, member_id)` | `expiration_date?` | `member_id` must be an existing **user**, not necessarily an org member; a member may hold seats in several subscriptions |

**FQN format.** At most 36 characters, matching `^[a-z0-9-]+(:[a-z0-9-]+)*$`. Anything else is
rejected with `422`. An FQN cannot be renamed; replacing one means creating the new FQN and
deleting the old one. The naming conventions (namespace, shape, what a plan or feature name
should and should not contain) are in the knowledge base, § *Naming plan and feature FQNs*.

**Timestamps.** `expiration_date` is stored without a timezone and serialized as RFC 3339 UTC.
The TypeScript SDK passes it through as a `string`.

**What "available" means.** A plan is *available* to a member in an organization when the
organization holds a subscription to it that has not expired (#281) and either the subscription has
`num_seats: null` or the member holds a seat in it that has not expired (#283, PS ≥ 1.10.0). A feature is
available when any available plan contains it. `active` is not considered: it only says whether the
subscription renews. The member must hold an active membership in the organization. A service
identity or admin token gets the organization-level answer: every plan of a subscription that has
not expired, seats not considered. *Through 1.9.0:* a plan is available to every member as soon as
the organization holds a subscription to it; neither expiry date nor seats are considered.

---

## Endpoints

The SDK groups operations by tag. All of these live in `FeaturesApi`, `PlansApi` and
`SubscriptionsApi`. `createSubscription` and `removeSubscription` are in `SubscriptionsApi` even
though their paths start with `/organizations`.

**Organization selection** on the user-plane reads and on the seat endpoints goes through the
`itemis-organization-id` / `itemis-organization-slug` **headers**. In the SDK these are the
`organizationId` / `organizationSlug` request fields.

- **Neither header set.** An end user falls back to their *default* organization; with none set,
  the call fails `404 NO_DEFAULT_ORGANIZATION_SET`. An admin caller gets
  `422 MISSING_ORGANIZATION_ID_OR_SLUG`.
- **Both headers set.** The call fails `422 AMBIGUOUS_ORGANIZATION`.
- **Caller is not a member.** A non-member sees the organization as `404`, not `403`: row-level
  security hides the organization row itself.
- **Feature and plan reads** also accept `resourceId`, which selects that resource's organization.

### Plan and feature definitions — `/preconfiguration/*` (admin plane for every write)

| Operation | SDK | Semantics | Errors |
| --- | --- | --- | --- |
| `GET /preconfiguration/features[/{fqn}]` | `getPreconfiguredFeatures`, `getPreconfiguredFeature` | Callable **with or without** a bearer token. An invalid token is refused, not downgraded to anonymous | `404 NO_SUCH_FEATURE` |
| `POST /preconfiguration/features` | `preconfigureFeature({ createFeatureRequest: { fqn, name, description } })` | **Create-only** → `201` | **`409 ALREADY_EXISTS`** |
| `PATCH /preconfiguration/features/{fqn}` | `updatePreconfiguredFeature({ featureFqn, updateFeatureRequest })` | `name?`, `description?` | `404` |
| `DELETE /preconfiguration/features/{fqn}` | `deletePreconfiguredFeature({ featureFqn })` | Silently drops the feature from every plan | `404`; a feature an account transaction references is blocked by a non-cascading FK (surfaces as a server error — unverified) |
| `GET /preconfiguration/plans[/{fqn}]` | `getPreconfiguredPlans`, `getPreconfiguredPlan` | Same as the feature reads | `404 NO_SUCH_PLAN` |
| `POST /preconfiguration/plans` | `preconfigurePlan({ createPlanRequest: { fqn, name, featureFqns, description? } })` (`description` PS ≥ 1.10.0, defaults to the empty string) | **Create-only** → `201` | **`409 ALREADY_EXISTS`**; `406 INVALID_FEATURE_SET` (unknown feature) |
| `PATCH /preconfiguration/plans/{fqn}` | `updatePreconfiguredPlan({ planFqn, updatePlanRequest: { name?, description?, featureFqns? } })` | `featureFqns` **replaces the whole set**, effective at once for every subscriber; an absent `description` stays | `404`; `406` |
| `DELETE /preconfiguration/plans/{fqn}` | `deletePreconfiguredPlan({ planFqn })` | **Cascade-deletes every subscription to the plan, and their seats.** No guard | `404` |

### Namespace owners — `/preconfiguration/namespaces/{namespace}` (admin plane, PS ≥ 1.10.0)

| Operation | SDK | Semantics | Errors |
| --- | --- | --- | --- |
| `PUT` | `registerNamespaceOwners({ namespace, registerNamespaceOwnersRequest: { serviceAccountSubjectIds } })` — a `Set<string>` in the TypeScript SDK (`uniqueItems`) | Makes those service accounts the namespace's owners, **replacing** the previous ones; `[]` leaves none. Allowed before any plan exists in the namespace | `422 INVALID_NAMESPACE` (not an FQN segment), `422 RESERVED_NAMESPACE` (`pltf`); `404 NO_SUCH_SERVICE_ACCOUNT`; `422 SUBJECT_IS_NOT_SERVICE_ACCOUNT` (a person's subject id) |
| `GET` | `getNamespaceOwners({ namespace })` | `.data` = `{ namespace, serviceAccountSubjectIds }` (an array, a `Set` once [platform-service#296](https://gitlab.com/itemis/solutions/pltf/platform-service/-/work_items/296) ships); an empty list when it has none | `422` as above |
| `DELETE` | `deleteNamespaceOwners({ namespace })` | Leaves it without owners: their future writes are refused, the subscriptions they wrote stay | `422` as above |

`namespace` is an FQN's first segment (`graphban` for `graphban:pro`). Owners are named by the
`sub` of the tokens they authenticate with, not by PS user id.

### Creating, changing and removing subscriptions — the service identity's sync, plus the owner's renewal switch

| Operation | SDK | Semantics | Errors |
| --- | --- | --- | --- |
| `POST /organizations/{idOrSlug}/subscriptions` | `createSubscription({ organizationIdOrSlug, createSubscriptionRequest: { planFqn, active, expirationDate?, numSeats? } })` | `201` + `SubscriptionResponse` | **`409 ALREADY_EXISTS`** (organization already subscribed to the plan); `404 NO_SUCH_PLAN` / `NO_SUCH_ORGANIZATION` / `NO_SUCH_ORGANIZATION_SLUG` |
| `DELETE /organizations/{idOrSlug}/subscriptions/{planFqn}` | `removeSubscription({ organizationIdOrSlug, planFqn })` | **Cascade-deletes the subscription's seats** | `404 NO_SUBSCRIPTION_FOR_PLAN` (also for an unknown org id) |
| `PATCH /organizations/{idOrSlug}/subscriptions/{planFqn}` (PS ≥ 1.8.0) | `updateSubscription({ organizationIdOrSlug, planFqn, updateSubscriptionRequest: { numSeats?, active?, expirationDate? } })` | `200` + `SubscriptionResponse`; in place, keeps `id` and seats; omitted field unchanged, explicit `null` clears `numSeats` / `expirationDate`; the plan cannot change | **`409 NUM_SEATS_BELOW_ASSIGNED_SEATS`** (both counts in its arguments, nothing changed); `422 INVALID_NUM_SEATS`; `404 NO_SUBSCRIPTION_FOR_PLAN` / `NO_SUCH_ORGANIZATION_SLUG` |

`createSubscription` also refuses a negative `numSeats` with `422 INVALID_NUM_SEATS` since 1.8.0.
Below 1.8.0 there is no update endpoint, and a change is delete + recreate.

**Who may call them.** `createSubscription`, `removeSubscription`, and an `updateSubscription`
that sets `numSeats` or `expirationDate`, are open to a service account that **owns the namespace
of the plan** (#284; § *Namespace owners* above). Such a caller may make them in **every**
organization, with no membership there, for the plans of its namespace only, naming an
organization it is not a member of by **id**, not by slug. Every other caller is refused
`createSubscription` and `removeSubscription` with `403 NAMESPACE_PERMISSION_DENIED` (arguments:
`plan_fqn`, `namespace`), user tokens included, where they got `403 ADMIN_ACCESS_REQUIRED` through
1.9.0; a human token never qualifies, whatever the registry says. No organization role grants
these calls — `service` included. The admin plane can make every call too; an admin token sent with
`itemis-on-behalf-of-user-id` is refused `403 ADMIN_ACCESS_REQUIRED`. *Through 1.9.0:* only the
admin plane can make these calls.

The renewal switch (#282) is the owners' write: a user holding `pltf:organizations:manage-renewals`
in the organization — the built-in `owner` does — may send `updateSubscription` with `active`
alone, either way. A user request carrying `numSeats` or `expirationDate`, `null` included, is
refused with `403 SUBSCRIPTION_FIELD_NOT_WRITABLE`; a user without the permission gets
`403 ORGANIZATION_PERMISSION_DENIED`; nothing changes in either case. *Through 1.9.0:* every user
token is refused.

### Subscription and feature reads — user plane (or admin)

| Operation | SDK | Authorization | Returns / errors |
| --- | --- | --- | --- |
| `GET /subscriptions` | `getSubscriptions({ organizationId })` | Any member (row-level security) | `SubscriptionResponse[]` — `{ id, organizationId, planFqn, numSeats?, active, expirationDate }`, expired subscriptions included (#281 leaves this list alone so they can be renewed): not an access check |
| `GET /subscriptions/{planFqn}` | `getSubscription({ planFqn, organizationId })` | Any member; a namespace owner for its own plans (#284) | `404 NO_SUBSCRIPTION_FOR_PLAN` / `NO_SUCH_PLAN` / `NO_SUCH_ORGANIZATION`. A namespace owner outside its memberships gets `NO_SUBSCRIPTION_FOR_PLAN` for anything it cannot read, whatever the organization id |
| `GET /plans/details` | `getAvailablePlansWithDetails({ organizationId })` | Any member | `PlanResponse[]` — `{ fqn, name, description, featureFqns }` (`description` PS ≥ 1.10.0) for the plans *available* to the caller (§ *Object model*) |
| `GET /plans/{planFqn}/details` | `getAvailablePlanWithDetails({ planFqn, organizationId })` | Any member | `404 NO_SUBSCRIPTION_FOR_PLAN` / `NO_SUCH_PLAN` |
| `GET /features/details` | `getAvailableFeaturesWithDetails({ organizationId })` | Any member | `FeatureResponse[]` — union over the plans available to the caller |
| `GET /features/{featureFqn}/details` | `getAvailableFeatureWithDetails({ featureFqn, organizationId })` | Any member | `200`, or **`403 FEATURE_NOT_AVAILABLE`** — also for an FQN that does not exist |

The four availability reads answer for the **calling member** (#283, PS ≥ 1.10.0): expired
subscriptions, missing seats and expired seats count as "not available" — `404
NO_SUBSCRIPTION_FOR_PLAN` for a plan, `403 FEATURE_NOT_AVAILABLE` for a feature. A B2-service
caller or admin token gets the organization-level union: every plan and feature of a subscription
that has not expired, seats not considered. No parameter names a user, and
`itemis-on-behalf-of-user-id` stays admin-only; ask on the member's own token.

The variants without `WithDetails` (`getAvailablePlans`, `getAvailableFeature`, …) are
**deprecated**; use the `…WithDetails` forms. The `typescript/README.md` in `platform-client-sdks`
shows a `plans.getPlans()` call that does not exist. The real method is
`getAvailablePlansWithDetails`.

These reads check no named permission; row-level security only requires the caller to be a member
of the organization. A B2-service identity holding the `service` role (§ *B2*) is a member, so it
**can** make them. A namespace owner without a membership reads its own plans' subscriptions
through `getSubscriptions` (an empty list when there are none) and `getSubscription` (#284), but
not the availability reads. A caller owning no namespace keeps getting `404 NO_SUCH_ORGANIZATION`
for an organization it cannot see.

### Seat assignments — user plane (or admin)

| Operation | SDK | Required org permission |
| --- | --- | --- |
| `GET /subscriptions/{planFqn}/seat-assignments` | `getSeatAssignments({ planFqn, organizationId })` | `pltf:organizations:list-members` |
| `GET /subscriptions/{planFqn}/seat-assignments/{memberId}` | `getSeatAssignment({ planFqn, memberId, organizationId })` | `pltf:organizations:list-members` |
| `PUT /subscriptions/{planFqn}/seat-assignments/{memberId}` | `updateSeatAssignment({ planFqn, memberId, organizationId, updateSeatAssignmentRequest: { expirationDate? } })` | `pltf:organizations:manage-members` |
| `DELETE /subscriptions/{planFqn}/seat-assignments/{memberId}` | `removeSeatAssignment({ planFqn, memberId, organizationId })` | `pltf:organizations:manage-members` |

**Who holds these permissions.** Among the built-in roles, `member`, `maintainer` and `owner` hold
`list-members`, and `maintainer` and `owner` hold `manage-members`. The `service` role holds
**neither**, so a B2-service process gets `403` on every seat endpoint. An app that owns its roles
must put the two `pltf:*` FQNs into them.

**`PUT` is an upsert.** A repeat call overwrites the seat, and a body of `{}` clears
`expirationDate`. The list endpoint is not paginated.

**The `PUT` description is wrong.** The endpoint documentation says *"If no member yet, the user
will be added to the organization"*. It is not: no membership is ever created.

**Errors.** They are the same across the four operations unless a row says otherwise.

| Status | Codes | When |
| --- | --- | --- |
| `403` | `ORGANIZATION_PERMISSION_DENIED { organization_id, permission_fqn }` | The caller lacks the required permission |
| `404` | `NO_SUCH_PLAN`, `NO_SUBSCRIPTION_FOR_PLAN`, `NO_SUCH_SUBSCRIPTION`, `NO_SUCH_ORGANIZATION`, `NO_SUCH_USER { user_id }` | The plan, subscription, organization or user does not exist |
| `404` | `NO_SUCH_SEAT_ASSIGNMENT` | Single-seat `GET` and `DELETE`: the member holds no seat in this subscription |
| `422` | `MEMBER_IS_NOT_HUMAN { member_id, kind }` | `PUT` only (PS ≥ 1.6.2): the target is a service account or a bot. `kind` is a plain string |

---

## Lifecycle — what cascades, what lingers

| Event | Effect |
| --- | --- |
| Subscription deleted (`removeSubscription`) | Its seats are **deleted** |
| Plan deleted (`deletePreconfiguredPlan`) | Every subscription to it is **deleted**, and their seats with them |
| Feature deleted | It silently disappears from every plan; organizations lose it at the next check |
| Plan's feature set changed | Every subscriber gains or loses features at the next check |
| Organization deleted | Its subscriptions and seats are deleted, and so are its accounts that hold nothing (balance 0, or never transacted on). An account holding value refuses the deletion with `409 ORGANIZATION_HAS_UNSETTLED_ACCOUNTS` (PS ≥ 1.10.0; any account answered `500` before) |
| User deleted | Their seats are deleted |
| **Member removed from the organization** | **Seats are *not* removed.** They stay listed in `getSeatAssignments` (source TODO in `organization_membership.rs`) |
| Subscription passes `expiration_date` | It stops being available, and its features stop resolving (#281, PS ≥ 1.10.0). The row stays; removing it is an ops clean-up. *Through 1.9.0:* nothing happens |
| Subscription set `active: false` | **Nothing changes for access.** It no longer renews, and stays available until `expiration_date` — without one, indefinitely (a "perpetual" grant). Ending access means setting `expiration_date` through the sync (the namespace owner, #284) |
| Namespace owner removed (`registerNamespaceOwners` without it, or `deleteNamespaceOwners`) | Its future writes are refused; the subscriptions it wrote stay |
| Seat passes its `expiration_date` | The member stops getting that plan's features (#283, PS ≥ 1.10.0). The seat stays listed. *Through 1.9.0:* nothing happens |
| Seat count must shrink | Since 1.8.0: remove the excess seats first, then `updateSubscription`; lowering below the assigned count is refused with `409`. Below 1.8.0: delete + recreate removes **all** seats, and nothing trims them to the new count |

---

## SDK snippets

The `{ data }` envelope and the `ResponseError` handling follow § *The generated client SDK*.

```ts
import {
  PlansApi, ResponseError, SubscriptionsApi,
  type SubscriptionResponse,
} from '@itemis-solutions/platform-client-sdk';

const subscriptions = new SubscriptionsApi(platformConfig);
const plans = new PlansApi(platformConfig);

// Bridge below PS 1.10.0 (platform-service#281): older versions list expired subscriptions as available.
// `active` is the auto-renewal flag, not access — never filter on it.
const notExpired = (s: SubscriptionResponse, now = new Date()) =>
  s.expirationDate == null || new Date(s.expirationDate) > now;

// "Does this member hold a seat in this plan?" — 404 means no; everything else is an error.
async function seatOf(organizationId: string, planFqn: string, memberId: string) {
  try {
    return (await subscriptions.getSeatAssignment({ organizationId, planFqn, memberId })).data;
  } catch (err) {
    if (err instanceof ResponseError && err.response.status === 404) return null;
    throw err; // fail closed upstream — never read an outage as "no seat"
  }
}
```
