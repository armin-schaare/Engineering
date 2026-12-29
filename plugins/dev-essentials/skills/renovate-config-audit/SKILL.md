---
name: renovate-config-audit
description: >-
  Compare the Renovate configs of repositories a self-hosted runner serves, on GitHub and
  GitLab, with the current baseline in renovate-knowledge — one repository, the user's scope
  from the personal repositories file, or every repository that has opted in to the runner — by
  reading each config and the files the baseline's checks name (package.json, .pre-commit-config.yaml, CI triggers)
  through the forge API without cloning, skipping what is the repository's own and the
  deviations the repositories file records as kept on purpose, and report the differences per
  repository with reason and cost. Changes nothing unless asked; on request it aligns the
  chosen repositories as renovate-onboarding describes, validation and dry run included, and
  records declined items in the repositories file. Also run by renovate-merge on the user's whole
  scope in every sweep. Use when asked which repositories lag behind the Renovate baseline,
  after the baseline changed, or to align Renovate configs across repositories.
metadata:
  requires: >-
    renovate-knowledge
    renovate-onboarding
---

# Renovate Config Audit

The baseline every repository's Renovate config should follow keeps moving: a new default, a
schedule fix, a rule that a new incident proved necessary, a security setting such as
`vulnerabilityAlerts: { automerge: true }`. Repositories onboarded earlier do not follow it
on their own, and nobody keeps dozens of them in step by hand. This skill finds the
differences and reports them. It writes nothing until the user picks what to align.

The baseline is `renovate-knowledge` → *The baseline*, never a copy of it here: read it each
time this one runs. The repositories file, its format and its location are `renovate-knowledge`
→ *The repositories file*.

"PR" below means a GitHub pull request or a GitLab merge request alike. In what you tell the
user, use the repository's own term: "MR" (merge request, MR check, MR pipeline) for a GitLab
repository, "PR" for a GitHub one, and "PR/MR" only for a statement about both. The same goes
for text taken over from `renovate-onboarding` or `renovate-knowledge`, whose "PR check"
becomes "MR check" in a GitLab repository's row.

## 1. Pick the targets

| The user asks for | Targets |
| --- | --- |
| One repository | That repository |
| Their scope (the default) | The opted-in repositories that match Include and not Exclude in `<user-data>/renovate/repositories.md` (`renovate-knowledge` → *The repositories file* says where `<user-data>` is) |
| Everything | Every opted-in repository the runner serves, Exclude included, marked as such in the report |

Without a repositories file, say so and offer the other two; proposing a scope is
`renovate-merge`'s (*Keep to the user's scope*) when that skill is installed, and otherwise
the user lists the patterns.

**Opted-in** means a Renovate config on the default branch (`renovate-knowledge` → *The
opt-in*), and on a topic-gated GitLab runner also the topic. The *Runners* section of the
repositories file says which runner serves which group or account, and through which gate.
Expand each Include pattern (for *Everything*, each runner's own reach) into candidates:

```powershell
# GitLab: the projects of the pattern's group, with the runner's topic where it gates on one
glab api "groups/<url-encoded group>/projects?include_subgroups=true&topic=<topic>&archived=false&per_page=100" --paginate
# GitHub: the repositories of the pattern's account
gh repo list <account> --no-archived --source --limit 500 --json nameWithOwner,defaultBranchRef
```

Keep `path_with_namespace` (GitLab) or `nameWithOwner` (GitHub) and the default branch, match
them against the pattern, and drop the repositories without a config file (step 2), since the
runner skips them too. A pattern that no listed runner reaches is reported, not audited: the
repository either needs a runner or the *Runners* section lacks one. Without a *Runners*
section, read each runner's gate from its repository (`autodiscoverFilter` and
`autodiscoverTopics` in its config, the account matrix in its workflow), and offer to record
it there.

## 2. Read each config without cloning

Renovate reads the first of `renovate.json`, `renovate.json5`, `.github/renovate.json(5)`,
`.gitlab/renovate.json(5)`, `.renovaterc(.json)` and a `renovate` key in `package.json`.
Fetch it from the default branch:

```powershell
glab api "projects/<url-encoded path>/repository/files/<url-encoded file>/raw?ref=<branch>"
gh api "repos/<owner>/<repo>/contents/<file>?ref=<branch>" -H "Accept: application/vnd.github.raw"
```

