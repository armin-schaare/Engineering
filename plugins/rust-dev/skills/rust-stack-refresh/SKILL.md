---
name: "rust-stack-refresh"
description: >-
  Cascading maintenance sweep for a Rust ecosystem: move the shared CI Docker image to
  the latest base OS and Rust stable/nightly, propagate the toolchain through the
  reusable library crates, clear security advisories on the way (dependency bumps where
  fixable, re-armed ignore filters where not), move dependencies to their current
  releases (filing issues where that means real migration work), then roll the same into
  the consuming application — promoting the projects its release triggers, such as
  generated client SDKs, before releasing the app itself. Ecosystem specifics live in
  the user's ecosystem files (rust-ecosystems/{name}.md in the user-data directory); invoke
  with an ecosystem name, optional when only one is defined. Use
  when asked to bump the Rust CI image, move the crates to the latest Rust, roll out a
  new Rust version across the libraries, update the Rust toolchain everywhere, or run
  the Rust stack refresh.
metadata:
  requires: >-
    dev-essentials:renovate-knowledge
  suggests: >-
    dev-essentials:renovate-onboarding
---

# Rust Ecosystem Maintenance

Rolls a new Rust toolchain (and the OS base image it ships on) through a whole
ecosystem, top to bottom, fixing security debt as it goes:

```text
CI Docker image  ──►  library crates  ──►  ultimate application/service
(base OS + Rust)      (the reusable family)   (what it's all for)
```

Each stage unblocks the next: the image publishes the toolchain, the libraries
pick it up and publish new releases on it, and the application consumes those
releases. Run the stages in order — a downstream stage that goes red is usually
waiting on an upstream one (see **Unwind from the toolchain end**).

This skill is the **general procedure**. Everything ecosystem-specific — project
paths, the image repository, the private registry, the crate list, the runner
tags — lives in a per-ecosystem reference file, so new ecosystems are added by
dropping in another file, not by editing this one.

---

## Step 0 — Resolve the ecosystem

The invocation may name an ecosystem (`/rust-stack-refresh <name>`). Without a name, use
the only file in `<user-data>/rust-ecosystems/`, and ask which one when there
are several. Resolve `<user-data>` first, as
`references/ecosystem-file.md` says.

Read the matching ecosystem file **before doing anything else**:

```text
read: <user-data>/rust-ecosystems/<ecosystem>.md
```

That file defines every `{{FIELD}}` referenced below (image repo, template
project, library group, private registry, the application project, runner tags,
version knobs, and any ecosystem-specific quirks). If the file doesn't exist,
stop and tell the user which ecosystems *are* defined (list
`<user-data>/rust-ecosystems/`) and offer to scaffold a new one from
`templates/ecosystem.md` (*Adding a new ecosystem*).

Confirm the scope with the user before mutating anything outward-facing: which
stages to run (image / libraries / application / all). Every change goes through
one MR per repository (see Operational practices).

**Read the dependency bot's state first** when the ecosystem runs one
(`{{DEPENDENCY_BOT}}`): its open MRs and dashboards are a free survey of the drift, and its
holds name the issues that explain them. When the bot tracks `{{RUST_VERSION_VAR}}`, Stage 1's
publish is what opens the Stage 2 MRs. A bot typically moves only the default branch, so it
does nothing for the release branches Stage 5 is about. For Renovate — the toolchain manager,
the baseline policy, a repo's prerequisites, and how to verify a config — read
[`references/renovate.md`](references/renovate.md).

---

## Stage 1 — Refresh the CI toolchain image

The image lives in `{{TEMPLATE_PROJECT}}` under `{{IMAGE_BUILD_DIR}}` and is
published as `{{IMAGE_REPO}}`. Consumers select it by tag via the base CI
template (`{{BASE_TEMPLATE_FILE}}`), which resolves `{{IMAGE_REPO}}:$RUST_VERSION`.

### 1a. Detect the target versions — never assume

Detection is the part that quietly goes wrong; verify each value against the
authoritative source rather than guessing or using "today".

- **Base OS (e.g. Fedora):** resolve the registry's `latest` tag to its digest,
  then find the **numeric tag that shares that digest**. That is the current
  *stable* release. Do **not** take the max numeric tag — a branched pre-release
  carries a numeric tag but is not aliased by `latest`, so max-numeric picks the
  unreleased one. (quay.io example: `latest` → digest → the matching `44`, not `45`.)
- **Rust stable:** parse `https://static.rust-lang.org/dist/channel-rust-stable.toml`,
  section `[pkg.rust]`, take `version` as `major.minor`.
- **Rust nightly — walk back until *complete*:** the newest nightly may be missing
  a component. Start from the top-level `channel-rust-nightly.toml` `date`, then
  walk backwards day by day (dated manifests at `.../dist/YYYY-MM-DD/channel-rust-nightly.toml`)
  until you find a build where **every** required piece is `available = true`:
  `clippy` + `rustfmt` for the host target, and `rust-std` for **every** target the
  Dockerfile installs (parse `RUST_TARGETS` from the Dockerfile so the check can't
  drift). Skip dates with no manifest. Cap the look-back (e.g. 14 days).

