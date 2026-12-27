---
name: zitadel-instance-sync
description: >-
  Set up a new ZITADEL instance, or bring existing ones back in step, from one desired-state
  file — SMTP provider, self-registration, Login V2 texts, identity mail texts, branding with
  logo and icon, and the Platform Service project with its roles — through the ZITADEL MCP,
  at instance and org level. Reads every instance first and shows a diff, applies preview
  before live, writes only what differs, never deletes, and verifies with a real test mail.
  Use when creating a ZITADEL instance, adding a preview instance next to live, after editing
  the desired-state file, when two instances have drifted apart, or when asked to sync, mirror
  or align ZITADEL instances.
metadata:
  requires: >-
    transactional-email-knowledge
    zitadel-knowledge
---

# ZITADEL Instance Sync

Keeps a family of ZITADEL instances — typically preview and live — configured identically from
one desired-state file kept in the repo that operates them. Two instances set up by hand drift
apart within weeks; this skill makes the file the source of truth and the instances its
projection.

**Load the `zitadel-knowledge` skill first.** It holds the facts this procedure relies on:
instance vs. org level, the MCP's identity and grants, several instances, and the traps behind
each section. This file holds only the procedure.

What the sync covers is **instance-wide**: what every app on the instance shares. An app's own
OIDC client and service identities are app onboarding, done per app when it is integrated,
and are not in the file.

---

## Setup

- The `zitadel` MCP connected, with one secrets file per instance
  (`~/.secrets/zitadel/.env.<name>`) — see this plugin's `CONNECTORS.md`.
- `ZITADEL_ENABLE_LOGIN_POLICY_WRITE=true` in each file whose instance gets
  `loginPolicy.allowRegister`; otherwise `zitadel_set_self_registration` is not registered.
- On the instance to be **changed**, no `ZITADEL_READ_ONLY=true`. Keep it in live's file between
  runs and remove it for the run that changes live (restart the server after editing a file).
- The SMTP credentials file named by `smtp.credsDir` / `smtp.credsProfile`, pre-flighted with
  `check-smtp-creds.py`, and `SMTP_ENV_PATH` unset — while it is set, the MCP ignores `credsDir`
  (both in the `transactional-email-knowledge` skill).
- `ZITADEL_ASSETS_DIR` in `~/.secrets/zitadel/.env` pointing at the desired-state file's assets
  folder (`zitadel/assets/` in the operating repo); the upload tool reads nothing else, and
  without it every upload is refused. The server reads the variable at startup, so restart it
  after setting or changing the value; the folder itself is resolved on every upload, so creating
  it or adding assets later needs no restart.

---

## The desired-state file

Start from [`templates/instances.json`](templates/instances.json) and keep it in the operating
repo (the deployment repository of the instances, e.g. as `zitadel/instances.json`, with
the logo and icon under `zitadel/assets/`). It holds no secret, so it is reviewed and versioned
like any other config.

| Key | Holds |
| --- | --- |
| `accountBrand` | What users call their account ("Acme" → "Acme-Konto" / "Acme account"); replaces `${ACCOUNT_BRAND}` in the text templates |
| `supportContact` | The address users write to about their account (e.g. `accounts@example.com`); replaces `${SUPPORT_CONTACT}` in the login texts' error messages |
| `languages` | The locales written for login and mail texts |
| `levels` | Where texts and branding go — keep both `instance` and `organization` (see `zitadel-knowledge`, *Instance level vs. org level*) |
| `instances[]` | Each instance by its **MCP instance name**, its `stage`, and `overrides` deep-merged over the shared keys for that instance only (e.g. another `smtp.credsProfile`) |
| `smtp` | The provider's `description` (the MCP's idempotency key), `credsDir`, `credsProfile` |
| `loginPolicy` | `allowRegister` for the default org |
| `loginTexts` / `messageTexts` | The template to apply (`zitadel-knowledge:templates/…`) plus `extra` entries merged over it |
| `branding` | `themeMode`, the eight colors, and the asset files per slot and mode |
| `projects[]` | Projects every app on the instance relies on — the Platform Service's, with its roles |

`stage: "live"` marks an instance whose changes need an explicit confirmation of their own.
Instance order in the file is application order: put preview first.

---

## Instructions

### Step 1 — Preflight

1. Call `zitadel_list_instances`. Every `instances[].name` in the file must be listed; a missing
   one means its secrets file is missing — stop and send the user to `CONNECTORS.md`.
2. Read the desired-state file, apply each instance's `overrides`, render the text templates with
   `accountBrand` and `supportContact`, and resolve asset paths relative to the file. Check that every asset exists, is
   a PNG for logo and icon, lies inside `ZITADEL_ASSETS_DIR`, and is at most 512 KiB — `zitadel-knowledge`'s
   `references/branding.md` has the sizes.
