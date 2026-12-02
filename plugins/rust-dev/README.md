# rust-dev

Maintain a Rust ecosystem — cascading CI image, toolchain, advisory and dependency refreshes across shared crates.

## Skills

| Skill | Description |
| --- | --- |
| [`/rust-stack-refresh`](skills/rust-stack-refresh/SKILL.md) | Cascading maintenance sweep for a Rust ecosystem: move the shared CI Docker image to the latest base OS and Rust stable/nightly, propagate the toolchain through the reusable library crates, clear security advisories on the way (dependency bumps where fixable, re-armed ignore filters where not), move dependencies to their current releases (filing issues where that means real migration work), then roll the same into the consuming application — promoting the projects its release triggers, such as generated client SDKs, before releasing the app itself. Ecosystem specifics live in the user's ecosystem files (rust-ecosystems/{name}.md in the user-data directory); invoke with an ecosystem name, optional when only one is defined. Use when asked to bump the Rust CI image, move the crates to the latest Rust, roll out a new Rust version across the libraries, update the Rust toolchain everywhere, or run the Rust stack refresh. |

## Other agents

The skills follow the open [Agent Skills](https://agentskills.io) format, so agents other than Claude can use them too. Copy the folders under [`skills/`](skills/) into the skills directory your agent reads: `~/.agents/skills/` is read by Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode. To update, copy them again.

- **Skill names** carry no plugin prefix. Invoke a skill by its bare name, in your agent's own syntax.
- **Dependencies** are not installed for you: copy the skills of the plugins under [Dependencies](#dependencies) as well.

## Dependencies

Installed automatically with this plugin:

- [`dev-essentials`](../dev-essentials/README.md)
