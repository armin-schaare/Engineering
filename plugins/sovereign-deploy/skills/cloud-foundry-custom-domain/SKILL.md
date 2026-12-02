---
name: cloud-foundry-custom-domain
description: >-
  Maps a custom domain to a Cloud Foundry app, or migrates one from an old domain to a new
  one. Registers the domain in CF, maps routes for live and preview stages, updates
  manifest.yml, emits the DNS records to configure, and covers the email side of owning a
  domain — MX/SPF/DKIM/DMARC and delivery for the contact addresses a legal notice has to
  name, preferring an existing Workspace/M365 tenant (secondary domain plus aliases) over a
  third-party forwarder, and how to verify delivery without fooling yourself. For a migration it also walks the origin inventory (every place the
  public origin hides: build-time env, CI variables, IdP redirect URIs, trusted-host
  allowlists, legal pages), the cutover order that avoids a sign-in redirect loop, and the
  retirement of the old domain without breaking pending invitation links. DNS-provider
  agnostic, with Cloudflare as the worked example. Use when pointing a custom domain at an
  already-running CF app or moving it to a different domain.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    custom-domain-dns-knowledge
    stackit-cloud-foundry-knowledge
---

# Cloud Foundry Custom Domain

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use the **Recommended Topology** section to understand the org/space layout. The CF API suffix derivation in **Live Inspection Commands** gives the correct app hostname pattern (`<space>.apps.<suffix>`) and login/passcode URL.

---

## Context

This skill maps a custom domain to a Cloud Foundry application that is already deployed,
or migrates a deployed app from one domain to another.

It is **DNS-provider agnostic**. The phases below state the generic contract — what has to
be true, not which buttons to click. Concrete mechanics are one file per provider in
the `custom-domain-dns-knowledge` skill, listed in its
[`index.md`](../custom-domain-dns-knowledge/references/dns-providers/index.md); for Cloudflare, the provider in use today,
[`cloudflare.md`](../custom-domain-dns-knowledge/references/dns-providers/cloudflare.md).

Mechanics that hold regardless of what serves the site — how providers solve the
apex-CNAME problem, why a stray A record beside a flattened apex hijacks one IP family
while staying invisible to the other, and the zone writes to expect from a vendor that is
registrar, DNS host and hosting provider at once — are in
[`custom-domain-dns-knowledge`](../custom-domain-dns-knowledge/SKILL.md). Read it before
touching a zone you did not set up.
Add provider-specific files progressively as new providers are adopted — aim for
extensibility, not completeness. Never inline a provider's dashboard navigation into this
file; vendors move menus (see the Cloudflare reference for a worked example of exactly
that), and a stale click-path here is worse than none.

**Two modes.** Establish which one you are in during Phase 0, because they diverge sharply:

| Mode | What it is | Extra phases |
| --- | --- | --- |
| **First mapping** | App currently has only its default `*.apps.*` route | Phases 0–5 |
| **Migration** | App already serves a custom domain and is moving to another | Phases 0–7, plus the **Origin Inventory** |

A migration is not "the first mapping, twice". The app's canonical origin is baked into
build artifacts, CI variables, IdP configuration and page content — and the old domain has
live links pointing at it that outlive the cutover. Skipping the inventory produces an app
that serves on the new domain but signs users in on the old one.

**Stage routing convention:**

| Stage | Default route |
| ------- | --------------- |
| Live | Root domain (`@`) + `www` — e.g. `example.com` |
| Preview | Subdomain — e.g. `preview.example.com` |

Both can be overridden when the user prefers a different layout.

### Choosing hostnames — decide this before Phase 1

Two constraints shape the names, and both are expensive to discover late.

**1. Does a marketing website want the apex?** The convention above puts the *app* on the root
domain. That is right for a product with no separate website, and wrong the moment one appears —
a marketing site almost always wants `example.com` and `www`, pushing the app to
`app.example.com`. Moving it later is a **complete second migration**: every item in the Origin
Inventory again, another deploy, another IdP change, and the first migration's redirect rules all
need retargeting.

So ask up front: *is there, or will there be, a separate website on this domain?* If the answer is
yes or maybe, put the app on `app.<domain>` from the start and leave the apex free. The cost is a
slightly longer URL; the cost of getting it wrong is doing the whole migration twice.

**2. Prefer a single-label preview host.** Records are DNS-only (Phase 3), so the CF router
terminates TLS and the provider issues a certificate per mapped route — on STACKIT
automatically, for `preview.app.example.com` as for any other host. A two-level host still
costs more: CF needs it registered as its own domain (Phase 2), and it breaks the moment a
TLS-terminating proxy is put in front, because proxy edge certificates (Cloudflare's free
Universal SSL, for one) cover the apex and first-level subdomains only.

