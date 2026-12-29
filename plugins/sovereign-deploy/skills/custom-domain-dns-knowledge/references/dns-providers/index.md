# DNS providers

One file per DNS provider: how that provider behaves, whatever serves the site.
Everything provider-neutral lives in [`../../SKILL.md`](../../SKILL.md): the three ways
around the apex-CNAME problem, the stray A record that splits an apex by IP family, the
vendor that is registrar, DNS host and hosting provider at once, and the verification
that catches these. What a hosting target adds — which hostnames, the order of its
phases, why a record must not be proxied there — is in that target's custom-domain
skill (`cloud-foundry-custom-domain`, `bunny-custom-domain`), which links the provider
file where it needs it.

Pick the file by the zone's nameservers (`dig +short NS example.com`).

## Providers

| The nameservers are | Provider | File | Apex | Proxy | Inbound mail |
| --- | --- | --- | --- | --- | --- |
| `*.ns.cloudflare.com` | Cloudflare | [`cloudflare.md`](cloudflare.md) | CNAME flattening | Per record; off for a target that terminates TLS itself | Email Routing, which forwards |
| `ns1.dns-parking.com` / `ns2.dns-parking.com` | Hostinger | [`hostinger.md`](hostinger.md) | `ALIAS` | None | Hosted mailboxes |
| `nsNN.ovh.net` / `dnsNN.ovh.net` | OVHcloud | [`ovhcloud.md`](ovhcloud.md) | **None**: move the DNS, or use `www` | None | Hosted mailboxes |
| `kiki.bunny.net` / `coco.bunny.net` | Bunny DNS | [`bunny-dns.md`](bunny-dns.md) | `PullZone` or `FLATTEN` | Per record, off by default | None |

Hostinger and OVHcloud are also registrars and hosting vendors, which is the hazard of
`SKILL.md`; Hostinger's file has the worked incident.

## What each file answers

In this order, each under headings of its own (`ovhcloud.md` and `bunny-dns.md` use the
headings of `hostinger.md`, slightly adapted):

| Question | In `cloudflare.md` | In `hostinger.md` |
| --- | --- | --- |
| Which record types the apex and subdomains support, whether the provider proxies, and what that means for certificates | *Certificate coverage — only for proxied records*, *Web records* | *Record types*, *It proxies nothing, and hosts mail rather than forwarding it* |
| Where inbound mail routing lives, and whether it forwards or hosts | *Email Routing (receive + forward)* | *It proxies nothing, and hosts mail rather than forwarding it* |
| Which records it manages for you, and what it writes without being asked | *The records Cloudflare writes*, *DMARC* | *Which records it manages for you — the hazard* |
| Whether it can redirect at the edge, keeping the query string, without an origin | *Redirect Rules (old domain → new domain)* | *Edge redirects* |

*To add a provider: create `<provider>.md` next to these, answer the four questions in
this order, keep it free of any one hosting target's steps, and add a row above. A
lesson that holds for every provider goes into `SKILL.md` instead, with the provider's
file as its worked example. Sketch for **AWS Route 53 + CloudFront**, if adopted: apex
via an `ALIAS` record rather than CNAME flattening, no proxy toggle (distribution
fronting is explicit), inbound mail via SES receipt rules or WorkMail rather than a
forwarding product, and redirects via a CloudFront Function or an S3 redirect bucket
rather than a rules engine.*
