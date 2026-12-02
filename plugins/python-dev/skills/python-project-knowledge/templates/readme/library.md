# Snippet: README.md, library body

Everything between the title and the shared tail
([`contributing-and-license.md`](contributing-and-license.md)). Replace
`[PLACEHOLDER]` values and select the `[VARIANT]` blocks by the project's
credential model and whether it is reverse-engineered.

---

## Title + description

```markdown
# [library-name] <!-- omit in toc -->

[One-sentence description of what the library does and which portal/service it targets.]

[Optional second sentence: key capability or integration point.]
```

### [VARIANT] Reverse-engineered library — add warning immediately after description

```markdown
> [!WARNING]
> This library reverse-engineers the [PORTAL NAME] web portal. It is not based
> on the official [API/EDI] API and may break without notice if the portal
> changes. Use it at your own risk.
```

---

## TOC

```markdown
- [What Is This For](#what-is-this-for)
- [Installation](#installation)
- [Authentication](#authentication)
- [Usage](#usage)
  - [[Subsection for each key operation]](#[anchor])
- [API Reference](#api-reference)
  - [`[ClassName]`](#classname)
- [Examples](#examples)
- [Contributing](#contributing)
- [License](#license)
```

Adjust entries to match the actual sections: omit `Authentication` if no
credentials; omit `What Is This For` if the purpose is self-evident; omit
`Examples` if no `examples/` directory exists.

---

## What Is This For

Omit this section if the library's purpose is immediately clear from the title
and description. Include it when the use case needs context (e.g. regulatory
filings, portal automation).

```markdown
## What Is This For

Typical use cases:

- [Use case 1 — one sentence describing a concrete scenario]
- [Use case 2 — one sentence]
- [Use case 3 — one sentence]
```

---

## Installation

````markdown
## Installation

```bash
pip install [package-name]
# or, with uv:
uv add [package-name]
```

Requires Python [X.Y]+.
````

---

## Authentication

**Omit this section entirely if the library requires no credentials.**

### [VARIANT A] Env vars + constructor params (both supported)

````markdown
## Authentication

[Brief explanation — e.g. "The portal uses form-based authentication." or
"Credentials are read from environment variables or passed directly."]

```bash
export [VAR_NAME]="your_value"
export [VAR_NAME]="your_value"
```

```python
from [package] import [ClassName]

client = [ClassName]()                                        # reads env vars
client = [ClassName]([param]="value", [param]="value")       # explicit
```

[OPTIONAL: explain lazy login] Login is performed automatically on the first
API call. To trigger it explicitly:

```python
client.login()
```
````

### [VARIANT B] Env vars only

````markdown
## Authentication

Set your credentials via environment variables before importing the library:

```bash
export [VAR_NAME]="your_value"
export [VAR_NAME]="your_value"
```
````

---

## Usage

One subsection per key operation. Order from most common to least common.

````markdown
## Usage

### [Operation name]

[One sentence describing what this operation does.]

```python
from [package] import [ClassName], [OtherClass]

client = [ClassName]()

result = client.[method](
    [Param](
        [field]=[value],
        [field]=[value],
    )
)

print(result.[field])    # e.g. "[example output]"
```
````

Include additional usage subsections as needed. After the most common
operations, add any notable variants (e.g. multi-line, negative values,
dry-run modes) as their own short subsections.

---

## API Reference

One subsection per public class.

```markdown
## API Reference

### `[ClassName]`

`[ClassName]([param]=None, [param]=None)` — [one-sentence description]. Credentials
fall back to the `[VAR_NAME]` and `[VAR_NAME]` environment variables.

| Method | Description |
| --- | --- |
| `[method()]` | [What it does; returns a `[ReturnType]`] |
| `[method([param])]` | [What it does; returns `[ReturnType]`] |
```

### Dataclass / model classes

```markdown
### `[DataClassName]`

`[DataClassName]([field], [field])` — [one-sentence description]. [e.g. "Frozen
dataclass — all fields are read-only."]

| Field | Type | Description |
| --- | --- | --- |
| `[field]` | `[type]` | [Description including valid values or format] |
| `[field]` | `[type]` | [Description] |
```

Return-value classes (returned by methods, not instantiated by callers):

```markdown
### `[ResultClassName]`

Returned by `[method()]` [and `[other_method()]`]. [e.g. "Frozen dataclass —
all fields are read-only."]

| Field | Type | Description |
| --- | --- | --- |
| `[field]` | `[type]` | [Description] |
| `[field]` | `[type \| None]` | [Description; explain when None is returned] |
```

---

## Examples

**Include only if an `examples/` directory exists in the repository.**

````markdown
## Examples

The [examples/](examples/) directory contains ready-to-run scripts.
Copy [examples/.env.example](examples/.env.example) to `examples/.env`
and fill in your credentials, then:

```bash
uv sync                                         # once, or after changing dependencies
uv run python examples/[script1].py
uv run python examples/[script2].py
```

After the initial `uv sync`, `uv run` keeps the environment in sync
automatically.
````

**If the examples directory exists but has no `.env.example`** (no credentials
needed), omit the copy step:

````markdown
## Examples

The [examples/](examples/) directory contains ready-to-run scripts:

```bash
uv sync                                         # once, or after changing dependencies
uv run python examples/[script1].py
```
````