| | Preferred | Works, at a cost |
| --- | --- | --- |
| Live | `app.example.com` | — |
| Preview | `preview-app.example.com` | `preview.app.example.com` |

Flattening the name with a hyphen costs nothing. Decide before mapping routes — the hostname propagates into CF
routes, DNS, the IdP, CI variables and the trusted-host allowlist, so changing it later touches
every one of them.

## Prerequisites

Confirm before starting:

- [ ] CF app is already deployed and reachable at its default `<space>.apps.<suffix>` URL
- [ ] `cf` CLI v8 installed (authentication is checked automatically in Phase 2)
- [ ] Custom domain is registered and DNS is manageable
- [ ] You know the CF API endpoint, org name, and both space names (live + preview)

Additionally, for a **migration**:

- [ ] You can reach the app's IdP configuration (redirect and post-logout URIs)
- [ ] You can edit the project's CI/CD variables (the canonical-origin ones)
- [ ] The end state is settled — old domain retired or kept (Phase 0)
- [ ] Someone can perform an interactive sign-in to verify the cutover (Phase 5)

## Instructions

### Phase 0 — Gather Config

Read the project's `.gitlab-ci.yml` (or equivalent pipeline config) to extract:

- `CF_API` — Cloud Foundry API endpoint
- `CF_ORG` — organization name
- `CF_SPACE_LIVE` — live space name (also used as the CF app name)
- `CF_SPACE_PREVIEW` — preview space name (also used as the CF app name)

Also read `manifest-live.yml` and `manifest-preview.yml` to check whether `routes:` blocks already exist.

Then confirm with the user:

- **Custom domain** — e.g. `example.com`
- **Live routes** — default: root `@` and `www` (i.e. `example.com` + `www.example.com`)
- **Preview route** — default: `preview.<domain>` (i.e. `preview.example.com`) when the app
  is on the apex; when it is on a subdomain such as `app.<domain>` (**Choosing hostnames**),
  the single-label `preview-app.<domain>`, not `preview.app.<domain>`

**Migrations only — settle the end state before touching anything.** Ask whether the old
domain is retired outright (hard switch) or kept serving in parallel, and whether contact
email addresses on the domain move too. Both answers change the work materially, so ask up
front rather than discovering them halfway through.

Note that "hard switch" describes the **end state**, never the sequence. Always map the new
routes alongside the old ones and retire the old ones only after the new origin is verified
serving — unmapping first is a self-inflicted outage.

### Phase 0b — The Origin Inventory (migrations only)

The public origin hides in more places than the DNS and the CF routes. Grep the repo for the
old domain and expect to find most of these. Every one of them is load-bearing:

| Where | Why it matters | Typical symptom if missed |
| --- | --- | --- |
| CF manifests (`routes:`) | Routes must survive redeploy | Routes vanish on next `cf push` |
| **Build-time** public URL (e.g. `NEXT_PUBLIC_APP_URL`) | Inlined into the bundle at build, not read at runtime | App serves on new domain, links point at old one |
| CI `environment:url` | Deployment dashboards | Cosmetic, but misleads operators |
| CI/CD **variables** (e.g. `NEXTAUTH_URL`) | The canonical runtime origin | Sign-in redirects to the old domain |
| **Trusted-host allowlist** in code | Open-redirect hardening rejects unlisted hosts | New domain silently falls back to canonical, or breaks |
| **IdP redirect + post-logout URIs** | OIDC rejects unregistered callbacks | Sign-in fails at the IdP with an invalid-redirect error |
| Legal pages (imprint, privacy) | Contact addresses on the domain | Legally-required contact points at a dead domain |
| Docs and deployment notes | Operator instructions | Wrong runbook |

**Two things that look like the domain and must NOT be rewritten** — check before a blanket
find-and-replace:

- **Opaque identifiers that merely resemble a domain.** An RFC-5545 iCal `UID`
  (`<app>-<id>@<domain>`) is an identity, not an address. Changing it makes calendar entries
  already imported into users' calendars re-import as *duplicates* instead of updating.
  Message-IDs have the same property.
- **Email addresses whose mailboxes live elsewhere.** If mail for the app is sent as
  `no-reply@<company>.com`, the domain move does not touch it. Verify by reading the SMTP
  configuration rather than assuming the app's domain is its sender domain.

Report the inventory to the user before editing, and state explicitly which matches you are
deliberately leaving alone.

### Phase 1 — Update manifest-live.yml and manifest-preview.yml

Add a `routes:` block to each manifest before registering CF routes — this ensures routes
survive redeployments from the moment they go live. Read the existing manifests first and
preserve all current settings.

**`manifest-live.yml`** — add both the default CF route and the custom domain routes:

```yaml
---
applications:
  - name: <CF_SPACE_LIVE>   # e.g. myapp-live
    # … existing settings …
    routes:
      - route: <CF_SPACE_LIVE>.apps.<cf-domain-suffix>   # keep the default CF route
      - route: <custom-domain>                            # apex
      - route: www.<custom-domain>                        # www
```

**`manifest-preview.yml`** — add only the preview subdomain route:

```yaml
---
applications:
  - name: <CF_SPACE_PREVIEW>   # e.g. myapp-preview
    # … existing settings …
    routes:
      - route: <CF_SPACE_PREVIEW>.apps.<cf-domain-suffix>   # keep the default CF route
      - route: preview.<custom-domain>                       # preview subdomain
```

If the project still has a single `manifest.yml`, delete it now and add it to `.gitignore`:

```bash
git rm <app-dir>/manifest.yml    # if tracked
echo "manifest.yml" >> <app-dir>/.gitignore
```

### Phase 2 — Register the Domain in Cloud Foundry

CF routes traffic by matching the `Host` header, so every custom domain must be registered
in the org before a route can be mapped.

**Step 2a — Check CF auth**

Do **not** call `cf api` before this — it resets the auth token. Run:

```bash
cf target
```

- **Authenticated** → run the script directly (Step 2b, first variant).
- **Not authenticated** → derive the passcode URL from `CF_API`: replace `api.` with
  `login.` and append `/passcode`. Confirm with the user if the pattern looks wrong for
  this provider. Then:
  1. Output the URL as a clickable markdown link in a text message so the user can open or copy it:
     `To log in, open your CF passcode URL: [<passcode-url>](<passcode-url>)`
  2. Ask for the OTP using `AskUserQuestion` (title: "CF Passcode"):
     > "Paste the one-time passcode here (via 'Other')."
  Then run the script with `--passcode "<CF_PASSCODE>"` (Step 2b, second variant).

**Step 2b — Run the script**

```bash
# Already authenticated:
bash <skill-dir>/scripts/setup-cf-custom-domain.sh \
  --api     "<CF_API>"           \
  --org     "<CF_ORG>"           \
  --live    "<CF_SPACE_LIVE>"    \
  --preview "<CF_SPACE_PREVIEW>" \
  --domain  "<CUSTOM_DOMAIN>"

# Login needed:
bash <skill-dir>/scripts/setup-cf-custom-domain.sh \
  --api      "<CF_API>"           \
  --org      "<CF_ORG>"           \
  --live     "<CF_SPACE_LIVE>"    \
  --preview  "<CF_SPACE_PREVIEW>" \
  --domain   "<CUSTOM_DOMAIN>"    \
  --passcode "<CF_PASSCODE>"
```

Use the skill's base directory path shown at the top of the conversation for `<skill-dir>`.

If the user chose a non-default preview hostname, add `--preview-hostname <value>`.
For non-default live hostnames (anything other than apex + www), edit `LIVE_HOSTNAMES`
in the script directly — that case is rare enough not to warrant a flag.

> [!IMPORTANT]
> **CF route hostnames are a single label.** `cf map-route <app> example.com --hostname preview.app`
> is rejected outright:
>
> ```text
> Host must be either "*" or contain only alphanumeric characters, "_", or "-"
> ```
>
> A two-level host must therefore be registered as **its own CF domain**, with the remaining label
> as the hostname:
>
> ```bash
> cf create-domain <org> app.example.com
> cf map-route <live-app>    app.example.com                      # app.example.com
> cf map-route <preview-app> app.example.com --hostname preview   # preview.app.example.com
> ```
>
> **Order matters, and getting it wrong is self-inflicted.** A *route* named `app.example.com`
> (created as `--hostname app` under `example.com`) **reserves that name and blocks creating it as
> a domain**:
>
> ```text
> The domain name "app.example.com" cannot be created because "app.example.com"
> is already reserved by a route
> ```
>
> So create the domain **first**. If a route already holds the name, unmap and delete it before
> `cf create-domain`:
>
> ```bash
> cf unmap-route <app> example.com --hostname app
> cf delete-route example.com --hostname app -f
> cf create-domain <org> app.example.com
> ```
>
> Note this whole mechanism is only needed for a two-level host — see **Choosing hostnames**. A single-label `preview-app.example.com` needs none of it.

Report only the final `cf routes` output to the user and confirm that all expected
routes are listed.

### Phase 3 — DNS Configuration

Do **not** try to automate this step. Instead, output the following instructions,
filling in the concrete values for this project.

Derive the CF app URLs from the pattern `<space-name>.apps.<suffix>`, where the suffix
is extracted from the CF API endpoint:

