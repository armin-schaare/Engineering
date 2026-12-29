---
name: bunny-edge-script-deployment
description: >-
  Creates a standalone Bunny Edge Script and deploys it from GitHub Actions: a small
  HTTP endpoint on bunny.net's edge, with no server, for a contact-form relay, a webhook
  receiver or a proxy that keeps an API key off the client. Creates the script, sets its
  variables and secrets, gives it a custom hostname with a certificate, publishes it with
  a deploy key that can reach this one script only, and verifies the result. Also holds
  the facts such a script is written against (entry point, limits, price, client IP,
  outgoing TLS), what its logs and Bunny Shield mean for a privacy policy, and rollback.
  Use when a static site or an app needs a server-side endpoint on Bunny. For a contact
  form, use bunny-contact-relay, which builds on this skill.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    bunny-knowledge
    custom-domain-dns-knowledge
---

# Bunny Edge Script Deployment

## Setup

Load the shared knowledge before proceeding:

```text
read: skills/bunny-knowledge/SKILL.md
```

Use it for the CLI, the credentials and the Git Bash traps. Read
`custom-domain-dns-knowledge` before writing to a DNS zone that a hosting vendor also
manages.

**Command reference: Bunny's own agent skill.** Bunny ships a skill called `bunny-cli`
with its CLI. Its `references/scripts.md` lists every `bunny scripts` command and flag and
is updated with each CLI release, so this skill does not repeat it. If `bunny-cli` is
installed, read that file for any command not shown here; if not, `bunny-knowledge` →
*The CLI* says how to install it safely. This skill adds what that reference leaves out:
which credential CI gets, what must not reach a transcript, the order of the steps, and
what was observed in practice. Where the two differ on a flag, `bunny scripts <command>
--help` decides.

> [!IMPORTANT]
> **Exercised with one script (2026-12-28 and 2026-12-29, CLI 0.25.1):** creation, a secret,
> two publishes from GitHub Actions with a deploy key, a custom hostname with its
> certificate, and the logs. The workflow that ran is the one the template was extracted
> from; the template itself, with its `environment:`, has not run. Not exercised either: a
> rollback and a Shield rule.

---

## Context

An Edge Script is one of two types:

| Type | Runs | This skill |
| --- | --- | --- |
| `standalone` | On its own pull zone and hostname; it answers the request itself | Covered |
| `middleware` | In front of an existing pull zone, changing its requests and responses | Not covered: see `bunny-cli` and Bunny's docs |

Not covered either: GitLab pipelines, and scripts that need a build step. For a script that
starts as a project of its own, `bunny scripts init` scaffolds one from Bunny's templates,
build and GitHub workflow included. This skill is for a single file in an existing
repository.

### Facts to write the script against

| Fact | Source |
| --- | --- |
| Entry point is `BunnySDK.net.http.serve(handler)`; the handler gets a standard `Request` and returns a `Response` | Bunny docs, standalone overview |
| Env vars and secrets are both read with `process.env.X` (`node:process`) or `Deno.env.get("X")`; they share one namespace; a **secret cannot be read back** once saved | Bunny docs |
| `request.bunny.clientIp` is the visitor IP, or `null` when unknown; documented for standalone scripts since 2026-12-08 | Bunny docs, `request.bunny` |
| `X-Real-IP` is the visitor IP; a visitor-sent `X-Real-IP` / `X-Forwarded-For` is replaced | Bunny docs, request headers to origin — documented for origin pulls; *unverified* for a standalone script |
| `node:tls` opens outgoing TLS connections, port 465 included | Bunny docs; observed 2026-12-28 |
| Outgoing requests leave from whichever PoP ran the script, so no IP allowlist at the other end can be correct | Follows from the edge model |
| Memory is per isolate: a counter or cache in a variable is best effort, never exact | Follows from the edge model |
| Limits: 30 s CPU per request, 128 MB, 50 subrequests, 10 MB script, 500 ms startup | Bunny docs, limits |
| Price: $0.20 per million requests + $0.02 per 1000 s CPU; minimum $0.22/month once used | Bunny docs, pricing |
| `BunnyWay/actions/deploy-script` uploads the file **verbatim** (no bundling), then publishes | Action source at `deploy-script_0.5.1` |
| A standalone script gets its own pull zone, with a `*.bunny.run` and a `*.b-cdn.net` hostname | Observed 2026-12-28 |

