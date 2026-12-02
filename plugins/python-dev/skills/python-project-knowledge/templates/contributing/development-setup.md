# Snippet: CONTRIBUTING.md, Development Setup (every kind)

````markdown
## Development Setup

### Prerequisites

- [Python [PYTHON_MIN_VERSION]](https://www.python.org/downloads) or later
- [uv](https://docs.astral.sh/uv/) — Python package and project manager
````

## Clone and install

### [VARIANT A] No local editable dependencies

````markdown
### Clone and install

```bash
git clone https://github.com/[org]/[repo].git
cd [repo]
uv sync
```
````

### [VARIANT B] With local editable dependencies

Use when `[tool.uv.sources]` in `pyproject.toml` has `path = "../..."` entries.
Name every such dependency in the callout.

````markdown
### Clone and install

> [!IMPORTANT]
> This project depends on [DEP-DISPLAY-NAME](https://github.com/[org]/[dep-repo])
> as a local editable package. Both repos must be cloned side by side before
> running `uv sync`.

```bash
git clone https://github.com/[org]/[dep-repo].git
git clone https://github.com/[org]/[repo].git
cd [repo]
uv sync
```

The expected directory layout:

```text
[parent-dir]/
├── [repo]/       ← this repo
└── [dep-repo]/   ← [short description of what this dependency provides]
```
````

### [VARIANT C] With a private git dependency

Use when `[tool.uv.sources]` takes a dependency from a git repository that is
not public. It combines with variant A's commands; name every such dependency.
Add the access to *Prerequisites* as well:

```markdown
- Read access to the private [DEP-DISPLAY-NAME](https://github.com/[org]/[dep-repo])
  repository
```

````markdown
### Clone and install

```bash
git clone https://github.com/[org]/[repo].git
cd [repo]
uv sync
```

> [!IMPORTANT]
> `uv sync` fetches `[dep-name]` from `https://github.com/[org]/[dep-repo].git`,
> so git must be able to authenticate to GitHub over HTTPS with an account that
> can read that repository. An SSH key alone is not enough.
````

Write the callout for the URL scheme the source really uses: with an `ssh://`
or `git@` source it is the SSH key that must be able to read the repository.
Where CI needs a token for the same dependency, say in *Dependency Management*
which repository secret holds it.

## Credentials

**Omit this subsection if the project needs no credentials.** The environment
template sits at the root for an application and an MCP server, and in
`examples/` for a library, whose examples are what reads it. A project
without a `.env` takes variant C.

### [VARIANT A] Application, MCP server

````markdown
### Credentials

Copy the environment template and fill in your [SERVICE] credentials:

```bash
cp .env.example .env   # Linux/macOS
copy .env.example .env  # Windows
```
````

### [VARIANT B] Library

````markdown
### Credentials

Copy `examples/.env.example` to `examples/.env` and fill in your
[SERVICE] credentials:

```bash
cp examples/.env.example examples/.env
```
````

### [VARIANT C] Keyring and a configuration sample

Use when the project reads no `.env`: its secrets live in the OS keyring, and
its configuration in a file of its own with a sample in the repository
(`config.example.toml`). Name the subsection after what it covers (*Secrets and
configuration*), take the commands from the entry point named in
`[project.scripts]`, and say which of the steps the tests need.

````markdown
### Secrets and configuration

[The application] reads no `.env` file. Its secrets live in the OS keyring, and
its configuration in a file outside the repository. Neither is needed for the
tests; both are needed to run it against a real [SERVICE].

```bash
uv run [command] [subcommand that stores the secret]   # prompts for the [SERVICE] login
cp [config.example.toml] [path/to/config.toml]         # then edit the copy
```

- `[subcommand]` stores the secret under the keyring service `[service-name]`.
- [[config.example.toml]]([config.example.toml]) is the sample of the
  configuration file. [If the real file holds anything sensitive: keep it out
  of every repository; `.gitignore` covers its usual name in case one ends up in
  the checkout.]

The [README](README.md#configuration) lists every setting.
````

A project that stores secrets with the `keyring` command instead of a
subcommand of its own shows `uv run keyring set [service-name] [entry]`. Never
write a real value into either block.