- API: `https://api.system.01.cf.eu01.stackit.cloud`
- Suffix: `01.cf.eu01.stackit.cloud`
- Live app URL: `myapp-live.apps.01.cf.eu01.stackit.cloud`

**Output to user:**

> ### DNS Records to Add
>
> Add the following CNAME records with your DNS provider, pointing each hostname to the
> corresponding CF app URL:
>
> | Type | Name | Target (Content) |
> | ------- | ----------- | --------------------------------------------------------- |
> | CNAME | `@` | `<CF_SPACE_LIVE>.apps.<cf-domain-suffix>` |
> | CNAME | `www` | `<CF_SPACE_LIVE>.apps.<cf-domain-suffix>` |
> | CNAME | `preview` | `<CF_SPACE_PREVIEW>.apps.<cf-domain-suffix>` |
>
> If the user chose non-default hostnames, adjust the table rows accordingly.
>
> Leave proxying **off** (DNS only) on every record. A proxy that terminates TLS decrypts
> every request and response, session cookies and tokens included, on the proxy vendor's
> infrastructure — which defeats hosting the app on a sovereign provider. The CF router
> terminates TLS instead: STACKIT issues a certificate for each new custom-domain route once
> its DNS resolves to the CF load balancer (`<space>.apps.<suffix>` and the documented
> `console.apps.<suffix>` resolve to the same address). Allow up to 30 minutes; until then
> the shared domain's fallback certificate answers and browsers report a name mismatch.
> Wildcard certificates are not issued.
>
> A new record usually resolves within minutes; a changed record can take up to its old TTL.

For the concrete settings, see the provider file — Cloudflare's record settings are in [`cloudflare.md`](../custom-domain-dns-knowledge/references/dns-providers/cloudflare.md) of `custom-domain-dns-knowledge`.

**On a migration, mirror the old zone rather than inventing records.** Resolve the existing
hostnames first (`nslookup -type=A <old-host>`) and reproduce the same record types on the new
zone — DNS-only, whatever the old zone's proxy status. This catches, for example, a zone whose
apex is a CNAME rather than an A record.

**Verify against a resolver, never the provider's dashboard.** Recommendation panels lag
behind edits by minutes and will report records missing that already resolve worldwide. A
public resolver shows what visitors get:

```bash
nslookup -type=A     <host> 8.8.8.8
nslookup -type=MX    <domain> 8.8.8.8
nslookup -type=TXT   <domain> 8.8.8.8
```

A public resolver can still serve a cached answer, and the default lookup checks one IP
family only. To see what the zone itself says, query its **authoritative** nameservers, and
to catch an apex that answers differently over IPv4 and IPv6, request the site with both
`curl -4` and `curl -6` — both checks are in **Verification that catches this** in
[`custom-domain-dns-knowledge`](../custom-domain-dns-knowledge/SKILL.md).

### Phase 4 — Email and Anti-Spoofing Records

A domain that serves a web app is also a domain that can be **spoofed in mail**, and — if the
app has a legal notice — a domain that has to **receive** mail at the addresses that notice
names. Neither is optional, and both are routinely forgotten because the site works without
them.

**First, establish what actually sends.** Read the SMTP configuration of the app *and* of any
service that sends on its behalf (an identity/tenancy service sending invitation mail, for
example). Do not assume the app sends as its own domain — a common and correct setup is to
serve `app.example` while sending as `no-reply@company.com`. This determines the DMARC policy
you can safely set.

**The generic contract:**

| Record | When | Value shape |
| --- | --- | --- |
| **MX** | Domain must receive mail | Provider's inbound hosts |
| **SPF** (TXT at apex) | Domain receives or sends | One record only — see below |
| **DKIM** (TXT) | Provider signs outbound mail | Provider-generated key |
| **DMARC** (TXT at `_dmarc`) | **Always** | `v=DMARC1; p=…` |

Rules that hold regardless of provider:

- **Exactly one SPF record per domain.** Two are invalid and both fail. If the mail provider
  manages SPF for you, do not hand-add another — inspect first.
- **Order matters: enable mail routing *before* adding DMARC.** The provider writes MX and SPF
  when you enable it; adding your own SPF first collides with what it writes.
- **A domain that sends nothing should publish `p=reject`.** This is the strongest anti-spoofing
  posture and costs nothing precisely *because* nothing legitimate sends as that domain. Only
  relax it when you add a sender, and add that sender's SPF/DKIM first — under `p=reject` an
  unaligned sender is not filtered, it is **rejected**. See **Sending as the domain** below.
- **Never copy a DMARC record from the old domain on a migration.** They routinely carry a
  `rua=` pointing at a mail vendor the project has since replaced, so the copy is stale on
  arrival. Write a fresh one.
