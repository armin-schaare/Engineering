---
name: bunny-contact-relay
description: >-
  Adds a working contact form to a static site hosted on bunny.net, with no server: a
  standalone Bunny Edge Script that validates the form POST, filters naive bots, and
  relays it as one plain-text mail through a transactional-mail provider's HTTPS API
  (Lettermint by default, Brevo built in, others added as one adapter). Scaffolds the
  script from a tested template, prepares the provider and sending domain, creates the
  Edge Script with the provider credential as a secret, gives it a custom hostname,
  deploys it from GitHub Actions with a script-scoped deploy key, wires the form, and
  verifies refusals, spam drops and a real delivery. Use when a static site on Bunny
  (or headed there) needs a contact form, or when replacing a server-side form
  endpoint with an edge one.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    bunny-knowledge
    transactional-email-knowledge
    custom-domain-dns-knowledge
---

# Contact-Form Relay on a Bunny Edge Script

## Setup

Load the shared knowledge before proceeding:

```text
read: skills/bunny-knowledge/SKILL.md
read: skills/transactional-email-knowledge/SKILL.md
read: skills/transactional-email-knowledge/references/email-providers/index.md
read: skills/transactional-email-knowledge/references/email-providers/<provider>.md
```

Use `bunny-knowledge` for the CLI, credentials and the Git Bash traps,
`transactional-email-knowledge` for sender authentication and deliverability, and
the chosen provider's note for its credential, domain verification, account gates
and its **HTTPS send API** section. `<provider>` is `lettermint` unless Phase 0
chose otherwise.

### Mail providers

The relay talks to the provider through one adapter in the template's `PROVIDERS`
map; `MAIL_PROVIDER` in the config block picks one. Each adapter names the Edge
Script secret it reads.

| `MAIL_PROVIDER` | Secret | Credential | Note |
| --- | --- | --- | --- |
| `lettermint` *(default)* | `LETTERMINT_API_TOKEN` | Project API token — the same one SMTP uses | [`lettermint.md`](../transactional-email-knowledge/references/email-providers/lettermint.md) §6 |
| `brevo` | `BREVO_API_KEY` | v3 **API key**, not the SMTP key; broader than sending | [`brevo.md`](../transactional-email-knowledge/references/email-providers/brevo.md) §6 |

**Adding a provider** — Scaleway TEM, Mailjet, or any other with an HTTPS send
API — takes three steps:

1. Write its note's *HTTPS send API* section, as
   [`index.md`](../transactional-email-knowledge/references/email-providers/index.md)
   describes.
2. Add an adapter to `PROVIDERS`: a secret name and a `send(mail, credential)`
   built on `postJson()`.
3. Add a row here.

Keep the adapter to one `fetch`, so the relay stays a single file. Prefer a
provider outside US jurisdiction. Bunny's own send-email examples use Resend and
SendGrid, both US.

> [!IMPORTANT]
> **Unexercised.** The template has been run only under Node 24 with the Bunny SDK and
> the provider APIs stubbed (2026-10-23), once per built-in adapter: origin refusal, preflight, validation, honeypot,
> too-fast drop, missing token, upstream failure and the per-IP limit all behaved as
> specified. **It has never run on Bunny's edge**, and the GitHub workflow has never
> run at all. The claims marked *unverified* below come from Bunny's docs and the
> `BunnyWay/actions` source, not from a deployment. Expect the first site to surface
> something; fix it in the template, record it here, and promote the markers.

---

## Context

A static site has no server to receive a form. The relay is the smallest thing
that can: one file of TypeScript on Bunny's edge, running only when a visitor
submits. No always-on instance, no database, no third party beyond the mail API.

```text
browser ──POST FormData──▶ forms.<domain>        (Edge Script, standalone)
                             │ Origin allowlist → stage + recipient
                             │ validate · honeypot · elapsedMs · rate limit
                             └──HTTPS──▶ provider send API (PROVIDERS[MAIL_PROVIDER]) ──▶ inbox
```

It is a port of a Next.js app's `/api/contact` endpoint, which ran the same
logic as a Next.js route on a Hostinger Web App. What changed in the port:

| Concern | Server version | Edge version |
| --- | --- | --- |
| Allowed origins | Per deployment stage, hardcoded | One map in the file: **origin → stage + recipient**, so one script serves live and preview |
| Client IP | Rightmost `X-Forwarded-For` entry | `X-Real-IP`, which Bunny overwrites on every request |
| Rate limit | In memory, one process — exact | In memory per isolate — **best effort only**; the real limit is a Shield rule (Phase 5) |
| Validation | zod | Hand-written against a declarative `FIELDS` list — no dependency, no bundler |
| Mail provider | Lettermint or the Hostinger Mail API, chosen by which token is set | One adapter per provider, chosen explicitly by `MAIL_PROVIDER` |
| Request without `Origin` | Allowed (curl, health checks) | **Refused** — the recipient is keyed by origin, so it has nowhere to go |

**Four rules the template states at its top and that survive every edit:** never
answer 2xx unless the mail left (spam drops excepted), never log a submitted
value, never add storage or another third-party call, never widen the origin list
to a wildcard. The second and third are what keep the privacy policy short — see
Phase 8.

**What this skill does not do:** deploy the site itself (`bunny-deployment`),
attach the site's domain (`bunny-custom-domain`), or build the form's UI. It
defines the form's **wire contract** (Phase 7) and points at a reference
implementation.

### Facts about Edge Scripts this skill relies on

| Fact | Source |
| --- | --- |
| Entry point is `BunnySDK.net.http.serve(handler)`; the handler gets a standard `Request` and returns a `Response` | Bunny docs, standalone overview |
| Env vars and secrets are both read with `process.env.X` (`node:process`) or `Deno.env.get("X")`; they share one namespace; a **secret cannot be read back** once saved | Bunny docs |
| `request.bunny.clientIp` is the visitor IP, or `null` when unknown; documented for standalone scripts since 2026-12-08 | Bunny docs, `request.bunny` |
| `X-Real-IP` is the visitor IP; a visitor-sent `X-Real-IP` / `X-Forwarded-For` is replaced | Bunny docs, request headers to origin — documented for origin pulls; *unverified* that a standalone script sees the same header |
| Limits: 30 s CPU per request, 128 MB, 50 subrequests, 10 MB script, 500 ms startup | Bunny docs, limits |
| Price: $0.20 per million requests + $0.02 per 1000 s CPU; minimum $0.22/month once used | Bunny docs, pricing |
| `BunnyWay/actions/deploy-script` uploads the file **verbatim** (no bundling) via `POST /compute/script/<id>/code`, then publishes | Action source at `deploy-script_0.5.1` |
| That action accepts a **deploy key** (`DeploymentKey` header) scoped to one script, an account API key, or GitHub OIDC | Same source |
| A standalone script gets its own pull zone and `*.b-cdn.net` hostname from `bunny scripts create` | `bunny-cli` agent skill, `scripts.md` |

This skill's CI uses the deploy key rather than an API key because it can publish this
one script and nothing else. A scoped API key can be limited to the script too, but
`EdgeScript.Update` also reaches the script's secrets, and it expires (see
**Credentials** in `bunny-knowledge`).

---

## Prerequisites

- [ ] The **Bunny account that owns the site** — one account per customer, never a
      shared one, since the key of `bunny login` is account-wide. `bunny login` against it;
      `bunny whoami` confirms which account is active
- [ ] A **mail-provider account** for the site's owner (a Lettermint team by
      default), with the sending domain addable to its DNS. Same reasoning: the
      customer owns the credential and the sending reputation
- [ ] The site's repo on **GitHub**, with admin rights for variables, secrets and
      environments
- [ ] The site's final hostnames known — live apex, `www`, and the preview site's
      `*.b-cdn.net` host if one exists (`bunny sites show <name>-preview`)
- [ ] On Windows: `MSYS_NO_PATHCONV=1` per `bunny api` call, as in `bunny-knowledge`

---

## Instructions

### Phase 0 — Gather configuration

Collect, and confirm with the user before writing anything:

1. **Origins and stages.** Every origin that will post the form, each marked `live`
   or `preview`. Scheme + host, no trailing slash, exactly as a browser sends it.
   Live is usually `https://<domain>` and `https://www.<domain>`.
2. **Recipient per stage.** Where live mail goes (the inbox that becomes the
   retention policy), and where preview mail goes. Preview mail is subject-marked
   `[PREVIEW]` either way; sending it to a different inbox keeps tests out of the
   real one entirely.
3. **Mail provider** — `lettermint` unless the owner already sends through
   another provider in the table under **Mail providers**, or wants one that is
   not there yet. In that case add its adapter first.
