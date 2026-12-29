---
name: bunny-contact-relay
description: >-
  Adds a working contact form to a static site hosted on bunny.net, with no server: a
  standalone Bunny Edge Script that validates the form POST, filters naive bots, and
  relays it as one plain-text mail through a transactional-mail provider's HTTPS API
  (Lettermint by default, Brevo built in, others added as one adapter) or through a
  mailbox the site's owner already has, by SMTP. Scaffolds the
  script from a tested template, prepares the mail side, creates and deploys the script
  through bunny-edge-script-deployment, wires the form, and verifies refusals, spam drops and a real delivery. Use when a static site on Bunny
  (or headed there) needs a contact form, or when replacing a server-side form
  endpoint with an edge one.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    bunny-knowledge
    bunny-edge-script-deployment
    transactional-email-knowledge
    custom-domain-dns-knowledge
---

# Contact-Form Relay on a Bunny Edge Script

## Setup

Load the shared knowledge before proceeding:

```text
read: skills/bunny-knowledge/SKILL.md
read: skills/bunny-edge-script-deployment/SKILL.md
read: skills/transactional-email-knowledge/SKILL.md
read: skills/transactional-email-knowledge/references/email-providers/index.md
read: skills/transactional-email-knowledge/references/email-providers/<provider>.md
```

Use `bunny-knowledge` for the CLI, credentials and the Git Bash traps,
`bunny-edge-script-deployment` for everything about the script that is not specific to a
contact form (facts, creation, secrets, hostname, workflow, Shield, logs),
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
| `smtp` | `SMTP_PASSWORD` | Password of a mailbox at the owner's mail host | *Own mailbox or mail provider?* below |

### Own mailbox or mail provider?

If the owner's domain already has a mailbox, `smtp` is the smaller design: no new account,
no new processor in the privacy policy, and no DNS change, because the mail host is
already in the SPF and DKIM records. A provider is the better choice for volume, delivery
statistics, or a mail host without SMTP over TLS on port 465.

Rules for `smtp`:

- **Give the relay a mailbox of its own**, e.g. `website@<domain>`. Its password opens the
  whole mailbox, and a mail host that sees spam blocks the mailbox that sent it. With the
  owner's main mailbox, both would hit their daily mail.
- **`FROM` is that mailbox**, since it is also the login. An alias does not work here.
- **Inquiries do not arrive in the sender mailbox, and that is intended.** They go to the
  recipient in `ORIGINS`, where the owner already reads mail. The sender mailbox stays
  empty apart from delivery errors. Tell the owner before the first test, or they look
  for the test mail in the wrong inbox.
- **The recipient can be an alias**; the mail then lands in the mailbox behind it.

Recommended defaults: sender mailbox `website@<domain>`, recipient `contact@<domain>` as an
alias of the owner's main mailbox. The alias lets inquiries move to another person later
without touching the relay. An existing alias such as `info@` or the main address itself
works too. Check that the alias exists before the first test: the mail host may accept a
mail to an unknown address and only return an error to the sender mailbox.

Also for `smtp`:

- **Port 465 only** (TLS from the first byte). `node:tls` works in Edge Scripts, and
  Bunny's edge reaches port 465. *(Verified 2026-12-28 against OVHcloud,
  `smtp.mail.ovh.net`.)* The adapter has no STARTTLS for port 587.
- Check that the host's plan includes SMTP and what a further mailbox costs.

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
> **Exercised on one site (2026-12-28), with `MAIL_PROVIDER = "smtp"`.** Script creation,
> the first publish from GitHub Actions with the deploy key, refusals, preflight,
> validation, the honeypot, delivery, Reply-To, the preview mark, accents and the logs all
> behaved as specified. On 2026-12-29 the site's own form followed, in a browser, through
> `forms.<domain>` and to a recipient alias: delivered, accents intact, no cookie and no
> third-party request. The Lettermint and Brevo adapters have only run under Node with
> their APIs stubbed (2026-10-23). Claims still marked *unverified* come from Bunny's docs.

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
| Client IP | Rightmost `X-Forwarded-For` entry | `request.bunny.clientIp`, then `X-Real-IP`, which Bunny overwrites on every request |
| Rate limit | In memory, one process — exact | In memory per isolate — **best effort only**; Phase 5 weighs a Shield rule |
| Validation | zod | Hand-written against a declarative `FIELDS` list — no dependency, no bundler |
| Mail provider | Lettermint or the Hostinger Mail API, chosen by which token is set | One adapter per provider, chosen explicitly by `MAIL_PROVIDER` |
| Request without `Origin` | Allowed (curl, health checks) | **Refused** — the recipient is keyed by origin, so it has nowhere to go |

