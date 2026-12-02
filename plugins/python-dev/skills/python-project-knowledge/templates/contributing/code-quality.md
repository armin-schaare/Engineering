# Snippet: CONTRIBUTING.md, Code Quality (every kind)

Read `.pre-commit-config.yaml` first: the table lists **exactly** the hooks
configured there, in the file's order.

````markdown
## Code Quality

This project uses git hooks, run by [prek](https://prek.j178.dev/), for static
checks to maintain high code quality standards:

| Hook | Purpose |
| ---- | ------- |
| `[hook-id]` | [What this hook checks or enforces] |

### Enable automatic execution on git commit

```bash
uv run prek install -f
```

`-f` replaces a hook that an earlier `pre-commit install` left behind.

### Manual execution

```bash
# Run all checks on all files
uv run prek run --all-files

# Run individual tools
uv run ruff format          # Code formatting
uv run ruff check --fix     # Linting with auto-fix
uv run ty check             # Type checking
```
````

List an individual tool command only for a tool the hook file configures.

Canonical descriptions for the *Purpose* column:

| Hook id | Canonical description |
| --- | --- |
| `gitleaks` | Secret detection in staged changes |
| `codespell` | Common spelling error detection |
| `prettier` | JSON and YAML formatting |
| `validate-pyproject` | Project configuration validation |
| `ruff-check` | Python linting (with auto-fix) |
| `ruff-format` | Python code formatting |
| `ty check` | Modern type checking for Python |
| `markdownlint` | Markdown style and formatting |
| `trailing-whitespace` | Remove trailing whitespace |
| `end-of-file-fixer` | Ensure files end with a newline |
| `check-yaml` | Validate YAML syntax |
| `check-json` | Validate JSON syntax |

For a hook the table lacks, write a short accurate description from the hook's
own documentation.