4. **`From` address** — on a domain the provider will authenticate, e.g.
   `<Brand> <no-reply@<domain>>`. No mailbox needs to exist behind it.
5. **Relay hostname** — recommend `forms.<domain>`. The `*.b-cdn.net` host works,
   but a custom name survives moving the script to another account, and reads as
   the site's own in the privacy policy and in DevTools.
6. **Script name** — `<product>-contact-relay`, by the same normalization as the
   site name in `bunny-deployment` Phase 0.
7. **Form fields and language.** Which fields the form has, which are required, and
   the mail's language (the template's `TEXT` block and labels are English).

### Phase 1 — Prepare the mail provider

Work in the site owner's account. The provider note has the clicks. What every
provider needs:

- **Domain authentication** for the `From` domain. Publish the DKIM (and, per
  provider, bounce-CNAME or ownership TXT) records it generates at the domain's
  DNS host. Check what the domain already carries first
  (`dig TXT <domain>`, `dig TXT _dmarc.<domain>`): keep the existing `_dmarc`
  record, and never add a second `v=spf1` record, because two SPF records
  invalidate both (`transactional-email-knowledge` → *Sender authentication*).
- **Account gates** cleared, which differ per provider. Some providers only let
  you send to non-members once the account itself is verified. Until then the
  relay answers `502` to every visitor.
- **An HTTPS API credential** with **IP restrictions off**. Edge Scripts leave
  from whichever PoP ran them, so no allowlist can be correct. Give the relay a
  credential of its own, so revoking it silences nothing else.
- **Pre-flight it** with the curl in the note's *HTTPS send API* section before
  anything touches Bunny. That curl keeps the credential out of argv and the
  transcript.

For **Lettermint**, the default, that means `lettermint.md` §0–§2 and §6:

- A **project** for the site. One project serves both live and preview, because
  the stage is marked in the subject; a free-tier team has only one project anyway.
- DKIM, DMARC and bounce-CNAME records.
- **Request team verification.** Until it is approved, sends to anyone outside
  the team fail with `550 … not in team`.
- A project API token, pre-flighted to a team-member address. Want `202`.

### Phase 2 — Scaffold the script

Copy [templates/contact-relay.ts](templates/contact-relay.ts) to
`edge/contact-relay.ts` in the site's repo and edit **only the configuration
block** at the top: `SITE_NAME`, `MAIL_PROVIDER`, `FROM`, `ORIGINS`, `FIELDS`, the three
`*_FIELD` names, `TEXT`, and the two rate-limit numbers if needed.

Everything below the "generic" marker is shared across sites. A fix there belongs
in this skill's template first, then in each site.

Keep it **one file with URL imports**. The deploy action uploads it verbatim.
A bare `npm` specifier or a second local module fails only once deployed.

### Phase 3 — Create the Edge Script and its secret

```bash
bunny scripts create <product>-contact-relay --type standalone --no-link --output json
```

Record the **script ID**, the **linked pull zone ID** and the `*.b-cdn.net`
hostname (`bunny scripts show <id>`).

Set the provider credential as a **secret** (encrypted, not readable back), never
as a plain variable. Do not pass the value as an argument: that puts it in shell history and
in the transcript. Either the user enters it in the dashboard (Edge Scripting →
script → Env Configuration → Environment Secrets), or runs the interactive form
themselves:

```bash
bunny scripts env set --id <script-id> --secret     # prompts for name and value
```

Name it exactly as the adapter declares it: `LETTERMINT_API_TOKEN` or
`BREVO_API_KEY` (table under **Mail providers**). `bunny scripts env set`
uppercases names, but the dashboard may not. For Lettermint, set
`LETTERMINT_ROUTE` as a plain variable only if the project defines more than one
route.

Then fetch the script's **deploy key** for CI: dashboard → script → Deployments →
Settings. The CLI has no command for it.

### Phase 4 — Give it the relay hostname

```bash
bunny scripts domains add forms.<domain> <script-id> --wait
```

It prints the `CNAME` to create; `--wait` issues the certificate once DNS
resolves. `forms.` is an ordinary subdomain, so the apex problem from
`bunny-custom-domain` does not arise. Do read `custom-domain-dns-knowledge` before
writing to a DNS zone that a hosting vendor also manages.

### Phase 5 — Rate limit at the edge (Shield)

