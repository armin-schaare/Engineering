# Snippet: README.md, MCP server body

Everything between the title and the shared tail
([`contributing-and-license.md`](contributing-and-license.md)). Replace
`[PLACEHOLDER]` values and select the `[VARIANT]` blocks by the project's
transport type and credential model.

---

## Title + description

```markdown
# [Server Display Name] <!-- omit in toc -->

A [Model Context Protocol](https://modelcontextprotocol.com) (MCP) server that
provides access to [WHAT IT CONNECTS TO] for [WHAT IT ENABLES THE CLIENT TO DO].
This server enables MCP clients to [VERB LIST OF CAPABILITIES — e.g.
list, submit, draft, promote, and delete X].
```

---

## Inline TOC

The TOC must reflect the actual section structure. Adjust entries to match the
headings present (e.g. omit Configuration, CLI Reference, or Prompts if those
sections are absent; omit Option 2 if stdio-only).

```markdown
- [Usage](#usage)
  - [Prerequisites](#prerequisites)
  - [Quick Start](#quick-start)
  - [Configuration](#configuration)
  - [CLI Reference](#cli-reference)
  - [MCP Tools and Prompts](#mcp-tools-and-prompts)
    - [Tools](#tools)
    - [Prompts](#prompts)
  - [Connect MCP client](#connect-mcp-client)
    - [Claude Desktop](#claude-desktop)
      - [Option 1: Using stdio transport](#option-1-using-stdio-transport)
      - [Option 2: Using HTTP transport](#option-2-using-http-transport)
    - [Claude Code](#claude-code)
  - [Example prompts](#example-prompts)
  - [Troubleshooting](#troubleshooting)
- [Contributing](#contributing)
- [License](#license)
```

---

## Usage

```markdown
## Usage
```

---

## Prerequisites

```markdown
### Prerequisites

- [Python [PYTHON_MIN_VERSION]](https://www.python.org/downloads) or later
- [uv](https://docs.astral.sh/uv/) — Python package and project manager
- [OPTIONAL: account/portal requirement, e.g. "A valid account on the [Portal name](https://example.com)"]
```

