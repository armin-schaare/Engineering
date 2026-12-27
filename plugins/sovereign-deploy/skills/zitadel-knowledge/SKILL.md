---
name: zitadel-knowledge
description: >-
  Shared knowledge base for operating a ZITADEL instance, independent of any one app: where
  things live (Customer Portal vs. instance Console, custom domains vs. organization domains),
  instance vs. org level and why most settings must be set on both, the ZITADEL MCP (its
  standing service user, IAM grant, several instances via the instance argument), and the
  instance-wide configuration — self-registration, Login V2 texts, the SMTP provider, identity
  mail texts, branding — with the traps behind each (draft vs. active branding, 400 on an
  update that changes nothing, relay "Delivered" that never arrived, sender and link on
  different domains, security defaults an existing instance keeps unsafe). Ships the
  operator-neutral text templates. Not invoked directly.
user-invocable: false
metadata:
  requires: >-
    transactional-email-knowledge
---

# ZITADEL Instance Knowledge Base

**ZITADEL** is the identity provider the apps on this stack sign users in with, used as
ZITADEL Cloud, the vendor's hosted offering. This file covers **operating an instance** — what every app on it shares:
the login, the identity mails, the branding, the SMTP provider, and the admin MCP that
configures them. It is app-agnostic.

How an app or the Platform Service *integrates* with ZITADEL — the project id and `aud`
chain, token types and claims, the `platform-service` project, service identities, token
providers — is not here: it belongs to the skills that integrate an app, which build on this
one.

---

## Where things live

Three surfaces, easy to confuse:

| Surface | URL | What it manages |
| --- | --- | --- |
| **Customer Portal** | `https://zitadel.com/admin/…` | The ZITADEL Cloud *team*: plan and billing, instances (create, delete), **custom domains** of an instance, administrators |
| **Instance Console** | `https://<instance-domain>/ui/console` | Everything inside one instance: orgs, projects, users, settings — opened from the portal with **Manage instance** |
| **Instance APIs** | `https://<instance-domain>/{admin,management,v2,assets}/…` | The same as the Console, scripted — what the MCP drives |

ZITADEL Cloud sign-in lands on the **Customer Portal**, not on an instance. In the Console, the
top-nav reads Home, Organization, Projects, Users, Role Assignments, Actions, Settings; an
instance *can* hold several orgs (switch with the `⇅` dropdown next to the logo), and with only
one you are already scoped to it. **`ORG_ID`** is on the **Organization** tab.

**Custom domains and organization domains are different features with similar names.**

- An instance's **custom domain** (Customer Portal → instance → *Custom Domains*) is a host the
  instance answers on. The **primary** custom domain is the instance's **issuer**, so making one
  primary changes the issuer every app validates against, and invalidates every passkey
  registered under the old domain. It needs a CNAME at the DNS provider (never delete it —
  ZITADEL re-verifies ownership against it) and, on ZITADEL Cloud, a paid plan.
- An **organization domain** (Console → Organization → Settings → *Organization Domains*) only
  controls the login-name suffix, `preferred_username` in tokens and domain discovery. It does
  not change the host, the issuer or any link. **Never** set an auth host such as
  `auth.example.com` as the organization domain: every user's login name becomes
  `…@auth.example.com`, and ZITADEL rewrites conflicting login names and notifies the users.

---

## Instance level vs. org level

Most settings exist at two levels: the **instance default** (Admin API `/admin/v1/…`, needs an
IAM-level grant) and an **org's own** override (Management API `/management/v1/…`, Org Owner,
scoped by the `x-zitadel-orgid` header). An org with no override of its own *inherits* the
instance default; reading it then returns the inherited value flagged `isDefault: true`.

**Set login texts and branding at both levels.** The pages the hosted login renders before it
knows the user — the login-name page, the register form — have no org yet and use the
**instance** level; from the password step on, the user's **org** level applies. Overrides at
org level only look half-applied. Seen on a production instance with the Login V2 texts
(2026-10-13) and again with the logo (2026-10-15).

**Writes that start from inherited state create the org's override.** Every setter that writes
an org level still inheriting must `POST` a new override seeded from the inherited values, not
`PUT` — and must never write inherited values back as an override, or the defaults freeze
against later upstream fixes. The MCP tools handle both; a hand-rolled script has to.

---

## Traps that cut across the API

- **Some updates that change nothing are errors, others are not.** The label policy answers one
  with `400` — `Default Private Label Policy has not been changed (INSTANCE-28fHe)` (measured
  2026-10-15); `zitadel_set_branding` therefore compares before it writes. Message texts and
  Login V2 texts accept an unchanged write (measured 2026-10-16). A sync compares first anyway,
  so its report says what actually changed.
- **Branding has a draft.** Colors and uploaded assets land in a *preview* policy and change
  nothing until it is activated. Activation is idempotent.
- **"Delivered" only means the recipient's server accepted the mail.** A gateway such as
  NoSpamProxy or Microsoft Defender quarantines it afterwards, invisible to the relay. Identity
  mails are the usual victim: see [`references/message-texts.md`](references/message-texts.md).
  The provider-neutral rules, and how the recipient's IT finds one mail by its `Message-ID`,
  are in the `transactional-email-knowledge` skill (*Deliverability*).
- **Identity mails link to the instance's domain.** The verification button and the logo point
  to the host the instance answers on, while the `From:` is the SMTP sender's domain. A sender on
  `example.com` with a button to `*.zitadel.cloud` is the phishing shape mail filters act on;
  aligning them takes a custom domain on the sender's registrable domain (see *Where things
  live*). Asset URLs are built from the request's origin, so check a triggered mail after a
  domain switch.
