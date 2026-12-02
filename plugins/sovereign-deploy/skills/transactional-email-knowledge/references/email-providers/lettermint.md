# Lettermint (SMTP relay)

Lettermint relays mail over `smtp.lettermint.co` on port `587` (STARTTLS) or `465` (implicit TLS).
Unlike Brevo's flat account model, every credential is scoped to a **Project** — Lettermint's
hierarchy is **Team → Project → Route** — so before touching SMTP at all there is a project
decision to make (see [§0](#0-team--project-structure-decide-before-you-generate-a-credential)).
Getting mail flowing then needs the same two independent pieces as any relay: a **credential**
the relay accepts, and a **sender domain** the relay is allowed to send as.

Fixed connection settings (same for every Lettermint project):

| Field | Value |
| --- | --- |
| `SMTP_HOST` | `smtp.lettermint.co` |
| `SMTP_PORT` | `587` (STARTTLS → `tls: true`) — or `465` for implicit TLS |
| `SMTP_USER` | `lettermint` (literal string — **not** an email/login, and the same for every project) |

---

## 0. Team & Project structure (decide before you generate a credential)

Lettermint's hierarchy is **Team → Project → Route**: a *Project* is an isolated sending context
with its own routes, message history, reputation, and Project API tokens — a project's domain
associations also control which sender addresses it may use. Deciding project layout *before*
generating credentials avoids re-provisioning later.

Reasons to split into multiple projects:

- **Separate environments** — production, staging, development each get their own project.
- **Isolate applications** — different apps don't share credentials.
- **Independent analytics/history** — message history and reputation don't mix.
- **Access management** — a Team Owner reaches every project; a regular member only reaches
  projects explicitly granted to them. Splitting `<app>-preview` / `<app>-live` into separate
  projects is what actually lets you keep developers out of the **live** project (and hence out
  of production email traffic) — access is granted per project, not by a role flag on one shared
  project.

> [!IMPORTANT]
> **Multiple projects only give you per-stage isolation for consumers that are themselves
> per-stage.** An app's *own* default SMTP (an app's 2FA mail, etc.) is genuinely per-stage, so
> `<app>-preview`/`<app>-live` projects are the right fit there. But the other two outbound-mail
> consumers in a PS-integrated stack are **instance-level, not per-stage**:
>
> - **ZITADEL notification SMTP** is one provider **shared by every org on the ZITADEL
>   instance** (invite / email-verification / password-reset mail) — configured once per IdP
>   instance, which on a production instance served **both** live and preview orgs.
> - **Platform Service `[mail]`** (`PLATFORM__MAIL__*`) is likewise **one relay per PS stage,
>   shared by every consuming app** — not per app, and not split by any one app's own environment.
>
> Wiring a `<app>-preview` project's credential into either of those two surfaces doesn't
> actually scope preview traffic — the surface is shared across every org/app on that instance,
> so it would just be an arbitrarily-chosen shared credential with a misleading name. Use a
> **separate, deliberately-shared** project for ZITADEL/PS, named after the platform it serves, and
> reserve per-stage projects for an app's own default SMTP. The general form of this rule
> (it isn't specific to Lettermint) is [`../../SKILL.md`](../../SKILL.md) → *Credential scope*.

> [!NOTE]
> **Free-tier accounts get exactly one project — the multi-project split above is aspirational
> until you upgrade.** With a single project available, there is no way to give ZITADEL/PS a
> separate shared project from an app's own default SMTP, or to split `<app>-preview`/
> `<app>-live` apart: every consumer necessarily authenticates through the **same** project (and
> the same domain/sender inside it). This isn't a workaround to design around — it's the correct
> fallback: use the one project's credential everywhere (`~/.secrets/lettermint/.env.<profile>`,
> reused for the ZITADEL notification provider, the PS `[mail]` config, *and* any app's own default
> SMTP), and revisit the split from this section once/if the plan allows more than one project.
> Don't invent naming (`<app>-preview`, etc.) that implies isolation that doesn't actually exist
> on a single-project account — it's misleading and just needs undoing later.

---

> [!IMPORTANT]
> **`550 ... Recipient <addr> not in team. Unverified teams can send mail only to team
> members.`** is a **third, independent gate** — on top of a valid credential (§1) and a
> verified sender domain (§2) — and it is the one most likely to bite on a brand-new account: an
> **unverified team** may only send to addresses that are themselves team members, no matter how
> correct the credential and domain are. It is **not** a separate thing to go discover — it is
> literally the **4th step of Lettermint's own "Getting started" onboarding checklist**
> (dashboard homepage): *Create a team* → *Create a project* → *Add a domain* → **Request
> verification**. The first three map onto §0/§1/§2 above; this gate is just the last checklist
> item still pending:
>
> 1. The first three onboarding steps (team, project, domain — §0/§2) are prerequisites for the
>    verification form and are typically already done by the time you're testing SMTP.
> 2. Click **Request verification** and submit the questionnaire (account type, website, email
>    category — transactional/broadcast, unsubscribe handling, projected volume).
> 3. Wait — Lettermint reviews it "usually within a few hours" (Amsterdam time); observed in
>    practice: **well under 2 hours** (a freshly created account, 07:40 → verified and confirmed
>    sending to an external address by 09:17), so treat "a few hours" as a conservative upper
>    bound, not the typical case. The dashboard checklist shows *Request verification* as
>    **Completed** once the request is **sent** (not once it's **approved**) — don't read a
>    checked box there as "sending unlocked."
>    Approval unlocks sending to any recipient; check for a confirmation email/dashboard status
>    change rather than the checklist item.
>
> Until approved, `check-smtp-creds.py --to <addr>` (§4) only succeeds against a **team-member**
> address — use one of those to prove auth+domain first, then re-test with a real external
> recipient once verification clears.

---

## 1. Get the SMTP credential

**Do this in:** the target **Project** (created/selected per §0) → **enable SMTP** in the
project's settings, then **API Tokens → generate**.

- The **login** (`SMTP_USER`) is always the literal string `lettermint` — identical for every
  project, unlike Brevo's per-account `b<digits>@smtp-brevo.com` login.
- The **password** (`SMTP_PASSWORD`) is the **Project API token**, prefixed `lm_…`. It **is** the
  SMTP credential — Lettermint has no separate "SMTP key" vs "API token" distinction the way
  Brevo has "SMTP key" vs "master password"; one token serves both the HTTP API and SMTP for that
  project.

> [!NOTE]
> If the token has **IP allowlisting** enabled, SMTP connections must originate from an
> authorized IP — the same class of gate as Brevo's *Authorized IPs*. A hosted IdP (ZITADEL Cloud)
> has an egress IP you don't control, so leave allowlisting off for a token an instance-level
> consumer (ZITADEL/PS) will use.

---

## 2. Authenticate the sender (domain verification)

Lettermint requires **three** DNS records per domain, added under the project's **Domains** →
**Add a domain** (copy Lettermint's exact generated values — don't hand-craft):

| Type | Name | Purpose |
| --- | --- | --- |
| `TXT` | `_dmarc.<domain>` | DMARC — protects the domain against abuse. Value e.g. `v=DMARC1; p=quarantine; rua=mailto:dmarc@<domain>`. |
| `TXT` | `lettermint._domainkey.<domain>` | DKIM — signs outgoing mail. Value starts `v=DKIM1;k=rsa;p=…`. |
| `CNAME` | `<slug>-bounces.<domain>` (e.g. `lm-bounces.<domain>`) | Bounce handling → target `bounces.lmta.net`. |

> [!TIP]
> **A `Failed to verify N of 3 domains` error right after adding the records is expected —
> don't troubleshoot it.** DNS propagation is not instant, and the bounce **CNAME** in particular
> is consistently the slowest of the three to become visible. Wait ~5 minutes and re-check;
> Lettermint **monitors the records automatically in the background** and flips each one to
> `Verified` as it settles (watch `https://app.lettermint.co/domains/<your domain>/dns`) — there
> is nothing else to do but wait.

**Cloudflare specifics** (the common case — see the
[add-DNS-records-on-Cloudflare guide](https://lettermint.co/knowledge-base/guides/add-dns-records-cloudflare)):

- Set **TTL: Auto** for all three records.
- The bounce **CNAME must be DNS Only (grey cloud)**, not Proxied — a proxied CNAME resolves to
  Cloudflare's IPs and breaks bounce handling. (Same gotcha as Brevo's DKIM CNAMEs on Cloudflare.)

A domain is associated with the **project** you added it under — its sender addresses are only
usable from routes/credentials in that project, which is the mechanism behind the project-level
sender isolation described in §0.

---

## 3. The creds file

Put the connection + credential in a gitignored, per-provider profile file (never in a repo, never
pasted into chat). One file per target (`<platform>`, `<app>-preview`, …) — pick the profile name
to match the **project** the token belongs to, per the §0 callout:

```dotenv
# ~/.secrets/lettermint/.env.<profile>   (template: templates/smtp.env of this skill)
SMTP_HOST=smtp.lettermint.co
SMTP_PORT=587
SMTP_USER=lettermint
# the Project API token, pasted whole (comments on their own line: check-smtp-creds.py keeps an inline "# …")
SMTP_PASSWORD=lm_…
SMTP_FROM=Acme <no-reply@example.com>
```

The ZITADEL MCP **auto-discovers** the `~/.secrets/lettermint/` folder from the profile name; if
another relay's folder holds the same profile name (`~/.secrets/brevo/.env.<profile>`, …),
discovery fails and you pass `credsDir: "lettermint"` ([`../../SKILL.md`](../../SKILL.md) → *How
the ZITADEL MCP finds it*).

---

## 4. Pre-flight the creds (before touching ZITADEL)

Test the relay directly with the provider-agnostic [`check-smtp-creds.py`](../../scripts/check-smtp-creds.py) — it isolates a
bad **credential** (step 1) from a bad **sender** (step 2) *before* you wire anything:

```bash
# auth only (no mail sent) — proves connect + TLS + credential:
python check-smtp-creds.py --profile <profile> --creds-dir lettermint

# add --to to also test the sender (real send; needs the domain verified):
python check-smtp-creds.py --profile <profile> --creds-dir lettermint --to you@example.com
```

`535 ... Authentication failed` → fix the token (step 1); a send refused for the sender → wait out
domain verification (step 2). The password is read from the creds file, never passed as an arg.

---

## 5. Wire into ZITADEL and verify

Nothing Lettermint-specific: follow the SMTP wiring procedure of the skill that configures the
ZITADEL instance (`zitadel-knowledge` → `references/smtp.md`, when installed), with
`credsDir: "lettermint"` and the deliberately shared profile from §0.

---

## 6. HTTPS send API (consumers that cannot speak SMTP)

For a consumer that has `fetch` but no SMTP client — an edge function such as the one behind a
static site's contact form — Lettermint takes the same mail over HTTPS.

| Aspect | Value |
| --- | --- |
| Endpoint | `POST https://api.lettermint.co/v1/send` |
| Auth header | `x-lettermint-token: <Project API token>` — the **same** `lm_…` token as `SMTP_PASSWORD` (§1) |
| Body | JSON: `from` (`"Name <addr>"`), `to` and `reply_to` as **arrays of strings**, `subject`, `text` (and/or `html`), optional `route` |
| Success | `202`, body with `message_id` and `status` |
| Gates | The same three as SMTP: valid token, verified sender domain (§2), verified team. Leave the token's **IP allowlisting off** for an edge consumer — it leaves from whichever PoP ran it |

Pre-flight without SMTP, keeping the token out of argv and the transcript:

```bash
read -rs LM && curl -sS -o /dev/null -w '%{http_code}\n' https://api.lettermint.co/v1/send \
  -H "x-lettermint-token: $LM" -H 'content-type: application/json' \
  -d '{"from":"<From>","to":["<team-member address>"],"subject":"pre-flight","text":"ok"}'
unset LM
```

`202` proves token and sender. A `401`/`403` points at the token. Any other `4xx` that names
the sender points at the domain verification. The exact codes are unverified, so record
them on first contact.

---

## Troubleshooting

| `zitadel_test_smtp_config` / `check-smtp-creds.py` says… | Cause | Fix |
| --- | --- | --- |
| `535 ... Authentication failed` | Wrong/stale/truncated **Project API token**, or the token belongs to a different project than the `SMTP_USER`/`From` you're testing. | Re-copy the token from **Project → API Tokens**; confirm it's the token for the intended project. |
| Auth fails only from one host/network, works from another | **IP allowlisting** is enabled on the token and the sending IP isn't authorized. | Add the sending IP under the token's allowlist, or (for an uncontrollable egress like ZITADEL Cloud) leave allowlisting off. |
| `Failed to verify N of 3 domains` immediately after adding records | Expected — DNS hasn't propagated yet, especially the bounce **CNAME**. | Wait ~5 minutes; Lettermint auto-rechecks and flips each record to `Verified` on its own. Nothing to reconfigure. |
| `550 ... Recipient <addr> not in team. Unverified teams can send mail only to team members.` | The dashboard's **"Getting started"** checklist item 4, *Request verification*, hasn't been **approved** yet — a checked-off "Completed" there means *submitted*, not *approved* (see the box above §1). | Test with a **team-member** address in the meantime; wait for verification approval (usually a few hours) before relying on external recipients. |
| Auth OK, but the send is refused / sender not allowed | The `From:` domain isn't verified yet (§2), or the domain was added under a **different project** than the one the token belongs to. | Finish domain verification; confirm the domain and the token share the same project. |
| Mail "sent" but never arrives | Delivered but filtered, or a silent bounce. | Check the project's message history / logs in the Lettermint dashboard for the per-message status. |
| Lettermint shows **Delivered** (`250 … Queued email for delivery`), the recipient sees nothing | **Delivered** means the recipient's MX accepted the message — its spam filter or quarantine acts afterwards, invisible to Lettermint. ZITADEL's default identity-mail texts are the usual victim. | Have the recipient's IT look the mail up by its `Message-ID` and search the quarantine; see [`../../SKILL.md`](../../SKILL.md) → *Deliverability*. |

---

## References

- [Projects and Routes — introduction](https://lettermint.co/docs/platform/projects-and-routes/introduction)
- [Add DNS records on Cloudflare](https://lettermint.co/knowledge-base/guides/add-dns-records-cloudflare)
- [Send email with SMTP](https://lettermint.co/docs/guides/send-email-with-smtp#enable-smtp)
