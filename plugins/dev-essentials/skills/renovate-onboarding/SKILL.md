---
name: renovate-onboarding
description: >-
  Opt one repository in to a self-hosted Renovate runner on GitHub or GitLab — commit the
  baseline config (config:recommended, a Monday-morning schedule, :approveMajorUpdates, a
  three-day release age, automerged security fixes) to the default branch, or align an existing config with that baseline, add custom managers only for versions
  Renovate cannot see and prove they match with a dry run, recommend what else it needs
  (lock file maintenance, PR checks, a lockfile downgrade check), enable Dependabot alerts
  on GitHub (its own PRs off), watch it for mail, make sure the runner's app installation or topic
  gate covers it, confirm with a dry run and the Dependency Dashboard, and set expectations.
  Invites installing the forge's connector plugin and CLI where missing, else hands over a
  manual checklist, the topic included.
  Use when enabling Renovate for a repository, when a repository with a Renovate config gets
  no PRs, when Renovate opens no security fixes, or when its PRs arrive without checks.
metadata:
  requires: >-
    git-essentials:github-knowledge
    git-essentials:gitlab-knowledge
    renovate-knowledge
    renovate-runner-setup
---

# Renovate Onboarding

Opts **one repository** in to a central Renovate runner set up with `renovate-runner-setup`.
The runner's opt-in model (`renovate-knowledge` → *The opt-in*) makes the repository's own
config file the switch, so onboarding is mostly that file — plus the forge settings Renovate
depends on but cannot change itself. Read `renovate-knowledge` first for why each step is
needed. Everything below is *verified 2026-10-24* on GitHub; GitLab differences are noted per
step.

"PR" below means a GitHub pull request or a GitLab merge request alike. In what you tell the
user, use the repository's own term: "MR" (merge request, MR check) on GitLab, "PR" on
GitHub, and "PR/MR" only where the forge is not known yet.

Commands for the user's own machine are PowerShell.

## Before starting

Find out which runner serves the repository's owner and read its README or `config.json`:
the account must be in its matrix (GitHub) or the project under its `autodiscoverFilter`
(GitLab), and you need to know whether it gates on a topic. Check the repository's default
branch and whether it is an integration branch (`renovate-knowledge` → *Promotion branches*);
that decides where the config goes and where PRs will land.

**Check the forge tooling first.** Onboarding reads and changes forge settings (on GitLab
the topic, *Pipelines must succeed*, approval rules, members for assignees; on GitHub the app installation,
Dependabot alerts, the watch), which needs the forge's connector, its CLI, or both. Run the
check in `gitlab-knowledge` or `github-knowledge` (`git-essentials` plugin) → *Checking the
setup for another skill*:
it finds what is missing and invites the user to install it — first the forge's Anthropic
Directory plugin, which brings the connector, then the CLI (`glab` or `gh`). Do this **before
going on**: with the tools the skill checks and applies every setting itself; without them
it can only hand over manual steps, and nothing confirms they were done. If the user
declines, go on, and end with the manual checklist in *Without forge access* below.

## 1. Add the minimal config to the default branch

Copy the baseline config, [`renovate.json5`](../renovate-knowledge/templates/renovate.json5),
to the repository root as `renovate.json5` (Renovate also reads `renovate.json`,
`.github/renovate.json5`, `.gitlab/renovate.json` and a `renovate` key in `package.json`;
use one). Delete the lines its comments mark as GitLab-only or npm-only where they do not
apply. What each line is for is `renovate-knowledge` → *The baseline*.

**Where the repository already has a Renovate config**, do not replace it, and do not leave
it as it is either: align it with the baseline, keeping what is genuinely its own (custom
managers, holds, groupings, `baseBranchPatterns`). The user runs several repositories on the
same runner and expects them to behave alike. Check each item under *The config* there and
propose the difference; step 3's findings apply as for a new config.

`renovate-config-audit` runs the same comparison across many repositories and aligns them
this way. Validate and dry-run the aligned config like a new one. A file in `.json` keeps
its format; convert it to `.json5` only when the user wants comments, since Renovate reads
both.