- **Do not point `rua=` at a human mailbox** — least of all one printed in a legal notice.
  Aggregate reports are daily machine-readable XML from every receiver on the internet. Use the
  provider's DMARC reporting product, or omit `rua` entirely (`v=DMARC1; p=reject` is valid
  and complete on its own).

> [!WARNING]
> **Never hand the user a DMARC record with a placeholder in it.** A value like
> `rua=mailto:<a mailbox you actually read>` gets pasted verbatim into the zone, where it is
> not a valid URI — no reports are ever sent, and stricter parsers discard the *whole record*,
> silently taking the `p=` policy with it. Emit either a complete record with a real value the
> user has already given you, or the tagless `v=DMARC1; p=reject`. This has happened; assume it
> will happen again.

**Receiving mail for the contact addresses.** If the legal notice names addresses on the
domain, they must actually deliver. Two constraints drive the design:

- **MX is per-domain, so inbound mail routing is all-or-nothing.** You cannot route
  `info@` through one provider and `legal@` through another on the same domain. Whichever
  provider you point MX at handles *every* address. Surface this before the user enables
  anything — it is often the deciding factor.
- **A legal notice may name an address on any domain.** If one address must stay off the
  chosen provider (confidentiality, data-processing concerns), the clean answer is to name a
  differently-domained address in the notice rather than to split MX, which is impossible.

**Check for an existing mail tenant before reaching for a forwarder.** If the destination
mailboxes already live in Google Workspace or Microsoft 365, add the domain *there* — as a
**secondary domain** (Workspace) or an **accepted domain** (M365) — and add each published
address as an alias on the user or group that already serves it. Mail is then delivered once, by
the tenant, with no third party on the path at all. On the data-protection axis that beats
forwarding outright, and it costs nothing: aliases on existing users and groups carry no licence,
and mail to any address you did not create is rejected as an unknown recipient instead of being
swallowed by a catch-all.

Pick a *secondary domain*, **not a domain alias**. A domain alias mirrors the primary domain, so
every existing user and group silently gains an address on the new domain. When a legal notice
names exactly two addresses, that is the wrong shape — and the console offers the wrong one first.

**Forwarding is the fallback**, for when there is no tenant to add the domain to. Two costs to
state before enabling:

- **Data protection.** A forwarder relays the message, so the provider sees sender, metadata and
  content *in transit*. (A hosted mailbox at the provider is a third shape again, and puts the
  content at rest with them.) Say which one is being set up, and for a project with a
  confidentiality regime (legal, medical, financial), raise it before enabling.
- **Deliverability.** A forwarder rewrites the envelope sender (SRS, the Sender Rewriting Scheme,
  which keeps SPF valid across the hop), so the relayed message arrives carrying the *forwarding
  domain's* reputation rather than the sender's — on a domain that is weeks old, on a newer TLD,
  with no sending history, that is a genuine handicap.

> [!WARNING]
> **Run a control test before blaming the mail path for spam filtering, and do not sell
> de-forwarding as a spam fix.** SRS rewriting is the usual first suspect, but moving from a
> forwarder to direct tenant delivery has been measured to change the verdict for no recipient.
> Send the same realistic enquiry, from the same external sender, minutes apart, to the new
> domain's contact address and to the equivalent address on a long-established domain. Identical
> verdicts mean the domain and mail path carry no weight — the sender or content is the variable.
> Migrate for the architecture (one processor fewer, a paragraph out of the privacy policy,
> send-as) and treat deliverability as a separate question with its own evidence.

Set the **catch-all to disabled**, so mail to unknown addresses is rejected at SMTP and the
sender gets a bounce. A catch-all with a "drop" action makes mistyped mail vanish silently
while the sender believes it was delivered — unacceptable for an address in a legal notice.

**Verifying delivery.** A spam-folder check is easy to run and easy to run invalidly. Three rules:

- **Never verify in a mailbox that has already marked mail from the test sender "not spam".** That
  signal is trained per user, not per organisation, so the trained mailbox shows an inbox delivery
  while every other recipient is still filtered. It is the one recipient whose result proves
  nothing — and it is usually the operator's own, which is exactly why it gets checked first.
- **A distribution group is not a recipient.** Delivery *to* the group says nothing about what its
  members see; each member's mailbox filters independently. Check a member who has never trained on
  the sender.
- **Send a realistic enquiry, not a probe.** A message subjected "Delivery test", saying it is safe
  to delete, carrying `mailto:` links and addressed to two role accounts at once, gets filtered on
  content — and then content cannot be separated from whatever you were trying to measure.

