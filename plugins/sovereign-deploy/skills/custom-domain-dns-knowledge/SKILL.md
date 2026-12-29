---
name: custom-domain-dns-knowledge
description: >-
  Shared knowledge base for pointing a custom domain at a hosting target — how providers
  solve the apex-CNAME problem (flattening vs ALIAS/ANAME vs explicit A/AAAA), why a stray
  A record beside a flattened apex hijacks one IP family and hides from the other, the
  hazard of a vendor that is registrar, DNS host and hosting provider at once, and the
  verification that actually catches these. Not invoked directly.
user-invocable: false
---

# Custom Domain DNS Knowledge Base

Shared reference for the custom-domain skills in this plugin.
`cloud-foundry-custom-domain` and `bunny-custom-domain` both read this file; a
future custom-domain skill for another target should too. The mechanics below
are true regardless of what serves the site, so they are defined here once
rather than restated per target.

How one provider behaves, whatever serves the site, is one file per provider,
listed in [`references/dns-providers/index.md`](references/dns-providers/index.md):
Cloudflare, Hostinger, OVHcloud and Bunny DNS today. A provider file holds nothing of one hosting
target's steps; those stay in that target's skill, which links the file.

---

## The apex cannot be a CNAME, and how providers work around it

A CNAME may not coexist with any other record at the same name, and a zone apex
must carry SOA and NS — usually MX and SPF too. So `example.com` cannot be a
CNAME, while `www.example.com` can. Providers solve this three ways:

| Approach | Examples | What the zone holds |
| --- | --- | --- |
| **CNAME flattening** | Cloudflare, Bunny DNS (`FLATTEN`) | A literal `CNAME` row at the apex (Bunny DNS: a `FLATTEN` row), resolved at query time |
| **ALIAS / ANAME** | Hostinger, DNSimple, Route 53 (`ALIAS`), Bunny DNS (`PULLZONE`) | A provider-specific row naming the target hostname (Bunny DNS `PULLZONE`: naming a Bunny pull zone) |
| **Explicit `A`/`AAAA`** | any provider | Hard-coded addresses copied from the target's docs |

**The first two are strictly better, and it is worth insisting on one.** They
name the *target*, so the addresses stay correct on their own when the target
changes them. Explicit A/AAAA are a snapshot: GitHub Pages' four addresses or a
PaaS router's IPs are stable until they are not, and eight hand-copied rows rot
silently. Reach for explicit records only when the provider offers nothing else.

The cost is portability — ALIAS/ANAME is a provider feature, not standard DNS,
so it does not survive a nameserver move to a provider without it. Check for the
equivalent feature before moving a zone, under whichever name that provider uses.

## A stray A record beside a flattened apex hijacks one IP family only

Flattening answers both families from one row: A queries get the target's IPv4
addresses, AAAA queries its IPv6. **Add a literal A record beside it and the
zone starts answering A from that record while AAAA still comes from the
flattened row** — the apex now points at two different hosts at once, split by IP
family.

This is a nasty failure shape for three compounding reasons:

- **It tests healthy from anywhere that prefers IPv6.** Half your machines say
  the site is fine. `curl` without `-4`, a dual-stack office network, and most
  monitoring defaults can all miss it entirely.
- **It usually presents as a dead site rather than a wrong one.** If the real
  target enforces HTTPS, browsers go straight to `https://`, and the hijacking
  host almost never holds a certificate for the domain — so the visitor gets a
  TLS handshake failure, not a page that would have named the culprit. Only an
  explicit `http://` request reveals what is actually answering.
- **Providers that support flattening reject the combination in their UI**, which
  means the state usually cannot be reached by hand and therefore reads as
  impossible when you inspect the zone. See the next section for how it gets
  there anyway.

## A vendor that is registrar, DNS host *and* hosting provider will write to your zone

When one company sells you the domain, hosts its DNS, and also runs hosting
products, its provisioning automation treats your zone as part of its own
product state. **Hosting lifecycle events then become DNS changes**, including on
domains whose apex points somewhere else entirely.

The rule such automation applies is some version of *"no website of ours is
attached to this domain, therefore park it"* — and that inference is unsafe. An
apex ALIAS naming a third-party host is explicit evidence the domain is in
active use elsewhere. The check belongs on the zone, not on the hosting account.

Two properties make it worse than an ordinary vendor bug. The automation writes
through a path that **bypasses the provider's own record validation**, so it can
produce a combination the UI defines as invalid. And it does so **silently** —
no notification, and often no visible log — so the zone simply differs from what
you left, with nothing to say when or why.

Practical consequences:

- **Prefer a DNS host that sells you no hosting.** Separating registrar/DNS from
  the serving path removes the automation's reason to touch the zone at all.
  This is the durable fix; everything below is mitigation.
