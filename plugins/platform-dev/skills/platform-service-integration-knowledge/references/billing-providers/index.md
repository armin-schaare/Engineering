# Billing providers (provider-specific billing-sync notes)

The knowledge base ([`../../SKILL.md`](../../SKILL.md), § *Creating and changing subscriptions is
a sync from billing*) says what a billing sync must do on the Platform Service (PS) side: the
provider's signed confirmation is the only writer, on the app's service identity as owner of the
plan namespace, with the terms the billing record carries. This folder is the provider side, in the
shape of [`../idps/`](../idps/index.md): this file holds what every provider shares, one file per
provider holds the concrete API.

| Provider | File | Consumers |
| --- | --- | --- |
| Stripe | [`stripe.md`](stripe.md) | PRISM, CREATE, GraphBan (a Stripe-shaped stub so far) |
| HubSpot (sales-led deals) | — | platform-crm-sync-service, a reconciler that polls the PS and diffs against HubSpot (knowledge base, § *Switching renewal is owner work*) |

Learned from three products on PS 1.10.0, as of 2026-12:

- **PRISM** (`prism.app`, `packages/trial-service`; decision D59, prism.app!301 for #425, the
  checkout consent in !425, the deleted customer in !513): a small Node service without a database
  that sells through Stripe. Three AI review rounds and a security review shaped it;
  `docs/SECURITY.md`, *Billing with Stripe*, lists every mitigation and residual risk.
- **GraphBan** (graphban!98, a Spring Boot backend): the final flow behind a provider seam
  (`BillingProvider`: start a checkout, request a cancellation, verify and parse a webhook), with a
  Stripe-shaped billing stub standing in until the real adapter lands.
- **CREATE** (`create-web-backend`, Spring Boot with `stripe-java`): the first Stripe integration on
  the PS, built before the PS offered namespace ownership, in-place updates and feature
  enforcement; [`stripe.md`](stripe.md), § *Worked example*, says what to copy and what not.

---

## The shape

```text
owner → app → billing backend: checkout (owner's token)  → provider's checkout
provider → signed webhook → billing backend → (refetch) → reconcile the organization
         → PS createSubscription / updateSubscription (service identity, namespace owner)
owner → app → billing backend: seat (owner's own token)   → PS updateSeatAssignment
owner → app → billing backend: portal (owner's token)     → provider's self-service portal
```

- **The billing backend holds the provider's key, the webhook secret and the service identity's
  key.** A desktop app or a browser holds none of them. It calls the backend with the user's own
  access token; the backend asks the PS who the user is and whether they own the organization
  (§ *A trial at first login* in the knowledge base, which the same backend can serve).
- **Only the webhook writes the PS subscription.** Return pages after checkout and portal write
  nothing (PRISM puts them on the product website, as static pages): the redirect is
  user-controlled.
- **The seat is not the webhook's job.** The namespace owner may create subscriptions but not write
  seats. The app asks the backend for the buyer's seat once the subscription exists, and the backend
  writes it with the owner's own token (`pltf:organizations:manage-members`), only while a seat is
  free and the subscription has not ended. GraphBan writes no seats at all yet (`num_seats: null`,
  every member has access): do that only where the price is not per seat.

## Tie the payment to the organization

- **The PS organization id travels with the provider's record**, set by the backend at checkout from
  the PS's answer to the owner's token — never from the request body. Every later event must be
  able to name the organization without the app's help (provider metadata, or the event's own data
  in a stub).
- **Name the organization by id on every PS call** (SDK `organizationId` /
  `organizationIdOrSlug`, header `itemis-organization-id`): without it the PS silently answers for
  the caller's *default* organization. A namespace owner that is not a member sees the organization
  only by id.
- **Products that share one provider account see each other's events.** Count only records with
  your own marker *and* your own prices; a marker alone can be set by anyone with dashboard access.

## Two ways to process an event

**Refetch and reconcile (preferred where the provider has a good read API).** Take nothing from the
event but an id; fetch the record again; recompute the organization's terms from *all* its records
on your prices; write the best terms (the latest end) to the PS only when they differ. Order,
redelivery and stale payloads change nothing, an ended old subscription never locks out a running
newer one, and a repeated event is a no-op. PRISM does this with Stripe.

**Apply each event (what a stub or a read-poor provider pushes you to).** GraphBan applies each
event's terms per (organization, plan). It needs machinery the reconcile does not:

- **An idempotency table** keyed on the provider's event id, written only *after* the PS write
  returned (a crash in between re-applies, which absolute writes make harmless). Keep it without a
  foreign key to the organization, so an acknowledged event stays acknowledged after the
  organization is deleted. Prefix event ids with the provider's name once there can be two.
- **Rules for a queue that never gives up:** an update or end for a plan the PS does not list (after
  a PS reset, say) is acknowledged and logged, not failed, or it blocks every later event of the
  organization; an update never revives a subscription that ended on purpose, only a new purchase
  does. A head event the PS refuses for good still blocks its organization until someone removes it
  by hand: document that recovery.
- **No defense against stale or reordered events** unless the event carries a version. GraphBan
  records this as an open gap; a refetch has none.

**Either way:**

- **Verify the signature over the raw bytes before parsing anything**, in constant time, with a
  timestamp tolerance where the provider signs one. A parsed and re-serialized body no longer
  matches. GraphBan binds the body as `byte[]` for that reason.
- **Serialize per organization.** Two events of one organization processed at once can each read,
  then each write, and the slower one wins. PRISM queues in the process (correct while it runs as
  **one instance**); GraphBan takes a per-organization lease row in its database instead of
  `SELECT … FOR UPDATE`, so no pooled connection is held across PS calls, with the lease length
  derived from the bounded calls it covers (snapshot + token mint + three writes + a foreign mint
  wait = 48 s, under a 60 s lease), and re-checks "already processed" once it holds the lease.
