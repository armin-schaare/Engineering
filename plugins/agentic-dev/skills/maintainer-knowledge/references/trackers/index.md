# Trackers

One recipe per forge: how the forge verb set is carried out with that forge's CLI and
connector, and the gotchas that bite agents there. Everything forge-agnostic lives in
[`../../SKILL.md`](../../SKILL.md) §7: the verbs and what each is for, which route a
skill takes (*Route: connector or CLI*), and the rule that nothing forge-specific — MR
or PR vocabulary, reference syntax, auto-close keywords, review states — reaches the
judgment layer or the profile.

Pick the recipe per repository, from `git remote get-url origin`. One maintainer's
GitLab and GitHub projects mix freely.

## Trackers

| The remote matches | Tracker | Recipe | CLI | General rules of the forge |
| --- | --- | --- | --- | --- |
| `gitlab.com` or any `gitlab.*` (`GITLAB_HOST` for a self-managed instance) | GitLab (primary) | [`gitlab.md`](gitlab.md) | `glab` | `gitlab-knowledge` skill (`git-essentials` plugin) |
| `github.com` | GitHub | [`github.md`](github.md) | `gh` | `github-knowledge` skill (`git-essentials` plugin) |

## Headings

Each recipe has these headings, in this order:

| Heading | Holds |
| --- | --- |
| *Preflight* | The commands that prove the CLI is installed and logged in, and what to print when they fail |
| *Verbs* | One row per verb of `SKILL.md` §7, mapped to the CLI |
| *Connector (interactive skills)* | The verbs the forge's connector covers, by tool, and the ones that stay with the CLI |
| *Gotchas* | What goes wrong on this forge, with the fix |

The paragraphs before *Preflight* say how the forge is detected, which skill holds its
general rules, its vocabulary, and the sources the recipe was written from.

*To add a tracker (Forgejo, Bitbucket, …): copy `github.md`'s headings into
`<forge>.md`, map every verb of `SKILL.md` §7 — say so where the forge has no
equivalent — and add a row above. The verb set itself changes in `SKILL.md`, never in a
recipe.*
