# Brevo (SMTP relay)

Brevo (formerly Sendinblue) relays mail over `smtp-relay.brevo.com:587` (STARTTLS). Getting it
working behind ZITADEL/PS mail is two independent steps — a **credential** the relay accepts, and
a **sender** the relay is allowed to send as. Both must be right; the two failures look different
(see [Troubleshooting](#troubleshooting)).

> [!IMPORTANT]
> **`535 5.7.8 Authentication failed` has two distinct causes — rule out the credential *first*,
> then the account gate.** Brevo support's own line is that the **most common** cause is a
> **credential mismatch**: the `SMTP_PASSWORD` is the Brevo **account login password** instead of a
> generated **SMTP key** — the relay rejects the account password every time. So before suspecting anything server-side, confirm the password is a real SMTP key (§1)
> and pre-flight it with [`check-smtp-creds.py`](../../scripts/check-smtp-creds.py).
>
> **Only if a genuinely fresh SMTP key still fails — identically on every port and TLS mode
> (587/465/2525) — is it a server-side account gate**, not the credential. Two gates cause that, both
> resolved in the Brevo UI *before* you touch the credential again:
>
> 1. **IP authorization.** For accounts created after **2024-05-16** this is **on by default** (and can
>    auto-enable on older accounts). Brevo blocks sending from IPs it hasn't authorized and emails a
>    *"Validate your IP address"* link to confirm each one. Check the account inbox for that email and
>    **Settings → Security → Authorized IPs**. ⚠️ A hosted IdP like **ZITADEL Cloud has an egress IP you
>    cannot control or predict**, so IP *enforcement* is impractical there — keep SMTP-key IP blocking
>    **deactivated** for this use case (authorize your own IP only to prove the creds locally).
> 2. **Transactional platform not activated.** New/unvalidated accounts must complete the
>    **Transactional → Email** onboarding ("Welcome to SMTP" → Configuration → Verification) and may
>    require activation by **Brevo support** (open a ticket from the account).
>
> Confirm locally with [`check-smtp-creds.py`](../../scripts/check-smtp-creds.py) — once the gate is cleared, the *same* creds
> authenticate. (The onboarding wizard's "Verification / waiting for log" step just watches for a
> successful send; it never lights up while auth is being rejected upstream — it is not itself the gate.)
>
> *Seen on a production account, per Brevo support on 2026-07-09: once the account was
> **validated** with **transactional sending active** and **IP allow-listing deactivated**, both
> gates were cleared, and a remaining `535 5.7.8` pointed to the credential
> (use a freshly generated SMTP key, not the account login password).*

Fixed connection settings (same for every Brevo account):

| Field | Value |
| --- | --- |
| `SMTP_HOST` | `smtp-relay.brevo.com` |
| `SMTP_PORT` | `587` (STARTTLS → `tls: true`) |

---

## 1. Get the SMTP credential

**Do this in:** the account switcher must show the right org (e.g. **Acme**) →
**Settings → Organization settings → SMTP & API → `SMTP` tab → `+ Generate SMTP key`.**

- The **login** (`SMTP_USER`) is Brevo's SMTP login, shown as `b<digits>@smtp-brevo.com`
  — the same for every key.
- The **password** (`SMTP_PASSWORD`) is a **generated SMTP key**. Copy it once at generation time
  (Brevo shows a newly created key only partially afterwards); paste it whole. To **rotate**, generate
  a new key on the same page and update every service using it — the login username never changes.

> [!WARNING]
> **Two values look like the SMTP password but are *not* usable credentials — both 535:**
>
> 1. the password Brevo **pre-shows** under **Transactional → Email → *Real time*** — a `Login`
>    (`b<digits>@smtp-brevo.com`) with a password right beneath it, visible **only before the
>    account's first message is sent**, then gone. The login is correct; the displayed password is
>    not (it returns `535 5.7.8` despite its placement).
> 2. your Brevo **account login** password.
>
> The credential that authenticates is a **freshly *generated* SMTP key** — the `+ Generate SMTP key`
> button above — pasted whole as `SMTP_PASSWORD` (confirmed on a production account, and by Brevo
> support, 2026-07). Brevo is
> [deprecating the older *master* password](https://help.brevo.com/hc/en-us/articles/7959631848850-Create-and-manage-your-SMTP-keys)
> in favor of these per-integration keys anyway; a fresh key is also dedicated, revocable, and
> known-fully-copied — the most common real auth failure is just a **stale, rotated, or truncated
> copy** of a password. (Keys come in *standard* and *short* variants — length alone does **not** tell
> you whether a value is valid.)

> [!NOTE]
> If **SMTP & API → SMTP** shows *"Unauthorized IP addresses are not blocked for your SMTP keys"*
> and you later click **Activate for SMTP keys** (IP allow-listing), you must first add the
> **sending IP** (the ZITADEL instance's egress, or your CF/PS egress) under **Security →
> Authorized IPs** — otherwise auth starts failing from unlisted hosts. Leave IP blocking off
> until you know the egress IPs.

---

## 2. Authenticate the sender (`no-reply@example.com`)

Brevo accepts the SMTP auth but **rejects the send** if the `From:` sender isn't authenticated —
and since **1 Feb 2024** an authenticated domain is effectively mandatory for deliverability anyway
(Gmail/Yahoo, later Microsoft, sender rules). Two ways to authenticate a sender; for a `no-reply@`
address the second is the practical one.

- **Single sender (dead end for `no-reply@`).** *Senders, domains, IPs → Senders → Add a sender*
  sends a **6-digit verification code** to that address. `no-reply@example.com` has no monitored
  inbox to read the code from, so this path doesn't work here.
- **Domain authentication (the right path).** Authenticate the whole `example.com` domain once — then
  **every `…@example.com` sender, including `no-reply@`, is auto-verified** (no per-address code):
  1. **Settings → Senders, domains, IPs → `Domains` → `Add a domain`** → enter `example.com`, then
     pick a method — Brevo offers three:
     - **Authenticate automatically** (recommended) — Brevo writes the records via a DNS-provider
       integration. Works where supported (e.g. **Cloudflare** — a one-time *"Authorize DNS records
       from Brevo"* consent; it correctly sets the DKIM CNAMEs to **DNS only**).
     - **Authenticate yourself** — add the records manually (needed where auto isn't supported, e.g.
       **AWS Route 53**).
     - **Ask someone else** — share a link so whoever controls DNS (e.g. the IT/DNS team) adds them.
       This is Brevo's built-in version of handing a DNS-change request to IT.
  2. The records Brevo generates per domain are **three** (copy Brevo's exact values — don't
     hand-craft):
     - **1× Brevo-code** `TXT` at the **apex** (`@`), value `brevo-code:<hex>` — ownership proof.
       This code is **per Brevo account** (same value across all your domains).
     - **2× DKIM** `CNAME`: `brevo1._domainkey` → `b1.<slug>.dkim.brevo.com` and `brevo2._domainkey`
       → `b2.<slug>.dkim.brevo.com`, where `<slug>` is the domain with dots as dashes (`example.com`
       → `example-com`). CNAME delegation lets Brevo rotate keys without you editing DNS. *(Not a TXT
       — a common misconception.)*
     - **DMARC** must exist, but **any valid existing `_dmarc` record satisfies it** — don't add a
       second (see the NOTE).
  3. Publish them (or let the automatic/delegate method do it). Manual-path gotchas we hit:
     - **Cloudflare:** the two DKIM CNAMEs must be **DNS only (grey cloud), not Proxied** — a proxied
       CNAME resolves to Cloudflare IPs and breaks the delegation. (Automatic sets this for you.)
     - **Route 53:** the apex `TXT` is one multi-string set — **append** the `brevo-code` as a new
       quoted line, never merged into the SPF string; and confirm the **Save persisted** (a mid-edit
       re-login can silently drop it).
  4. **Verify the records are live at the *authoritative* nameserver** before clicking Authenticate
     (public resolvers cache the old apex TXT; new CNAMEs resolve instantly): e.g.
     `nslookup -type=TXT example.com <authoritative-ns>` and
     `nslookup -type=CNAME brevo1._domainkey.example.com <authoritative-ns>`.
  5. Back in Brevo, click **Authenticate**. Once the Brevo-code + DKIM verify, the domain is
     authenticated and every `@example.com` sender (incl. `no-reply@`) is accepted.

> [!NOTE]
> **Leave your existing SPF and DMARC alone.** SPF is **not required** for Brevo authentication
> (Brevo manages SPF for its shared sending servers; an `include:spf.brevo.com` entry only applies
> to a **dedicated IP**) — and never add a **second** `v=spf1` record. Likewise Brevo only needs a
> valid `_dmarc` record to **exist**; keep the existing one (don't add a second) and optionally
> append `rua=mailto:<addr>@dmarc.brevo.com` for Brevo's reports. `p=quarantine`/`p=reject` is fine —
> the Brevo DKIM signs `d=<your-domain>`, so mail stays DKIM-aligned and passes DMARC.

> [!TIP]
> `SMTP_FROM` must use the authenticated domain: `SMTP_FROM=Acme <no-reply@example.com>`.
> The display name is free-form; only the address's **domain** must be authenticated.

---

## 3. The creds file

Put the connection + credential in a gitignored, per-provider profile file (never in a repo, never
pasted into chat). One file per target (`<platform>`, `<app>-preview`, …):

```dotenv
# ~/.secrets/brevo/.env.<profile>   (template: templates/smtp.env of this skill)
SMTP_HOST=smtp-relay.brevo.com
SMTP_PORT=587
SMTP_USER=b<digits>@smtp-brevo.com
# a freshly generated SMTP key (NOT the pre-shown password), pasted whole — comments on their
# own line, as check-smtp-creds.py keeps an inline "# …" as part of the value
SMTP_PASSWORD=…
SMTP_FROM=Acme <no-reply@example.com>
```

The ZITADEL MCP **auto-discovers** the `~/.secrets/brevo/` folder from the profile name; if
another relay's folder holds the same profile name (`~/.secrets/lettermint/.env.<profile>`, …),
discovery fails and you pass `credsDir: "brevo"` ([`../../SKILL.md`](../../SKILL.md) → *How the
ZITADEL MCP finds it*).

---

## 4. Pre-flight the creds (before touching ZITADEL)

Test the relay directly with the provider-agnostic [`check-smtp-creds.py`](../../scripts/check-smtp-creds.py) — it isolates a
bad **credential** (step 1) from a bad **sender** (step 2) *before* you wire anything:

```bash
# auth only (no mail sent) — proves connect + TLS + credential:
python check-smtp-creds.py --profile <profile>

# add --to to also test the sender (real send; needs the domain authenticated):
python check-smtp-creds.py --profile <profile> --to you@example.com
```

`535 ... Authentication failed` → fix the key (step 1); a send refused for the sender → finish the
domain authentication (step 2). The password is read from the creds file, never passed as an arg.

---

## 5. Wire into ZITADEL and verify

Nothing Brevo-specific: follow the SMTP wiring procedure of the skill that configures the
ZITADEL instance (`zitadel-knowledge` → `references/smtp.md`, when installed), with
`credsDir: "brevo"` when another relay shares the profile name.

---

## 6. HTTPS send API (consumers that cannot speak SMTP)

For a consumer that has `fetch` but no SMTP client, such as an edge function behind a static
site's contact form, Brevo takes the same mail over its REST API.

| Aspect | Value |
| --- | --- |
| Endpoint | `POST https://api.brevo.com/v3/smtp/email` |
| Auth header | `api-key: <API key>`. This is a **v3 API key** (`xkeysib-…`, from **SMTP & API → `API Keys` tab**), **not** the SMTP key from §1 (`xsmtpsib-…`); each one is rejected where the other belongs |
| Body | JSON: `sender` `{name, email}`, `to` as an array of `{email, name?}`, `replyTo` `{email}`, `subject`, `textContent` and/or `htmlContent`. Addresses are **objects**, not `"Name <addr>"` strings |
| Success | `201`, body `{ "messageId": "<…>" }` |
| Gates | Same as SMTP: an authenticated sender domain (§2) and an activated transactional account. **IP blocking for API keys** is a separate switch from the SMTP-key one. Keep it off for an edge consumer, whose egress IP is unpredictable |

> [!WARNING]
> **An API key reaches much more than sending.** A v3 key can read and modify contacts,
> campaigns and account settings, while an SMTP key can only send. Give the relay a key of its
> own, so that revoking it doesn't silence anything else, and store it only as the consumer's
> secret.

Pre-flight, keeping the key out of argv and the transcript:

```bash
read -rs BK && curl -sS -o /dev/null -w '%{http_code}\n' https://api.brevo.com/v3/smtp/email \
  -H "api-key: $BK" -H 'content-type: application/json' \
  -d '{"sender":{"email":"<From address>"},"to":[{"email":"<your address>"}],"subject":"pre-flight","textContent":"ok"}'
unset BK
```

What the status codes mean:

- `201` means the send was accepted.
- `401` means the key itself is wrong, typically an SMTP key passed where an API key belongs.
- `400` naming the sender means the domain isn't authenticated yet.

---

## Troubleshooting

| `zitadel_test_smtp_config` says… | Cause | Fix |
| --- | --- | --- |
| `535 5.7.8 Authentication failed` | **Two causes — check in this order.** **(1) Credential mismatch** (Brevo's stated most-common cause): `SMTP_PASSWORD` is the Brevo **account login password**, or a stale/truncated key — not a real generated **SMTP key**. **(2)** Only if a **genuinely fresh** SMTP key still fails **identically on every port/TLS mode** (587/465/2525) is it a **server-side gate** — **(a)** IP not authorized (on by default for accounts created after 2024-05-16; Brevo emails a *"Validate your IP address"* link) or **(b)** transactional platform not activated / account not validated. | **(1)** Generate a fresh key (**SMTP & API → SMTP**), paste it whole, re-run `check-smtp-creds.py`. **(2a)** Click the *"Validate your IP address"* email and/or **Settings → Security → Authorized IPs**; re-run from that same IP. **(2b)** Complete **Transactional → Email** onboarding; if still blocked, request activation via a Brevo **support ticket**. If a fresh key *still* 535s with the gate cleared, capture the raw relay response (code + text) for Brevo to escalate. |
| `could not add smtp auth, check if both your user and password are correct` | The **value** of `SMTP_USER`/`SMTP_PASSWORD` is wrong, stale, or truncated — **not** the credential *type* (a freshly *generated* SMTP key authenticates; the password Brevo *pre-shows* (Transactional → Email → Real time, pre-first-send) does not — see §1 — and neither does the account *login* password). Rule this out first with `check-smtp-creds.py` (it reproduces the failure locally). | Re-copy the whole value (or generate a fresh SMTP key under SMTP & API → SMTP), paste it into `SMTP_PASSWORD`, re-run `set`. |
| Auth OK, but the send is refused / "sender not allowed / not authenticated" | The `From:` **domain isn't authenticated** (step 2). | Authenticate `example.com` (Brevo-code + DKIM + DMARC) and wait for the records to verify. |
| Auth was working, now fails from a new host | **IP authorization** — a new sending IP isn't authorized (or its *"Validate your IP address"* email is unclicked). | Authorize the IP under **Security → Authorized IPs**, or (for an uncontrollable egress like ZITADEL Cloud) keep SMTP-key IP blocking **deactivated**. |
| Mail "sent" but never arrives | Delivered but filtered, or a silent bounce. | Check **Transactional → Email → Logs** in Brevo for the per-message status/bounce reason; a **Delivered** mail that never arrived was quarantined by the recipient — see [`../../SKILL.md`](../../SKILL.md) → *Deliverability*. |
