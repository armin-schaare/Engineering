# Snippet: CONTRIBUTING.md, Running the Server (MCP server)

Select the `[VARIANT]` blocks by transport type (stdio only, or stdio and
HTTP) and by whether the server reads credentials. Write `--env-file .env` into
a command only where the server cannot start without the file: uv aborts on a
missing env file, so with optional credentials the flag goes in square
brackets.

---

## Running the Server

```markdown
## Running the Server
```

### Inside dev environment

#### [VARIANT A] stdio+HTTP

````markdown
### Inside dev environment

```bash
# Run the MCP server (stdio transport by default)
uv run --env-file .env [server-command] [--debug]

# Run with HTTP transport on a port of your choice
uv run --env-file .env [server-command] --port 8000 --debug

# Stop the server
# Press Ctrl+C to exit
```
````

#### [VARIANT B] stdio-only

````markdown
### Inside dev environment

```bash
# Run the MCP server
uv run --env-file .env [server-command] [--debug]

# Stop the server
# Press Ctrl+C to exit
```
````

#### [VARIANT C] No credentials

````markdown
### Inside dev environment

```bash
# Run the MCP server
uv run [server-command] [--debug]

# Stop the server
# Press Ctrl+C to exit
```
````

---

### Outside dev environment

````markdown
### Outside dev environment

```bash
# Run directly from the sources (no prior install needed)
uv run --project "/path/to/[server-repo]" [--env-file "/path/to/[server-repo]/.env"] [server-command] [options]

# Run as an editable install (enables live code reloading during development)
uv run --with-editable "/path/to/[server-repo]" [--env-file "/path/to/[server-repo]/.env"] [server-command] [options]
```
````

**Omit `--env-file` from the Outside examples if the server has no credentials.**

---

### With MCP Inspector

#### [VARIANT A] stdio+HTTP (both options)

````markdown
### With MCP Inspector

[MCP Inspector](https://github.com/modelcontextprotocol/inspector) is a
browser-based tool for interactively testing MCP servers. It requires
[Node.js](https://nodejs.org) 18+ with `npx`.

#### Option 1: Connect using stdio transport

Create an `mcp-stdio.json` file:

```jsonc
{
  "mcpServers": {
    "[server-key]": {
      "command": "uv",
      "args": [
        "run",
        "[server-command]",
        "--debug"
      ]
    }
  }
}
```

Start the MCP Inspector:

```bash
npx -y @modelcontextprotocol/inspector --config mcp-stdio.json --server [server-key]
```

In your browser, connect to the server and explore its tools and prompts:

- Connect to MCP server: `Connect` or `Restart`

  > [!NOTE]
  > The MCP server instance is started automatically by the inspector.

- List tools: `Tools` > `List Tools`
- List prompts: `Prompts` > `List Prompts`
- Find MCP server logs under `Server Notifications` and in
  `%TEMP%\[log-filename].log` (Windows) or
  `${TMPDIR:-/tmp}/[log-filename].log` (Linux/macOS)

#### Option 2: Connect using HTTP transport

From a terminal, start your MCP server:

```bash
uv run --env-file .env [server-command] --port 8000 --debug
```

From another terminal, start the MCP Inspector:

```bash
npx -y @modelcontextprotocol/inspector
```

In your browser, connect to the server:

| Setting | Value |
| ------- | ----- |
| **Transport Type** | `Streamable HTTP` |
| **URL** | `http://localhost:8000/mcp` |
| **Connection Type** | `Via Proxy` |

- Connect to MCP server: `Connect` or `Reconnect`

  > [!WARNING]
  > The MCP server instance must be started manually before connecting (see
  > above).

- Find MCP server logs in the terminal where you started it
````

#### [VARIANT B] stdio-only (Option 1 only)

````markdown
### With MCP Inspector

[MCP Inspector](https://github.com/modelcontextprotocol/inspector) is a
browser-based tool for interactively testing MCP servers. It requires
[Node.js](https://nodejs.org) 18+ with `npx`.

#### Option 1: Connect using stdio transport

Create an `mcp-stdio.json` file:

```jsonc
{
  "mcpServers": {
    "[server-key]": {
      "command": "uv",
      "args": [
        "run",
        "[server-command]",
        "--debug"
      ]
    }
  }
}
```

Start the MCP Inspector:

```bash
npx -y @modelcontextprotocol/inspector --config mcp-stdio.json --server [server-key]
```

In your browser, connect to the server and explore its tools and prompts:

- Connect to MCP server: `Connect` or `Restart`

  > [!NOTE]
  > The MCP server instance is started automatically by the inspector.

- List tools: `Tools` > `List Tools`
- List prompts: `Prompts` > `List Prompts`
- Find MCP server logs under `Server Notifications` and in
  `%TEMP%\[log-filename].log` (Windows) or
  `${TMPDIR:-/tmp}/[log-filename].log` (Linux/macOS)
````

**Log filename convention:** derive from the Python package name with dots and
hyphens replaced by underscores (e.g. `mcp_server_douane.log` for the
`mcp-server-douane` package). Verify against the `__main__.py` logging setup.