- **Answer so that the provider retries what failed.** `2xx` for an event you handled or ignore;
  `5xx` when the provider, the PS or the service identity failed. Never `2xx` a failed PS write: the
  payment is then not reflected until another event happens to arrive, a year later on an annual
  plan (CREATE's webhook answers every error with `200`).
- **Map the PS's namespace errors to "identity not registered".** Without the namespace owner
  registration the service identity's snapshot read answers `404 NO_SUCH_ORGANIZATION` and its write
  `403 NAMESPACE_PERMISSION_DENIED`. GraphBan first reported them as "unknown organization or plan",
  and every organization stalled behind a misleading error. Log the PS code at error level.

## Write the PS subscription

- **`active` is the renewal flag**: `true` while the provider will renew, `false` once the customer
  cancelled at period end or the subscription ended. It is never access.
- **Every write carries a concrete `expiration_date`.** A subscription without one never ends, and
  clearing one needs an explicit `null` that some generated clients cannot send (the Java SDK's
  Gson drops nulls; GraphBan needed a body-rewriting interceptor until its flow stopped clearing
  ends). Send it in UTC, truncated to whole seconds.
- **The end is the paid period's end, plus a short grace** (PRISM: 3 days), so a renewal confirmed
  late leaves no gap. GraphBan's stub renews one hour before the end for the same reason.
- **A failed payment ends access at the start of the unpaid period**, a time that does not move
  when the event is redelivered; an ended subscription at its end time. Cancel keeps the end: never
  `removeSubscription`, which deletes every seat.
- **Seats follow the billed quantity**, where the price is per seat. `updateSubscription` refuses a
  count below the seats already assigned (`409 NUM_SEATS_BELOW_ASSIGNED_SEATS`); PRISM then keeps the
  count, writes `active` and the end, and logs it, and the owners free seats themselves.
- **Exclusive packages are make-before-break.** Where buying one package ends another (team vs.
  organization), write the purchased one first, then end the partner; fail the event (so the
  provider redelivers) when the second write fails, rather than leave the organization with neither.
- **Check you can apply before you take a payment.** Refuse to start a checkout while the service
  identity is not configured. A release switch gates what owners can *start*, never the applying of
  events already paid.

## Checkout and portal

- **Owner only, checked fresh.** The backend refuses anyone but the owner of the organization,
  resolved from the PS under the user's token at checkout time (not from a cached app role), and
  names that organization by id from then on. The gate applies to starting a checkout or a
  cancellation, never to applying events.
- **One purchase per organization.** Refuse a checkout while the organization has any provider
  subscription that is not finished (a failed renewal and a cancelled-but-still-running one
  included), and send the user to the portal instead. Checkout sees subscriptions, not open
  sessions, so two sessions open at once can both be paid: alert on duplicates and refund by hand.
- **Let a checkout session expire soon.** A session left open for a day can be paid after the
  organization bought elsewhere — and in GraphBan's open-gap case, buying the smaller package after
  the larger ends the larger one at once.
- **Keep the price list in the provider**, found by a stable key, not in the app; the same key
  decides later which subscriptions count as yours.
- **A return address is the app's own.** Compare the parsed scheme, host and port with the app's
  origin (not a string prefix), and refuse userinfo, backslashes and control characters.
- **A page that posts a form must not send `Referrer-Policy: no-referrer`** where a CORS filter
  checks `Origin`: browsers then send `Origin: null`, and the filter refuses the post. GraphBan's
  stub checkout never worked in a browser until the policy became `same-origin`.
- **B2B only, if the product is**: collecting a VAT id is not checking it. Grant access only for an
  id the provider verified (Stripe: [`stripe.md`](stripe.md), § *Grant access only for an accepted
  tax id*).

## The webhook is open to the internet

Everything before the signature check is unauthenticated work. PRISM's measures, each from a review
finding:

- **Refuse before reading the body:** no provider secrets configured (`503`), a missing, malformed
  or stale signature header (`400`; checkable from the header alone), a `Content-Length` above the
  cap (`413`; PRISM: 256 KiB).
- **Bound what is read:** cut a body without a length at the cap and drop the connection; read
  within a deadline (5 s); limit bodies in flight (16) and per source address (2); free the slot
  right after the signature check, before the reconcile. `503` makes the provider retry.
- **Optionally allowlist the provider's webhook addresses**, copied by hand and updated when the
  provider changes its list.
- **Take the source address from the right `X-Forwarded-For` entry.** Behind the Cloud Foundry
  router the caller is the entry the router appended, the rightmost; one more hop per load balancer
  in front. Make the hop count configurable and check it once per stage: set the allowlist to an
  unused address, send a test event, read the refused source in the log. Too low and all callers
  share one slot pair; too high and a client chooses its own address.
- **Throttle the refusal log.** One line per source and reason per minute, the rest as a count: the
  addresses are personal data, and an attacker should not fill the log drain.

## Secrets and setup per stage

- **The provider key with the least rights that work** (Stripe: a restricted key), the webhook
  signing secret per endpoint: masked, hidden, protected CI/CD variables scoped to the deploy
  environment, set on the app at deploy time (on Cloud Foundry `cf set-env` and
  `cf push --redact-env`), never in a manifest. Check their format at start-up, and switch billing
  off as a whole (`503`) while either is missing.
- **The PS side** — plan, feature, namespace owner — comes from the preconfiguration step the deploy
  waits for (knowledge base, § *Preconfiguration is a deploy step*); a missing plan fails every
  purchase with `404 NO_SUCH_PLAN` while the provider keeps redelivering.
- **Errors reach the user as fixed texts**; the log gets the provider's status and error code, never
  a response body.

## Testing

- **A fake provider at the HTTP level** (a small server the backend's base URL points to), with its
  records in maps and signed events posted to the real webhook route. It exercises the signature,
  refetch and reconcile paths a mocked client skips. Add each provider behavior you rely on to the
  fake as you meet it, and prove each test by running it without the fix.
- **A fake PS** for the subscription writes, plus one round trip against a real PS on a stage, with
  a contract check GraphBan runs per stage: read the subscriptions of a non-member organization by
  id, write one with an end and no seats, and see access really end at that end.
- **A billing stub in a non-production profile** while there is no provider (knowledge base,
  § *No billing system yet? Build a stub*). GraphBan keeps it out of production four ways: a build
  profile that excludes its classes, configuration and migrations; a script that fails the
  production artifact on any trace of it; a live deploy job that depends only on the production
  build; and a test that fails on any reference to the stub's package from outside it. A stub with
  its own Flyway history must not expose a second `Flyway` bean, which switches off the main
  migrations' auto-configuration.
- **The provider's sandbox** for what no fake shows: account settings, tax, verification, the
  portal.

## Residual risks to record

PRISM's security notes, as a starting list for any product:

- the open webhook's remaining cost per forged request, and IPv6 address spread past a per-source
  limit;
- one instance (serialization and caches in the process);
- paid without access until ops act, and the alert rule on the log markers that says so;
- the grace period as the longest access after a silently failed payment;
- two checkout sessions of one organization paid at once;
- the organization is the one current at checkout time;
- a shared provider account: the other product's events reach the endpoint, and the key reads its
  records;
- provider-specific ones (Stripe: [`stripe.md`](stripe.md), § *Residual risks*).

## Adding a provider

A new `<provider>.md` answers, for that provider: where the organization id travels; which events
to subscribe to and which id each one names; how to refetch; the state → `active` / end / seats
table; the checkout and portal calls and their traps; how B2B is verified; the webhook signature
format and source addresses; the key's minimal rights and the per-stage setup; the provider's own
residual risks. Add its row to the table above.