Read the verdict in the tenant's own message log (Google Workspace Email Log Search, Microsoft 365
message trace), not only in a mailbox. It gives the per-recipient outcome and the envelope sender, which is what says
*which* path the message actually took. Discount external relays among the recipients — a Slack or
Zapier ingest address on a group is handed off without spam filtering at all, so it inflates the
delivered count without being evidence of anything.

**Sending as the domain.** Receiving is usually the requirement; sending *as* the contact address is a separate build, and on a domain already publishing `p=reject` it must be completed or replies bounce. Three things are not obvious.

- **DKIM carries the alignment alone, so it is load-bearing.** A provider's "send as" (Gmail's *Senden als*, and its equivalents) keeps the *sending account's* primary address as the envelope sender. SPF therefore passes but aligns with that account's domain, not with the `From:` domain — DMARC accepts only because DKIM aligns, and DMARC needs just one aligned pass. Measured on a production domain: `spf=pass smtp.mailfrom=…@<sending-account-domain>` alongside `dkim=pass header.i=@<from-domain>` and `dmarc=pass (p=REJECT)`. Turning DKIM authentication off for such a domain does not degrade its outbound mail to spam; it has receivers reject it, with SPF unable to compensate.
- **An alias does not create a send-as identity.** Adding the alias in the admin console is not enough and is not a propagation delay — on the account measured, two *older* aliases were equally absent from the send-as list. It is added per person in the mail client's own account settings, and an alias that hangs on a **group** rather than a user also wants a confirmation code, which any group member can collect. Budget for per-person setup, not one switch.
- **Verify the DKIM TXT reassembles.** A 2048-bit key exceeds the 255-character limit for a single TXT string, so it is published as several chunks. Join them and check that `p=` decodes as base64 to a 294-byte DER SubjectPublicKeyInfo, rather than trusting that the paste survived.

Test with a **throwaway alias on your own account** — never by moving a published address. An address named in a legal notice has to keep receiving, and parking it on the tester's account silently diverts it for the duration. DKIM signing is configured per *domain*, so any local part on the domain proves exactly the same thing.

Finally, expect the first outbound message to be filed as spam even with all three checks passing. A domain that has never sent has no sending reputation, and authentication is necessary rather than sufficient. Reputation accrues from in-thread replies to people who wrote first, which is why a new domain's send-as should start there and not with anything outbound.

Provider mechanics: [`cloudflare.md`](../custom-domain-dns-knowledge/references/dns-providers/cloudflare.md) of `custom-domain-dns-knowledge`.

### Phase 5 — Smoke Test

Once the user confirms the DNS records have been saved:

```bash
# Live
curl -sI https://<custom-domain> | head -3
curl -sI https://www.<custom-domain> | head -3

# Preview
curl -sI https://preview.<custom-domain> | head -3
```

Expect `HTTP/2 200` (or a `307`/`308` redirect to HTTPS which then resolves to 200).

> [!IMPORTANT]
> **On a migration, a 200 proves nothing.** The old build serves the new hostname perfectly
> well — CF routes by `Host` header, so the app answers on any mapped route regardless of what
> it believes its own origin to be. What you must prove is that the *canonical origin flipped*,
> and that only becomes true after a deploy carrying the new build-time URL and CI variables.
>
> Request a **protected route** and read the redirect it issues:
>
> ```bash
> curl -s -o /dev/null -D - "https://<new-domain>/<protected-path>" | grep -iE '^HTTP/|^location:'
> ```
>
> The `Location` **and any `callbackUrl`/`redirect_uri` inside it** must carry the new domain.
> If either still shows the old one, the deploy has not landed or a variable was missed — go
> back to the Origin Inventory. This single check catches the whole class of "DNS moved but the
> app didn't".

The final proof is a **real interactive sign-in**, which `curl` cannot perform: it exercises
the IdP authorize → callback → session round trip against the newly registered redirect URIs.
Ask the user to do it and to confirm before you proceed to retirement.

Report the results and confirm all routes are live.

### Phase 6 — Redirects From the Old Domain (migrations only)

Old links outlive the cutover: bookmarks, external references, and — the one that actually
hurts — **pending invitation or password-reset links already sitting in people's inboxes**,
carrying the old origin plus a one-time token the recipient cannot recover. Unmapping the old
routes kills them.

The fix is an edge redirect on the old zone, which needs no origin behind it:

- `preview.<old>/*` → `preview.<new>/$1` (list this rule **first**, or preview traffic lands
  on live)
- `<old>/*` and `www.<old>/*` → `<new>/$1`

Two requirements: **preserve path *and* query string** (the query string is what carries
`?token=…`), and keep the old zone's DNS records **proxied**, since a DNS-only record bypasses
the edge and no rule runs. This is the one place a record stays proxied: the old zone serves
nothing but redirects, so the edge sees redirect requests, never the app's traffic. Keep the
old zone — do not delete it.

