# Cloudflare — provider mechanics

Concrete instantiation of the generic contract in [`../../SKILL.md`](../../SKILL.md),
one of the provider files listed in [`index.md`](index.md).
Everything here is Cloudflare-specific and holds whatever serves the site; the *reasons*
live in the knowledge base, and what a hosting target adds — which hostnames, in which
order — in that target's custom-domain skill.

> [!WARNING]
> **Cloudflare relocates features between account scope and zone scope.** Treat every
> navigation path below as "last known good", verify against
> [developers.cloudflare.com](https://developers.cloudflare.com) when a menu isn't where this
> says, and update this file when you find it moved. The Email Routing move (below) cost a
> full round trip of confused searching precisely because a path was remembered rather than
> checked.

---

## Certificate coverage — only for proxied records

Web records are DNS only (below), so the hosting target terminates TLS with its own
certificate and this section does not apply to them. It applies to a **proxied** record — in
practice the retired zone that serves redirect rules — and to anyone tempted to switch proxying
back on.

Free **Universal SSL** covers the zone apex and **first-level subdomains only**. From the docs:

> "Universal SSL certificates cover your root domain (for example, `example.com`) and first-level
> subdomains (for example, `www.example.com`)." … "For full setup zones that need coverage beyond
> first-level subdomains, use Total TLS or advanced certificates."

So `app.example.com` gets a certificate and `preview.app.example.com` does not — the latter fails
the TLS handshake with no HTTP response at all, while DNS and the target's route look perfectly
correct.
The signature is a first-level host working and a two-level host silently failing:

```bash
curl -sv https://preview.app.example.com 2>&1 | grep -i "handshake"
# schannel: failed to receive handshake, SSL/TLS connection failed
```

Fix by flattening to one label (`preview-app.example.com`) or paying for **Total TLS** / **Advanced
Certificate Manager**. Decide the hostnames before mapping anything to them (for Cloud Foundry:
**Choosing hostnames** in `cloud-foundry-custom-domain`).

## Web records

| Setting | Value |
| --- | --- |
| Record type | `CNAME` for the apex and every subdomain — Cloudflare does CNAME flattening, so no ANAME/ALIAS needed |
| Target | The hostname the hosting target names: `<cf-space>.apps.<cf-domain-suffix>` for a Cloud Foundry route, the site's `*.b-cdn.net` host for Bunny |
| **Proxy status** | **DNS only** (grey cloud) on every record that points at a target which terminates TLS itself — a proxied record would decrypt the site's traffic on Cloudflare's edge and put a second CDN in front of the target |
| TTL | `Auto` |

CNAME flattening at the apex works with DNS-only records too. Confirm that no record is
proxied: a public `A` lookup must return the address the target's own hostname resolves to,
not a Cloudflare address:

```bash
nslookup -type=A <domain> 8.8.8.8   # 104.21.x / 172.67.x = still proxied
```

The zone's **SSL/TLS encryption mode** has no effect on DNS-only records. It matters only on a
proxied redirect zone, where anything but **Full** forwards plain HTTP and loops.

---

## Email Routing (receive + forward)

Cloudflare's inbound product. It **forwards** to mailboxes hosted elsewhere; it does not host
mailboxes, and it cannot send *as* the domain.

> [!IMPORTANT]
> **Check first whether this is needed at all.** If the destination mailboxes already live in a
> Google Workspace or Microsoft 365 tenant, adding the domain there as a secondary/accepted domain
> and aliasing the addresses keeps Cloudflare off the mail path entirely — no processor in transit,
> no SRS envelope rewriting, and replies can go out *as* the domain, which Email Routing cannot do.
> Email Routing is the right answer when there is no such tenant; it is the fallback, not the
> default. For the full weighing, see **Receiving mail for the contact addresses** in
> `cloud-foundry-custom-domain`.

**Where it lives: `Compute → Email Service → Email Routing`, at ACCOUNT scope.**

This is the trap. It is *not* under the zone's own **Email** section — a zone shows only
**DMARC Management** and **Email Security** there. Cloudflare consolidated its four email
products (Email Routing, Email Service, Email Security, DMARC Management) in April 2026 and
moved Routing to account scope. From inside a zone you must go **Back to Domains** first, then
find **Compute** in the account navigation, then pick the domain from within Email Routing.

If **Compute** is absent from the account nav, it is a role restriction on the account, not a
zone problem — Email Routing needs an account-level role, and a DNS-only member won't see it.

### Setup order

1. **Onboard Domain** → select the zone. Requires the zone to use Cloudflare DNS.
2. **Destination Addresses** → add the real mailboxes that will receive. Cloudflare mails a
   verification link to each; they stay `Pending` and are **not selectable as a rule target**
   until clicked. Links expire — resend from the `···` menu. Destination addresses are
   **shared across every zone on the account**.
3. **Routing rules** → **Create routing rule** → custom address local part → action *Send to
   an email* → a verified destination.
   **There is no separate "custom addresses" screen** — in the current UI a custom address
   *is* a routing rule.
4. Leave the **Catch-all** rule `Disabled` (its default action is *Drop*, which makes mistyped
   mail vanish silently instead of bouncing).
5. **Then** add DMARC (see below) — after Cloudflare has written MX and SPF.

### The records Cloudflare writes

Onboarding writes these itself and marks them **Locked**:

```dns
<domain>                        MX   49/52/55  route1|2|3.mx.cloudflare.net
<domain>                        TXT  "v=spf1 include:_spf.mx.cloudflare.net ~all"
cf2024-1._domainkey.<domain>    TXT  "v=DKIM1; h=sha256; k=rsa; p=…"
```

Accept them. **Do not hand-add an SPF record** — you would end up with two and both would be
invalid.

**Locked records surface in `DNS → Records` only after a delay** (they appear with a padlock,
`DNS only`, and are managed from Email Routing → Settings). During that window the zone's
record count and the "Email cannot reach @… addresses" recommendation both still show the
pre-onboarding state, which reads exactly like a failure. It isn't — confirm with a resolver:

```bash
nslookup -type=MX  <domain> 8.8.8.8
nslookup -type=TXT <domain> 8.8.8.8
```

---

## DMARC

Not written by Email Routing — add it yourself at `DNS → Records → Add record`, **after**
onboarding so it doesn't race the managed SPF:

```text
Type: TXT    Name: _dmarc    Content: v=DMARC1; p=reject
```

`p=reject` is correct for a domain nothing sends as. Cloudflare provisions a DKIM key
regardless, so if you later send through Cloudflare, `p=reject` still passes.

For aggregate reports, use the zone's **Email → DMARC Management** rather than a `rua=`
pointing at a human mailbox: it provisions its own reporting address, writes the record, and
renders the reports instead of dropping daily XML into an inbox.

---

## Redirect Rules (old domain → new domain)

Zone (**the old domain's zone**) → **Rules → Overview** → **Create rule** → **Redirect Rule**.
These execute at the edge, so the old zone needs no working origin behind it — but its DNS
records must remain **Proxied**.

Simplest form is the **wildcard pattern** matcher, where `${1}` carries the captured path. One
rule per hostname:

| Request URL | Target URL |
| --- | --- |
| `https://preview.<old-domain>/*` | `https://preview.<new-domain>/${1}` |
| `https://<old-domain>/*` | `https://<new-domain>/${1}` |
| `https://www.<old-domain>/*` | `https://<new-domain>/${1}` |

Each rule: **Status code `301`**, **Preserve query string: on**.

List the preview rule **first**. With explicit hostnames the patterns are disjoint so order is
technically irrelevant — but if anyone later generalizes the apex rule to
`https://*.<old-domain>/*` it swallows preview and sends those users to live. First position
makes that mistake harmless.

These patterns match `https://` only, so confirm **SSL/TLS → Edge Certificates → Always Use
HTTPS** is enabled or plain-HTTP requests never reach the rules.

To collapse apex and `www` into one rule, use a custom filter expression instead —
`http.host in {"<old-domain>" "www.<old-domain>"}` with a **Dynamic redirect** target of
`concat("https://<new-domain>", http.request.uri.path)`.

**Preserve query string is the whole point** — it is what carries `?token=…` on pending
invitation links.

Name each rule so a stranger finding this zone — no origin behind it, only redirects — understands
why it exists: `Domain migration: <old-host> -> <new-host>`. If a target ever changes, **change the
name with it**; a name describing a redirect the rule no longer performs is trusted and misleads
more than a generic one would.

Order matters where the old domain served a sign-in: enabling these before the app's canonical
origin has moved to the new domain creates a live sign-in redirect loop (for Cloud Foundry: the
Phase 6 ordering warning in `cloud-foundry-custom-domain`).
