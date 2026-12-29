# OVHcloud — provider mechanics

Concrete instantiation of the generic contract in [`../../SKILL.md`](../../SKILL.md),
one of the provider files listed in [`index.md`](index.md).
Everything here is OVHcloud-specific; the *reasons* live in the knowledge base.

OVHcloud is a registrar, a DNS host, a mail host and a hosting vendor at once, so read
**A vendor that is registrar, DNS host *and* hosting provider** there. No unasked zone
change of the kind seen at Hostinger is on record here.

*(Menu paths and limits are from the OVHcloud guides, read 2026-12-28.)*

---

## Record types

| | |
| --- | --- |
| Apex | **No `ALIAS`, `ANAME` or CNAME flattening.** The guide requires an `A`/`AAAA` at the apex |
| Subdomains | ordinary `CNAME` |
| `HTTPS` / `SVCB` | Offered, with Alias Mode (priority `0`) at the apex, but not a substitute: only clients that look the record up follow it, and all others find no address |
| Nameservers | `nsNN.ovh.net` / `dnsNN.ovh.net` with the same number; `ns200.anycast.me` / `dns200.anycast.me` with the DNS anycast option |

**So a target that only hands out a hostname (Bunny, a PaaS route) cannot serve the apex
from an OVHcloud zone.** Two ways out:

1. **Move the DNS only** to a provider that solves the apex, and leave the registration and
   the mailboxes at OVHcloud: *Moving the DNS away* below.
2. **Make `www` the canonical host.** The apex then needs a redirect that also answers
   `https://`, which OVHcloud's own redirect does not (*Edge redirects*).

Settle this before the canonical origin is written into the site.

## It proxies nothing, and hosts mail rather than forwarding it

There is no proxy toggle. Inbound mail is hosted. A zone with an OVHcloud mailbox (seen
with Zimbra, 2026-12-28) holds:

```dns
@                            MX     1/5/50/100  mx0|mx1|mx2|mx3.mail.ovh.net
@                            TXT    "v=spf1 include:mx.ovh.com ~all"
ovhmo-selector-1._domainkey  CNAME  ovhmo-selector-1._domainkey.<id>.<xx>.dkim.mail.ovh.net
ovhmo-selector-2._domainkey  CNAME  ovhmo-selector-2._domainkey.<id>.<xx>.dkim.mail.ovh.net
_autodiscover._tcp           SRV    0 0 443 autodiscover.mail.ovh.net
```

The `<id>` differs between the two selectors, so copy each target as it is.

## Which records it manages for you

The mail product's records above. Once the DNS is elsewhere, nothing OVHcloud changes in
its own zone takes effect: a new DKIM target or mail server has to be copied by hand.

## Edge redirects

A redirect created in the control panel answers `http://` only; the guide says it cannot
redirect an `https://` URL. It also replaces existing records at that name when confirmed
with **Overwrite and create**.

## Moving the DNS away, keeping registration and mail

1. **Get the complete zone from the control panel**, not from lookups: `Web Cloud` →
   `Domains & DNS` → the domain → `DNS zone` tab → `More actions` on the **DNS zone** card.
   Export the zone there, or choose `Modify zone` to see it as text, and leave without
   saving. Why lookups are not enough: **Moving a zone to another DNS host** in `SKILL.md`.
2. Create the zone at the new host, and compare it record by record.
3. **Switch DNSSEC off.** Expect it to be on: the `Overview` tab shows it under **DNS
   configuration**. `DNS zone` tab → **DNSSEC** card → `Disable DNSSEC`. It takes about 24
   hours. Then wait as described under **Moving a zone to another DNS host** in `SKILL.md`,
   which also has the check.
4. **Switch:** the domain's `Overview` tab → **DNS configuration** → `Edit DNS servers` →
   `Use my own DNS`. One server per block, `Associated IP` empty → `Apply configuration` →
   `Apply`. Do not pick the option that combines OVHcloud's servers with your own: resolvers
   would then ask either zone at random.
   *(Followed 2026-12-29 in the French panel, where the `DNS zone` tab has the same dialog:
   `Modifier les serveurs DNS` → `Utiliser mes propres DNS`.)*
5. **Wait** for the registry update (`Ongoing operations` page; about five minutes on
   2026-12-29, with all four nameservers listed meanwhile). The site and mail can be checked
   from then on, but step 6 has to wait 48 hours: some resolvers still use the old servers.
6. **Switch DNSSEC on at the new host** and enter its key at OVHcloud: `DNS zone` tab →
   **DNSSEC** card → `Add a DS record` → paste the public key of the key-signing key (flags
   `257`). *(From the guide, not exercised.)*
7. **Do not delete the OVHcloud zone.** The DNSSEC card exists only while there is one, and
   `Use OVHcloud default DNS`, the way back, needs it too. Before going back, remove the
   `DS` record and wait for its TTL.