A 404 means the file is not there; try the next name. Fetch the other files only where a
baseline check needs them: `package.json` for the npm bound, `.pre-commit-config.yaml`
(present or not) for the pre-commit manager, the CI configuration for the PR-check rows. On GitLab, also read the project's merge settings, which the security
automerge depends on: `glab api "projects/<url-encoded path>"`, keeping
`only_allow_merge_if_pipeline_succeeds`, `allow_merge_on_skipped_pipeline` and
`remove_source_branch_after_merge`, and its approval rules
(`glab api "projects/<url-encoded path>/approval_rules"`, keeping `approvals_required` and
`protected_branches` per rule; a 404 means the project has none). On GitHub, read `delete_branch_on_merge` from
`gh api "repos/<owner>/<repo>"`; with it off, every merged Renovate PR leaves its branch
behind (the baseline's *Forge settings*). A repository costs a handful of reads, so auditing a whole scope of a few
dozen repositories takes about a minute.

## 3. Compare with the baseline

Read `renovate-knowledge` → *The baseline* now and check each repository against:

- every item under *The config*;
- the rows of *What a repository needs beside its config* that apply to this repository;
- its *Forge settings*;
- the runner's last debug log, for the one item no config shows: updates the release age
  holds forever because their source reports no timestamp. Download the debug log of the
  runner's latest scheduled run once for the whole scope: the file its `LOG_FILE` writes,
  kept as an artifact (GitLab: the scheduled job's artifacts; GitHub: one
  `renovate-log-<owner>` artifact per matrix job, `gh run download <run-id> -R <runner>`),
  and list, per repository, the dependencies of its `do not have a releaseTimestamp` lines.
  **The job's console log does not do**: it runs at `info`, and the line is a debug line,
  so a search of it finds nothing and reads as "nothing held". A Claude cloud
  session can download neither from GitHub; there, read the "Renovate audit" annotation on
  each job of the runner's latest run, which also holds the Dependabot settings
  (`renovate-runner-setup` → *The audit annotation*). A runner without the artifact is a finding of its own, reported once above the tables, with
  `renovate-runner-setup`'s template as the fix (*The debug log*). Until it is fixed, run
  the local dry run of `renovate-knowledge` → *Validation* in each repository, with the
  runner's Renovate version, and read the same line there; a dependency whose entry in
  `"packageFiles with updates"` has no `currentVersionTimestamp` and an update pending is
  the same case. *(2026-12-05: a GitHub runner's console log held no debug line at all; the
  local dry run settled it for one repository.)* Each one is a difference: the line
  appears only for an update that is held, so neither remedy covers it. Recommend
  `"minimumReleaseAgeBehaviour": "timestamp-optional"`, and an exemption by source only
  where the repository already uses those (`renovate-knowledge` → *A source without release
  timestamps is held forever*, which compares the two). *(2026-11-30: three repositories matched the baseline on paper while
  their Nexus, quay.io, ghcr.io and digest updates had been held for a week.)*

Not drift, and never reported: what is genuinely the repository's own (custom managers,
holds, groupings, `baseBranchPatterns`), and the items the repositories file lists
under *Config deviations* for that repository. An item that follows a narrower variant the
baseline itself offers, such as security automerge narrowed to patches, is aligned. So is
either answer to GitLab's required approvals: no rule that requires one, or a rule kept
together with `"assignAutomerge": true` (the baseline's approval row). Only the rule
without that line is a difference.

## 4. Report

One table per repository with differences: the baseline item, what the config has, what the
baseline wants, why, and what aligning costs (a line of config, a lockfile regeneration, a
new CI job). Order the repositories by the most serious difference:

1. Differences that cause failures or block PRs now, such as a missing npm bound behind an
   artifact-update failure, an update held for lack of a release timestamp
   (its updates never open, and an open digest MR never merges), or a GitLab approval rule that requires an approval while the
   config automerges without `"assignAutomerge": true`: its MRs go green and wait unseen
   (`renovate-knowledge` → *GitLab approval rules hold an automerge without telling
   anyone*). Offer both remedies and **recommend the rule at 0**: a config that automerges
   says its maintainer wants those MRs merged unattended, and the config line keeps the
   approval, so nothing would merge unattended after it. Recommend the config line only
   where the project requires a review of every change on purpose. List the MRs already
   held (`detailed_merge_status` of `not_approved`); they need one approval each after the
   rule changes. *(An audit recommended the config line for a deployments repository; the
   user had the rule set to 0, as in a service repository the week before; 2026-11-23.)*
2. Security: OSV alerts missing on GitLab, security fixes not automerging, or automerging on
   GitLab without *Pipelines must succeed*, where an MR without a pipeline merges untested.
   Where `workflow:rules` start no pipeline for docs-only pushes, the setting is still
   reachable: the cost is a lint-only pipeline for those pushes, landed before the setting
   (`renovate-knowledge` → *Docs-only pushes: a lint-only pipeline, not none and not a dummy
   job*), not a dummy job and not "cannot be turned on".
3. Noise and delay: a narrow or missing schedule, no release age.
4. The rest.

End with the repositories that match the baseline, as a count with their names, and one
question that lets the user pick what to align. When `renovate-merge` runs this skill,
return the report to it instead of asking; it asks in its own final report.

## 5. Align on request

For each repository and item the user picks, carry out the alignment the way
`renovate-onboarding` step 1 describes for an existing config, validation and dry run
included. In a shared repository the change lands as a PR/MR under the user's house rules;
one per repository, covering all items picked there.

When the user declines an item, offer to record it under *Config deviations* in the
repositories file, with the reason, so that the next audit does not report it again.
