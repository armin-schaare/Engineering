---
name: renovate-runner-setup
description: >-
  Set up a self-hosted Renovate runner that serves many repositories from one place — on
  GitHub, a private runner repository whose scheduled workflow mints a token per account
  from one GitHub App (app form and permissions, installable by any account, client ID and
  private key as variable and secret, a matrix job per account, bot identity from the app
  slug, Verified commits through the API, per-account repository cache, dry runs on config
  changes, hardening of the runner's own updates); on GitLab, a CI-scheduled runner project
  run as a group service account with two tokens, a discovery filter plus topic gate,
  Verified commits and a cache.
  Ships the workflow, runner config and self-update config as templates and verifies the
  runner with actionlint, the validator and a dry run read job by job. Use when setting up
  a Renovate runner, adding or splitting off an account, or when the runner skips
  repositories it should process.
metadata:
  requires: >-
    renovate-knowledge
---

# Renovate Runner Setup

Builds the **central runner** of the model in the `renovate-knowledge` skill: one place that
owns Renovate's schedule, token and host rules, so that a repository opts in with nothing but
its own config file (`renovate-onboarding`). Read `renovate-knowledge` first; this skill does
not restate the opt-in, the schedule arithmetic or the validation recipes.

The GitHub variant is described in full, from a working runner *(verified 2026-10-24)*. The
GitLab variant is a section at the end.

Commands for the user's own machine are PowerShell; the runner itself runs bash.

## GitHub: what gets built

| Piece | Where | Template |
| --- | --- | --- |
| A **GitHub App** owned by the user, installable by any account, installed on each account the runner serves | GitHub settings | — |
| A **private runner repository** holding the app's client ID (variable) and private key (secret) | `<owner>/renovate-runner` | — |
| The **workflow**: a cron, a matrix job per account, each minting that account's installation token and running Renovate | `.github/workflows/renovate.yml` | [`templates/github/renovate.yml`](templates/github/renovate.yml) |
| The **runner config**: autodiscovery, the opt-in, Verified commits, the runner merging automerge PRs in opted-in repositories | `config.json` | [`templates/github/config.json`](templates/github/config.json) |
| The **audit report**: what a Claude cloud session cannot check itself, published as an annotation on every run | `scripts/report-audit.sh` | [`templates/github/report-audit.sh`](templates/github/report-audit.sh) |
| The runner's **own update policy**, hardened because the workflow holds the key | `renovate.json` | [`templates/github/renovate.json`](templates/github/renovate.json) |

### 1. One app, several accounts

A GitHub App owned by a user can only be installed on *other* accounts (an organization, a
second user) if it is set to **Any account** under *Where can this GitHub App be installed?*.
That setting grants nothing by itself: the app gets access only in accounts that install it,
and the private key never leaves the runner repository's secrets. So one app serves every
account, and each account's installation decides what the bot sees there.

### 2. Create the app

*Settings → Developer settings → GitHub Apps → New GitHub App*, under the user who will own
the runner:

- **Webhook:** off (uncheck *Active*). No callback URL, no OAuth, no *Request user
  authorization*, no events — the runner polls on a schedule.
- **Repository permissions, read and write:** Contents, Pull requests, Issues, Commit
  statuses, Workflows.
- **Repository permissions, read:** Checks, Administration, Dependabot alerts, Metadata.
- **Organization permissions:** Members, read.
- **Where can this GitHub App be installed?** Any account.

Why each permission: *Workflows* lets Renovate update GitHub Actions in workflow files;
*Dependabot alerts* is how it learns about vulnerabilities and raises security fixes outside
the schedule; *Administration* and *Members* let it read branch protection and resolve
reviewers. The app's name becomes its **slug** (`<app-slug>`), and the bot appears as
`<app-slug>[bot]`.

After creating it, note the **Client ID** and generate a **private key** (a `.pem` download).

### 3. Install the app on each account

From the app's public page, *Install* on each account. **Installation scope:**

- *All repositories* is safe in **behavior**: a repository without a Renovate config is
  skipped (`renovate-knowledge` → *The opt-in*), and new repositories are covered without
  another visit.
- But the token can **write** to every repository the installation covers, whatever the
  bot does with it. *Only select repositories* trades the convenience for a smaller blast
  radius; then every onboarding includes adding the repository here.

Pick per account and say which in the runner's README.

### 4. The runner repository and its credentials

Create a **private** repository (`<owner>/renovate-runner`), then:

```powershell
gh variable set RENOVATE_APP_CLIENT_ID -R <owner>/renovate-runner --body "<client-id>"
Get-Content -Raw <path-to.pem> | gh secret set RENOVATE_APP_PRIVATE_KEY -R <owner>/renovate-runner
```

- `RENOVATE_APP_CLIENT_ID` is a repository **variable** (not secret — it is not one, and a
  variable can be read back to check it); `RENOVATE_APP_PRIVATE_KEY` is a repository
  **secret**.
- **`gh secret set -f` is `--env-file`, not "from file".** It parses the file as `KEY=value`
  lines and fails on a PEM. Pipe the key on stdin as above.
- **Check the variable for stray whitespace** (`gh variable get RENOVATE_APP_CLIENT_ID -R
  <owner>/renovate-runner`). One copy-paste from the app page added a leading space, which
  breaks token minting with an error that does not mention the client ID.
- **Delete the downloaded `.pem`** once the secret is set. A new key can always be generated;
  a stray copy in `Downloads` is a key to every account.

### 5. The workflow and the configs

Copy the four templates into the runner repository, each to the path in the table above, and
fill the placeholders (`report-audit.sh` has none):

- `<account-1>`, `<account-2>`: the accounts in the matrix — every account the app is
  installed on and this runner should serve.
- `<renovate-version>`: the current Renovate release. The workflow looks it up as
  `renovate/renovate` on Docker Hub, although the action runs the identical
  `ghcr.io/renovatebot/renovate` image: ghcr.io reports no release dates, so under the release
  age every update of it stays pending forever, which held the author's runner on one version
  for weeks. Docker Hub has the dates, but answers an anonymous tag listing with 403 from page
  11 on, so `config.json` sets `dockerMaxPages: 10`; without it the listing fails and Renovate
  falls back to the registry API, which has no dates either. *(2026-11-30.)*
- `<sha> # <version>`: each action pinned to the full commit SHA of its current release.

What the workflow does, and why each part is there:

- **A matrix job per account.** Each job mints a token for that account's installation with
  `actions/create-github-app-token` — **v3 takes `client-id`, not `app-id`** — and limits
  autodiscovery to `<account>/*`. A token reaches one account only; `fail-fast: false` keeps
  one failing account from stopping the others.
- **Bot login and commit author are derived at run time** from the action's `app-slug`
  output, so renaming the app needs no change to the workflow.
- **`platformCommit: "enabled"`** in `config.json` creates commits through the GitHub API as
  the app, which GitHub marks *Verified* — signed commits without a GPG key to store.
- **The repository cache is persisted per account** in the Actions cache. The runner restores
  it as its own user, while Renovate reads it in its container as user 12021, hence the
  `chown -R 12021:0` step.
- **Pull requests that touch the workflow, `config.json` or `scripts/` run as a dry run**,
  so a runner change is exercised before it lands. `RENOVATE_DRY_RUN` is written to `$GITHUB_ENV` **only
  when wanted**: an empty `RENOVATE_DRY_RUN` is an invalid value and fails the run. The token
  for such a run is minted **read-only** (`permission-*: read` inputs, empty on every other
  event, which leaves the installation's permissions unnarrowed), because the dry run of a
  Renovate pull request runs a release nobody has reviewed yet. *(Verified 2026-10-24: the
  narrowed dry run reached every opted-in repository without a 403, and a manual run with
  the same step still opened PRs.)*
- **`platformAutomerge: false`** in `config.json`: the runner merges an automerge PR in an opted-in repository itself, during a
  run and only once all of the PR's checks are green, rather than handing the PR to
  GitHub's native auto-merge. Native auto-merge needs *Allow auto-merge* on each
  repository, and private repositories on the free plan have neither auto-merge nor
  branch protection. Where both exist, GitHub merges as soon as the *required* checks
  pass, and with no required checks it merges at once, even when tests are failing. With
  Renovate merging, every repository behaves the same and no repository setting is needed.
  The cost is that a merge waits for the next run after its checks go green, up to one
  cron interval. That suits the automerges this runner allows, including
  `vulnerabilityAlerts: { automerge: true }` for security fixes. The app needs no extra
  permission to merge: *Contents* and *Pull requests* write cover it, and *Workflows* write
  covers PRs that touch workflow files. A repository with an automerge rule still needs a
  PR check (`renovate-knowledge` → *A PR without checks has passed nothing*); without one,
  Renovate leaves the PR open. *(Verified 2026-11-07: the app had merged `stephaneberle9/renovate-runner#4`, an automerge PR, on a
  free private repository with Allow auto-merge off.)*
- **`ignorePrAuthor: true`** in `config.json` keeps every PR of a repository in Renovate's
  PR cache, not only the current bot login's. That cache
  (`platform.github.pullRequestsCache` in the repository cache) has no author key at all:
  each sync filters the fetched pages by login *before* storing them, so after the bot login
  changes, the earlier login's PRs are never refreshed and keep whatever state they had,
  `open` included. The login changes when the app is renamed (the slug follows the name),
  replaced by a new app, or a token runner moves to an app. Renovate then treats a closed PR
  as open, and the stale entries count against `prConcurrentLimit`. GitLab has the same
  flaw, seen there failing projects for weeks (*Set `ignorePrAuthor: true`* in the GitLab
  variant); on GitHub it is read from the code at Renovate 45.20.3, not seen. After such a
  change, also list the earlier bot's commit email in `gitIgnoredAuthors` and reset the
  repository caches once, as described there.
- **The cadence.** A private repository on the free plan has 2,000 Actions minutes a month.
  At roughly 3 minutes per account per run, `17 */8 * * *` (three runs a day) is right for
  three accounts. Check `renovate-knowledge` → *Schedule vs. runner cadence* before changing
  it. GitHub starts scheduled runs hours after their cron time, so a repository's window has
  to be wide enough to hold a late run; the onboarding config's all-Monday schedule is.

Write a short README in the runner repository: which accounts it serves, how a repository
opts in (point at the steps of `renovate-onboarding`), the execution model, the app's settings
and the secret and variable names. The README is what the next maintainer reads when a
repository is skipped.

### 6. Harden the runner's own updates

The workflow handles a private key that can mint write tokens for every account in the matrix,
so the runner's **own** dependencies update more slowly than anything else.
[`templates/github/renovate.json`](templates/github/renovate.json) encodes the rules below, each found by an
automated security review of a working runner and fixed:

- **Pin every action to a commit SHA** (`helpers:pinGitHubActionDigests`). A moved or
  re-pointed tag cannot change what runs.
- **`minimumReleaseAge: "3 days"`** on the runner's dependencies: a compromised release has
  that long to be found and pulled before it is even proposed.
- **Automerge only Renovate and its Action, minor and patch only, as PRs**
  (`automergeType: "pr"`), so each bump must pass the dry-run job. Both release often;
  reviewing every bump would be a steady stream of identical PRs.
- **On GitHub, skip Renovate's patch releases**, or its automerge rarely happens. In a version
  `major.minor.patch`, take only those whose patch number is 0, the first release of each
  minor line: 45.44.0 and 45.45.0, but not 45.44.4. The rule is `"allowedVersions":
  "/^\\d+\\.\\d+\\.0$/"`, and with it:

  | Update of `renovate/renovate` | Example | PR opened | Merged |
  | --- | --- | --- | --- |
  | Patch | 45.44.0 → 45.44.4 | No | Its fixes arrive with the next minor |
  | Minor, patch number 0 | 45.44.0 → 45.45.0 | Yes, once three days old | By Renovate, once the dry run passes |
  | Minor, other patch number | 45.44.0 → 45.45.2 | No, 45.45.0 is proposed instead | — |
  | Major, patch number 0 | 45.44.0 → 46.0.0 | Only after a tick on the Dependency Dashboard | By hand |

  Renovate's Action is not affected: its minor and patch releases still open PRs and
  automerge. Why the rule is needed: Renovate published 120 releases in 15 days, 29 of them
  with patch number 0. With `platformAutomerge: false`, a run merges only a PR whose checks it
  finds green, and a run that pushes a newer version to the PR restarts them; at eight
  releases a day, nearly every 8-hourly run did. `updateNotScheduled: false` is not a way out:
  outside the schedule Renovate then leaves the branch before it reaches the automerge step.
  The GitLab template needs no such rule for its automerge, because `platformAutomerge` keeps
  its default there and GitLab itself merges the MR when the pipeline passes. *(2026-12-23:
  one PR went through three versions in three runs without merging. Dry runs of the rule at
  Renovate 45.44.0 offered no patch release any more, and still the next minor.)*
- **Never automerge `digest` updates.** A new SHA under an unchanged tag is precisely the
  re-pointed tag the pinning exists to catch, so it waits for a human. Exempt them from the
  release age (`"matchUpdateTypes": ["digest"], "minimumReleaseAge": null`): a digest has no
  release timestamp, so under the age it would never even reach that human
  (`renovate-knowledge` → *A source without release timestamps is held forever*).
- **Follow the onboarding baseline otherwise, with one exception: the runner's own updates
  run Tuesday to Friday.** `renovate-config-audit` compares the runner repository with the
  baseline like any other, so give it the Monday window, `prHourlyLimit: 0`, the release age
  for everything and `:approveMajorUpdates`. Renovate and its Action alone get their own
  window, `["* 0-7 * * 2-5"]` (`["* 0-9 * * 2-5"]` on a GitHub-scheduled runner, which starts
  late), in a `packageRules` entry. The Monday window exists to batch the PRs, and their mail,
  of the repositories the runner serves; the runner's self-updates merge themselves, so on
  Monday they would only collide with that batch: an update merges during one run and the
  next run uses it, so a release that breaks the runner would fail the rest of Monday's runs
  for every repository, while on a quiet day it only shows. Released almost daily, Renovate
  would otherwise also wait a week for every fix. *(2026-11-30.)*
- **Security automerge differs by forge.** A GitLab runner takes the baseline's
  `osvVulnerabilityAlerts` and `vulnerabilityAlerts: { automerge: true }`; OSV has no
  advisories for container images, so for a runner whose only dependency is its image they
  rarely fire, and the config stays uniform. A GitHub runner leaves the automerge out: GitHub's
  advisories do cover actions, and Renovate forces a security fix past every rule, release age
  and review included, onto a workflow that holds the app's private key. Record that under
  *Config deviations* in the repositories file, so the audit does not report it.
- **Know what the dry run proves.** It catches a *broken* release, not a *malicious* one. The
  read-only token caps what a malicious one can do during the dry run (read every repository
  the installation covers, write nothing); the release age is the guard against it landing.
- **Write access to the runner repository is access to the key.** Anyone who can push a branch
  can add a workflow that reads `RENOVATE_APP_PRIVATE_KEY`, whatever this workflow's triggers
  say. Keep the repository private and its collaborators to the people who administer the
  runner.

The Renovate version is pinned in the workflow (`RENOVATE_VERSION`) and moved by the custom
manager in the template, which reads the `# renovate:` comment on that line.

### 7. Verification

1. **Lint the workflow** with `actionlint`. Through Docker on WSL2, mount the Linux path of
   the checkout (`/mnt/w/...`), not `W:\...`:

   ```powershell
   docker run --rm -v /mnt/w/GitHub/renovate-runner:/repo -w /repo rhysd/actionlint:latest -color
   ```

2. **Validate the runner config** as runner config, that is *without* `--no-global`, and the
   runner's own `renovate.json` with it:

   ```powershell
   npx --package renovate@<RENOVATE_VERSION> -- renovate-config-validator --strict config.json
   npx --package renovate@<RENOVATE_VERSION> -- renovate-config-validator --strict --no-global renovate.json
   ```

3. **Start a manual dry run:** *Actions → Renovate → Run workflow* with *Dry run* checked
   (`gh workflow run renovate.yml -R <owner>/renovate-runner -f dryRun=true`). Then read
   **each matrix job's** log, not just the green check:
   - **"Autodiscovered repositories"** lists what the installation covers for that account;
   - **"disabled-no-config"** for every repository that has not opted in — expected;
   - **"fork"** for forks, which are skipped by default;
   - **`RENOVATE_USERNAME`** resolved to `<app-slug>[bot]`, not empty.

   Each job also shows a **"Renovate audit" annotation** (*The audit annotation*). Before
   the first repository has opted in, it is a warning that the log names no repository.

   A **cache-save warning** when every repository of an account was skipped is harmless: there
   was nothing to cache.

Then onboard a first repository (`renovate-onboarding`) and watch its Dependency Dashboard
appear on the next run — the end-to-end proof.

### Adding or splitting off an account

- **Adding:** install the app on the account (step 3) and add it to the matrix. Nothing else
  changes; the app, key and configs are shared.
- **Splitting off** an account to a runner of its own: set the new runner up from this skill,
  then **remove the account from the old matrix in the same change** that activates the new
  one. Otherwise two runners process the same repositories and fight over the same branches.
  Neither runner keeps state that needs migrating; the caches only make runs faster.

## GitLab variant

On GitLab the runner is a **project whose CI runs Renovate on a pipeline schedule**. The model
is the same; the mechanics differ. This section gives the shape of such a runner; unlike the
GitHub variant, it is not a copy of one verified end to end, so run *Verification* in full
before relying on it.

| Concern | GitHub variant | GitLab variant |
| --- | --- | --- |
| Token | App installation token, minted per run | A **group service account**'s personal access token (or, without service accounts, a **group access token**) on the group the runner serves (scope `api` alone, which covers the API, git push over HTTPS and the container registry, so `write_repository`, `read_repository` and `read_registry` add nothing; role **Maintainer**, see *Automerge needs a Maintainer token* below), stored as a masked, hidden, **protected** CI/CD variable `RENOVATE_TOKEN` **on the runner project, never on the group** (see *Runner secrets live on the runner project* below), so only the default branch's runs receive it; a second token of the same account (scopes `read_api`, `read_repository`; role Developer or higher, because Renovate's autodiscovery lists only projects where the token has `min_access_level: 30`, so a Reporter token discovers nothing; the scopes, not the role, keep it read-only, so a service account's second token can share its Maintainer role) as `RENOVATE_DRY_RUN_TOKEN`, masked, hidden and unprotected, for the merge-request dry run |
| What the bot sees | The installation | Everything the token's group contains, so **filter**: `autodiscoverFilter` (`<group>/**`) plus a **topic gate**, `autodiscoverTopics: ["renovate"]`, so a project opts in with its config file *and* the topic |
| Signed commits | `platformCommit` | A GPG key for the bot's identity: the private key as a protected, masked, **variable-type** (not file-type) `RENOVATE_GIT_PRIVATE_KEY`, Base64-encoded so it fits on one line and can be masked (Renovate takes the key itself, armored or Base64, never a path, so a file-type variable hands it a file name), its public key on the account that pushes (service account or token bot user), and `gitAuthor` matching that account's name and email |
| Cache | Actions cache | The CI cache keyed on the runner project, or an S3 bucket (`repositoryCacheType: "s3://<bucket>/<path>"`) where CI caches are not persistent |
| Schedule | `on: schedule` cron | A pipeline schedule (*Build → Pipeline schedules*) with the cron |

Copy the three templates into the runner project and fill the placeholders (`<group>`, the
service account's name and noreply email, `<renovate-version>` and its `<digest>`):

- [`templates/gitlab/config.js`](templates/gitlab/config.js) becomes `config.js`, the runner
  config: the group filter and topic gate, the opt-in, and the commit author that the GPG key
  belongs to.
- [`templates/gitlab/gitlab-ci.yml`](templates/gitlab/gitlab-ci.yml) becomes `.gitlab-ci.yml`:
  the `renovate` job runs on the schedule and on demand, one run at a time (`resource_group`),
  with the repository cache kept between runs; the `renovate:dry-run` job runs the same image
  and config as a dry run on every merge request that touches `.gitlab-ci.yml` or `config.js`.
  The file's header lists the CI/CD variables the jobs need.
- [`templates/gitlab/renovate.json`](templates/gitlab/renovate.json) becomes `renovate.json`,
  the runner's own update policy, hardened as on GitHub (*6. Harden the runner's own updates*)
  because the pipeline holds a token that writes to every project of the group. Every CI image
  is pinned by digest (`pinDigests`, the counterpart of `helpers:pinGitHubActionDigests`), no
  release is proposed before it is three days old (digest updates aside, which have no
  timestamp), and only Renovate's own minor and patch releases automerge — as MRs that wait for
  the dry-run job, never as digest updates, Tuesday to Friday rather than in the Monday window
  the rest of the config shares with the onboarding baseline. No custom manager is needed: the
  built-in `gitlabci` manager reads the image line.

For the runner to update itself, its project must pass its own gate: it lies under
`autodiscoverFilter` and carries the opt-in topic.

**The dry run gets its own, read-only token.** A merge-request pipeline runs whatever the
branch's `.gitlab-ci.yml` says, so any CI/CD variable it can read belongs to anyone who can push
a branch to the runner project. `RENOVATE_TOKEN` is therefore protected, which keeps it to the
default branch's schedule and web runs, and `renovate:dry-run` runs with
`RENOVATE_DRY_RUN_TOKEN` instead. It sets that token inline in its `script` rather than under
`variables`, because a project CI/CD variable outranks a job variable. The read-only token still
reads every project of the group, so keep the runner project's membership to the people who
administer the runner, and protect its default branch so only Maintainers push there. On
GitHub the exposure is the same for anyone with write access to the runner repository, whose
pull-request dry run receives the app's private key; that is why the repository stays private
and its collaborators few.

- **A token for github.com** (`RENOVATE_GITHUB_COM_TOKEN`, a read-only fine-grained token) lets
  Renovate fetch changelogs and release notes from github.com without hitting the anonymous
  rate limit; without it, PR bodies come out without release notes. Renovate also reads
  the older name `GITHUB_COM_TOKEN` and prefers it when both are set
  (`env.GITHUB_COM_TOKEN ?? env.RENOVATE_GITHUB_COM_TOKEN`), so set only one of them.
- **Automerge needs a Maintainer token.** A Developer token pushes branches and opens MRs
  without complaint, so the runner looks healthy, but GitLab protects a project's default
  branch with *Allowed to merge: Maintainers* by default, and Renovate merges as the token's
  bot user. Every automerge then fails and the MR stays open: lock file maintenance or patch
  rules, and also `vulnerabilityAlerts: { automerge: true }`, which is how a security fix
  merges outside the schedule. Give `RENOVATE_TOKEN` the Maintainer role from the start.
  The alternative, *Allowed to merge: Developers + Maintainers* on each project, loosens the
  rule for every human Developer as well. A Maintainer token can also change project
  settings, which is one more reason the variable stays masked and protected. Seen on a
  GitLab runner *(2026-11-07)*: its Developer token opened a site's security MR
  for astro, but could not have merged it, so the token was replaced by a Maintainer one.
- **Runner secrets live on the runner project.** A CI/CD variable on a group goes to the
  pipelines of every project under it. Unprotected, it also goes to every branch and MR
  pipeline there, so anyone who can push a branch anywhere in the group can read the
  runner's write token. Masking only keeps the value out of job logs. Put the token, the
  GPG key and the github.com token on the runner project. Values that are not secret, such
  as host rules that only name credential variables (`"password": "$NEXUS_PASS"`), go in
  `.gitlab-ci.yml` under `variables`, where GitLab expands the references. Delete a project
  variable of the same name in the same change, because it outranks the YAML. Seen on a
  GitLab runner *(2026-11-07)*: its Maintainer token sat on the top-level group, unprotected.
- **Prefer a group service account to a group access token** where the plan has service
  accounts (Premium and up). A group access token's identity is a bot user tied to that
  one token (`group_<id>_bot_<hash>`, named after the token). Recreating the token creates
  a new bot, so `gitAuthor` and the GPG key no longer match it, and projects whose push rule
  checks the committer (*Reject commits whose committer email is not one of your verified
  emails*, `commit_committer_check`) reject every Renovate push. On one runner that
  was 20 of 41 opted-in projects. A service account outlives its tokens. Make it a
  Maintainer of the group and give it two personal access tokens: `api` for
  `RENOVATE_TOKEN`, and `read_api` and `read_repository` for `RENOVATE_DRY_RUN_TOKEN`, which
  clones the projects it checks. *(Verified 2026-11-08: a GitLab runner's write token,
  scopes `api` and `read_registry` only, pushed signed branches and merged MRs.)* Leave its email empty so it keeps its noreply address, which
  counts as verified; a custom address has to be confirmed first. The runner with the 20
  rejecting projects switched to a service account on 2026-11-07. With a group access token, update `gitAuthor` in
  the same change as every recreated token.
- **The GPG key goes on through the API, after the tokens exist.** The UI has no GPG
  settings for a service account or a token's bot user, so the order is:
  1. Create the service account, make it a Maintainer of the group, and create both of its
     tokens.
  2. Generate the key in a throwaway keyring, with a UID of the service account's name and
     noreply email.
  3. Upload the public key with `POST /user/gpg_keys`, authenticated with the **write
     token** (`RENOVATE_TOKEN`, scope `api`). `/user` is whoever the token belongs to, so
     the key lands on the service account. The dry-run token cannot do it: `read_api`
     does not write. *(Verified 2026-11-07.)*
  4. Store the private key in `RENOVATE_GIT_PRIVATE_KEY`, the name Renovate reads for
     `gitPrivateKey`, so keep it without a `_B64` suffix: Renovate detects and decodes
     Base64 itself. Encode `--export-secret-keys --armor` with LF line endings.
  5. Delete the throwaway keyring.
- **Hidden variables are replaced, not edited.** To put a new token into a masked and hidden
  variable, delete it and create it again, setting *Masked and hidden* and the protected
  flag anew: protected for the write token, unprotected for the dry-run token. Recreating
  drops the description, so enter it in the creation dialog (at most 255 characters; see
  *Tokens expire* for what it says). A
  later `PUT` with only `description` keeps the value. Reading back cannot show that, since
  a hidden value never comes back, but the next runs do *(verified 2026-11-07: both tokens
  of a GitLab runner worked in the dry run and the scheduled run that followed such an
  update)*.
- **Check that commits come out Verified**, not merely signed: `glab api
  projects/<id>/repository/commits/<sha>/signature` on a Renovate commit must report
  `verification_status: verified`. `unknown_key` means GitLab knows no user with that
  public key. A push rule that rejects unsigned commits accepts such a commit, but the UI
  shows it as Unverified. Check a commit on a `renovate/` branch: the merge commits GitLab
  creates when Renovate automerges carry no signature at all, which is expected and passes
  the push rule. *(Verified 2026-11-08: after the switch to the service account, all six
  branch commits of the first run were `verified`.)*
- **Retry the job on failure.** gitlab.com occasionally answers a note write
  (`PUT`/`DELETE .../merge_requests/<iid>/notes/<id>`) with a transient 403. Renovate's HTTP
  client does not retry a 403, so one such answer aborts the whole autodiscover run, and a
  rerun succeeds unchanged. The template's `retry` automates that rerun; Renovate is
  idempotent, so a retried run duplicates nothing.
- **Tokens expire**, a service account's personal access tokens as well as group access
  tokens (at most a year). Put the expiry in a calendar, and in each token variable's
  description say what the token is and where it is renewed (*Renew under `<group>` >
  Settings > Service accounts*), so whoever renews it need not reconstruct the setup. An
  expired token fails every run and mails only the runner project's maintainers. Renewal
  is where the service account pays off: its new token acts as the same user, so renewing
  means replacing the CI/CD variable and nothing else. A renewed group access token is a
  new bot user, so the same renewal also needs a new `gitAuthor` merged before the next
  run and a GPG key that matches the new bot, or the committer-checking projects reject
  every push (*Prefer a group service account* above).
- **Set `ignorePrAuthor: true`, or a change of bot user orphans its merge requests.**
  Renovate keeps a project's MRs in a cache in the repository cache
  (`platform.gitlab.pullRequestsCache`) and syncs it with `scope=created_by_me` and
  `updated_after=<last sync>`. The cache resets only when its author key changes, and that
  key is the bot's name from `/user`, which Renovate never calls when `gitAuthor` is set:
  the key stays `null`, so a new bot user, whether a group access token recreated or a
  switch to a service account, resets nothing. The sync stops returning the earlier
  identity's MRs and their cached state stays `open` forever; they also count against
  `prConcurrentLimit`. When such an MR is closed while its branch remains, the branch worker
  finds the stale entry, fetches the real MR, sees it closed and throws `REPOSITORY_CHANGED`,
  so every run of that project ends with `repository-changed`: no dashboard update, no
  rebase, and a green pipeline. `ignorePrAuthor` (global-only, in the template) syncs every
  MR of the project instead. Three steps when the runner has already changed identity:
  1. Set `ignorePrAuthor: true`.
  2. List the earlier identities' commit emails in `gitIgnoredAuthors`; otherwise their
     commits make Renovate treat those branches as modified by someone and stop rebasing
     them.
  3. Reset the repository caches once after the merge. The option refetches only MRs
     updated since the last sync, so entries for MRs untouched since then stay stale. One
     ordinary run with `--repository-cache=reset` does it: Renovate ignores the stored cache
     and writes a fresh one. Start it from the UI (*Build → Pipelines → Run pipeline* on the
     default branch) if the job runs only on `schedules` and `web`: `glab ci run` creates
     an `api` pipeline, which such a job skips. A project may also refuse pipeline
     variables (*Minimum role to use pipeline variables: No one allowed*, seen on a runner
     project on 2026-12-14), and the *Run pipeline* page then offers no variables at all.
     Either set that minimum role to *Maintainer* for the one run (*Settings → CI/CD →
     Variables*, at the top of the section) and back afterwards, or merge the flag into the
     job and revert it after.

  Then expect Renovate to take the earlier identity's MRs over (GitLab shows a deleted bot
  as *Ghost User*): superseded ones are autoclosed, closed ones with a branch get the
  *Renovate Ignore Notification* comment and lose the branch. *(Seen 2026-12-14 on a GitLab
  runner after two token bots and a switch to a service account: 91 stale `open` entries in
  21 of 53 caches, 6 of 51 projects failing every run, some for a month; the option heals 40
  of the 91. Code read at Renovate 45.20.3.)*
- **Private Cargo registries need `allowCustomCrateGitRegistries: true`** in the runner's
  global config, on either forge. Renovate clones a Cargo registry's git index to look up
  its crates, and refuses to for any registry but crates.io unless this is set. The
  repository's config cannot set it, being a global option. Without it every crate from
  that registry fails its lookup, and the project's Dependency Dashboard shows *crate
  datasource: allowCustomCrateGitRegistries=true is required for git-cloning registries
  other than crates.io, bailing out* under *Repository Problems*, plus a *Package lookup
  failures* warning naming the crates. The run itself stays green. No extra credential is
  needed where the runner's token can already read the index repository (a project in the
  same group). The dashboard clears on the first **scheduled** run after the merge, not on
  the merge: the MR's dry run covers only the runner's own group. *(Seen
  2026-11-09 with three crates from a private ktra registry.)*
