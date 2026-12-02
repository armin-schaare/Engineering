# Renovate repositories

Copy to `<user-data>/renovate/repositories.md` and edit (where `<user-data>` is:
`renovate-knowledge` → *The repositories file*). It says which of the
repositories a Renovate runner serves are yours (Include minus Exclude: your scope), who
decides which of their updates, and where their configs leave the baseline on purpose. The
skills that act across repositories keep to it:
`renovate-merge` sweeps only the PRs/MRs it lets through, `renovate-config-audit` compares
only those configs with the baseline, and `renovate-onboarding` adds a repository it onboards
to Include. The file is yours, not a plugin's: an installed plugin lives in a cache that
every update overwrites (`renovate-knowledge` → *The repositories file*).

Patterns match the full project path on GitLab (`group/subgroup/project`) and
`owner/repo` on GitHub. `*` matches one path segment, `**` any number. Text after ` — `
is a note for the reader and is ignored when matching.

## Include

Repositories you own or are responsible for.

- `my-group/my-team/**` — my team's projects
- `my-github-user/*` — my personal repositories

## Exclude

Repositories the runner serves that are not yours, even where your rights would allow you to
act on them. Exclude wins over Include. Nothing is assessed, merged, audited or touched there.

- `my-group/other-team/**` — owned by the other team

## Hand-offs

Updates in your scope that someone else decides. `renovate-merge` assigns the PR/MR to that
person (and only that person) and does not merge it. One rule per line: repository pattern,
the kind of update, the forge username.

- `my-group/my-team/cluster-config`, Flux updates → `colleague-username`

## Runners

The runners that serve your repositories: the runner's repository, its forge, what it reaches
and how a repository opts in beyond a config file. `renovate-config-audit` lists the opted-in
repositories through these.

- `my-group/renovate-runner` — GitLab; reaches `my-group/**`; gate: topic `renovate`
- `my-github-user/renovate-runner` — GitHub; reaches the accounts `my-github-user`, `my-org`; gate: app installation

## Config deviations

Places where a repository's Renovate config differs from the current baseline
(`renovate-knowledge` → *The baseline*) on purpose. `renovate-config-audit` does not report these items. One rule per line:
repository pattern, the baseline item, why.

- `my-group/my-team/legacy-app`, no `minimumReleaseAge` — the vendor's hotfixes must land the same day