- **When they are the same vendor, treat every hosting lifecycle event as a DNS
  change.** After creating or deleting any hosting product on that account —
  including ones on unrelated subdomains — re-read the zone before considering
  the change done.
- **Know what your zone's record types should be**, not just its answers. In a
  zone where every address answer is flattened, a literal A row appearing at any
  name is by definition something the automation wrote.
- **Deleting the hosting product does not delete its DNS.** Retiring a site is
  two separate acts, and the automation may substitute its own records for the
  ones it removes.

Worked incident, with the provider specifics and the exact reproduction:
[`references/dns-providers/hostinger.md`](references/dns-providers/hostinger.md).

## Moving a zone to another DNS host

Sometimes the apex forces the move: the current host offers neither flattening nor
`ALIAS`. Registration and mailboxes can stay where they are; only the nameservers change.

- **Take the record list from the old host's control panel** (zone export or text view).
  DNS cannot be asked for all names of a zone, so a scan by the new host, or your own
  lookups, finds only the names someone thought of. **DKIM selectors are the usual loss**,
  and the loss is quiet: mail still arrives, while outgoing mail loses its signature and,
  under a DMARC policy of `quarantine` or `reject`, may end up in spam. *(Seen
  2026-12-28: a scan took over 7 of 9 records and missed both DKIM `CNAME`s.)*
- **Compare old and new before switching**, by asking each side's nameserver directly for
  every record: `nslookup -type=<type> <name> <nameserver>`.
- **Switch DNSSEC off first** if the registry holds a `DS` record. DNSSEC signs a zone's
  answers so that a resolver can detect forged ones. The `DS` (delegation signer) record is
  the fingerprint of the zone's signing key. It sits at the registry, not in the zone, and
  is entered through the registrar. While it exists, validating resolvers accept only
  answers signed with that key, so it must always match the nameservers in use. Wait until
  the record is gone, then for its TTL as well (one day for `.com`), and only then change
  the nameservers. Otherwise validating resolvers answer `SERVFAIL`, and website and mail
  are unreachable for everyone behind them.
- **Wait again before entering the new host's `DS` record**: as long as the registry's `NS`
  records may be cached, two days for `.com`. A resolver that still asks the old
  nameservers gets unsigned answers, and with a `DS` record in place it rejects them:
  `SERVFAIL` again, this time after a switch that looked finished. The registry and the
  large public resolvers showing the new nameservers does not shorten the wait; other
  resolvers may have cached the old ones minutes before the switch.
- **Do not check for DNSSEC with `nslookup` on Windows.** It does not know the type `DS`
  (`unknown query type: DS`, easily lost when stderr is discarded), looks up `A` instead,
  and the result reads like "no DS record". *(Seen 2026-12-28.)* Use
  `dig +short DS example.com`, or without `dig`:

  ```bash
  curl -s "https://dns.google/resolve?name=example.com&type=DS"   # an "Answer" = DNSSEC is on
  ```

- **Do not run both hosts' nameservers side by side** to split the records, mail here and
  website there. A resolver asks any one of the listed nameservers and takes its answer as
  final, so every nameserver has to hold the complete zone.
- **Keep the old zone** until the new one has served for a few days: it is the way back.
- **Afterwards, the old host's automation no longer reaches the live zone.** If it still
  hosts the mail, its record changes have to be copied by hand.

## Verification that catches this

Check **both families explicitly** — the default resolution order is exactly
what hides a split apex:

```bash
curl -sS -4 -o /dev/null -w 'v4 %{http_code} %{remote_ip}\n' https://example.com/
curl -sS -6 -o /dev/null -w 'v6 %{http_code} %{remote_ip}\n' https://example.com/
```

Query the **authoritative** nameservers, not a public resolver, when you want to
know what the zone says rather than what is cached:

```bash
dig +short @ns1.provider.net example.com A
dig +short @ns1.provider.net example.com AAAA
dig +short @ns1.provider.net example.com CNAME
```

Two tells worth recognizing in the answers:

- **Different addresses on consecutive queries** means the row is flattened
  against a load-balanced target, not a static A record — useful for telling
  what kind of row you are actually looking at when the UI is ambiguous.
- **The same addresses in shuffled order** is ordinary round-robin over a stable
  set, which is what a flattened apex against a fixed target looks like.

Also flush the local DNS cache before believing a failure: a lookup made before
a record existed leaves a cached negative answer that outlives the fix, and the
signature is contradictory — `dig` resolves the name while `curl` reports
`Could not resolve host`. Flush with `ipconfig /flushdns` (Windows),
`sudo dscacheutil -flushcache` (macOS) or `resolvectl flush-caches` (Linux).
