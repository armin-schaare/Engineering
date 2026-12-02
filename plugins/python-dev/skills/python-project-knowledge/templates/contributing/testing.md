# Snippet: CONTRIBUTING.md, Testing (every kind)

````markdown
## Testing

```bash
# Run all tests with coverage
uv run pytest

# Run with verbose output
uv run pytest -v

# Run a specific test file
uv run pytest tests/[test-filename].py

# Show only a coverage summary (skip HTML report)
uv run pytest --cov-report=term-missing --no-cov-on-fail
```

Coverage is collected from `src/[package]` [and an HTML report is written to
`htmlcov/`].
````

Where the project sets a coverage threshold (`--cov-fail-under`), a partial run
fails on it: write the single-file command as
`uv run pytest --no-cov tests/[test-filename].py`.

Keep the coverage command and the closing sentence only when `pytest-cov` is
configured (`--cov` in `[tool.pytest.ini_options].addopts`); without it, the
first comment reads `# Run all tests`.

## [OPTIONAL] Mocked vs. real service note

Include when the test suite uses mocked HTTP responses and the project has a way
to exercise the real service: an example script for a library, the running
server or application otherwise.

```markdown
> [!NOTE]
> The test suite uses mocked HTTP responses. To test against the real
> [SERVICE/PORTAL], run `uv run python examples/[example-script].py` with
> valid credentials in `examples/.env`.
```