- **A private Docker registry needs a host rule** in the runner's config, on either forge.
  Renovate reads a registry's tags anonymously unless a host rule gives it credentials for
  that host. Without one, every image from the registry fails its lookup: the project's
  Dependency Dashboard lists the images as lookup failures, they get no updates, and the
  run stays green. Add one entry per registry host to the runner's host rules, in
  `RENOVATE_HOST_RULES` under `variables` in `.gitlab-ci.yml` on GitLab:

  ```text
  {"hostType": "docker", "matchHost": "<registry host>", "username": "$<USER_VARIABLE>", "password": "$<PASSWORD_VARIABLE>"}
  ```

  The entry only names the two credential variables, which live as masked CI/CD variables
  on the runner project (*Runner secrets live on the runner project* above). `matchHost`
  matches the host, not the account: a registry served under its own host name needs its
  own entry even when it takes the account another entry already uses. As with the Cargo
  registries, the proof is the first scheduled run after the merge. *(Seen
  2026-11-23: the run after the merge found updates for three images
  on two Nexus registries that had failed their lookups before.)*
- **The topic gate means two switches.** A project with a config but without the topic is
  skipped as silently as one without a config; say so in the runner's README, and check the
  project's topics first when Renovate seems idle there.
- **Verification** is the same three steps: lint (`glab ci lint`), validate `config.js`
  without `--no-global` and `renovate.json` with it, and a manual pipeline with
  `RENOVATE_DRY_RUN=full` set as a variable, reading the job log for the autodiscovered
  projects and the skip reasons. Then open a trivial MR that touches `config.js` and confirm
  `renovate:dry-run` runs on it. **A green dry run can have checked nothing:** read the
  `Discovered <n> project(s)` line. `Discovered 0 project(s)` passes as well, and that is
  what a Reporter dry-run token produces *(seen 2026-11-07 on a GitLab runner: 0 with a
  Reporter token, 41 with a Developer one)*.

