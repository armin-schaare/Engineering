# Snippet: README.md, application body

Everything between the title and the shared tail
([`contributing-and-license.md`](contributing-and-license.md)). Replace
`[PLACEHOLDER]` values. An application's README is for whoever runs it, so it
leads with what the application does and how to get it running.

---

## Title + description

```markdown
# [application-name] <!-- omit in toc -->

[One or two sentences: what the application does, for whom, and which system it
sits in front of or works on.]
```

---

## TOC

```markdown
- [How It Works](#how-it-works)
- [Setup](#setup)
  - [Prerequisites](#prerequisites)
  - [Installation](#installation)
  - [Configuration](#configuration)
- [Usage](#usage)
- [Troubleshooting](#troubleshooting)
- [Contributing](#contributing)
- [License](#license)
```

Adjust the entries to the sections present.

---

## How It Works

Omit if the description already says it all. Otherwise a short paragraph or a
few bullets on the moving parts: what comes in, what the application does with
it, what goes out, and where it keeps state.

```markdown
## How It Works

[Short explanation, with a diagram only if the flow has more than three steps.]
```

---

## Setup

````markdown
## Setup

### Prerequisites

- [Python [PYTHON_MIN_VERSION]](https://www.python.org/downloads) or later
- [uv](https://docs.astral.sh/uv/) — Python package and project manager
- [OPTIONAL: an account, a network location, or a service the application needs]

### Installation

```bash
git clone https://github.com/[org]/[repo].git
cd [repo]
uv sync --no-default-groups
```

### Configuration

[Where the configuration lives and which sample to copy.]

| Setting | Description |
| ------- | ----------- |
| `[SETTING]` | [What it controls, whether it is required, and its default] |
````

`--no-default-groups` leaves out the development and test tools; `--no-dev` would drop
only the `dev` group. A later plain `uv run` syncs them back in, so the *Usage* commands
of an installation carry `--no-default-groups` too, or the README says once that it does
not matter there.

The table has a row for every setting the code reads: environment variables,
the configuration file and its default path, and each keyring entry with the
command that writes it. An environment variable the code reads and no row
names is a finding.

Describe secrets by where they are stored (OS keyring, a secrets file, an
environment variable), never with a real value. Omit *Configuration* if the
application has none.

---

## Usage

One subsection per command a user runs, the main one first, each with one
sentence and a code block. Take commands and options from the entry point named
in `[project.scripts]`.

````markdown
## Usage

### [Main command, e.g. Run the server]

[One sentence.]

```bash
uv run [command] [subcommand] [options]
```

| Option | Description |
| ------ | ----------- |
| `[--option]` | [What it does, and its default] |
````

---

## Troubleshooting

Include once there is a known failure to describe; an empty section helps nobody.

```markdown
## Troubleshooting

**[Symptom as the user sees it]**

[Cause and fix.]
```