The in-script limiter only catches a burst that keeps hitting one isolate. A
spammer spread across PoPs or isolates will get past it. Add a **Shield
rate-limit rule** on the relay's pull zone (dashboard → Shield → the zone →
Rate limiting). Shield aggregates its counter globally, with a propagation delay
of a few seconds.

- Match the relay's path, `POST` only if the rule engine offers a method condition
- A budget in the spirit of the template's 5 per 10 minutes per IP, using
  whatever window the rule form actually offers
- Action: block

*Unverified:* which Shield plan the zone needs. The docs require the Advanced
plan only beyond 2 rate-limit rules, and this relay needs one. Also unverified:
whether the timeframes on offer reach 10 minutes. Record both once seen.

Do **not** substitute a Bunny Database counter. Storing visitor IPs is storing
personal data, which breaks rule 3 and adds a retention statement to the privacy
policy.

### Phase 6 — Deploy from GitHub Actions

Copy [templates/deploy-contact-relay.yml](templates/deploy-contact-relay.yml) to
`.github/workflows/deploy-contact-relay.yml`. It triggers only on changes to the
relay or the workflow, so content edits to the site do not redeploy the relay.
It also refuses a file that still carries the template's `example.com`
placeholders.

| Name | Kind | Value |
| --- | --- | --- |
| `BUNNY_RELAY_DEPLOY_KEY` | Secret | Deploy key from Phase 3 |
| `BUNNY_RELAY_SCRIPT_ID` | Variable | Script ID |
| `CONTACT_RELAY_URL` | Variable | `https://forms.<domain>/` — for the smoke test |
| `CONTACT_RELAY_LIVE_ORIGIN` | Variable | `https://<domain>` — must be a key in `ORIGINS` |

```bash
gh secret set BUNNY_RELAY_DEPLOY_KEY          # prompts; never pass it with --body
gh variable set BUNNY_RELAY_SCRIPT_ID --body <script-id>
gh variable set CONTACT_RELAY_URL --body https://forms.<domain>/
gh variable set CONTACT_RELAY_LIVE_ORIGIN --body https://<domain>
```

> [!CAUTION]
> **Let the workflow make the first publish**, for the reason `bunny-deployment`
> Phase 6 gives: a hand deploy (`bunny scripts deploy`) makes a broken pipeline
> look fine. Push to `main` and watch the run.

### Phase 7 — Wire the form

Point the form at the relay URL. The contract it must honor:

| Aspect | Requirement |
| --- | --- |
| Request | `fetch(relayUrl, { method: "POST", body: new FormData(form), headers: { Accept: "application/json" } })` — FormData + `Accept` are CORS-safelisted, so no preflight in the normal case |
| Fields | The `FIELDS` names, plus `consent` (checkbox; FormData sends `"on"`) |
| `website` | Honeypot: present in the HTML, hidden by CSS and `aria-hidden`, `tabindex="-1"`, `autocomplete="off"` |
| `elapsedMs` | **Added in JavaScript at submit time**, never in the HTML: `Date.now()` at submit minus a timestamp taken **on mount**, not at render. A prerendered page's render time is the build's |
| `policyVersion` | Optional: the privacy policy's "last updated" value, so the mail records which version was acknowledged |
| Outcome | `res.ok` → success state. Anything else, including a network error → error state **with a `mailto:` fallback**. Never show success on a non-2xx |

The reference implementation is the `ContactSection.tsx` client component of the
site this was ported from, with the
`mailto:` fallback when no endpoint is configured, the on-mount timestamp, and the
honeypot. Keep the relay URL in config rather than in the component, so a preview
build can point elsewhere if it ever needs to.

### Phase 8 — Legal pages

The relay adds two processors to the site's privacy policy: **bunny.net**
(BunnyWay d.o.o., Slovenia — which already hosts the site) and the **mail
provider** (Lettermint: Netherlands; Brevo: France). It changes nothing else, and
that is the payoff of the four rules:

- **No cookies, no third-party request from the browser.** The form posts to the
  site's own subdomain; the provider is called server-side. A "no cookies, no
  consent banner" statement stays true.
- **Retention is the inbox's.** The relay keeps nothing; Bunny's script logs carry
  outcomes and IPs, never content. Check the log retention in the dashboard and
  state it if the policy enumerates logs.
- **Consent record.** The mail itself carries the acknowledgement, the server-side
  timestamp and the policy version.

