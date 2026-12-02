# Configure the SMTP provider (instance notifications)

ZITADEL sends the **identity** mails — email verification, password reset, OTP/2FA setup, and
the invitation-accept initialization — through a **notification SMTP provider**. Out of the box
it uses a built-in dev server (fine for dev, not production). Switching it to a real relay
(e.g. Lettermint) is an **instance-level** change: unlike self-registration (org-scoped, ORG_OWNER),
the provider is shared by **every org on the instance**, so it is done **once per ZITADEL
instance** and ZITADEL gates it behind **`iam.read` / `iam.write`** (the Admin API). The MCP
service user therefore needs an **IAM-level manager** grant (e.g. `IAM_OWNER`) — `ORG_OWNER`
alone returns `403`. **Warn the user: this affects the whole instance.**

## MCP path (the automation surface)

The forked ZITADEL MCP adds four tools on the Admin API's `/admin/v1/smtp/*` ("SMTPConfig")
endpoints:

> [!WARNING]
> **The MCP uses the *deprecated* `/admin/v1/smtp/*` family on purpose, not the newer
> `/admin/v1/email/*` ("EmailProvider") the proto docs point to.** This page previously said the
> opposite and told you not to fall back to the deprecated endpoints. On ZITADEL Cloud the new
> family is partly unimplemented or stale: `POST /email/smtp/{id}/_test` answers `501 not
> implemented`, and `POST /email/_search` does not reflect updates made through
> `PUT /email/smtp/{id}` — the Console, which reads the same list, shows them stale too. The
> rationale is pinned in the fork's `src/tools/smtp.ts` header. A hand-rolled script against
> `/email/*` reproduces those failures.

- `zitadel_get_smtp_config` — list the instance SMTP providers, which one is **active**, its
  host and sender. Secrets are never returned. (read-only)
- `zitadel_set_smtp_config` — create-or-update the SMTP provider and (by default) **activate**
  it. **Idempotent:** it reads first and reuses a matching provider (by `description`, host or
  sender) via `PUT`, otherwise creates one via `POST`; the port is folded into `host` (ZITADEL
  wants `host:port`), and auth is sent as the `SMTPPlainAuth` oneof.
- `zitadel_activate_smtp_config` — activate an existing provider by id (rarely needed on its own,
  since `set` activates by default).
- `zitadel_test_smtp_config` — send a **real test mail** through a provider (by id, or the active
  one by default) to a `receiverAddress` you can check. Tests by id so it reuses the stored
  password (no secret in the chat) and surfaces the **relay's own rejection reason** on failure
  (e.g. `could not add smtp auth` → wrong SMTP key). This is the authoritative "did it work"
  check — a provider can be `[ACTIVE]` yet still bounce every mail.

**Pass the creds by profile, not by value — the key must not enter the conversation.** The relay
creds live in a gitignored file `~/.secrets/<provider>/.env.<profile>` (`SMTP_HOST`/`SMTP_PORT`/
`SMTP_USER`/`SMTP_PASSWORD`/`SMTP_FROM`). That convention, its template, how the MCP discovers the
folder (and when it cannot: two provider folders sharing a profile name, or a set
`SMTP_ENV_PATH`), and the pre-flight credential test are owned by the
`transactional-email-knowledge` skill. Then call:

```text
zitadel_set_smtp_config({ credsProfile: "<profile>", credsDir: "lettermint" })
```

The MCP reads `SMTP_*` server-side, splits `SMTP_FROM` (`"Name <addr>"`) into ZITADEL's sender
fields, and never returns the password. Any field can still be overridden as an arg (arg > file) —
but passing `password` as an arg **does** land in the transcript, so use `credsProfile`.

Run these via an identity holding the **IAM-level** grant (extend the standing `svc-zitadel-mcp`
key — see the plugin's `CONNECTORS.md`). If a call returns **`403`**, that IAM grant is
missing — stop and add it.

## Provider specifics (credential + sender authentication)

Everything above is provider-agnostic. What differs per relay — **where to get the SMTP key** and
**how to authenticate the `From:` sender/domain** — lives in the `transactional-email-knowledge`
skill's `references/email-providers/` (Lettermint, Brevo). Point ZITADEL at a **deliberately
shared** credential, not an `<app>-preview` one: the provider serves every org on the instance
(that skill's *Credential scope*).

Console equivalent (one-off, any provider): **Instance → Settings → Notifications / SMTP Provider**
→ add a generic SMTP provider with the same values, then **Activate** it.

## Confirm it took

`zitadel_get_smtp_config` shows the provider as `[ACTIVE]` — but **active only means
selected, not working**. Run the authoritative check with the tool:

```text
zitadel_test_smtp_config({ receiverAddress: "you@example.com" })
```

It sends a real mail through the active provider and reports the relay's own reason if the send
fails (a bad SMTP key surfaces immediately as `could not add smtp auth` rather than as silently
undelivered identity mails later). On success, confirm the mail arrives; you can also trigger a
password-reset or run a PS invitation through **accept** end-to-end (check the relay's per-message
log if it doesn't arrive).

> [!IMPORTANT]
> **If `zitadel_get_smtp_config` (or the Console's SMTP Provider list) keeps showing an existing
> provider's *old* values after `zitadel_set_smtp_config` — even though `zitadel_test_smtp_config`
> already sends successfully through the new relay — don't chase it as display lag.** Verified on
> ZITADEL Cloud: after enough in-place `PUT` updates to one provider, its read-projection can get
> permanently stuck at an old sequence (confirmed via the event store's own sequence number
> continuing to climb on every write while every read — including the single-record `GetById`, not
> just the list — stays frozen). The **fix is delete + recreate**, not another update: remove the
> stuck provider and let `zitadel_set_smtp_config` create a **fresh** one (no existing match to
> update against). A brand-new provider id gets a correctly-tracking projection immediately, no
> lag. Since the actual mail-sending path reads live event-sourced state (not the stuck
> projection), delivery keeps working the whole time — only the *display* is affected, but don't
> assume that means it's harmless to leave: a stuck projection is a genuine platform bug, not
> eventual consistency, and won't self-resolve.
