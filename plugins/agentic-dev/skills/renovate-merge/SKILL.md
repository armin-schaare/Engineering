---
name: renovate-merge
description: >-
  Sweep the open Renovate pull and merge requests a self-hosted runner opened, on GitLab and
  GitHub, like a senior developer in charge: discover them, keep to the user's personal
  repositories file (included, excluded, handed off to a colleague), read each repository's
  Renovate policy, assess each update (artifact-update problems, security majors,
  custom-manager drift, GitOps CRD migrations), merge the safe ones and land the rest —
  retry flaky jobs, fix red checks and migrate code on the Renovate branch, rebuild
  conflicted branches, tick rate-limited updates and tooling majors on the Dependency
  Dashboard, open config alignment MRs from renovate-config-audit — then verify the
  post-merge pipeline without mistaking infrastructure flakes or external statuses for
  broken code, report what waits for promotion, and label the resolved notification threads
  in Gmail. Asks only about scope, promotion, and framework or runtime majors. Use when
  asked to merge Renovate PRs or MRs or to run a Renovate sweep.
metadata:
  requires: >-
    agentic-dev-knowledge
    dev-essentials:renovate-knowledge
    git-essentials:github-knowledge
    git-essentials:gitlab-knowledge
    dev-essentials:renovate-config-audit
---

# Renovate Merge Skill

Sweeps what a central Renovate runner opened: discover → keep to the user's scope → read each
repository's policy → assess → merge → verify the post-merge pipeline → report what waits for
promotion → label mail → report. The sequence and every lesson below hold on both forges; how each step is
carried out on GitLab or GitHub is in one file per forge under
[`references/forges/`](references/forges/index.md), and each step names the heading there.
Renovate itself — the runner model, the opt-in, the dashboard, notification mail, promotion
branches — is the `renovate-knowledge` skill (`dev-essentials` plugin); read it for the *why*
behind a policy setting.

"PR" means a GitLab merge request or a GitHub pull request alike. A lesson told in GitLab terms
(an MR, a pipeline, a job) holds for the other forge's counterpart. In what you tell the user,
call each one by its forge's term: an MR in a GitLab repository, a PR in a GitHub one.

## Take charge: handle the open ends, don't list them

Run the sweep as a senior developer who owns the outcome: the goal is that the codebases in
scope do not fall behind, not that the user receives a list of what is wrong. Invoking this
skill is the user's request to merge, push fixes onto Renovate branches, open MRs, tick
dashboard checkboxes, assign and comment within the scope, so none of these needs a
question first. A sweep that ends with "needs attention" rows it could have worked on has
stopped too early. *(Changed on 2026-11-16: the first version of this skill reported such
rows and asked; the user answered every question with "handle it".)*

| Open end | What to do, without asking |
| --- | --- |
| Red job that never ran the code: a system failure, a cloud API race, an image pull error (§4) | Retry the job and judge the retry |
| Red check on a routine update | Fix it on the Renovate branch (§2, *A red check is work to do*) until it is green, then hand the MR to the user for review (rule below) |
| Major update in a repository in scope, with an MR open | Migrate the code on the Renovate branch, as for a red check. A library the user releases is safe to migrate: nothing reaches its consumers before a release and a bump on their side |
| Artifact-update problem | Read the cause, regenerate the lockfile on the branch, fix the cause in the config in its own MR |
| PR superseded by another (a lock file maintenance PR already moved the same package) | Confirm on the target branch's lockfile, close it with a comment naming the replacement |
| Branch in conflict after sibling merges | Start a runner run so the bot rebases it now (§3, *Siblings in conflict after a merge*), then merge when green; if the bot cannot, rebuild it (forge file) and hand the rebuilt MR to the user for review |
| The same tool bump open in several repositories | Merge one as a canary, verify what the others cannot test, then merge the rest (§3) |
| Update matching a Hand-off rule | Assign it and comment the findings (§2) |
| Dashboard: rate-limited updates, errored updates, majors of development tooling | Tick them (§2, *What to tick on the dashboard*) |
| Config audit differences | Open one alignment MR per repository; merge it when it holds only baseline settings, hand it to the user when it holds a choice of the sweep's (§1) |
| A defect met on the way (an insecure workflow, a broken check script) | Fix it in its own MR, apart from the bump |

Where a fix is more than the bump needs (a migration that changes a public API, a test whose
expectation changes), it still rides on the Renovate branch, and a comment on the MR says
what changed and why, for the user who reviews it. A change that is not part of
the bump gets its own branch and MR. The sweep merges neither.

What stays the user's decision, asked once and together at the end of the sweep with a
recommendation for each:

- **Scope**: a repository in neither list of the repositories file (§1).
- **Promotion** to a release branch (§5).
- **Majors of frameworks and runtimes** that are still behind the dashboard gate (§2).
- **An update the user's files mark for review by hand**: a Config deviations entry, a comment
  in the repository saying to bump deliberately. Review it, give a verdict with the
  evidence, and merge when the review finds nothing; ask only when it finds something.
- **Anything that changes a running cluster** with no Hand-off rule to route it: Helm chart
  and controller bumps. Propose the rule.

