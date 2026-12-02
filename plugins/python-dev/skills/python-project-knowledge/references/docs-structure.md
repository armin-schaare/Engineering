# README and CONTRIBUTING Structure

The canonical structure of a Python project's `README.md` and `CONTRIBUTING.md`,
for each kind of project ([the baseline](../SKILL.md), *The three kinds*), and
the snippets each section is built from. A section that several kinds share
exists as one snippet.

Read a snippet before writing its section. Use its phrasing verbatim where it
fits, replace the `[PLACEHOLDER]` values, and select the `[VARIANT]` blocks by
the facts below.

## Facts to establish first

| Fact | How to read it | Decides |
| --- | --- | --- |
| **Kind** | The baseline, *The three kinds* | The README body and the kind's own CONTRIBUTING sections |
| **Versioning** | `uv-dynamic-versioning` in `[build-system].requires` → dynamic; a plain `version` string → manual | The *Release Process* variant |
| **Publishing** | A workflow in `.github/workflows/` triggered by a GitHub release that uploads to PyPI (publish), and one triggered by `workflow_dispatch` that uploads to TestPyPI (test-publish); record each exact filename | The publish step and *Testing a release first* |
| **Credentials** | `.env.example` at the root or in `examples/`, or a sample of the project's own configuration file; `keyring`, or a package with a `[keyring]` extra, in `dependencies` → keyring-capable (in the `dev` group it serves the examples, and what the docs say about it is the project's own); constructor parameters such as `username`/`password` in a library. Note whether credentials are required or optional | *Credentials*, *Authentication*, *Configuration*, the client configuration blocks |
| **Local editable dependencies** | `[tool.uv.sources]` entries with `path = "../…", editable = true` | The *Clone and install* and *Quick Start* variants |
| **Private git dependencies** | `[tool.uv.sources]` entries with `git = …` pointing at a repository that is not public | The *Clone and install* variant with the access callout, and the *Prerequisites* line |
| **Reverse-engineered** | What the code on the default branch does today: it drives a web portal or an undocumented endpoint instead of a documented API. "reverse-engineers" in the docs, `*.har` in `.gitignore` or an existing *Capturing HAR Files* section are hints to check, not proof; they outlive a move to an official API | The README warning and *Capturing HAR Files*, always together |
| **Transport** (MCP server) | The entry point named in `[project.scripts]` accepts `--port` and runs `transport="http"` or `"streamable-http"` → stdio and HTTP; otherwise stdio only | The HTTP options in README and CONTRIBUTING, always together |
| **Examples** (library) | An `examples/` directory; `python-dotenv` in the dev group means the examples load `examples/.env` | The *Examples* section |
| **Hooks** | `.pre-commit-config.yaml` | The *Code Quality* table, which lists exactly the configured hooks |
| **Git host** | The remote URL | "Pull Request" on GitHub, "Merge Request" on GitLab |
| **Language** | `git log --oneline -5` and the existing docs | The language of all prose; code blocks and file names stay English |
| **Heading style** | `MD003.style` in `.markdownlint.jsonc`, else a legacy `.markdownlint.json` (strip `//` comments before parsing `.jsonc`) | ATX (`#`, `##`) is preferred. If the project configures another style, ask whether to switch or keep it before writing |

## README.md

The title is `# [Title] <!-- omit in toc -->`, followed by the description and
a TOC of anchor links to the sections present.

| Kind | Body snippet | Sections, in order |
| --- | --- | --- |
| Library | [`../templates/readme/library.md`](../templates/readme/library.md) | Title and description (with the `> [!WARNING]` callout when reverse-engineered), TOC, *What Is This For* (omit when self-evident), *Installation*, *Authentication* (only with credentials), *Usage*, *API Reference*, *Examples* (only with `examples/`) |
| MCP server | [`../templates/readme/mcp-server.md`](../templates/readme/mcp-server.md) | Title and description (linking the MCP site), TOC, *Usage* with *Prerequisites*, *Quick Start*, *Configuration* (only with credentials), *CLI Reference* (only with flags beyond `--port`, `--debug`, `--silent`, though a present one is no finding), *MCP Tools and Prompts* (*MCP Tools, Resources and Prompts* for a server with resources), *Connect MCP client* (*Claude Desktop* with the stdio option and, with HTTP transport, the HTTP option; *Claude Code*), *Example prompts*, *Troubleshooting* |
| Application | [`../templates/readme/application.md`](../templates/readme/application.md) | Title and description, TOC, *How It Works* (omit when the description says it all), *Setup* with *Prerequisites*, *Installation*, *Configuration* (only with configuration), then *Usage*, *Troubleshooting* (only with a known failure) |

Every kind ends with *Contributing* and *License*, from
[`../templates/readme/contributing-and-license.md`](../templates/readme/contributing-and-license.md).

Notes per kind:

- **Library.** *Installation* shows `pip install` first and `uv add` second,
  and ends with `Requires Python X.Y+.` For a package that is on no index,
  show the install from git by tag instead. *Usage* has one subsection per key
  operation, most common first. *API Reference* has one subsection per public
  class, with return types, and notes frozen dataclasses.
- **MCP server.** The TOC lists every heading down to the client options under
  *Connect MCP client*. A server that is also hosted leads with its hosted route
  (connecting to the deployed instance, a bundle) and keeps the from-source
  route beside it; that is the project's own. A keyring-capable server shows the `keyring set` commands first
  and the environment variables as the alternative. Claude Code reads MCP
  servers from `.mcp.json`, not from `settings.json`.
- **Application.** The README is for whoever runs the application; everything
  a developer needs goes to CONTRIBUTING.

## CONTRIBUTING.md

| # | Section | Snippet | Kinds |
| --- | --- | --- | --- |
| 1 | Title, intro, TOC | [`title.md`](../templates/contributing/title.md) | All |
| 2 | *Development Setup*: *Prerequisites*, *Clone and install*, *Credentials* | [`development-setup.md`](../templates/contributing/development-setup.md) | All; *Credentials* only with credentials, under the name *Secrets and configuration* for a project that uses the keyring and a configuration sample instead of a `.env` |
| 3 | *Running the Server* | [`running-the-server.md`](../templates/contributing/running-the-server.md) | MCP server |
| 3 | *Running the Application* | [`running-the-application.md`](../templates/contributing/running-the-application.md) | Application |
| 4 | *Code Quality* | [`code-quality.md`](../templates/contributing/code-quality.md) | All |
| 5 | *Testing* | [`testing.md`](../templates/contributing/testing.md) | All |
| 6 | *Capturing HAR Files* | [`har-capture.md`](../templates/contributing/har-capture.md) | Reverse-engineered projects |
| 7 | *Contributing Changes* | [`contributing-changes.md`](../templates/contributing/contributing-changes.md) | All |
| 8 | *Release Process* | [`release-process.md`](../templates/contributing/release-process.md) | All |
| 9 | *Building Packages Locally* | [`building-packages.md`](../templates/contributing/building-packages.md) | Library, published or not; another kind when published as a package |
| 10 | *Dependency Management* | [`dependency-management.md`](../templates/contributing/dependency-management.md) | All |

Notes:

- **The language-neutral hook commands** (`prek install -f`, `prek run
  --all-files`) are owned by the `git-hooks-knowledge` skill (`git-essentials`
  plugin); the *Code Quality* snippet adds the hooks table and the Python
  tools' own commands.
- **MCP server logs.** The log file name in *With MCP Inspector* is the Python
  package name with dots and hyphens replaced by underscores; verify it against
  the logging setup in `__main__.py`.
- **A project's own sections** (a deployment route, a packaging format, API
  documentation) stay, placed before *Release Process* or where they fit.

## What counts as a difference

Structure and facts: a section missing or out of order, a command that does not
work, a file, option or variable that does not exist, a wrong link. Wording is
not: a sentence that says the same as its snippet in other words, a table whose
rows are right in another order, heading capitalization, PowerShell instead of
bash blocks, `_italic_` for `*italic*`. The snippets give the wording for text
that is being written, not a text to diff against.

## What never appears

Remove on sight, in either file, and report in any other document the two link
(a `tests/README.md`, the project's `CLAUDE.md`):

- **Virtual-environment instructions:** `python -m venv .venv`,
  `source .venv/bin/activate`, `.venv\Scripts\activate`, a standalone
  `activate` in a code block, and sentences such as "This creates a `.venv`
  virtual environment and installs…". `uv sync` creates and manages the
  environment, and `uv run` uses it; nobody activates anything.
- **`pip install -e .` and `pip install -r requirements.txt`**: replace with
  `uv sync` or `uv run`. The one exception is `pip install <package>` in a
  library's README *Installation* section, which is right and stays.

## Checks after writing

1. **Cross-reference:** the README's *Contributing* section links
   `CONTRIBUTING.md`, the file exists, and the sentence lists what it covers.
2. **TOC:** every TOC of both files matches the headings present.
3. **Reverse-engineering:** the README warning and *Capturing HAR Files* are
   both present or both absent.
4. **Transport** (MCP server): the HTTP options are in both files or in
   neither.
5. **Versioning and publishing:** *Release Process* matches the detected
   versioning model and names the publish workflows by their actual filenames.
6. **Credentials:** the variable table or *Authentication* section matches the
   `.env.example` exactly, or, without one, the settings the code reads; keyring steps appear only for a keyring-capable
   project.
7. **Hooks:** the *Code Quality* table matches `.pre-commit-config.yaml`.
8. **Cleanup:** no `.venv`, `activate` or `pip install -e` is left.
9. **Language:** all prose is in one language.