## The debug log

Both templates keep the console at `info` and set `LOG_FILE`, so every run, scheduled ones
included, also writes a debug log as JSON lines, kept as an artifact for 14 days. Some of
what a runner does shows only at debug level: an update the release age holds forever for
lack of a release timestamp (`renovate-knowledge` → *A source without release timestamps
is held forever*), and the npm version that rewrote a lockfile. `renovate-config-audit`
reads that artifact. Without it, the audit has to rerun Renovate locally per repository,
and the job's console log searched instead finds no debug line and reads as "nothing
held". *(A GitHub runner on `LOG_LEVEL: info` with no log file, 2026-12-05.)*

- **GitHub:** `renovatebot/github-action` forwards only the variables its `env-regex`
  matches into Renovate's container, and `LOG_FILE` is not among the defaults; the template
  extends the expression. The file goes under `/tmp`, the one host directory the action
  mounts, and `actions/upload-artifact` keeps one `renovate-log-<owner>` per matrix job.
- **GitLab:** the file goes into the project directory, and the job's `artifacts` keep it.
- **Keep the runner repository private.** Renovate sanitizes tokens out of the log, but the
  log still lists the dependencies, file paths and branches of every repository the runner
  serves, and anyone who can read the runner's runs can download it.

## The audit annotation

