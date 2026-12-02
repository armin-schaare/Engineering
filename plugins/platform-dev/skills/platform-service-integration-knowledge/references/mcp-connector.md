# MCP connector — an app's MCP endpoint behind authsome-mcp-proxy

How an app that already integrates the Platform Service (PS) lets an external MCP client (Claude
Code, Claude Desktop, claude.ai) call its MCP endpoint as the signed-in user. Companion to
§ *MCP clients* in the knowledge base ([`../SKILL.md`](../SKILL.md)).

Sources: the design discussion for GraphBan's Claude connector
([graphban#52](https://gitlab.com/itemis/accelerator/task-management/graphban/-/work_items/52)),
whose outcome is written out in this file, and the first implementation, Curaibo's `/api/mcp` (curaibo!409, rollout in
[curaibo#329](https://gitlab.com/itemis/accelerator/insolvency/curaibo/-/work_items/329),
prerequisites for real data in
[curaibo#324](https://gitlab.com/itemis/accelerator/insolvency/curaibo/-/work_items/324)). The
sign-in path and the refusals below were exercised end to end on Curaibo's local stack on
2026-11-12, and on its Cloud Foundry preview stage on 2026-11-17; lines marked *(not exercised)*
were not. Curaibo's `manifest-mcp-preview.yml`, `scripts/cf-deploy-mcp-proxy.sh`,
`scripts/cf-mcp-proxy-store.py` and the CI job `deploy-mcp-proxy-preview` are the reference
deployment on STACKIT Cloud Foundry.

---

## The architecture in one paragraph

[authsome-mcp-proxy](https://github.com/stephaneberle9/authsome-mcp-proxy) (built on FastMCP's
`OAuthProxy` and on [fastmcp-seaworthy](https://github.com/stephaneberle9/fastmcp-seaworthy)) runs
in front of the app's MCP endpoint. Toward the MCP client the proxy **is** the authorization
server: it serves discovery, admits clients, and issues its own tokens. Toward the IdP it is one
ordinary, pre-registered OIDC application. Toward the app it forwards the user's **IdP access
token unchanged** (`forward`, the default outbound mode). The app's MCP endpoint is a pure OAuth
resource server: it validates that token like any other bearer token and resolves the user through
the PS with it (Plane B1). The app writes no OAuth server code.

The proxy's name is `authsome-mcp-proxy`. Do not shorten it to "AuthSome" in docs or issues.

## Decisions that are settled — do not reopen them per app

| Decision | Why |
| --- | --- |
| The app does **not** run its own OAuth authorization server for MCP | It re-implements the client-facing half of `OAuthProxy` (discovery, registration, PKCE, token endpoint, revocation) in code nobody else maintains, and it re-mints identity: the connector token is not the user's IdP token, so locking the user in the IdP does not end access |
| MCP clients do **not** register with ZITADEL directly | Four blockers in ZITADEL itself — see *Why MCP clients cannot register with ZITADEL directly* below |
| **No token exchange (RFC 8693), no dedicated audience** for the MCP path | The MCP path is a second frontend to the same backend: a user clicks in the web UI or chats through an MCP client. The web UI already shares audience and access token with the backend. The IdP token stays between proxy, app and PS; the MCP client only ever holds the proxy's own token. This holds as long as the proxy signs users in through an OIDC application **dedicated to the product** (it lives in the product's IdP project) and the PS lists that client. The rule in § *The auth planes* — exchange at a trust boundary — is not triggered, because no boundary is crossed |
| **One proxy instance per product and per stage**, never a shared one | An instance forwards to exactly one upstream, uses one product's OIDC application, and holds that product's users' IdP tokens. Sharing mixes token stores and the audit identity (`azp`) across products or stages, and one bad configuration takes every connector down. Each instance has its own host name, IdP application, signing key and token store |
| Client restrictions live **in the proxy** | Every forwarded token's `azp` names the proxy's application, so the app cannot tell one MCP client from another |

## Why MCP clients cannot register with ZITADEL directly

The obvious alternative to a proxy is to name ZITADEL as the authorization server in the app's
protected-resource metadata, let the MCP client register itself there, and validate ZITADEL tokens
on the MCP endpoint. ZITADEL supports dynamic client registration (DCR, RFC 7591) natively, but as
shipped it does not work for this:

- **No audience binding.** Clients registered through DCR land in one shared project
  ("ZITADEL DCR"), and ZITADEL accepts but ignores the RFC 8707 `resource` parameter. Their tokens
  therefore do not carry the product's project as audience. The fallback of checking
  `azp`/`client_id` is worthless with open registration, because that is any client anyone
  registered: the app would accept a token minted for any other MCP server on the same instance (a
  confused deputy).
- **Opaque access tokens.** Applications created through DCR issue opaque access tokens, and
  nothing lets an instance default them to JWT
  ([zitadel#12658](https://github.com/zitadel/zitadel/issues/12658)). Local JWKS validation fails.
  A reconciler that flips each new application to JWT loses the race for the first token.
- **An instance-wide switch.** Open registration
  (`dynamicClientRegistration.allowUnauthenticated = true`) is an instance setting. On an instance
  shared by several products it opens an unauthenticated write endpoint for all of them.
- **No client-ID metadata documents (CIMD).** CIMD, which the MCP specification prefers over DCR
  and which would allow trusting client publishers, is not in a ZITADEL release
  ([zitadel#12316](https://github.com/zitadel/zitadel/pull/12316),
  [zitadel#12860](https://github.com/zitadel/zitadel/pull/12860)). CIMD alone would not fix the
  audience binding either.

The proxy sidesteps all four: MCP clients never register with ZITADEL, which only ever sees the
proxy's one static application.

State on 2026-11-12, ZITADEL v4.20.2: the issue and both pull requests are open. The audience and
instance-switch points come from the design discussion and were not re-tested against that
version. Re-check before arguing from this section — when ZITADEL binds audiences for DCR clients
or ships CIMD, the support belongs in the proxy's ZITADEL provider, and the app's endpoint keeps
validating the same tokens either way.

## The IdP application for the proxy (ZITADEL)

One application per proxy instance, so one per stage.

- **In the product's own ZITADEL project**, next to the web app's application — not a dedicated
  project. The token then carries the product's project audience by itself.
- Type Web, response type Code, authentication method Basic; grant types Authorization Code and
  Refresh Token.
- **Auth Token Type: JWT.** ZITADEL's default, "Bearer Token", issues opaque access tokens. The
  proxy accepts those (it can introspect), so sign-in *succeeds* — and then every call to the app
  gets `401`, because the app verifies the token locally as a JWT.
- Redirect URI `{proxy base URL}/auth/callback`. An `http://` URI needs Development Mode, so only
  locally.
- Scopes the proxy requests: `openid profile email offline_access
  urn:zitadel:iam:org:project:id:<PS project id>:aud`. The PS audience is required because the app
  hands the forwarded token on to the PS; `offline_access` gives the proxy refresh tokens.
- Role claims are not needed when the app takes roles from the PS.
- The client secret is shown once; put it in the secret store immediately.

## The Platform Service side

**Add the proxy application's `client_id` to the deployed PS instance's `allowed_client_ids`**,
per stage (see § *Resource-server configuration* in the knowledge base for where that lives). The
forwarded token's `azp` is the proxy's client id, not the web app's, so the existing entry does not
cover it. Without it the PS rejects the token and the app's endpoint answers `403` for every user
*(the refusal itself was not exercised; the working path with the entry was)*.

This is the step most likely to be forgotten: it is in a different repo from both the app and the
proxy, and the symptom ("user not active") points at the user, not at the configuration.

## The proxy's configuration

| Setting | Value |
| --- | --- |
| `UPSTREAM_MCP_URL` | the app's MCP endpoint |
| `MCP_PROXY_BASE_URL` | the proxy's own public URL |
| `INBOUND_AUTH_PROVIDER` | `zitadel` |
| `ZITADEL_DOMAIN` | the ZITADEL instance |
| `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `OIDC_SCOPES` | from the application above |
| `JWT_SIGNING_KEY` | stable, at least 32 characters, from the secret store — otherwise a restart signs every user out |
| `ALLOWED_CLIENT_IDS` | the MCP clients admitted, e.g. `https://claude.ai/` (a prefix entry: every client whose client-ID metadata document is published under it; Claude Code's is `https://claude.ai/oauth/claude-code-client-metadata`) |
| `STORE_BACKEND=postgres`, `STORE_POSTGRES_URL` | the token store; `STORE_POSTGRES_AUTO_CREATE` creates the table, which needs DDL rights (see below) |

- **Own host name** (`mcp.<product domain>`, and `preview-mcp.<product domain>` for preview). The
  proxy's OAuth endpoints (`/.well-known/*`, `/authorize`, `/token`, `/register`, `/auth/callback`)
  sit at the root of its host and collide with the app's routes on a shared host. Not
  `mcp.preview.<product domain>`: behind the Cloudflare proxy the edge certificate covers one level
  below the domain only, and a two-level host fails the TLS handshake.
- **Setting `ALLOWED_CLIENT_IDS` switches dynamic client registration off** (`/register` answers
  `404`), and an unlisted client is refused at `/authorize` with `400`. Unset, every client is
  admitted. The list is per proxy instance, not per tenant.
- **The token store holds every connected user's IdP access and refresh tokens**, encrypted. Give
  it a database of its own, separate from the app's, with backups. Expired rows are not pruned.
  `JWT_SIGNING_KEY` also derives the store's encryption key: replacing it signs every user out.
- **Serve the proxy as the database's operator, not its migrator** — the same split as the app's
  own database. Before every start, create the table as the migrator through fastmcp-seaworthy's
  `build_client_storage(...).open()` with auto-create on (so the table definition is the
  library's, never a copy), grant the operator DML on it, and hand the proxy only the operator's
  URL. A Cloud Foundry Docker app has no files of its own, so the deploy passes that script's source
  in an environment variable, and the start command unsets `VCAP_SERVICES` before `exec`ing the
  proxy, which would otherwise inherit the migrator's URL. Curaibo's `scripts/cf-mcp-proxy-store.py`
  does exactly this.
- **The proxy is in the data path**: tool results pass through it. It must run in the same
  environment as the app and must not log request or response bodies.
- A self-signed IdP certificate (local stacks) needs the CA appended to the proxy's trust bundle
  (`SSL_CERT_FILE`), or discovery against the IdP fails at startup.

## What the app's MCP endpoint has to do

- Validate the bearer token locally: signature against the IdP's JWKS, issuer, expiry, and
  `aud` containing the product's own project. Session middleware must exempt the route — there is
  no browser session.
- Resolve tenant, user and role through the PS **with the user's token**, the way sign-in does.
  No service identity is involved.
- Answer `401` with `WWW-Authenticate: Bearer` only for a bad token, `403` for a refusal, and
  **`503` when the token or the caller cannot be checked** (JWKS or PS unreachable, configuration
  missing). A `401` on an outage makes clients re-authenticate in a loop; a `403` makes an outage
  look like a refusal.
- **Give every refusal after authentication (`403`, `503`) a JSON-RPC error body**
  (`content-type: application/json`, `{"jsonrpc": "2.0", "id": null, "error": {"code": …,
  "message": "<the reason>"}}`). The proxy talks to the app through the MCP Python SDK, which
  passes a non-2xx answer's error on only when its body is a JSON-RPC error; anything else, an
  OAuth-style `{"error": "access_denied", "error_description": …}` included, becomes the generic
  `Server returned an error response`, and the user never learns why
  ([curaibo#351](https://gitlab.com/itemis/accelerator/insolvency/curaibo/-/work_items/351)). The
  `401` keeps its `WWW-Authenticate` header; the OAuth layer reads that, not the body.
- Run the same authorization as the web UI for every tool call: reuse the tools or queries the UI
  uses, so tenant isolation and record visibility are not reimplemented.
- Audit the channel and the token's `azp`, and nothing from tool arguments or results.
- Key any rate limit by **user**, not by token: forwarded tokens rotate on every refresh.
- Tool names and output keys become a public interface. Name them in English and report
  truncation explicitly (a `totalFound` that equals the page size hides missing results).

## Known limits (as of 2026-11-17)

- An access token the proxy issued to a client that is later removed from `ALLOWED_CLIENT_IDS`
  stays valid until it expires
  ([fastmcp-seaworthy#4](https://github.com/stephaneberle9/fastmcp-seaworthy/issues/4)).
- No rate limit per user or per client in the proxy
  ([fastmcp-seaworthy#5](https://github.com/stephaneberle9/fastmcp-seaworthy/issues/5)).

Both are prerequisites for confidential production data, not for a stage with test data.
authsome-mcp-proxy 0.9.0 (on fastmcp-seaworthy 0.3.0) is the first release with the ZITADEL
provider, the client allowlist and the PostgreSQL store; deploy a release, pinned by digest, never
`main`. When a fix spans both libraries, release fastmcp-seaworthy first, then authsome-mcp-proxy.

## Rollout order for a stage

1. Released proxy image (see the release order above).
2. IdP application for the proxy, in the product's project. This lengthens every token of the
   web app too, which usually makes its session cookie chunked: first make sure nothing in the
   app or its tests reads `authjs.session-token` by its exact name (`SKILL.md`, *MCP clients*).
3. Its `client_id` in the PS instance's `allowed_client_ids` for that stage.
4. The proxy as its own app next to the product, with its own route and database. On Cloud
   Foundry: `cf create-app <app> --app-type docker` first (a push with `--docker-image` does not
   convert an existing buildpack app), a `port` health check, and
   `/.well-known/oauth-authorization-server` answering `200` as the readiness check after the push.
5. Switch the app's MCP endpoint on, then connect a client:
   `claude mcp add --transport http <name> https://<proxy host>/mcp`.

## Diagnosing

| Symptom | Cause |
| --- | --- |
| Sign-in works, every tool call gets `401` | The proxy's IdP application issues opaque tokens (Auth Token Type is not JWT), or the token lacks the product's audience because the application is in the wrong project |
| Sign-in works, every tool call gets `403` | The proxy's `client_id` is missing from the PS's `allowed_client_ids`, or the `:aud` scope for the PS project was not requested |
| The client cannot start the flow; `/register` answers `404` | Expected with `ALLOWED_CLIENT_IDS` set. The client must identify itself with a client-ID metadata document, and its publisher must be listed |
| `/authorize` answers `400` | The client is not on the allowlist |
| Claude Code shows only "Server returned an error response" | The app answered non-2xx with a body that is not a JSON-RPC error, so the proxy's MCP SDK replaced the reason with this stand-in (see *What the app's MCP endpoint has to do*). Read the app's router log for the status; a `403` with the firm switch off looks exactly like this |
| The proxy's log shows occasional upstream `404` ("Session not found", a 93-byte JSON-RPC error) while every tool works | Seen on Curaibo, cause open ([curaibo#352](https://gitlab.com/itemis/accelerator/insolvency/curaibo/-/work_items/352)). The client is unaffected; not to be confused with the app's own `404` for a switched-off endpoint, which has no body |
| `claude mcp add` + `/mcp` authenticates without showing the IdP's login page | Expected when the browser still holds an IdP session: only the proxy's consent page appears |
| The server is missing from `/mcp` in Claude Code | `claude mcp add` stores the entry for the folder it ran in (local scope), and a session reads the list at startup. Start a new session in that folder |
| After the proxy's application was added, a web-app check or e2e test fails on a missing `authjs.session-token`, while sign-in itself works | The session crossed about 4 KB and Auth.js chunks it into `authjs.session-token.0`, `.1`, …; the check looks the cookie up by its exact name. Match the base name and its `.N` chunks |
| The app's settings screen for the connector fails right after pulling the branch | Generated client code is stale (for Prisma: run `prisma generate`); a dev server that migrates on start does not regenerate it |
