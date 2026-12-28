# Ecosystem files

The [`../SKILL.md`](../SKILL.md) procedure is ecosystem-agnostic. Everything
concrete — where the image lives, what the crates are, which registry publishes
them, which service consumes them — lives in **one file per ecosystem**, kept with
the user's personal data:

```text
<user-data>/rust-ecosystems/<name>.md
```

`<user-data>` is `user-data/` in the user's **settings checkout** when there is one: a git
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

`<name>` is the invocation argument. Without one, the skill uses the only file in that
folder, and asks which one when there are several. The files live outside the plugin
because an installed plugin is overwritten on every update, and because they describe the
user's own projects, not the plugin.

To onboard an ecosystem, copy [`../templates/ecosystem.md`](../templates/ecosystem.md) to
`<user-data>/rust-ecosystems/<name>.md`, fill in the fields, and document its
quirks. No change to `SKILL.md` is required.

## Field contract

An ecosystem file must define each `{{FIELD}}` the skill references:

| Field | Meaning |
| --- | --- |
| `{{TEMPLATE_PROJECT}}` | Repo holding the shared CI template **and** the image build context |
| `{{IMAGE_BUILD_DIR}}` | Path within that repo to the toolchain image's Docker build |
| `{{IMAGE_ENV_FILE}}` | Version file the detection step writes (base OS + Rust stable/nightly) |
| `{{IMAGE_REPO}}` | Published image repository (registry + name) |
| `{{BASE_TEMPLATE_FILE}}` | CI template file that resolves `{{IMAGE_REPO}}:$<var>` for consumers |
| `{{RUST_VERSION_VAR}}` | CI variable in a consumer's `.gitlab-ci.yml` that selects the image tag |
| `{{LIBRARY_GROUP}}` | Group/namespace containing the reusable library crates |
| `{{APP_PROJECT}}` | The ultimate application/service that consumes the libraries |
| `{{APP_RELEASE_CHAIN}}` | The app's branch promotion chain, dev → release (Stage 5 ordering) |
| `{{DERIVED_PROJECTS}}` | Projects the app's release **triggers**, publishing artifacts derived from it (e.g. generated client SDKs). Empty if none — say so explicitly |
| `{{IGNORE_FILE}}` | Per-repo security-scan ignore-filter file name |
| `{{RUNNER_TAGS}}` | CI runner tags in play (for the runner-variance caveat) |
| `{{DEPENDENCY_BOT}}` | The bot that opens dependency MRs, which repos and branches it covers, and each repo's local holds. "None" if there is none — say so explicitly. For Renovate, the procedure-level guidance lives in [`renovate.md`](renovate.md); the ecosystem file records only what is specific to it |

Beyond the table, capture whatever a newcomer would otherwise learn the hard way:
the **base OS** and its registry, the **private crate registry** (index location +
Cargo registry name) and how auth is set up, the **publish trigger** (tag pattern +
version-consistency gate), native-dep build requirements, and the current crate
list (as a starting point — always re-read the group at run time).

For each entry in `{{DERIVED_PROJECTS}}`, record what Stage 5 needs in order to be
checkable: which **branch** the trigger fires on, where that project keeps its own
`{{RUST_VERSION_VAR}}`, **what it publishes and to which registries** (one row per
target, since partial publication is the failure mode), and any **gate on the publish
jobs' trigger source** — that gate decides whether a re-release is possible at all
without re-running the upstream trigger.

Keep secrets out of these files — reference how credentials are provided, not the
credentials themselves.
