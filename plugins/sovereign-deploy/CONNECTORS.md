# Connectors

## How tool references work

Most skills in this plugin are **tool-agnostic** — they describe workflows in
terms of categories (source control, email, chat) and work with whatever MCP
server you connect in that category.

Two connectors are different. This plugin bundles a specific server for
**ZITADEL**, one of the OIDC identity providers apps on this stack
authenticate against — the **ZITADEL admin MCP** — rather than a swappable
category placeholder. It is declared in the plugin's [`.mcp.json`](.mcp.json),
so Claude Code **auto-registers and auto-trusts it when the plugin is
installed** (no manual `/mcp add`, no approval prompt).

Auto-registration only wires the *config*, though — the server itself is a local
binary that needs a one-time, per-machine setup before it can connect.

The second is a **transactional email relay** — the hosted mail-sending
service behind identity mails, invitations and an app's own mail. Here the
plugin bundles a **default**, not a fixed choice: **Lettermint**'s hosted MCP
server, the relay this plugin's skills use as their worked example. A team on
another relay (Brevo, …) switches the default off and connects its own relay's
server instead — see
[Transactional email relay](#transactional-email-relay-lettermint-by-default) below.

## Connectors for this plugin

| Category | Server key | Included server | Setup |
| --- | --- | --- | --- |
| Identity-provider (ZITADEL) admin | `zitadel` | `zitadel-mcp` — a local binary built from a fork of the upstream ZITADEL MCP server (`stephaneberle9/zitadel-mcp`) | One-time per machine (below) |
| Transactional email relay | `lettermint` | Lettermint's hosted MCP server, `https://api.lettermint.co/mcp` — the default, replaceable by another relay's server | Sign in once per user (below) |

The ZITADEL server is used by `zitadel-instance-sync` and by the `platform-dev`
plugin: `platform-service-integration-scaffold` (enable self-registration,
provision the service identity) and the other `platform-service-integration-*`
skills. The relay server answers the questions the `transactional-email-knowledge`
skill raises — is the sending domain verified, did a message leave as
**Delivered**, what was its `Message-ID` — without opening the relay's dashboard.

## One-time setup (per machine)

Two prerequisites the plugin can't ship for you: the **binary** and your
**secret**.

### 1. Install the `zitadel-mcp` binary globally

The bundled `.mcp.json` runs `zitadel-mcp`, so the binary must be on your `PATH`.
The fork isn't published to npm — build it and install the packed tarball
globally (a transient clone, deleted afterwards; no permanent checkout needed):

**Windows (PowerShell):**

```powershell
$installDir = "$env:TEMP\zitadel-mcp-install"
Remove-Item -Recurse -Force $installDir -ErrorAction SilentlyContinue
git clone https://github.com/stephaneberle9/zitadel-mcp.git $installDir
Set-Location $installDir
npm install; npm run build; npm pack
$tarball = Get-ChildItem "stephaneberle9-zitadel-mcp-server-*.tgz" | Select-Object -Last 1
npm install -g $tarball.FullName
Set-Location $env:TEMP; Remove-Item -Recurse -Force $installDir
```

**Linux/macOS:**

```bash
installDir="${TMPDIR:-/tmp}/zitadel-mcp-install"
rm -rf "$installDir"
git clone https://github.com/stephaneberle9/zitadel-mcp.git "$installDir"
cd "$installDir"
npm install && npm run build && npm pack
tarball=$(ls -1 stephaneberle9-zitadel-mcp-server-*.tgz | tail -n 1)
npm install -g "$installDir/$tarball"
cd "${TMPDIR:-/tmp}" && rm -rf "$installDir"
```

Verify it resolves: `Get-Command zitadel-mcp` (PowerShell) or
`command -v zitadel-mcp` (POSIX shell).

The fork's package is named `@stephaneberle9/zitadel-mcp-server` on its `main`
branch, not `zitadel-mcp-server`, which is the name upstream publishes to the
npm registry. Under the shared name, a global update replaced the fork with
upstream's build, which then failed to start with a `Configuration error`
because upstream does not read `~/.secrets/zitadel/.env` by default.
If `npm ls -g --depth=0` still lists the unscoped `zitadel-mcp-server`, run
`npm uninstall -g zitadel-mcp-server` before installing: both packages provide
the `zitadel-mcp` binary.

**Alternative, if you keep a permanent clone of the fork** (you develop on it, or
you track its `main`): link the checkout instead of packing a tarball.

```bash
cd /path/to/zitadel-mcp
npm install && npm run build
npm link
```

`npm link` puts a `zitadel-mcp` shim in your global npm prefix that points *back
at the checkout*, so a later `git pull` plus `npm run build` updates the server
with no reinstall — step 1 never has to be repeated. The trade-off is that the
checkout becomes load-bearing: moving or deleting it breaks the connector, and
the server runs whatever was **last built** in it, not the branch that is
checked out — `build/` is not tracked, so switching branches leaves it alone.
Build a branch there (a PR-candidate branch on upstream's base, say) and the
next server start runs that build: on upstream's base it does not read
`~/.secrets/zitadel/.env`, fails with `Configuration error: … issuer: Required`,
and `/mcp` shows only a connection error. Run `npm run build` on `main` before
restarting, or do branch work in a separate worktree. Prefer the tarball above
on machines where you just want the tool.

> [!NOTE]
> Source is the fork `stephaneberle9/zitadel-mcp`, and it stays the source for
> now. Upstream's release 2.0.0 contains the login-policy tools, the OIDC
> parameters, the service-account key fix, `DOTENV_CONFIG_PATH`
> ([#18](https://github.com/takleb3rry/zitadel-mcp/pull/18)) and the Login V2
> translation tools
> ([#19](https://github.com/takleb3rry/zitadel-mcp/pull/19)), and the fork's
> `main` tracks that release. The SMTP tools were **declined for upstream** —
> they need the Admin API and an IAM-level grant, which upstream keeps off its
> least-privilege surface — so they will only ever exist on the fork.
>
> Two things to redo if you ever switch the clone URL to `takleb3rry/zitadel-mcp`:
> the SMTP tools disappear, and the default secrets path does too. Upstream
> deliberately has no `~/.secrets/zitadel/.env` default and only honors
> `DOTENV_CONFIG_PATH`, so the bundled `.mcp.json` would then need an `env`
> block naming that path.

### 2. Create the service user and secrets file

The server authenticates to ZITADEL with an **ORG_OWNER** service user and reads
its credentials from `~/.secrets/zitadel/.env` **by default** — no path config,
which is why the bundled `.mcp.json` carries no `env` block.

1. In the ZITADEL Console, create a durable service user `svc-zitadel-mcp` and
   grant it **Org Owner**:
   1. **Users → Service Users → New** — name `svc-zitadel-mcp`, Access Token Type
      **Bearer** (the MCP signs a JWT assertion from the key below, so the user's
      own token type is irrelevant here).
   2. On it → **Keys → New → type JSON** → download (shown once) — the MCP
      authenticates with this **JSON key**, not a PAT.
   3. **Organization** → the manager avatar row in the page header (next to
      **Actions**) → **`+`** → in the **Add an Administrator** dialog, select the
      `svc-zitadel-mcp` user, then grant it **Org Owner** (login-policy writes
      need Org Owner; Org User Manager is *not* enough).

   > [!NOTE]
   > **Org Owner is enough for everything except the SMTP tools.** `zitadel_get_smtp_config` /
   > `zitadel_set_smtp_config` / `zitadel_activate_smtp_config` / `zitadel_test_smtp_config` configure
   > and verify the **instance-level** notification provider via the Admin API, which ZITADEL gates
   > behind `iam.read` / `iam.write`. If you use those tools, additionally grant `svc-zitadel-mcp` an
   > **IAM-level manager** role (e.g. `IAM_OWNER`): open **Default settings** (the gear, top-right) →
   > its **Managers** row → **`+`** → in the **Add an Administrator** dialog select `svc-zitadel-mcp`,
   > role **IAM_OWNER**. Without it those tools return `403`. Skip this grant if you don't configure
   > SMTP through the MCP. The same applies to the message-text and branding tools
   > (`zitadel_*_message_text`, `zitadel_*_branding`, `zitadel_upload_branding_asset`) with
   > `level: "instance"`; at the default org level, Org Owner is enough.
2. Create `~/.secrets/zitadel/.env` from the template
   [`connectors/zitadel-mcp.env`](connectors/zitadel-mcp.env) and fill in the issuer, org id, and the key's `userId` / `keyId` /
   `privateKey`.

   > [!IMPORTANT]
   > Keep `ZITADEL_ENABLE_LOGIN_POLICY_WRITE=true` in that file, or scaffold
   > Phase 2a cannot run. `zitadel_set_self_registration` is **not registered**
   > unless the flag is set — the tool is opt-in because enabling
   > self-registration opens the org to public signup and, unlike every other
   > write tool, leaves no object behind to notice it by. The read-only
   > `zitadel_get_login_policy` is always available. `ZITADEL_READ_ONLY` is the
   > blunter instrument and would disable provisioning too.
3. **(Only for the SMTP tools) SMTP relay creds.** `zitadel_set_smtp_config` reads the relay
   creds from a **separate** gitignored file so the key never enters the conversation — you pass
   a non-secret `credsProfile`, not the password. Create the file under a **per-provider folder**
   `~/.secrets/<provider>/.env[.<profile>]` (e.g. `~/.secrets/lettermint/.env.<profile>`) from
   the `smtp.env` template of the `transactional-email-knowledge` skill, and fill in
   `SMTP_HOST`/`SMTP_PORT`/`SMTP_USER`/`SMTP_PASSWORD`/`SMTP_FROM`. The server auto-discovers the
   one `~/.secrets/*/` folder holding a matching `.env[.<profile>]`; pass `credsDir` (e.g.
   `"lettermint"`) when two provider folders hold the same profile name. Leave `SMTP_ENV_PATH`
   unset: it is process-wide, wins over `credsDir` and pins every provider to one folder (that
   skill's *How the ZITADEL MCP finds it*). Then call e.g.
   `zitadel_set_smtp_config({ credsProfile: "<profile>" })` and verify with
   `zitadel_test_smtp_config({ receiverAddress: "you@…" })`. Skip if you don't use the SMTP tools.
4. **(Only with several instances) one file per further instance.** A second instance — e.g. a
   separate preview next to live — gets its own `svc-zitadel-mcp` service user on that instance
   (steps 1.1–1.3 there, plus the IAM-level grant), and its own file next to the default one:
   `~/.secrets/zitadel/.env.<name>` with the same variables, `<name>` in lowercase letters, digits
   and hyphens (e.g. `.env.acme-preview`). Every tool then takes `instance: "<name>"`;
   `zitadel_list_instances` shows what the server can reach. Put `ZITADEL_READ_ONLY=true` in the
   file of an instance that should only be read in passing (e.g. live), and remove it for the
   session that is meant to change it. Restart the server after adding or editing a file.
5. **(Only for branding uploads) the assets folder.** `zitadel_upload_branding_asset` reads only
   from the folder `ZITADEL_ASSETS_DIR` names, because an uploaded asset is published at a public
   URL. Set it in `~/.secrets/zitadel/.env` to the folder holding the logo and icon — for a
   desired-state repo, its `zitadel/assets/` — never to a home directory. Unset, uploads are
   refused; the other branding tools work regardless. Like every variable in that file it is read
   at startup, so restart the server after setting or changing it; the folder itself is resolved
   on every upload, so it may be created or filled later without a restart.

> [!WARNING]
> `~/.secrets/zitadel/.env` (private key) and `~/.secrets/<provider>/.env*` (SMTP key) hold live
> secrets — keep them out of every repo. The globally-installed server loads the ZITADEL file at
> startup and the relay file on demand; the bundled `.mcp.json` deliberately carries no secrets or
> machine-specific paths.

## How to connect

In Claude Code the connector is **auto-applied** from the plugin's `.mcp.json` —
there is nothing to install or approve in the UI. Once the two prerequisites
above are in place, the `zitadel` server connects at session start (run `/mcp` to
confirm it's listed; `/reload-plugins` if you enabled the plugin mid-session).

> [!NOTE]
> **Graceful degradation:** skills that don't touch ZITADEL work regardless. Only
> the ZITADEL provisioning steps in the `platform-service-integration-*` skills
> (enabling self-registration, provisioning a service identity) need this
> connector — until it's set up, those steps stop and point you back here.

### Updating the binary (new tools / fixes)

The tarball install in step 1 is a **self-contained copy** in your global npm prefix — it does
not reference the transient clone, so deleting the clone is safe and the server keeps working. The
flip side: it does **not** auto-update. To pick up a newer fork (e.g. the SMTP tools), **re-run
step 1** (fresh clone → `npm pack` → `npm install -g` the new tarball). If you installed via
`npm link` instead, `git pull && npm run build` in the checkout is the whole update. A running MCP server only
re-reads its tools on restart: in the VS Code extension use **Developer: Reload Window** (or
`/reload-plugins`); in the Claude Code CLI, start a new session.

## Transactional email relay (Lettermint by default)

### Lettermint (the bundled default)

Lettermint hosts an MCP server at `https://api.lettermint.co/mcp` (remote, Streamable HTTP; no
local process) — see <https://lettermint.co/docs/mcp>. It reaches what the Lettermint dashboard
shows: teams and members, projects and routes, domains and their DNS status, email activity and
statistics, webhooks and suppressions, and sending.

There is nothing to install: the plugin's `.mcp.json` declares it, so it is registered with the
plugin. It stays **unauthenticated until you sign in once**, and Claude Code shows a startup
notice naming it until then. Run `/mcp`, select `lettermint` and authenticate: a browser opens,
you sign in to Lettermint and approve access.

- **OAuth only.** Project and Team API tokens do not work with the hosted server, and the OAuth
  grant cannot call Lettermint's `/v1` or `/rest/v1` APIs either. So the SMTP credential in
  `~/.secrets/lettermint/` and the MCP sign-in are unrelated; neither replaces the other.
- **It acts as you.** The connection belongs to your user account, not to one team, and your role,
  project access and MFA state are checked on every call. Start read-only — ask it to list teams
  and projects — before anything that changes state.
- **Writes are guarded, not prevented.** Destructive actions need `confirm=true` and every send
  needs an `idempotency_key`, but the server can send real mail. Keep Claude Code's tool approval
  on for its write tools.
- **Message content is filtered by default.** Personal-information filtering is on per team; while
  it is on, message bodies, raw source, member lists and sending are unavailable, among other
  limits. Reading message metadata and reading message content are separate permissions. A team
  admin can also switch MCP off for a team, which cuts every connection immediately.

### Another relay instead (Brevo, …)

The bundled server cannot be repointed: the plugin's `.mcp.json` is not yours to edit, and a
server of your own does not replace it. Override it in two steps:

1. **Switch the default off.** In `/mcp`, select `lettermint` and disable it. Claude Code records
   that per project, in `~/.claude.json`, so do it in each project where you work with another
   relay. The plugin and its ZITADEL server stay enabled.
2. **Connect your relay's server** under a name of its own, at user scope. For **Brevo**, create
   an MCP token (**Account → SMTP & API → API Keys**, with the MCP option checked) and run this
   **in your own terminal rather than through Claude**, so the token stays out of the transcript:

   ```bash
   claude mcp add --transport http --scope user brevo https://mcp.brevo.com/v1/brevo/mcp \
     --header "Authorization: Bearer <brevo-mcp-token>"
   ```

   Brevo's server covers senders and domains, transactional templates, campaigns and contacts. Its
   documentation (<https://developers.brevo.com/docs/mcp-protocol>) does not list the
   transactional email logs, so check delivery status in the dashboard (**Transactional → Email →
   Logs**). For other relays, follow their own MCP setup, if they offer one.

A team that does not use Lettermint and has no relay server to connect only needs step 1: the
skills work without a relay server, which only saves trips to a dashboard.