Run the `website-legal-audit` skill on the result, from the `website-dev` plugin when
installed, if the site has a privacy policy.

### Phase 9 — Verify

Against the deployed relay. Every request sends an `Origin`. Only the last one
sends mail.

```bash
R=https://forms.<domain>/   O=https://<domain>
c() { curl -s -o /dev/null -w '%{http_code}\n' "$@"; }

c -X POST -H 'Origin: https://not-allowed.invalid' "$R"       # 403
c -X POST "$R"                                                # 403 (no Origin)
c -X OPTIONS -H "Origin: $O" "$R"                             # 204
curl -sI -X OPTIONS -H "Origin: $O" "$R" | grep -i '^access-control-allow-origin\|^cache-control'
c -X GET -H "Origin: $O" "$R"                                 # 405
c -X POST -H "Origin: $O" -F name=x "$R"                      # 400 invalid_payload
c -X POST -H "Origin: $O" -F name=Bot -F email=b@example.org -F message=hi \
  -F consent=on -F elapsedMs=5000 -F website=spam "$R"        # 200 — and NO mail arrives
c -X POST -H "Origin: $O" -F name=Probe -F email=<you> -F message='relay check' \
  -F consent=on -F elapsedMs=5000 "$R"                        # 200 — mail arrives
```

Then confirm in the received mail: the subject has no `[PREVIEW]` marker for a
live origin, **Reply-To** is the submitted address, and the consent block carries
the timestamp. Check the script's logs in the dashboard. They must show
`relayed stage=live`, `honeypot filled`, and **no submitted value anywhere**.

Finally, submit once through the real form in a browser, from each origin in
`ORIGINS`.

---

## Loop Exit Conditions

Stop and report when all hold:

- The workflow is green on `main`, and the script's current release came from it
- Refused origin `403`, missing origin `403`, preflight `204` with the origin echoed and `no-store`
- Invalid payload `400` naming fields only
- Honeypot submission `200` and no mail
- Real submission `200`, mail delivered, Reply-To correct, preview marked when sent from a preview origin
- Logs contain outcomes and IPs only
- Shield rule in place (or its absence recorded as an open item with the reason)
- The privacy policy names both processors

Stop and ask if: the provider's account gate is still pending, e.g. Lettermint team verification (sends will 502
for real visitors); the domain's DNS already carries mail records you would have
to change; or a Shield plan upgrade would be needed.

---

## Known Gotchas

Anticipated from the docs and the port, not yet observed on Bunny. Promote or
correct each one on first contact.

| Symptom | Cause | Fix |
| --- | --- | --- |
| Every visitor gets the error state; script returns `502` | The provider refuses the send: account gate pending (Lettermint: `550 … not in team`) or `From` domain unauthenticated. The log line names provider and HTTP status | Clear the gate and the domain per the provider note; test with an allowed address meanwhile |
| `503 mail_not_configured` | Secret missing, or named differently (dashboard does not uppercase) | Set the adapter's secret (`LETTERMINT_API_TOKEN`, `BREVO_API_KEY`) under its exact name |
| `502`, provider log shows `401` on Brevo | The **SMTP key** was stored where the **API key** belongs | Create a v3 API key (SMTP & API → API Keys), store it as `BREVO_API_KEY` |
| Form fails in the browser, curl works | Origin string mismatch — trailing slash, `http`, or `www` missing from `ORIGINS` | Copy the `Origin` header from DevTools into `ORIGINS` |
| Script fails at startup after deploy | A bare import specifier or a second local file — the action does not bundle | Single file, URL imports only |
| Workflow green, relay still old | Deployed with `--skip-publish`, or a different script ID | Check `bunny scripts deployments list <id>` |
| Workflow fails on the placeholder check | `ORIGINS` / `FROM` still `example.com` | Fill Phase 0 values into the config block |
| Rate limit never triggers | Requests spread across isolates and PoPs | Expected — that is what the Shield rule is for |
| Rate limit counts everyone as one client | `X-Real-IP` absent for standalone scripts (unverified) | Read the address from `request.bunny?.clientIp` first in the template, with the header as fallback |
| Preflight answer cached with the wrong origin | A cache rule on the script's pull zone overriding `no-store` | Leave the relay's pull zone with no cache overrides |
| Mail "delivered" but not in the inbox | Recipient-side filtering | `transactional-email-knowledge` → *Deliverability* |