**Never approve an MR the sweep pushed a commit to or rebuilt.** The approval step of §3
is the user's review of the bot's work; on a branch that carries the sweep's own commit it
would be the author approving their own code. This is `agentic-dev-knowledge` §6, with the sweep's own exception for baseline-only config
MRs (§1, *Audit the configs in scope*). **Never merge it either**, even where the project requires no approval and the forge
reports it mergeable: get it green, then hand it to the user to review and approve, with a
recommendation. The same holds for an MR the sweep opened itself. In the sweep file's
*Waiting for you* table, give each
such MR its own row, whose first column is the MR's reference as a clickable
link (`[repo!n](url)`, never a bare reference): then what the sweep's commit changes (files, and whether library
or test code), the state of its checks, and the recommendation (merge, or what to look at
first). One verdict per MR; do not fold two repositories' cases into one paragraph because
they share a cause. A session's refusal to merge such an MR is a decision to respect, not
to route around through another tool or agent. *(An MR was once merged this way in a project
that required zero approvals; the user's rule since, 2026-11-16.)*

Give up on an open end only when it cannot move without something the session lacks (a
login, a cluster, a decision above), and then say exactly what is missing. Independent work
(a migration in one repository, config MRs in others, red checks in a third) can run in
parallel agents; keep merges into one repository in one hand, so they stay paced (§3).

## Keep the sweep file

A sweep runs for hours, across many repositories, with PRs changing state while the user
is elsewhere. Keep its state, all of it and nowhere else (§7), in a Markdown file the user can open at any time, the way
`maintainer-dispatch` keeps its hand-back: `.renovate-work/sweep-<monday date>.md` in the
directory the session runs in, excluded from git through `.git/info/exclude`, never committed.

- **In a cloud session, a private claude.ai page takes the file's place**
  ([`references/sweep-page.md`](references/sweep-page.md)), since a file there is gone with
  the VM. Everything below and in the later sections that is said of the sweep file then
  holds for the page.
- **Find the folder before writing anything.** It is where the earlier weeks' files are, not
  necessarily the directory the session started in ([`references/sweep-file.md`](references/sweep-file.md),
  *Where it lives*). When it lies in another directory than the session's, ask whether to
  move it here or keep it where it is; that is the one question asked at the start of a
  sweep. A sweep that just writes into the session directory starts a second history
  beside the first.
- **Create it in the week's first sweep, right after discovery (§1) and before any other
  work**: before reading a job trace, retrying a job or merging. Every PR goes in the table
  it belongs to; a PR not yet assessed goes under *In progress*. Later sweeps the same week
  update the same file; the first sweep of the next week archives it and starts a new one.
  *(On 2026-11-30 the file came only after the red pipelines had been read, in a folder
  the user did not work from, and had to be moved.)*
- **Rewrite it on every change of state**: a merge, a hand-off, a fix pushed, a review asked,
  a runner run started, an open end found or settled. Re-read it first, because the user
  edits it during the day. **Every rewrite includes a labeling pass** (§6, steps 3 and 4)
  **and a fresh discovery on every forge** (§1, *Discovery is not done once*), and the
  *Mail* section's pass time equals the status line's time: a rewrite whose two times
  differ is not finished. The user should never be the one to find an unlabeled resolved
  thread, or a PR the sweep has not listed.
- **No turn ends with the file behind the state.** The rule above slips in the short turns:
  a one-line reply to a monitor event ("`!<n>` merged"), a merge the user ordered in a
  sentence, a merge a background loop made, an MR that Renovate or a colleague merged, and
  a side task (a skill edit, a commit) taken up in the middle of the sweep. Each of these
  changes the state as much as a planned merge does. So before ending any turn that changed
  or learned of a change, rewrite the file and run the labeling pass, even when the reply
  is one line; several events in one turn make one rewrite. A message to the user cites
  the file, and its status line's time is the time of that message. *(2026-11-30: ten
  merges in 25 minutes were reported in chat only, and the user found the file at the
  state before them.)*
- **Keep only what is still to do in *Open ends***, and write each entry as the remaining
  action plus the context needed for it, without the history. Check every entry at each
  rewrite ([`references/sweep-file.md`](references/sweep-file.md), *What earns an open end*).
- **A forge swept in the cloud has a scheduled task**: check at every sweep that it exists and
  that its prompt is current ([`references/sweep-page.md`](references/sweep-page.md), *The
  scheduled sweep*).
- **It is settled** when its *Open ends* section is empty and nothing waits for the user or
  is still in progress; say so in its status line.

Location, template, the README index, what earns an open end, its numbering, user notes, and archiving:
[`references/sweep-file.md`](references/sweep-file.md).

## 0. Pick the forge and set up its CLI

The forge is the one the runner serves: a GitLab runner project, or a GitHub runner repository
acting as a GitHub App. A sweep across both runs this sequence once per forge and reports both
in one table. Open [`references/forges/gitlab.md`](references/forges/gitlab.md) or
[`references/forges/github.md`](references/forges/github.md) and run its *Setup*.

## 1. Find the *actually open* Renovate PRs

Forge file → *Discover*. On GitLab the inbox names the projects and `glab` gives the open
state; on GitHub, a search by the runner's app author gives both, and Gmail is not needed.
Whatever the route, the authoritative open/closed state comes from the forge, never from the
inbox: one PR generates many mails, and weeks-old "created" mails refer to PRs long since
merged (`renovate-knowledge` → *Notifications*).

### Discovery is not done once

The runners do not open their PRs at one moment. Each runs on its own schedule, the Monday
window spans several of its runs, and a run started by hand (§3) or a ticked dashboard box
(§2) opens more PRs in the middle of the sweep. So a discovery made at the start is a
snapshot, and the sweep repeats it:

- **On every rewrite of the sweep file**, rerun the forge file's *Discover* on **every**
  forge, not only the one being worked on, and put each PR not yet in the file under
  *In progress*. One sweep discovered once, at 07:13: the GitHub runner, which had
  not run yet in that window, opened eleven PRs and a new Dependency Dashboard at 09:00,
  and the sweep went on working on GitLab until the user found the mail. *(2026-12-07.)*
