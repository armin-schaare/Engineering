# Connectors

## How the skills reach the forge and Gmail

This plugin bundles no MCP server of its own — there is no `.mcp.json` in
it. Its skills reach GitLab and GitHub by two routes, the official
GitLab and GitHub connectors and the forges' own CLIs, `glab` and `gh`, and
they reach Gmail through Claude's Gmail connector.

Which forge route a skill takes depends on how it runs. A skill that uses a
connector takes it first when a person is in the session and the connector is
connected; description edits and whatever the connector lacks go through the
CLI. A skill that runs headless, or whose scripts reach the forge themselves,
uses the CLI only. The forge is detected from the repository's remote URL.
Gmail has no CLI route. The table below names the skills that use each
connector.

## Connectors used alongside this plugin

| Category | Server key | Provided by | Used by |
| --- | --- | --- | --- |
| Source control (GitLab) | `gitlab` | Anthropic Directory plugin **GitLab** | `maintainer-triage`, `maintainer-sync`, `maintainer-closeout`, connector first; never `maintainer-dispatch` |
| Source control (GitHub) | `github` | Anthropic Directory plugin **GitHub** — GitHub's official remote MCP server | `maintainer-triage`, `maintainer-sync`, `maintainer-closeout`, connector first; never `maintainer-dispatch` |
| Email | `Gmail` | Claude's Gmail connector (tools `mcp__claude_ai_Gmail__*`) | `renovate-merge` — on GitLab, searches notification mails to find the projects, and on both forges labels resolved threads (optional on GitHub) |

## How to connect

### GitLab and GitHub

How to install and connect the GitLab and GitHub connectors — including the
easily missed step of installing the GitHub connector's app in each GitHub
organization — is described in the `CONNECTORS.md` that comes with the
`gitlab-knowledge` and `github-knowledge` skills (`git-essentials` plugin).
Those skills also cover installing and logging in `glab` and `gh`.

### Gmail

1. In Claude Desktop, open **Settings → Connectors**, find **Gmail** and
   choose **Connect**.
2. On Google's consent screen, approve **all** requested permissions.
   `renovate-merge` writes labels, which needs the write scope; Google may
   fold it into a broader line ("manage" or "compose" mail) rather than show
   a separate label permission.

The connection is tied to your Claude account, so Claude Code sees the same
connector without further setup.

> [!WARNING]
> The connector's per-tool toggles under **Settings → Connectors → Gmail** do
> **not** widen what Google granted. If labeling fails with *insufficient
> authentication scopes*, the token is read-only: disconnect the connector,
> connect it again and approve every permission. Renaming or deleting a label
> can stay refused even then; `renovate-merge` only creates and attaches
> labels.

> [!NOTE]
> **Graceful degradation:** every skill that uses the GitLab or GitHub
> connector also works without it, through `glab` and `gh`. `renovate-merge`
> needs Gmail only to discover GitLab projects and to label threads, and not
> at all on GitHub; without write scope it hands you a ready-to-paste Gmail
> search instead.
