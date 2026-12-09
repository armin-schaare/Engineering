# Stripe — billing-sync worked example

The Stripe instantiation of the provider-neutral billing sync in [`index.md`](index.md): where the
organization id travels, which events to take, how Stripe's states map onto a PS subscription, and
the Stripe edges PRISM met in production. Written against Stripe API version `2025-03-31.basil` and
PS 1.10.0, as of 2026-12. PRISM calls the Stripe REST API with `fetch` and checks the webhook
signature with `node:crypto`; an app that uses the `stripe` SDK gets the same calls.

---

## Tie the payment to the organization

**Put the organization id into the metadata of the subscription, not only of the session.** A
Checkout Session's `metadata` stays on the session; the subscription Stripe creates from it carries
only `subscription_data[metadata]`. Every later event is about the subscription, so set both:

```text
metadata[<app>_organization_id]                    = <PS organization id>
subscription_data[metadata][<app>_organization_id] = <PS organization id>
client_reference_id                                = <PS organization id>
```

Use a metadata key of your own product: an account shared with another product (PRISM shares
itemis' with CREATE) delivers that product's events to your endpoint too. Count a subscription only
when every item carries one of your price lookup keys (§ *Checkout*), and validate the id's format
when the webhook reads it back.

**Without a database, find the customers by searching subscriptions.** PRISM keeps no table: it
finds an organization's Stripe customers with
`GET /v1/subscriptions/search?query=metadata['<app>_organization_id']:'<org>'`, newest first, and
keeps them in memory. Three properties of the Search API decide the design:

- **It is eventually consistent.** A subscription created a moment ago may not be found for up to
  about a minute. Never cache an *empty* result where a purchase can follow (PRISM's checkout
  searches fresh every time); let the webhook add the customer it just saw to the cache directly.
- **It has its own, low rate limit** (20 reads per second) **per account**, shared by every product
  in it. Remember a found customer; remember "no customer" for a minute at most and only on a
  read-only status route; put a per-user limit on the routes that search.
- **What it finds may since have been deleted** (§ *A deleted customer must not block the next
  purchase*).

An app with a database stores the Stripe customer id next to the organization at the first
checkout instead, and has neither the search budget nor the lag to manage.

## The webhook

**Signature.** `Stripe-Signature` is `t=<unix>,v1=<hex>[,v1=…]`. Compute HMAC-SHA256 over
`"<t>." + raw body` with the endpoint's signing secret, compare in constant time against every
`v1`, and refuse a `t` more than 300 seconds off. The header alone tells you whether it is
well-formed and fresh, so refuse a bad one before reading the body.

**Take only the id, then refetch** (`GET /v1/subscriptions/<id>`) **and reconcile the
organization** ([`index.md`](index.md), § *Two ways to process an event*). Stripe redelivers failed
events for up to three days, in no guaranteed order.

The events PRISM subscribes to, and what each one names:

| Event | Id taken |
| --- | --- |
| `checkout.session.completed` (only `mode: subscription`) | `subscription` |
| `customer.subscription.created` / `.updated` / `.deleted` | the object's `id` |
| `invoice.paid`, `invoice.payment_failed` | `subscription`, or from `2025-03-31.basil` on `parent.subscription_details.subscription` |
| `customer.tax_id.created` / `.updated` / `.deleted` | `customer` → reconcile the organization of that customer's subscriptions |

**Source addresses.** Stripe publishes its webhook addresses at
<https://stripe.com/files/ips/ips_webhooks.txt>; an allowlist copied from it must be updated when
the list changes. To check the `X-Forwarded-For` hop count on a stage, send a test event from the
dashboard ([`index.md`](index.md), § *The webhook is open to the internet*).

## Map Stripe's state onto the PS subscription

| Stripe subscription `status` | PS `active` | PS `expiration_date` |
| --- | --- | --- |
| `active`, `trialing` | `!cancel_at_period_end` | current period end + grace (PRISM: 3 days) |
| `past_due`, `unpaid`, `paused` | `false` | start of the current period |
| `canceled`, `incomplete_expired` | `false` | `ended_at` (else the period start) |
| `incomplete` | no write | no write |

- **`num_seats` is the item's `quantity`.** PRISM sells one seat per checkout; a quantity the
  customer changes in the portal flows through the same reconcile.
- **Read the period from the subscription item.** From `2025-03-31.basil` on,
  `current_period_start` / `current_period_end` live on `items.data[]`, not on the subscription.
  Code that reads the subscription's field gets `undefined` and, written as is, a PS subscription
  that never expires. Read the item first and fall back to the subscription.
- **Pin the API version** (`Stripe-Version` header, or the SDK's `apiVersion`), so raising the
  account's default version in the dashboard cannot move fields under the code. Webhook payloads
  use the endpoint's version, one more reason to take only the id and refetch.

## Checkout

`POST /v1/checkout/sessions` with `mode: subscription`, as the owner's backend builds it:

- **Refuse a second purchase** (`409`) while the organization has any subscription whose status is
  not `canceled` or `incomplete_expired`, and open the portal instead. PRISM logs
  `ALERT BILLING_DUPLICATE_SUBSCRIPTIONS` with the ids when an organization still ends up with two.
- **`expires_at`** between 30 minutes (Stripe's minimum) and 24 hours (the default) from now. PRISM
  sets 31 minutes, the minimum plus clock skew.
- **The price by lookup key**: `GET /v1/prices?lookup_keys[]=<key>&active=true`, `503` when none
  is active. The same keys decide which subscriptions count as yours.
- **Reuse the organization's previous customer** (`customer`, with `customer_update[address]` and
  `customer_update[name]` set to `auto`), so a returning buyer keeps their billing details and the
  portal shows one history — but see the next section.
- **B2B:** `billing_address_collection: required`, `tax_id_collection[enabled]: true` with
  `tax_id_collection[required]: if_supported`, `automatic_tax[enabled]: true` (Stripe Tax on).
- **Consent, when the order concludes the contract:**
  `consent_collection[terms_of_service]: required`, and
  `custom_text[terms_of_service_acceptance][message]` (at most 1,200 characters, Markdown links)
  naming the documents. Two traps:
  - Stripe **refuses to create the session** while the account has no *Terms of service* URL in
    the dashboard (*Settings → Public details*), with a `400` that does not say why. Set it by hand
    in test and live mode, and log a hint when a checkout gets a `400`.
  - That URL is **account-wide**, so in a shared account it shows in every product's checkout.
    Point it to a neutral overview and put the product's documents into the custom text. Link
    immutable revisions, so the accepted version can be proven later, and refuse a configured
    address with brackets or parentheses, which would break the Markdown links.

  Stripe keeps the consent on the session. A subscription created outside the checkout (by hand,
  or by another product's flow) grants access without it.
- **`success_url` / `cancel_url`** are pages that write nothing.

### A deleted customer must not block the next purchase

Customers deleted in the Stripe dashboard (a common clean-up in test mode, possible in live) are
still named by their cancelled subscriptions. A backend that reuses "the organization's newest
customer" then sends `customer: <deleted id>`, and Stripe answers `400 resource_missing` (param
`customer`) for checkout and portal alike. Reported as "the payment provider could not be reached",
the organization can never buy again, and the message points the wrong way (prism.app!513, on
preview, 2026-12-09). The fix that held up:

- On `resource_missing` for a session call that named a customer, `GET /v1/customers/<id>`. Stripe
  answers `200` with `deleted: true` for a deleted customer (or `404`); only then is the customer
  the cause.
- Drop that customer and repeat the call **without** one: checkout lets Stripe create a new
  customer; the portal answers "not bought yet". Do **not** fall back to an older customer of the
  organization: it may carry other billing details or another VAT id.
- Report the organization as having no customer from then on, and log the customer id once.
- **Keep the deleted id from coming back to the front.** A cache that keeps customers in recency
  order and moves every customer a webhook names to the front lets a late or redelivered event of
  the deleted customer (`customer.subscription.*`, `customer.tax_id.*`) put it ahead of the
  customer of the new purchase; the portal then tells a paying organization it has not bought,
  until the process restarts. Leave a known-deleted customer in its place (prism.app@0d137a495).
  Test the sequence: delete → checkout → new purchase → late event of the deleted customer → the
  portal opens on the new customer.

## Grant access only for an accepted tax id

Stripe Tax computes VAT from what the buyer typed; it stops neither a consumer from buying a
business product nor a made-up VAT id from removing the VAT. PRISM grants access only when the
customer (`GET /v1/customers/<id>?expand[]=tax_ids`) holds a tax id **of the country of its billing
address** that Stripe has **verified**:

- Map tax-id country codes that differ from address codes first: `EL` → `GR`, `XI` → `GB`.
- `eu_vat` (VIES), `gb_vat` (HMRC) and `au_abn` (ABR) count only with `verification.status:
  verified`; pending, failed or temporarily unverifiable grants nothing.
- For types Stripe cannot check (`ch_vat`, for example) `unavailable` is all there is. PRISM accepts
  a well-formed id of the billing country there, a residual risk the product owner accepted; the
  alternative is to lock those countries out or not sell there.
- Verification completes after the checkout, so `customer.tax_id.*` events reconcile again: access
  follows when the id is verified and ends when it is deleted.
- A customer who paid without an accepted id gets no access: alert on it (PRISM logs
  `ALERT BILLING_PAID_WITHOUT_ACCESS` with organization and customer), show *Manage subscription*
  rather than *Buy now*, and refund or fix the id by hand.

## Customer portal

`POST /v1/billing_portal/sessions` with `customer`, `configuration` and `return_url`.

- **Use a portal configuration of your own product** (`bpc_…`), never the account's default, which
  another product in the account shares. Allow updating the payment method, invoices and cancelling
  at period end; allow switching only between your own prices, or not at all. A switch to another
  product's price leaves a subscription the reconciler no longer counts.
- No customer: `404` (not bought). A deleted one: the previous section.

## Keys and per-stage setup

- **A restricted key** (`rk_…`): write on Checkout Sessions and Customer Portal sessions; read on
  Subscriptions, Prices and Customers (for the tax ids). The signing secret (`whsec_…`) is per
  webhook endpoint.
- **Once per stage in the dashboard** (test mode for preview, live mode for live): the product and
  its recurring prices with lookup keys; Stripe Tax; the restricted key; the webhook endpoint with
  exactly the events above; the product's portal configuration; the *Terms of service* URL if the
  checkout asks for consent.

## Testing

- **A fake Stripe server** with subscriptions, customers, tax ids, prices and sessions in maps,
  answering the calls above, and events signed with the test secret posted to the real webhook
  route. Teach it each behavior the code relies on as you meet it: a deleted customer answers
  `deleted: true` and refuses sessions with `400 resource_missing`.
- **The Stripe sandbox** (test mode) for the account settings, Stripe Tax, tax-id verification and
  the portal configuration, which no fake shows.

## More Stripe traps

Seen in CREATE's integration (`create-web-backend`, `stripe-java` 32.2.0, as of 2026-12):

- **`invoice_payment.paid` delivers an `InvoicePayment`, not an `Invoice`.** Code that reads it as an
  invoice finds no subscription; fetch the invoice, then its subscription. And subscription
  metadata is **not** copied to invoices: an `invoice.*` handler that reads the organization from
  `invoice.metadata` never reconciles. Take the subscription id and refetch.
- **The endpoint's event list and the code's must agree.** A setup script that subscribes the
  endpoint to `invoice.payment_succeeded` while the code handles `invoice_payment.paid` receives
  events nobody handles and never receives the one handled. Generate both from one list, or check
  them against each other at start-up.
- **Recreating the webhook endpoint rotates its signing secret.** A setup script that deletes and
  recreates the endpoint on every run invalidates `STRIPE_WEBHOOK_SECRET` each time; update the
  endpoint in place.
- **A price's amount cannot change.** Reusing a price by lookup key and editing the amount in a
  setup script silently does nothing; create a new price and move the key with
  `transfer_lookup_key: true`.
- **`customer.subscription.created` usually arrives as `incomplete`**; the subscription becomes
  `active` once the first invoice is paid. With refetch-and-reconcile that is a no-op followed by
  the real write.
- **Pass a `customer`, not only `customer_email`**, when the customer must carry metadata: Stripe's
  implicit customer creation cannot set it. With an existing customer and automatic tax,
  `customer_update[address]` / `[name]` `auto` is required.
- **`{CHECKOUT_SESSION_ID}` in `success_url`** is substituted by Stripe; add your own query
  parameters after it.
- **An SDK that cannot deserialize an event of another API version** falls back to unsafe
  deserialization (`stripe-java`'s `deserializeUnsafe()`): it works and hides the drift. Pin the
  endpoint's API version to the SDK's.
- **Diagnose signature failures in the log**: test vs. live mode, a key pasted where the `whsec_`
  secret belongs, a malformed header, the tolerance. A blank secret must refuse (`400`), never
  acknowledge.

## Worked example: create-web-backend

CREATE was the first product to sell through Stripe on the PS, before namespace ownership (#284),
`updateSubscription` (PS 1.8.0) and feature enforcement (#281, #283) existed. Read on
`create-web-backend@03696dd9` (2026-12-03).

**Copy these:**

- Reconcilers that take ids only, refetch Stripe and the PS, and branch on the Stripe status, so
  out-of-order events converge.
- In-place `updateSubscription` since create-web-backend!654 (#287), ordered so that the
  reconciler's trigger condition stays true after a partial failure.
- The period end read from `items[0]`, and `past_due` keeping access only until the end already
  stored.
- Signature diagnostics and a start-up check of keys and mode; restricted keys.
- A declarative Stripe setup / check / teardown tool with a live-mode guard and tags on what it
  manages.
- Stripe Tax for B2B: `automatic_tax`, required billing address, VAT id `if_supported`, the tax
  code and registrations in the setup tool, and invoice footer and locale per customer.

**Do not copy these** (each is what PS 1.10.0 now offers otherwise):

| What it does | Why it hurts | Today |
| --- | --- | --- |
| Writes subscriptions on a `platform/admin` client in the app runtime, with `onBehalfOfUserId` | a full-admin credential in the pod and on developers' machines | the service identity as namespace owner (knowledge base, § *Creating and changing subscriptions*) |
| Resolves the organization at every reconcile as the buyer's *current* default organization; the subscription carries only the user id | a renewal or cancel after the buyer switched hits another organization's subscription; two buyers in one organization fight over one PS row | the organization id in `subscription_data[metadata]`, set at checkout |
| Keeps the Stripe customer per user (a PS user setting) | billing details and the portal follow a person, not the organization that pays | one customer per organization |
| Cancels with `removeSubscription` | seats and history gone; a resubscribe starts from zero | `active: false`, end kept |
| Writes `active: true` always and ignores `cancel_at_period_end` | the PS says "renews" after a portal cancel, and an owner's switch never reaches Stripe | `active` = `!cancel_at_period_end`; owners' switch pushed or reconciled to Stripe |
| Answers every processing error of the webhook with `200` ("to prevent Stripe from retrying") | one transient failure leaves a paid subscription unprovisioned until another event happens to come, a year later on an annual plan | `5xx` on failure, `2xx` for ignored and handled events |
| Maps any PS error to "inactive", any `404` to "no subscription", ignores `409` on create | a PS outage reads as "not subscribed": checkout lets a paying organization buy again, a cancel becomes a no-op | branch on `404 NO_SUBSCRIPTION_FOR_PLAN` only; `409` = already subscribed |
| Creates the trial in the request path, on the admin client | a second writer of the paid plan beside Stripe | the trial backend pattern (knowledge base, § *A trial at first login*) |
| Checks features against a hard-coded plan → feature table and an app-side expiry filter, ignoring seats | two sources of truth, and seats enforced for clients that ask the PS but not here | `getAvailableFeature*` on the member's token |
| Defines plans in an imperative migration chain with a fake marker feature, run by no deploy step | drift is invisible; a partial run cannot be repeated | a declarative sync the deploy waits for |
| Fixes the checkout quantity at 1 and offers no quantity change in the portal | `num_seats` stays 1 for good | quantity from the price model, changes through the portal |
| Keeps checkout tokens and OAuth state in memory | breaks with a second replica or a restart mid-checkout | one instance documented, or shared state |
| Defines prices three times (setup tool, display strings, PS plan) | a price change in one place silently disagrees | one source; the app displays Stripe's price |

## Residual risks

Beyond [`index.md`](index.md), § *Residual risks to record*:

- unverifiable tax ids outside the EU, the UK and Australia;
- consent kept by Stripe only, and the account-wide *Terms of service* URL set by hand;
- the Search API budget shared across the account;
- the key of a shared account reads the other product's subscriptions.