- **At the start, read when each runner runs next** (the GitLab schedule's `next_run_at`;
  the GitHub workflow's `cron` and its last runs) and name it in the status line. A runner
  that has not run yet in the window has not opened its PRs yet; an empty discovery on it
  says nothing. Check again after that run, with a background wait if no other event
  falls after it.
- **It is settled** only after a discovery made after the window's last scheduled run.

### Keep to the user's scope

A runner rarely serves only the user's repositories. One topic-gated GitLab runner listed
**163 open MRs in 28 projects**, most of them other teams'. Owner rights over a group do not
make another team's PRs the user's to merge. So filter the discovered list through the
user's scope **before** assessing, and leave everything outside it untouched: don't assess
it, merge it, assign it or comment on it.

The scope comes from the personal repositories file of `renovate-knowledge` → *The
repositories file*: `<user-data>/renovate/repositories.md`, its lists and their
meaning. In a sweep the lists act on a discovered PR as follows:

| List | Effect on a discovered PR |
| --- | --- |
| **Include** | Swept as usual: assess, merge the safe ones, ask about the rest |
| **Exclude** | Left alone. Exclude wins over Include |
| **Hand-offs** | Matching updates are assigned to the named person, and only that person, and not merged |
| **Config deviations** | Not reported by the config audit (*Audit the configs in scope*) |

- **The file exists:** say that it was loaded, with its path. Sweep the Include list minus
  the Exclude list. For the repositories with open PRs that match neither list, propose
  in or out from the signals below, ask once, and offer to add the answer to the file.
- **No file:** propose a scope for every discovered repository from the signals below, ask
  the user to confirm or correct it, and offer to write the result to the file, Exclude list
  included, so the next sweep skips the question.
- **The user narrows the scope mid-sweep** ("leave X alone"): obey it at once, and offer to
  record it in the file.

#### Proposing a scope from ownership signals

Four signals say whose a repository is. Collect them per discovered repository (forge file →
*Scope signals*), strongest first:

| # | Signal | Says |
| --- | --- | --- |
| 1 | The Renovate config's `assignees` or `reviewers`, visible as the assignees and reviewers of its open Renovate PRs | Who the repository has *declared* gets its updates |
| 2 | A CODEOWNERS file naming the user, or a team the user belongs to | Who must review changes |
| 3 | A **direct** membership with Maintainer rights or more (GitHub: a direct collaborator with admin or maintain) | The user was added to this repository, not just to a parent group |
| 4 | A local clone, i.e. a checkout under the user's working directories whose `origin` is this repository | The user works in it |

Turn them into a proposal:

- **In** when signal 1 or 2 names the user.
- **Out** when signal 1 or 2 names only other people. A repository that declares its
  maintainers and leaves the user out is someone else's, whatever the other signals say.
- Otherwise, **In** when both 3 and 4 hold, **Ask** when only one holds, and **Out** when
  neither holds.

Show the proposal as one table: repository, the signals found, the proposal. Ask about the
**Ask** rows and let the user correct the rest. The table is a proposal and the file is the
authority: never sweep a repository on signals alone without the user confirming.

Signals 3 and 4 are weak on their own, and signals 1 and 2 are often missing. On
2026-11-02, 2 of 13 discovered GitLab projects set `assignees` and none had a CODEOWNERS
file on its default branch. Memberships said nothing either: the user was a direct member of
none of the 13 and held Owner rights in all of them through the top-level group. That left
the clones, and they overshot: the user had a clone of create-web-backend and did not
maintain it. Where a repository in scope sets no `assignees`, suggest adding them (`renovate-knowledge` → *The baseline*, the assignees row). That makes signal 1 reliable from the next sweep on, and Renovate's mail then
reaches the maintainers.

Write the file only to the path above, never into the plugin directory.

### Read each project's Renovate policy before judging what you see

The list of open PRs is a *product* of the repo's policy, so read that policy before concluding anything from the list — above all before concluding "nothing pending". Fetch the config without cloning (forge file → *Read the policy and the dashboard*).

Five settings change how you run the rest of this skill:

| Setting | Why it matters here |
| --- | --- |
| `baseBranchPatterns` (formerly `baseBranches`) | The target branch is **whatever this says**, not necessarily the default branch. A Next.js app may target `develop` (`main` being release-only), so §4 must check *that* branch — checking the wrong branch reports a pipeline that has nothing to do with the merge. Where the target is an integration branch, §5 applies too. |
| `enabled: false` | The bot is **not running here at all**, so every open PR is an orphan it will never rebase or close — see the `enabled: false` section of [`references/forges/gitlab.md`](references/forges/gitlab.md), where the case was met; its reasoning holds on any forge. |
| `dependencyDashboardApproval` on majors, or `:approveMajorUpdates` | Those updates **never open as PRs** — see the dedicated check in §2. Security majors are the exception. |
| `groupName` / `groupSlug` | One PR carries **many** package bumps, so §2's per-PR "package → version" row becomes a set. Assess the riskiest member, not the first one in the email. |
| `prConcurrentLimit` | A capped queue means "3 open" can mean "more waiting". After merging, Renovate opens the next batch on its **next scheduled run**, not immediately — so a sweep that ends clean is only clean until then. |

**Who runs Renovate is worth knowing too.** A central runner owns the schedule, the token, and the host rules for private registries; the repo's config declares only its *update policy*, and holds no secrets (`renovate-knowledge` → *The central-runner model*). That is also the reason for GitLab's `--author` gotcha: the bot is a token on the runner, not a user in the project you are sweeping.

### Audit the configs in scope

Run `renovate-config-audit` (`dev-essentials`) on the user's **whole scope**, not only on the
repositories with open PRs: a repository with nothing open this week still drifts from the
baseline, and an audit costs only a few API reads per repository. Then open one alignment
MR per repository for the differences it reports, as `renovate-onboarding` describes
(validation included). Differences the repositories file records as Config deviations stay
untouched. What happens to each MR then depends on what it changes:

- **Only baseline settings** (lock file automerge, the release age, a renamed option): merge
  it once its checks pass. The baseline is the user's own decision, already made; reviewing
  it again per repository adds nothing.
- **Anything the sweep chose itself** (a value no baseline names, a new grouping, a rewrite
  of a whole config to the baseline): hand it to the user for review, as *Take charge* says
  for the sweep's own commits. Say in the MR which lines are baseline and which are choices.

The sweep file lists the MRs of both kinds. *(The user's rule since 2026-11-16, after five
baseline-only MRs had waited for review alongside the ones that needed it.)*

Two cases change how the alignment lands:

- **An alignment MR is still open from an earlier sweep.** Search the repository's open MRs
  for one that changes its Renovate config before opening another. Rebase it onto the
  current base and add the new differences to it, so the repository has one alignment MR,
  never one per week; say in its description what the latest audit added.
- **The repository lands config chores without an MR.** Where its house rules say so
  (a `CLAUDE.md` rule that a `renovate.json5` tweak goes straight to the working branch,
  or a repository the user solely owns, where work happens on `main`), an MR adds a merge
  and no review. Commit a baseline-only alignment directly on that branch and push it,
  after the validation and dry run `renovate-onboarding` describes, which then stand in
  for the MR's checks. A difference that holds a choice of the sweep's is not committed:
  it goes into the sweep file as an open end with the proposed lines, for the user to
  decide. *(2026-12-05: a website that lands configuration chores on its working branch
  without a pull request.)*

Do not stop the sweep for it. The exception is a difference that caused a problem in this
sweep, such as a missing npm bound behind an artifact-update failure: raise it with that PR
in §2, because fixing it is what unblocks the PR.

## 2. Assess each update

For each PR, judge whether the update is safe based on the release notes:

- **Routine/safe**: patch bumps, "version bump only" entries, minor bug fixes, SDK client updates, additive (non-breaking) feature fields.
- **Needs attention**: major version bumps, breaking changes, removals, security advisories, unusual changelog entries, an **"⚠️ Artifact update problem"** comment from Renovate ("You probably do not want to merge this MR as-is"), or a **Flux/GitOps-controller update that may require migrating existing manifests** (see the dedicated check below).

> **An artifact-update problem does not make the MR look broken — it makes it look small.** Renovate drops whatever it could not regenerate and opens the MR with the remainder, so the diff is clean, CI is green, and it merges without complaint. One grouped MR carried **3 of its 33 intended packages** — only the Docker and CI image bumps, which need no lockfile — while `next`, `prisma`, `ai`, `zod` and 26 others silently fell out. Cross-check the MR against the package list the Dependency Dashboard shows for that branch under `## Open`; a short diff on a grouped MR is the symptom. Merging it is not harmful, but it banks 3 updates and leaves the group wedged until the root cause is fixed, so fix that first.
>
> Read the comment for the real cause instead of just flagging it. A recurring one is npm's `EOVERRIDE`: an `overrides` entry restating a direct dependency's spec literally (`"nodemailer": "^9.0.5"` beside `"nodemailer": "^9.0.5"`) is rejected the moment the two would diverge, which is exactly what a bump does. The fix is npm's self-reference syntax, `"nodemailer": "$nodemailer"`, which keeps the pin but tracks the direct dependency.
>
> Another is npm's `EALLOWREMOTE` ("Fetching packages of type "remote" have been disabled", naming a plain `registry.npmjs.org` tarball). The runner updated the lockfile with npm 12, which refuses the `bundleDependencies` entry of `@tailwindcss/oxide-wasm32-wasi`; **expect it in every Tailwind 4 repository that does not bound npm**, not just the first one (`renovate-knowledge` → *The runner picks the package manager that writes the lockfile*). Confirm the version in the runner's debug log (`"toolName":"npm"` … `"resolvedVersion"`) and reproduce with `npx npm@<that version> install --package-lock-only --ignore-scripts` (fails) beside `--allow-remote=all` (succeeds). Unblock the MR by pushing a lockfile regenerated with an npm below 12. Fix the cause in the same repository with the `engines.npm` bound and rule from that section, and check the other Tailwind 4 repositories on the runner for the same gap. The MR's `build` job then fails on `npm ci` because the lockfile is out of sync with `package.json`, which is the same problem and not a second one. *(Seen on an Astro site's major update, 2026-11-07.)*

