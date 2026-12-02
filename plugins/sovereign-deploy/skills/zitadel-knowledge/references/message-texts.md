# Identity mail texts (notification message texts)

A working SMTP provider is not enough: ZITADEL's **shipped** notification texts get quarantined by
corporate mail filters. The default *Verify Email* mail is HTML-only (no text/plain part), has the
generic subject *"Verify email"* / *"Email verifizieren"*, opens with *"A new email has been
added"*, and centers on a button to the `*.zitadel.cloud` domain — while the `From:` is your own
domain. That is the textbook phishing shape. Seen on a law firm's self-hosted MX
(2026-10-12): the PS invitation mail arrived; the ZITADEL verification mail sent minutes later
through the **same** relay, sender and DKIM key was accepted with `250 Queued` — so the relay
showed **Delivered** — and then vanished into the recipient's quarantine. Self-registration
stalls at the code prompt, and nothing on our side reports an error.

Override the texts of **every e-mail type**, not only `verifyemail` (what Login V2
self-registration sends — i.e. every PS invitee who registers): the other defaults are no better.
`password_change` arrives titled *"ZITADEL - Passwort von Benutzer wurde geändert"*, `init` says
the user was created *"im Zitadel"*, and most German defaults use *du*. Set them in every language
the apps serve:

- **Put the code in the subject and pre-header** (`Ihr Bestätigungscode: {{.Code}}`). The user
  can type it from a quarantine preview or notification without clicking anything.
- **Neutral, two-path opening.** The same `verifyemail` template also fires when an existing
  user changes their address, so name both cases ("… registriert oder Ihre E-Mail-Adresse in
  diese geändert") instead of ZITADEL's "A new email has been added".
- **Formal register for professional customers** — the shipped German text uses *du*.
- **Name the account, not the IdP or a product.** The user holds an account with the IdP's
  operator — "Acme-Konto" / "Acme account" — never a "ZITADEL user". Message texts exist per
  **org** or per **instance**, never per app or project, so every product whose users live in
  that org gets the same mail and it cannot name one product; the sender name is the
  instance-wide SMTP `From:` (see [`smtp.md`](smtp.md)) and is equally shared.
- **Drop `{{.ApplicationName}}`** from `invite_user`: unless the caller sets it, it can render
  as "ZITADEL".
- ZITADEL picks the language from the user's **`preferredLanguage`**, which Login V2 sets from the
  browser at registration — a German firm with English browsers gets the `en` text. Set both.

The text fields accept HTML (`<br>`, `<strong>`) and Go-template placeholders (`{{.Code}}`,
`{{.DisplayName}}`, `{{.FirstName}}`, `{{.PreferredLoginName}}`); the button links to `{{.URL}}`
on its own. What ZITADEL cannot be made to do: add a text/plain part, or point the button at a
non-ZITADEL domain (that takes a custom login domain).

## MCP path (preferred)

`zitadel_get_message_text` / `zitadel_set_message_text` cover all ten types (`verifyemail`,
`init`, `passwordreset`, `password_change`, `passwordless_registration`, `verifyemailotp`,
`invite_user`, `domainclaimed`, and the SMS-only `verifyphone` / `verifysmsotp`). The setter reads
the level's own overrides and merges, so pass only the fields to change; `""` resets a single
field to the inherited default. Org level by default (Org Owner); `level: "instance"` sets the
instance default (IAM-level grant).

All eight e-mail types, `de` and `en`, are in the operator-neutral template
[`templates/message-texts.json`](../templates/message-texts.json):
each entry is the argument object of one `zitadel_set_message_text` call. Replace
`${ACCOUNT_BRAND}` with the operator's brand before applying — for an operator named `Acme` that
is `Acme`, giving "Acme-Konto" / "Acme account". The German texts form the compound
`${ACCOUNT_BRAND}-Konto`, so a multi-word brand is joined with hyphens; the English texts avoid
an article in front of the brand, so "a"/"an" never has to agree with it. The SMS types are left
alone; they only matter with an SMS provider. Placeholders differ per type — `{{.Code}}` for the
verification and reset mails, `{{.OTP}}` for `verifyemailotp`, `{{.Domain}}` / `{{.Username}}` /
`{{.TempUsername}}` for `domainclaimed` — so keep each type's own.

> The MCP allows **10 writes per minute**; the 16 calls of the template need two batches. A
> refused call reports `Rate limit exceeded` and writes nothing — rerun just those after a minute.

## Management API + PAT (no MCP)

`GET`/`PUT /management/v1/text/message/{type}/{language}` (org; `x-zitadel-orgid` header) or
`/admin/v1/text/message/{type}/{language}` (instance). **The `PUT` replaces the whole row and
resets every field sent empty**, so read first and resend the fields you keep. A `GET` returning
`isDefault: true` means the level stores nothing and the body is the *inherited* text — do not
write that back, or the defaults freeze into an override.

## Confirm it took

`zitadel_get_message_text` marks each field `(override)` or `(inherits)`. The real check is
triggering the flow — a registration with a fresh address, a password reset;
`zitadel_test_smtp_config` sends a fixed test mail, not these texts. When a recipient still reports nothing, a relay **Delivered** status only means the
recipient's MX accepted it (`250`); ask their IT to search the quarantine.