Write the results into the image's version file (`{{IMAGE_ENV_FILE}}`) and the
Dockerfile `ARG` fallbacks.

### 1b. Build and publish

Use the ecosystem's build/publish scripts. On this Windows/WSL2 setup the scripts
are PowerShell and must survive the tcp-daemon's per-command `[DEPRECATION NOTICE]`
on stderr: set `$ErrorActionPreference = 'Continue'` and check `$LASTEXITCODE`
explicitly after each `docker` call (a `throw` still terminates). See the
`docker-wsl2-setup` and `docker-compose-powershell-launcher` skills
(`dev-machine-gears` plugin, when installed) for the underlying Docker-on-WSL2
model.

A detection script invoked in-process (`& update-versions.ps1`) must end with an
explicit **`exit 0`** — it runs only cmdlets, so without it `$LASTEXITCODE` keeps
the caller's stale value and the wrapper aborts on a *successful* run.

Publish the conventional tag set: pinned `X.Y-YYYY-MM-DD`, rolling `X.Y`, and
`latest`. Then **verify the tags actually landed** (`docker buildx imagetools
inspect {{IMAGE_REPO}}:<tag>`) — pushes can report a transient registry `502` and
silently retry, so confirm rather than trust the log's final line.

**Then verify what is *inside* the image**, not just that the tags exist: run
`rustc +stable --version` and `rustc +nightly --version` in the published image and
compare them with the versions you pinned. The build log is no proof — it shows the
*requested* nightly being installed. A build that renames a dated toolchain to an
undated one (`nightly-<date>-<host>` → `nightly-<host>`) inside a persistent
`--mount=type=cache` keeps the *previous* build's directory, and a plain `mv` then
nests the new toolchain inside the old one instead of replacing it: `+nightly`
silently stays on whatever an earlier build cached. That shipped in one ecosystem's 1.97
image (nightly 2026-07-23 instead of the pinned 07-27) and 1.99 image (2025-12-19
instead of 2026-10-12) before it was caught by a crate whose nightly jobs failed an
MSRV check (`rustc 1.94.0-nightly is not supported … requires rustc 1.94.1`). Removing
the destination before the `mv` is not enough — the same cache later went inconsistent
and failed `rustup toolchain install stable` with component conflicts. Install the
toolchains straight into the image layer, with **no cache mount on `RUSTUP_HOME`**:
Docker's layer cache already skips the step when the pinned versions are unchanged,
which is the only case where a cache helped. An MSRV error on a *nightly* job right after a
toolchain bump is the tell — the stable jobs pass, and nightly should be newer still.

### 1c. Bring the local toolchain to the image's versions

The refresh is not done for the developer until the machine it runs on matches the image.
Do this right after the publish, before Stage 2, for two reasons:

- **Stage 3's local verification must run on the stable the image ships.** A local toolchain
  one release behind does not show the new clippy lints, so "clippy passes locally" proves
  nothing about the pipeline (the reverse of the MSRV trap in 3c).
- **Tools installed through cargo start requiring the new stable**, and a package manager
  that updates them (UniGetUI, `cargo install-update`) then fails on a machine that was left
  behind:

  ```text
  error: cannot install package `cargo-binstall 1.28.0`, it requires rustc 1.100.0 or newer,
  while the currently active rustc version is 1.99.1
  ```

  The remedy for that error is the toolchain update, not pinning the tool to an old version.

Check first (`rustup show`, `cargo install --list`), then update. Updating **stable** is part
of the procedure — run it, and say in the report that the machine's toolchain moved:

```powershell
rustup update stable
rustc --version          # must print the image's stable X.Y
```

The rest is the developer's machine state, so report what is behind and offer the commands
instead of running them unasked:

```powershell
rustup update nightly                      # or: rustup toolchain install nightly-<pinned date>
cargo install-update -a                    # needs cargo-update; else retry in the package manager
rustup toolchain list                      # dated nightlies nothing pins can be uninstalled
```

- **Look at the local nightly even when nobody asked.** It is updated far less often than
  stable and can end up *older* than the new stable (seen: stable 1.100 next to a nightly that
  still said 1.99), which fails every `+nightly` command on a dependency whose MSRV is the new
  stable.
- **Dated nightlies accumulate** (`nightly-2025-10-28-…`). One is still needed only while a
  `rust-toolchain.toml` or a script names it; list them and let the developer decide.
- **A cargo tool that failed to update before the toolchain moved stays failed** in the
  package manager's view until it is retried — say so, because the old error message is still
  on screen.
- The commands above are for the developer's own shell: write them for that shell (PowerShell
  on Windows), not for the shell the agent happens to run in.

Other developers of the ecosystem need the same update. The image MR's description is where
they learn that the toolchain moved, so name the new stable there.

---

## Stage 2 — Propagate to the library crates

The reusable family lives in `{{LIBRARY_GROUP}}`. Enumerate its projects (don't
hard-code the list — read it from the group so the skill stays current).