> **A major PR in a repository whose policy holds majors for approval is a security fix until shown otherwise.** `vulnerabilityAlerts` bypasses the dashboard gate (`renovate-knowledge` → *Security fixes bypass major approval*), so the PR arrived because of an advisory, not by accident. Flag it **⚠️ Needs attention** all the same: it is a breaking upgrade nobody scheduled, and it needs the major-upgrade reading, not the patch reading. Where the repository automerges all security fixes (the onboarding baseline, unless narrowed to patches), a security major whose checks passed is **already merged** and never shows up as open: list the default branch's commits since the last sweep whose subject ends in `[SECURITY]`, and give the majors among them the same reading, reporting any that need follow-up.

> **A group whose pattern misses the core package splits a lockstep family.** `matchPackageNames: ["ai-sdk", "@ai-sdk/*"]` groups the provider packages but not the core library, which is published as `ai`. The providers moved alone, a new `finishReason` value appeared in their types that the older `ai` did not accept, and `test:types` and `build` failed, while the `ai` bump sat in "Awaiting Schedule" on the dashboard. When a grouped MR fails on type mismatches across one vendor's packages, check that the group's patterns cover every package of the family before reading the failure as a breaking change; the fix is the pattern, not the code. *(2026-10-24.)*

### A red check is work to do, not a finding to report

When a PR's own checks fail on an update that is otherwise routine, prepare the fix in the
same sweep instead of listing the PR as "needs attention" and moving on:

1. **Reproduce locally on the PR branch**, in a worktree off `origin/<renovate branch>`, with
   the repository's own package manager (a `pnpm-lock.yaml` means `pnpm install
   --frozen-lockfile`; `npm ci` fails there with `EUSAGE`), running the failing job's command.
2. **Reduce it to its trigger.** Bisect the failing file (drop halves of the template, the
   script, the wrapper elements) until a few lines reproduce it, then read the release notes
   of the bumped version against that trigger. A minimal repro tells a regression in the tool
   from a real breaking change in the code, and it is what an upstream report needs.
3. **Apply the smallest change that passes on both versions**, with a comment naming the tool
   version and the trigger, so it can be dropped once the tool is fixed. Where no code change
   is reasonable, hold the version (`allowedVersions`) in a separate config PR instead.
4. **Push it onto the Renovate branch** as a signed commit, which is how the fix rides in the
   same PR. Renovate then stops rebasing that branch, since someone else committed to it.
   Once the checks pass, hand the PR to the user for review with a recommendation
   (*Take charge*); do not approve or merge it.

Offer an upstream issue for a tool regression; do not file it unasked.

> **Example — vue-tsc 3.3.14 and a `//` in a static attribute.** A Vue component library's
> vue-tsc update failed `build` with 36 `TS2339: Property 'value' does not exist` errors, all on one
> `reactive()` binding in `ComponentsView.vue`. Nothing in the diff touched that file. The
> bisect ended at `<ConfigProvider app-url="https://example.com/">` wrapping the page:
> vue-tsc 3.3.14 types every reactive binding used in a slot below a static attribute
> containing `//` as a ref and checks `.value` on it; `app-url="a//b"` reproduces it, a
> single slash does not. Binding the URL from a script constant (`:app-url="appUrl"`) passes
> on 3.3.13 and 3.3.14. *(2026-11-10.)*

### Updates the window could not open pile up behind the next one

Read each dashboard's "Rate-Limited" section in the sweep. An update listed there after the
Monday window has closed waits a whole week, behind the next week's updates; if the same
updates sit there sweep after sweep, the repository's capacity is too small for what it
gets. Do both: tick the dashboard's "create all rate-limited PRs" checkbox, so this week's
updates do not wait for the next, and put the config fix into the repository's alignment
MR (§1), so the checkbox is not needed again.

**The fix is grouping, never a higher `prConcurrentLimit`.** Group the non-major updates per
ecosystem, as `renovate-knowledge` → *The week-after-week pile-up* shows, and leave
`prConcurrentLimit` at its default of 10. Do not propose another number for it, not 5 to
keep the noise down and not 20 or 30 to clear the queue: the cap is not the lever. A higher
cap clears the queue but keeps one PR per update, each with its own pipeline and a rebase
after every sibling merge; a lower one makes the pile-up grow every week. Three repositories
sat at exactly 10 open MRs with 15, 7 and 2 updates rate-limited behind them; the sweep's
first fix raised the cap to 30, 20 and 20, numbers nothing justified, and the user had it
replaced by grouping. *(2026-11-16.)*

### Majors gated behind the Dependency Dashboard are invisible to an MR sweep

`"matchUpdateTypes": ["major"]` + `"dependencyDashboardApproval": true` is a common and sensible policy — breaking upgrades are held back so they get done deliberately instead of landing in an automated MR. The consequence for *this* skill is easy to miss: those updates **never appear as open MRs**, so a sweep built on the open-PR list reports "all clear" while a stack of pending majors sits behind checkboxes. The severity inverts, too — the updates this workflow never sees are exactly the ones that matter most.

When §1 shows the policy uses it (`:approveMajorUpdates` is the one-preset form), also read the dashboard issue (forge file → *Read the policy and the dashboard*).

#### What to tick on the dashboard

The gate exists so that breaking upgrades are done deliberately, and a sweep that is ready to
migrate the code is doing them deliberately. So tick what the sweep can land, and leave what
needs a decision. A ticked box opens an MR on the bot's next run, which this sweep or the
next one then works on like any red check (forge file → *Read the policy and the dashboard*
for how to tick through the API).

| Dashboard entry | Tick? |
| --- | --- |
| Rate-Limited: "create all rate-limited PRs" | Yes |
| Errored: the retry checkbox | Yes, once; if it errors again, read the runner's log |
| Pending Approval: majors of development tooling (TypeScript, linters and their plugins, test runners, bundler plugins, type packages that follow them) | Yes |
| Pending Approval: majors of frameworks and UI libraries, of a language runtime or package manager (`node`, `pnpm`, a base image), of a database or other service image | No. List them for the user with a recommendation |
| Pending Approval: majors of an `overrides` entry pinned for a security reason | No. The pin has its own reason; read the comment beside it |
| Pending Approval: Helm charts, controllers | No, unless a Hand-off rule routes the resulting MR |
| Pending Status Checks | No. Ticking bypasses `minimumReleaseAge` |
| "Create all pending approval PRs at once" | Never |

Keep the number in proportion: the bot opens every ticked update at once, and each one is a
pipeline and possibly a migration. Record what was ticked and what was left in the sweep file's
*Dashboards* section, as two lists apart from the merged MRs.

### customManager-linked files — did every linked file actually move?