GitHub only. A Claude cloud session that audits the Renovate setup (`renovate-config-audit`,
or a `renovate-merge` sweep in the cloud) cannot look up two things itself: a repository's
Dependabot settings, because the proxy between the session and GitHub refuses that request,
and the debug log, because Actions artifacts and logs are stored on a host outside GitHub
that the session does not reach. The runner's job can see both: it calls GitHub directly
with the app's token, and the log is still on its disk. So a step after Renovate's run
calls `scripts/report-audit.sh` there and publishes the result as an annotation titled
"Renovate audit", which the session can read. This happens on every run; no session has to start one.

- **What it says:** one line per repository with Renovate enabled: whether Dependabot alerts
  and Dependabot's own fix PRs are on, and which updates are held for lack of a release
  timestamp. It is a notice when alerts are on, fix PRs off and nothing is held, otherwise a
  warning, and it never fails the run. `unknown` means a value could not be read, never that
  it is fine.
- **How to read it:** `gh api repos/<owner>/renovate-runner/actions/runs/<run-id>/jobs` gives
  the job ids, `gh api repos/<owner>/renovate-runner/check-runs/<job-id>/annotations` the text.
- **Permissions:** none beyond step 2. *Dependabot alerts* and *Administration*, both read,
  cover the two settings.
