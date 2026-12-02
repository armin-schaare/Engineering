---
name: api-reference-lookup
description: >-
  Use this skill when you need documentation for a third-party library, SDK, or API
  before writing code that uses it — for example, "use the OpenAI API", "call the Stripe
  API", "use the Anthropic SDK", "query Pinecone", or any time the user asks you to
  write code against an external service and you need current API reference. Fetch the
  docs with chub before answering, rather than relying on training knowledge.
---

# API Reference Lookup via chub

When you need documentation for a library or API, fetch it with the `chub` CLI
rather than guessing from training data. This gives you the current, correct API.

## Step 0 — Ensure chub is installed

Check if chub is available (chub has no `--version` flag; `--help` is the
reliable presence check and exits 0 when installed):

```bash
chub --help
```

If it prints usage, continue to Step 1.

**If it is not found, do not give up on the skill.** chub is the whole point of
this workflow — without it you would fall back to unreliable training-data guesses.
Instead, ask the user whether they want to install it before proceeding.

Use the `AskUserQuestion` tool to ask something like:

> `chub` is not installed. It's needed to fetch current API docs. Install it now?

with options such as:

- **Install chub** (recommended) — runs `npm install -g @aisuite/chub`
- **Skip** — answer from training knowledge instead, noting it may be outdated

If the user agrees, install it:

```bash
npm install -g @aisuite/chub
```

Then verify and continue:

```bash
chub --help
```

Install globally or not at all. **Never fall back to a plain `npm install @aisuite/chub`**
(no `-g`), not even after a permission error: it writes `package.json`, `package-lock.json`
and `node_modules` into the current directory, which is often the home folder, and leaves
`chub` off the PATH, so the verify step fails anyway. One such install sat in
`C:\Users\<user>` for five months, and later made Next.js builds warn about a stray lockfile.

If the install fails (e.g. npm missing, permission error), report the exact error
to the user and ask how they'd like to proceed — don't silently abandon the task.

Only if the user explicitly declines installation should you fall back to answering
from training knowledge, and when you do, tell the user the docs may be outdated.

## Step 1 — Find the right doc ID

```bash
chub search "<library name>" --json
```

Pick the best-matching `id` from the results (e.g. `openai/chat`, `anthropic/sdk`,
`stripe/api`). If nothing matches, try a broader term.

## Step 2 — Fetch the docs

```bash
chub get <id> --lang py    # or --lang js, --lang ts
```

Omit `--lang` if the doc has only one language variant — it will be auto-selected.

## Step 3 — Use the docs

Read the fetched content and use it to write accurate code or answer the question.
Do not rely on memorized API shapes — use what the docs say.

## Step 4 — Annotate what you learned

After completing the task, if you discovered something not in the doc — a gotcha,
workaround, version quirk, or project-specific detail — save it so future sessions
start smarter:

```bash
chub annotate <id> "Webhook verification requires raw body — do not parse before verifying"
```

Annotations are local, persist across sessions, and appear automatically on future
`chub get` calls. Keep notes concise and actionable. Don't repeat what's already in
the doc.

## Step 5 — Give feedback

Rate the doc so authors can improve it. Ask the user before sending.

```bash
chub feedback <id> up                        # doc worked well
chub feedback <id> down --label outdated     # doc needs updating
```

Available labels: `outdated`, `inaccurate`, `incomplete`, `wrong-examples`,
`wrong-version`, `poorly-structured`, `accurate`, `well-structured`, `helpful`,
`good-examples`.

## Quick reference

| Goal | Command |
| ------ | --------- |
| List everything | `chub search` |
| Find a doc | `chub search "stripe"` |
| Exact id detail | `chub search stripe/api` |
| Fetch Python docs | `chub get stripe/api --lang py` |
| Fetch JS docs | `chub get openai/chat --lang js` |
| Save to file | `chub get anthropic/sdk --lang py -o docs.md` |
| Fetch multiple | `chub get openai/chat stripe/api --lang py` |
| Save a note | `chub annotate stripe/api "needs raw body"` |
| List notes | `chub annotate --list` |
| Rate a doc | `chub feedback stripe/api up` |

## Notes

- `chub get` auto-detects whether an ID is a doc or skill — no subcommand needed
- `chub search` with no query lists everything available
- IDs are `<author>/<name>` — confirm the ID from search before fetching
- If multiple languages exist and you don't pass `--lang`, chub will tell you which are available
