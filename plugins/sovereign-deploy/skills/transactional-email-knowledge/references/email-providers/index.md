# SMTP relay providers

Per-relay notes for the relays behind the transactional-mail consumers — the **ZITADEL
notification provider** (identity mails), the **Platform Service `[mail]`** section, an
**app's own default SMTP**, and a **static site's contact relay**, which speaks the relay's
HTTPS API instead of SMTP.

Everything provider-neutral lives in [`../../SKILL.md`](../../SKILL.md): the relay model and
credential scope, sender authentication, the `~/.secrets/<provider>/` creds convention and its
discovery by the ZITADEL MCP, the pre-flight test, which skill wires which consumer, and
deliverability. What genuinely **differs per relay** is only three things, and that is what the
files in this folder cover:

1. **Where you get the SMTP credential** (host / port / login / password-or-key),
2. **How you authenticate the sender** so the relay actually accepts your `From:` address, and
3. **The HTTPS send API** — endpoint, auth header, body shape, success code, and whether its
   credential is the SMTP one or a different, often broader key.

## Shared flow (every provider)

1. **Get an SMTP credential** — an SMTP host, port, login, and a password/key. Prefer a
   dedicated, revocable **SMTP key** over an account/master password where the provider offers one.
2. **Authenticate the sender** — verify the individual sender address, or (better, and required for
   `no-reply@`-style addresses that can't receive a verification code) authenticate the whole
   **sending domain** by publishing the DNS records the provider shows (**DKIM/DMARC**, plus **SPF**
   where the provider requires it — some, like Brevo, manage SPF themselves). Unverified senders are
   accepted at *auth* time but rejected at *send* time.
3. **Store the creds** in a gitignored, per-provider file `~/.secrets/<provider>/.env[.<profile>]`
   (template [`../../templates/smtp.env`](../../templates/smtp.env)); never commit or paste the
   key. The ZITADEL MCP discovers the folder ([`../../SKILL.md`](../../SKILL.md) → *How the
   ZITADEL MCP finds it*).
4. **Test the creds locally first** — before wiring anything, run [`check-smtp-creds.py`](../../scripts/check-smtp-creds.py)
   against the profile to confirm connect → TLS → **auth** (→ optional send). It isolates a bad
   credential from a bad sender **without** touching ZITADEL/PS.
5. **Wire + test** each consumer where it is owned ([`../../SKILL.md`](../../SKILL.md) → *The
   consumers*). For ZITADEL, `[ACTIVE]` ≠ working: only a real test mail proves it.

## Two errors, two causes

| Symptom (from `zitadel_test_smtp_config`) | Layer | Fix |
| --- | --- | --- |
| `could not add smtp auth` / auth rejected | **Credential** (step 1) | Wrong/stale login or password/key — regenerate the SMTP key and re-copy it exactly. |
| Auth OK but the send is refused / sender not allowed | **Sender** (step 2) | The `From:` address/domain isn't authenticated at the relay — verify the sender or authenticate the domain (DKIM/SPF). |

## Providers

| Provider | Doc | Credential source | Sender auth | HTTPS send API |
| --- | --- | --- | --- | --- |
| Brevo | [`brevo.md`](brevo.md) | SMTP key (SMTP & API → SMTP) | Domain: Brevo-code TXT + DKIM CNAMEs (Senders, domains, IPs) | `POST /v3/smtp/email`, `api-key` — a separate, broader **API key** |
| Lettermint | [`lettermint.md`](lettermint.md) | Project API token (Project → API Tokens) | Domain DKIM + bounce CNAME (Project → Domains) | `POST /v1/send`, `x-lettermint-token` — the **same** project token |

*To add a provider (Scaleway TEM, Postmark, Amazon SES, Mailgun, …): copy `brevo.md`'s shape —
a "Get the credential" section, an "Authenticate the sender" section, the
`~/.secrets/<provider>/` profile file, an "HTTPS send API" section, and a short troubleshooting
note — and add a row above. A consumer that sends over HTTPS, such as a site's contact relay, then needs an adapter for
the new provider on its side, written from the HTTPS section.*

> [!IMPORTANT]
> **A provider that slices credentials finely (e.g. Lettermint's per-project API tokens) does
> not mean per-stage credentials for every consumer.** ZITADEL SMTP and PS `[mail]` are
> instance-level and get one deliberately shared credential; see
> [`../../SKILL.md`](../../SKILL.md) → *Credential scope*, and [`lettermint.md`](lettermint.md)
> → *Team & Project structure* for the worked example.
