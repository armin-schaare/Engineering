# Renovate in a Rust stack refresh

Ecosystem-agnostic. Applies whenever an ecosystem's `{{DEPENDENCY_BOT}}` is Renovate; the
ecosystem file records only *which* repos run it, on which runner, and their local holds.
Nothing here depends on GitLab beyond the merge settings named as such.

This file holds only what is specific to a Rust stack refresh. Everything about Renovate in
general — the central-runner model and its opt-in, minimal configs, `packageRules` order,
custom managers and the JSON5 escaping trap, validation and the local dry run, the Dependency
Dashboard, promotion branches — is in the `renovate-knowledge` skill (`dev-essentials`
plugin); opting a repo in is `renovate-onboarding`.

## Read the bot before surveying

Each repo's open Renovate MRs and its Dependency Dashboard issue are a free survey of the
drift. Start every stage with them:

- A dependency already sitting in a Renovate MR needs no re-discovery. A **red** Renovate MR
  is usually the toolchain-caused failure Stage 2 fixes, not a problem of that dependency.
- Every hold (`allowedVersions`, `enabled: false`) should carry a comment naming the issue
  that lifts it. Read that issue before re-investigating a "blocked" dependency; it holds the
  constraint chain someone already proved.
- Every hold **you** decide on in Stage 3d belongs in the repo's Renovate config, with that
  comment — otherwise Renovate re-proposes the blocked bump every week, and the next reader
  re-derives why it cannot land.

## The toolchain manager — Stage 1 triggers Stage 2

A regex custom manager makes `{{RUST_VERSION_VAR}}` follow the image's rolling `X.Y` tags, so
publishing an image (Stage 1) is what opens the Stage 2 MRs, one per repo. Stage 2 then means
fixing and merging those MRs instead of authoring them.

```json5
customManagers: [
  {
    customType: 'regex',
    managerFilePatterns: ['/^\\.gitlab-ci\\.yml$/'],
    matchStrings: ['RUST_VERSION: "(?<currentValue>\\d+\\.\\d+)"'],
    depNameTemplate: '<image repository>',
    datasourceTemplate: 'docker',
    versioningTemplate: 'regex:^(?<major>\\d+)\\.(?<minor>\\d+)$',
  },
],
packageRules: [
  // ...automerge rules first...
  {
    matchDepNames: ['<image repository>'],
    groupName: null,
    automerge: false,
  },
],
```

- **The versioning pattern does the tag filtering.** Pinned tags (`X.Y-YYYY-MM-DD`) and
  `latest` do not fit `^\d+\.\d+$` and are ignored, so only the rolling tags are candidates.
- **Match only the quoted form, and quote the value.** Unquoted, YAML reads `1.100` as the
  number 1.1 and the job selects a wrong image tag. A matcher that requires quotes cannot
  write that value; a repo with an unquoted `RUST_VERSION: 1.97` needs it quoted in the same
  MR that adds the manager, or the manager silently matches nothing.
- **Never automerge it.** A new stable adds clippy lints that `-Dwarnings` turns into errors —
  the fallout Stage 3b exists for. By semver it is a *minor* update, so a "non-breaking
  updates automerge" rule catches it unless overridden.
- **Put the override last** (`renovate-knowledge` → *`packageRules` order*); placed before
  the automerge rules, the override is itself overridden and the toolchain bump automerges.
  `groupName: null` also takes it out of a grouped MR. The dry run (`renovate-knowledge` →
  *Validation*) shows whether it worked: the update must land on its own branch, not the
  group's. Write the matcher's backslashes doubled — the escaping trap described there is
  what makes a toolchain manager silently match nothing.

## Baseline policy for the crates and the application

What has proven workable (weekly, so a busy registry doesn't flood the inbox):

- `config:recommended` + `schedule:weekly`; assign MRs needing review to the maintainer
  (Renovate's `assignAutomerge` default leaves automerged ones unassigned, so only decisions
  reach the inbox).
- Patches, and minors from 1.0 on, grouped into one MR that automerges on a green pipeline —
  one pipeline instead of a rebase-and-rerun per crate. **0.x minors are breaking** under
  Cargo's semver (0.23 → 0.24), so exclude them with `matchCurrentVersion: '!/^0/'`; they
  and every major arrive as MRs of their own.
- **Private-registry crates** (`registry = "<name>"` in `Cargo.toml`) disabled unless the
  runner is known to read that index; they move by hand with the library release that asks
  for them. Path dependencies that are also published (a workspace's codegen sub-crate)
  likewise move in lock-step with their parent, never on their own.

## Prerequisites a repo must meet

- **The runner actually discovers it.** A self-hosted runner's `autodiscoverFilter`,
  `autodiscoverTopics` and `requireConfig` decide which projects it processes; a repo that
  misses one is skipped without any signal in the repo itself. Follow `renovate-onboarding`
  when switching a repo on, through to the Dependency Dashboard appearing. Never describe a
  config file as "the whole switch-on" without having checked this.
- **The private registry is declared in the repo's own `.cargo/config.toml`.** Renovate
  rewrites `Cargo.lock` by running cargo, and cargo refuses to parse a manifest naming a
  registry it has no index for — even to bump an unrelated crates.io dependency. A registry
  declared only in CI (appended to the job's Cargo home) is invisible to the bot. Expected
  symptom otherwise: Renovate MRs carrying an "artifact update problem" note and an unchanged
  lockfile.
- **The bot can merge to the default branch**: a member with merge rights, and no
  code-owner approval required for its MRs, or automerge stalls.
- **"Pipelines must succeed" on** (GitLab: `only_allow_merge_if_pipeline_succeeds`). Without
  it, GitLab merges an MR that has no pipeline as soon as Renovate asks for auto-merge
  (`renovate-knowledge` → *A PR without checks has passed nothing*).
- Workflow rules that suppress merge-request pipelines (`$CI_PIPELINE_SOURCE !=
  "merge_request_event"`) are fine: the auto-merge gate uses the branch pipeline of the MR's
  head commit.

## What Renovate does not cover

- **The default branch only** (or `baseBranchPatterns`; `renovate-knowledge` → *Promotion
  branches*). Release branches — the ones Stage 5 is about — lag exactly as before. A derived-artifact project triggered on a matching branch still needs its
  `{{RUST_VERSION_VAR}}` read on every branch of the chain before the app releases.
- **Library releases.** Automerging into a library prepares a release; publishing still takes
  whatever the ecosystem's publish trigger is (typically a tag).
- **Anything behind a hold.** A dependency held for a reason is only as current as the issue
  that lifts the hold.
- **Disabled packages, completely.** `enabled: false` stops in-range lockfile refreshes too, so a
  downstream repo does not adopt a new patch release of a disabled crate on its own. Typical for
  private-registry crates: after publishing a library release, either `cargo update -p` it by
  hand in each consumer, or lift the disable once the runner is known to read that registry.

## Verifying a config before it merges

Validate with `--no-global` and prove every custom manager with the local dry run, as
`renovate-knowledge` → *Validation* describes. For the toolchain manager, the
`"packageFiles with updates"` entry must show the `{{RUST_VERSION_VAR}}` value as
`currentValue`, the next rolling `X.Y` tag as `newValue`, and a `branchName` of its own rather
than the automerge group's.
