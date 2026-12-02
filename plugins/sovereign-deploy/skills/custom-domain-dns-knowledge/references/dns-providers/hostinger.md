# Hostinger — provider mechanics

Concrete instantiation of the generic contract in [`../../SKILL.md`](../../SKILL.md),
one of the provider files listed in [`index.md`](index.md).
Everything here is Hostinger-specific; the *reasons* live in the knowledge base.

Hostinger is a registrar, a DNS host and a hosting vendor at once, which is the
configuration the knowledge base warns about — read **A vendor that is registrar, DNS host
*and* hosting provider** there before working on a zone hosted here.

---

## Record types

| | |
| --- | --- |
| Apex | **`ALIAS`** row naming the target hostname — Hostinger's nameservers resolve it and serve the result as A *and* AAAA |
| Subdomains | ordinary `CNAME` |
| Explicit `A`/`AAAA` | supported, but never needed for an apex pointing at a named host — and see the hazard below |
| Nameservers | `ns1.dns-parking.com` / `ns2.dns-parking.com` (the name is the parking product's, not a sign the domain is parked) |

An ALIAS and an A record cannot coexist at one name. hPanel enforces this:

```text
DNS record validation error : RRset example.com IN ALIAS must not be used with A on the same name.
```

The constraint is on the *combination*, so it is symmetric — it refuses the ALIAS beside an
existing A just as it refuses the A beside an existing ALIAS. That symmetry is a useful
forensic tool: if a zone holds both, whichever one you did not create by hand was written
after the other, by something that is not the UI.

## It proxies nothing, and hosts mail rather than forwarding it

There is no proxy toggle — an ALIAS or CNAME here is plain DNS, so a target's own
certificate and cache policy apply unmodified. Inbound mail is hosted (`mx1`/`mx2.hostinger.com`),
not forwarded, with SPF at the apex, `hostingermail-{a,b,c}._domainkey` CNAMEs for DKIM, and
`autodiscover`/`autoconfig` CNAMEs for client setup. Mail therefore has no dependency on
where the website points, and repointing a site never needs an MX change.

## Which records it manages for you — the hazard

**Deleting the last web app attached to a domain makes Hostinger inject `A @ → 2.57.91.91`
(its parking address) into that domain's zone**, even when the apex already holds an ALIAS
pointing at a third party, and even though hPanel itself refuses that combination.

*Seen 2026-09-11 on `example.com`,* whose apex had been an ALIAS to
`example-org.github.io` since 2026-09-03, serving a GitHub Pages site correctly
over both families for eight days. Deleting a retired WordPress app — no DNS change made by
anyone — produced the injected row within the hour. The zone then answered A from parking
and AAAA from the ALIAS: IPv6 visitors kept reaching the site, every IPv4 visitor got the
parking host, and because parking holds no certificate for the domain while Pages enforces
HTTPS, browsers failed the TLS handshake instead of rendering the parking page. The site
read as entirely dead while testing healthy from any IPv6-preferring client. Deleting the
injected row restored service in minutes; nothing else in the zone changed.

Reproduction:

1. Point a domain's apex at a third party with an `ALIAS` row.
2. Attach any web app to the same account, then delete it.
3. An `A` row to `2.57.91.91` appears at the apex, beside the ALIAS.
4. Adding that same row by hand is refused by the validator.

So, on any Hostinger-hosted zone:

- **An apex `A` or `AAAA` row is always wrong.** Nobody can have added one through hPanel,
  it cannot coexist with the ALIAS, and shadowing the ALIAS for one IP family is the only
  thing it can do. Delete it rather than reasoning about its value.
- **Re-read the zone after any hosting change on the account**, including changes to web
  apps on unrelated subdomains, and verify over IPv4 specifically:

  ```bash
  dig +short @ns1.dns-parking.com example.com A     # the target's addresses, nothing else
  curl -sS -4 -o /dev/null -w '%{http_code}\n' https://example.com/
  ```

- **`2.57.91.91` answers plain HTTP with a "Parked Domain name on Hostinger DNS system"
  page and holds no certificate.** Recognize the address: it is the fingerprint of this
  failure, and an `http://` request is the only way to see it.

## Edge redirects

None — there is no rules engine. A `www` → apex redirect has to come from the serving
target (GitHub Pages does it automatically for a `www` CNAME; a PaaS needs its own route
and redirect).