3. A **new instance** needs its manual bootstrap before any of this works: created in the Customer
   Portal, `svc-zitadel-mcp` with Org Owner **and** IAM_OWNER, its secrets file
   (`zitadel-knowledge`, *The ZITADEL MCP*). The MCP cannot create the identity it signs in with.
4. The two instance security defaults — organization domain verification on, public organization
   registration off — are **outside the sync**: the MCP reads neither, so the diff of step 2
   cannot show them, and an instance that is otherwise in step may still have both unsafe. Ask
   the user whether each instance in the file has been checked; hand over the Console check of
   `zitadel-knowledge`'s `references/instance-hardening.md` for a new instance and for any that
   has not.

### Step 2 — Read every instance and build the diff

For each instance, read the current state with the read-only tools — **always passing
`instance`**, never relying on the default:

| Section | Read with | Compare |
| --- | --- | --- |
| SMTP | `zitadel_get_smtp_config` | An **active** provider with the file's `description`, host and sender |
| Self-registration | `zitadel_get_login_policy` | `allowRegister`, and whether the org has its own policy |
| Login texts | `zitadel_get_hosted_login_translation` with `onlyOverrides: true`, per locale and level | Every key of the rendered template present with the same value |
| Mail texts | `zitadel_get_message_text`, per type, language and level | Every field of every template entry; `(inherits)` where the template sets a value is a difference |
| Branding | `zitadel_get_branding`, per level | Colors, `themeMode`; each asset by **content**: download the published URL and compare its SHA-256 with the local file's |
| Projects | `zitadel_list_projects`, then `zitadel_list_project_roles` | Each project by name, each role by key |

Present one table per instance — section, item, current, desired, planned action — and nothing
else for sections already in step. Report what the instance has **beyond** the file (another
active SMTP provider, extra roles, override keys the template lacks) as drift, without touching
it: the sync is additive and never deletes. Removing something is a separate, explicit request.

### Step 3 — Confirm

Ask once for the whole plan of the preview instances, and **separately for each live
instance**, naming it and its host. A live instance whose file still sets `ZITADEL_READ_ONLY`
is reported as blocked, not worked around.

### Step 4 — Apply, preview first

Per instance, in file order, write only the differences, naming `instance` on every call:

1. **SMTP** — `zitadel_set_smtp_config` with `description`, `credsDir`, `credsProfile` (never a
   password argument), then `zitadel_test_smtp_config` to the user's own address. A failed test
   stops this instance: identity mails would not arrive.
2. **Self-registration** — `zitadel_set_self_registration({ enabled: true })`. It opens the org to
   public sign-up; the confirmation in step 3 covers it only if the plan named it.
3. **Login texts** — `zitadel_set_hosted_login_translation` per locale and level, with only the
   differing keys.
4. **Mail texts** — `zitadel_set_message_text` per type, language and level, with only the
   differing fields.
5. **Branding** — `zitadel_set_branding` for differing colors or `themeMode`;
   `zitadel_upload_branding_asset` for each asset whose hash differs; then
   `zitadel_activate_branding` **once per level**, only when `zitadel_get_branding` reports the
   draft differs from the active policy.
6. **Projects** — `zitadel_create_project` for a missing project, `zitadel_create_project_role`
   for each missing role. A new project's id goes into the consumers' configuration (for the
   Platform Service: `PLATFORM__OAUTH2__ALLOWED_AUDIENCES` and each app's
   `OIDC_PLATFORM_AUDIENCE`); report it.

The MCP allows 10 writes per minute. A full first run on an empty instance needs several
batches; when a call reports `Rate limit exceeded`, wait a minute and rerun only the refused
calls. Every result starts with `[ZITADEL instance "<name>" — <host>]`: check it on each write.

Finish preview completely, including step 5, before touching live.

### Step 5 — Verify

1. Rerun step 2 for each changed instance. The diff must be empty; anything left is reported with
   the tool's answer.
2. The SMTP test mail of step 4.1 arrived.
3. Hand the user the end-to-end checks no read-back replaces: register with a fresh address on
   the instance's login, and confirm the verification mail arrives with the operator's texts, its
   button and logo on the instance's own domain, and the login shows the logo on the login-name
   page as well as after it.
4. Hand over the security-defaults check of step 1.4 for every instance not yet confirmed, and
   report it as open, not as passed, until the user confirms it.

---

## Output

- Per instance: the diff before, what was written, and the diff after (empty), each table headed
  by the instance name and host.
- Drift found and deliberately left alone.
- Ids that consumers need (new project ids) and checks left to the user, the security defaults
  of step 1.4 among them.

## Loop Exit Conditions

The sync is done when every instance in the file shows an empty diff, the SMTP test mail arrived
on each, and the user has the end-to-end checks. Stop early, and say which step stopped, when an
instance is unreachable or read-only, a test mail fails, or an asset fails validation.
