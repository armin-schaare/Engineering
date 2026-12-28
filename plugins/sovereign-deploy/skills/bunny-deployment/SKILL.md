---
name: bunny-deployment
description: >-
  Sets up CI/CD deployment of a static site (Next.js `output: "export"`, Astro, or any
  generator) to bunny.net from GitLab CI/CD or GitHub Actions. Provisions a live site
  and, if the project wants one, an optional preview site fed by its own branch;
  checks the cache settings the CLI applies, wires the 404 page, keeps any preview
  out of search indexes, wires the CI secret and variables, generates the pipeline
  (GitLab) or the workflow on Bunny's own deploy-site action (GitHub) plus
  `bunny.jsonc`, and verifies the result against a deploy CI produced.
  Use when deploying a static site to Bunny for the first time or fixing a broken
  deployment.
allowed-tools: ["Bash", "mcp__claude_ai_gitlab__*", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    bunny-knowledge
  suggests: >-
    dev-essentials:renovate-onboarding
---

# Bunny Static Site Deployment via CI/CD (GitLab or GitHub)

## Setup

Load the shared knowledge before proceeding:

```text
read: skills/bunny-knowledge/SKILL.md
```

Use **Mental model** for what gets provisioned, **Cache policy** and **Error
pages** for the two things that must be corrected after provisioning, **Preview
environments** for whether this project wants a review site at all and why it is
one long-lived site rather than one per branch, and **Known gotchas** before
debugging anything.

> [!IMPORTANT]
> **Proven on four projects, not verified in general.** The GitLab pipeline has run
> green end to end on two Astro sites, one account,
> no preview site. It ran on CLI 0.15.1 in the router era, and on the pinned
> 0.20.2 in the edge-rule era (pipeline `2984250907` of one site, 2026-10-24).
> The third project was a hand-written site with no generator, *created* on
> 0.20.2 (pipeline `3037093532` of a hand-written site, 2026-11-06). The
> current pin, 0.21.1, first deployed there (pipeline `3039263594`,
> 2026-11-07).
> Still unexercised: the preview path (`deploy:preview` has never run) and
> Next.js as the generator.
>
> Four failures surfaced only in CI, after every command had been verified by
> hand:
>
> - The CLI cannot run on Alpine (before 0.25.0).
> - A newer CLI could not see a router-era site (see *Router era vs.
>   edge-rule era* in the knowledge base).
> - A bodyless `bunny api POST` hangs on stdin.
> - 0.20.3 crashes its embedded Bun while uploading, and so does 0.21.0,
>   which is why the pin went from 0.20.2 straight to 0.21.1.
>
>
> **The GitHub Actions path has run on one project** (the fourth: an Astro site in a
> private repository on GitHub Free, live site only, 2026-12-28). It was green on the
> first attempt, with `deploy-site_0.1.2`, CLI 0.25.1 and a scoped API key: 90 files,
> `unchanged: false`, 57 s for the whole job. A second run reported `unchanged: true`.
> Its preview branch is still unexercised.
>
> The template carries the fixes. Expect a first run on a new project to fail
> on something similar; fix it and record it here. This is also why Phase 6 forbids deploying by hand: a
> manual deploy makes a broken pipeline look fine.

---

## Context

Bunny Sites gives a static site an origin, a CDN, and path routing in one
product. A deployment therefore has two halves:

- **Provisioning** — once per site: create it, check the cache settings.
  `sites create` is idempotent; the check is "verify".
- **The deploy loop** — every push: build, `bunny sites deploy`, purge. The
  build's root `404.html` travels with each deploy and becomes its 404 page.

`bunny sites deploy` both uploads and publishes; there is no separate publish
step and no preview URL.

**The project defines no routing of its own.** Path routing, the blocks on
`/deploys/` and `/_bunny/`, and asset caching are the `bunny sites:` edge rules
that the CLI creates and rewrites on each publish. Say so in the pipeline's
header comment, as the template does. A reader of the repo otherwise looks for
routing config that isn't there, or adds a rule that silently competes with
the CLI's (see **Cache policy** in the knowledge base).

**A preview site is optional.** Ask (Phase 0). If the project wants one, it is
a second Bunny site fed by a protected branch:

| Site | Branch | Domain |
| --- | --- | --- |
| `<name>` | `main` (default branch) | Production custom domain |
| `<name>-preview` *(optional)* | `develop` or `preview`, protected | None — `*.b-cdn.net` only |

Not one site per feature branch: each site is two billable zones with no
automatic teardown, and reviewers would face a new hostname every time. See
**Preview environments** in the knowledge base for the full argument, including
when to skip a preview site entirely. A feature branch is reviewed by merging
it into the preview branch.

Run Phases 1–3 and 5 **once per site provisioned**. The cache corrections and
the error page are per-zone; doing them for one site does nothing for the
other. Steps marked *preview only* are skipped when there is no preview site.

**What this skill does not do:** custom domains and TLS (use
`bunny-custom-domain`), and choosing the generator or its content model.

---

## Prerequisites

- [ ] `bunny` CLI installed and authenticated — `npm install -g @bunny.net/cli`,
      then `bunny login`; verify with `bunny whoami`. This puts the
      account API key on disk, for provisioning by hand. CI gets its own scoped
      key in Phase 4
- [ ] `jq` available (used to inspect pull zone and storage zone settings)
- [ ] **GitLab:** a project with Maintainer access, for CI/CD variables.
      **GitHub:** a repository with admin rights, for secrets, variables and
      environments, and `gh` authenticated (`gh auth status`)
- [ ] A build that produces a static directory — confirm `npm run build` writes
      `out/` (Next.js `output: "export"`) or `dist/` (Astro)
- [ ] On Windows: prefix each call as `MSYS_NO_PATHCONV=1 bunny api …` — do
      **not** `export` it, which breaks `jq` and other tools that need MSYS
      path translation

---

## Instructions

### Phase 0 — Gather configuration

Collect before running anything. First, **which CI host** — GitLab or
GitHub. It decides the template (Phase 3) and how the credential is stored
(Phase 4a or 4b); everything else in this skill is the same on both. On
GitHub, also note whether the repository is **public or private, and the
owner's plan** (`gh api repos/<owner>/<repo> --jq .visibility`): environment
secrets and deployment branch policies exist for private repositories only on
Pro, Team or Enterprise, which decides how far Phase 4b can lock the key down.

1. **Site name** — 3–47 lowercase letters, digits, dashes. Use
   **`<product>-website-live`**, normalized regardless of the repo name:
   `acme-website-live` (repo `acme-website`), `widget-website-live`
   (repo `widget.web`). Do not derive it blindly from the repo name — repo
   naming varies (`-web`, `.web`, `-site`, `-website`) and the Bunny hostnames
   should not. Propose the normalized name and confirm only the `<product>`
   part with the user.

   The `-website` segment says what the site is, so it stays unambiguous next
   to anything else the product may later host on the same account (docs,
   app assets); the `-live` segment is the role marker.

   This is permanent. The storage zone, pull zone and the public
   `sites-<name>-<suffix>.b-cdn.net` hostname are all derived from it, and
   there is **no rename command** — changing it later means creating a second
   site and redoing every step of this skill. The suffix is generated, so a
   migrated site cannot even keep its hostname.

   Name it for the world where a preview site exists, whether or not this
   project wants one today: `<product>-website-live` alongside a possible
   `<product>-website-preview` reads as a pair, while a bare
   `<product>-website` next to `<product>-website-preview` reads as an
   oversight. Same reasoning as the `_LIVE` variable suffixes in Phase 4.
2. **Does this project want a preview site?** Ask explicitly; do not assume.

   > "Deploying to Bunny publishes immediately — there is no preview URL. I can
   > provision a second site, `<name>-preview`, deployed from a protected
   > branch, so content can be reviewed on a real URL before it goes live. It
   > costs a second storage zone and pull zone, and a second set
   > of CI variables. Worth it here, or deploy straight to live and rely on
   > instant rollback?"

   Recommend one when non-developers approve content or a redesign lands over
   several merges; recommend skipping when one person writes and ships. See
   **Preview environments** in the knowledge base.

   **If yes**, ask which protected branch feeds it — `develop` and `preview`
   are the usual names. On GitLab, confirm it exists and is protected, since an
   unprotected branch cannot read protected CI variables. On GitHub, the
   template uses `preview`; a different name has to be changed in its three
   places (both branch lists and the environment expression).

   **If no**, skip every step marked *preview only*, and delete the
   `deploy:preview` job from the GitLab template, or `preview` from the GitHub
   template's two branch lists.
3. **Region** — default `DE` (Frankfurt). Keep it European unless the user says
   otherwise; changing it changes the sovereignty claim.
4. **Generator** — Next.js `output: "export"`, Astro, or none. Determines
   output directory, hashed-asset prefix, and where the 404 page comes from.
   See **Generator values** in the knowledge base. With **no generator**
   (hand-written HTML at the repo root), the pipeline's build job is a copy
   script that assembles `dist/` from an explicit file list; never deploy the
   repo root, which publishes briefs, brand PDFs and tooling along with the
   page.
5. **Does a `404` page exist in the source?** If not, offer to create a
   self-contained one (inline CSS — see the warning in **Error pages**).
6. **What host does the generator think it is serving from, and is that true?**
   The generator's canonical host is configured independently of where the site
   is actually deployed, and nothing reconciles the two — Astro's
   `astro.config.mjs` `site:`, Next.js's `metadataBase` / sitemap `siteUrl`.
   It feeds `<link rel="canonical">`, `sitemap.xml`, and Open Graph URLs, so a
   stale value points every canonical tag and every sitemap entry at a host
   this content is not on.

   Check it against reality before provisioning, and be specific about *what*
   answers that host — a value can be wrong while still resolving, which is the
   case that survives review:

   ```bash
   grep -rnE "site:|metadataBase|siteUrl" astro.config.* next.config.* 2>/dev/null
   curl -sI https://<that-host>/ | head -3          # who actually answers?
   ```

   *Seen in practice:* a marketing site declared `site: 'https://example.com'`
   while that domain served a **different application** — a Next.js app on
   Cloud Foundry — and the Astro site itself sat on an anonymous GitLab Pages
   URL. Every canonical tag and sitemap entry pointed at someone else's app,
   and it resolved with a 200 the whole time.

   **Resolve this before the site can be indexed, not after.** Either attach
   the real domain (`bunny-custom-domain`) or correct the config to the host
   actually in use. Search engines act on canonical tags, so shipping a wrong
   one is worse than shipping none — and the damage is done by the time anyone
   notices. Flag it now even though fixing it may be out of scope for this
   skill.
7. **Do the site's own legal pages describe Bunny?** Moving to Bunny changes
   the hosting, the access logs and possibly the third-country transfers the
   privacy policy must name. Check three things, and hand anything wrong to
   `website-legal-audit`:
   - Footer links pointing at a **parent company's** imprint and policy
     usually describe a different site (seen: a parent company's policy described a
     HubSpot-hosted site, while the product site sits on Bunny and posts its
     form to HubSpot without a tracking script). Give the site its own pages.
   - The **log retention** stated is Bunny's real one: 3 days, IPs shown
     shortened (**Access logs** in the knowledge base), not a period copied
     from a sibling site.
   - What the **built** page loads from third parties (`grep` over `dist/`,
     CSS `@import` included): a jsDelivr script or a Google Fonts import
     contradicts "no transfer to third countries". Self-host them.
8. **Is the site being migrated from another host?** If so, note it now and
   plan the teardown — see **Phase 7**. Removing a deploy job stops *updates*;
   it does not stop the old host *serving*.

### Phase 1 — Provision

```bash
bunny sites create <name> --region DE --no-link -o json

# preview only
bunny sites create <name>-preview --region DE --no-link -o json
```

Record `storageZoneId`, `pullZoneId` and `hostname` for each site created —
with a preview that is six values, and mixing them up is the easiest mistake in
this skill. Creation is idempotent, so a failed run re-runs cleanly.

**Preview only** — keep it out of search indexes (see the warning in **Preview
environments**):

```bash
MSYS_NO_PATHCONV=1 bunny api POST /pullzone/<preview-pullZoneId>/edgerules/addOrUpdate --body '{
  "ActionType": 5,
  "ActionParameter1": "X-Robots-Tag",
  "ActionParameter2": "noindex, nofollow",
  "Enabled": true,
  "Description": "keep preview out of search indexes",
  "TriggerMatchingType": 0,
  "Triggers": [{ "Type": 0, "PatternMatchingType": 0,
    "PatternMatches": ["https://<preview-hostname>/*"] }]
}'
```

Verify after the first preview deploy with
`curl -sI https://<preview-hostname>/ | grep -i x-robots-tag`.

Verify the origin is closed (should be `401` and **not** 200):

```bash
curl -s -o /dev/null -w '%{http_code}\n' \
  "https://storage.bunnycdn.com/sites-<name>-<suffix>/index.html"
```

### Phase 2 — Check the cache settings, add nothing

CLI 0.16 and later configure caching themselves when they create a site.
HTML revalidates on every view (`CacheControlPublicMaxAgeOverride: 0`), and
the three `bunny sites: browser-cache static assets` rules give assets one day.
See **Cache policy** in the knowledge base. Confirm the settings landed, for
every site provisioned:

```bash
MSYS_NO_PATHCONV=1 bunny api GET /pullzone/<pullZoneId> --output json   | jq '{public: .CacheControlPublicMaxAgeOverride, rules: [.EdgeRules[].Description]}'
```

You want `public: 0` and the six `bunny sites:` rules.

> [!WARNING]
> **Do not add the router-era "immutable hashed assets" rule** (ActionType 10,
> `31536000`). It loses silently to the CLI's type-16 asset rules: it saves,
> it lists, and the browser still gets `max-age=86400`. On a site migrated
> from the router era, **delete it**. *(Verified on a production site, 2026-10-24.)*

### Phase 3 — Generate project files

Write `bunny.jsonc` at the repo root (adjust `dir` per generator):

```jsonc
{
  "sites": {
    "name": "<name>",
    "dir": "./out",
    "build": "npm run build"
  }
}
```

`sites.name` here is the **live** site — a convenience for `bunny sites deploy`
run by hand from a working copy. CI never relies on it: both jobs pass `--site`
explicitly, so the preview job cannot be misdirected by a committed default.

**On GitLab**, the pipeline — see [templates/.gitlab-ci.yml](templates/.gitlab-ci.yml).
It builds once, then deploys to whichever site the branch selects, purges,
and smoke-tests. Set `PREVIEW_BRANCH` at the
top to match the protected branch chosen in Phase 0. Fill in the two other
placeholders: the full hostname(s) from Phase 1 in `environment: url`, and a
phrase from the project's own 404 page in the smoke test, which is what tells
the real error page apart from Bunny's generic one.

**On GitHub**, use [templates/bunny-sites.yml](templates/bunny-sites.yml) as
`.github/workflows/bunny-sites.yml` instead — the path `bunny sites ci init`
writes, so the vendor's scaffold and this one never sit side by side. It is
built on Bunny's own action, `BunnyWay/actions/deploy-site`, rather than on
CLI calls: the action is the vendor's wrapper around `sites deploy`, passes
the key through the environment rather than argv, and returns the deploy's
`url`, `deploy-id` and `unchanged` as step outputs. What the template adds to
what `bunny sites ci init` would write: the optional preview site, an exact
`cli_version` (the action defaults to the range `0.19`), the action pinned by
commit SHA, the per-target `SITE_URL` that the generator writes into
canonical tags and the sitemap, `astro check`, and the same smoke test as the
GitLab job. Fill in the 404 marker; nothing else in it is a placeholder.

Three differences from the GitLab job, all deliberate:

- **No pull zone ID and no purge step.** Since CLI 0.16 `sites deploy`
  purges while publishing; the GitLab job's extra purge is belt and braces
  that the action has no input for. One variable fewer per site.
- **No `deploy.json`, so no dirty tree.** The action reads the CLI's JSON
  itself, so the checkout stays clean and the deploy ID is the commit's
  short-sha (see the warning in Phase 6).
- **`deployments: "false"` on the action.** The job's own `environment:`
  writes the deployment record; leaving the action's on adds a second record
  under an environment called `production`.

Both templates pin the CLI and write that pin into the build output
(`deploy-cli.txt`), so a pin change makes the next deploy upload instead of
reporting `unchanged`. Keep that step: without it, a pin-only change deploys
nothing and the new CLI goes untested. Where the project uses Renovate, the pin
also needs a custom manager and a `packageRules` entry with `prBodyNotes`,
because no MR check runs the CLI. `renovate-onboarding` (`dev-essentials`)
covers both; the bunny specifics are in `bunny-knowledge` → *The CLI*.

Keep the CI/CD variable *values* out of the pipeline comments. The site name
in the rollback command and the hostname in `environment: url` are needed
there; a commented list of pull zone IDs and zone names is a copy of GitLab's
settings that nothing keeps in sync.

### Phase 4a — GitLab: wire the CI/CD variables

**Create one scoped API key per repository** — never the account key that
`bunny login` stored. Read **Scoped API keys** in the knowledge base first: it
says why these permissions are enough.

The user creates it in the dashboard, **Account → Scoped API keys → Create API Key**:

1. **Name** `<product>-website-deploy`. **Expires** 1 y; note the date where the
   project keeps its deadlines, because the pipeline stops on that day.
2. **Allowed IPs** empty, unless the runner has a fixed address.
3. **Permissions:** the dropdown under the presets adds products to the key. Pick
   **Storage Zones** and **CDN Pull Zones** there; each then gets its own section. In
   both sections:
   - click the `Update` tile and no other;
   - switch the toggle on the right from **All** to **Selected**;
   - pick the site's zone in the search field that appears. The storage zone and the
     pull zone normally have the same name. With a preview site, add its zone too.

   Each section must then say "You allowed 1 resource" (2 with a preview site): an empty
   list allows every zone. If a preset is used, switch both products to **Selected**
   afterwards, since a preset covers all zones, and remove what is not listed here.
   *(Dashboard as of 2026-12-28.)*
4. Copy the key straight into the CI secret. It is shown once.

Then identify the site by its **storage zone ID** (`BUNNY_STORAGE_ZONE_ID_*`), not its
name: a key limited to selected zones cannot look a name up. `bunny sites list --output json` shows both
IDs.

The key is per repository; everything else is per site. Mark it **masked**, and
**protected** — which is why the preview branch must itself be protected, or its
pipeline cannot read it.

**If the first deploy fails with `403`,** check the site ID and the selected zones, then
widen the key one step at a time: same permissions on all zones, then more
permissions. Record in the knowledge base what was missing. The account key is
the last resort, and only with the user's agreement.

**Moving an existing project off the account key:** older pipelines pass the site name
from `BUNNY_SITE_*`. Create `BUNNY_STORAGE_ZONE_ID_*` first, then switch the pipeline to
it; the ID works with either key. Let one deploy pass, delete `BUNNY_SITE_*`, replace the
secret and re-run the deploy; an unchanged build still updates the edge rules and
purges, so it exercises the key. Regenerate the account key once no pipeline uses it
any more, since it has been sitting in CI.

> [!IMPORTANT]
> **Always suffix the per-site variables with `_LIVE`, even when there is no
> preview site.** Two reasons, and both are about the future rather than today:
> a preview stage added later would otherwise require renaming live variables
> in place — a migration nobody performs cleanly, and one that breaks the
> pipeline the moment it is half-done. And an unsuffixed `BUNNY_STORAGE_ZONE_ID` does not
> say *which* target it deploys to, which is precisely the thing worth being
> explicit about in a variable that publishes to production.
>
> Do not "simplify" these back to bare names for single-site projects.
>
> **Renaming later is a hand migration, and the API cannot do it.**
> `PUT /projects/:id/variables/:key` **silently ignores a changed `key`** and
> returns the original untouched — no error, so an automated rename reports
> success while changing nothing. Always re-list and compare afterwards rather
> than trusting the response.
>
> The **UI can rename** (it deletes and recreates behind the scenes), so the
> practical migration is: a human edits each key in Settings → CI/CD →
> Variables. That works and preserves masked values without anyone reading them
> — but it is manual, easy to half-finish, and the masked ones cannot be
> recreated by script, because their values cannot be read back out of GitLab by
> API. *(All verified 2026-09-01.)* Bunny shows a scoped key only once, so a lost
> one has to be replaced by a new key.
>
> **Sequence it deliberately, because a half-done rename breaks the default
> branch silently.** The moment a variable is renamed, the pipeline on `main`
> still references the old name and resolves it to empty, so `--site ""` or
> an empty pull zone ID fails the job, and every default-branch deploy fails
> until the names agree. Land the pipeline change **first**, or
> rename and merge together,
> and only delete the old variables once a green run has proved the new names
> resolve.
>
> Suffix from the first commit and none of this arises.

| Variable | Masked | Value |
| --- | --- | --- |
| `BUNNYNET_API_KEY` | yes | Scoped API key, limited to this project's zones |
| `BUNNY_STORAGE_ZONE_ID_LIVE` | no | The site's storage zone ID, passed as `--site` |
| `BUNNY_PULLZONE_ID_LIVE` | no | Numeric pull zone id, for the purge |
| `BUNNY_STORAGE_ZONE_ID_PREVIEW` | no | *Preview only* |
| `BUNNY_PULLZONE_ID_PREVIEW` | no | *Preview only* |

There is no storage zone password any more. It was needed only to upload
`bunnycdn_errors/404.html`, which CLI 0.17+ made obsolete (Phase 5). On a
project migrating from that setup, delete `BUNNY_STORAGE_PASSWORD_*` and the zone
name in `BUNNY_STORAGE_ZONE_LIVE` / `_PREVIEW` after the pipeline without the upload
step has run green. Keep `BUNNY_STORAGE_ZONE_ID_*`: despite the similar name, the deploy
needs it.

Both jobs map their set onto unsuffixed names inside the job, so the job body
stays single-copy.

The pipeline selects the `_LIVE` or `_PREVIEW` set from the branch, so the job
body stays single-copy — see the template.

> [!CAUTION]
> Have the user paste the key directly into GitLab, or pipe it there as Phase 4b
> does for GitHub; never echo it to a terminal. A scoped deploy key can still replace
> the live site.
>
> **"Never echo it" includes passing it as a command-line argument.** Several
> wrappers print the command they are about to run, so the key lands in the
> transcript even though nothing echoed it deliberately. `npx` is the trap here:
>
> ```bash
> npx @bunny.net/cli@<v> sites list --api-key "$KEY"   # LEAKS — npx echoes argv
> BUNNYNET_API_KEY="$KEY" npx --silent @bunny.net/cli@<v> sites list   # safe
> ```
>
> Prefer the environment variable to `--api-key` everywhere, and keep
> secrets out of argv on principle — argv is visible in process listings too.
> When it does happen, say so immediately and rotate: a key in a transcript is
> not recoverable by deleting the line.

### Phase 4b — GitHub: wire the secret and the variables

The same kind of key as in Phase 4a, with the same permissions; its steps and the
caution after the variable table apply unchanged. After creating the key in the
dashboard, the user runs `gh secret set BUNNYNET_API_KEY --repo <owner>/<repo>` and
pastes it at the hidden prompt, so it reaches neither argv nor the terminal.

Or create the key through the API and pass it on in one step, **once the user has
agreed to the permissions and the expiry**. This needs the account key of `bunny login`.
*(Written from the API spec, 2026-12-23; not yet run.)*

```bash
bunny api GET /apikey/scoped/permissions --output json   # names of resource types and permissions
BODY=$(jq -cn --arg sz <storage-zone-id> --arg pz <pull-zone-id> \
  --arg exp "$(date -u -d '+1 year' +%Y-%m-%dT%H:%M:%SZ)" \
  '{Name:"<product>-website-deploy", Expiry:$exp,
    Permissions:["StorageZone.Update","PullZone.Update"],
    Resources:{storagezone:[$sz], pullzone:[$pz]}}')
KEY=$(bunny api POST /apikey/scoped --body "$BODY" --output json < /dev/null | jq -er .Key) \
  && printf %s "$KEY" | gh secret set BUNNYNET_API_KEY --repo <owner>/<repo>
unset KEY
```

If `gh` fails after the key was created, delete the key (its `Id` is in
`bunny api GET /apikey/scoped`) and start again: it cannot be read a second time.

Then the variables:

```bash
gh variable set BUNNY_STORAGE_ZONE_ID_LIVE --repo <owner>/<repo> --body <storage-zone-id>
gh variable set SITE_URL_LIVE --repo <owner>/<repo> --body https://<live-domain>
# preview only
gh variable set BUNNY_STORAGE_ZONE_ID_PREVIEW --repo <owner>/<repo> --body <preview-storage-zone-id>
gh variable set SITE_URL_PREVIEW --repo <owner>/<repo> --body https://<preview-hostname>
gh secret list --repo <owner>/<repo>; gh variable list --repo <owner>/<repo>
```

`SITE_URL_LIVE` is the domain the site *will* answer on once
`bunny-custom-domain` has run, not the `b-cdn.net` hostname — Phase 0, item 6,
is why a canonical tag must never point at a host the content is not meant
to be found on. The preview's is its `b-cdn.net` hostname.

**Repository-level variables, suffixed, on every plan.** Environment
variables would make the suffix redundant, but they do not exist for private
repositories on GitHub Free, and one convention for both hosts beats two.
The workflow picks the `_LIVE` or `_PREVIEW` set from the branch.

**The secret: harden it where the plan allows.** A repository secret is
readable by any workflow run on any branch that someone with write access
pushes — the template's `if:` stops *this* workflow from publishing from
another branch, but not a different workflow from reading the key. Where
environment secrets exist (a public repository, or Pro, Team, Enterprise),
move the key behind the `live` and `preview` environments with a deployment
branch policy each:

```bash
for env in live preview; do
  echo '{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}' \
    | gh api -X PUT "repos/<owner>/<repo>/environments/$env" --input -
done
gh api -X POST repos/<owner>/<repo>/environments/live/deployment-branch-policies    -f name=main    -f type=branch
gh api -X POST repos/<owner>/<repo>/environments/preview/deployment-branch-policies -f name=preview -f type=branch
for env in live preview; do   # paste a key at each prompt, best one per site
  gh secret set BUNNYNET_API_KEY --repo <owner>/<repo> --env "$env"
done
gh secret delete BUNNYNET_API_KEY --repo <owner>/<repo>   # the repository-level copy
```

The template needs no change for that: `secrets.BUNNYNET_API_KEY` resolves to
the environment secret when the job's environment has one. On a private
repository on Free, stay with the repository secret and say so in the
workflow header — it is the one place the GitHub path is weaker than
GitLab's protected variables.

### Phase 5 — Make sure the build ships a root `404.html`

The custom 404 needs no provisioning. When the deploy directory has a root
`404.html`, `bunny sites deploy` records `notFound: "404"` on the deploy, and
every publish, rollbacks included, points the storage zone's
`Custom404FilePath` at `/deploys/<id>/404.html`. The page is a normal route
of the site, styled like the rest, and its fingerprinted asset links always
resolve because it comes from the live deploy itself. *(Verified on a production site,
2026-10-24, CLI 0.20.2.)*

So check only that the build produces it: `out/404.html` from
`app/not-found.tsx` (Next.js) or `dist/404.html` from `src/pages/404.astro`
(Astro). A single-page app gets `index.html` with `Rewrite404To200` instead.

> [!NOTE]
> **Retired:** the router era's upload of a self-contained page to
> `bunnycdn_errors/404.html` at the storage zone root, its probe, and the
> storage zone password CI needed for it. That file still works as a fallback
> for a deploy without a `404.html`. On a migrated project, delete the upload
> step and its variables in the same MR that raises the pin.
>
> **The stale root copy keeps serving until the first deploy that actually
> publishes.** A migrated site's live deploy predates 0.17, so its
> `Custom404FilePath` is empty. If the merge that raises the pin builds
> byte-identical output, the deploy reports `unchanged: true` and sets nothing.
> The root copy then remains the 404 page until real content changes, so keep
> the 404 page self-contained until then. Once `Custom404FilePath` points at a
> deploy, the root copy is only reachable for a build without `404.html`.
> Delete it at that point.
>
> First confirm `Custom404FilePath` is `/deploys/<id>/404.html`. If it is
> empty, the root copy is still the live 404 page, so leave it. Take the zone
> name, password and storage host from the account API rather than CI, whose
> `BUNNY_STORAGE_PASSWORD_*` may already be gone. Never print the password.
>
> ```bash
> SZ=$(MSYS_NO_PATHCONV=1 bunny api GET /pullzone/<pullZoneId> --output json | jq -r .StorageZoneId)
> Z=$(MSYS_NO_PATHCONV=1 bunny api GET /storagezone/$SZ --output json)
> jq -r .Custom404FilePath <<<"$Z"                  # must be /deploys/<id>/404.html
> URI="https://$(jq -r .StorageHostname <<<"$Z")/$(jq -r .Name <<<"$Z")/bunnycdn_errors/404.html"
> PW=$(jq -r .Password <<<"$Z")
> curl -fsS -X DELETE -H "AccessKey: $PW" "$URI"    # 200, "File deleted successfully."
> curl -s -o /dev/null -w '%{http_code}\n' -H "AccessKey: $PW" "$URI"   # 404
> unset PW Z
> ```
>
> PowerShell, for running it by hand on Windows:
>
> ```powershell
> $pz = $null | bunny api GET /pullzone/<pullZoneId> --output json | ConvertFrom-Json
> $sz = $null | bunny api GET "/storagezone/$($pz.StorageZoneId)" --output json | ConvertFrom-Json
> $sz.Custom404FilePath                             # must be /deploys/<id>/404.html
> $uri = "https://$($sz.StorageHostname)/$($sz.Name)/bunnycdn_errors/404.html"
> Invoke-RestMethod -Method Delete -Uri $uri -Headers @{ AccessKey = $sz.Password }
> (Invoke-WebRequest -Uri $uri -Headers @{ AccessKey = $sz.Password } -SkipHttpErrorCheck).StatusCode   # 404
> Remove-Variable sz
> ```
>
> Then an unknown path on the site must still return 404 with its own page,
> now served from the deploy. *(Verified on a production site, 2026-10-24.)* The self-contained constraint on the page lapses
> with it, and the page may use the site's layout and fingerprinted assets.

### Phase 6 — Let the pipeline deploy, then verify

> [!CAUTION]
> **Do not run `bunny sites deploy` by hand to get the site up.** The first
> real deploy must come from the pipeline.
>
> A manual deploy does not merely skip CI, it **masks** it: unset variables, a
> runner that cannot reach `api.bunny.net`, a protected-branch mismatch, or a
> broken step in the job all still leave a green-looking site, and every check
> below passes without CI having done anything. The pipeline is the part that
> has never run — it is the thing under test. A hand deploy also publishes
> whatever is in the working tree, and a dirty tree yields a content-hash
> deploy ID instead of a git short-sha, so provenance is lost. (A CI workspace
> can produce a content-hash ID too — see the warning below for how to tell the
> two apart.)

Push to the default branch, watch the pipeline (GitLab) or the workflow run
(`gh run watch`, GitHub), then verify against what it produced:

```bash
H=<hostname>

# The live deploy must be the pipeline's. Read the deployment RECORD, not just
# the ID — `deployments list` returns `current`, `previous`, and per-deploy
# `source` / `gitSha` / `dirty` fields.
bunny sites deployments list --site <name> -o json
git rev-parse --short HEAD

for p in / /about/ /about /does-not-exist; do
  printf '%-18s ' "$p"; curl -s -o /dev/null -w 'HTTP %{http_code}\n' "https://$H$p"
done
curl -sI "https://$H/"                    | grep -i '^cache-control'   # max-age=0
curl -sI "https://$H/_next/static/<file>" | grep -i '^cache-control'   # 86400
curl -s   "https://$H/does-not-exist"     | head -c 120                # your 404
MSYS_NO_PATHCONV=1 bunny api GET /storagezone/<storageZoneId> --output json \
  | jq '{Custom404FilePath, Rewrite404To200}'          # /deploys/<current>/404.html
```

Expected:

- `/` and a nested directory path both return 200, **with and without** a
  trailing slash. The edge-rule era serves both forms directly; only the
  router redirected.
- An unknown path returns 404 with the project's own body.
- `Custom404FilePath` names the current deploy's `404.html`, and
  `deployments list` shows `notFound: "404"` on that deploy. If it is empty,
  the build shipped no root `404.html`.
- `max-age=0` on HTML and `max-age=86400` on the hashed prefix (confirming
  Phase 2).

> [!WARNING]
> **Do not gate on "deploy ID equals the short-sha" — it fails on a perfectly
> healthy pipeline.** The ID is the git short-sha *only when the CLI considers
> the tree clean*; otherwise it is a content hash, and a CI workspace is
> routinely not clean. The template's own `| tee deploy.json` is enough to do
> it: the shell creates that untracked file **before** `bunny` inspects the
> tree.
>
> Judge provenance from the record instead, where the CLI reports both:
>
> ```json
> { "id": "7870b133161a", "source": "content",
>   "gitSha": "9e391cd9", "dirty": true }
> ```
>
> `gitSha` is the commit CI built — correct even though `id` is a content hash.
> So the check that actually distinguishes "the pipeline published" from "a hand
> deploy published" is **`current` changed, and `gitSha` matches the pushed
> commit** — not the shape of `id`. *(Verified 2026-09-01.)*
>
> Keep the workspace clean anyway, by git-ignoring `deploy.json`, so `id` stays
> traceable to a commit. Ignoring beats moving it to `/tmp`, which would stop it
> being collectable as a job artifact.
>
> *(Verified 2026-09-01.* With `deploy.json` ignored, the next deploy that
> actually changed site content reported `{"id":"39f84e16","source":"git",
> "unchanged":false}` — the merge commit's short-sha, where every prior CI
> deploy had produced a content hash. Note the confirmation needed a **content**
> change: a pipeline-only commit leaves the build identical, so the deploy
> no-ops and keeps the previous ID, which looks like the fix failing.*)*

Then repeat for the preview site by pushing to the preview branch, and add
`curl -sI "https://<preview-host>/" | grep -i x-robots-tag`.

### Phase 7 — Tear down the host being migrated from

Skip only if this is a brand-new site with no previous host.

**Removing a deploy job stops updates; it does not stop the old host serving.**
It keeps answering with the last build it received, indefinitely, on a URL that
is still public and still indexable. Two hosts serving the same content is a
live duplicate-content problem, and it is exactly the kind of loose end that
survives because attention has already moved to the new host.

GitLab Pages, the common case:

```bash
# The job is already gone from .gitlab-ci.yml — that is not enough.
glab api --method DELETE "projects/<url-encoded-path>/pages"
```

`glab api --method DELETE` **prints nothing on success**, so verify rather than
trusting the silence — and verify the *hostname*, not just the API, since the
dashboard can show an empty state while the edge still serves:

```bash
glab api "projects/<url-encoded-path>/pages"        # want: "deployments":[]
curl -sI https://<old-host>/ | head -3              # want: NOT 200 with content
curl -sL https://<old-host>/ | grep -ci '<brand>'   # want: 0
```

*Verified 2026-09-01:* after the DELETE, `deployments` was `[]` and the Pages
host went from `200` to a `302` into GitLab auth, ending at a `403` sign-in with
none of the site's content — confirming it no longer serves rather than merely
no longer updating.

GitHub Pages, including the split where Pages serves a second repository that
only holds the built site:

```bash
gh api -X DELETE repos/<owner>/<pages-repo>/pages   # 204, prints nothing
gh api repos/<owner>/<pages-repo>/pages             # want: 404 Not Found
curl -sI https://<old-host>/ | head -3              # want: NOT 200 with content
```

Then archive the target repository and remove whatever pushed to it (a
GitHub App or deploy key), or the next publish run recreates the content.
A custom domain stays attached to the Pages site until the DELETE; repoint
its DNS to Bunny (`bunny-custom-domain`) in the same window.

For other origins the mechanism differs but the rule does not: Netlify/Vercel
projects must be deleted or unlinked, an S3 + CloudFront origin needs the
distribution disabled, and a reverse-proxied origin keeps answering until its
vhost is removed. **Do not leave the old host as an accidental fallback.** If
it is deliberately kept as a rollback target, say so explicitly and put a
`noindex` header on it — an unmanaged copy is not a rollback plan.

---

## Loop Exit Conditions

Stop and report when all hold, **for each site provisioned**:

- Pipeline (GitLab) or workflow run (GitHub) green on the default branch
- Directory-style URLs resolve with and without a trailing slash
- Unknown path returns 404 **with the project's own error page**
- HTML `max-age=0`, hashed assets `max-age=86400`
- Storage origin returns 401 directly
- A second identical pipeline run reports `unchanged: true`
- **The deployment record's `gitSha` matches the pushed commit, and `current`
  moved to that deploy** — proof the pipeline produced it, not a laptop. Do
  **not** require `id` itself to be the short-sha: `id` falls back to a content
  hash whenever `dirty` is true, which a CI workspace routinely is. See the
  warning in Phase 6.
- The 404 body is the project's own page, and `Custom404FilePath` points at the current deploy

**Preview only**, if one was provisioned:

- Pipeline green on the preview branch, and the two branches deploy only their
  own site
- `X-Robots-Tag: noindex, nofollow` present on the preview host and **absent**
  on the live one
- The preview site has no custom domain attached

If no preview site was provisioned, confirm instead that `deploy:preview` was
removed from the pipeline (or `PREVIEW_BRANCH` left empty) and that no
`*_PREVIEW` CI variables were created.

Stop and ask if: the deploy needs credentials beyond those above; the runner
cannot reach `api.bunny.net` or `storage.bunnycdn.com`; a deploy takes long
enough to threaten the job timeout (record the number — it is an open question
in the knowledge base); or the preview branch is unprotected, since protected
variables will not reach it.

---

## Known Gotchas

Read **Known gotchas** in `bunny-knowledge` first. Deployment-specific ones:

| Symptom | Cause | Fix |
| --- | --- | --- |
| Job hangs with no output | Interactive site picker without a TTY | Pass `--site` and `--output json` |
| `bunny api` 500 in a job | Only on Windows runners (Git Bash) | Linux runners are unaffected; locally use `MSYS_NO_PATHCONV=1` |
| Unknown paths get Bunny's generic 404 | The build has no root `404.html`, so `Custom404FilePath` stays empty and no fallback exists | Add the generator's 404 route (`app/not-found.tsx`, `src/pages/404.astro`); check `notFound` in `deployments list` |
| Deploy no-ops when you expected a change | Identical content hash | `--force`, or check the build actually changed |
| Preview pipeline fails reading a variable | Preview branch not protected; protected variables do not reach it | Protect the branch, or unprotect the variables (worse) |
| `deploy:preview` runs on a project with no preview site | `PREVIEW_BRANCH` still set while the job was left in place | Clear `PREVIEW_BRANCH` or delete the job |
| Preview and live both deployed from one push | Both `rules:` matched — e.g. `PREVIEW_BRANCH` equals the default branch | They must differ; check the variable |
| Preview site appearing in search results | `X-Robots-Tag` edge rule missing or matching the wrong hostname | Re-apply it against the preview hostname; the pipeline warns in `after_script` |
| Job fails on an empty `BUNNY_STORAGE_ZONE_ID` | Variables were created unsuffixed, or the project still has only the older `BUNNY_SITE_LIVE` | Create the `_LIVE` set (Phase 4a); the template maps suffixed project variables onto bare names inside the job |
| Everything passes but you cannot tell whether CI ran | Someone deployed by hand first | Compare the record's `gitSha` to the pushed commit and check `current` moved. **Not** the shape of `id` — a healthy CI deploy is usually a content hash |
| A pipeline that worked suddenly 401s | Its scoped key expired or was deleted. If *every* pipeline 401s, they still share the account API key and it was regenerated | Clone the key in the dashboard with a new expiry and replace the secret. For a shared account key, move each project to a scoped key (Phase 4a) |
| `403` with `scopedApiKey.forbidden` | The deploy passes the site name, which a key limited to selected zones cannot look up; or a zone or permission is missing from the key | Use the storage zone ID; compare the key's **Details** in the dashboard with Phase 4a. Keys cannot be edited, so clone or recreate |
| `unchanged: false` but the site looks stale | Browser cache from before the site revalidated HTML (router era) | Hard-reload; confirm Phase 2 shows `public: 0` |
| `Failed to execute bunny binary: spawnSync …/bunny ENOENT` | Alpine image with a CLI older than 0.25.0, which has no musl build | Use `node:22`, not `node:22-alpine` |
| `No site found for "<name>"` on a site that exists | A router-era site seen through CLI ≥ 0.16 — **not** a bad key or an unset variable ([BunnyWay/cli#275](https://github.com/BunnyWay/cli/issues/275)) | `bunny sites migrate <storage-zone-id>`, and raise the pin in the same window. A bad key gives a 401 instead, which is how to tell them apart |
| Deploy job burns its full timeout on the purge step | Bodyless `bunny api POST` blocking on stdin | `--body '{}' < /dev/null`; `\|\| true` cannot rescue a hang |
| Live deploy ID is a content hash on every CI run | `\| tee deploy.json` creates an untracked file before the CLI reads the tree | Git-ignore `deploy.json` |
| `environment:url` resolves to nothing in the GitLab UI | It was set to `$CI_ENVIRONMENT_URL`, which is *derived from* that field | Use the literal hostname |
| GitHub: `deploy-site` fails with `Not logged in.` | The secret is empty in this run: an environment secret whose deployment branch policy excludes the branch, or a misspelled name | `gh secret list --env <env>`; check the environment's branch policy |
| GitHub: deploys `site: ""` | The suffixed variable for this target does not exist, so `vars[...]` resolves to empty | `gh variable list`; the names must be `BUNNY_STORAGE_ZONE_ID_LIVE` / `_PREVIEW` exactly |
| GitHub: two deployment records per run, one under `production` | The action's `deployments` input left at its default | `deployments: "false"`; the job's `environment:` already records it |
| GitHub: a pull request's content went live | The workflow was wired to `pull_request` | Deploy only on `push` to the site branches and `workflow_dispatch`; check PR builds in a separate workflow that never deploys |
| GitHub: the deploy ran a different CLI than expected | `cli_version` omitted, so the action's default range applied | Pass the exact pin |
| Deploy goes to the OLD site after repointing the variables | `glab variable set` only **creates**; on an existing key it prints `has already been taken` and **exits 0**, so the old value silently survives | Use `glab variable update` for existing keys, and verify by re-reading — comparing `\|value\|` lengths is enough and prints no secrets |
| Default branch quietly broken after renaming a variable | The pipeline on `main` still references the old name, which now resolves to empty | Land the pipeline change first, or rename and merge together |
