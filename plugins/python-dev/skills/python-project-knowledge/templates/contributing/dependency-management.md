# Snippet: CONTRIBUTING.md, Dependency Management (every kind)

````markdown
## Dependency Management

Dependencies are pinned in `uv.lock` for reproducible installs. After adding or
changing dependencies in `pyproject.toml`:

```bash
uv lock        # update the lockfile
uv sync        # sync your environment to the new lockfile
```

> [!IMPORTANT]
> Always commit both `pyproject.toml` and `uv.lock` together.

If `uv.lock` conflicts in a merge or rebase, take the version from `main` and
regenerate it, then continue:

```bash
git checkout origin/main -- uv.lock
uv lock
git add uv.lock
```

> [!WARNING]
> Never keep one side of the conflict. That silently reverts the updates merged in
> between, and nothing fails, because the older versions still satisfy
> `pyproject.toml`.
````