> [!CAUTION]
> **Enable these only after the new origin is deployed and verified.** While the app still
> believes its canonical origin is the old domain, the redirect closes a loop: user hits the new
> domain → app redirects to the old domain → edge redirects back to the new one → forever
> (`ERR_TOO_MANY_REDIRECTS`), on live. This is the single most damaging ordering mistake in the
> whole skill.

Prefer `301` for a deliberate permanent move, but note it is cached hard by browsers and awkward
to walk back; `302` for the first days, promoted to `301` once confident, is a reasonable hedge.

### Phase 7 — Retire the Old Domain (migrations only)

Only after Phase 5's sign-in confirmation and Phase 6's redirects are live:

```bash
cf unmap-route <live-app>    <old-domain>
cf unmap-route <live-app>    <old-domain> --hostname www
cf unmap-route <preview-app> <old-domain> --hostname preview
```

Then strip the old redirect and post-logout URIs from the IdP clients — added alongside the new
ones in the Origin Inventory step and deliberately kept until now.

Do **not** delete the old zone at the DNS provider, and do not `cf delete-domain` if anything
still resolves through it: Phase 6's redirect rules live on that zone and are what keep old
links working. `cf delete-domain` is only appropriate when the redirects have been retired too.

If you skipped Phase 6, check the identity/tenancy service for **outstanding invitations** before
unmapping and re-issue any that carry the old origin.

### Handing a hostname to another project

When the old hostname is not being retired but **transferred** — a marketing site taking the apex,
say — the danger is the mirror image of Phase 6's redirect loop:

> [!CAUTION]
> **Removing the DNS record for a host the deployed app still treats as canonical breaks sign-in,
> even though the app serves fine on its new host.** The app redirects `/<protected>` to
> `<canonical>/sign-in`, and if `<canonical>` no longer resolves the user hits a dead name. The new
> hostname returning 200 hides this completely — only the redirect target reveals it.

So transfer a hostname **only after** the deploy that moves the app's canonical origin off it. The
safe order is: new host mapped and serving → deploy → verify the redirect carries the new origin →
*then* the old record is free to repoint.

**Emergency lever if it happens anyway.** The canonical origin usually lives in a runtime env var,
so it can be flipped without a release:

```bash
cf set-env <app> NEXTAUTH_URL https://<new-host>   # whatever the app's canonical-origin var is
cf restart <app>                                    # restart, NOT restage - env vars need no rebuild
```

This restores sign-in in about a minute. It is a **partial** fix and must be described as one:
build-time inlined values (`NEXT_PUBLIC_*` and equivalents) still point at the dead host, so
**logout and newly generated invitation links stay broken** until a real deploy. Tell the user not
to issue invitations in that window — the recipient gets an unresolvable URL and cannot recover the
token. It also creates no drift if the CI variable already holds the same value; check that, and
say so, rather than leaving an unexplained manual override on a production app.

## Loop Exit Conditions

