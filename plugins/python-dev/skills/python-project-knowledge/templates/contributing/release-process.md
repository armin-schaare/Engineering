# Snippet: CONTRIBUTING.md, Release Process (every kind)

Variant A is the baseline. Variant B is for an existing project that sets its
version by hand: describe the project as it is.

## [VARIANT A] Dynamic versioning (uv-dynamic-versioning)

Use when `uv-dynamic-versioning` appears in `[build-system].requires`.

````markdown
## Release Process

1. Ensure all changes are committed and the `main` branch is up to date.

2. Create and push a version tag:

   ```bash
   git tag v[X.Y.Z]
   git push origin v[X.Y.Z]
   ```

3. Create a GitHub release from the tag and add release notes.

The package version is derived automatically from the git tag by
[uv-dynamic-versioning](https://github.com/ninoseki/uv-dynamic-versioning).
````

## [VARIANT B] Manual versioning (version in pyproject.toml)

Use when the version is a plain string under `[project] version =`.

````markdown
## Release Process

Versions are set manually in `pyproject.toml`. No automated tagging is required.

1. Ensure all tests pass on `main`
2. Bump the `version` field in `pyproject.toml`
3. Commit and tag:

   ```bash
   git add pyproject.toml
   git commit -S -m "chore: release v[X.Y.Z]"
   git tag v[X.Y.Z]
   git push origin main --tags
   ```

4. Create a GitHub release from the tag and add release notes
````

## [OPTIONAL] The publish step (either variant)

Include **only when the project has a publish workflow**: one triggered by a
GitHub release that uploads to PyPI, such as `publish.yml`. Add it as the last
numbered step, under the workflow's actual filename. Keep the second sentence
only if the upload job `needs` jobs that call the check workflows
(`uses: ./.github/workflows/…`).

```markdown
4. The `[publish-workflow].yml` workflow starts when the release is published
   and uploads the package to PyPI. It uploads only when the static checks and
   the tests pass on the released commit.
```

## [OPTIONAL] Testing a release first (either variant)

Include this subsection **only when the project has a test-publish workflow** — a
`workflow_dispatch` workflow publishing to TestPyPI, such as `publish-test.yml`
— and name it by its actual filename. Place it right after the numbered release
steps (before the `uv-dynamic-versioning` note in Variant A). Without such a
workflow, omit the subsection and its TOC entry.

```markdown
### Testing a release first

To publish to TestPyPI before a real release, trigger the
`[test-publish-workflow].yml` workflow manually from the **Actions** tab on
GitHub (select **Run workflow**).
```