- **Adding it to an existing runner:** the script, the workflow step *Report what a config
  audit needs*, and `scripts/**` under the workflow's `pull_request` paths. The step reads
  the file `LOG_FILE` names, so the debug log has to be set up first.

*(Verified 2026-12-29 on a runner with four accounts and eight repositories.)*

## Supporting files

| File | Becomes |
| --- | --- |
| [`templates/github/renovate.yml`](templates/github/renovate.yml) | `.github/workflows/renovate.yml` in the GitHub runner repository |
| [`templates/github/config.json`](templates/github/config.json) | `config.json`, the GitHub runner config |
| [`templates/github/report-audit.sh`](templates/github/report-audit.sh) | `scripts/report-audit.sh` in the GitHub runner repository |
| [`templates/github/renovate.json`](templates/github/renovate.json) | `renovate.json`, the GitHub runner's own update policy |
| [`templates/gitlab/config.js`](templates/gitlab/config.js) | `config.js`, the GitLab runner config |
| [`templates/gitlab/gitlab-ci.yml`](templates/gitlab/gitlab-ci.yml) | `.gitlab-ci.yml` in the GitLab runner project |
| [`templates/gitlab/renovate.json`](templates/gitlab/renovate.json) | `renovate.json`, the GitLab runner's own update policy |