- ✅ All three `curl` checks return 200 (or successful redirect chain)
- ✅ *Migration:* the protected-route redirect carries the NEW origin in both `Location` and any nested `callbackUrl` (Phase 5)
- ✅ *Migration:* the user confirms an interactive sign-in on the new domain
- ✅ *Mail:* `MX`, SPF, DKIM and DMARC all resolve from a public resolver, and a test mail to a contact address lands in the destination inbox rather than its spam folder — see **Verifying delivery** for what makes that test valid
- ❌ CF `map-route` fails with "domain not found" → re-run `cf create-domain` first
- ❌ DNS resolves but connection times out → check CF route mapping with `cf routes`
- ❌ Redirect loop → a record is proxied and forwards plain HTTP to origin; switch it to DNS only
- ❌ Redirect loop **on the new domain after enabling old→new redirects** → the app's canonical origin has not flipped yet; disable the rules, deploy, re-enable (Phase 6)
- ❌ New domain serves but sign-in leaves for the old one → an entry in the Origin Inventory was missed (Phase 0b)
- ❌ Same error repeats 3+ times → explain to user and suggest manual intervention

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `The domain is invalid` on `map-route` | Domain not yet registered in CF org | Run `cf create-domain <org> <domain>` first |
| 522/523 or connection timeout | CF has no route matching `Host: <domain>` | Verify with `cf routes`; re-run `map-route` |
| Browser redirect loop | A proxied record forwards plain HTTP to origin | Records should be DNS only (Phase 3); on a proxied redirect zone, set the encryption mode to Full |
| Routes disappear after redeploy | `manifest-live.yml` / `manifest-preview.yml` have no `routes:` block | Add declarative routes to both manifests (Phase 1) |
| Apex CNAME rejected by DNS provider | Provider doesn't support CNAME at root | Use a provider with CNAME flattening (e.g. Cloudflare) or an ANAME/ALIAS record |
| Apex works over IPv6 but serves the wrong host — or fails TLS — over IPv4 | A literal `A` record sits beside a flattened/ALIAS apex and wins for IPv4 only | Delete the `A` row; see [`custom-domain-dns-knowledge`](../custom-domain-dns-knowledge/SKILL.md) |
| Zone changed on its own after a hosting change | DNS host also sells hosting; its provisioning rewrote the zone on a lifecycle event | Re-read the zone after every hosting change on that account; prefer a DNS host that sells no hosting |
| Preview route serves live app | Wrong `--hostname` in `map-route` | Check `cf routes`; remap with correct hostname and space |
| New domain serves 200 but sign-in redirects to the OLD domain | Canonical origin is build-time inlined and/or in a CI variable — DNS and routes alone don't move it | Work the Origin Inventory (Phase 0b), then redeploy; verify with the protected-route check in Phase 5 |
| `ERR_TOO_MANY_REDIRECTS` on the new domain after enabling old→new redirects | Redirects enabled before the app's canonical origin flipped | Disable the redirect rules, deploy the new origin, re-enable (Phase 6 ordering) |
| Pending invitation / reset links dead after cutover | Links embed the old origin plus a one-time token | Keep the old zone with query-preserving edge redirects (Phase 6); otherwise re-issue outstanding invitations |
| DMARC record present but no reports, or policy ignored | A placeholder was pasted literally into `rua=`; a malformed tag can void the whole record | Use `v=DMARC1; p=reject` or a real reporting address — never emit a placeholder |
| Both SPF records fail | Two SPF TXT records at the apex (one hand-added, one provider-managed) | Delete the hand-added one; exactly one SPF per domain |
| Mail to a mistyped address vanishes silently | Catch-all enabled with a "drop" action | Disable catch-all so unknown addresses bounce at SMTP |
| Delivery test "passes" but colleagues still don't see the mail | The mailbox checked had already marked the test sender "not spam"; that signal is per user, not per organisation | Retest with a recipient who has never trained on the sender; for a group, check members, not the group |
| External mail to the contact addresses lands in spam | Not necessarily the mail path — a probe-shaped message from a free-provider address to a public role address is filtered on content alone | Retest with a realistic enquiry, one recipient, plus a control to the equivalent address on the pre-existing domain, before changing any infrastructure |
| An alias that exists in the admin console is missing from the mail client's "send as" list | Aliases do not populate that list, and this is not propagation delay | Add it per user in the client's account settings; a group alias additionally needs a confirmation code, which any member can collect |
| Replies sent as the domain bounce outright rather than landing in spam | Provider send-as keeps the account's primary address as envelope sender, so SPF aligns elsewhere and DKIM alone satisfies DMARC — with DKIM off, `p=reject` rejects | Keep DKIM authentication on for the domain; confirm `dkim=pass header.d=<domain>` before anyone relies on send-as |
| Provider dashboard says records are missing, but mail/web works | Recommendation panels and managed-record lists lag behind edits | Verify with `nslookup` against a public resolver; ignore the panel |
| Can't find a provider feature where the docs say it is | Vendors relocate features between account and zone scope | Check the vendor's current docs rather than the UI you remember — see the Cloudflare reference |
| TLS handshake fails on a two-level host, first-level hosts fine | The record is proxied, and the edge certificate covers the apex + one subdomain level only | Switch the record to DNS only (the CF router issues a per-route certificate), or flatten to a single label — see **Choosing hostnames** |
| Certificate name mismatch right after mapping a route | The provider has not yet issued the route's certificate; the shared domain's fallback certificate answers | Wait up to 30 minutes after the DNS record resolves to the CF load balancer, then re-check with `curl -vI https://<host>` |
| `Host must be either "*" or contain only alphanumeric characters, "_", or "-"` | CF route hostnames are a single label; `--hostname preview.app` is invalid | Register the two-level host as its own CF domain, then map the remaining label (Phase 2) |
| `domain … cannot be created because … is already reserved by a route` | A route already holds the name you are registering as a domain | `cf unmap-route` + `cf delete-route`, then `cf create-domain` — create the domain first next time |
| New host serves 200, but sign-in dies on a name that doesn't resolve | A DNS record was removed for a host still used as the deployed app's canonical origin | `cf set-env <canonical-origin-var>` + `cf restart` to restore sign-in, then deploy properly — see **Handing a hostname to another project** |
| A redirect rule's name describes a target it no longer redirects to | Rule renamed nowhere when the target changed | Update the name with the target; a stale name is trusted and misleads more than a generic one |