- **An existing instance keeps unsafe security defaults.** ZITADEL made organization domain
  verification default to on and public organization registration default to off for *new*
  instances only; an older instance stays open to both until an administrator changes them in
  the Console. The MCP can neither read nor write them. See
  [`references/instance-hardening.md`](references/instance-hardening.md).
- **The MCP allows 10 writes per minute** (60 reads). A refused call reports `Rate limit
  exceeded` and writes nothing; rerun only the refused calls after a minute.

---

## The ZITADEL MCP

The `zitadel` MCP is a **plugin connector**, bundled in this plugin's `.mcp.json` and
auto-registered when the plugin is installed. Its one-time, per-machine setup — the global
`zitadel-mcp` binary built from a fork of the upstream ZITADEL MCP server, the service user, the secrets files — lives in this
plugin's `CONNECTORS.md`. Do not hand-wire a per-project `.mcp.json` as a workaround; that
reintroduces the machine-specific paths the bundled connector exists to avoid.

**Preflight — before any configuration.** Confirm the `zitadel_*` tools are connected by calling
`zitadel_list_instances` (read-only). If they are unavailable, stop and send the user to
`CONNECTORS.md`, then resume.

**Identity — a dedicated, durable service user per instance.** The MCP signs in on every session,
so it cannot ride a throwaway provisioner (deleted after provisioning) or an app's runtime
service identity (only `platform/service-account`). Create a standing `svc-zitadel-mcp` once per
instance, in the Console:

1. **Users → Service Users → New** — `svc-zitadel-mcp`, Access Token Type **Bearer** (the MCP
   signs a JWT *assertion* from the key below; the user's own token type is irrelevant here).
2. On it → **Keys → New → type JSON** → download (shown once) — the MCP authenticates with this
   **JSON key**, not a PAT.
3. **Organization** → the manager avatar row (page header, next to **Actions**) → **`+`** → in
   the **Add an Administrator** dialog, select `svc-zitadel-mcp`, then grant it **Org Owner**
   (login-policy writes need Org Owner; Org User Manager is *not* enough).
4. For anything at instance level — SMTP, and texts or branding with `level: "instance"` — also
   grant **IAM_OWNER**: **Default settings** (the gear, top-right) → **Managers** → **`+`**.
   Without it those calls return `403`.
5. Map the key's `userId` / `keyId` / `key` onto `ZITADEL_SERVICE_ACCOUNT_USER_ID` / `_KEY_ID` /
   `_PRIVATE_KEY` in the instance's secrets file (see below). Rotate or revoke the key if the
   host is compromised.

The MCP cannot create the identity it signs in with, so on a **new instance** steps 1–5 are the
manual bootstrap; everything after them can go through the MCP.

**Several instances.** The default instance is described by `~/.secrets/zitadel/.env`. Every
other instance is a sibling file `~/.secrets/zitadel/.env.<name>` (lowercase letters, digits and
hyphens) with the same variables, and every tool takes `instance: "<name>"` to run there;
without it, the call goes to the default instance. `zitadel_list_instances` shows what the
server can reach. Every result starts with `[ZITADEL instance "<name>" — <host>]`, so a
transcript always shows where a write landed — name the instance on **every** write of a
multi-instance run rather than relying on the default. `ZITADEL_READ_ONLY=true` in an instance's
file keeps that instance read-only (e.g. live while preview is being changed); the server reads
instance files on first use, so restart it after editing one.

**Creating users: `setupMode` decides whether a mail goes out.** `zitadel_create_user` and
`zitadel_provision_user` take the Console's *Create a new user* options:

| `setupMode` | ZITADEL does | Mail |
| --- | --- | --- |
| `invite` (default) | creates the user, then a `CreateInviteCode` with `sendCode` | the *Invitation to your … account* mail (set up authentication, verify the address) |
| `later` | creates the user with an unverified address | none |
| `password` | creates the user with an initial password (`passwordChangeRequired`, default true) | none |

`emailVerified: true` is the Console's *Email Verified* checkbox. The result says only what
ZITADEL was asked to do; whether the relay delivered the mail is not visible to the MCP. Before
the fork's `zitadel-mcp@4d925de` both tools behaved like `later` while reporting "An invitation
email has been sent", so a user created with an older build never got a mail. To test the
self-registration mail (*Your verification code: …*) instead, register through the login UI —
no tool sends that one.

---

## References

| File | Covers |
| --- | --- |
| [`references/self-registration.md`](references/self-registration.md) | The org login policy's `allowRegister`, which invitation flows need — MCP, Management API and Console |
| [`references/instance-hardening.md`](references/instance-hardening.md) | The two instance security defaults an existing instance keeps unsafe — organization domain verification, public organization registration — with Console deep links and the checks for earlier abuse; the MCP reaches neither |
| [`references/login-texts.md`](references/login-texts.md) | Login V2 hosted-login texts: misleading error messages, the operator's account name, the Settings v2 translation API |
| [`references/smtp.md`](references/smtp.md) | The instance SMTP provider: MCP tools, credentials by profile, the real test mail, the stuck-projection bug |
| [`references/message-texts.md`](references/message-texts.md) | The identity mail texts: why the defaults get quarantined, what to write instead |
| [`references/branding.md`](references/branding.md) | Label policy: colors, logo, icon, font; draft and activation; Console traps; image sizes |

## Templates

| File | Holds |
| --- | --- |
| [`templates/login-texts.json`](templates/login-texts.json) | Operator-neutral Login V2 overrides, `de` and `en`, with an `${ACCOUNT_BRAND}` placeholder — one `zitadel_set_hosted_login_translation` call per locale and level |
| [`templates/message-texts.json`](templates/message-texts.json) | Operator-neutral texts for all eight e-mail types, `de` and `en`, with `${ACCOUNT_BRAND}` — each entry is the argument object of one `zitadel_set_message_text` call |
