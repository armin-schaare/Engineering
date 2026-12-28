---
name: renovate-knowledge
description: >-
  Forge-neutral reference for running Renovate from a central self-hosted runner, on GitHub
  and GitLab alike — the central-runner model (one runner owns schedule, token and host
  rules; a repository config holds only update policy), the opt-in that makes the
  repository's own config the switch, minimal configs that state only what differs from the
  defaults, security fixes bypassing major approval, indirect dependencies that get no PR
  without lock file maintenance, PRs without checks and what automerge needs, the runner
  picking the newest npm for lockfile updates unless the repository bounds it, lockfile
  conflicts resolved by keeping one side reverting merged updates, schedule vs.
  runner cadence, packageRules order, custom managers and the JSON5 escaping trap,
  validation and the local dry run, Dependency Dashboard semantics, notification mail,
  promotion branches, the personal repositories file, and the baseline every repository's
  config follows. Not invoked directly.
user-invocable: false
---

# Renovate Knowledge

Shared reference for working with Renovate, the dependency-update bot, when it runs from a
**central self-hosted runner** rather than as the hosted Mend app. `renovate-runner-setup`
builds such a runner, `renovate-onboarding` opts one repository in,
`renovate-config-audit` compares configs with the baseline, `renovate-merge`
(`agentic-dev` plugin, when installed) sweeps the pull and merge requests the runner opens,
and `rust-stack-refresh` (`rust-dev` plugin, when installed) adds its Rust specifics on top.
Everything here holds on both forges unless a section names one; facts are *verified
2026-10-24* unless they carry another date.

"PR" below means a GitHub pull request or a GitLab merge request alike.

## The central-runner model

One runner serves many repositories. It owns everything that is about **running** Renovate:

- the **schedule** (a cron in the runner's CI, not in any repository);
- the **token** (a GitHub App installation token, or a GitLab group access token);
- the **host rules** for private registries, and any other credential.

A repository's own config declares only its **update policy**: what to update, how to group
it, when to open PRs, what needs approval. It holds **no secrets**, ever. A repository that
seems to need a credential (a private registry) gets it through a host rule on the runner,
not through its config.

The consequence for diagnosis: the bot is a token on the runner, not a member of the
repository, so "why did Renovate (not) do X" is answered by reading the runner's config and
the runner's job log for that repository, as well as the repository's config.

## The opt-in: the repository's config file is the switch

Three runner settings together make a repository's own config file the on/off switch:

| Runner setting | Effect |
| --- | --- |
| `onboarding: false` | Renovate never opens an onboarding PR offering a config |
| `requireConfig: "required"` | A repository without a Renovate config is skipped (`disabled-no-config` in the log) instead of processed with defaults |
| `optimizeForDisabled: true` | The config check runs first, so a repository that has not opted in costs one API call per run |

Opting in is committing the config to the default branch; opting out is deleting it or
setting `"enabled": false` in it. No runner change is needed either way.

A **topic or label filter** on top (`autodiscoverTopics` on GitLab) is only needed where
autodiscovery would otherwise sweep a huge group the runner's token can see. On GitHub the
**app installation already limits** what the bot sees: autodiscovery returns only the
repositories the installation covers.

## The repositories file

A runner rarely serves only one person's repositories: one topic-gated GitLab runner had 163
open MRs in 28 projects, most of them other teams'. Rights over a group do not make another
team's repositories the user's to act on. So every skill that acts **across** repositories
keeps to a personal repositories file, `<user-data>/renovate/repositories.md`,
written from [`templates/repositories.md`](templates/repositories.md). Its Include and
Exclude lists make up the user's **scope**:

| List | Says | Read by |
| --- | --- | --- |
| **Include** | The repositories that are the user's | `renovate-merge`, `renovate-config-audit`; `renovate-onboarding` adds to it |
| **Exclude** | Repositories the runner serves that are not the user's. Exclude wins over Include, so `group/**` minus one team works | All three |
| **Hand-offs** | Updates in scope that a named colleague decides | `renovate-merge` |
| **Config deviations** | Baseline items a repository leaves out on purpose | `renovate-config-audit` |
| **Runners** | Each runner the user relies on: its repository, forge, reach and gate (topic, app installation) | `renovate-config-audit`, to find the opted-in repositories; `renovate-onboarding` adds a runner it onboards to |

Patterns match `group/subgroup/project` on GitLab and `owner/repo` on GitHub; `*` is one path
segment, `**` any number. The file is the authority: a skill may propose a scope from
ownership signals (`renovate-merge` → *Keep to the user's scope*), but never acts on a
repository on signals alone.

- **Where:** `<user-data>` is `user-data/` in the user's **settings checkout** when there is one: a git
  clone of `claude-config`, a repository under the user's own account, found at
  `$CLAUDE_CONFIG_CHECKOUT`, else as a working directory of the session, directly under one, or
  beside the current repository. Without a checkout, see whether the repository exists
  (`gh api "repos/$(gh api user --jq .login)/claude-config"`; an error counts as no) and, if it
  does, ask once whether to clone and use it. Leave a file changed in the checkout uncommitted
  and say so; in a cloud session, propose the change instead of making it. When the checkout
  lacks this folder but a directory below holds it, use that one and offer to move it into the
  checkout.

  Otherwise it is the user-data directory, `~/.claude/user-data` or `~/.agents/user-data`.
  The preferred one is `~/.claude/user-data` in Claude Code and Claude Desktop, and in another agent
  where `~/.claude/` is in use (five or more entries, one of them changed within the last 90
  days); otherwise `~/.agents/user-data`. Use the preferred one when it exists, and create it
  when neither exists. When only the other one exists, use that; where the directory it sits
  in is not in use, say so and ask whether to move it to the preferred one. When both hold
  this folder, ask which is current.
- **No file:** the skill that needs it proposes a scope, asks, and offers to write the file.
- **Never in a plugin directory:** an installed plugin lives in a cache that every update
  overwrites. Why it sits in the user-data directory, in a folder named after the domain:
  `claude-plugin-knowledge` → *Where skills keep the user's data*, where it applies when
  that plugin is installed.

## Configs contain only what differs from the defaults

Every line in a repository config is something the next reader has to understand. Lines
found redundant in practice:

- `automerge: false` — the default.
- `internalChecksFilter: "strict"` — the default (verified on 44.181.5); older configs copied
  it in beside `minimumReleaseAge`.
- `vulnerabilityAlerts: { ... }` restating no schedule and immediate PR creation — already
  the defaults for security updates.
- `assignees` in a repository only its sole maintainer can see — they are notified anyway.
  Where the runner serves a shared group or organization, `assignees` is not redundant: it
  routes the mail and tells a sweep whose the PR is (*The baseline*, the assignees row).
- Hand-written monorepo grouping — `config:recommended` already groups monorepos.
- A hand-written `packageRule` for major-update approval — that is one preset,
  `:approveMajorUpdates`.

So the **minimal repository config** is:

```json5
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": ["config:recommended", ":approveMajorUpdates"],
  "timezone": "Europe/Berlin",
  "schedule": ["* 0-7 * * 1"],
  "prHourlyLimit": 0,
  "minimumReleaseAge": "3 days",
}
```

`config:recommended` turns on the Dependency Dashboard and monorepo grouping, among other
defaults; the `schedule` limits ordinary PRs to Monday morning, Berlin time, and
`prHourlyLimit: 0` (no limit) lets the first run in that window open all of them at once
(*Schedule vs. runner cadence*);
`:approveMajorUpdates` puts every major update on the dashboard behind a checkbox instead of
opening a PR. `minimumReleaseAge` holds back releases younger than three days, the window in
which a broken or compromised release is usually yanked or fixed. Without it Renovate
proposed versions only hours old; a bunny CLI release that crashed every
deploy was replaced within days. Its two companions need no line: `internalChecksFilter`
already defaults to `"strict"`, so no branch is created before the age is reached, and the
default `vulnerabilityAlerts` sets `minimumReleaseAge: null`, so security fixes are not held.

**A source without release timestamps is held forever.** The age needs each release's
timestamp, and `minimumReleaseAgeBehaviour` defaults to `"timestamp-required"`: an update
whose datasource reports none stays pending on every run, without a warning. Git-index Cargo
registries (ktra) and `deb` repositories report none; crates.io, npmjs and Docker Hub do.
Neither do several container registries: a Nexus Docker registry, quay.io, the GitLab
registry, and ghcr.io for some images (Zitadel's, and Renovate's own `ghcr.io/renovatebot/renovate`,
whose updates a runner tracking it never receives; track `renovate/renovate` on Docker Hub
instead, `renovate-runner-setup` → *5. The workflow and the configs*). Docker Hub itself has the
dates, but only while its tag listing succeeds: anonymously it answers 403 from page 11 on, and
an image with more tags than that falls back to the registry API, which has none, unless the
runner sets `dockerMaxPages: 10`. Nor does a **digest update**, a new digest
under an unchanged tag, even on Docker Hub, whose timestamp belongs to the tag's version and
not to the digest; its MR opens and then keeps a pending `renovate/stability-days` status, as
lock file maintenance does (below). The runner's debug log (the `LOG_FILE` artifact,
`renovate-runner-setup` → *The debug log*; never its `info` console) names every such dependency:
`Marking N release(s) as pending, as they do not have a releaseTimestamp`; grep it per
repository rather than waiting for an update that never comes. *(Three repositories,
2026-11-30: a node digest MR stuck for hours, and the
Nexus images a host rule had just made visible, held since the week before.)* A
**replacement update** (one package superseded by another, `@tsconfig/node24` by
`@tsconfig/node26`) has none either, although both packages come from npmjs. In the dry
run's `"packageFiles with updates"`, such a dependency has no `currentVersionTimestamp`.

Two remedies exist, and they differ in **what decides** that the age is skipped:

| | `timestamp-optional` (recommended) | Exemption by source |
| --- | --- | --- |
| Config | One top-level line: `"minimumReleaseAgeBehaviour": "timestamp-optional"` | One `packageRules` entry per source, with `"minimumReleaseAge": null` |
| Decided | Per **release**, by Renovate: a release with a timestamp waits its age, one without passes | Per **dependency**, by the config's author: everything a rule matches skips the age, dated releases included |
| A source nobody listed | Passes | Held forever, without a warning, until someone reads the debug log |
| A source that dates only some releases (ghcr.io) | The dated ones keep their age | All of them lose it |
| Updates that have no source to match (replacement, digest) | Covered | Each needs a rule of its own by update type |
| Rule order | None | Must come after every rule that sets an age, or that rule sets it again (*`packageRules` order*) |
| Upkeep | None | A new rule for each new registry |

**Prefer `timestamp-optional`.** Both remedies give up the age for exactly the releases that
have no date, since nothing can age an undated release. They differ in the failure
that is left. A source missing from the rules is held **silently and forever**: no MR, no
dashboard line, and security aside nothing ever arrives. Under `timestamp-optional` the
remaining failure is a timestamp lookup that fails for a release that does have a date; that
release then arrives up to three days early, as an MR that still has to pass its checks. The first failure hides updates, the second shows one too soon. The known
case of the second, Docker Hub's tag listing, is closed by the runner's `dockerMaxPages: 10`
(above). `timestamp-optional` also keeps the age wherever a date exists, which a rule by
source cannot. One thing neither gives: a longer age set for one package (a week for `uv`)
does not hold its undated source (the `ghcr.io/astral-sh/uv` image).

```json5
"minimumReleaseAge": "3 days",
// Digest and replacement updates, and registries such as ghcr.io, report no release date,
// which by default holds their updates forever; they pass without the wait instead.
"minimumReleaseAgeBehaviour": "timestamp-optional",
```

The debug log tells the two states apart: `Marking N release(s) as pending, as they do not
have a releaseTimestamp` before, and `N release(s) did not have a releaseTimestamp, but as
we're running with minimumReleaseAgeBehaviour=timestamp-optional, proceeding` after. *(Renovate 45.4.0, 2026-12-03: four repositories of one runner carry the line; in
the two that had it since 2026-11-30, nothing was pending for a missing timestamp any more.)*

An **exemption by source** stays an accepted, narrower variant, for a repository that wants
an undated release from an unknown source held rather than let through, and accepts reading
the runner's log for new ones. Write it by source rather than by name, so a crate added
later is covered too:

```json5
{ "matchRegistryUrls": ["https://gitlab.com/<group>/<cargo-index>"], "minimumReleaseAge": null }
```

A container image's source is the registry prefix of its name, and a digest or replacement
update is matched by its update type:

```json5
{ "matchPackageNames": ["registry.example.com/**", "quay.io/**"], "minimumReleaseAge": null },
{ "matchUpdateTypes": ["digest", "replacement"], "minimumReleaseAge": null }
```

Seen in a Rust service: with the age set and no exemption, a dry run kept a
private-registry crate's update at `pendingChecks: true`; with it, the update went through.
A private Cargo git registry needs `allowCustomCrateGitRegistries=true`, a global option, to
be read at all: on the runner (`renovate-runner-setup` → *Private Cargo registries*) and in a
local dry run. Without it the exemption above never comes into play, because every lookup of
the registry's crates fails first.

**Lock file maintenance under a release age stays pending.** A lock file maintenance update
is not a release and has no timestamp, so the rule above holds it forever too. Its branch is
created anyway, since `internalChecksFilter` only stops branch *creation* for updates whose
age is known to be short, and its MR carries a `renovate/stability-days` status that stays
pending, which keeps the pipeline *running*; with *Pipelines must succeed* on, the MR can
never merge. Renovate 44 exempts lock file maintenance only for a package manager that
enforces a release age itself, and none of npm, Cargo and the others used here does. So
every config that sets both needs the age switched off in the lock file maintenance block,
which the validator accepts:

```json5
"lockFileMaintenance": { "enabled": true, "schedule": ["* 0-7 * * 1"], "minimumReleaseAge": null },
```

That loses nothing: the direct dependencies the lockfile re-resolves keep their own age
through their own PRs, and only indirect ones move without it. A branch created before the
fix keeps its stale pending status on its head commit, since Renovate sets no status at all
once no age applies; have Renovate recreate it. Seen on three projects of one runner
*(2026-11-09, Renovate 44.222.5; source: `computeInternalChecksStatus` and
`checkUpgradeMinimumReleaseAge` in `lib/workers/repository/update/branch/status-checks.ts`)*.

On **GitLab** add `"osvVulnerabilityAlerts": true` (*Security fixes bypass major approval*):
the forge hands Renovate no alerts, so without it a security fix waits for Monday like any
other update. On both forges add `"vulnerabilityAlerts": { "automerge": true }`, so a
security fix also does not wait for someone to merge it (same section for what that
entails).

Add only what genuinely differs: a custom manager (below), a hold with a
comment naming the issue that lifts it, a grouping the defaults do not make,
`lockFileMaintenance` where a lockfile carries indirect dependencies (below).

## The baseline

What every repository on the runner has, so that they all behave alike: a config, a few
things beside it, and some forge settings. A repository is brought to the baseline when it
is onboarded and held against it from then on, since the baseline keeps moving: a new
default, a schedule fix, a rule that an incident proved necessary.

**Not part of it, and never a difference:** what is genuinely the repository's own (custom
managers, holds, groupings, `baseBranchPatterns`), a narrower variant the baseline itself
offers (security automerge narrowed to patches; either answer to GitLab's required
approvals; either remedy for updates without a release timestamp), and what the repositories file records under *Config deviations*.

