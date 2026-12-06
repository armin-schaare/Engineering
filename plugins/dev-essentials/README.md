# dev-essentials

Developer essentials that are useful on their own and that other plugins may build on — a self-hosted Renovate runner with repository onboarding and config audits, and live third-party API docs.

## Skills

| Skill | Description |
| --- | --- |
| [`/api-reference-lookup`](skills/api-reference-lookup/SKILL.md) | Use this skill when you need documentation for a third-party library, SDK, or API before writing code that uses it — for example, "use the OpenAI API", "call the Stripe API", "use the Anthropic SDK", "query Pinecone", or any time the user asks you to write code against an external service and you need current API reference. Fetch the docs with chub before answering, rather than relying on training knowledge. |
| [`/renovate-config-audit`](skills/renovate-config-audit/SKILL.md) | Compare the Renovate configs of repositories a self-hosted runner serves, on GitHub and GitLab, with the current baseline in renovate-knowledge — one repository, the user's scope from the personal repositories file, or every repository that has opted in to the runner — by reading each config and the files the baseline's checks name (package.json, .pre-commit-config.yaml, CI triggers) through the forge API without cloning, skipping what is the repository's own and the deviations the repositories file records as kept on purpose, and report the differences per repository with reason and cost. Changes nothing unless asked; on request it aligns the chosen repositories as renovate-onboarding describes, validation and dry run included, and records declined items in the repositories file. Also run by renovate-merge on the user's whole scope in every sweep. Use when asked which repositories lag behind the Renovate baseline, after the baseline changed, or to align Renovate configs across repositories. |
| [`/renovate-onboarding`](skills/renovate-onboarding/SKILL.md) | Opt one repository in to a self-hosted Renovate runner on GitHub or GitLab — commit the baseline config (config:recommended, a Monday-morning schedule, :approveMajorUpdates, a three-day release age, automerged security fixes) to the default branch, or align an existing config with that baseline, add custom managers only for versions Renovate cannot see and prove they match with a dry run, recommend what else it needs (lock file maintenance, PR checks, a lockfile downgrade check), enable Dependabot alerts on GitHub (its own PRs off), watch it for mail, make sure the runner's app installation or topic gate covers it, confirm with a dry run and the Dependency Dashboard, and set expectations. Invites installing the forge's connector plugin and CLI where missing, else hands over a manual checklist, the topic included. Use when enabling Renovate for a repository, when a repository with a Renovate config gets no PRs, when Renovate opens no security fixes, or when its PRs arrive without checks. |
| [`/renovate-runner-setup`](skills/renovate-runner-setup/SKILL.md) | Set up a self-hosted Renovate runner that serves many repositories from one place — on GitHub, a private runner repository whose scheduled workflow mints a token per account from one GitHub App (app form and permissions, installable by any account, client ID and private key as variable and secret, a matrix job per account, bot identity from the app slug, Verified commits through the API, per-account repository cache, dry runs on config changes, hardening of the runner's own updates); on GitLab, a CI-scheduled runner project run as a group service account with two tokens, a discovery filter plus topic gate, Verified commits and a cache. Ships the workflow, runner config and self-update config as templates and verifies the runner with actionlint, the validator and a dry run read job by job. Use when setting up a Renovate runner, adding or splitting off an account, or when the runner skips repositories it should process. |

## Background Skills

Other skills load these; invoking them as slash commands has no effect.

| Skill | Description |
| --- | --- |
| [`renovate-knowledge`](skills/renovate-knowledge/SKILL.md) | Forge-neutral reference for running Renovate from a central self-hosted runner, on GitHub and GitLab alike — the central-runner model (one runner owns schedule, token and host rules; a repository config holds only update policy), the opt-in that makes the repository's own config the switch, minimal configs that state only what differs from the defaults, security fixes bypassing major approval, indirect dependencies that get no PR without lock file maintenance, PRs without checks and what automerge needs, the runner picking the newest npm for lockfile updates unless the repository bounds it, lockfile conflicts resolved by keeping one side reverting merged updates, schedule vs. runner cadence, packageRules order, custom managers and the JSON5 escaping trap, validation and the local dry run, Dependency Dashboard semantics, notification mail, promotion branches, the personal repositories file, and the baseline every repository's config follows. Not invoked directly. |

## Other agents

The skills follow the open [Agent Skills](https://agentskills.io) format, so agents other than Claude can use them too. Copy the folders under [`skills/`](skills/) into the skills directory your agent reads: `~/.agents/skills/` is read by Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode. To update, copy them again.

- **Skill names** carry no plugin prefix. Invoke a skill by its bare name, in your agent's own syntax.
- **Dependencies** are not installed for you: copy the skills of the plugins under [Dependencies](#dependencies) as well.
- **Background skills** may be listed like any other skill.

## Dependencies

Installed automatically with this plugin:

- `git-essentials@general`