---

## Prerequisites

- [ ] The **Bunny account that owns the script** — one account per customer.
      `bunny whoami` confirms which account is active
- [ ] The repository on **GitHub**, with admin rights for variables and secrets
- [ ] The hostname known, if the script gets one

---

## Instructions

### Phase 0 — Gather configuration

1. **Script name** — `<product>-<purpose>`, lowercase, e.g. `acme-contact-relay`.
2. **File** — `edge/<purpose>.ts` in the repository.
3. **Secrets and variables** the script reads, by exact name.
4. **Hostname** — recommend a subdomain of the site, e.g. `forms.<domain>`. The Bunny
   hostname works too, but a custom name survives moving the script to another account.
5. **Who may call it.** The endpoint is public. Decide on an origin allowlist, a signature
   or a token before writing the handler.

### Phase 1 — Write the script

**One file; imports are URLs or `node:` modules.** The deploy uploads it verbatim. A bare
`npm` specifier or a second local module fails only once deployed.

```ts
import * as BunnySDK from "https://esm.sh/@bunny.net/edgescript-sdk@0.13.0";
import process from "node:process";

BunnySDK.net.http.serve(async (request: Request): Promise<Response> => {
  return new Response("ok");
});
```

TypeScript does not fetch URLs, so copy
[templates/bunny-sdk.d.ts](templates/bunny-sdk.d.ts) next to the script for type checking,
and keep its version equal to the import's.

Test the handler locally under Node with the SDK import stubbed before the first deploy.

**Log outcomes, never values.** Bunny does not document how long it keeps script logs, so a
privacy policy cannot state a period. Keep personal data out of them, IP addresses
included.

### Phase 2 — Create the script and its secrets

```bash
bunny scripts create <name> --type standalone --no-link --output json
```

Record the **script ID**, the **pull zone ID** and the hostname.

Set credentials as **secrets**, never as plain variables, and never pass the value as an
argument: that puts it in shell history and in the transcript. The user enters it, either in
the dashboard (Edge Scripting → script → Env Configuration → Environment Secrets) or at the
prompts of:

```bash
bunny scripts env set --id <script-id> --secret     # prompts for name and value
```

The CLI uppercases names, the dashboard may not.

> [!CAUTION]
> Two commands print more than they seem to. Project their output in the same command:
>
> ```bash
> # `show` contains the deploy key, as DeploymentKey
> bunny scripts show <script-id> --output json | jq '{Id, Name}'
> # `env list` has a `value` field; names are enough to check that a secret exists
> bunny scripts env list <script-id> --output json | jq '[.[] | {name, secret}]'
> ```
>
> `bunny scripts env pull` writes the variables to a local `.env`. Do not run it in a
> repository that does not ignore that file.

### Phase 3 — Attach the hostname

```bash
bunny scripts domains add <hostname> <script-id>          # attach, print the CNAME
bunny scripts domains ssl <hostname> <script-id>          # certificate, once DNS resolves
```

`domains add --wait` does both, waiting up to 10 minutes for DNS.

**With the zone on Bunny DNS, check the record afterwards.** Bunny's reference says the CLI
offers to create it, after a confirmation. Run without a terminal, the command attached the
hostname and created no record *(2026-12-28)*; a `PullZone` record was added by hand.

The certificate may take a few minutes to reach the edge after the CLI reports it (Phase 3
of `bunny-custom-domain`). Until it is served, use the `*.bunny.run` hostname in CI and for tests. A
subdomain has none of the apex problems of `bunny-custom-domain`.

### Phase 4 — Deploy from GitHub Actions

Copy [templates/deploy-edge-script.yml](templates/deploy-edge-script.yml) to
`.github/workflows/deploy-<purpose>.yml` and replace the three placeholders: `<purpose>`
in the names and paths, `<PREFIX>` in the setting names (e.g. `BUNNY_RELAY`), and the
request in the smoke test. It runs only when the script or the workflow changes.

| Name | Kind | Value |
| --- | --- | --- |
| `<PREFIX>_DEPLOY_KEY` | Secret | The script's deploy key: dashboard → script → Deployments → Settings |
| `<PREFIX>_SCRIPT_ID` | Variable | Script ID |
| `<PREFIX>_URL` | Variable | The script's address, for the smoke test |

