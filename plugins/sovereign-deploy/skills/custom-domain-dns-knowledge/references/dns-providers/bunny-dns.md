# Bunny DNS — provider mechanics

Concrete instantiation of the generic contract in [`../../SKILL.md`](../../SKILL.md),
one of the provider files listed in [`index.md`](index.md).
This file covers Bunny as a DNS host, whatever serves the site. Attaching a domain to a
Bunny site is `bunny-custom-domain`.

*(Commands exercised on one zone with CLI 0.25.1, 2026-12-28. Delegated on 2026-12-29:
apex, `www` and mail records resolve publicly, and mail works in both directions.)*

---

## Record types

| | |
| --- | --- |
| Apex, target is a Bunny pull zone | **`PullZone`** record, naming the pull zone ID; answers `A` and `AAAA`. Works for `www` too |
| Apex, any other target | `FLATTEN` *(not exercised)* |
| Subdomains | ordinary `CNAME` |
| Nameservers | `kiki.bunny.net` / `coco.bunny.net` |

```bash
bunny dns zones create example.com --import --output json < /dev/null
bunny dns records add example.com @   PullZone --pull-zone <pullZoneId> --ttl 300 < /dev/null
bunny dns records add example.com www PullZone --pull-zone <pullZoneId> --ttl 300 < /dev/null
bunny dns zones nameservers example.com      # is the domain delegated yet?
```

`bunny dns records import example.com <file>` reads a BIND zone file, the better source
where the old host can export one.

> [!WARNING]
> **`--import` finds only common names.** It took over 7 of 9 records of a zone at
> OVHcloud and missed both DKIM `CNAME`s, whose selectors it does not know, without a
> warning. Compare with the old host's own zone: **Moving a zone to another DNS host** in
> `SKILL.md`.

The zone answers on Bunny's nameservers as soon as it exists, so everything can be checked
before the domain is delegated:

```bash
nslookup -type=MX example.com kiki.bunny.net
```

DNSSEC is off on a new zone. `bunny dns zones dnssec enable example.com` switches it on and
prints the `DS` record for the registrar *(not exercised)*. After a move from another host,
enter that record only once the old nameservers have left every cache: **Moving a zone to
another DNS host** in `SKILL.md`.

## It proxies nothing, and offers no mail

A record is plain DNS unless acceleration is switched on for it (`Accelerated`, off by
default). There is no mail product: mail records point at whoever hosts the mailboxes.

## Which records it manages for you

None seen beyond `NS` and `SOA`. Query logging is off on a new zone (`LoggingEnabled:
false`); switching it on is a matter for the site's privacy policy.

## Edge redirects

Not in DNS. A hostname attached to a Bunny pull zone can be redirected by an edge rule
there: Phase 5 of `bunny-custom-domain`.

## Price

Free up to 500 zones, but the account's monthly minimum of $1 applies.
*(bunny.net/pricing/dns, read 2026-12-28.)*
