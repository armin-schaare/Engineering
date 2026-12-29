---
name: bunny-custom-domain
description: >-
  Maps a custom domain to a running Bunny Sites site. Attaches the hostname, creates or
  outputs the DNS records (including the apex/CNAME problem, solved at the DNS provider
  since Bunny is CNAME-only),
  waits for the managed Let's Encrypt certificate, forces HTTPS, and smoke-tests the
  result. Use when pointing a custom domain at a site already deployed with
  bunny-deployment.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    bunny-knowledge
    custom-domain-dns-knowledge
    bunny-deployment
---

# Bunny Custom Domain

## Setup

Load the shared knowledge before proceeding:

```text
read: skills/bunny-knowledge/SKILL.md
read: skills/custom-domain-dns-knowledge/SKILL.md
```

Use **Mental model** to understand that a domain attaches to the *pull zone*,
not the storage zone, and **Known gotchas** before debugging. The DNS
mechanics that hold for any hosting target — the apex-CNAME problem and how
providers solve it, the stray A record that hijacks one IP family, and the
verification that catches it — are in `custom-domain-dns-knowledge`; this
skill keeps only what is specific to Bunny.

> [!IMPORTANT]
> **Exercised end to end (2026-09-02)** on one domain: apex + `www` attached,
> DNS via Cloudflare CNAME flattening, certificates issued for both hostnames,
> Force-HTTPS on, `www`→apex redirect, and the asset-rule fix — all confirmed
> against a live site.
>
> **Second run (2026-10-20):** a plain subdomain (`app.example.com`) in a
> Cloudflare zone with a `*.example.com` wildcard — explicit `CNAME`, DNS only,
> certificate issued within the `--wait`, both IP families served by Bunny.
>
> **Bunny DNS (2026-12-29):** apex and `www` on `PullZone` records, after moving the zone
> from another host. Certificates, forced HTTPS, both IP families and the `www`→apex
> redirect all worked within minutes of the nameserver switch. With `--output json`,
> `domains add` did not create the records, although the zone was in the same account: add
> them as [`bunny-dns.md`](../custom-domain-dns-knowledge/references/dns-providers/bunny-dns.md)
> shows. Still unexercised: the wildcard-shadow certificate warning, which never triggered.

---

## Context

A custom domain on Bunny Sites is a **vanity hostname on the site's pull zone**
and nothing more. The first one added is recorded as the site's production URL;
without one the site serves at `https://sites-<name>-<suffix>.b-cdn.net`.