### The config

[`templates/renovate.json5`](templates/renovate.json5) is the baseline config, with the
reason for each line in its comments. Renovate also reads `renovate.json`,
`.github/renovate.json5`, `.gitlab/renovate.json` and a `renovate` key in `package.json`;
a repository uses one. Item by item:

- `timezone` is `"Europe/Berlin"`, `schedule` is `["* 0-7 * * 1"]` (Monday 00:00–08:00) and
  `prHourlyLimit` is `0`. The week's PRs then arrive in one batch on Monday morning, and no
  new one opens while the batch is being merged. The window must hold at least two of the
  runner's runs, so one failed run does not skip the week; widen its end, never its start, for
  a runner that starts late (*Schedule vs. runner cadence*: a
  GitHub-scheduled runner needs `["* 0-9 * * 1"]`). `prHourlyLimit: 0` means no limit:
  Renovate's default of 2 new PRs per hour lets each run open only 2 per repository, so with
  an all-day window the batch trickled in over every run of the day, two mails per PR each
  time (2026-11-09). **No schedule at all** lets the runner re-propose updates on each run: in
  one project, a runner firing every three hours rebased and re-ran the grouped MR several times a
  day. The schedule gates **new** branches only. A PR still open after the window keeps being
  rebased on later runs, since `updateNotScheduled` defaults to `true`; leave that default, so
  conflicts and failed checks can be fixed during the week; merging or closing on Monday
  keeps the week quiet.
- `prConcurrentLimit` is not set: Renovate's default of 10 applies. A lower cap, like
  `prHourlyLimit` at its default, holds part of each week's updates back to the next window,
  where the next week's updates queue behind them; a higher one keeps one PR per update and
  multiplies the pipelines. Where a Monday brings more than 10 PRs, group the non-major
  updates instead (*The week-after-week pile-up*, which has the
  rules). Remove an inherited cap in either direction, and say why in the PR. Never propose a
  number for it.
- `lockFileMaintenance.schedule`, where lock file maintenance is on, is the same, and the
  block sets `"minimumReleaseAge": null` and, where PRs carry checks, `"automerge": true`
  (the lockfile row below).
- `minimumReleaseAge: "3 days"` is set, and `osvVulnerabilityAlerts: true` on GitLab. No
  update is held for lack of a release timestamp: digest and replacement updates, private
  registries (ktra, a Nexus Docker registry, the GitLab registry), quay.io, `deb`
  repositories and others report none, and stay pending forever without a warning. Either
  remedy meets this item: `"minimumReleaseAgeBehaviour": "timestamp-optional"`, the one to
  recommend, or an exemption by source in `packageRules` (`"minimumReleaseAge": null`) for
  every such source (*A source without release timestamps is held forever*, which compares
  them). A repository with neither differs only once the runner's log names a dependency of
  its own in a `do not have a releaseTimestamp` line.
- `vulnerabilityAlerts: { automerge: true }` is set, unless narrowed to patches (the deploy-only
  row below). It takes effect only where PRs carry checks and the runner may merge
  (`renovate-runner-setup`: a Maintainer token on GitLab, `platformAutomerge: false` on a
  GitHub runner serving free private repositories).
  On GitLab it is safe only with *Pipelines must succeed* on the project (the `automerge`
  row below); check it with `glab api "projects/<url-encoded path>" | jq
  '{only_allow_merge_if_pipeline_succeeds, allow_merge_on_skipped_pipeline}'`.
- In a repository with a `.pre-commit-config.yaml` (prek or pre-commit),
  `"pre-commit": { "enabled": true }` is set. Renovate's
  pre-commit manager is off by default, even under `config:recommended`, so without it the
  hook revisions never move, while the hook skills leave them to Renovate wherever it serves
  the repository. A local dry run found no `pre-commit` dependencies until the line was added
  (2026-12-06). Delete the template line elsewhere; husky and lefthook take their tools from
  the package manager, which Renovate already updates.
- In an npm repository, `engines.npm` bounds npm below the breaking major and the template's
  `engines` rule keeps Renovate from widening it (the `package.json` row below).
- `:approveMajorUpdates` instead of a hand-written major-approval rule, and no line that
  restates a default (`:dependencyDashboard` beside `config:recommended`,
  `internalChecksFilter: "strict"`).

### What a repository needs beside its config

The config opts the repository in; whether Renovate's PRs are then **safe to merge and
complete** depends on the repository. Each finding is a line of config, a file in the
repository or a forge setting, and its maintainer decides on each one.