For each crate, in its own branch + MR (see **Operational practices**):

1. **Bump the toolchain.** In `.gitlab-ci.yml`, set the CI variable that selects
   the image (`{{RUST_VERSION_VAR}}`, default `RUST_VERSION`) to the new stable
   `X.Y`. That alone moves the crate onto the freshly-published image.
2. **Leave the template ref alone unless a newer tag exists.** The `include: … ref:`
   pin should point at the latest **release tag** of `{{TEMPLATE_PROJECT}}`. If the
   crate is already on the latest tag, there is nothing to do — do **not** cut a new
   template release just to re-reference an unchanged template file.
3. **Bump the crate version to last-published + 1 (patch), unless already ahead.**
   Determine the last *published* version from the registry index **and** the git
   tags (cross-check them — they should agree). If `Cargo.toml` already sits one
   patch above the last published version, a previous cycle already bumped it;
   leave it. Keep workspace member versions in lock-step, and update `Cargo.lock`.

**Know the publish model before promising anything.** In these templates
publishing is **tag-triggered, not merge-triggered**: `publish`/`check:version`
run only on a pipeline for a tag matching `vX.Y.Z`, and the tag must equal the
`Cargo.toml` version. So **merging an MR prepares a release; creating the tag
publishes it.** Never write "merging publishes …" in an MR/commit — state that a
`vX.Y.Z` tag on `main` triggers the publish. Do not create tags unless explicitly
asked.

---

## Stage 3 — Eliminate vulnerabilities and dependency drift

Interleave this with Stage 2 (the same MRs carry the fixes). The new compiler and
a refreshed lockfile both surface work.

Two distinct jobs live here, and skipping the second is the common failure: 3a–3c
clear what an advisory *forces* you to fix, while **3d** moves dependencies forward
because they have drifted, with no advisory involved. A tree can be free of
findings and still be years behind.

### 3a. Advisories

Run `cargo audit` per crate (it reads `Cargo.lock` only — no build, no private
registry — but the local `cargo-audit` must be new enough for the current
advisory DB; update the local stable toolchain first if `cargo install cargo-audit`
complains about an **MSRV** — the Minimum Supported Rust Version a crate declares as
`rust-version` in its manifest, exposed as `rust_version` in the sparse index).

**A workspace crate with a codegen/helper sub-crate keeps a *separate*
`Cargo.lock`.** Audit *every* lockfile (one per `RUST_CWD`), not just the root —
a sub-crate's lock lags on advisories independently and its findings are easy to
miss. **Don't trust a green pipeline** to mean the scan is clean: the CI security
gate is commonly `allow_failure` (fails on High/Critical counts but does not block
the MR), so read the report job itself. And beware a matrix `cargo audit` that
writes **one report *filename* per leg** — the aggregation job downloads them into
a single workspace, so identical names overwrite and all-but-one crate's findings
vanish *non-deterministically* (by download order). The CI template must give each
leg a `RUST_CWD`-unique report name; see the ecosystem file for the required
version.

- **Fixable** (a patched version exists within semver): `cargo update` — often a
  plain full update clears most of them and refreshes other deps at once. Re-run
  `cargo audit` to confirm 0/0.