Add nothing that restates a default (`renovate-knowledge` → *Configs contain only what differs
from the defaults*). Validate it:

```powershell
npx --package renovate@<RENOVATE_VERSION> -- renovate-config-validator --strict --no-global renovate.json5
```

Use the runner's Renovate version and keep `--no-global`. Without it the validator checks the
file as a *global* (runner) config, and with an older version it misses renamed options:
two configs passed that way with Renovate 44.181.1 and failed `--strict --no-global` with
44.239.1, on `dependencyDashboardOSVVulnerabilitySummary`, which is now
`dependencyDashboard: { osvVulnerabilitySummary: … }`. "Config migration necessary" names
the new form; move to it in the same change, since the behavior is unchanged.
*(2026-11-16.)*

Commit it to the **default branch**: Renovate reads its config from there, and a config on
another branch does not opt the repository in. Where PRs should target a branch other than the
default, add `baseBranchPatterns` here.

## 2. Add custom managers only for versions Renovate cannot see

Look for versions pinned outside a manifest Renovate understands — a CDN URL in an HTML page, a
version in a CI variable, a Dockerfile `ARG` that must track a library. For each one, add a
`customManagers` entry; nothing else. The common case is a script loaded from unpkg, which
Renovate's HTML support (cdnjs only) does not see:

```json5
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": ["config:recommended", ":approveMajorUpdates"],
  "timezone": "Europe/Berlin",
  "schedule": ["* 0-7 * * 1"],
  "prHourlyLimit": 0,
  "customManagers": [
    {
      // <package> is loaded from unpkg in the admin page, which Renovate's
      // built-in HTML support (cdnjs only) does not see.
      "customType": "regex",
      "managerFilePatterns": ["/^public/admin/index\\.html$/"],
      "matchStrings": ["https://unpkg\\.com/(?<depName>@scope/package)@(?<currentValue>[^/\"']+)/"],
      "datasourceTemplate": "npm",
    },
  ],
}
```

Double every regex backslash (`renovate-knowledge` → *The escaping trap*) and **prove the
matcher with the local dry run** from `renovate-knowledge` → *Validation*: the validator passes
a matcher that matches nothing. The dependency must appear in `"packageFiles with updates"`
with its `currentValue`.

## 3. Assess the repository and recommend what else it needs

The minimal config opts the repository in; whether Renovate's PRs will then be **safe to
merge and complete** depends on the repository. Read it, then put a recommendation to the
user. Do not make these changes silently, and do not skip the recommendation because the
minimal config already works. Each finding is either a line of config or a file in the
repository, and the user decides on each one.

What to look at, what each finding means and what to recommend is the table in
`renovate-knowledge` → *The baseline* → *What a repository needs beside its config*. Go
through every row; the lockfile check's files are in that skill's `templates/`.

Present the findings as a short list, each with the reason and the cost, and implement the
ones the user accepts in the same change as the config. A PR-check workflow added *with*
the config means the very first Renovate PRs arrive with a status. Validate a workflow
file at least as YAML before committing it. Its real test is the first PR it runs on, so
say that it has not run yet.

Ask only who receives Renovate's **future** PRs (`"assignees"` in the config). Do **not** ask
how the onboarding change lands or who reviews it: both follow from what is already settled.
The user's house rules decide PR versus direct commit (a shared repository gets a PR), the user
is the PR's assignee, and its reviewers are the Renovate assignees other than the user, since
they will live with the config. A question about the onboarding PR's people after the Renovate
assignees were chosen reads as asking the same thing twice. Say in the hand-off how it landed.

## 4. Enable Dependabot alerts (GitHub)

Renovate learns about vulnerabilities on GitHub **only from Dependabot alerts**, and they are
**off by default on private repositories**. Without them, security fixes wait for the weekly
schedule like everything else, and a vulnerable major waits on the dashboard.

```powershell
gh api -X PUT repos/<owner>/<repo>/vulnerability-alerts
gh api repos/<owner>/<repo>/automated-security-fixes
```