**Four rules the template states at its top and that survive every edit:** never
answer 2xx unless the mail left (spam drops excepted), never log a submitted
value, never add storage or another third-party call, never widen the origin list
to a wildcard. The second and third are what keep the privacy policy short — see
Phase 8.

**What this skill does not do:** explain Edge Scripts (`bunny-edge-script-deployment`),
deploy the site itself (`bunny-deployment`),
attach the site's domain (`bunny-custom-domain`), or build the form's UI. It
defines the form's **wire contract** (Phase 7) and points at a reference
implementation.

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
2. **Recipient per stage.** Where live mail goes, by default the alias `contact@<domain>`
   (the inbox behind it becomes the retention policy), and where preview mail goes. Preview mail is subject-marked
   `[PREVIEW]` either way; sending it to a different inbox keeps tests out of the
   real one entirely.
3. **Mail provider** — first settle *Own mailbox or mail provider?* above with the
   owner. If a provider: `lettermint` unless the owner already sends through
   another provider in the table under **Mail providers**, or wants one that is
   not there yet. In that case add its adapter first.
4. **`From` address** — on a domain the provider will authenticate, e.g.
   `<Brand> <no-reply@<domain>>`. No mailbox needs to exist behind it, except
   with `smtp`, where it is the relay's own mailbox.
5. **Relay hostname** — recommend `forms.<domain>`. The `*.b-cdn.net` host works,
   but a custom name survives moving the script to another account, and reads as
   the site's own in the privacy policy and in DevTools.
6. **Script name** — `<product>-contact-relay`, by the same normalization as the
   site name in `bunny-deployment` Phase 0.
7. **Form fields and language.** Which fields the form has, which are required, and
   the mail's language (the template's `TEXT` block and labels are English).

### Phase 1 — Prepare the mail provider

With `smtp`, create the mailbox with a long random password, keep that for Phase 3, set
`SMTP.host` in Phase 2, and skip the rest of this phase.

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

Keep it one file, as Phase 1 of `bunny-edge-script-deployment` explains, and copy that
skill's `bunny-sdk.d.ts` next to it for type checking.

### Phase 3 — Create the Edge Script and its secret

Follow Phase 2 of `bunny-edge-script-deployment`, with the name `<product>-contact-relay`.
The secret is the one the adapter declares: `LETTERMINT_API_TOKEN`, `BREVO_API_KEY` or
`SMTP_PASSWORD` (table under **Mail providers**). For Lettermint, set `LETTERMINT_ROUTE` as
a plain variable only if the project defines more than one route.

### Phase 4 — Give it the relay hostname

Follow Phase 3 of `bunny-edge-script-deployment`, with `forms.<domain>`.

### Phase 5 — Decide on a rate limit at the edge (Shield)

The in-script limiter only catches a burst that keeps hitting one isolate. Shield counts
globally, but **leave it off for a contact form**: it can set cookies, and its JavaScript
challenge gives a real visitor the error state, because the form posts with `fetch`.
Details and the options of a rule: Phase 5 of `bunny-edge-script-deployment`.

Without Shield, the honeypot, the minimum fill time, the in-script limit and the fixed
recipient remain. Nobody can use the relay to mail third parties; the leftover risk is a
flooded inbox, or a mail host that blocks the relay's mailbox. Record the decision, and
revisit it when spam arrives.

### Phase 6 — Deploy from GitHub Actions

