---
name: "bunny-knowledge"
description: >-
  Shared knowledge base for hosting static sites on bunny.net — the Bunny Sites model
  (storage zone + pull zone + CLI-managed edge rules), the router era (CLI ≤ 0.15) vs.
  the edge-rule era (≥ 0.16) and `bunny sites migrate`, the `bunny` CLI and the commands
  its `--help` hides, cache policy and why custom cache rules silently lose, custom error
  pages (per-deploy 404, legacy fallback, and the 502/504 decoy), deploy and rollback
  semantics, access-log retention and IP anonymization for privacy policies, credentials, standalone Edge Scripts, and the Windows path-mangling trap.
  Not invoked directly.
user-invocable: false
---

# Bunny.net Static Hosting Knowledge Base

**bunny.net** (BunnyWay d.o.o., Ljubljana) sells CDN, object storage, edge
scripting, DNS and databases. This file is the shared reference for hosting a
**static site** on it — a build directory with no server-side runtime. The other
Bunny skills of this plugin load this file first.

The architectural reasoning behind choosing Bunny lives in the codex at
`dev-codex/sovereign-static-site-delivery/`. This file carries the procedure.

> [!IMPORTANT]
> **Draft status.** Everything marked *verified* below was measured against a
> live site — on 2026-08-31 by hand, and on 2026-09-01/02 additionally through
> a **green GitLab pipeline serving on a custom domain** (an Astro site,
> site `acme-website-live`,
> region DE confirmed via `cdn-storageserver: DE-1142`). Everything marked *unverified* is from
> documentation or reasoning and has not been exercised. Update the markers as
> they are confirmed — do not quietly promote a claim.
>
> **"Verified" here means observed at least once, not proven general.** The CI
> claims rest on a single project and one generator. Where
> that distinction matters, the marker says so.
>
> **Two architectures.** Everything measured before 2026-10-24 was measured on
> **router-era** sites (CLI ≤ 0.15.x). CLI **0.16.0** replaced the router with
> pull-zone edge rules; see *Router era vs. edge-rule era* below. Claims about
> the edge-rule era are marked with what they rest on — one migrated site
> (2026-10-24) and the CLI source.

## Mental model: a "site" is two zones plus edge rules

`bunny sites create` provisions and links a storage zone and a pull zone, and
writes a set of edge rules onto the pull zone. Knowing they are separate
matters, because some operations address one and not the others:

| Resource | Holds | Addressed by |
| --- | --- | --- |
| **Storage zone** | The uploaded deploys, `_bunny/site.json` (the site's state), and the per-deploy 404 setting | Storage API + zone password |
| **Pull zone** | Cache and delivery config, hostnames, and the site's edge rules | `bunny api /pullzone/<id>` |

The CLI owns every edge rule whose description starts with `bunny sites:` and
rebuilds them in full on each publish. A rule without that prefix is
*foreign*: the CLI leaves it in place, but it shares the pull zone with the
site's rules and can be silently overridden by them (see *Cache policy*).

| Rule (`bunny sites: …`) | Does |
| --- | --- |
| `serve the published deploy` | Routes every request to storage path `deploys/<current-id>/`. Retargeted on each publish, which is what "publish" and "rollback" mean |
| `block direct deploy access` | 403 on `*/deploys/*` |
| `block site state access` | 403 on `*/_bunny/*` |
| `browser-cache static assets (1–3)` | `max-age=86400` on asset extensions (css, js, fonts, images, wasm…) |

They are named `sites-<name>-<suffix>` in the dashboard; `bunny sites` commands
take the clean `<name>`.

### Router era vs. edge-rule era

| | Router era (CLI ≤ 0.15.x) | Edge-rule era (CLI ≥ 0.16.0) |
| --- | --- | --- |
| Routing | An Edge Script (`<storage-zone-name>-router`) on the pull zone | The `serve the published deploy` edge rule — no runtime in the path |
| State | `_bunny/site.json` **version 1** | **Version 2** |
| `/path` without slash | Redirected to `/path/` | Served directly; both forms 200, no redirect |
| HTML / asset browser cache | 30-day default until corrected by hand | Set by the CLI: HTML `max-age=0`, assets 1 day |
| 404 page | Only `bunnycdn_errors/404.html` at the storage root | Per-deploy `deploys/<id>/404.html` (0.17+) |

**A newer CLI does not see a router-era site at all.** `sites list` returns `[]`
and `sites deploy` fails with `No site found for "<name>"`, with no hint at the
cause ([BunnyWay/cli#275](https://github.com/BunnyWay/cli/issues/275)). The
cure is the hidden command `bunny sites migrate <storage-zone-id>`. It moves the
site in place, keeping its domain, certificate and deploy history. Pass the
**storage zone ID**, or the full storage zone name: the clean site name fails
with `No storage zone found`.

The migration does four things:

1. Detaches the router.
2. Writes the edge rules and cache settings.
3. Republishes the current deploy.
4. Rewrites the state to version 2 and deletes the router script.

The CLI warns that the site "briefly serves its raw storage origin while the
rules land". *(Verified on a migrated site, 2026-10-24: every route still served, and
`/_bunny/` and `/deploys/` answered 403 afterwards.)*

**Migrate and raise the CI pin in the same window.** After the migration, the
old CLI cannot read the version-2 state, so every pipeline still pinned to
0.15.x fails its deploy job until the pin moves. Hold other merges to the
default branch until it does.

**How the names are derived.** The CLI builds them itself; Bunny's API only
receives the finished names. *(Read from the `@bunny.net/cli` 0.15.1 bundle,
2026-10-20.)*

| Name | Rule |
| --- | --- |
| Site `<name>` | Must match `^[a-z0-9][a-z0-9-]{1,45}[a-z0-9]$`: 3–47 chars, lowercase letters, digits and dashes, no leading or trailing dash |
| `<suffix>` | 6 characters from `[a-z0-9]`, drawn from `crypto.getRandomValues` — random, not a hash of the name, so it cannot be predicted or reproduced |
| Storage zone | `sites-<name>-<suffix>`; on a name collision the CLI draws a new suffix, up to 3 tries |
| Pull zone | Tries the storage zone's name first; on a collision it draws a **new** suffix, so the pull zone *can* end up named differently from its storage zone. Normally both are identical |
| Router script *(router era only)* | `<storage-zone-name>-router` |
| Public hostname | `<pull-zone-name>.b-cdn.net` |

The CLI finds a site again by matching zone names against
`^sites-<name>-[a-z0-9]{6}$` (case-insensitive): the site name is stored
**nowhere but inside the zone names**. Two consequences:

- **Renaming a zone in the dashboard detaches it from `bunny sites`.** The
  commands no longer find the site.
- **Names that share a prefix do not collide.** `acme` would not match
  `sites-acme-website-live-hfqqk9`, because the part after `sites-acme-` is
  not exactly six characters.

Because the pull zone name can differ from the storage zone name, take
`BUNNY_STORAGE_ZONE_*` from the storage zone (`bunny api GET /storagezone/<id>`
→ `.Name`), not from the hostname.

> [!IMPORTANT]
> **The site name is permanent — there is no rename.** Both zones and the
> public `sites-<name>-<suffix>.b-cdn.net` hostname are derived from the
> name at creation. `bunny sites` offers create / list / show / open / deploy /
> deployments / domains / ssl / ci / link / unlink / **delete** — and nothing
> else. Changing a name means creating a second site and migrating: both cache
> corrections, the error-page upload, every CI variable, `bunny.jsonc`, and the
> pipeline's `environment.url`. *(Verified 2026-09-01.)*
>
> The `<suffix>` is generated by Bunny and cannot be chosen or carried over, so
> a migrated site gets a **new** hostname — you can keep a naming convention
> across sites, never an exact hostname.
>
> **So pick the name as if a preview site already existed**, and give the live
> site its role marker up front: `<product>-website-live`, not
> `<product>-website`. Otherwise adding a preview later leaves the mismatched
> pair `<product>-website` and `<product>-website-preview`. The name is
> normalized to `<product>-website-…` whatever the repo is called — see
> Phase 0 of `bunny-deployment`. This is the same argument as suffixing the CI
> variables `_LIVE` from the first commit, and it has the same escape cost — except that
> a variable can at least be renamed in the GitLab UI, while a site cannot be
> renamed at all.
>
> Migrate **before attaching a custom domain** if you migrate at all. Afterwards
> it also means re-attaching the domain, re-issuing TLS, and a DNS change with
> propagation, plus a window serving from the wrong zone.

Two consequences that bite:

- **Deploys write into `deploys/<id>/` inside the storage zone**, never to its
  root. Anything at the root — the legacy custom error page — survives deploys
  and is invisible to them.
- **The site's own rules are rewritten on every publish**, so hand-editing a
  `bunny sites:` rule is undone by the next deploy, and a foreign rule that
  competes with one of them loses without any error. See *Cache policy*.

## The CLI

Official: `bunny` — repo `BunnyWay/cli`, npm `@bunny.net/cli`. Verified at
v0.15.1 (router era) and v0.20.2 (edge-rule era); v0.20.3 and v0.21.0 crash on upload (below), so pin 0.21.1, the first fixed release.

```bash
npm install -g @bunny.net/cli     # Windows: the curl|sh installer is Unix-only
bunny login                       # browser flow; stores a profile
bunny whoami
```

Config lands in the first of `$XDG_CONFIG_HOME/bunnynet.json`,
`~/.config/bunnynet.json`, `~/.bunnynet.json`, `/etc/bunnynet.json`. For CI,
set `BUNNYNET_API_KEY`. Since 0.25.1 the standalone binaries no longer load a `.env`
from the current folder, so a key kept there has to be exported.

There is **no Scoop or winget package** (checked 2026-08-31), so npm is the
Windows route.

> [!CAUTION]
> **Pin the CLI version in CI, and run a pin older than 0.25.0 on a glibc image.**
> Two independent failures, both first seen on 2026-09-01:
>
> - **`bunny sites` changes architecture between minors.** It is a public
>   preview, and 0.16.0 replaced the router with edge rules and a new state
>   format. Every router-era site then vanished from the newer CLI: `sites list`
>   returned `[]` and `sites deploy` failed with `No site found for "<name>"`.
>   This was first misread as a lookup regression, and pinned at 0.15.1. The
>   real cure is `bunny sites migrate`; see *Router era vs. edge-rule era*. An
>   unpinned `npm install -g @bunny.net/cli` breaks a pipeline the day such a
>   release ships. **Pin an exact version, currently `@bunny.net/cli@0.21.1`.**
> - **0.20.3 and 0.21.0 crash on upload; 0.21.1 fixes it.** 0.20.3 switched deploy uploads from a
>   stream to a `Bun.file()` blob
>   ([BunnyWay/cli#270](https://github.com/BunnyWay/cli/pull/270)). Its
>   embedded Bun 1.3.11 then panicked with `panic(main thread): Floating point
>   error` in CI, about 0.85 s into `sites deploy`. The
>   normal and the baseline binary both crashed. The decoded trace ends in
>   `HTTPRequestBody.detach` → `Blob.detach` → the allocator. The wrapper's
>   final line, "illegal instruction; this CPU is not supported", is wrong:
>   the runner has AVX2. **Nothing is published when it crashes.** The site
>   keeps its previous deploy, so a failed attempt is harmless. 0.15.1 through
>   0.20.2 embed the same Bun but stream their uploads, which is what worked.
>   *(Verified 2026-10-24, pipeline `2984236938` of a migrated site; the trigger inside Bun
>   is inferred from the trace and the diff, not reproduced.)* Reported as
>   [BunnyWay/cli#276](https://github.com/BunnyWay/cli/issues/276). 0.21.0
>   still embeds Bun 1.3.11. 0.21.1 rebuilds the binaries with Bun 1.4.4
>   (cli#277, cli#283) and keeps the blob upload. *(0.21.1 verified
>   2026-11-07, pipeline `3039263594` of a hand-written site: `unchanged:
>   false`, 89 files, live.)*
> - **Re-test a raised pin with a real deploy, never with `sites list` alone.**
>   0.20.3 passed `sites list` and crashed on its first upload. Read-only
>   commands send no request body. Nor does a deploy of an unchanged build:
>   a commit that only raises the pin leaves the output byte-identical, the
>   deploy reports `unchanged: true`, and nothing is uploaded. Check for
>   `unchanged: false` before calling the pin tested. The `bunny-deployment`
>   templates therefore write the pin into the build (`deploy-cli.txt`), so
>   any pin change, Renovate's included, makes the next deploy upload. Its
>   first real test is then the deploy after merge, which is safe because a
>   crash publishes nothing: revert the pin and the site keeps its previous
>   deploy. A throwaway site, created, deployed to once from the CI image and
>   then deleted, tests the upload path before the merge instead.
> - **Renovate: no automerge for the CLI, and say what to do in the MR.** The
>   pin sits in an `npm install -g` line (GitLab) or `cli_version:` (GitHub),
>   which needs a custom regex manager (`renovate-onboarding`, step 2), and
>   the MR pipeline never runs the CLI. Give `@bunny.net/cli` a
>   `packageRules` entry with a `prBodyNotes` line: the deploy after merge
>   exercises the new CLI with a real upload, and a red `deploy:live` means
>   revert, nothing was published. Add `"automerge": false` to it where an
>   automerge rule exists. The general rule is `renovate-knowledge` →
>   *Dependencies only deploy or publish jobs run*.
> - **Before 0.25.0 the CLI cannot run on musl.** 0.25.0 ships musl builds
>   (cli#334; not exercised here). Older releases, the 0.21.1 pin included, have
>   none — `optionalDependencies` lists only `linux-x64`, `linux-arm64`,
>   `darwin-x64`, `darwin-arm64`, `windows-x64`. On `node:22-alpine` the package
>   installs cleanly and then fails with `Failed to execute bunny binary:
>   spawnSync …/cli-linux-x64/bunny ENOENT`. That `ENOENT` is the missing ELF
>   interpreter, not a missing file, which is why it reads as a packaging fault
>   rather than a libc mismatch. Use a glibc image. *(Verified up to 0.21.1.)*
>
> **Telling a credential problem from these:** a bad or absent key returns
> `{"error":"Authorization has been denied for this request.","status":401}`.
> An empty result with a valid-looking key is *not* an auth failure. It is
> usually a router-era site seen through a newer CLI. Compare against
> `npx @bunny.net/cli@0.15.1 sites list`: if that one lists the site, migrate
> it.

> [!IMPORTANT]
> **`bunny --help` does not list `bunny sites`.** The top level advertises only
> `login / whoami / db / dns / scripts / sandbox / config / skills / docs /
> open / api`, and the CLI's overview docs cover only databases, edge scripts
> and sandboxes. The entire static-site product is missing from both while
> being present and working. Treat the human-facing help as incomplete and the
> **agent skill** as the real inventory:
>
> ```bash
> bunny skills install     # AGENTS.md + .agents/skills/bunny-cli/
> ```
>
> Run it in a throwaway directory and read `references/sites.md`. `--global`
> writes into `~/.claude/skills` and `~/.agents/skills`.

`bunny api <METHOD> <path>` covers everything the typed commands do not —
pull-zone settings and edge rules in particular. Add `--body '<json>'` and
`--output json`.

> [!WARNING]
> **Git Bash mangles `bunny api` paths on Windows.** `/pullzone/<id>` is
> rewritten to `https://api.bunny.net/C:/Program Files/Git/pullzone/<id>`,
> which returns a **500 that looks like a Bunny fault**. A path containing `?`
> (e.g. `/pullzone?page=0`) is not rewritten, so list endpoints appear to work
> while single-resource ones fail — a confusing signature.
>
> **Scope the fix to the invocation — `MSYS_NO_PATHCONV=1 bunny api …` — rather
> than `export`ing it.** Exported, it applies to every command in the shell,
> and it stops Git Bash translating MSYS-style paths for *other* tools too. The
> failure that causes is remote from the cause: reading the account key with
> `jq -r … "$HOME/.config/bunnynet.json"` dies with `Could not open file
> /c/Users/<you>/.config/bunnynet.json: No such file or directory`, because jq
> is a native Windows binary receiving an untranslated MSYS path. The file is
> plainly there, so this reads as a jq or permissions problem rather than as
> fallout from a variable exported for an unrelated reason. Scoping per
> invocation gives the `bunny api` fix without the collateral damage.
> *(Both verified 2026-09-01.)*

## Regions and sovereignty

`--region DE` (Frankfurt) is the default for `bunny sites create`. Confirm from
a response header: `cdn-storageserver: DE-…` *(verified)*.

Storage location is chosen; **edge PoP is not** — the PoP answering a request
is whichever is nearest the visitor, so a German visitor is typically served
from Frankfurt and a French one from Paris. `Server: BunnyCDN-<POP>-…` and
`CDN-RequestCountryCode` show which answered.

BunnyWay d.o.o. is Slovenian with no US parent, so there is no FISA 702 or
CLOUD Act exposure at the corporate layer. Claim "stored and served within
Europe by European companies", not "German end to end".

> [!NOTE]
> **STACKIT CDN is white-labeled Bunny** *(verified 2026-08-31, undocumented by
> STACKIT)*. If a project already fronts something with STACKIT CDN, it is
> already on Bunny's edge — via a reseller that does not expose edge rules,
> index-document handling, or custom error pages.

## Deploys

```bash
bunny sites deploy ./out --site <name>     # Next.js output: "export"
bunny sites deploy ./dist --site <name>    # Astro
bunny sites deployments list --site <name>
bunny sites deployments publish --previous --force --site <name>
bunny sites deployments publish <id> --force --site <name>
bunny sites deployments prune --keep 10 --site <name>
```

*Verified:* deploy IDs are the git short-sha on a clean tree, otherwise a
content hash; identical content no-ops (`unchanged: true`); rollback and
roll-forward both work and are pointer flips plus a purge, so no files move;
`prune` never removes the live or previous deploy; dotfiles and `node_modules`
are never uploaded.

**A site created with CLI 0.23 or later keeps only the live and the previous deploy**
(cli#317; older sites opt in). Rollback then reaches one deploy back, and
`publish <id>` of an older one finds nothing. For more depth, set `sites.keep` in
`bunny.jsonc` or pass `--keep <n>` to `sites deploy`. *(CLI changelog, not exercised.)*

> [!WARNING]
> **"Clean tree" is stricter than it sounds, and a CI workspace usually is not
> one.** `deployments list -o json` returns `source`, `gitSha` and `dirty` per
> deploy, and the ID falls back to the content hash whenever `dirty` is true —
> *even though `gitSha` is resolved correctly*:
>
> ```json
> { "id": "7870b133161a", "source": "content",
>   "gitSha": "9e391cd9", "dirty": true, "files": 30 }
> ```
>
> One untracked file is enough. A pipeline that pipes the deploy output through
> `| tee deploy.json` creates exactly that, because the shell opens the file
> **before** the CLI inspects the tree — so the job silently loses provenance on
> every run. Git-ignore such files.
>
> **Never treat "the ID is not a short-sha" as evidence that CI did not
> publish.** Compare `gitSha` and `current` instead. *(Verified 2026-09-01.)*
>
> Git-ignoring the offending file **does** restore a git-sha ID: the next
> content-changing deploy reported `{"id":"39f84e16","source":"git",
> "unchanged":false}`, where every prior CI deploy had produced a content hash.
> *(Verified 2026-09-01.)* Confirming this requires a change to the **site's
> content** — a pipeline-only commit leaves the build byte-identical, so the
> deploy no-ops and keeps the previous ID, which reads as the fix not working.

*Verified:* the storage origin returns **401** without a key, and
`deploys/<id>/…` paths are not addressable through the CDN. Origin isolation
needs no configuration.

**Deploying is publishing.** There is no preview URL and no unpublished deploy.
Review-before-live therefore needs a second site — see below.

> [!IMPORTANT]
> **Order every pipeline step by what it costs to fail.** Because the deploy
> step publishes, anything sequenced after it that can fail has already lost:
> the job goes red *with the new content live*. The custom error page is the
> usual casualty — uploaded after the deploy, a bad storage credential leaves a
> published site serving a stale error page.
>
> So put everything that can fail on a credential **before** `sites deploy`, and
> keep only genuinely optional work after it (the purge, the smoke test). The
> error page is safe to upload first: it lives at the storage zone root, outside
> `deploys/<id>/`, so it is independent of which deploy is live. *(Verified
> 2026-09-01.)*

> [!WARNING]
> **The deploy job cannot be exercised before it is merged.** Because deploying
> publishes, the job must be gated on the default branch — so a merge request
> builds, but never runs the deploy path. Nothing in a green MR pipeline tells
> you the deploy job works.
>
> On a project with no preview site, the consequence is blunt: **the first real
> execution of an untested deploy job is a merge to `main`.** Every command can
> have been verified by hand and the job can still fail on something only CI
> has — a different libc, no TTY, a variable that does not reach the runner.
> Expect the first merge to be the test, and prefer merging when someone can
> watch it. *(Verified 2026-09-01: every command verified by hand beforehand;
> the job still failed on the first merge, on the container image.)*

`--output json` emits `{ id, production, unchanged, live }` — use it in CI.
Interactive prompts are suppressed under `--output json` and by `--force`, so
pass the site explicitly in a pipeline or commit `bunny.jsonc`.

## Preview environments — optional, and one long-lived site if used

Because every deploy publishes, a review environment is a **second Bunny site**.
Whether to have one is a per-project decision, not a default — ask.

**Skip it** when the site is small enough that a bad deploy is cheap to roll
back (`deployments publish --previous` is instant), when one person writes and
ships, or when content is reviewed in the merge request and nobody needs to see
it rendered on a URL. A second site is a second set of resources, a second
error page, a second cache configuration, and a second thing to keep in step.

**Have one** when non-developers approve content, when a redesign lands over
several merges and needs to be seen whole, or when stakeholders expect a link
rather than a local dev server.

**And one argument that has nothing to do with content review: a preview site
is how the deploy job gets tested at all.** The preview job runs the *same job
body* as live — same image, same CLI, same 404 upload, same purge — against a
non-production target, on a branch that is merged into far more often than
`main`. Without it there is no rehearsal: the pipeline's first real run is a
merge to the default branch, publishing as it goes.

That cuts against the "one person writes and ships" case for skipping a preview
site, because a solo maintainer is precisely who has nobody watching when the
first merge breaks. Weigh it as a CI-safety question as much as an editorial
one, and note it is a *one-time* benefit — once the pipeline is proven, only
the editorial argument keeps the second site alive.

If used, two shapes are possible; **use the first**.

| Shape | Trigger | Verdict |
| --- | --- | --- |
| **One preview site**, `<name>-preview` | Merge to a protected branch (`develop` or `preview`) | **Use this.** One extra site, one URL people learn, predictable cost |
| One site per feature branch | Every push to any non-default branch | **Avoid.** See below |

Per-branch previews look attractive and are the wrong trade here. Each Bunny
site is a storage zone and a pull zone, and **nothing tears them down when a
branch is deleted**. A busy repo
accumulates sites nobody remembers creating, each holding a full copy of the
build. There is no per-branch URL convention either, so reviewers get a
different hostname every time. The gain — parallel review of several branches
— rarely justifies it for a marketing site, where changes are usually
sequential.

So: `main` → the live site, a protected `develop` (or `preview`) branch → the
preview site. A feature branch is reviewed by merging it to that branch, which
is the same gate the content itself goes through.

Anything done by hand to one site does not cover the other. The noindex rule
below, and the fallback `bunnycdn_errors/404.html` upload where it is still
used, are per pull zone and per storage zone.

> [!WARNING]
> **Keep the preview site out of search results.** It serves the same content
> on a public `*.b-cdn.net` hostname, which is duplicate content and can be
> indexed. Add a response-header edge rule to the preview pull zone only:
>
> ```bash
> MSYS_NO_PATHCONV=1 bunny api POST /pullzone/<preview-pullzone-id>/edgerules/addOrUpdate --body '{
>   "ActionType": 5,
>   "ActionParameter1": "X-Robots-Tag",
>   "ActionParameter2": "noindex, nofollow",
>   "Enabled": true,
>   "Description": "keep preview out of search indexes",
>   "TriggerMatchingType": 0,
>   "Triggers": [{ "Type": 0, "PatternMatchingType": 0,
>     "PatternMatches": ["https://<preview-hostname>/*"] }]
> }'
> ```
>
> `ActionType 5` is *Set Response Header*. It is a foreign rule, so the CLI
> leaves it alone, and no `bunny sites:` rule sets that header to compete with
> it. **Unverified:** confirm the header lands with `curl -sI`. For a stronger gate, Bunny also offers token
> authentication on a pull zone; heavier, and usually unnecessary.

Never attach the production domain to the preview site — see
`bunny-custom-domain`.

## Cache policy — set by the CLI, leave it alone

**Edge-rule era (CLI ≥ 0.16): nothing to configure.** `sites create`,
`sites migrate` and a site's first publish set the pull zone themselves:

- **Edge cache:** `CacheControlMaxAgeOverride = 2592000`, 30 days. The CLI
  purges twice on every publish, so this lifetime does no correctness work.
- **Browser cache for HTML:** `CacheControlPublicMaxAgeOverride = 0`, so HTML
  revalidates on every view.
- **Browser cache for assets:** the three `browser-cache static assets` rules
  give `max-age=86400` (ActionType 16) to css, js, mjs, woff2, svg, png, jpg,
  jpeg, webp, ico, wasm, onnx, woff, ttf and otf.

*(Read from the CLI source. Measured on a migrated site, 2026-10-24: HTML
`public, max-age=0`, `/_astro/*.css` `public, max-age=86400`.)*

> [!WARNING]
> **Do not add a cache rule of your own on top — it silently loses.** The
> router-era recipe added an "immutable hashed assets" rule (ActionType 10,
> `31536000`) on `/_next/static/*` and `/_astro/*`. On a migrated site it stayed
> on the pull zone and changed nothing: the hashed CSS it matched kept being
> served at the CLI's `max-age=86400`. A type-10 rule does not set what the
> browser sees once a type-16 rule matches the same file. Every rule carries
> `OrderIndex 0`, so there is no order to fix it with either. *(Verified on
> a migrated site 2026-10-24; the dead rule was deleted the same day.)*
>
> The rule bought one year instead of one day of browser caching for files that
> are content-hashed anyway. A returning visitor revalidates after a day with a
> cheap `304`, so correctness never depended on it. Repairing it would mean a
> second type-16 rule competing with one the CLI rewrites on every publish, with
> no defined winner. That fight isn't worth it. **On every migrated site, delete
> the old rule** rather than leave dead config that reads as if it worked.

**Router era (CLI ≤ 0.15.x): the defaults were unsafe.** A fresh zone carried
the 30-day `CacheControlMaxAgeOverride` with no public override, which
browser-cached **HTML** for 30 days. No purge can reach a browser cache. The
fix was `CacheControlPublicMaxAgeOverride: 0` plus the asset rule above.
Migrating applies the first of the two and makes the second obsolete, so a
router-era site needs migrating, not hand-correcting.

Purge by hand, which should rarely be needed now that publishing purges:

```bash
MSYS_NO_PATHCONV=1 bunny api POST /pullzone/<id>/purgeCache --body '{}' < /dev/null
```

> [!CAUTION]
> **A bodyless `bunny api POST` hangs forever — pass `--body '{}' < /dev/null`.**
> With no `--body`, the CLI reads the request body from **stdin**. Given a
> terminal or an inherited pipe it simply waits, producing no output, no error
> and no exit code. Nothing downstream can rescue it: `|| true` needs a process
> that exits, `set -e` needs a non-zero status, and a `test`/`if` on the result
> never runs. In CI only the **job timeout** ends it, so the symptom is a job
> that burns its full timeout on a step that normally takes under a second, and
> the log stops at a command that looks correct. Belt and braces — `--body '{}'`
> satisfies the CLI, `< /dev/null` guarantees a closed stdin regardless of what
> the runner attaches. *(Verified 2026-09-01: cost a 3-minute timeout to find,
> on the purge call in this very section.)*

> [!TIP]
> **A build that is not byte-reproducible quietly defeats `unchanged: true`.**
> The no-op is keyed on a content hash, so any nondeterminism in the build —
> a timestamp, an embedded path, a generated asset name that varies — makes
> every deploy upload a "new" site and re-hash every asset, costing returning
> visitors a fresh download of files that did not really change.
>
> A worked example: Tailwind v4 auto-detects content by scanning the project
> and honoring `.gitignore`. A pipeline running `npm ci --cache .npm` puts the
> npm cache **inside** the project, so unless `.npm/` is git-ignored Tailwind
> scans it and emits utilities for class-like tokens found in package metadata.
> The CSS then depends on the runner's cache state, and the bundle hash moves
> for no reason. *(Verified 2026-09-01 — diagnosed from a CSS bundle that
> differed between a local and a CI build.)*
>
> Worth knowing because the symptom is invisible on the Bunny side: deploys
> simply never report `unchanged: true`, which reads as "the site changed"
> rather than "the build is nondeterministic". If a repeat deploy of untouched
> content is not a no-op, suspect the build before suspecting Bunny.

Because assets are content-hashed and immutable, **purging is an optimization,
not a correctness requirement** — a missed purge costs freshness, never a page
referencing assets that no longer exist. This only holds for generators that
fingerprint; Eleventy, Jekyll and default Hugo do not.

## Error pages — the per-deploy page, a legacy fallback, and a decoy

> [!CAUTION]
> One custom-error feature is easy to find and is **not** about 404s. It saves
> successfully and never fires for a missing page. *(Verified.)*

| Mechanism | Covers | Where |
| --- | --- | --- |
| Storage zone `Custom404FilePath` → `/deploys/<id>/404.html` | **404**, from the build's own root `404.html` | Set by `sites deploy` on every publish — CLI **≥ 0.17** |
| `bunnycdn_errors/404.html` in the storage zone | **404**, when no `Custom404FilePath` is set | Storage zone **root**, uploaded by hand or CI; no dashboard control |
| `ErrorPageEnableCustomCode` / `ErrorPageCustomCode` on the pull zone | **502 / 504** — origin failed or timed out | Dashboard → Security → *502/504 error pages* |

A 404 is not an origin failure. Storage answered correctly and said the key
does not exist, so the pull-zone setting never applies.

**Edge-rule era (CLI ≥ 0.17): the build's own `404.html` is the error page.**
When the deploy directory has a root `404.html`, `sites deploy` records that on
the deploy. Every publish, rollbacks included, then points the storage zone's
`Custom404FilePath` at that deploy's copy. An SPA build gets `index.html`
instead, with `Rewrite404To200`. Because the page always comes from the live
deploy, its fingerprinted asset links always resolve, so the self-contained
constraint below no longer applies. Nothing needs uploading, and no storage
password is needed. *(Verified 2026-10-24 on a migrated site, the first CI deploy on
0.20.2: the deploy record carries `notFound: "404"`, the storage zone shows
`Custom404FilePath: /deploys/56b6df73/404.html`, and unknown paths at any depth
return 404 with the site's own page.)* The upload below and its CI variables
are therefore retired for edge-rule-era sites.

**Fallback, and the only mechanism in the router era:**
`bunnycdn_errors/404.html` at the storage zone root. A `404.html` shipped in a
router-era build deployed and was reachable at `/404.html`, but nothing routed
to it.

Uploading it (needs the **storage zone password**, a second credential):

```bash
PW=$(MSYS_NO_PATHCONV=1 bunny api GET /storagezone/<id> --output json | jq -r .Password)
curl -X PUT -H "AccessKey: $PW" -H "Content-Type: text/html" \
  --data-binary @out/404.html \
  "https://storage.bunnycdn.com/<zone-name>/bunnycdn_errors/404.html"
MSYS_NO_PATHCONV=1 bunny api POST /pullzone/<pull-zone-id>/purgeCache --body '{}' < /dev/null
```

*Verified:* serves at any depth, returns status 404, and **survives deploys**
(it sits outside `deploys/<id>/`). `404.png` works the same way for images.

> [!WARNING]
> **Keep the fallback page self-contained — inline the CSS.** A generator-built
> 404 references fingerprinted assets (`/_next/static/…`, `/_astro/app.<hash>.css`)
> which resolve against whatever deploy is *live*, not the one the page came
> from. A later build changing the hash, or `prune` removing an old deploy,
> leaves the error page unstyled.

## Access logs — what the privacy policy may claim

A pull zone logs every request, and a privacy policy has to describe that
honestly. The facts, so nobody copies a retention period from a sibling site
(every site we checked said "14 Tagen" until 2026-11-06, and none of them was
right):

- **Retention: 3 days.** Bunny keeps searchable CDN logs for 3 days and then
  deletes them. Longer retention exists only if *Permanent Log Storage*
  (archive to a storage zone, `LoggingSaveToStorage`) or log forwarding
  (`LogForwardingEnabled`) is switched on. Both are off on a site
  `sites create` makes. *(Bunny docs, CDN logging, read 2026-11-06.)*
- **IP addresses are anonymized by default, but on read.** `sites create`
  leaves `EnableLogging: true`, `LoggingIPAnonymizationEnabled: true` and
  `LogAnonymizationType: 0`, which means "remove last octet": IPv4 becomes a
  /24 and IPv6 a /64. `1` is "drop all" (`0.0.0.0` / `::`). The docs say the
  anonymization "applies on read at the API boundary", so the operator only
  ever sees shortened addresses. They do not say whether Bunny stores the full
  address for those 3 days, so a policy should claim "shown to us only
  shortened", not "stored only shortened". Full addresses need a signed DPA
  plus anonymization switched off. *(Settings verified on
  a production site, 2026-11-06.)*
- **Fields logged:** timestamp, remote IP and country, user agent, referrer,
  URL and host, status code, bytes sent, cache status, edge location, and on
  the v2 API also ASN and a JA4 TLS fingerprint.

Check the settings per pull zone before writing the policy; a hand change in
the dashboard overrides all of the above:

```bash
MSYS_NO_PATHCONV=1 bunny api GET /pullzone/<id> --output json \
  | jq '{EnableLogging, LoggingIPAnonymizationEnabled, LogAnonymizationType,
         LoggingSaveToStorage, LogForwardingEnabled}'
```

## Generator values

| | Output directory | Hashed assets | 404 source |
| --- | --- | --- | --- |
| Next.js (`output: "export"`) | `out/` | `_next/static/` | `app/not-found.tsx` or `pages/404.tsx` |
| Astro | `dist/` | `_astro/` | `src/pages/404.astro` |
| None (hand-written HTML/CSS/JS) | `dist/`, assembled by a copy script | None — cache-busting by `?v=` query strings, if at all | A hand-written root `404.html` |

**A site with no generator still needs a build step.** Its repo root is
usually not its deploy root: briefs, brand PDFs, recording scripts and source
media sit beside `index.html`, and `bunny sites deploy .` would publish all of
them. Have a small script copy an explicit list of files and directories into
`dist/`, and fail if `index.html` or `404.html` is missing. It needs no
Node, so the build job can run on Alpine; only the deploy job needs glibc.
*(A hand-written static site, 2026-11-06.)*

A hand-written `404.html` must use **root-absolute** paths (`/styles.css`,
`/assets/…`), because Bunny serves it for a missing URL at any depth, where a
relative `styles.css` resolves to `/missing/dir/styles.css`. A generator
handles that itself. Extra pages go in as directory indexes
(`impressum/index.html`, linked as `/impressum/`), the form whose mapping is
verified.

`bunny sites ci init --framework` also recognizes vite, react-router,
sveltekit, vitepress, docusaurus, eleventy, jekyll, hugo, static.

## `bunny.jsonc`

Commit it so CI and local runs agree, and so `bunny sites deploy` needs no
arguments:

```jsonc
{
  "sites": {
    "name": "my-site",
    "dir": "./out",           // Astro: ./dist
    "build": "npm run build"
  }
}
```

## Credentials

| Credential | Used for | Where it lives |
| --- | --- | --- |
| Scoped API key (`bnyscpd_…`) | CI deploys, one key per repository | `BUNNYNET_API_KEY`: a masked CI variable (GitLab) or an Actions secret (GitHub) |
| Account API key | Provisioning, domains and key management, by a person | The developer's own `~/.config/bunnynet.json`, never CI |
| Edge Script deploy key | Publishing one Edge Script from CI | Actions secret, see *Standalone Edge Scripts* |
| Storage zone password | Direct file access; the CLI reads it through the API by itself | Nowhere, normally |

**`bunny login` does not mint a separate device token — it stores the account's
own API key** at `profiles.default.api_key` in `~/.config/bunnynet.json`
(72 chars). *Verified 2026-09-01:* the value there is byte-identical to the
single key returned by `bunny api GET /apikey`, which carries role `User`. It has
full access to the account, billing and DNS included, and never expires.

> [!WARNING]
> **Do not copy the account API key into CI.** Every pipeline would then share one
> credential with every developer: a leak from one marketing site reaches the whole
> account, and regenerating the key logs out every developer and breaks every
> pipeline at once. A project still wired that way should move to a scoped key;
> `bunny-deployment`, Phase 4, has the steps.

### Scoped API keys

Available since 2026-12-03. A scoped key goes in the same `AccessKey` header and is
limited to chosen permissions, resources, IP addresses and an expiry date. *(Bunny
docs, API spec and CLI source at v0.25.0, read 2026-12-23. Deploys with a scoped key
verified on one site, 2026-12-28, CLI 0.25.1 from GitHub Actions.)*

**What `bunny sites deploy` needs:** `StorageZone.Update` on the site's storage zone
and `PullZone.Update` on its pull zone, nothing else. The deploy reads and updates the
storage zone (404 settings), reads the pull zone, writes its edge rules and purges it.
`Update` also covers the read and purge calls. Files go to the storage host with the
zone password, which the CLI takes from the storage zone's API record. *(Verified
2026-12-28: a key with these two permissions, each limited to the site's own zone,
uploaded 90 files, published and set the 404 page, with `--site <storage-zone-id>`. So
such a key can obtain the zone password.)*

> [!IMPORTANT]
> **With a key limited to selected zones, pass `--site` the storage zone ID, not the
> site name.** The CLI resolves a name by *listing* storage zones, and listing works
> only for a key that covers all resources of the product. A numeric ID is fetched
> directly. Both IDs are in the output of `bunny sites create` and
> `bunny sites list --output json` (`storageZoneId`, `pullZoneId`).

- **Keys cannot be edited.** To change one, create a new key and delete the old one.
  The dashboard's **Clone** copies permissions and resources under a new name and
  expiry. The key itself is shown once.
- **Every key should expire, so every deploy key will one day stop a pipeline.** The
  dashboard offers 30 days, 90 days, 1 year or a custom date; the API creates a key that
  never expires when `Expiry` is left out. Bunny e-mails before and at expiry, so
  check that the account's mailbox is read.
- **A dashboard preset covers all resources** until each product is switched to
  **Selected**. There is one for deploying a static site from CI. **Selected with an
  empty list also means all resources** in the dashboard.
- **Creating a resource needs the whole product** (`*`), so `sites create` stays with
  the account key.
- **Leave Allowed IPs empty for hosted CI runners**, whose addresses change. Use it for
  a self-hosted runner with a fixed address.
- **Errors:** `401` means the key is unknown, expired or deleted, or the endpoint takes
  no scoped keys at all. `403` with `scopedApiKey.forbidden` means a missing
  permission, resource or IP address. An endpoint that accepts scoped keys lists the
  permission in its API reference page.
- **Pass the key as `BUNNYNET_API_KEY`, not through `bunny login --api-key`.** The login
  checks the key against `/user`, which is not documented as accepting scoped keys, and
  rejects the key on a `401`. `bunny whoami` may fail for the same reason, which says
  nothing about whether the key can deploy.
- **A read-only key for an agent is not harmless with `StorageZone.Read`:** the storage
  zone record has a field for the zone's read-write password, and a key with
  `StorageZone.Update` does get it. Until someone has checked that a key with only
  `Read` gets it blank, give an agent `PullZone.Read` and
  `DnsZone.Read` only.
- **Managing scoped keys takes the account key** (`/apikey/scoped`). Team members can
  create keys for the products their own team permissions cover, so a colleague needs
  no access to the account key.

Never hand the key to a third-party MCP server or paste it into a transcript.
There is no official Bunny MCP server; community ones exist and want this key.

## Standalone Edge Scripts

Router-era sites ran on an Edge Script. Edge-rule-era sites run none. A
**standalone** Edge Script is a separate product: a Deno-based handler (`BunnySDK.net.http.serve`) on its own pull zone and
hostname, billed per request and CPU time, with env vars and secrets read via
`process.env`. It is how a static site gets a server-side endpoint without a
server — a contact-form relay is the typical case. `bunny-edge-script-deployment` creates
and deploys one, and holds the facts and their sources; they are not repeated here.

One credential fact belongs here: an Edge Script has a **deploy key** scoped to that one
script (dashboard → script → Deployments → Settings), which
`BunnyWay/actions/deploy-script` sends as a `DeploymentKey` header. It can
publish that script and nothing else. A scoped API key with `EdgeScript.Update` also
reaches the script's secrets and variables. It never expires,
unlike a scoped API key. *(Exercised from GitHub Actions with `deploy-script_0.5.1`,
2026-12-28.)* `bunny scripts show` prints this key, so filter its output.

> [!WARNING]
> **`BunnyWay/actions/deploy-site` defaults to CLI `0.19`.** The default is the
> action's `cli_version` input, checked at `deploy-site_0.1.2` on 2026-10-23.
> That is fine for a site created or migrated in the edge-rule era. A
> router-era site fails with `No site found` until it is migrated. Pass an
> exact `cli_version` anyway, for the same reason the GitLab template pins one.

## Known gotchas

| Symptom | Cause | Fix |
| --- | --- | --- |
| `bunny api` returns 500 on `/pullzone/<id>` while `/pullzone?…` works | Git Bash path conversion | Prefix the one command: `MSYS_NO_PATHCONV=1 bunny api …` |
| `jq`/`cat` suddenly cannot open a file under `$HOME` that plainly exists | `MSYS_NO_PATHCONV=1` was `export`ed, so MSYS paths reach native tools untranslated | Scope it per invocation instead of exporting it |
| `bunny sites` "does not exist" | It is hidden from `--help`, not absent | Use it anyway; read the agent skill |
| New deploy not visible to a returning visitor | Router-era site: 30-day default browser cache on HTML | Migrate it (`sites migrate` sets `CacheControlPublicMaxAgeOverride: 0`) |
| Custom 404 saved in the dashboard but generic page still served | That setting is for 502/504 | Ship a root `404.html` in the build (CLI ≥ 0.17), or upload `bunnycdn_errors/404.html` |
| Fallback error page renders unstyled after a later deploy | It references fingerprinted assets | Inline its CSS — or let CLI ≥ 0.17 serve the per-deploy page |
| A cache edge rule you added has no effect | A CLI-managed `browser-cache static assets` rule (type 16) matches the same file and wins | Don't compete with CLI rules; delete the custom rule |
| `/path` no longer redirects to `/path/` | Edge-rule era serves both forms directly; only the router redirected | Expected. Keep internal links consistent and rely on the canonical tag |
| Deploy is a no-op unexpectedly | Identical content hash | `--force` |
| CI prompt hangs | Interactive picker without a TTY | Pass `--site` and `--force` / `--output json` |
| `bunny api POST` never returns — no output, no error, no exit | With no `--body` it reads the request body from **stdin** and blocks forever | `--body '{}' < /dev/null` on every bodyless POST |
| `✖ Invalid JSON body.` for a `--body` that is valid JSON | On Windows, `npx` (a `.cmd` shim) mangles a **multi-line** argument; the global `bunny` binary does not | Build the body on one line, e.g. `BODY=$(jq -cn '…')`, then `--body "$BODY"` |
| `sites list` returns `[]` / `No site found` although sites exist | Router-era sites (state v1) are invisible to CLI ≥ 0.16 ([#275](https://github.com/BunnyWay/cli/issues/275)) | Confirm with `npx --silent -y @bunny.net/cli@0.15.1 sites list`, then `bunny sites migrate <storage-zone-id>` and raise the CI pin |
| `sites deploy` dies with `panic(main thread): Floating point error`, then "illegal instruction; this CPU is not supported" | The blob upload path (cli#270) crashes the Bun 1.3.11 embedded in 0.20.3 and 0.21.0 — not the CPU ([cli#276](https://github.com/BunnyWay/cli/issues/276)) | Pin `0.21.1` or later. Nothing was published; re-run |
| `sites migrate <name>` → `No storage zone found` | It resolves only storage zone names and IDs, despite its help text | Pass the storage zone ID (`storageZoneId` from the 0.15.1 listing) |
| `npm install -g @bunny.net/cli` succeeds, then `bunny` dies with `spawnSync …/bunny ENOENT` | Alpine/musl with a CLI older than 0.25.0, which ships **glibc** binaries only | Run it on a glibc image (`node:22`, not `node:22-alpine`) |

## Measured in CI (one project)

Measured on one Astro site (30 files, 11.3 MB). One project — observed, not
proven general. All of it ran on
**CLI 0.15.1 against router-era sites**, except the last bullet.

- **A GitLab job can drive `bunny sites deploy` end to end.** *(Verified.)* It
  needed three fixes first, none of which a local run can surface: a glibc
  image, a pinned CLI, and `--body '{}' < /dev/null` on the purge.
- **Deploy duration: ~9.4 s** for 30 files / 11.3 MB, wall-clock inside the job
  (`bunny sites deploy` invocation to JSON result). Job total 52 s, of which
  ~2.8 s apt, ~5.0 s `npm install -g` the CLI. **No timeout risk at this size**;
  scaling to large sites is still unmeasured. *(Verified.)*
- **Second project, first run green** *(2026-10-20, Astro, 85 files /
  38.7 MB)*: the template with all three fixes deployed on the first merge, deploy
  job 54 s total. With `deploy.json` git-ignored from the start, the very first
  CI deploy got a git-sha ID (`source: "git"`), and a retried job reported
  `unchanged: true`.
- **GitLab CI reaches both `api.bunny.net` and
  `storage.bunnycdn.com`** with no egress configuration — deploy, the storage
  PUT (`{"HttpCode":201,"Message":"File uploaded."}`) and the purge all
  succeeded. *(Verified.)*
- **Apex domains work, and Bunny has no apex mechanism of its own.**
  `domains add` returns a CNAME target for *any* hostname, apex included, so the
  apex is solved at the DNS provider — Cloudflare's automatic CNAME flattening
  in the exercised case. Certificates issued for apex and `www`, Force-HTTPS on
  both. See `bunny-custom-domain`. *(Verified 2026-09-02.)*
- **The account API key can read a storage zone password.**
  `bunny api GET /storagezone/<id> --output json | jq -r .Password` returned a
  41-character password, and a PUT authenticated with it returned 201. So the
  CI variable can be populated from the API key; no dashboard step is needed.
  *(Verified by hand 2026-09-01. In CI the password came from the pre-set
  variable, so the CI path did not re-exercise this.)*

- **First CI deploy in the edge-rule era** *(2026-10-24, a migrated site, CLI 0.20.2)*:
  pipeline `2984250907` green; deploy `56b6df73` with `source: "git"`,
  `gitSha` = the merge commit, `current` moved from `c82212de`; per-deploy
  404 in force (`notFound: "404"`, `Custom404FilePath` set). The preceding
  attempt on 0.20.3 crashed in the upload — see *The CLI*.
- **Site created on 0.20.2, then deployed from CI** (a hand-written site,
  2026-11-06). `sites create` gave `CacheControlPublicMaxAgeOverride: 0`, the
  six `bunny sites:` rules and a 401 origin before any deploy. The build was hand-written files with no generator, 132 files at 60 MB.
  Pipeline `3037093532` was green. Deploy `8e4677e2` had `source: "git"` and
  went live, and `Custom404FilePath` was `/deploys/8e4677e2/404.html`. HTML had
  `max-age=0` and assets `max-age=86400`.
- **First deploy on CLI 0.21.1** (the same site, 2026-11-07).
  Pipeline `3039263594` was green. Deploy `f6062093` had
  `source: "git"`, `unchanged: false`, 89 files and went live. The commit
  also removed files from the build, because a pin-only commit would have
  no-oped.
- **First deploy from GitHub Actions, first with a scoped key** (an Astro site,
  2026-12-28, created and deployed with CLI 0.25.1). Green on the first attempt: 90
  files at 3.8 MB, `unchanged: false`, `source: "git"`, about 35 s in the deploy step
  and 57 s for the job. `Custom404FilePath` was `/deploys/<id>/404.html`, HTML had
  `max-age=0` and assets `max-age=86400`. A re-run reported `unchanged: true`.

## Unverified — resolve while exercising

- Whether a scoped key with only `StorageZone.Read` gets the zone password.
- Whether a second site is a workable preview substitute in practice. The
  `deploy:preview` job has **never run**; the one exercised project chose no
  preview site.
- Deploy duration at a size where the job timeout is plausibly in play.
- Any generator other than Astro or none (hand-written files).