A repo may teach Renovate that a version lives in more than one place — e.g. a Next.js app keeps `@playwright/test` in lockstep across `package.json`, the `PLAYWRIGHT_IMAGE` tag in `.gitlab-ci.yml`, and `ARG PLAYWRIGHT_VERSION` in `.devcontainer/Dockerfile`, via a `customManagers` regex entry. Such an MR is deliberately its own group (a bump moves the CI runner image, not just a library), and it needs one check the plain library bumps don't:

**Confirm the diff touches every file the customManager claims to cover.** The manager matches by regex against a literal line format, so an unrelated edit to that line — a reformat, a renamed variable, a moved image registry — silently stops the match. Renovate then updates `package.json` alone, CI stays green, and the pinned image drifts from the library it is supposed to track. That is the same failure shape as the Flux case below: invisible to the pipeline, visible only later as a confusing environment mismatch.

If a linked file is missing from the diff, don't merge as-is — the regex needs repairing in the same change, or the drift is reintroduced by the very mechanism meant to prevent it.

**A value derived from the version never moves on its own.** A customManager rewrites the
version it matched and nothing else, so a checksum or integrity hash beside it goes stale on
every bump. One site pins the Sveltia CMS bundle in `public/admin/index.html` by URL
and by `integrity="sha384-…"`; each bump moves the URL, and the repository's `check:sri`
script fails the PR until the hash is recomputed. That fix is routine: compute the hash
yourself from the file the URL serves (`curl -sL <url> | openssl dgst -sha384 -binary |
openssl base64 -A`), confirm it equals the one the check prints, and push it onto the
Renovate branch. Then read the release notes for what the pin no longer covers: Sveltia
0.262.0 moved a library the site uses out of the hashed bundle into a script fetched from
the CDN at run time. *(Seen on two Sveltia updates of one site, 2026-11-16.)* Since
Sveltia 5.4 the bundle also imports chunks no hash covers, and that site now installs it
as an npm package instead (`sveltia-cms-scaffold` → Phase 2), which retires both the
custom manager and the hash; the rule still holds for any other hashed URL.

### No customManager at all — the toolchain image nobody linked

The check above assumes a `customManagers` entry exists and asks whether it still fires. The worse case is the repo that never had one, because then nothing is even *claiming* the two should match, and the failure is invisible for a second reason: **the version can move without appearing in the manifest diff at all.**

One web app declared `"@playwright/test": "^1.60.0"` and pinned `mcr.microsoft.com/playwright:v1.60.0` in `docker-compose.yml`, with `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1` and `PLAYWRIGHT_BROWSERS_PATH=/ms-playwright` — so browser binaries came only from the image. A grouped devDependencies MR moved the library to 1.62.1 **inside its caret range**, i.e. purely as a lockfile resolution. Its `package.json` diff showed one unrelated `eslint-config-next` bump; the breaking change was nowhere in the readable half of the diff. `test:integration` then failed with:

```text
Error: browserType.launch: Executable doesn't exist at
  /ms-playwright/chromium_headless_shell-*/chrome-headless-shell
  current: mcr.microsoft.com/playwright:v1.60.0-noble
  required: mcr.microsoft.com/playwright:v1.62.1-noble
```

So the detection rule is the opposite of the one above — **read the lockfile, not the manifest.** Whenever a repo pins a toolchain image (Playwright, Cypress, a language runtime, a browser) beside a range-declared library of the same name, compare the resolved lockfile version against the image tag:

```sh
grep -A2 "'@playwright/test':" pnpm-lock.yaml     # specifier vs. resolved version
grep -n 'image:.*playwright' docker-compose.yml   # what the runner will actually pull
```

A red `test:integration` on a devDependencies group is this until proven otherwise; diagnosing it from the `package.json` diff will tell you nothing is wrong.

**Fix the instance and the cause.** The instance is a one-line image bump that must ride in the *same* MR as the library — verify the tag exists first (`curl -s https://mcr.microsoft.com/v2/playwright/tags/list`), and keep the flavour convention already in the file rather than the one the error message quotes. The cause is the missing `customManagers` entry; adding one converts this class of failure into the (much louder) case in the previous section. Two things that entry needs and are easy to miss:

- **Disable the built-in manager for that image**, or two managers claim the same line — `docker-compose` by image tag, your regex by npm version — and can bump it independently, recreating the drift. Scope it to the one image so the file's other images stay managed:

  ```json5
  { matchManagers: ["docker-compose"], matchPackageNames: ["mcr.microsoft.com/playwright"], enabled: false }
  ```

- **Place the grouping rule after any `matchDepTypes` rule** that would otherwise swallow the package; later `packageRules` win. State `automerge` explicitly there too — the image half of the group carries none, so an inherited `automerge: true` would be quietly ineffective.

### Flux / GitOps-controller updates — does the bump require migrating the existing manifests?

Flux (and similar GitOps controllers) routinely ship **breaking CRD-schema or commit-template API changes inside an ordinary-looking version bump**. These are the most dangerous Renovate updates because they are **invisible to the post-merge CI pipeline** (Section 4): the manifests still parse, CI goes green, and the breakage only surfaces later as an **in-cluster reconcile failure**. So a Flux MR needs this extra pre-merge check that the other updates don't.

An MR is a Flux/GitOps update when it bumps any of:

- Flux controller images (`ghcr.io/fluxcd/{source,kustomize,helm,notification,image-reflector,image-automation}-controller`), the `flux2` / `flux-instance` Helm release, or the `fluxcd/flux2` release;
- any other reconciler whose custom resources you author by hand (Argo CD, cert-manager, External Secrets, …) — a CRD `apiVersion` bump can drop fields your manifests still use.

For such an MR, **before merging**:

1. From the target version's release/upgrade notes, list any **CRD `apiVersion` bumps** and **template/field renames or removals**.
2. `grep` the repo's manifests for those old fields. If any existing manifest still uses a construct the new version renamed or removed, the bump **requires a manifest migration in the same change** → flag it **⚠️ Needs attention**, do **not** merge as-is, and offer to prepare the migration (a follow-up MR, or push the fix onto the Renovate branch before merging).

Scan the repo without cloning it (forge file → *Search a repository*).

> **Canonical example — learned the hard way:** a Flux image-automation bump removed the `.Updated.*` commit-template data in favor of `.Changed.*`. Every `imageupdateautomation.yaml` `commitTemplate` still using `.Updated.Files` / `.Updated.Objects` / `.Updated.Images` silently stopped committing image updates until migrated to `.Changed.FileChanges` / `.Changed.Objects` (with per-object `Changes`; `.Updated.Images` dropped). CI stayed green the whole time — the only symptom was image automation going quiet in-cluster. Scan for this specific footgun (search for `.Updated.`) before merging any Flux image-automation bump.