Follow Phase 4 of `bunny-edge-script-deployment`, with `<purpose>` = `contact-relay` and
`<PREFIX>` = `BUNNY_RELAY`. Add one variable, `BUNNY_RELAY_LIVE_ORIGIN`
(`https://<domain>`, a key in `ORIGINS`), and make two changes to the workflow.

Before *Deploy and publish*, refuse the template's placeholders. A relay deployed with them
answers `403` to every real visitor, and the job would still be green:

```yaml
      - name: Refuse an unconfigured relay
        run: |
          if grep -qE '"https://(www\.)?example\.com"|no-reply@example\.com' edge/contact-relay.ts; then
            echo "::error::edge/contact-relay.ts still carries example.com placeholders"
            exit 1
          fi
```

Replace the smoke test. A foreign origin is refused and an allowed one accepted; no mail is
sent:

```yaml
      - name: Smoke test
        env:
          RELAY_URL: ${{ vars.BUNNY_RELAY_URL }}
          LIVE_ORIGIN: ${{ vars.BUNNY_RELAY_LIVE_ORIGIN }}
        run: |
          test -n "$RELAY_URL" && test -n "$LIVE_ORIGIN" || { echo "smoke test variables are missing"; exit 1; }
          sleep 10 # the publish needs a moment to reach the edge
          bad=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Origin: https://not-allowed.invalid' "$RELAY_URL")
          pre=$(curl -s -o /dev/null -w '%{http_code}' -X OPTIONS -H "Origin: $LIVE_ORIGIN" "$RELAY_URL")
          echo "refused origin: $bad (want 403), preflight: $pre (want 204)"
          test "$bad" = 403 && test "$pre" = 204
```

A relay set up before this split may use `CONTACT_RELAY_URL` and
`CONTACT_RELAY_LIVE_ORIGIN`; there is no need to rename them.

### Phase 7 — Wire the form

Point the form at the relay URL. The contract it must honor:

| Aspect | Requirement |
| --- | --- |
| Request | `fetch(relayUrl, { method: "POST", body: new FormData(form), headers: { Accept: "application/json" } })` — FormData + `Accept` are CORS-safelisted, so no preflight in the normal case |
| Fields | The `FIELDS` names, plus `consent` (checkbox; FormData sends `"on"`) |
| `website` | Honeypot: present in the HTML, hidden by CSS and `aria-hidden`, `tabindex="-1"`, `autocomplete="off"` |
| `elapsedMs` | **Added in JavaScript at submit time**, never in the HTML: `Date.now()` at submit minus a timestamp taken **on mount**, not at render. A prerendered page's render time is the build's |
| `policyVersion` | Hidden input with the date and language of the privacy policy shown, e.g. `December 28, 2026 (en)`; see below. Without it the relay still sends, and the mail says "Policy version: not sent" |
| Outcome | `res.ok` → success state. Anything else, including a network error → error state **with a `mailto:` fallback**. Never show success on a non-2xx |

**Read `policyVersion` from the policy itself, at build time**, and fail the build if the
date is missing. A second copy in the config falls behind the first time somebody edits the
policy. Include the language, since each language is a text of its own. In Astro, with the
date in the policy's first line:

```ts
const date = policyBody.match(/^(?:Last updated|Dernière mise à jour)\s*:\s*(.+?)\.?\s*$/m)?.[1];
if (!date) throw new Error(`The ${locale} privacy policy needs its "last updated" line`);
const policyVersion = `${date} (${locale})`;
```

```html
<input type="hidden" name="policyVersion" value={policyVersion} />
```

`FormData` picks the field up by itself, so the submit script needs no change. *(Built and
checked against a local stand-in for the relay, 2026-12-29.)*

The reference implementation is the `ContactSection.tsx` client component of the
site this was ported from, with the
`mailto:` fallback when no endpoint is configured, the on-mount timestamp, and the
honeypot. Keep the relay URL in config rather than in the component, so a preview
build can point elsewhere if it ever needs to.

### Phase 8 — Legal pages

The relay involves two processors that the privacy policy must name: **bunny.net**
(BunnyWay d.o.o., Slovenia — which already hosts the site) and the **mail
provider** (Lettermint: Netherlands; Brevo: France). With `smtp`, the second one is the
mail host, which the policy usually names already. It changes nothing else, and
that is the payoff of the four rules:

- **No cookies, no third-party request from the browser.** The form posts to the
  site's own subdomain; the provider is called server-side. A "no cookies, no
  consent banner" statement stays true.
- **Retention is the inbox's.** The relay keeps nothing. Its log lines carry outcomes
  only, no content and no IP address, because Bunny does not document how long it keeps
  script logs. The in-script limiter holds the IP in memory for its window; say so.
- **The relay's pull zone writes access logs too.** Check its settings as for the site
  (**Access logs** in `bunny-knowledge`).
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

> [!NOTE]
> **Test accents with a browser-like client, not with `curl` in Git Bash.** On Windows,
> `curl -F` sent `äö` as `e4 f6` (Windows-1252) instead of UTF-8, and the mail showed `�`.
> That looks like a relay bug and is none. Use Node's `fetch` with `FormData`, or the
> form itself. *(2026-12-28.)*

Then confirm in the received mail: the subject has no `[PREVIEW]` marker for a
live origin, **Reply-To** is the submitted address, and the consent block carries
the timestamp. Check the script's logs in the dashboard. They must show
`relayed stage=live`, `honeypot filled`, and **no submitted value anywhere**.

Finally, submit once through the real form in a browser, from each origin in
`ORIGINS`. That mail must name the policy version; "not sent" there means the hidden
field is missing from the form.

---

## Loop Exit Conditions

Stop and report when all hold:

- The workflow is green on `main`, and the script's current release came from it
- Refused origin `403`, missing origin `403`, preflight `204` with the origin echoed and `no-store`
- Invalid payload `400` naming fields only
- Honeypot submission `200` and no mail
- Real submission `200`, mail delivered, Reply-To correct, preview marked when sent from a preview origin
- Logs contain outcomes only
- The decision on Shield is recorded with its reason
- The privacy policy names both processors

Stop and ask if: the provider's account gate is still pending, e.g. Lettermint team verification (sends will 502
for real visitors); the domain's DNS already carries mail records you would have
to change; or a Shield plan upgrade would be needed.

---

## Known Gotchas

Those of any Edge Script are in `bunny-edge-script-deployment`. The ones here are mostly
anticipated from the docs and the port. Rows with a date were observed; promote or correct
the others on first contact.

| Symptom | Cause | Fix |
| --- | --- | --- |
| Every visitor gets the error state; script returns `502` | The provider refuses the send: account gate pending (Lettermint: `550 … not in team`) or `From` domain unauthenticated. The log line names provider and HTTP status | Clear the gate and the domain per the provider note; test with an allowed address meanwhile |
| Accented letters arrive as `�` in a test mail | The test client sent Windows-1252, not UTF-8 *(2026-12-28)* | Test with Node's `fetch` or the form; see Phase 9 |
| `502`, log line `SMTP AUTH: code 535` | Wrong mailbox password, or `FROM` is an alias instead of the mailbox | Set `SMTP_PASSWORD` again; `FROM` has to be the mailbox itself |
| `503 mail_not_configured` | Secret missing, or named differently (dashboard does not uppercase) | Set the adapter's secret (`LETTERMINT_API_TOKEN`, `BREVO_API_KEY`) under its exact name |
| `502`, provider log shows `401` on Brevo | The **SMTP key** was stored where the **API key** belongs | Create a v3 API key (SMTP & API → API Keys), store it as `BREVO_API_KEY` |
| Form fails in the browser, curl works | Origin string mismatch — trailing slash, `http`, or `www` missing from `ORIGINS` | Copy the `Origin` header from DevTools into `ORIGINS` |
| Workflow fails on the placeholder check | `ORIGINS` / `FROM` still `example.com` | Fill Phase 0 values into the config block |
| Rate limit never triggers | Requests spread across isolates and PoPs | Expected; Phase 5 weighs a Shield rule |
| Mail "delivered" but not in the inbox | Recipient-side filtering | `transactional-email-knowledge` → *Deliverability* |