```bash
gh secret set <PREFIX>_DEPLOY_KEY          # the user pastes it at the prompt, never --body
gh variable set <PREFIX>_SCRIPT_ID --body <script-id>
gh variable set <PREFIX>_URL --body https://<hostname>/
```

**Keep the key behind the `production` environment where the plan allows it** (public
repositories, or Pro, Team and Enterprise). A repository secret can be read by any workflow
on any branch that someone with write access pushes; the template's `if:` guards only this
workflow. Restrict the environment to `main` first, then store the key there instead:

```bash
echo '{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}' \
  | gh api -X PUT repos/<owner>/<repo>/environments/production --input -
gh api -X POST repos/<owner>/<repo>/environments/production/deployment-branch-policies \
  -f name=main -f type=branch
gh secret set <PREFIX>_DEPLOY_KEY --env production     # the user pastes it at the prompt
gh secret delete <PREFIX>_DEPLOY_KEY                   # the repository-level copy, if any
```

On a private repository on GitHub Free, stay with the repository secret and say so in the
workflow header.

**Why the deploy key and not an API key:** it can publish this one script and nothing else.
A scoped API key can be limited to the script too, but `EdgeScript.Update` also reaches the
script's secrets, and it expires (see **Credentials** in `bunny-knowledge`).

> [!CAUTION]
> **Let the workflow make the first publish.** A hand deploy (`bunny scripts deploy`) makes
> a broken pipeline look fine. The last deployment wins, whoever made it.

### Phase 5 — Decide on Bunny Shield

Shield can add a global rate limit in front of the script. **Do not switch it on by
default.** *(Bunny docs and API spec, read 2026-12-28; no rule has been created yet.)*

- **It can set cookies.** The docs list `bunny_shield`, `bunny_shield_chk`,
  `bunny_shield_id` (a persistent browser ID) and `bunny_shield_bd` (a browser
  fingerprint), and ask customers to disclose them. That ends a "no cookies" statement.
- **It can break callers that are not a page view.** Shield may answer a suspicious request
  with a JavaScript challenge. A `fetch` from a page or a call from another server cannot
  solve it.
- **It keeps event logs with IP addresses** for 3 days.

If the owner wants a rate limit anyway: two rules need no Advanced plan; the window is 1,
10, 60, 300, 900 or 3600 seconds; the block lasts 30 seconds to an hour; count by IP and
choose the action `RateLimit`, never `Challenge`. Update the privacy policy in the same
change.

Do not build a counter in Bunny Database instead without a legal look: storing visitor IPs
is storing personal data.

### Phase 6 — Verify

- The workflow is green, and `bunny scripts deployments list <script-id>` shows its release.
- An allowed request gets the expected answer, a refused one its error status.
- The logs (dashboard → script → Logs) hold outcomes only.
- The pull zone's access-log settings match the privacy policy (**Access logs** in
  `bunny-knowledge`). A script's pull zone writes access logs like any other.

**Rollback:** `bunny scripts deployments publish <release-id> <script-id>` publishes an
earlier release. Revert the commit as well, or the next deploy brings the fault back.

**Removal:** `bunny scripts delete` leaves the script's pull zone behind *(2026-12-28)*.
Delete it separately, with its DNS record.

---

## Loop Exit Conditions

Stop and report when the checks of Phase 6 hold, the hostname answers over HTTPS (or its
certificate is recorded as open), and the decision on Shield is recorded with its reason.

Stop and ask if a Shield plan upgrade would be needed, or if the DNS record of the chosen
hostname already exists.

---

## Known Gotchas

Rows with a date were observed; the others are anticipated from the docs.

| Symptom | Cause | Fix |
| --- | --- | --- |
| Script fails at startup after deploy | A bare import specifier or a second local file; the action does not bundle | One file, imports as URLs or `node:` modules |
| Workflow green, script still old | Deployed with `--skip-publish`, or a different script ID | `bunny scripts deployments list <script-id>` |
| A secret reads as empty | Named differently; the dashboard does not uppercase | Compare the names with the filtered `env list` of Phase 2 |
| Every visitor looks like the same client | Neither `request.bunny.clientIp` nor `X-Real-IP` reaches the script | Log which of the two is present, never the address |
| An answer is cached for the wrong caller | A cache rule on the script's pull zone overrides `no-store` | Leave that pull zone without cache overrides |
| Hostname attached, name does not resolve | No DNS record was created *(2026-12-28)* | Add it by hand; see Phase 3 |