Certificates are managed: Bunny provisions and renews Let's Encrypt for
attached hostnames. The CLI verifies a certificate actually landed on the exact
hostname before forcing HTTPS, and probes over TLS afterwards, so a mismatched
certificate (one shadowed by another zone's wildcard, say) warns rather than
reporting a broken URL as success. A certificate **uploaded by hand** is different:
Bunny asks customers to check those against Chrome's certificate rules that start on
2027-03-15, while managed ones need nothing. *(Bunny newsletter, 2026-12-22.)*

**Preview sites should not get the production domain.** Since deploying is
publishing, a review environment is a separate site; giving it a public
hostname is how it stops being a review environment.

---

## Prerequisites

- [ ] A site already deployed and serving on its `*.b-cdn.net` hostname —
      run `bunny-deployment` first
- [ ] Control of the domain's DNS, or the domain hosted on Bunny DNS
- [ ] `bunny` CLI authenticated with the account's own login (`bunny whoami`). The
      scoped deploy key in CI is not meant for this: attaching a domain is done once,
      by a person
- [ ] On Windows: prefix each call as `MSYS_NO_PATHCONV=1 bunny api …` — do
      **not** `export` it, which breaks `jq` and other tools that need MSYS
      path translation

---

## Instructions

### Phase 0 — Gather config

1. **Which site** — `bunny sites list` to confirm the name.
2. **Which hostname** — `example.com` (apex) or `www.example.com` (subdomain).
   This choice drives Phase 2; read the apex note before deciding.
3. **Where is DNS hosted?** If the zone is on Bunny DNS, the CLI can create the
   record itself. Otherwise it prints the target for manual entry.
4. **Is a redirect wanted** between apex and `www`? Bunny does not do this as
   part of domain attachment; it is a separate edge rule (Phase 5).

### Phase 1 — Attach the hostname

```bash
bunny sites domains add example.com --site <name> --wait
```

`--wait` blocks for DNS propagation and then issues the certificate. Without
it, issue the certificate later with:

```bash
bunny sites domains ssl example.com --site <name>
```

Re-running `domains add` after a partial setup reconciles the remaining steps
rather than failing on the already-attached hostname, so it is safe to retry.

### Phase 2 — DNS

> [!WARNING]
> **Bunny is CNAME-only and has no apex mechanism of its own** *(verified
> 2026-09-01)*. `domains add` returns a `cnameTarget` (the site's `*.b-cdn.net` host)
> and nothing else, whatever the hostname — apex included. bunny.net's own CLI
> reference says only "otherwise it prints the CNAME target".
>
> **So the apex is the DNS provider's problem, not Bunny's.** An apex cannot be
> a plain `CNAME`; solve it at the DNS provider with CNAME flattening (Cloudflare,
> *verified: attach succeeded and returned a `cnameTarget` for the apex*) or
> `ALIAS`/`ANAME` — see **The apex cannot be a CNAME** in
> `custom-domain-dns-knowledge`. If the zone is on **Bunny DNS**, its own record
> types `FLATTEN` and `PULLZONE` cover the apex. A provider offering none of
> these ([OVHcloud](../custom-domain-dns-knowledge/references/dns-providers/ovhcloud.md),
> for one) leaves two ways: move the DNS to Bunny, or use `www` plus an apex redirect.
>
> Note that Bunny happily *attaches* an apex hostname regardless — attachment
> does not validate that the DNS can be made to work. A green `domains add` is
> not evidence the apex will resolve.

For a subdomain, the record is a `CNAME` to the target the CLI prints — the
site's `*.b-cdn.net` hostname.

> [!CAUTION]
> **Do not let another CDN proxy the record.** On Cloudflare that means the
> grey cloud (*DNS only*), never the orange one — its record settings and the
> lookup that proves it are in
> [`cloudflare.md`](../custom-domain-dns-knowledge/references/dns-providers/cloudflare.md) of
> `custom-domain-dns-knowledge`; other providers have an equivalent toggle. Three reasons, and the first is usually the decisive one:
>
> - **It silently voids the sovereignty claim.** Bunny is typically chosen so
>   content is stored and served in Europe by European companies. A proxying US
>   CDN in front terminates TLS on its own edge and becomes the actual server,
>   so the site's own privacy statement stops being true — while everything
>   still *works*, which is why nobody notices.
> - **Certificate issuance breaks.** Bunny's Let's Encrypt challenge is
>   answered by the proxy instead of Bunny, so the cert may never issue.
> - **Two caches disagree.** The careful `max-age=0` HTML / cached-asset
>   policy the CLI sets gets overlaid by the proxy's own rules.
>
> Using such a provider purely as registrar and DNS host is fine — DNS metadata
> is not content. It is the serving path that must stay on Bunny.
>
> **One caveat if that provider also sells hosting.** Its provisioning treats
> your zone as part of its own product state, so a hosting lifecycle event —
> notably deleting the last site or app on the account — can rewrite the zone
> under a domain pointing at Bunny, silently and past the provider's own record
> validation. See **A vendor that is registrar, DNS host *and* hosting
> provider** in
> [`custom-domain-dns-knowledge`](../custom-domain-dns-knowledge/SKILL.md).

Verify before proceeding:

```bash
dig +short example.com
dig +short www.example.com
```

If `dig` resolves a name while `curl` reports `Could not resolve host`, flush
the local DNS cache before debugging the attachment, the certificate or the
record — a lookup made before the record existed leaves a cached negative
answer (**Verification that catches this** in `custom-domain-dns-knowledge`).
*Seen 2026-09-01:* the apex failed every check while `www` passed, purely
because the apex had been queried hours earlier while still `NXDOMAIN`.

> [!TIP]
> **Test edge rules before the DNS record exists.** Bunny routes by `Host`
> header, so you can point the hostname at the edge yourself and exercise a
> rule while the domain still resolves nowhere. Certificates are not issued
> yet, hence `-k`:
>
> ```bash
> IP=$(dig +short <site>.b-cdn.net | tail -1)
> curl -skI --resolve "www.example.com:443:$IP" https://www.example.com/some/path | grep -iE '^HTTP|^location'
> ```
>
> This is how the `www`→apex redirect below was confirmed without waiting on
> the domain owner. It catches a wrong redirect target or a lost path *before*
> handing someone a DNS record to create — the point after which a mistake is
> public. *(Verified 2026-09-01.)*
>
> **Router era only — one expected failure in this mode: unknown paths without
> a trailing slash return `500`, not `404`.** Edge-rule-era sites run no router
> and have no such probe. On a miss for `/foo`, the router script (v5)
> `HEAD`-probes `https://<client host>/foo/` to decide whether to redirect to the
> directory URL, and that `fetch` goes out over **public DNS**. Before the
> record exists the hostname resolves somewhere else (or nowhere), the probe
> throws, and the edge answers `500` with an empty body
> (`CDN-RequestPullCode: 500`). `/foo/` returns the real 404 page, which tells the
> two apart. It clears once DNS points at Bunny **and** the certificate is issued
> — the probe is HTTPS, so DNS alone is not enough. *(Verified 2026-10-20,
> `app.example.com` while a `*.example.com` wildcard still pointed elsewhere;
> the same URL returned the project's 404 as soon as the certificate issued.)*

### Phase 3 — Certificate and HTTPS

`--wait` normally handles this. Confirm, and force HTTPS:

```bash
bunny sites show --site <name>          # domain listed, SSL yes
bunny sites domains list --site <name>
```

**An issued certificate is not yet a served one.** `domains ssl` reported `"ssl": true` for
`www`, and for about two minutes the edge still presented `*.b-cdn.net` there, so browsers
and `curl` refused the connection. The apex, issued in the same minute, was ready at once.
*(2026-12-29.)* Before suspecting the setup, retest for a few minutes and look at the
certificate that is really served:

```bash
echo | openssl s_client -connect www.example.com:443 -servername www.example.com 2>/dev/null \
  | openssl x509 -noout -subject
```

The site's system hostname has its own Force-SSL toggle
(`bunny sites ssl --site <name>`), separate from the custom domain's.

### Phase 4 — Smoke test

```bash
D=example.com
curl -sS -4 -o /dev/null -w 'v4 %{http_code} %{remote_ip}
' "https://$D/"
curl -sS -6 -o /dev/null -w 'v6 %{http_code} %{remote_ip}
' "https://$D/"
curl -sI "https://$D/" | head -1
curl -s -o /dev/null -w 'redirect: %{http_code} -> %{redirect_url}\n' "http://$D/"
for p in / /about/ /about /does-not-exist; do
  printf '%-18s ' "$p"; curl -s -o /dev/null -w 'HTTP %{http_code}\n' "https://$D$p"
done
curl -sI "https://$D/" | grep -i 'cache-control\|^server\|cdn-'
```

Expected: both IP families answer 200 from Bunny (a family that fails or
lands elsewhere is the split apex described in `custom-domain-dns-knowledge`);
TLS valid for the exact hostname; HTTP redirects to HTTPS; directory
paths resolve with and without a trailing slash; unknown path 404s with the
project's own error page; `Server: BunnyCDN-…` present.

> [!NOTE]
> The error page and cache rules are pull-zone-level, so they apply to the
> custom domain automatically — no re-upload needed. The CLI's own
> `bunny sites:` rules match on path patterns and file extensions, never on a
> hostname, so they need nothing. Only a **foreign** rule whose trigger
> `PatternMatches` was written against the `*.b-cdn.net` hostname will **not**
> match the custom domain. A preview site's noindex rule is one; give it the
> new hostname's pattern too.

### Phase 5 — Apex/`www` redirect (optional)

Attach both hostnames, then add an edge rule redirecting one to the other:

```bash
MSYS_NO_PATHCONV=1 bunny api POST /pullzone/<pullZoneId>/edgerules/addOrUpdate --body '{
  "ActionType": 1,
  "ActionParameter1": "https://example.com{{path}}",
  "Enabled": true,
  "Description": "www -> apex",
  "TriggerMatchingType": 0,
  "Triggers": [{ "Type": 0, "PatternMatchingType": 0,
    "PatternMatches": ["https://www.example.com/*", "http://www.example.com/*"] }]
}'
```

The `http://` pattern sends plain HTTP straight to the apex, in one hop.

`ActionType 1` is *Redirect to URL*. **Verified 2026-09-01:** `{{path}}` is the
correct variable, it is expanded at evaluation time and preserves the full path,
and the response is a **301 Moved Permanently**:

```text
GET https://www.example.com/kontakt/  ->  301, Location: https://example.com/kontakt/
GET https://www.example.com/          ->  301, Location: https://example.com/
```

---

## Loop Exit Conditions

Stop and report when:

- The domain resolves and serves the site over valid TLS
- HTTP redirects to HTTPS
- Directory URLs and the custom 404 behave as they do on the system hostname
- Any foreign edge rule written against the `*.b-cdn.net` hostname matches the custom hostname too

Stop and ask if: the apex requires moving DNS to Bunny and the user has not
agreed to that; a certificate fails to issue twice running (usually DNS not yet
propagated, occasionally a wildcard on another zone shadowing the hostname); or
the domain is already attached to a different pull zone.

---

## Known Gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| Unknown slashless path returns empty `500` on the custom host, `404` on `*.b-cdn.net` | Router era only: the router's directory-index probe fetches `https://<custom host>/path/` over public DNS, which does not reach Bunny with a valid certificate yet | Expected until DNS **and** certificate are live; check `/path/` returns the 404 page meanwhile — see the tip in Phase 2 |
| Subdomain already resolves before you create a record | A wildcard (`*.example.com`) in the parent zone catches it | Create the explicit `CNAME`; it overrides the wildcard for that name only |
| The site's deploy workflow turns red after `domains add`, with `Could not resolve host` | The deploy now reports the custom domain as the site's URL, and the smoke test uses it before DNS has moved *(2026-12-28)* | The deploy was published; check the `*.b-cdn.net` host instead and re-run the workflow once DNS and certificate are live. Attach the hostname late if pushes continue meanwhile |
| Certificate never issues | DNS not propagated, or record points elsewhere | `dig` the hostname; re-run `domains add … --wait` |
| Certificate issued but the edge serves `*.b-cdn.net` | The certificate has not reached the edge yet; about two minutes *(2026-12-29)* | Retest with the `openssl` line of Phase 3 before changing anything |
| Certificate issued but browser still warns after that | Another zone's wildcard shadows the hostname | The CLI warns rather than reporting success — read its output |
| A foreign edge rule (e.g. preview noindex) works on `*.b-cdn.net` but not the custom host | Its patterns match only the `*.b-cdn.net` host | Add the custom hostname to `PatternMatches` |
| Apex `CNAME` rejected by the DNS provider | `CNAME` is invalid at a zone apex on a provider without flattening | Bunny is CNAME-only; solve the apex at the DNS provider (flattening or ALIAS/ANAME) — see Phase 2 |
| Preview site reachable on a public domain | Domain attached to the wrong site | `bunny sites domains remove` and attach to the production site |
| `curl` says *Could not resolve host* while `dig`/`nslookup` resolve fine | The OS resolver cached the **negative** answer from before the record existed | Flush the OS DNS cache, then retest — see `custom-domain-dns-knowledge` |
| Apex attaches fine but never resolves | Attachment does not validate DNS; Bunny returns a `cnameTarget` for any hostname | Solve the apex at the DNS provider (CNAME flattening / `ALIAS`), not at Bunny |
| TLS certificate never issues, DNS looks correct | Another CDN is proxying the record and answering the ACME challenge | Set the record to DNS-only |
| Site serves fine but privacy/sovereignty claim is now false | A proxying CDN in front terminates TLS and is the real server | DNS-only; see the caution in Phase 2 |
