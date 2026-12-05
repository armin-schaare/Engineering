# Ecosystem: `<name>`

<!--
Copy to <user-data>/rust-ecosystems/<name>.md and fill in every field.
Where <user-data> is: rust-stack-refresh → references/ecosystem-file.md.
The field contract and what else to record: rust-stack-refresh → references/ecosystem-file.md.
Keep secrets out of this file: say how credentials are provided, never the credentials.
-->

<One paragraph: who maintains what — the shared CI toolchain image, the reusable library
crates and where they are published, and the application or service that consumes them.>

## Field values

| Field | Value |
| --- | --- |
| `{{TEMPLATE_PROJECT}}` | `<group>/<ci-template-project>` (branch `<branch>`; releases tagged `vX.Y.Z`) |
| `{{IMAGE_BUILD_DIR}}` | `<path to the image's Docker build>` |
| `{{IMAGE_ENV_FILE}}` | `<version file>` (`<BASE_OS_VERSION>`, `RUST_STABLE_VERSION`, `RUST_NIGHTLY_BUILD`) |
| `{{IMAGE_REPO}}` | `<registry>/<image>` |
| `{{BASE_TEMPLATE_FILE}}` | `<template file>` — resolves `image: <registry>/<image>:$RUST_VERSION` |
| `{{RUST_VERSION_VAR}}` | `RUST_VERSION` (set in each consumer's `.gitlab-ci.yml` `variables:`) |
| `{{LIBRARY_GROUP}}` | `<group>/<library-group>` |
| `{{APP_PROJECT}}` | `<group>/<application>` |
| `{{APP_RELEASE_CHAIN}}` | `develop` → `staging` → `main` |
| `{{DERIVED_PROJECTS}}` | `<group>/<client-sdks>`, or "none" |
| `{{IGNORE_FILE}}` | `<ignore file>` (repo root) |
| `{{RUNNER_TAGS}}` | `<tag>`, `<tag>` |
| `{{DEPENDENCY_BOT}}` | `<Renovate, Dependabot or none>`, and which repos and branches it covers |

## Base OS

<Image and registry, and how to resolve its current stable release.>

## Private crate registry

- Cargo registry name: **`<registry>`**.
- Index: `<index URL>` — the authoritative "last published" source per crate.
- How CI and a local machine get access.

## Publish trigger

<What publishes a crate (tag pattern, version-consistency gate, the variable that gates the
publish job).>

## Library crates (re-read the group at run time)

- `<crate>` (workspace members, native dependencies, anything that keeps it from building
  locally)

## Dependency bot

<Which runner serves the repositories, how it discovers them, and one row per tier:>

| Tier | Repo | Tracks `RUST_VERSION` | Local holds and quirks |
| --- | --- | --- | --- |
| Image + template | `{{TEMPLATE_PROJECT}}` | n/a | |
| Libraries | the `{{LIBRARY_GROUP}}` crates | | |
| Application | `{{APP_PROJECT}}` | | |
| Derived artifacts | `{{DERIVED_PROJECTS}}` | | |

## Derived-artifact projects (Stage 5)

<Per project: the branch the trigger fires on, where it keeps its own `RUST_VERSION`, one
row per publish target and registry, and any gate on the publish jobs' trigger source.>

## Known-unfixable / deferred advisories

- *None currently.*

## Resolved advisories — do not re-add an ignore filter

- *None yet.*