- The first call enables the **alerts only**. Dependabot's own security PRs are a separate
  setting and must stay **off**, or the same fix arrives twice. The second call must read
  `"enabled": false`; if it does not, turn them off with
  `gh api -X DELETE repos/<owner>/<repo>/automated-security-fixes`.
- **GitHub takes minutes to an hour to compute alerts** after enabling them. Meanwhile the
  alerts API reports 0, which proves nothing; check again later before concluding the
  repository is clean.

On GitLab there are no forge alerts for Renovate to read. It raises security fixes there only
with `osvVulnerabilityAlerts: true` (vulnerability data from OSV, off by default), which the
baseline config sets; without it, a GitLab repository gets security
fixes on the ordinary schedule.

### Delete merged branches automatically

Every Renovate PR leaves a `renovate/…` branch behind, and every config change a
`chore/renovate-…` branch, unless the forge deletes the source branch on merge. GitHub does not
by default, and Renovate removes only branches it merged itself. Two repositories with the
setting off had collected 14 branches, all merged, within a week (2026-11-16). Turn it on, and delete what has piled up, after checking each
branch is merged and has no open PR:

```powershell
gh api -X PATCH repos/<owner>/<repo> -F delete_branch_on_merge=true
```

On GitLab the project setting *Enable "Delete source branch" option by default* (API:
`remove_source_branch_after_merge`) is on by default; confirm it with
`glab api "projects/<url-encoded path>"`. Deleting a stale branch is the user's call in a
shared repository, so list the leftovers there rather than deleting them.

## 5. Watch the repository for email

On GitHub, Renovate's PRs and the runner's activity mail you only for **watched** repositories:

```powershell
gh api -X PUT repos/<owner>/<repo>/subscription -F subscribed=true -F ignored=false
```

Consider turning off *Pushes* in your GitHub email settings: every Renovate rebase is a push
(`renovate-knowledge` → *Notifications*). On GitLab, set the project's notification level to
at least *Participate* if it is lower.

## 6. Make sure the runner can see the repository

- **GitHub:** on the owning account's *Settings → GitHub Apps → `<app-slug>` → Configure*,
  either *All repositories* is selected or this repository is listed. With *Only select
  repositories*, add it.
- **GitLab:** the project lies under the runner's `autodiscoverFilter`, and carries the topic
  the runner gates on (typically `renovate`; *Settings → General → Topics*). A missing topic
  skips the project as silently as a missing config, and the config file being on the
  default branch does not make up for it. Read the topics with
  `glab api "projects/<url-encoded path>" | jq .topics` and, if the gate topic is missing,
  add it with a `PUT` on the project and the JSON body `{"topics": [<existing topics>,
  "renovate"]}` (`gitlab-knowledge` → *Sending a body*). The `topics` field **replaces** the
  whole list, so always send the existing topics along; read it back afterwards. Without
  `glab` or the connector, this is a manual step on the checklist below — never leave it
  out.
- **The user's scope:** the skills that act across repositories (`renovate-merge`,
  `renovate-config-audit`) keep to the personal repositories file (`renovate-knowledge` →
  *The repositories file*). Check that an Include pattern matches the repository and no
  Exclude pattern does. If none matches, add the repository to Include and say so; if an Exclude pattern
  matches, ask, since someone excluded it on purpose. Without a file, offer to create one
  from the template with this repository in Include. List the runner under *Runners* if it
  is not there yet.

## 7. Confirm with a dry run, then the dashboard

