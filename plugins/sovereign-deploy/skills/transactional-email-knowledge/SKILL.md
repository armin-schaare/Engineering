---
name: transactional-email-knowledge
description: >-
  Shared knowledge base for sending transactional email through an SMTP relay, independent of
  any one provider or consumer — the relay model (account or project, sending domain, credential
  scope: one deliberately shared credential vs. per app or per stage), sender authentication
  (SPF via the return-path, DKIM, DMARC alignment), the ~/.secrets/{provider}/.env.{profile}
  creds convention and how the ZITADEL MCP discovers it, the pre-flight credential test, the
  consumers (ZITADEL identity mails, Platform Service invitations, an app's own default SMTP,
  and a static site's contact relay over the relay's HTTPS API) and where each is wired, and
  deliverability after a relay says "Delivered". Ships the per-provider notes (Lettermint,
  Brevo — SMTP and HTTPS send API), the smtp.env template and check-smtp-creds.py. Not invoked directly.
user-invocable: false
---

# Transactional Email Knowledge Base

**Transactional email** is the mail a system sends on its own in response to an event — an
invitation, an email-address verification, a password reset, a one-time code — as opposed to
newsletters. On this stack it leaves through an **SMTP relay**, a hosted mail-sending service
such as Lettermint or Brevo, never through a self-run mail server. This file covers what is
true for every relay and every consumer; what differs per relay lives in
[`references/email-providers/`](references/email-providers/index.md).

How each consumer is wired is owned elsewhere — see *The consumers* below. This skill
owns the relay side: the credential, the sender domain, the creds file, and the pre-flight
test.

---

## The relay model

Every relay has the same three pieces, whatever it calls them:

| Piece | What it is | Lettermint | Brevo |
| --- | --- | --- | --- |
| **Account / project** | The isolated sending context: its own credentials, message log and reputation | Team → **Project** (credentials are per project) | One flat account |
| **Sending domain** | A domain the relay may send as, proven by DNS records | Added per project — only that project may send as it | Added per account |
| **Credential** | Host, port, login, password/key | Project API token, login is the literal `lettermint` | Generated SMTP key, login `b<digits>@smtp-brevo.com` |

Two independent gates sit between a credential and a delivered mail, and they fail
differently: a bad **credential** fails at SMTP `AUTH` (`535`, or ZITADEL's
`could not add smtp auth`); an unauthenticated **sender** passes `AUTH` and is refused at
send time. Some relays add a third, account-level gate on new accounts — Lettermint's
unverified team, Brevo's IP authorization and transactional activation; the provider notes
name it.

### Credential scope: match the consumer, not the relay's granularity