- **Unfixable** (no patched release) or **genuinely not separable**: add/keep an
  entry in the ecosystem's ignore file (`{{IGNORE_FILE}}`) — a jq predicate per
  advisory (matched against the report's `.name`, i.e. the RUSTSEC id) with a
  `# expires: YYYY-MM-DD` and an **accurate** comment (real source path via
  `cargo tree -i`, real risk, status). Re-arm expired entries. For anything
  deferred to an upstream upgrade, **file an issue** and reference it from the
  filter's rationale.
  - **First rule out feature-separability — "a pinned upstream forces it" is
    often false.** A cloud SDK's legacy TLS stack is the canonical trap: the AWS
    SDK builds a modern `rustls 0.23` client *and*, in parallel, a legacy
    `hyper 0.14` / `rustls 0.21` stack (→ `rustls-webpki 0.101.7` advisories) —
    the latter only because each `aws-sdk-*` crate's **default** features enable it.
    `default-features = false` + a curated modern set (`default-https-client`,
    `rt-tokio`, …) drops the legacy path so the advisory *leaves the tree* instead
    of being ignored. Confirm with `cargo tree -f "{p} {f}"` — **not**
    `cargo tree -i -e features`, which mis-attributes with two hyper-rustls versions.
    A **crypto backend** is the other common separable enabler: a JWT/crypto library
    that offers e.g. `rust_crypto` vs `aws_lc_rs`/`ring` backends pulls the vulnerable
    pure-Rust crate only under one of them, so switching backend can drop the advisory
    entirely — often for free when the other backend's native lib is already in the
    tree (e.g. AWS-LC via a cloud SDK's `default-https-client`).

**An inherited entry's stated cause is a hypothesis, not a fact** — re-derive it before trusting
it, and correct what you find. Filters go stale in three distinct ways, and they fail differently
enough that you have to check for all three rather than only the one that last bit you:

1. **The named cause is incomplete.** The entry blames one dependency while several independent
   routes reach the crate. "Remove once `<upstream>` is updated" then reads as a green light the
   moment that upstream ships — and acting on it changes nothing, because the consumer declares
   the same offending dependency in its **own** manifest. `cargo tree -i <crate>@<version>` is
   the arbiter; the note is not.
2. **The cause has evaporated.** Upstream flips the dependency to **optional**, or drops it, and
   the crate leaves the lockfile entirely — leaving a filter that now suppresses nothing. Cheap
   to detect and easy to miss, because nothing fails.
3. **A patch shipped.** The hardest of the three to notice, because the entry is *still correct*:
   a filter reasoned as "we are not affected — we build the other backend" stays true forever and
   therefore reads as settled, so nobody re-opens it once a fixed release appears. `cargo audit`
   answers this for free, and it answers it for **filtered** advisories too — the ignore file
   hides a finding from the CI gate, not from a local audit run:

   ```text
   Crate:     lettre
   Version:   0.11.21
   Solution:  Upgrade to >=0.11.22
   ```

   So read the `Solution:` line of every advisory the ignore file suppresses, on every survey. An
   advisory filed with `patched = []` can acquire a patched range later, and when the fix is
   already inside the declared semver requirement, clearing it is a lockfile refresh rather than
   a version bump.

Re-check all three on every survey, not only when one fails — and prefer removing the vulnerable
crate over re-scoping the suppression, so the ignore file shrinks instead of accumulating better
prose.

**`cargo audit` and `cargo tree` answer different questions, and neither is a superset.**
`cargo audit` reads `Cargo.lock`; `cargo tree -i <crate> --all-features --target all` reads
the build graph. So an advisory can be reported against a crate that is compiled into **no
artifact at all**, test binaries included — the resolver pinned it because some dependency
declares it non-optionally, not because anything builds it. Before concluding an advisory is
unfixable, check whether the offending crate is even built; if it is not, the honest entry
says so rather than inventing a risk argument. The converse is the dangerous direction: a
`cargo tree` hit the audit misses, since `--target all` covers platforms the lockfile scan
may score differently. Run both.

**Do not overgeneralize from that into "the lockfile pins every optional dependency anyway."**
It does not, and the distinction decides whether an upgrade clears a filter. An optional
dependency can sit in the lockfile while *its own* optional dependency does not — a backend
crate remains locked, yet the vulnerable crate behind that backend's opt-in feature is gone.
So check whether the offending **edge** is declared optional, not merely whether some crate
along the path is, and re-check after each upgrade: upstream flipping an edge to optional is
exactly what turns an "unfixable" advisory into a deletable filter.

### 3b. New-toolchain clippy fallout

A stable bump adds lints that fail `-Dwarnings -Dclippy::all`. Ones seen in
practice and their idiomatic fixes:

- `clippy::cloned_ref_to_slice_refs` — `&[x.to_owned()]` → `std::slice::from_ref(&x)`.
- `clippy::result_large_err` on a cloud SDK's large `Error`/`SdkError` — don't box
  hundreds of call sites; scope `#[allow(clippy::result_large_err)]` to the wrapper
  **module** (`#![allow(...)]` in its `mod.rs` propagates to submodules).
- A macro-generated **"unused variable"** on a struct field that is plainly *used*
  (e.g. a builder derive) — it's the *generated* code tripping a stricter lint, not
  dead code. **Bump the macro crate** (a patch release usually fixes generated-code
  lint compatibility); don't rename the field.
- `clippy::redundant_field_names` on a **derive's generated** initializer — seen on Rust
  1.99 with darling's `FromDeriveInput`/`FromVariant` for `#[darling(multiple)]` fields,
  unfixed in darling 0.24.1 (`thiserror` 2.0.21 already emits its own `#[allow]` for
  `#[from]`). When no macro release fixes it, allow it **module-wide** with
  `#![allow(clippy::redundant_field_names)]`: the lint is emitted on the generated
  impl, not the struct, so an `#[allow]` on the struct does nothing.

### 3c. Verify where you can, let CI verify the rest

- Crates whose deps are **all from crates.io** can be fully verified locally: run
  `cargo +stable clippy --all-targets -- -Dwarnings` and `cargo audit` before pushing.
- Crates with **private-registry deps or C-built deps** (e.g. a cloud SDK's native
  crypto) may not build locally; verify `cargo audit` locally (lockfile-only) and
  rely on the **MR pipeline** for build/clippy/test. Say so plainly in your report —
  don't claim a local build you didn't run. Nothing is published without a tag, so
  the pipeline is a safe verifier.
- **Your local toolchain is probably newer than CI's, which makes a raised MSRV invisible
  until the pipeline.** Cargo's resolver is MSRV-aware against *the toolchain you are
  running*, so a dependency that raised its `rust-version` resolves and compiles cleanly
  for you while CI — pinned to an older image — cannot build it at all:

  ```text
  error: rustc 1.92.0 is not supported by the following packages:
    sqlx@0.9.0 requires rustc 1.94.0
  ```

  The tell is printed and easy to read past: `cargo update` names the toolchain it solved
  against — `Locking 1 package to latest Rust 1.97.1 compatible version`. That is *your*
  version, not CI's.

  So before concluding a bump is in range, compare `rustc --version` against the version
  CI pins (`{{RUST_VERSION_VAR}}`, which also selects the job image) and check the
  candidate's `rust_version` in the sparse index. When they disagree the dependency bump
  has silently acquired a **toolchain bump as a prerequisite** — sequence that first and
  on its own, or the dependency work inherits its clippy fallout and cannot be judged
  separately.

  Expect the failure to look worse than it is. The MSRV error hits the earliest
  stable-toolchain job — typically the lockfile/prepare step — which skips everything
  behind it, while jobs running on the nightly channel satisfy the MSRV and pass. One
  root cause therefore presents as a mostly-red pipeline with an oddly green test job.

- **`aws-lc-sys` on Windows: use the prebuilt assembly, never install NASM.** This is
  the usual reason a crate "can't build locally" on Windows — and it typically shows
  up on a routine version bump rather than on a crypto-related change, because newer
  `aws-lc-sys` releases need an assembler where the pinned one didn't:

  ```text
  NASM command not found! Build cannot continue.
  ```

  The crate ships prebuilt `.obj` files for this, selected by
  `AWS_LC_SYS_PREBUILT_NASM=1`. Codify it per repo in `.cargo/config.toml` so a
  clean clone just works, rather than as machine state someone has to reproduce:

  ```toml
  [env]
  AWS_LC_SYS_PREBUILT_NASM = "1"
  ```

  Two traps: the flag takes effect **only when NASM is absent** (the builder's
  `use_prebuilt_nasm()` requires `!test_nasm_command()`, so an installed NASM
  silently wins over the prebuilt objects), and it is **Windows x86_64 only** —
  inert on Linux/macOS, so the entry is safe to commit and does not affect CI.
  Cargo's `[env]` also won't override a value already exported in the environment
  unless you add `force = true`.

  Prefer this over installing an assembler even when only one developer is blocked:
  the config travels with the repo, whereas a local install is invisible to everyone
  else and to the next machine.

### 3d. Modernize beyond the advisories

A clean `cargo audit` is not a current dependency tree. Do this pass in **every**
refresh, not only when something is flagged.

**First, run a plain `cargo update`.** Cheap, and it resolves more than expected:
an advisory whose patch lives inside the declared range, and yanked releases, both
clear without touching a manifest. Check whether a finding is *behind* `cargo update`
before concluding it is *beyond* it — reporting "needs a major bump" for something a
lockfile refresh fixes wastes the reader's time.

**A crate with no declared MSRV lets `cargo update` outrun CI.** If the manifest has no
`rust-version`, cargo will happily select dependencies that require a *newer* toolchain
than the CI image provides. The lockfile looks healthy and the failure lands in CI, on
every crate at once. `rust-version` alone does not prevent it — it is only a diagnostic.
It takes **both** `rust-version` *and* `resolver = "3"` (the default in edition 2024;
an explicit opt-in in 2021) for the resolver to cap selection at what the toolchain
supports, and even then it is a *preference*: the default
`resolver.incompatible-rust-versions = "fallback"` still takes an incompatible version
when the range offers no compatible one. Check `cargo update --dry-run` for
`(requires Rust X)` annotations against the CI `RUST_VERSION`, not against your local
toolchain — they are usually not the same.

**Then survey what `cargo update` structurally cannot reach**: releases outside the
declared semver range.

**Ask cargo first — it already knows.** `cargo update --dry-run --verbose` ends with an
`Unchanged` line per dependency it could not move:

```text
   Unchanged aide v0.13.5 (available: v0.15.1)
   Unchanged axum v0.7.9  (available: v0.8.9)
   Unchanged sqlx v0.8.6  (available: v0.9.0)
```

That is the out-of-range set, computed from the real resolver against the real manifests,
in one command per lockfile — no name-to-index-path mapping, no per-crate HTTP, and it
cannot silently omit a crate the way a failed lookup can. Run it in **every** `RUST_CWD`,
since each lockfile answers only for itself. Note it reports only what is *in* the
lockfile: a dependency being re-resolved appears on an `Adding` line instead, also
annotated `(available: …)` — read those too.

Use the **sparse index** for the follow-up questions cargo does not answer — *why* a
crate is stuck, and what a candidate version would drag in:

```text
https://index.crates.io/{a}{b}/{c}{d}/{crate}   # 4+ chars; 1/2/3-char names use 1/, 2/, 3/{c}/
```

One JSON object per line, with `vers`, `yanked`, `features`/`features2`, and a `deps`
array carrying each dependency's `req` — which is what makes it the right tool for
**proving a constraint chain**: `aide 0.15.1 → schemars ^0.9.0` explains in one lookup
why schemars 1.x is unreachable, and is not a claim you should be paraphrasing from
release notes. It is a CDN — no rate limit — whereas
`https://crates.io/api/v1/crates/{name}` throttles after a few dozen requests and starts
returning errors. Those errors look like "no newer version" if you are not careful, so
**treat a failed lookup as unknown and say so**, never as up-to-date. Skip path, git and
private-registry deps — they are not on crates.io. Two traps when reading the index
directly: entries are in **publication order, not semver order**, so the last line can be
a backport patch of an older major rather than the newest release; and it lists
**pre-releases**, which cargo's `(available: …)` correctly ignores. When the two
disagree, cargo is answering the question you actually asked.

**Classify what comes back**; the class decides whether you do it or file it:

| class | signal | action |
| --- | --- | --- |
| Independent single | nothing else constrains it; little or no code change | do it, batched into one MR |
| Latent break | the new version removes an API you call | do it **now** — it is a trap armed for the next unrelated bump |
| Silent behavior change | compiles and tests green, but a **default or feature now resolves to something else** at runtime | **file an issue**; never batch it |
| Coupled cluster | crates that only move together (a framework and its ecosystem) | one MR, or blocked — check the constraint first |
| Blocked on your own library | a crate *you* publish pins the old major | file/annotate an issue; the library moves first (see **Unwind from the toolchain end**) |
| Blocked on the toolchain | the release's **MSRV exceeds the stable this crate's `{{RUST_VERSION_VAR}}` selects** | move the toolchain first (Stages 1–2), see **Unwind from the toolchain end** |
| Large migration | crosses a 1.0 boundary, or the blast radius is deployed infrastructure | **file an issue**, do not attempt it inside a refresh |

**Check the MSRV before classifying anything as independent.** The sparse index carries
`rust_version` per release, so it costs a field you have already fetched. Compare it
against the stable **this crate actually compiles on** — whatever its `{{RUST_VERSION_VAR}}`
selects — not against the newest stable that exists.

In a full run the class is nearly unreachable, which is the point: Stage 1 moves the image
to the current stable and Stage 2 points every crate at it, so no crates.io release can
outrun the toolchain. It bites in the two situations where that ordering has not happened —
**Stage 3 run on its own** as a follow-up sweep, and a consumer whose `{{RUST_VERSION_VAR}}`
still lags the image (the application in Stage 4 is the usual one, since it moves last).
The lever is then the same as for any toolchain-caused red: move the toolchain first, then
the dependency.

**The silent-behavior class is the one that will slip past you**, because every
signal you normally trust says it is safe: nothing pins it, the diff is one line, and
the whole suite is green. Watch for a **renamed feature** in particular — the rename
is loud (the build fails, so you fix it in seconds) while the semantic change it
carries is silent. Before accepting the "obvious" replacement feature, read what the
old and new ones actually expand to in the crate's own feature table.

The canonical example is an HTTP client's TLS features: a rename from `rustls-tls` to
`rustls` can move the **root store** from a bundled CA list to the OS trust store and
swap the **crypto provider**. A minimal container image often has no system CA bundle,
so the result is that every outbound HTTPS call fails in production off a completely
green pipeline. Same shape applies to changed default features, default codepaths, and
anything touching certificates, clocks, or randomness. When you find one: file it, name
the exact before/after expansion, and require verification **in a built artifact**, not
just in `cargo test`.

**But read the table in both directions — most feature renames are innocent.** Once
you have been burned by the TLS case, the next removed feature *looks* like the same
trap, and filing an issue for it is a real cost: it defers a routine bump and teaches
the next reader to be afraid of the wrong thing. The rule is to check, not to assume in
either direction. A concrete counterexample: sqlx 0.9 removes the combined
`runtime-tokio-rustls`, which fails the build exactly as loudly — but its TLS features
are **byte-identical** to 0.8's:

```text
# 0.8.6                                        # 0.9.0
runtime-tokio-rustls = [runtime-tokio,          (removed)
                        tls-rustls-ring]
tls-rustls           = [tls-rustls-ring]        tls-rustls      = [tls-rustls-ring]
tls-rustls-ring      = [tls-rustls-ring-webpki] tls-rustls-ring = [tls-rustls-ring-webpki]
```

So `["runtime-tokio", "tls-rustls-ring"]` is a faithful replacement — same provider, same
bundled roots, nothing to file. The distinguishing question is never "was a feature
renamed?" but "**does the replacement expand to the same leaf features?**" Diff the
expansions; if they match, it is an independent single, and say so explicitly so the next
reader knows the coupling was checked rather than waved through.

**File issues for the last two, and make each one carry the analysis** — the exact
constraint, the ordering, and what makes it non-trivial. File it against the repo
that owns the *risk*, which is not always the one holding the dependency: a library
bump whose blast radius is a deployed service belongs in that service's tracker,
with the library step as the first task. An issue that just says "bump X" will be
re-investigated from scratch by whoever picks it up.

**Two claims to verify rather than assume:**

- *"This collapses a duplicate."* Check with `cargo tree --duplicates` **after** the
  bump. Moving a direct dependency forward can just as easily add a *third* major
  while transitive deps hold the older ones. Still often worth doing — the direct
  dep stops drifting — but say which of the two happened.
- *"Nothing pins it, so it is safe."* A **proc-macro** crate typically has no
  dependency on the library whose API it emits calls to. Cargo therefore reports no
  conflict, and the incompatibility surfaces as compile errors in *generated* code
  in the consumer, with nothing in the dependency graph pointing at the macro crate.
  Treat "no version constraint" as "no early warning", not as "compatible".

  **Settle it by diffing the expansion, not by running the tests.** A green suite on the
  macro crate proves its *own* code compiles; it says nothing about what consumers get.
  Capture `cargo expand` on both sides of the bump and diff:

  ```bash
  cargo expand --test <target> > before.rs     # on the old version
  cargo expand --test <target> > after.rs      # after the bump
  diff -u before.rs after.rs
  ```

  Then attribute **every** changed line to a layer. If all of them fall inside the
  *depended-on* library's macros, the generated code is unchanged and consumers are safe;
  if any line the macro crate itself emits moves, that is the incompatibility, found
  before a consumer hits it. This turns "no early warning" into a positive proof, and it
  is the evidence to put in the MR — "sqlx 0.9 required no change to generated-code call
  sites" is worth far more to the next reader when it is demonstrated rather than
  asserted. Where the macros are checked against a live database or other service, run
  the diff with that service present, and prefer a **throwaway container** over a shared
  instance so the expansion is reproducible.

  Build the "before" side in a `git worktree add <dir> origin/<default>` with a **short**
  path (e.g. `W:\tmp\xb-<crate>`) on Windows: a worktree under a long temp or scratchpad
  directory pushes proc-macro DLL paths past `MAX_PATH`, and the build dies in the linker
  with `LNK1104` while `cargo expand` writes an empty file. Two artifacts to recognize
  rather than chase: **line-ending** differences in embedded files (`include_str!`,
  migrations) between a CRLF working tree and a fresh LF checkout, and **reordered
  entries** where the macro iterates a `HashMap` — that order changes between two
  compiles of the same code, so it is not a change the bump introduced.

**Run clippy locally before pushing a dependency bump**, not just the tests. A new
major can make a pre-existing pattern newly lint-visible (a struct that changes shape
can start tripping `clippy::field_reassign_with_default`, for instance), so the build
and tests pass while `-D clippy::all` fails in CI.

---

## Stage 4 — Roll it into the ultimate application/service

Finally apply the same treatment to `{{APP_PROJECT}}` — the top-level service the
libraries exist for. It differs from a library only in that it **depends on the
crate family**: after the libraries publish their new releases (Stage 2 tags),
bump the app's dependency versions on them, bump its `{{RUST_VERSION_VAR}}`, clear
its own advisories and clippy fallout (Stages 3a–3c), and open its MR. This closes
the loop image → libraries → application. (The app is a first-class stage, even
when a given run stops at the libraries.)

---

## Stage 5 — Promote the derived-artifact projects *before* releasing the app

> [!WARNING]
> This is the stage that is easiest to skip and most expensive to skip. Merging the
> app's Stage 4 work to its **development** branch is safe. **Releasing** it —
> promoting that branch onward to the release branch — can fire a build in another
> repository that this refresh never touched, on a branch whose toolchain pin is
> months old, and that build can publish **immutable, wrong** artifacts before it
> fails.

The application is often not the end of the chain. Its release may **trigger**
projects that publish artifacts *derived* from it — client SDKs generated from its
API being the usual case (`{{DERIVED_PROJECTS}}`). Those are separate repositories
with their **own** copy of `{{RUST_VERSION_VAR}}` and their own dependency graph, so
Stages 1–4 did not touch them.

Three properties combine into the trap:

1. **The trigger runs on the *matching* branch.** A derived project mirrors the app's
   branch chain (`{{APP_RELEASE_CHAIN}}`), and the app's release triggers the *same*
   branch name downstream. Fixes sitting on the derived project's development branch
   are therefore **not** in the build the release fires.
2. **Release-channel branches lag.** Nobody promotes an SDK repo for its own sake, so
   its release branch can be dozens of commits and several toolchain releases behind.
   Meanwhile its dependencies raise their MSRV, so an old pin that built fine when it
   was set now fails before reaching any of the project's own code.
3. **Publication is per-artifact and partial.** These projects publish several
   independent artifacts (one per target language/registry) as separate jobs. Jobs
   fail independently, so a release can *half*-publish: some artifacts land at the
   real release version, others never build.

The third is what turns an ordinary red pipeline into a cleanup operation. Released
versions are immutable in most registries, so correcting a half-release means
**deleting published artifacts** — and anything that already fetched one holds a
lockfile hash that will no longer match.

Worse, an artifact can publish **successfully and still be wrong**: built from the
stale branch, it carries that branch's generator, templates and codegen fixes. It
looks released. It is not correct. Nothing in the pipeline says so, because from the
job's point of view it succeeded.

### The rule

**Bring each derived project current and promote it through its *entire* branch chain
to its release branch, verified publishing at each step, before promoting the app.**

The refresh order becomes:

```text
image ──► libraries ──► app (dev branch)
                          │
                          ├──► derived projects: dev ──► … ──► release   ← Stage 5
                          │
                          └──► app: dev ──► … ──► release                ← only now
```

### Checks that actually catch it

- **Read the toolchain pin on every branch of the chain, not just the default one.**
  This is the whole trap in one command. A derived project whose development branch is
  current tells you nothing about the branch the release will build.
- **Diff the release branch against the development branch before promoting**, and read
  what else rides along. An SDK repo accumulates generator migrations and template
  changes between promotions; those reach consumers at the same moment the toolchain
  bump does.
- **Check whether the derived project's publish jobs are gated on the trigger source.**
  A common guard is "publish on the release branch only when the pipeline was triggered
  by the upstream project" (to stop re-publishing released artifacts on every rebuild).
  Where that holds, an ordinary push to the release branch validates the *build* but
  never exercises *publishing* — and the only way to re-publish after a failed release
  is to re-run the upstream trigger, not to start a pipeline in the derived project.
- **After a release, verify each artifact actually published**, per target, from the job
  logs rather than from the pipeline's overall status. Partial success is the failure
  mode; a green-looking pipeline with one skipped publish job reads as fine.

### If it already half-published

Establish, per artifact, which of three states it is in — the remedies differ:

| state | remedy |
| --- | --- |
| never published | nothing to clean up; re-run the trigger once fixed |
| published and **correct** | leave it; re-publishing the same version will be rejected |
| published and **wrong** (built from the stale branch) | must be deleted from the registry and rebuilt |

Do not re-run the release hoping it overwrites. It will fail on the already-published
artifacts (immutability) while the wrong ones stay wrong. Identify the wrong ones by
comparing what the stale branch *contained* against what the current branch produces —
not by whether the job went green.

---

## Operational practices (all stages)

- **MR per repo, signed commits.** Branch from the freshly fetched remote default
  branch (`git fetch origin && git checkout -b <branch> origin/<default>`), never from a
  local copy, commit with `-S` (see the `commit` skill), open one MR per repository. Keep commit and MR text
  honest — correct any wording that overstates what a merge does.
- **Pipelines run on push, not as MR pipelines.** These templates carry a
  `workflow: rules: - if: $CI_PIPELINE_SOURCE != "merge_request_event"` rule, so the
  MR's `head_pipeline` is often empty — monitor the **branch** pipeline for the
  head SHA instead.
- **Unwind from the toolchain end.** If a downstream MR is red for reasons the
  toolchain bump fixes (classic case: the *old* image's `cargo-audit` can't parse a
  newer advisory-DB entry), merge the `RUST_VERSION` bump first, then rebase the
  downstream branch onto it — don't debug the downstream failure in isolation.
- **Don't attribute a red job to your bump until you have reproduced it.** A refresh
  makes every failure *look* caused, and the bias is expensive in both directions —
  reverting a good change, or "fixing" something that was already broken. Reproduce in
  the **CI image itself**, on a docker network with the same service containers, running
  the job's exact command including any `| report-generator` pipe (which is often what
  swallowed the real error — check whether the JUnit artifact came back near-empty).
  Resolve the digest of a `:latest` service image before claiming your local one matches.
  If a faithful reproduction passes and a plain job retry passes, it is **flaky**: say
  so, record what you checked and what mechanism you suspect, and explicitly state what
  a single occurrence cannot tell you — whether the bump made it *more* likely. That
  note is what stops the next person re-litigating the dependency change.
- **A stale formatter image is a flag day, not a bump.** The `check:format` gate runs in
  its own image; if that image pins nothing, its formatter drifts from the one the
  pre-commit hook runs locally. The tell is a hook that reformats files on every commit
  attempt while CI stays green — which reads as noise to discard, when it actually means
  `.rs` formatting is unenforced. Before rebuilding that image, check whether the old and
  new formatter **agree in both directions** on the affected files, by running the old one
  over the new one's output. Where they don't, no file state satisfies both: you cannot
  pre-format, so publishing *is* the cutover — measure the blast radius with the **rebuilt**
  image across every consumer, publish, then land the reformat commits immediately behind
  it, in their own commit separate from the dependency work.
- **Don't compare pipeline wall-clock across runners.** The same job can land on
  structurally different runners (`{{RUNNER_TAGS}}`); compare only within a single
  job or use runner-independent metrics.
- **Verification discipline & scope.** Verify locally what you can, name what only
  CI verified, and never publish (tag) without explicit approval. Confirm before
  each outward-facing action (push, MR, merge, tag).

---

## Adding a new ecosystem

Copy `templates/ecosystem.md` to `<user-data>/rust-ecosystems/<name>.md`, fill in
every `{{FIELD}}`, and document any quirks (private registry auth, native-dep build
requirements, non-standard publish triggers). See `references/ecosystem-file.md`
for the field contract. No change to this SKILL.md is needed.