> **Second example — RBAC narrowed under a working feature.** Flux 2.10.0 removed `create` on `serviceaccounts/token` from the `crd-controller-flux-system` ClusterRole ([fluxcd/flux2#6139](https://github.com/fluxcd/flux2/pull/6139)). Any cluster running a controller with `--feature-gates=ObjectLevelWorkloadIdentity=true` depends on it: there, every `ImageRepository` with `serviceAccountName` and `provider: aws` would have stopped scanning ECR, with CI green and no alert. Two repositories had it; a scoped ClusterRole merged first unblocks the bump. So step 1 above includes the **RBAC diff of `gotk-components.yaml`**, not only CRD and template changes: for every removed rule, find what still uses it — the `flux-system` `kustomization.yaml` patches (feature gates, extra args) and the objects that name a `serviceAccountName`.
>
> **Search the files, not the forge's code search.** GitLab's blob search returned nothing for `provider: aws` in a repository with 14 ImageRepositories that all set it, and an all-clear was nearly given on that basis. Read the manifests (`git grep` on a fetched clone, or the files API on known paths), and where a cluster is reachable, count the live objects too: `kubectl get imagerepositories -A -o json | jq` by `serviceAccountName`. *(2026-11-09.)*

Keep the assessments as a working list of your own:

| PR | Project | Update | Assessment |
| ---- | --------- | -------- | ------------ |
| !NNN / #NNN | project-name | package → vX.Y.Z | ✅ Safe / ⚠️ Needs attention |

The table is a working list, not a hand-over, and it is not shown in the conversation: each
PR's state goes into the sweep file's tables (§7). Merge the safe ones, and work on each
"needs attention" row as *Take charge* says until it is merged, handed off, or blocked on
something named there as the user's decision. Do not stop to ask in between.
A PR that matches a **Hand-off** rule in the repositories file is neither: assign it to the named
person and don't merge it, even when it is safe. That person decides. Leave the assessment
in a comment on the PR when it holds findings the assignee would otherwise redo (forge file →
*Assign and comment*). A handed-off PR is then done on the user's side and its threads get
the `Done` label (§6).

## 3. Merge safe PRs

Forge file → *Merge*. On GitLab that is approve, then merge keeping the merge commit; on GitHub there is no approval step, so read the PR's checks yourself before merging.

**Read the repository's house rules before its first merge in a sweep, and hold them
against its Renovate config.** A `CLAUDE.md`, `AGENTS.md` or `CONTRIBUTING.md` on the default
branch may reserve merges for a named person, fix the merge method, or require a local test
run first. Such rules are often older than the repository's Renovate onboarding, and then they
contradict it: "never merge a Renovate PR without approval" beside a config that automerges
security fixes and lock file maintenance. Do not follow a contradicted rule blindly, and do not
override it silently either:

- **Where rule and config agree**, follow the rule.
- **Where they contradict**, surface it as an open end: quote the rule and the config line,
  and say which one should win and why (usually the config, which is the later and more
  specific decision). Then propose the adjustment of the rule the way the repository lands
  changes: on a shared repository, a PR with the co-maintainer the rule names as reviewer;
  on a repository the user solely owns, a commit on its working branch. First search the open
  PRs for one that already changes the rule, and extend that one instead of opening a second.
- **Until the adjustment lands**, the PR the rule covers waits for the person the rule names,
  or for the user's explicit go, given with the contradiction in front of them.

*(2026-12-16: five green security PRs merged in a co-maintained repository newly taken into
scope. Its `CLAUDE.md` reserved merges for the co-maintainer, a rule written before the
config that automerges security fixes. The user's verdict: the rule was out of date, and the
sweep should have surfaced the contradiction and proposed the update instead of either
obeying or ignoring it.)*

### Pace the merges when the target branch has an expensive pipeline

Every merge fires a fresh pipeline on the target branch, so merging N MRs
back-to-back puts N of them on the runners **concurrently**. Where that pipeline
is heavy — a full compile plus a fan-out of deploy jobs — the burst can exhaust
the shared runner pool, and jobs then die of **resource starvation rather than
anything in the diff** (see §4). Merging four MRs into
a backend infra repository at once (Rust build + CDK deploys per pipeline)
reproduced this twice in one sweep.

So for such a repo, **merge its MRs one at a time and let each pipeline start
before the next**. Cheap pipelines (a lockfile bump, a lint-only check) do not
need this. The cost of getting it wrong is not a broken branch — every pipeline
here self-healed — but a red pipeline that takes real effort to diagnose and
reads, wrongly, as the dependency bump's fault.

### One bump in several repositories: merge a canary first

A tool that several repositories pin (a deploy CLI, a CI image) arrives as the same MR in
each, and often the MR pipeline does not run the tool at all: only the deploy after the
merge does. Merge one, verify there what the MR pipeline could not show, and merge the
others after that.

**Pick a canary whose post-merge pipeline really runs the tool.** A `@bunny.net/cli` bump
was open in three website repositories. The first choice was the user's own site, and its
deploy job turned out to be skipped on every push, because the variable naming the live site
was not set yet: a green run there would have proven nothing. Read the workflow's conditions
(`if:`, `rules:`, the variables they test) and the last few runs on the target branch
before choosing. *(2026-11-16.)*

### Siblings in conflict after a merge: start a runner run, don't wait for the schedule

Merging one Renovate PR changes the lockfile under every open sibling in the same repository,
and those siblings turn to *conflict* with green checks. Only Renovate rebases them: it does so
for a conflicted branch on its next run, outside the repository's schedule too
(`updateNotScheduled` defaults to `true`). Waiting for the scheduled run can take hours and
splits the sweep across them.

So when the merges in a repository are done and siblings are left in conflict, start a
runner run by hand (forge file → *Rerun the runner*), wait for it to finish, then merge what
it rebased: a PR that is green and still carries only Renovate's commits, under the usual
rules. Two things make that safe without asking:

- **After the repository's schedule window has closed, a run opens no new PRs.** It only
  rebases, retries and automerges what is open. Within the window it may also open new PRs,
  which the sweep then handles like the rest.
- **Order the merges so the run is needed once.** A lock file maintenance PR conflicts with
  every package PR beside it, and they with it. Merge the package PRs first; lock file
  maintenance, which automerges in the baseline, follows on the same run once rebased.

Do not tick a conflicted PR's rebase checkbox to speed it up: the box is read by the next run
too, so it changes nothing about the timing. Before a run started by hand, check that the
runner is not running already, so two runs do not rebase the same branches at once.
*(Two PRs, conflicted after two others merged, were rebased within
minutes by a run started by hand instead of at the next scheduled run, 2026-11-16.)*

## 4. Verify the post-merge pipeline (don't cry wolf)

Each merge to the target branch triggers a fresh pipeline there — where "target branch" is the repo's `baseBranchPatterns` (§1), not its default branch. A red one is often a **transient infrastructure flake** (e.g. a Docker Hub `docker:*-dind` image-pull error), not a problem with the dependency bump. Before alarming the user, list the target branch's pipelines and read the failed jobs' log tails (forge file → *Verify*), then compare:

- A job with `allow_failure: true` (e.g. a `security-scanning:report` aggregator) does **not** fail the pipeline — note it but don't treat it as blocking.
- If the **same** `allow_failure: false` job **succeeds in a later merge pipeline** on the same branch, the earlier failure was transient and self-healed. Report that the branch ended green; no follow-up needed.
- Only escalate if a real (`allow_failure: false`) job fails for a reason tied to the dependency change.

### Red pipeline, but no job failed — it is an external status

A forge's job list is **not exhaustive**, and when it comes up empty the natural conclusion — "GitLab is confused" or "the status is stale" — is wrong. A pipeline can also carry *commit statuses* posted over the API by outside tools. They fail the pipeline exactly like a job, but the job list never returns them (on GitLab they sit in a synthetic `external` stage that only GraphQL shows). The same grouped MR showed `status: failed`, `yaml_errors: null`, seven jobs all `success`, and nothing anywhere to explain it.

Renovate itself is the usual poster, under the name **`renovate/artifacts`** — so this red is the artifact-update problem from §2 reported as a pipeline status, not a CI failure. Read them through the forge file's *External statuses*.

The second one is **`renovate/stability-days`**, which keeps a pipeline *running* rather than red: an `external` stage with a paused-looking status that looks like a job waiting for a runner. No runner is involved. Renovate posts it as pending while an update has not reached `minimumReleaseAge`, and replaces it on a later run. On a **lock file maintenance** MR it never clears, because that update has no release timestamp and `minimumReleaseAgeBehaviour` defaults to `timestamp-required` (`renovate-knowledge` → *Lock file maintenance under a release age stays pending*). With *Pipelines must succeed* on, the MR then cannot merge at all. Fix the config, then have Renovate recreate the branch (the MR's rebase checkbox): the stale status stays on the old head. Seen on three projects of one runner *(2026-11-09)*.

The reporting consequence matters as much as the diagnosis: **do not report this as "CI is failing".** The repo's own tests passed. Say that the pipeline is red because Renovate flagged an artifact problem, and point at the fix — otherwise you send someone hunting a test failure that does not exist.

### `(system failure)` — read the trace, not the job name

The most misleading flake is the one that **fails a job whose name implies your
code is wrong**. A `check:lint` or `build:build` failure reads as "the bump broke
the build" — but when the runner pod never started, the job never ran at all.
GitLab still reports it as that job failing.

Grep the trace tail for these signatures before drawing any conclusion:

| Signature | What actually happened |
| --- | --- |
| `ERROR: Job failed (system failure): aborted: terminated` | runner reclaimed the job mid-execution |
| `prepare environment: ... error dialing backend: remote error: tls: internal error` | pod never finished starting |
| `0/N nodes are available: ... Insufficient memory` | k8s could not schedule the runner pod at all |
| `Job failed (system failure): ... exit code: 137, reason: 'OOMKilled'` | the job ran out of the runner's memory limit |

All of these mean **infrastructure**, not the dependency. Retry the job. But when the same
job fails this way **again and again**, the retry only hides a cause that is the
repository's to fix: count the job's results per runner (`glab api
"projects/<path>/jobs?per_page=100"`, grouped by `.runner.description`). In
a component library the Cypress shards were OOM-killed in 3 of 4 runs on the smallest
runner class and passed every run on the three larger ones, because the job's only tag,
`cloud`, matched every class; a tag for the regular class fixed it (2026-11-16). Open that fix as its own MR, and say in the report that the earlier reds were
this. Note that GitLab
auto-retries *some* system failures and not others, so one such job can recover
on its own while an identical one in a sibling pipeline stays red — do not read
that asymmetry as evidence that the red one is real.

Confirm self-heal the same way as above: check whether that job passes in a
**later** pipeline on the branch. Judge the branch by its **latest** pipeline; an
older red one that a later green one supersedes is not a follow-up item. Say
plainly which pipeline the verdict rests on.

> **A green pipeline does not clear a Flux/GitOps bump.** Breaking CRD-schema or commit-template changes (Section 2) fail at *in-cluster reconcile time*, not in CI — the post-merge pipeline can be fully green while image automation or a Kustomization is silently broken. For Flux MRs, the manifest-migration check in Section 2 is the real guard; this pipeline check is necessary but not sufficient.

## 5. Report what waits for promotion

Where the target branch is an **integration branch** (`develop`, `preview`) that feeds the release branch by promotion, a merged Renovate PR is not a release (`renovate-knowledge` → *Promotion branches*). For each such repository, list what this sweep merged that has not reached the release branch yet:

```bash
git log --oneline origin/<release-branch>..origin/<integration-branch>
```

Report it as **waiting for promotion**, together with anything else on the integration branch that promotion would ship. **Never promote on your own**, not even "just the dependency bumps": promotion ships everything on the branch and is the maintainer's decision. Ask once, for all such repositories together, with the list above. On a yes, promote the way the repository documents it (its README or CLAUDE.md); where the release branch is strictly behind, a fast-forward (`git push origin origin/<integration-branch>:<release-branch>`) ships the branch in one piece and keeps the commits' signatures. Then verify the release branch's pipeline as in §4.

## 6. Label the resolved notification threads in Gmail

On GitHub this step is optional, since discovery did not need the inbox: skip it when Gmail is not connected, and say so in the report.

A PR is resolved **for the user** once nothing on it waits for them, and its Gmail notification threads are then safe to delete:

- it is merged or closed;
- it is **superseded** by another PR: close it with a comment naming the replacement, so the bot stops updating it;
- it is **handed off** under a Hand-off rule (§2), or waits only on someone else, such as a fix PR waiting on its reviewer.

The forge mails the user again when such a PR moves, and the new mail lands in the same thread, **without the label**: `label_thread` labels the messages the thread holds at the time, not later ones. A merged PR's thread therefore comes back unlabeled with its "merged" mail, a pipeline mail, or the semantic-release bot's "included in version" comment, often after the user has already deleted the earlier messages. So every pass searches the whole period, not only the PRs resolved since the last pass, and labels each resolved thread again; that is harmless. **Start the period a day early, `after:<sunday>`.** Gmail does not evaluate `after:` at midnight of the user's time zone, and the runners open the week's PRs right after midnight: `after:2026/12/07` left out every MR-creation mail sent between 00:05 and 00:35 CET that Monday, seventeen threads of merged MRs. The thread's state on the forge decides the label, so the extra day costs nothing. *(2026-12-07.)* Two things make the search misleading: **it catches up with a label change late**, so a thread labeled minutes ago can still match `-label:Done`; and it matches a thread as soon as one of its messages lacks the label. `get_thread` shows each message's `labelIds`. *(2026-11-30: the semantic-release comments of 15:21 brought eleven labeled threads back unlabeled; earlier the same day, seven threads matched `-label:Done` only because the search lagged.)* A PR that still waits on the user (a failing check to fix, an update to assess, a held update to decide) stays unlabeled. **Do not delete mail** — instead tag the threads with a top-level `Done` label so the user can filter and bulk-delete on their own terms. (`Done` is intentionally generic — not `GitLab/Done` — so the user can reuse it for other resolved-mail cleanup; the forge is already obvious from the subject line.)

1. Find or create the label. `list_labels` → find the `labelId` whose `name` is `Done`.
   - If absent, `create_label` with `displayName: "Done"` and a green background (`#16a766`) — reads well as a "resolved" color.
2. For each PR resolved for the user, find its notification thread(s) and apply the label:
   - `search_threads` with the forge file's *Mail* query for that PR's number;
   - `label_thread` with `labelIds: ["<Done labelId>"]` for each matching `threadId`.
3. **Label every resolved thread of a repository in scope, whoever's work it is.** The test is the thread's state, not its author: a PR merged or closed, an issue closed, a pipeline mail whose branch has since gone green or been merged — from Renovate, from the sweep, from a colleague, from the user's own work outside the sweep. Leave unlabeled what is still open (an open PR or issue, a red pipeline nothing has fixed) and every thread of a repository outside the scope (§1). Work from the inbox, not from the sweep's own list: search all forge mail since Monday without the label, **one search per forge sender the sweep covers** (each forge file's *Mail*: `from:gitlab@mg.gitlab.com`, `from:notifications@github.com`), read each thread's PR, issue or pipeline state on the forge, and label the resolved ones. A thread about a PR the sweep file does not list is a missed discovery: put the PR in the file and work on it. *(2026-12-07: every pass searched GitLab's sender only, and eleven GitHub PRs went unseen for an hour.)* The sweep's own PRs leave few threads, because the forge sends no mail about the user's own actions: what arrives is another bot's comment (a semantic-release "included in version" note) or a pipeline mail for the branch. *(Until 2026-11-30 the rule was "the sweep's threads, not other people's"; that evening the user found a dozen resolved threads of the same repositories — merged colleague MRs, closed issues, fixed pipelines — left unlabeled because they were not the sweep's, and widened it.)*

4. **Label as the day goes, not once at the end.** Run a labeling pass whenever the sweep file
   is rewritten (*Keep the sweep file*), in the same step as the rewrite, and keep its *Mail*
   section saying when the pass ran, what is left unlabeled and why. The first pass follows
   the first merge or hand-off. *(On 2026-11-30 a sweep rewrote its file seven times in one
   morning, merged 30 PRs and labeled nothing until the user asked: a labeling pass kept as
   a chore apart from the rewrite gets skipped.)* A pass covers every PR resolved since the previous one, which is more
   than the sweep's own merges:
   - PRs **Renovate merged or closed by itself**: an automerged lock file maintenance PR, an
     update "autoclosed" because a hold or a new group superseded it. The runner run that
     rebases the sweep's conflicts often automerges others in the same minute.
   - **Pipeline mails of the target branch** ("Failed pipeline for develop", "Fixed pipeline
     for develop") whose commits are the sweep's merges, once a later pipeline on that branch
     is green.
   - Find them from the inbox (step 3), not from the PRs the sweep itself moved, and not by
     waiting for the user to point at an unlabeled thread.
   *(Each of these was left over on 2026-11-16 until the user spotted it in the inbox.)*

> Labeling adds the label but does **not** archive or delete — the thread stays in the inbox until the user acts. That is intentional and safe.

### If labeling fails — the Gmail connector scope lesson

The Claude Gmail connector has **two independent permission layers**, and a label write can fail at either:

- **`create_label` / `label_thread` return `"Request had insufficient authentication scopes."`** → the OAuth token is read-only. The connector's per-tool toggles (in Settings → Connectors → Gmail) do **not** widen the Google OAuth grant; only re-consenting does. **Invite the user to reconnect:** *Settings → Connectors → Gmail → Trennen/Disconnect → Reconnect*, and on Google's consent screen approve **all** permissions (the manage-mail/compose grant carries the write scope; Google may fold it into a broader line rather than showing a separate "manage labels" box). After reconnecting, retry the labeling. Then it works.
- **`update_label` / `delete_label` return `"The caller does not have permission."`** → even a write-enabled connection may not grant label *rename* or *delete* (only create + attach/detach). Do **not** try to rename `Done` or delete a stale label via the API. If the label needs renaming or an empty leftover needs removing, ask the user to do it in the Gmail UI (Settings → Labels), which can rename/re-parent labels the API cannot.
- **`label_thread` returns `"The caller does not have permission"` on one thread while the others label fine** → the thread is in the **trash**: the user has already deleted it. It is not a scope problem, so do not send the user to reconnect. Confirm with `search_threads` and `includeTrash: true` (its `labelIds` show `TRASH`), and skip the thread. *(2026-11-07.)*

**Fallback when write scope cannot be granted at all:** give the user the forge file's ready-to-paste fallback search (*Mail*), which isolates exactly the deletable set so they can Select-all → Delete/Label manually (valid because, right after a successful run, there are no open Renovate PRs left).

Optionally suggest a permanent Gmail **filter** with the same `Has the words` criteria that auto-applies `Done` — noting the caveat that a static filter cannot tell open from merged, so it should only be relied on for cleanup performed right after a merge run.

## 7. Report results

**The sweep file is the report, and the only place that holds status.** Wherever this skill
says "the report", it means the sweep file. Bring it up to date (*Keep the sweep file*): the
merged PRs, what was fixed on the way (commits pushed onto Renovate branches, jobs retried,
branches rebuilt, MRs opened), the PRs handed off and to whom, the post-merge pipeline
verdict per target branch, what waits for promotion (§5), what was ticked on the dashboard
and which majors were left for the user (§2), the config alignment MRs (§1, *Audit the
configs in scope*), the labeled mail threads, the PRs that wait for the user's review, the
decisions that are the user's (*Take charge*) with a recommendation each, and whatever is
blocked and on what. Pipelines the sweep started that have no verdict yet are named there
too, as is the reconnect guidance and fallback search query of §6 when labeling failed on
scope.

**The message in the conversation**, at the end of the sweep and at every update in
between, holds the link to the sweep file and the list of what happened since the last
update, and nothing else (`agentic-dev-knowledge` §2). The scope question and the user's
decisions are open ends in the file, not questions in the message.

## Supporting files

| File | Holds |
| --- | --- |
| [`references/sweep-file.md`](references/sweep-file.md) | The sweep file: where it lives, when to write it, its template, the README index, open ends and user notes, archiving a week |
| [`references/sweep-page.md`](references/sweep-page.md) | The page that replaces the sweep file in a cloud session: finding or creating it, its documents, the lock, open-end numbers, comments as notes, a new week, and what differs when the sweep runs in the cloud |
| [`templates/sweep-page.html`](templates/sweep-page.html) | The page itself, published unchanged |
| [`references/forges/index.md`](references/forges/index.md) | The verbs each forge file implements, with the per-forge routes side by side |
| [`references/forges/gitlab.md`](references/forges/gitlab.md) | `glab`: Gmail discovery and the `--author` gotcha, approve and merge, pipeline and job verification, GraphQL for external statuses, `enabled: false` orphaned MRs and manual rebuilds |
| [`references/forges/github.md`](references/forges/github.md) | `gh`: discovery by app author without Gmail, policy and dashboard reads, merge without an approval step, run verification, commit statuses |