A relay that slices credentials finely (Lettermint's per-project tokens) invites one
credential per app and stage. That fits only a consumer that is itself per app and per stage.
**Pick the credential's scope from the consumer's scope:**

- **Instance-level consumers get one deliberately shared credential.** The ZITADEL SMTP
  provider is shared by every organization on the ZITADEL instance, and the Platform Service
  `[mail]` relay by every app on its stage. A `<app>-preview` credential wired into either does
  not scope preview traffic; it gives a shared surface a misleadingly narrow name. Use one
  shared project or profile, named after the platform it serves.
- **Only an app's own default SMTP is per stage** — `<app>-preview` and `<app>-live` projects,
  which is also what keeps developers out of the live project's message log on relays that
  grant access per project.
- **A plan with a single project collapses the split.** Every consumer then authenticates
  through the one project; use its credential everywhere and do not invent per-stage profile
  names that imply an isolation that does not exist.

The worked example is [`references/email-providers/lettermint.md`](references/email-providers/lettermint.md)
→ *Team & Project structure*.

---

## Sender authentication

A receiving server judges a mail by three DNS-backed checks. The relay shows the records to
publish; copy its values, do not hand-craft them.

- **SPF** checks the **envelope sender** (the return-path, `MAIL FROM`), not the `From:` header
  the reader sees. Relays set the return-path to a bounce domain: Lettermint to
  `<slug>-bounces.<your-domain>`, a CNAME to `bounces.lmta.net` whose SPF record authorizes
  Lettermint's servers; Brevo to a domain of its own, so the SPF that passes is Brevo's. **Never
  add a second `v=spf1` record** to your apex for a relay — it is not what gets checked, and two
  SPF records make SPF fail outright.
- **DKIM** signs the message with a key published under your domain
  (`lettermint._domainkey.<domain>` as TXT; Brevo's `brevo1/brevo2._domainkey` as CNAMEs, so it
  can rotate keys). The signature carries `d=<your-domain>`.
- **DMARC** passes when SPF **or** DKIM passes **and is aligned** with the `From:` domain.
  Alignment is **relaxed** by default (no `aspf=`/`adkim=` tag): the organizational domains must
  match, not the exact hosts. So Lettermint's `lm-bounces.example.com` return-path aligns SPF
  with `From: no-reply@example.com`; Brevo's return-path does not, and DMARC passes through
  DKIM alone. Either way `p=quarantine` or `p=reject` is safe once DKIM is published. Keep the
  existing `_dmarc` record — a relay needs one to exist, never a second.

A `no-reply@` address cannot receive a verification code, so authenticate the **domain**, not
the single sender: every address on an authenticated domain is then accepted.

---

## The creds file

All consumers of one relay need the same key, so it lives in **one gitignored place** and never
in a repository or the conversation:

```text
~/.secrets/<provider>/.env.<profile>     e.g. ~/.secrets/lettermint/.env.<profile>
~/.secrets/<provider>/.env               the provider's base profile
```

The keys are relay-agnostic — `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASSWORD`,
`SMTP_FROM` (`"Name <addr>"`) — and the **folder is the provider namespace**, so several relays
sit side by side. Template: [`templates/smtp.env`](templates/smtp.env). Name the profile after
the credential's **scope** (above), not after a deploy stage.

### How the ZITADEL MCP finds it

The ZITADEL MCP (bundled with this plugin; setup in [`CONNECTORS.md`](../../CONNECTORS.md))
reads the file server-side, so a tool call names a non-secret **`credsProfile`** and the key
never enters the transcript. It resolves the file in this order — verified against the fork's
`src/utils/smtp-creds.ts`:

1. **`SMTP_ENV_PATH`** — a full path to a base `.env`; a profile picks the sibling
   `.env.<profile>` in **that one folder**. It is a **process-wide** environment variable of the
   MCP server (also picked up from `~/.secrets/zitadel/.env`, which the server loads into its
   environment at startup), and it **wins over `credsDir`**: while it is set, `credsDir` is
   ignored and nothing is discovered. Earlier docs called it a mere "override of the base path";
   set it and every provider folder but one becomes unreachable. **Leave it unset.**
2. **`credsDir`** — a bare folder name under `~/.secrets` (`"lettermint"`) or an absolute path.
3. **Discovery** — every `~/.secrets/*/` folder is scanned for `.env[.<profile>]` that defines
   `SMTP_HOST`. Exactly one match is used. **Two provider folders holding the same profile
   name make discovery fail** with an "Ambiguous SMTP creds" error — pass `credsDir`, or give
   the profiles distinct names. A named profile with no match is an error too; with no profile
   and no match the tool expects every value as an argument.

Any value passed as a tool argument overrides the file — but a `password` argument lands in the
transcript, so use `credsProfile`.

### Pre-flight the credential

Before wiring any consumer, test the relay directly with
[`scripts/check-smtp-creds.py`](scripts/check-smtp-creds.py). It speaks plain SMTP, resolves the file the
same way (`--creds-dir`, then discovery; `--env-file` for an explicit path) and reads the
password only from the file:

```bash
python <skill-dir>/scripts/check-smtp-creds.py --profile <profile> --creds-dir lettermint            # connect, TLS, AUTH
python <skill-dir>/scripts/check-smtp-creds.py --profile <profile> --creds-dir lettermint --to you@…  # plus a real send
```

AUTH failing isolates a bad credential; AUTH passing and the send refused isolates the sender.
The script does **not** read `SMTP_ENV_PATH` — one more reason to leave that unset, or the
pre-flight test and the MCP read different files.

---

## The consumers

The same relay feeds up to four senders. This skill owns the relay side; each consumer's
wiring is owned where it is listed:

| Consumer | Sends | Scope | Wiring owned by |
| --- | --- | --- | --- |
| **ZITADEL notification SMTP** | Identity mails: email verification, password reset, OTP setup, invitation-accept initialization | One per ZITADEL instance | `zitadel-knowledge` → `references/smtp.md` (MCP tools, IAM grant, the real test mail); `zitadel-instance-sync` applies it from a desired-state file |
| **Platform Service `[mail]`** | The invitation mail | One per PS stage, shared by every app | `platform-service-integration-scaffold` → *Phase 3·mail* (`PLATFORM__MAIL__*`), from the `platform-dev` plugin when installed |
| **An app's own default SMTP** | The app's own transactional mail (e.g. 2FA codes) | Per app and stage | `platform-service-integration-scaffold` → *Phase 3·mail*, *App-level default*: the soft-failing all-or-nothing gate, from the `platform-dev` plugin when installed |
| **A static site's contact relay** | One plain-text mail per contact-form submission, Reply-To set to the visitor | Per site — one credential serves its live and preview origins | `bunny-contact-relay`. Speaks the relay's **HTTPS send API**, not SMTP, since an edge function has `fetch` but no SMTP client. The credential is an Edge Script secret, not a `~/.secrets` file. Each provider note's *HTTPS send API* section gives the contract and a curl pre-flight |

The CLI consumers (CI/CD variables, an app's deploy env) take the key by **source-and-pipe** in
one command — `set -a; . ~/.secrets/<provider>/.env.<profile>; set +a` and then
`"$SMTP_PASSWORD"` — so only the file path reaches the transcript.

---

## Deliverability: after the relay says "Delivered"

Verified on a law firm's self-hosted MX (2026-10-12), where a ZITADEL verification mail
vanished while the Platform Service invitation through the same relay, sender and DKIM key
arrived:

- **"Delivered" only means the recipient's MX accepted the mail** (`250 … Queued`). A gateway
  such as **NoSpamProxy** or **Microsoft Defender** quarantines afterwards, invisible to the
  relay. No relay status distinguishes an inbox from a quarantine.
- **The strongest remaining phishing signal is a sender domain that differs from the domain the
  button or logo links to** — `From: no-reply@example.com` with a button to `*.zitadel.cloud`.
  Fix it by aligning the two: **send from the link's domain** (e.g. a product domain added as
  its own sending domain at the relay — on Lettermint, its own domain in the project), or **put
  the linked service on a custom domain under the sender's domain** (for ZITADEL: a custom
  instance domain).
- **HTML-only mails without a text/plain part cost points.** Send `multipart/alternative` where
  the sender allows it; ZITADEL's identity mails cannot, so their texts carry the rest.
- **The recipient's IT can find one mail by its `Message-ID`** — in NoSpamProxy's message
  tracking, or with a message trace in Microsoft Defender / Exchange Online. Hand them the
  `Message-ID`, the sender, the recipient and the send time from the relay's per-message log; it
  is the one identifier both sides see.

---

## Supporting files

| File | Holds |
| --- | --- |
| [`references/email-providers/index.md`](references/email-providers/index.md) | The shared provider flow, the two error classes, and the provider table |
| [`references/email-providers/lettermint.md`](references/email-providers/lettermint.md) | Lettermint: project structure, unverified-team gate, token, domain records, HTTPS send API |
| [`references/email-providers/brevo.md`](references/email-providers/brevo.md) | Brevo: SMTP key vs. look-alike passwords, account gates, domain authentication, HTTPS send API and its separate API key |
| [`templates/smtp.env`](templates/smtp.env) | The creds file, copied to `~/.secrets/<provider>/.env.<profile>` |
| [`scripts/check-smtp-creds.py`](scripts/check-smtp-creds.py) | The provider-agnostic pre-flight test |