| Look at | Finding | Recommend |
| --- | --- | --- |
| A lockfile (`package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `Cargo.lock`, `poetry.lock`, `uv.lock`, `go.sum`…) | Indirect dependencies exist that Renovate will never bump on its own (*Indirect dependencies get no PRs*) | `"lockFileMaintenance": { "enabled": true, "schedule": ["* 0-7 * * 1"], "minimumReleaseAge": null, "automerge": true }`, with a comment saying why. The `schedule` is needed: lock file maintenance has its own default window, "before 4am on Monday", which a late runner misses. The `minimumReleaseAge: null` is needed because the baseline's release age would otherwise keep every lock file maintenance MR pending forever (*Lock file maintenance under a release age stays pending*). The `automerge` is there because nobody reviews a lockfile diff by reading it; its checks are its review (*A PR without checks has passed nothing*). Keep it only where PRs carry checks: on GitLab with *Pipelines must succeed* on (the `automerge` row), on GitHub once a PR check exists; until then leave it out and say why. Skip it for a library that ships no lockfile, or where a lockfile is deliberately absent. |
| A `pnpm-lock.yaml` or `package-lock.json` | Every update PR rewrites the lockfile, so merging one puts the others in conflict, and a conflict resolved by keeping one side silently reverts the updates merged in between. Nothing fails, since the older versions satisfy the manifest's ranges (*A lockfile conflict resolved by keeping one side reverts merged updates*) | A `lint:lockfile` PR check: [`templates/check-lockfile-downgrades.mjs`](templates/check-lockfile-downgrades.mjs) as `scripts/check-lockfile-downgrades.mjs`, run by [`templates/lint-lockfile.gitlab-ci.yml`](templates/lint-lockfile.gitlab-ci.yml) or [`templates/lint-lockfile.github-workflow.yml`](templates/lint-lockfile.github-workflow.yml). Before proposing it, replay the script over the repository's own history and report what it finds, which is the evidence for it and shows whether a revert already happened: `for c in $(git log --first-parent --format=%h origin/<base> -- <lockfile>); do node <template> $c^1 --head $c; done`. Set the base branch where feature branches do not start from the default one, and add one `--lockfile` per lockfile where there is more than one (a directory with its own `pnpm-workspace.yaml` has its own). Fit the job to the pipeline: it needs git, which `-slim` and `-alpine` Node images lack, and nothing from the install, so give it its own full `node` image and clear an inherited default `before_script` and `cache`; follow the pipeline's own trigger rules (MR pipelines only, branch pipelines, a docs-only skip) rather than the template's, but keep the GitLab job's run on pushes to the base branch, which is the only place a lockfile broken by GitLab's own merge shows (that section's last point). Rewrite the template's header comment to point at the repository's README section instead of at `renovate-knowledge`, which the repository's readers do not have, and where the repository's linter covers `scripts/`, fix the script to its style (`eslint --fix`). Where an unused-file check runs (knip, for one), register the script as an entry, since only CI calls it. Add the procedure that goes with it to the README's contributing section: on a lockfile conflict, take the base branch's lockfile and regenerate it, with the package manager's command from the `renovate-knowledge` section, and never keep one side. Other lockfiles (`yarn.lock`, `Cargo.lock`, `uv.lock`, `poetry.lock`) have no check yet; recommend the README procedure alone and say so. The check is a PR check of its own, so it does not wait for the one the next row recommends. |
| CI triggers: `.github/workflows/*.yml` `on:`, or `.gitlab-ci.yml` `rules`/`workflow:rules` | Nothing runs on `pull_request` / `merge_request_event`: PRs will carry no checks (*A PR without checks has passed nothing*) | A PR-check workflow or job that runs the deploy pipeline's verification steps (install, checks, tests, build) and nothing that publishes. Copy the steps from the existing pipeline; do not invent new ones. |
| The same, where PR checks do exist | They run lint only, or skip the build | Note that a passing check will not prove that a dependency bump builds. Suggest adding the build, without making it a precondition. |
| Versions used only by deploy or publish jobs: a CLI installed in a deploy job, a deploy action's `cli_version` | No PR check runs them, so the deploy or publish after the merge is their first run (*Dependencies only deploy or publish jobs run*) | A `packageRules` entry for each with a `prBodyNotes` line saying which job tests it after the merge and that a failure means revert, plus `"automerge": false` placed after any automerge rule. That rule does not hold for a **security** fix while the baseline's `vulnerabilityAlerts: { automerge: true }` is on, since Renovate forces it over every `packageRules` entry, so also propose one of: a PR check that runs the version (the CLI's `--version`, or the deploy step as a dry run), which keeps the baseline; or the narrower strategy in *Security fixes bypass major approval* (automerge patches only, with this rule able to exempt the version). Where the deploy tool skips unchanged content, check that the pipeline writes the version into the build output, or a version-only change deploys nothing. |
| Who else the runner serves: a shared GitLab group, or a GitHub organization with several teams | Renovate's PRs arrive unassigned. Their mail reaches no one in particular, and nothing on a PR says whose it is, which leaves a sweep across the runner's PRs guessing (`renovate-merge` → *Keep to the user's scope*) | `"assignees"` with the maintainers' forge usernames. Look each username up among the project's members (GitLab `projects/<id>/members/all?query=<name>`, GitHub `repos/<owner>/<repo>/collaborators`), never with a global user search by name. The forge assigns only users with access, so a non-member goes unassigned without the PR saying so, and a name search finds namesakes: "Florian Anthony" returned `florian-anthony`, an outsider, while the maintainer is `florian.antony`. Skip this on a repository only its sole maintainer can see. |
| `automerge`, and on GitLab the project's *Pipelines must succeed* (`only_allow_merge_if_pipeline_succeeds`) | On GitHub, automerge is only meaningful once PR checks exist, and the baseline's security automerge is inert until then. On GitLab it is **not** inert: Renovate hands the merge to GitLab when it opens the MR, and GitLab merges an MR without a pipeline at once unless *Pipelines must succeed* is on (*A PR without checks has passed nothing*) | On GitLab, turn *Pipelines must succeed* on when the repository is onboarded, with the user's consent, since it gates every MR in the project: a `PUT` on `projects/<url-encoded path>` with the JSON body `{"only_allow_merge_if_pipeline_succeeds": true}` (`gitlab-knowledge` → *Sending a body*), read back afterwards, and leave `allow_merge_on_skipped_pipeline` off. It also blocks every MR that gets **no pipeline at all**, so where `workflow:rules` skip docs-only pushes, give those pushes a lint-only pipeline (*Docs-only pushes: a lint-only pipeline, not none and not a dummy job*), never a dummy job and never a full pipeline, and turn the setting on after that change has merged. Where the user keeps the setting off, drop the security automerge from the config and record that under *Config deviations* (*The repositories file*). Beyond the baseline's security fixes and lock file maintenance, mention automerge for patches as a later option, not as part of the baseline. Do not set `ignoreTests`. Where 0.x minors are to stay manual (they are breaking under semver), match the version **as the manifest writes it**: `"matchCurrentVersion": "!/^0/"` works for Cargo's bare `0.23`, but an npm range reads `^0.5.0`, which that regex never matches, so every 0.x minor would automerge. For npm use `"!/^[~^]?0\\./"`. |
| On GitLab, the project's approval rules: `glab api "projects/<url-encoded path>/approval_rules"` (a 404 or an empty list means none) | A rule that covers the default branch has `approvals_required` of 1 or more. Every automerging MR then goes green and waits for an approval nobody is asked for, since Renovate leaves automerging MRs unassigned and they mail no one (*GitLab approval rules hold an automerge without telling anyone*) | Put both ways to the user and let them choose; neither is the default. **Unattended:** set the rule to 0 required approvals (`PUT projects/<path>/approval_rules/<id>` with `approvals_required: 0`, with the user's consent, since it lifts the requirement for every MR in the project, and read back). **Approved:** keep the rule and add `"assignAutomerge": true` to the config, with a comment saying that the project requires approvals; every Renovate MR then mails its assignees and merges once one of them approves, and nothing merges unattended, security fixes included. This needs `"assignees"` (the row above) even on a repository with a sole maintainer. Never leave required approvals without `assignAutomerge`. |
| `package.json` with an npm lockfile but no `engines.npm` or `packageManager` | Renovate updates the lockfile with the newest npm, not the one CI uses; npm 12 already breaks every Tailwind update in a Tailwind 4 repository (*The runner picks the package manager that writes the lockfile*) | `"npm": ">=<CI's npm major> <12"` under `engines` in `package.json`, with the lockfile's root entry regenerated to match, and the template's `engines` rule kept. Read CI's npm from its Node image (`node:22` bundles npm 10). Delete the template rule in a repository without `package.json`. |
| Versions pinned twice (a toolchain image tag beside the library of the same name, such as Playwright) | Both copies will drift apart, because Renovate bumps them independently | A `customManagers` entry that ties them together (*Custom managers*), with the built-in manager disabled for that one image |

### Forge settings

| Setting | Baseline | Why |
| --- | --- | --- |
| GitHub: Dependabot alerts | On | Renovate learns about vulnerabilities on GitHub only from them, and they are off by default on private repositories |
| GitHub: Dependabot security updates | Off | With Dependabot's own PRs on, every fix arrives twice |
| Delete the source branch on merge (GitHub `delete_branch_on_merge`, GitLab `remove_source_branch_after_merge`) | On | Renovate removes only branches it merged itself; two repositories with the setting off had collected 14 merged branches within a week (2026-11-16) |
| GitLab: the topic the runner gates on | Set | A missing topic skips the project as silently as a missing config (*The opt-in*) |
| GitLab: *Pipelines must succeed*, and the approval rules | As the `automerge` and approval rows above say | |

How each is read and set is `renovate-onboarding`'s, steps 4 to 6.

## Security fixes bypass major approval

`vulnerabilityAlerts` defaults to `dependencyDashboardApproval: false` and no schedule. So a
vulnerability whose fix needs a **major** bump does not wait on the dashboard with the other
majors: it arrives as an ordinary PR, on the next run, outside the weekly window. Example:
a zod advisory fixed only in zod 4 opened a zod 3 → 4 PR in a repository whose policy holds
every other major behind approval.

Two things follow. A major PR from a repository with `:approveMajorUpdates` is a security fix
until shown otherwise, so read it as one. And the PR is a breaking upgrade that nobody
scheduled, so judge it as a major, not as a routine security patch.

**With `vulnerabilityAlerts: { automerge: true }`** (the onboarding baseline), such a major
merges on its own once its checks pass, and no `packageRules` entry can stop it: Renovate
appends one rule per vulnerability after the repository's own rules and applies the
`vulnerabilityAlerts` object through that rule's `force`, so it overrides every earlier
setting (source: `lib/workers/repository/process/vulnerabilities.ts` for OSV,
`init/vulnerability.ts` for GitHub alerts). The PR checks are the only guard (on GitLab only
with *Pipelines must succeed* on; *A PR without checks has passed nothing*), so a fix
lands the day its advisory is known as long as they cover what it changes. Where they do
not, such as a version only a deploy job runs, fix the gap rather than accept it:

- **Add a check** that exercises the dependency in the PR pipeline (the CLI's `--version`,
  the deploy step as a dry run). The baseline then stays as it is.
- **Or narrow the automerge to patches.** Leave `automerge` out of `vulnerabilityAlerts`
  and set it in `packageRules` instead, where later rules can still exempt a dependency:

  ```json5
  { "matchUpdateTypes": ["patch"], "automerge": true },
  // after it: the exemptions, e.g. a deploy-only version with "automerge": false
  ```

  The forced object then carries no `automerge`, so the ordinary rules decide. A security
  patch merges the day it arrives, and security minors and majors wait for review. The
  rule also automerges ordinary patches, within the schedule. *(From the source; not yet
  observed on a security fix.)*

Renovate's own docs warn that a wrong advisory can make a fix flap; check automerged
`[SECURITY]` commits after the fact (`renovate-merge`).

Renovate learns about vulnerabilities from the forge: on GitHub only from **Dependabot
alerts**, which are off by default on private repositories (`renovate-onboarding` turns them
on). GitLab has no such alerts; there Renovate raises security fixes only with
`osvVulnerabilityAlerts: true`, which reads OSV's database and is off by default.

## Indirect dependencies get no PRs, not even for security

Renovate updates what a manifest declares. A package that exists only in the lockfile,
pulled in by a direct dependency, has no line to bump, so Renovate opens no PR for it,
**security alert or not**: it reads the alert, finds no dependency it manages, and moves on.
GitHub keeps reporting the alert while the Dependency Dashboard shows nothing pending. Seen in
one website: three high-severity alerts (nanoid and source-map-js via postcss, js-yaml 3
via gray-matter) remained after every Renovate PR had been merged.

The fix is usually inside the parent's declared range, so only re-resolving the lockfile
picks it up. That is **`lockFileMaintenance`**, off in `config:recommended`: a PR that
regenerates the whole lockfile, by default "before 4am on Monday". That default is its own
`schedule`, not the repository's, so it misses a late runner just as `schedule:weekly` does;
set it to the repository's, switch off the release age, which would hold it forever
(*Lock file maintenance under a release age stays pending*), and let it merge itself once its
checks pass (below):
`"lockFileMaintenance": { "enabled": true, "schedule": ["* 0-7 * * 1"], "minimumReleaseAge": null, "automerge": true }`. It is not a security
feature, so a fix waits up to a week, but no indirect dependency is left behind
indefinitely. `transitiveRemediation`, which looks like the targeted fix, is limited to old
npm lockfile formats; do not rely on it. GitHub's own Dependabot security updates do remediate
indirect dependencies, but they put a second bot on the repository and duplicate Renovate's
direct-dependency fixes.

A lockfile-maintenance PR cannot be reviewed by reading it, since its diff is hundreds of
resolved-version lines. Its review is a build, which is the case for a PR check (next
section).

## A PR without checks has passed nothing

Many repositories run CI only on push to their branches, typically because the pipeline is
a deploy. Their PRs then carry **no checks at all**, and the forge shows that as nothing to
worry about. For a Renovate PR it means that the first build of the update is the deploy that
follows the merge. Seen in one website: a zod 3 → 4 security PR, with no checks, would have
broken both publish workflows, through a plain-JavaScript script that `tsc` never reads.

The remedy is a check that runs on PRs/MRs: the deploy pipeline's verification steps
(install, checks, build), without the deploy. On GitHub that is a workflow on
`pull_request`. Renovate's PRs trigger it, because they come from a GitHub App token, and only
`GITHUB_TOKEN` is barred from starting workflows. On GitLab it is a job with
`rules: [{ if: $CI_PIPELINE_SOURCE == "merge_request_event" }]`.

A PR check is also what **`automerge`** waits for: Renovate merges only on green checks, and
without any checks it leaves the PR open unless `ignoreTests` is set, which would merge
untested. **GitLab differs**: with `platformAutomerge` at its default, Renovate hands the
merge to GitLab when it opens the MR, waiting at most about 14 seconds for a pipeline to
appear and then setting *merge when pipeline succeeds* regardless (source:
`tryPrAutomerge` in `lib/modules/platform/gitlab/index.ts`). An MR that has no pipeline then
merges at once, untested, unless the project has *Pipelines must succeed* on
(`only_allow_merge_if_pipeline_succeeds`), so on GitLab that setting is part of any
automerge, the baseline's security automerge included. Derived from the source; not yet
observed on a real MR.

So automerge is something to consider once checks exist, not before, and even then
only for the low-risk kinds. **Lock file maintenance** is the clearest case and belongs in
the baseline wherever its PRs carry checks (on GitLab, *Pipelines must succeed* on): its diff
cannot be reviewed by reading it, so the checks are its whole review, and a manual merge adds
only delay. On 2026-11-09 three green lock file maintenance MRs sat waiting for a human
while the one repository with lock file automerge needed none. Patches are the
next candidate, as a later step. Merging into an integration branch still leaves promotion
to the maintainer.

### GitLab approval rules hold an automerge without telling anyone

A GitLab project that requires approvals (*Settings → Merge requests → Merge request
approvals*, an approval rule with one or more required approvals; Premium and up) applies
that to Renovate's MRs too: a rule cannot exempt an author. Renovate still opens the MR and
sets auto-merge, the pipeline goes green, and the MR then waits for an approval that nobody
knows is wanted, because Renovate leaves an automerging MR unassigned (`assignAutomerge`
defaults to `false`) and an unassigned MR mails no one. The MR looks ready in every list;
only its `detailed_merge_status` says `not_approved`. Seen on a
security fix that sat green for three days after an "All Members" rule had gone from 0 to 1
required approvals; the automerged MRs of the week before had merged within hours
*(2026-11-21)*.

So automerge and required approvals have to be decided together. Both answers are
legitimate, but they are not equivalent: only the first keeps the automerge the config asks
for, so it is the one to recommend for a repository whose config automerges. The second
turns every automerge into a merge on approval, and fits only a project that wants a
person to see every change:

- **Unattended merges.** No rule that covers the target branch requires an approval (the
  default "All Members" rule at 0). Checks are then the whole review of an automerged MR,
  which is what the baseline assumes, and of everyone else's MRs too as far as GitLab
  enforces it.
- **Required approvals.** Keep the rule and add `"assignAutomerge": true` to the config.
  Every Renovate MR is then assigned and mails its assignees, the automerging ones included.
  The approval is the whole act: auto-merge is already set, so GitLab merges once the
  approval is in and the pipeline is green. Nothing merges unattended any more, security
  fixes included. With *Remove all approvals when commits are added* on
  (`reset_approvals_on_push`, the default), a rebase by Renovate takes the approval away
  again, so approve when the pipeline is green rather than ahead of it *(observed on
  an infrastructure repository's MR: approved while in conflict, rebased by Renovate half an hour
  later, and unapproved again; 2026-11-23)*.

Neither is the config's to fix alone: required approvals without `assignAutomerge` is the
one combination that fails, and it fails silently. Read the rules with
`glab api "projects/<url-encoded path>/approval_rules"` (`approvals_required` per rule, and
its `protected_branches`). A held MR keeps its auto-merge, which completes within a minute
of an approval. Lowering the rule to 0 does not release it by itself: an MR that is already
open keeps the requirement it was created with, so approve the held ones once after
changing the rule (`glab api "projects/<path>/merge_requests/<iid>/approval_state"` shows
what the MR still asks for). The MR above still read
`approvals_required: 1` three minutes after the project rule had gone to 0, and merged
20 seconds after an approval *(2026-11-23)*.

### Docs-only pushes: a lint-only pipeline, not none and not a dummy job

*Pipelines must succeed* blocks every MR that gets **no pipeline**, and a project whose
`workflow:rules` start no pipeline for a docs-only push (`changes:` over a list of code paths)
has exactly those MRs. That is no reason to keep the setting off, and the fix is neither to
drop the `changes:` filter (a full pipeline for a typo fix) nor a dummy job that only exits 0
(a green check that proves nothing). Give the docs-only push a pipeline that runs one job
which checks what such a push changes: the formatter or linter, which also covers Markdown,
YAML and JSON. Shipped in a Rust service (`check:format`) and ported to a TypeScript
application (`lint`):

```yaml
.code-changes: &code-changes   # GitLab `changes:` matches only positively, hence an allowlist
  - "src/**/*"
  - package.json
  - .gitlab-ci.yml
  # …every top-level code, build, test and deploy path; a path missing here gets lint only

workflow:
  rules:
    # Integration branches: full pipeline when the push changes code (compared with the
    # branch's previous state, GitLab's default).
    - if: $CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH =~ /^(develop|main)$/
      changes: *code-changes
    # Feature branches: compare with the integration branch, not with the previous push, so a
    # docs-only push cannot put a green lint-only pipeline on a head whose code never passed.
    - if: $CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH && $CI_COMMIT_BRANCH !~ /^(develop|main)$/
      changes: { paths: *code-changes, compare_to: refs/heads/develop }
    # Any other push: docs only.
    - if: $CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH
      variables: { DOCS_ONLY: "true" }
    # …the project's rules for tags, web/API/schedule and merge trains stay as they are

.docs-only-skip:
  rules:
    - if: $DOCS_ONLY == "true"
      when: never
```

Every job except the lint job puts `- !reference [.docs-only-skip, rules]` first in its
`rules` (directly, or through the hidden job it extends). Two traps: a job with
`inherit: variables: false` cannot see `DOCS_ONLY`, so it must list it under
`inherit: variables:`; and the MR that introduces the pattern changes `.gitlab-ci.yml`, so it
runs in full and the lint-only path is first seen on the next docs-only MR. Turn *Pipelines
must succeed* on once that MR has merged, not before. The example runs branch pipelines only;
in a project with MR pipelines (`merge_request_event`), use
`compare_to: refs/heads/$CI_MERGE_REQUEST_TARGET_BRANCH_NAME` or GitLab's default MR diff
instead.

## Dependencies only deploy or publish jobs run

Some versions are used by deploy or publish jobs alone: a CLI installed in a deploy job, a
deploy action's `cli_version`, a publish tool. The PR's checks never run them, so a green PR
proves nothing about such an update, however complete its checks are otherwise. The first
run of the new version is the deploy or publish after the merge.

That is acceptable when a failed run publishes nothing, and it calls for three things:

- **Keep it out of automerge.** Where an automerge rule exists, add a `packageRules` entry
  for the package with `"automerge": false`, placed **after** that rule (*`packageRules`
  order*). Without any automerge rule, `false` is already the default and the entry needs
  only the next point.
- **Say in the PR how to verify it**, with `prBodyNotes` on the same entry: which job runs the
  new version after the merge, what failure looks like, and that the remedy is a revert.
  Whoever merges is then told at the moment it matters, not by a skill they may not have
  loaded.
- **Make sure the job after the merge actually runs the new version.** Some deploy tools
  skip unchanged content, so a commit that only changes their version uploads nothing and
  tests nothing. There the pipeline has to write the version into the build output, so that
  every version change changes the build. Worked example: the bunny CLI
  (`bunny-knowledge` → *The CLI*, `sovereign-deploy` plugin).

## The runner picks the package manager that writes the lockfile

Renovate regenerates a lockfile with a package manager it installs itself, not with the one
CI uses. It takes the **newest** version the repository allows: `engines.npm` or
`packageManager` in `package.json` where present, and otherwise only what the lockfile
implies (`>=7` for an npm `lockfileVersion: 3`). A repository that pins nothing therefore
gets each new npm major on Renovate's side first, while CI stays on the npm its Node image
bundles. The runner's debug log names the version: `"toolName":"npm"` … `"resolvedVersion"`.

When the newest major breaks the update, Renovate drops the lockfile, opens the PR with the
manifest change alone and reports an artifact-update problem (`renovate-merge` → §2). The PR
then fails `npm ci` in CI.

Known case, npm 12 (seen with 12.2.2 on 2026-11-07): its default `allow-remote=none` refuses
the lockfile entry of `@tailwindcss/oxide-wasm32-wasi`, `EALLOWREMOTE` … `Refusing to fetch
"https://registry.npmjs.org/…"`, because the entry carries `bundleDependencies`, although the
URL is the plain registry. npm refuses only when the update has to fetch that package again:
a Tailwind bump, or an update that moves it in the tree (astro 6 → 7 on one site).
An update that leaves it in place passes with npm 12; astro 7.3.2 → 7.3.3 on another site,
in the same runner run, did. So a green Renovate PR in such a repository proves nothing.
**Every Tailwind 4 repository without an npm bound fails on its next Tailwind update**,
lock file maintenance included, since that refreshes Tailwind within a caret range.

The remedy is a bound in `package.json` that covers the npm CI uses and excludes the
breaking major, plus a rule that stops Renovate from widening it (*The baseline*, the
`package.json` row):

```json
"engines": { "node": ">=22.12.0", "npm": ">=10 <12" }
```

```json5
{
  // engines.npm is also the npm Renovate updates the lockfile with (renovate-knowledge →
  // The runner picks the package manager that writes the lockfile). Raise it by hand once
  // npm 12 is safe.
  "matchDepTypes": ["engines"],
  "matchPackageNames": ["npm"],
  "enabled": false,
}
```

Lift the bound once a newer npm accepts the entry: `npx npm@<version> install
--package-lock-only --ignore-scripts` against a manifest bump must succeed without
`--allow-remote=all`.

## A lockfile conflict resolved by keeping one side reverts merged updates

Every update PR rewrites the same lockfile, so merging one puts its siblings in conflict. A
person who resolves that conflict by keeping the branch's lockfile, in a rebase or in a merge
of the base branch, takes back every update merged into the base since the branch was created.
**Nothing fails**: the older versions still satisfy the manifest's ranges, so install, build
and tests pass, and the PR looks like the one-line update its title names. This holds for
every package manager with a lockfile, not only for pnpm.

In one web components library it happened five times on 2026-04-27/28 (typescript-eslint 8.59.1,
Vue 3.5.33 and postcss among the losses) and again on 2026-11-16, when merging a
config-alignment branch took prettier, sass and vite back; each time, only a later update or
lock file maintenance restored the versions. The commits gave it away: authored by Renovate,
committed by a person.

**Renovate settings do not prevent it.** Renovate already rebases a conflicted branch on its
next run (the `rebaseWhen` default, `conflicted` on GitLab), and it stops rebasing a branch
once anyone else has pushed to it, so a person who resolves the conflict first is beyond its
reach. `rebaseWhen: "behind-base-branch"` only adds rebases of branches that do not conflict,
which a merge cannot get wrong, at the price of a pipeline per open PR on every merge.
Requiring branches to be up to date (*semi-linear history* on GitLab) does not help either: the
reverting branches had been rebased.

What does:

- **Resolve by regenerating, never by picking a side.** Take the base branch's lockfile and let
  the package manager re-resolve the branch's manifest on top of it, then continue the merge or
  rebase. The re-resolution keeps what the base has and changes only what the manifest needs:

  | Package manager | After `git checkout <base> -- <lockfile>` |
  | --- | --- |
  | pnpm | `pnpm install`, once per separate workspace (a directory with its own `pnpm-workspace.yaml` has its own lockfile: `pnpm --dir <dir> install`) |
  | npm | `npm install` |
  | Yarn | `yarn install` |
  | Cargo | `cargo update --workspace` (re-resolves the workspace's own crates only) |
  | uv | `uv lock` |
  | Poetry | `poetry lock` (Poetry 1.x: `poetry lock --no-update`) |

  A forge's server-side rebase cannot do this and gives up on a lockfile conflict; rebase
  locally. On an update PR nobody else has pushed to, ticking its rebase checkbox lets
  Renovate regenerate it instead.
- **A PR check that fails on a downgrade**, since a documented procedure still relies on people
  following it: compare the branch's lockfile with its merge-base and fail when a direct
  dependency resolves lower, or when a package's highest version within one release line (a
  major, or a 0.x minor) goes down although nothing that requires it changed. Both conditions
  are needed to keep the check quiet on legitimate updates: comparing release lines ignores a
  removed dependency's leftover older major, and requiring unchanged dependents ignores a
  narrowed range (astro 7.4.11 moved rolldown from `^1.2.16` to `~1.2.16`, which correctly takes
  rolldown from 1.3.1 to 1.2.19). A stale lockfile reverts the direct dependencies at its root
  as well, which is what it is caught by. Lock file maintenance re-resolves every transitive
  dependency, so check only its direct ones, and give a deliberate downgrade a way through (a
  commit trailer). The check for pnpm and npm is
  [`templates/check-lockfile-downgrades.mjs`](templates/check-lockfile-downgrades.mjs). Replayed over 208 lockfile changes in five
  repositories, it flagged every known revert, and its only other finding was a full
  re-resolution with `npm update` that deduplicated a transitive dependency to the exact version
  another package pins, which is what the trailer is for. It runs from the lockfiles as text, so it needs no install and adds no dependency, and
  it also fails on a key listed twice in one mapping, which a careless textual merge of a pnpm
  lockfile leaves behind (seen in a component library, 2026-06-09). *(2026-11-30.)*
- **On GitLab, the same check on the base branch after each push.** An MR pipeline checks the
  source branch, not the merge GitLab makes of it, and that merge can break a lockfile both
  sides of which read fine: in one service a server-side merge duplicated a
  `snapshots:` key that neither parent had, and no MR pipeline ever parsed it. Checking the
  pushed range on the base branch cannot stop that merge, but fails the pipeline that would
  deploy it. GitHub's PR checks already run on the merge GitHub prepares, as do GitLab's
  merged-results pipelines. For the same reason the check only fails on the branch's own
  lockfile: a base it cannot read is reported and skipped, or one broken lockfile on the base
  branch would fail every later MR, the repair included. A commit missing from a shallow clone
  is an error, not an absent lockfile, or the check would pass everything. *(2026-11-30.)*

## Schedule vs. runner cadence

A repository's `schedule` does not make Renovate run; it only says in which window a run may
open PRs. The runner's cron decides when runs happen. The two have to meet:

- `schedule:weekly` is **"before 4am on Monday"**, in UTC unless the config sets `timezone`.
- A runner on `17 */8 * * *` asks for 00:17, 08:17 and 16:17 UTC. On paper one run a week,
  Monday 00:17, falls in that window.
- **On GitHub Actions the cron is a request, not a start time.** GitHub starts a scheduled
  run whenever its scheduler gets to it, and on a busy hour that is hours later. Measured on
  the 2026-10 runner history: the 00:17 slot started between 04:36 and 05:57 UTC, the 08:17
  slot between 13:10 and 15:12, the 16:17 slot between 18:46 and 21:06. Renovate checks the
  schedule against the time the job actually runs, so the Monday run **never** landed before
  04:00, and for weeks no ordinary PR opened anywhere, only security PRs (they ignore the
  schedule). The Dependency Dashboard showed everything under "Awaiting Schedule", which looks
  like normal waiting.
- So give the window hours of slack after the runner's first Monday run. On 2026-11 the
  GitHub runner's 00:17 slot started between 05:35 and 06:43 UTC, so its repositories use
  `["* 0-9 * * 1"]` with `"timezone": "Europe/Berlin"` (until 10:00 Berlin, 09:00 UTC in
  winter): it holds that run and none of the later ones. Moving the cron earlier does not
  help: the delay is GitHub's, and it varies. A GitLab runner on a three-hourly cron
  (`0 */3 * * *`, Europe/Berlin) starts on time, so `["* 0-7 * * 1"]` holds its 00:00, 03:00
  and 06:00 runs.
- If every run inside the window fails, the weekly batch **slips a week**.
- **The window has to close, and the first run has to open everything.** An all-day window
  (`["* * * * 1"]`) seemed safe, but Renovate opens at most `prHourlyLimit` new PRs per
  repository per hour, 2 by default, so each run in the window opened 2 more. With eight
  GitLab runs on a Monday, the week's batch trickled in until midnight while the first ones
  were being merged, each new PR mailing twice (created, then assignees added) and each merge
  rebasing the rest (2026-11-09). `"prHourlyLimit": 0` means no limit: the first run opens the
  whole batch, up to `prConcurrentLimit` (10 by default) open PRs per repository, and a window
  that ends on Monday morning keeps new ones from arriving after it. Rebases of open PRs,
  automerge and security fixes are not bound to the window.

Check this whenever either side changes: a slower runner cadence or a narrower schedule can
leave a repository with no run inside its window at all, and nothing reports that. The
symptom is a dashboard whose "Awaiting Schedule" list never empties, and the check is to
compare the window against the runs' real start times
(`gh run list --workflow renovate.yml --event schedule --json createdAt`), not against the cron.

### The week-after-week pile-up

A weekly window has a **capacity**: the new PRs it can open is the number of runs inside it
times `prHourlyLimit`, and never more than `prConcurrentLimit` minus the PRs still open.
Whatever a week brings beyond that capacity does not open late in the week. It waits for the
**next** window, and next week's updates queue behind it. When a repository regularly gets
more updates than its window can open, the queue grows every week, and the updates opened
first are always the oldest. Nothing fails and nothing is reported: the dashboard lists the
held updates under "Rate-Limited" (or "Awaiting Schedule" once the window has closed), which
looks like ordinary waiting.

Two settings shrink the capacity, and either can cause it:

- **`prHourlyLimit`** at its default of 2 allows two new PRs per run. A window holding three
  runs opens at most six per repository and week.
- **A lowered `prConcurrentLimit`.** One repository had `3`, set when its schedule was daily, to keep
  concurrent branches from flooding the pipeline. Under a weekly window, a Monday that brings
  four PRs (a grouped update, lock file maintenance, two pinned-tool groups) leaves the fourth
  for the next week, and a PR left open over the week takes a slot from the next window too.

So with a weekly window, set `"prHourlyLimit": 0`, leave `prConcurrentLimit` at its default
of 10, and when a Monday brings more PRs than that, group them. Never answer a pile-up by
changing the cap. Lowering it makes the queue grow every week. Raising it clears the queue
but keeps one PR per update, and each PR costs a pipeline, plus a rebase and another pipeline
after every sibling merge; in a repository whose pipeline builds Rust and deploys CDK stacks,
that cost is the reason to have fewer PRs in the first place. Any number other than 10 is
also arbitrary: nothing in the repository says why 20 rather than 30. *(Raised to 30/20/20 in
three repositories on 2026-11-16 and replaced by grouping the same day.)*

The grouping that does it: patch updates, and minor updates of packages at 1.0 or later, in
one PR per ecosystem. A 0.x minor may break under semver, so it keeps its own PR, as majors
do. Put these rules **first** in `packageRules`, so the repository's specific groups further
down (a monorepo, a `deploy/` folder, a pinned toolchain) still take their packages:

```json5
{ matchManagers: ["npm"], matchUpdateTypes: ["patch"], groupName: "non-major npm dependencies" },
{ matchManagers: ["npm"], matchUpdateTypes: ["minor"], matchCurrentVersion: "!/^0/", groupName: "non-major npm dependencies" },
```

One pair per manager (`cargo` for Rust crates, and so on), so a broken crate does not hold
back the npm updates. Leave Helm charts, Flux and container images out of the groups where
someone else reviews them. Add `automerge: true` only where a merge deploys nothing that
needs watching: a group of shared Rust library crates automerges its group, because merging
there only prepares a release; an infrastructure repository that deploys on merge does not. An all-day window hid the problem for a while: eight runs times two PRs filled
most weeks, at the price of a trickle of mail all day (*Schedule vs. runner cadence*).
*(Found 2026-11-10; nobody had flagged it before.)*

## `packageRules` order

Rules apply in order and **later rules override earlier ones** for every field they set. Put
the general rules (grouping, automerge) first and the exceptions last. An exception placed
before the rule it is meant to override is itself overridden, silently — the classic case is
a "never automerge X" rule placed before an "automerge all minors" rule.

## Custom managers

Use a `customManagers` entry for versions Renovate's built-in managers cannot see — a version
pinned in a CI variable, a Dockerfile `ARG`, a URL. One case that is easy to assume covered:
Renovate's HTML support covers **cdnjs** URLs only, so a `<script src>` from **unpkg** needs a
regex manager with `datasourceTemplate: "npm"`:

```json5
"customManagers": [
  {
    // Loaded from unpkg in the admin page, which Renovate's HTML support (cdnjs only) does not see.
    "customType": "regex",
    "managerFilePatterns": ["/^public/admin/index\\.html$/"],
    "matchStrings": ["https://unpkg\\.com/(?<depName>@scope/package)@(?<currentValue>[^/\"']+)/"],
    "datasourceTemplate": "npm",
  },
],
```

Where a custom manager and a built-in manager would claim the same line (a Docker image tag
your regex also tracks), disable the built-in one for that package only, or the two bump it
independently.

**The escaping trap.** In JSON5 (and JSON) strings a regex backslash must be doubled:
`'\\d+\\.\\d+'`. A single `\d` is a legal JSON5 escape that silently becomes `d`, so the file
parses, validates, and matches nothing. Shell heredocs and `sed` invocations routinely eat one
level of backslashes on the way to the file; write these lines with an editor, then confirm by
parsing the file and printing the resulting strings, or by the dry run below.

## Validation

1. **Structure:** validate a repository config with

   ```bash
   npx --package renovate@<RENOVATE_VERSION> -- renovate-config-validator --strict --no-global renovate.json5
   ```

   Without `--no-global` the file is validated as **runner** (self-hosted) config and the
   verdict is about the wrong schema. Validate the runner's own `config.json` without it.

   Pin `<RENOVATE_VERSION>` to the version the runner runs, its `RENOVATE_VERSION` in the
   runner workflow; the dry run below takes the same pin. A bare `--package renovate` lets npx
   reuse whatever version it has cached, and an old one judges today's config by an old
   schema. On 2026-11-02 that was 37.440.7 against a runner on 44.181.1. Renovate 37 does not
   know `--no-global` either: it took the flag for a file name and failed with `File does not
   exist`, without validating anything.
2. **Matching:** the validator **accepts broken regex escapes**, so it cannot tell you a custom
   manager matches. Only a dry run proves that. A local one, from the repository root, needs no
   token for public datasources:

   ```bash
   LOG_LEVEL=debug LOG_FORMAT=json RENOVATE_PLATFORM=local RENOVATE_DRY_RUN=lookup \
     RENOVATE_ENABLED_MANAGERS='["custom.regex"]' npx --package renovate@<RENOVATE_VERSION> -- renovate > renovate.log
   ```

   In the `"packageFiles with updates"` entry, the dependency must show its `currentValue` and
   an update with the expected `newValue` and `branchName`. The `automerge` field is not
   populated at this stage; judge an automerge override by the `branchName` (own branch, not
   the group's). Nothing found means the matcher did not match — almost always escaping.
   The local platform sees only files git tracks, so **stage a new or untracked config
   first** (`git add renovate.json5`): otherwise the log says "No renovate config file
   found", Renovate runs on the onboarding defaults, and the custom managers are silently
   absent from the result rather than reported as not matching.
3. **The runner's view:** a dry run *on the runner* (`renovate-runner-setup` → *Verification*)
   shows whether the runner discovers the repository at all, which no local check can.

## The Dependency Dashboard

With `config:recommended`, Renovate keeps one issue titled **"Dependency Dashboard"** per
repository (issues must be enabled), listing pending, rate-limited, awaiting-approval and open
updates, with checkboxes to approve or retry them.

- **Its creation mails once; its edits never notify anyone.** The dashboard's first
  appearance is an issue opened by the bot, so it sends one "created an issue" mail to whoever
  watches the repository *(verified 2026-10-24 on GitHub)*. After that Renovate rewrites the
  issue on every run; that is not a comment and sends no mail. A major waiting for approval
  therefore waits silently — someone has to look.
- **Its first appearance is the cheapest proof the runner sees the repository.** After
  opting a repository in, the dashboard showing up on the next run proves discovery, config
  parsing and write access in one go. No dashboard after a run means the runner skipped the
  repository; read the runner's log, not the repository.
- It is also where an update that PR sweeps cannot see is visible: approval-gated majors,
  updates held by `prConcurrentLimit` or `prHourlyLimit`, and the full member list of a group
  whose PR came out short (an artifact-update problem).

## Notifications

How Renovate's activity reaches a maintainer's inbox differs by forge.

### GitHub

- **Email arrives only for watched repositories.** A repository you own but do not watch sends
  nothing about the bot's PRs. Watch it:

  ```bash
  gh api -X PUT repos/<owner>/<repo>/subscription -F subscribed=true -F ignored=false
  ```

- Mail comes from `notifications@github.com`. **Rebases are pushes**, so with GitHub's
  *Pushes* email updates on, every Renovate rebase of an open PR sends a mail; turn that
  setting off if the noise outweighs it.
- **A failed scheduled workflow mails the last person who edited the cron**, not the
  repository's owner — on the runner repository, that is whoever last touched its schedule.

### GitLab

- Mail comes from the instance's notification sender (`gitlab@mg.gitlab.com` on GitLab.com).
- **One MR generates many mails** over its life: created → assigned → repeated "pushed new
  commits" as Renovate rebases or re-bumps it → approved → merged. Weeks-old "created" mails
  routinely refer to MRs long since merged or superseded, so the inbox shows which projects the
  bot posts to, never what is open.
- The author is the runner's identity. A group access token shows up under the **token's
  name** (for example `RENOVATE_GITLAB_ACCESS_TOKEN`); its bot user is not resolvable as an
  author filter in `glab`. A service account shows up under its own name (for example
  **Renovate Bot**).
- The runner project's own CI mails pipeline failures and fixes to its maintainers; those
  threads are Renovate traffic too.

## Promotion branches

Renovate targets the repository's **default branch**, or what `baseBranchPatterns` (formerly
`baseBranches`) says. In many repositories that is an **integration branch** — `develop` on a
GitLab flow, `preview` on a GitHub repository whose preview site deploys from it — and the
release branch (`main`) is fed from it by promotion.

- **Merging a Renovate PR there is not a release.** The update reaches production only when
  the integration branch is promoted.
- **Promotion is a separate, human decision.** It ships everything on the integration branch,
  not just the dependency bumps, so it is never a side effect of a dependency sweep.
- Pipelines differ per branch: the post-merge pipeline to judge is the integration branch's,
  and a production deploy job may only exist on the release branch.

When a repository's flow makes the integration branch the default, PRs target it without any
config. Otherwise set `baseBranchPatterns` in the repository's config.