Start a dry run of the runner (`renovate-runner-setup` → *Verification*) and read the job for
this repository's owner. Instead of `disabled-no-config`, this repository must now show
**"Would ensure Dependency Dashboard"**. Anything else — not in the autodiscovered list, still
`disabled-no-config`, a config error — is fixed before waiting for a real run. Then search the
job's log for this repository's `do not have a releaseTimestamp` lines: each names a
dependency the release age will hold forever. Add
`"minimumReleaseAgeBehaviour": "timestamp-optional"` now (the baseline's release-age item),
not after a week of silence.

After the next real run, the **Dependency Dashboard issue** must appear in the repository
(issues must be enabled). That is the end-to-end proof: discovery, config, and write access.

## 8. Set expectations

Tell the user what will happen, so silence is not read as failure:

- **Ordinary PRs/MRs** arrive within the repository's schedule — with the baseline, all at
  once in the first runner run on Monday morning, Berlin time (`renovate-knowledge` →
  *Schedule vs. runner cadence*), and none after the window closes. Until then the dashboard
  lists them under "Awaiting Schedule". A PR/MR left open after Monday morning is still
  rebased and bumped on later runs, and each push mails its assignees; merging or closing
  PRs/MRs on Monday keeps the rest of the week quiet.
- **Security PRs/MRs** arrive with the **next run**, whatever the schedule — on GitHub once
  Dependabot alerts have been computed — and **merge on their own** once their checks pass:
  all of them with the baseline, security majors included, or only patches where step 3
  narrowed it. One still open has failing or missing checks, or awaits review. Where the
  GitLab project requires approvals (step 3), every one of them instead mails its assignees
  and merges once approved.
- **Majors** wait on the dashboard behind a checkbox, **except security majors**, which arrive
  as ordinary PRs/MRs (`renovate-knowledge` → *Security fixes bypass major approval*).
- With **lock file maintenance** on, a "Lock file maintenance" PR/MR arrives every week. Judge it
  by its checks, since its diff cannot be read.
- Security alerts on **indirect dependencies** produce no PR/MR. They clear with the next lock
  file maintenance, or not at all without it.
- Where the default branch is an integration branch, merged updates still need **promotion**
  to reach the release branch.

Merging the PRs/MRs that follow is `renovate-merge` (`agentic-dev` plugin, when installed).

## Without forge access

Where the user declined `glab`/`gh` and the connector, the skill cannot check or change
the forge, so the onboarding ends with a checklist the user works through by hand. Hand
over **every** forge-side item that applies, not only the ones the conversation touched,
each with where to find it in the web UI and how to tell it is done. Missing one fails
silently: on 2026-11-10 a colleague's hand-off lacked the topic, and the runner would
never have picked the project up.

**GitLab:**

- [ ] The config file is on the **default branch** (merged, not only in an open MR).
- [ ] The project carries the runner's gate topic, typically `renovate`: *Settings →
      General → Naming, topics, avatar → Topics*. Without it the runner skips the project
      however correct the config is.
- [ ] The project lies under the runner's `autodiscoverFilter` (a project outside the
      runner's group needs the runner's maintainer to widen it).
- [ ] The runner's bot user or group access token has at least Maintainer on the project
      (inherited from the group in the usual setup).
- [ ] *Pipelines must succeed* is on, if the user agreed in step 3: *Settings → Merge
      requests → Merge checks*.
- [ ] Approvals match the choice made in step 3: *Settings → Merge requests → Merge request
      approvals*. Either no rule requires an approval, or the config has
      `"assignAutomerge": true`.
- [ ] Every Renovate assignee is a project member: *Manage → Members*.
- [ ] *Enable "Delete source branch" option by default* is on: *Settings → Merge requests*
      (step 4, on by default).
- [ ] Notification level at least *Participate* (step 5).
- [ ] After the runner's next run, the Dependency Dashboard issue exists (step 7).

**GitHub:**

- [ ] The config file is on the default branch.
- [ ] The runner's GitHub App covers the repository (step 6).
- [ ] Dependabot alerts on, Dependabot security updates off: *Settings → Code security*
      (step 4).
- [ ] *Automatically delete head branches* on: *Settings → General → Pull Requests*
      (step 4).
- [ ] The repository is watched (step 5).
- [ ] After the runner's next run, the Dependency Dashboard issue exists (step 7).

Close by repeating the invitation from *Before starting*: with the CLI and connector in
place, a later run of this skill or `renovate-config-audit` checks these items itself.