For development setup, see [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Quick Start

### [VARIANT A] With local editable dependencies

Use this when `[tool.uv.sources]` in `pyproject.toml` lists one or more
`path = "../..."` editable entries.

````markdown
### Quick Start

This server depends on [DEP-DISPLAY-NAME](https://github.com/[org]/[dep-repo])
as a local editable package. Clone both repositories side by side:

```bash
git clone https://github.com/[org]/[dep-repo].git
git clone https://github.com/[org]/[server-repo].git
cd [server-repo]
uv sync
```

Copy the environment template and fill in your credentials:

```bash
cp .env.example .env   # Linux/macOS
copy .env.example .env  # Windows
```

Run the server:

```bash
uv run --env-file .env [server-command]
```

[OPTIONAL ONE-LINER: explain any auto-login or lazy-auth behavior, e.g.
"Login is performed automatically on the first tool call — no manual
authentication step is required."]
````

### [VARIANT B] No local editable dependencies, with credentials

````markdown
### Quick Start

```bash
git clone https://github.com/[org]/[server-repo].git
cd [server-repo]
uv sync
```

Copy the environment template and fill in your credentials:

```bash
cp .env.example .env   # Linux/macOS
copy .env.example .env  # Windows
```

Run the server:

```bash
uv run --env-file .env [server-command]
```
````

### [VARIANT C] No local editable dependencies, no credentials

````markdown
### Quick Start

```bash
git clone https://github.com/[org]/[server-repo].git
cd [server-repo]
uv sync
uv run [server-command]
```
````

---

## Configuration

**Omit this section entirely if the server has no credentials or configurable
env vars.**

```markdown
### Configuration

Credentials are provided via environment variables (copy `.env.example` to `.env`
and fill in):

| Variable | Description |
| -------- | ----------- |
| `[VAR_NAME]` | [Description of what this variable controls and whether it is required or optional] |
| `[VAR_NAME]` | [Description] |
```

---

## CLI Reference

**Omit this section entirely if the server exposes no meaningful CLI flags
beyond the defaults (e.g. if it only has `--port`, `--debug`, `--silent` and
the tools section already covers them).**

```markdown
### CLI Reference

| Flag | Description |
| ---- | ----------- |
| `-p`, `--port` | Port to run the MCP server on with HTTP transport (omit to use stdio transport instead) |
| `--silent` | Show only error messages |
| `--debug` | Enable detailed debug logging (also settable via `[DEBUG_ENV_VAR]=1`) |
```

---

## MCP Tools and Prompts

```markdown
### MCP Tools and Prompts

#### Tools

| Tool | Description |
| ---- | ----------- |
| `[tool_name]` | [What this tool does — one sentence] |
| `[tool_name]` | [What this tool does — one sentence] |

**Typical workflow:** [OPTIONAL — only if multi-step: describe the recommended
sequence, e.g. "call `list_X` first to check existing state, then `create_X`
to file directly or `draft_X` → `promote_X` to file via the draft-and-review
path."]
```

### [OPTIONAL] Prompts subsection

Include only if the server defines MCP prompts.

```markdown
#### Prompts

| Prompt | Parameters | Description |
| ------ | ---------- | ----------- |
| `[prompt_name]` | `[param]` | [What this prompt guides the user through] |
```

---

## Connect MCP client

```markdown
### Connect MCP client

#### Claude Desktop
```

### Option 1: stdio transport — keyring-capable

Use when `keyring` or a `[keyring]` extra appears in `pyproject.toml`
`dependencies`.

````markdown
##### Option 1: Using stdio transport

- Store your [SERVICE] credentials in the OS keyring (one-time setup, preferred
  — credentials are never stored in plain text):

  ```bash
  # Run from inside your clone of this repository
  uv run keyring set [service-name] username
  # When prompted, enter your [SERVICE] username

  uv run keyring set [service-name] password
  # When prompted, enter your [SERVICE] password
  ```

  > [!NOTE]
  > `keyring` is bundled with the server's dependencies, so `uv run` makes it
  > available without a separate installation.

- Open *Claude Desktop* configuration file (accessible from *Claude Desktop* >
  `Settings...` > `Developer` > `Edit Config`)
- Add the following entry under `mcpServers`:

  ```jsonc
  {
    "mcpServers": {
      "[server-key]": {
        "command": "uv",
        "args": [
          "run",
          "--with-editable",
          "/path/to/[server-repo]",
          "[server-command]"
        ]
      }
    }
  }
  ```

  Alternatively, skip the keyring setup and pass credentials via environment
  variables (less secure — credentials stored in plain text in the config file):

  ```jsonc
  {
    "mcpServers": {
      "[server-key]": {
        "command": "uv",
        "args": [
          "run",
          "--with-editable",
          "/path/to/[server-repo]",
          "[server-command]"
        ],
        "env": {
          "[VAR_NAME]": "your-value-here",
          "[VAR_NAME]": "your-value-here"
        }
      }
    }
  }
  ```

- Close *Claude Desktop* and restart it to apply the changes. The server is
  ready when `[server-key]` appears in the list of connected MCP servers.
````

### Option 1: stdio transport — env-var credentials only (no keyring)

Use when the server reads credentials from env vars but does not use keyring.

````markdown
##### Option 1: Using stdio transport

- Open *Claude Desktop* configuration file (accessible from *Claude Desktop* >
  `Settings...` > `Developer` > `Edit Config`)
- Add the following entry under `mcpServers`:

  ```jsonc
  {
    "mcpServers": {
      "[server-key]": {
        "command": "uv",
        "args": [
          "run",
          "--with-editable",
          "/path/to/[server-repo]",
          "[server-command]"
        ],
        "env": {
          "[VAR_NAME]": "your-value-here",
          "[VAR_NAME]": "your-value-here"
        }
      }
    }
  }
  ```

- Close *Claude Desktop* and restart it to apply the changes. The server is
  ready when `[server-key]` appears in the list of connected MCP servers.
````

### Option 1: stdio transport — no credentials

Use when the server needs no authentication.

````markdown
##### Option 1: Using stdio transport

- Open *Claude Desktop* configuration file (accessible from *Claude Desktop* >
  `Settings...` > `Developer` > `Edit Config`)
- Add the following entry under `mcpServers`:

  ```jsonc
  {
    "mcpServers": {
      "[server-key]": {
        "command": "uv",
        "args": [
          "run",
          "--with-editable",
          "/path/to/[server-repo]",
          "[server-command]"
        ]
      }
    }
  }
  ```

- Close *Claude Desktop* and restart it to apply the changes. The server is
  ready when `[server-key]` appears in the list of connected MCP servers.
````

### Option 2: HTTP transport — [VARIANT: include only if stdio+HTTP]

````markdown
##### Option 2: Using HTTP transport

From a terminal, start the MCP server with HTTP transport:

```bash
uv run --env-file .env [server-command] --port 8000 --debug
```

As of writing, *Claude Desktop* only supports local MCP servers using stdio
transport out of the box. You therefore need to use a local proxy server that
supports stdio transport and forwards all traffic to the actual local MCP
server using HTTP transport. This can be easily achieved by using
[mcp-remote](https://www.npmjs.com/package/mcp-remote) (requires
[Node.js](https://nodejs.org) 18+ with `npx`).

- Open *Claude Desktop* configuration JSON file (accessible from *Claude
  Desktop* > `Settings...` > `Developer` > `Edit config`)
- Add the following entry under `mcpServers`:

  ```jsonc
  {
    "mcpServers": {
      "[server-key]": {
        "command": "npx",
        "args": [
          "-y",
          "mcp-remote@latest",
          "http://localhost:8000/mcp"
        ]
      }
    }
  }
  ```

- Close *Claude Desktop* and restart it to apply the changes.
````

### Claude Code

#### [VARIANT A] With local editable deps

````markdown
#### Claude Code

Add the server to your Claude Code configuration:

```bash
claude mcp add [server-key] -- uv run --with-editable /path/to/[server-repo] [server-command]
```

Or add it manually to `.mcp.json` at the root of your project (project scope;
Claude Code does not read MCP servers from `settings.json`):

```jsonc
{
  "mcpServers": {
    "[server-key]": {
      "command": "uv",
      "args": [
        "run",
        "--with-editable", "/path/to/[server-repo]",
        "[server-command]"
      ],
      "env": {
        "[VAR_NAME]": "your-value-here",
        "[VAR_NAME]": "your-value-here"
      }
    }
  }
}
```
````

#### [VARIANT B] No local editable deps

````markdown
#### Claude Code

Add the server to your Claude Code configuration:

```bash
claude mcp add [server-key] -- uv run --project /path/to/[server-repo] [server-command]
```

Or add it manually to `.mcp.json` at the root of your project (project scope;
Claude Code does not read MCP servers from `settings.json`):

```jsonc
{
  "mcpServers": {
    "[server-key]": {
      "command": "uv",
      "args": [
        "run",
        "--project", "/path/to/[server-repo]",
        "[server-command]"
      ],
      "env": {
        "[VAR_NAME]": "your-value-here"
      }
    }
  }
}
```
````

---

## Example prompts

```markdown
### Example prompts

The following example prompts can be used to exercise the MCP server in Claude
Desktop, Claude Code, or any other MCP client.

- [Natural-language prompt that exercises the main listing or status tool]
- [Natural-language prompt that exercises the main create/submit tool]
- [Natural-language prompt that exercises a reporting or summary tool]
- [Natural-language prompt that exercises the draft → review → promote flow, if applicable]
- [Natural-language prompt that exercises a cleanup or deletion tool, if applicable]
```

---

## Troubleshooting

```markdown
### Troubleshooting

**Server fails to start in Claude Desktop**

Check the Claude Desktop logs:

- **Windows:** `%LOCALAPPDATA%\Claude\Logs\mcp-server-[server-name].log`
- **macOS:** `~/Library/Logs/Claude/mcp-server-[server-name].log`

Or go to `Settings > Developer`, select `[server-key]` and click `Open Logs
Folder`.
```

### [OPTIONAL] Authentication failure block — include if credentials exist

```markdown
**Authentication fails**

Ensure `[VAR_NAME]` and `[VAR_NAME]` are set correctly and match your
[[SERVICE] credentials](https://[portal-url]).

> [!WARNING]
> [OPTIONAL portal-specific caveat, e.g. "The portal may lock your account
> after repeated failed login attempts."]
```

### Closing item — always include

```markdown
**Still having issues?**

Run the server with `--debug` and open an issue on GitHub with the relevant
log output.
```
