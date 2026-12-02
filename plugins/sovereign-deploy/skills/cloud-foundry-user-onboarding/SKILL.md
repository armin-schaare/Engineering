---
name: cloud-foundry-user-onboarding
description: >-
  Grants a person the access they need across the three planes of a STACKIT + Cloud
  Foundry setup — STACKIT IAM, CF org/space roles and the IdP — as one of three nested
  shapes: platform operator (a CF OrgManager who manages membership and provisions
  per-app databases), app team lead (operates one app's live/preview spaces, reads its
  drained logs, manages its space membership) or app developer (the same without
  membership management); plus a read-only auditor (sees all infrastructure, changes
  nothing, reads no credentials) and CI service accounts. Covers the Step 0 bootstrap
  (cf CLI, cf login --sso, IdP sign-up, passcode) and the SSO --origin gotcha. Use when
  onboarding someone to a CF foundation or giving them read-only access, when someone
  cannot log in to CF, when a developer cannot see a space or its logs, or when a
  provisioning skill fails on a missing role.
allowed-tools: ["Bash", "Read", "Edit", "Write", "Grep", "Glob"]
metadata:
  requires: >-
    cloud-foundry-deployment
    cloud-foundry-logme-service
    cloud-foundry-postgres-database
    cloud-foundry-shared-docker-service
    stackit-cloud-foundry-knowledge
    stackit-object-storage-bucket
    stackit-postgres-flex-instance
    stackit-vault
---

# Cloud Foundry User Onboarding

## Setup

Load the shared architecture knowledge before proceeding:

```text
read: skills/stackit-cloud-foundry-knowledge/SKILL.md
```

Use **The Two Hierarchies**, **Service Tiers**, and **Naming Conventions** to resolve the
STACKIT org, the CF org, the infra space (`services`), the per-stage shared-services
spaces (`services-<stage>`), and the app spaces (`<app>-live` / `<app>-preview`) without
asking the user. Follow **Command Presentation**: prefill every argument and match the
shell to the user's OS.

---

## Context — three orthogonal planes

Access spans three planes that share no membership. Granting one grants **nothing** in the
others, and most people need only a subset.

| Plane | What it controls | Where you grant it |
| --- | --- | --- |
| **1. STACKIT IAM** | Provisioning cloud infrastructure in the STACKIT project — Postgres Flex, object storage, secrets, billing | STACKIT portal → **IAM → Access** — `organization.viewer` on the org plus `editor` on the *project* (see Platform operator, step 1) |
| **2. Cloud Foundry** | Deploying and operating apps; reading service credentials in a space | `cf set-org-role` / `cf set-space-role` |
| **3. IdP (ZITADEL/Keycloak)** | Logging in to the *deployed apps* as an end-user or app admin | IdP console → Users / Authorizations |

The orthogonality is the part people get wrong. A STACKIT project member has zero CF
access; a CF OrgManager cannot touch STACKIT infrastructure; and neither is a user of the
deployed apps unless they also exist in the IdP.

**Do not onboard plane by plane.** Start from what the person is supposed to *do*, pick
one of the shapes below, and apply it whole — that is what turns three independent grant
flows into one coherent outcome.

---

## Plane 0 — the platform account, which precedes all three

Every grant below binds to an identity that has to exist first. On STACKIT that identity is
a **STACKIT account**, and it is a *prerequisite for* the CF plane rather than a part of it:
`cf login --sso` authenticates against STACKIT's central identity, so someone without a
STACKIT account cannot get past the login screen, let alone hold a role.

This is the step that is easiest to miss, because it is invisible from the operator's side
and because the shapes below deliberately grant an app team lead and an app developer
**nothing** on plane 1. That is easy to read as "nothing on STACKIT at all" — but the
two STACKIT things are different: a **STACKIT account** is a login identity, while a
**STACKIT IAM role** (org or project membership) is a permission grant. The app-side
shapes need the account and no IAM role whatsoever.

How the account comes about depends on whether the person's email domain is federated into
STACKIT. The portal picks the method from the address itself, so entering it at
`https://portal.stackit.cloud/` is also how you find out which case you are in — a
federated domain redirects to the company IdP, an unfederated one asks for a STACKIT
password:

| | How the account appears | Who acts |
| --- | --- | --- |
| **Not federated** (the default) | The person self-registers on the portal login page — **Create your account** / *Erstellen Sie ein Konto* — and confirms the verification mail from `STACKIT Accounts <info@accounts.stackit.cloud>`. The email address becomes the UAA username | The person themselves |
| **Federated** — the company IdP is wired into the STACKIT IdP | The account materializes on first login, for anyone the company IdP provisions | The company's IdP admin, if this person is not provisioned yet |

Federation is per-customer opt-in, so **do not assume a corporate address implies an
account**. Two colleagues at the same company can differ here, and the domain is no
guide — a foundation can hold `@example.com` and `@example.de` records side by side that
each arrived by self-registration.

**The ordering is strict, and the error message points away from the cause.** Attempting the
CF grant before the account exists fails with `No user exists with the username '<user>'`,
which names the *user* and mentions neither STACKIT nor accounts — so it reads as a typo in
the username and sends people hunting through `cf curl /v3/users`. Establish plane 0 first,
then the first SSO login, then the grants.

---

## Step 0 — get the person onto the foundation

**Do this before picking a shape, and do it the same way for all three.** Every grant
below binds to a UAA identity, and that identity exists only after the person has
installed the CLI, obtained a platform account, and authenticated once. None of it is
something you can do on their behalf, and none of it varies by role — so it is the
first thing to hand over, not something to discover when the grant fails.

### 1. Establish whether they are actually new

Start with the access matrix. If it prints rows, they already hold roles and Step 0 is
already behind them — go straight to the shape:

```bash
bash scripts/cf-show-access.sh --org "<CF_ORG>" --user "<firstname.lastname@example.com>"
```

**Silence is not proof of absence.** As *A logged-in-but-unassigned person is invisible
to CF entirely* explains below, the Cloud Controller only records someone when their
first role is assigned, so a person who did everything right still shows nothing here.
No query distinguishes "never logged in" from "logged in, no roles yet".

So probe with the grant itself. It is idempotent and changes nothing when it fails,
which makes it a safe test as well as the actual work:

| Outcome | Means | Do |
| --- | --- | --- |
| Grants apply | UAA already knew them | Done — verify and hand back |
| `No user exists with the username '<user>'` | They are new, **or** the username differs from what you passed | Send them the block below |

### 2. Send them this, verbatim

Prefill `<CF_API>` from the foundation (the project's `.gitlab-ci.yml`), and derive the
passcode URL from it by swapping the `api.` host prefix for `login.`. For the STACKIT
public foundation those are `https://api.system.01.cf.eu01.stackit.cloud` and
`https://login.system.01.cf.eu01.stackit.cloud/passcode`.

The install commands in item 1 are owned by the `stackit-cloud-foundry-knowledge` skill
(*Installing the cf CLI*). They are repeated here because this message goes to someone who
has no skills installed; change them there first, then here.

> **1. Install the cf CLI (v8).**
>
> - **Windows:** `winget install --id CloudFoundry.CLI.v8 --exact`
> - **macOS:** `brew install cloudfoundry/tap/cf-cli@8`
> - **Linux (Debian/Ubuntu):**
>
>   ```bash
>   wget -q -O - https://packages.cloudfoundry.org/debian/cli.cloudfoundry.org.key | sudo gpg --dearmor -o /usr/share/keyrings/cli.cloudfoundry.org.gpg
>   echo "deb [signed-by=/usr/share/keyrings/cli.cloudfoundry.org.gpg] https://packages.cloudfoundry.org/debian stable main" | sudo tee /etc/apt/sources.list.d/cloudfoundry-cli.list
>   sudo apt-get update && sudo apt-get install cf8-cli
>   ```
>
> - **Linux (RHEL/Fedora/CentOS):**
>
>   ```bash
>   sudo wget -O /etc/yum.repos.d/cloudfoundry-cli.repo https://packages.cloudfoundry.org/fedora/cloudfoundry-cli.repo
>   sudo yum install cf8-cli
>   ```
>
> Open a **new** shell afterwards and check `cf version` reports 8.x.
>
> **2. Log in once.**
>
> ```bash
> cf login --sso -a <CF_API>
> ```
>
> It prints a passcode URL and waits. Open the URL in a browser.
>
> **3. If you have no platform account yet, create one on that page.** The login screen
> offers *Create your account* / *Erstellen Sie ein Konto* — self-register with your work
> address and confirm the verification mail. Your email address becomes your username.
> (If your employer federates its IdP into the platform, you are redirected to the company
> login instead and no sign-up is needed.)
>
> **4. Copy the one-time code from that page and paste it back into the terminal.**
>
> **5. Expect to land with nothing.** `No org or space targeted` is the correct result —
> logging in grants no access at all. **Signal back once you see it**, and the roles get
> granted from our side.
>
> **6. Once we confirm the grant, log out and back in** — `cf logout`, then repeat step 2.
> A session that was already open can take up to 20 minutes to see a new role, and until
> it does it reports `Organization '<CF_ORG>' not found`, which looks like a missing org
> rather than a pending one.

### 3. Grant, then have them prove it

Only after they report back does the shape below apply. Finish by having them
demonstrate it themselves — `cf target -o <CF_ORG> -s <SPACE>`, `cf apps`. A grant the
recipient cannot demonstrate is not done.

**Have them log out and back in once the grant is in, or expect a lag of up to one
access-token lifetime.** A CF session that was already open when the grant landed does
not see it immediately, and the way that surfaces is that the person is told the **org
does not exist**:

```text
cf target -o <CF_ORG> -s <SPACE>
Organization '<CF_ORG>' not found.
```

`cf logout` followed by `cf login --sso -a <CF_API>` clears it at once — that is the
answer to give someone who is blocked now. Left alone it also clears on its own at the
CLI's next silent token refresh: measured on the STACKIT foundation, `exp - iat` on a cf
CLI access token is **1200 s — 20 minutes**, and the recovery was observed with no
logout at all. (Whether the reissued token is what restores visibility, or a server-side
cache expiring on the same timer, is not established — the remedy is identical either
way.) Read it as "not yet visible to their session", never as a failed grant, and do not
re-run the grant: it is idempotent and will report the role already present while
changing nothing.

Two properties make this expensive to diagnose after the fact. It fails at **org**
resolution, so the message names the org and mentions neither the space nor the roles —
meanwhile `cf spaces` and `/v3/roles` look perfectly healthy from the operator's side.
And it is **time-bounded, not space-bounded**: the same person targeting a *different*
space a few minutes later succeeds, which invites the conclusion that one particular
space, or the `-o` flag, was at fault. Neither is.

---

## The five access shapes

A foundation only ever needs five role footprints. The three working shapes are
**strictly nested, not parallel** — each app-side shape is the next one plus a little:
`platform operator ⊃ app team lead ⊃ app developer`. The **auditor** sits beside that
chain rather than in it: it sees *more* than an app developer (every space) and can do
*less* (nothing).

| | **Platform operator** | **App team lead** | **App developer** | **Auditor** | **CI service account** |
| --- | --- | --- | --- | --- | --- |
| **STACKIT** (plane 1) | `organization.viewer` on the org **and** `editor` on the project | — | — | `organization.viewer` on the org **and** `reader` on the project | — |
| **CF org** (plane 2) | `OrgManager` + `OrgUser` | `OrgUser` | `OrgUser` | `OrgAuditor` + `OrgUser` | `OrgUser` |
| **CF app spaces** | `SpaceDeveloper` + `SpaceManager` on *all* | `SpaceDeveloper` + `SpaceManager` on own 2 | `SpaceDeveloper` on own 2 | `SpaceAuditor` on *all* | `SpaceDeveloper` on its 1 |
| **CF infra space** (`services`) | `SpaceDeveloper` + `SpaceManager` | — | — | `SpaceAuditor` | — |
| **CF shared-services** (`services-<stage>`) | `SpaceDeveloper` + `SpaceManager` | `SpaceDeveloper` | `SpaceDeveloper` | `SpaceAuditor` | — |
| **App IdP** (plane 3) | admin user record if they administer app identities | user record if they use the app | user record if they use the app | — | — |
| **CF login identity** (UAA origin) | STACKIT central identity (`central-uaa`) | STACKIT central identity (`central-uaa`) | STACKIT central identity (`central-uaa`) | STACKIT central identity (`central-uaa`) | CF's built-in identity server (`uaa`) |
| Creates spaces for a new app | ✅ | ❌ | ❌ | ❌ | ❌ |
| Provisions per-app databases in the shared Postgres Flex instance | ✅ | ❌ | ❌ | ❌ | ❌ |
| Manages own team's space membership | ✅ | ✅ | ❌ | ❌ | ❌ |
| Reads the app's drained logs | ✅ | ✅ | ✅ | ❌ (`cf logs` only) | ❌ |
| Reads credentials (CUPS, service keys, app env) | ✅ | own spaces + `services-<stage>` | own spaces + `services-<stage>` | ❌ | its 1 space |

> **The two identity rows are unrelated systems.** The **CF login identity** row is
> how the person authenticates *to Cloud Foundry* — a UAA record, in the platform
> provider's own SSO origin (on STACKIT: `central-uaa`, which is STACKIT's central
> identity and the thing corporate SSO federates into). The **App IdP** row is how they
> authenticate *to the deployed application* — a separate directory the apps own, ZITADEL
> or Keycloak, which knows nothing about CF. Neither implies the other: a platform
> operator who never opens the app needs no IdP record, and an app's end-user needs no CF
> identity at all.

The **CI service account** is not onboarded through this skill — it is minted by the
`space-scoped-service-account` broker, covered under **Origin** below. The four human
shapes are what the rest of this document applies.

### Invoking by name

Operators ask for these by name — *"onboard xyz as an app team lead on abc"*. Map the
request as follows, resolve `<app>` to its `<app>-live` / `<app>-preview` pair, and apply
the matching section — after **Step 0**, which is identical for all human shapes and is
where a first-time person actually gets blocked. When the request names an app but not a shape, ask which of the two
app-side shapes is meant rather than guessing — the difference is whether they can add
teammates.

| Said as | Shape | Command |
| --- | --- | --- |
| "platform operator", "org manager", "onboard as admin", "needs to create DBs / spaces" | Platform operator | `--profile org-manager` |
| "app team lead", "team lead on `<app>`", "needs to add their own teammates" | App team lead | `--profile space-developer --with-space-manager` |
| "app developer", "dev on `<app>`", "needs to deploy and see logs" | App developer | `--profile space-developer` |
| "read-only", "auditor", "needs to look at the infra", "review / audit access" | Auditor | `--profile auditor` |
| "CI account", "deploy user", "pipeline user" | CI service account | not this skill — see **Origin** below |

---

### Platform operator

Someone who runs the foundation: adds and removes people, creates spaces for new apps, and
provisions each new app's live and preview databases inside the shared Postgres Flex
server. Give this to the one or two people who operate the platform, never to every
developer.

**1. STACKIT — two roles at two scopes: `organization.viewer` for membership, `editor` on
the project for capability.** Required to run
[`stackit-postgres-flex-instance`](../stackit-postgres-flex-instance/SKILL.md),
[`stackit-object-storage-bucket`](../stackit-object-storage-bucket/SKILL.md), and
[`stackit-vault`](../stackit-vault/SKILL.md).

```bash
stackit organization member add "<firstname.lastname@example.com>" \
  --organization-id "<STACKIT_ORG_ID>" --role organization.viewer
stackit project member add "<firstname.lastname@example.com>" \
  --project-id "<STACKIT_PROJECT_ID>" --role editor
```

**Both scopes are involved, and the portal label hides which one carries the permissions.**
STACKIT grants membership at organization *and* project scope — you need the org one to be
allowed a project one at all — and the portal shows a Basic group of Owner / Editor /
Reader at both. But the two sets of roles carry completely different permissions, so the
scope you pick decides whether anything works:

| Scope | Editor-equivalent role | What it actually carries |
| --- | --- | --- |
| Organization | `organization.member` | ~28 permissions of **org-object administration** — billing lookups, network-area reads, and `resource-manager.project.create`. **No service permissions at all** |
| Project | `editor` | ~832 permissions, including everything the provisioning skills need: `postgres-flex.*` (instance create/update, database, user), `object-storage.*` (bucket, access-key), `secrets-manager.*` (instance, secret-group, secret versions) |

So an org-scope "Editor" grant looks right in the portal and provisions nothing. Verify by
permission set rather than by role name — the descriptions are not reliable (org `owner`
claims to "do anything `organization.member` can" yet is missing four of its permissions):

```bash
stackit project role list --project-id "<STACKIT_PROJECT_ID>" --output-format json \
  | jq -r '.items[] | select(.name=="editor") | .permissions[].name' | grep -E '^(postgres-flex|object-storage|secrets-manager)\.'
```

**Do not also grant `reader`.** Project `editor` fully contains both `reader` and the
legacy `project.auditor` — zero permissions missing — so a separate read role adds
nothing. (Worth knowing in the other direction: project `reader` contains
`postgres-flex.backup.restore`, a genuine write, so "reader" is not as inert as it reads.)

**An org-scope role is mandatory, but the smallest one will do.** A project role cannot be
granted to someone who is not already an organization member — the API rejects it with
`subject must be part of the same organization as the resource`. So the grant is two calls,
org first:

```bash
stackit organization member add "<email>" --organization-id "<ORG_ID>" --role organization.viewer
stackit project member add      "<email>" --project-id      "<PROJECT_ID>" --role editor
```

`organization.viewer` is 4 permissions — see the org, list orgs and folders — and is
enough, because every provisioning permission rides on the project role.
`organization.member` adds only billing reads, network-area reads and
`resource-manager.project.create`; reach for it solely when the person is expected to
create *new* STACKIT projects, which is the project-promotion step of the architecture
guide's graduation path, not routine operator work.

> **Legacy STACKIT roles are auto-attached companions, not leftovers**, and which one you remove
> decides what happens. Granting `owner` silently re-creates `project.admin` and
> `project.owner`; granting `editor` re-creates `project.member`; granting `reader`
> re-creates `project.auditor`. Removal cascades along that pairing:
>
> | You remove | What actually goes | Verdict |
> | --- | --- | --- |
> | the **modern** role (`owner`, `editor`, `reader`) | that role **and** its companions | clean — this is the safe direction |
> | a **companion** (`project.admin`, `project.member`, `project.auditor`, …) | the companion **and the modern role it belongs to** | destructive — removing `project.admin` from an `owner` leaves them with nothing |
>
> So never prune a companion to tidy up. To drop one role while keeping another, remove the
> modern role you no longer want — e.g. removing `reader` takes `reader` + `project.auditor`
> and leaves `editor` untouched.

**2. CF — OrgManager on the app org.** Lets them manage org members, create and manage
spaces, and grant space roles to others.

**3. CF — SpaceDeveloper on the infra space (`services`).** This is the grant that gets
forgotten, and it is what makes the platform operator able to *create databases*.
[`cloud-foundry-postgres-database`](../cloud-foundry-postgres-database/SKILL.md) reads the
Postgres Flex admin credentials from the `<stackit-project>-postgres-flex-admin` CUPS,
which lives in the **singleton infra tier** — the `services` space. Reading a CUPS's
credentials requires **SpaceDeveloper** in the space that holds it. Without this role the
skill cannot start, and it fails at the admin-CUPS lookup rather than at anything that
mentions permissions.

**4. CF — SpaceDeveloper (+ SpaceManager) on every app and shared-services space.** See
**OrgManager does not imply space access** below: without this, an OrgManager can grant
themselves anything but can see nothing. SpaceManager additionally lets them manage that
space's membership; SpaceDeveloper alone is enough to deploy and to read credentials.

**5. IdP — only if they administer app identities.** Creating app users, granting app
admin roles, or managing the IdP org is a separate grant on plane 3, and is unrelated to
everything above. Machine/service identities are **not** hand-created here — they are
provisioned as part of an app's Platform Service integration.

Apply it:

```bash
bash scripts/cf-onboard-user.sh \
  --profile      org-manager \
  --user         "<firstname.lastname@example.com>" \
  --org          "<CF_ORG>" \
  --origin       "<SSO_ORIGIN>" \
  --infra-space  services \
  --spaces       "<app>-live,<app>-preview,services-live,services-preview"
```

The STACKIT grant (step 1) is **not** scripted — the script prints it as a reminder. Make
it in the portal (**IAM → Access** on the *project*) or from the CLI:

```bash
stackit organization member add "<firstname.lastname@example.com>" \
  --organization-id "<STACKIT_ORG_ID>" --role organization.viewer
stackit project member add "<firstname.lastname@example.com>" \
  --project-id "<STACKIT_PROJECT_ID>" --role editor
```

Verify with `stackit project member list --project-id "<STACKIT_PROJECT_ID>"`. Expect
`editor` plus an auto-attached `project.member` — that companion is normal, see the note in
step 1. Adding a role is additive, so any pre-existing `reader` survives; leave it rather
than tidying it up, because removing one role of a subject cascades the whole membership.

---

### App developer, and app team lead

A developer on one app. They deploy and operate that app's two stages and need to
investigate incidents in it — which, on a foundation with central logging, means reading
the drained logs, not just `cf logs --recent`.

**1. CF — SpaceDeveloper on `<app>-live` and `<app>-preview`, granted separately.** CF
roles do **not** cascade between spaces: `SpaceDeveloper` on `<app>-preview` grants
nothing on `<app>-live`. A developer who needs both stages needs two `cf set-space-role`
calls. This is the single most common "why can't I see live" ticket.

**2. CF — SpaceDeveloper on `services-live` and `services-preview`, to read logs.** See
**Reading drained logs needs a role in the shared-services space** below for why, and for
what it costs.

**3. CF — SpaceManager on the two app spaces, for a team lead.** Optional, and deliberately
scoped: SpaceManager lets them add and remove teammates **in their own app's spaces**,
which is the legitimate need that otherwise gets met by promoting them to OrgManager. Grant
it with `--with-space-manager`.

Never grant SpaceManager on `services-<stage>`. The script refuses to, and the reason is
that it would let an app team add anyone to the shared-services space — the one space whose
membership is the boundary the app-side log access depends on.

**4. No STACKIT plane — but still a STACKIT account.** An app developer who never
provisions infrastructure needs nothing on plane 1: no org membership, no project role. Do
not grant Editor "so they can look" — the DB credentials they actually consume arrive
through the app's CUPS, injected into `VCAP_SERVICES` at runtime. What they *do* need is the
platform account of **Plane 0**, which is a login identity rather than an IAM grant. Read
this row as "no STACKIT *roles*", never as "no STACKIT at all".

**5. IdP — a user record, if they also *use* the app.** A roleless user is enough to log
in; an app admin additionally needs the app's admin project role.

Apply it:

```bash
bash scripts/cf-onboard-user.sh \
  --profile         space-developer \
  --user            "<firstname.lastname@example.com>" \
  --org             "<CF_ORG>" \
  --origin          "<SSO_ORIGIN>" \
  --spaces          "<app>-live,<app>-preview" \
  --services-spaces "services-live,services-preview" \
  --with-space-manager                                # team lead only
```

---

### Auditor (read-only)

Someone who needs to *see* the infrastructure without operating it — a reviewer, an
architect taking over, a colleague assessing the setup. They can inspect everything and
change nothing.

**1. STACKIT — `organization.viewer` on the org and `reader` on the project.** The same
two-scope rule as for the platform operator applies: the org role is the mandatory
membership, the project role carries the visibility. Project `reader` is read-only with
**one exception the approver should know about: it includes `postgres-flex.backup.restore`**,
a genuine write. STACKIT has no stricter built-in project role; if that is not acceptable,
skip the STACKIT plane and give CF access only. STACKIT auto-attaches `project.auditor` as
`reader`'s companion — leave it, removing it removes `reader` (see the legacy-roles note
under Platform operator).

**2. CF — `OrgAuditor` on the org.** Shows the org, its spaces, quotas and members. Like
`OrgManager`, it grants **no space visibility at all** — so step 3 is not optional.

**3. CF — `SpaceAuditor` on every space**, including `services` and both
`services-<stage>`. It shows apps, service instances, routes, events and `cf logs`. Per
the [CF roles reference](https://docs.cloudfoundry.org/concepts/roles.html) it cannot read
credentials — not a CUPS's, not a service key's, not an app's environment — and that is
what makes it safe to grant on the `services` space, whose Postgres Flex admin CUPS is the
most sensitive credential in the org. The flip side: no LogMe Dashboards login (see
**Reading drained logs** below), and the auditor will see bound services without their
contents. Tell them up front, or it gets reported as a broken grant.

**4. No IdP plane.**

Apply it — without `--spaces`, the script grants on every space the org has *now*:

```bash
bash scripts/cf-onboard-user.sh \
  --profile auditor \
  --user    "<firstname.lastname@example.com>" \
  --org     "<CF_ORG>" \
  --origin  "<SSO_ORIGIN>"
```

**Spaces created later are not covered.** CF has no org-wide space role; re-run the
command after a new app's spaces are created. The STACKIT grant is printed as a reminder,
not executed.

---

## Mechanics

### Origin — SSO users are not in the built-in `uaa` directory

People log in to CF through the platform provider's own SSO origin, not through UAA's
built-in directory. On STACKIT that origin is **`central-uaa`** — STACKIT's central
identity. A corporate address therefore arrives as a `central-uaa` record rather than a
company-specific one, and it does so either way: whether the person self-registered with
STACKIT or reached it through their employer's federated IdP, the CF-side record is the
same (see **Plane 0** above). Every
`cf set-org-role` / `cf set-space-role` therefore needs an explicit
`--origin <SSO_ORIGIN>`. Without it the CLI looks in the default `uaa` directory and fails
with a message that names the *user*, not the origin, which sends people hunting for a
typo:

```text
No user exists with the username '<user>'.
```

Resolve the origin once per foundation from the existing user list:

```bash
cf curl "/v3/users?per_page=200" | jq -r '.resources[] | "\(.origin)\t\(.username)"' | sort -u
```

**What an origin actually is.** UAA is CF's identity server, and it can have several
identity providers registered at once. Every user record is a `(username, origin)` pair,
so the *same* email address in two origins is two distinct users with separate role
grants — which is exactly why every grant has to name one:

| Origin | What it is | Who lives there | How they authenticate |
| --- | --- | --- | --- |
| `uaa` | UAA's **built-in** directory — accounts stored in UAA's own database. The CLI's default | Service accounts minted by the platform's brokers | client id + secret, via `cf auth` |
| `<SSO_ORIGIN>` (STACKIT: `central-uaa`) | An **external** identity provider federated into UAA — the platform's central identity, through which corporate SSO logins arrive | Real people, and the cloud provider's own portal service accounts | browser SSO, via `cf login --sso` |

Two consequences follow. Built-in `uaa` accounts can be created on demand; external-origin
records **cannot** — they appear only when that person first authenticates (see the next
section). And because the external origin is the *platform's* identity layer rather than
your company's, it also holds provider-side service identities (on STACKIT, subjects like
`sa-…@…sa.stackit.cloud`), so "origin is the SSO one" does not by itself mean "this is a
human".

**The CI service accounts — the fourth shape.** They are not onboarded here. They are
minted by a CF marketplace offering, `space-scoped-service-account`, served by the
`uaa-credentials-broker`: creating an instance of it in a space creates a UAA account in
the **built-in `uaa`** origin and grants it a role in *that space only*. The plan picks the
role — `space-deployer` → SpaceDeveloper (what CI needs to push), `space-auditor` →
SpaceAuditor (read-only). One instance per deploy space, so the credentials are naturally
scoped and independently rotatable:

```bash
cf marketplace -e space-scoped-service-account     # confirm the offering and its two plans
cf create-service space-scoped-service-account space-deployer <name>
cf create-service-key <name> <name>-key            # the key holds the username + password
```

That wiring — and storing the credentials as CI variables — belongs to
[`cloud-foundry-deployment`](../cloud-foundry-deployment/SKILL.md). The reason it is
mentioned here at all: when an audit turns up an account you do not recognize, its origin
tells you which of the two worlds it came from, and a `uaa`-origin account holding a role
in exactly one space is almost always a pipeline, not a person.

### Authentication is not authorization — the person logs in once first

CF can only bind a role to an identity UAA already knows, and an SSO shadow record is
created the **first time the person authenticates against that foundation**. Reaching that
login needs a platform account, so there are two steps before any grant is possible, in
this order:

1. **The platform account exists** — see **Plane 0** above. Without it the person cannot
   complete the SSO login at all, and the CF-side symptom is identical to never having
   logged in.
2. **The person logs in once**, from any machine with the cf CLI:

   ```bash
   cf login --sso -a "<CF_API>"
   ```

Neither step grants anything: they land with zero orgs, zero spaces, zero roles. Only an
OrgManager can issue the actual grant, and only now that UAA has a record to bind it to.

Because both steps are the *person's* to take, ask for them up front rather than
discovering them at grant time — and ask for the tail of their `cf login` output, which
names the authenticated user. That string is the only operator-visible confirmation
available: as the next section shows, CF itself cannot be queried for it.

### A logged-in-but-unassigned person is invisible to CF entirely

`cf org-users` lists only users who already hold a role — and so, it turns out, does
`cf curl /v3/users`. Both read the **Cloud Controller's** user table rather than UAA's
directory, and the Cloud Controller writes its record when the **first role is assigned**,
not when the person authenticates. Measured on a live foundation: someone who had just
completed `cf login --sso` was absent from a 12-result `/v3/users`; the same call returned
13 immediately after the first grant, with the new record's `created_at` matching the grant
rather than the login.

**So no operator-side query distinguishes "never logged in" from "logged in, holds no role
yet".** Do not read an empty `/v3/users` as evidence that someone skipped the login — it is
the expected state for a person who did everything right, and treating it as a blocker
stalls an onboarding that was ready to proceed.

Attempt the grant instead. It is idempotent and changes nothing when it fails, and its
outcome separates the cases:

| Grant outcome | What it means |
| --- | --- |
| Succeeds | UAA knew them — they had logged in |
| `No user exists with the username '<user>'` | They never logged in, **or** they have no platform account to log in with (**Plane 0**), **or** the username differs from the string you passed |

*After* the first grant they do appear, and that is when the global list earns its keep —
reading back the exact username UAA stored, and the GUID:

**bash:**

```bash
cf curl "/v3/users?per_page=200" \
  | jq -r '.resources[] | select(.origin=="<SSO_ORIGIN>") | "\(.username)\t\(.guid)"'
```

**PowerShell** (no jq needed):

```powershell
cf curl "/v3/users?per_page=200" `
  | ConvertFrom-Json `
  | Select-Object -ExpandProperty resources `
  | Where-Object origin -eq '<SSO_ORIGIN>' `
  | ForEach-Object { '{0,-45} {1}' -f $_.username, $_.guid }
```

Grant by **GUID** (`cf set-org-role --user-guid <guid> …`) if the exact string is in doubt.

### OrgManager does **not** imply space access

This is the one that wastes an afternoon. In CF, org roles and space roles are separate
grants: an **OrgManager can grant themselves any space role but does not hold one**. Until
they do, `cf apps`, `cf services`, and `cf logs` show them nothing in any space, and the
symptom reads like a broken target rather than a missing role.

The platform-operator shape therefore enumerates the space grants explicitly. Do not assume that promoting
someone to OrgManager finished the job.

Conversely, `cf set-org-role … OrgManager` and `cf set-space-role` both add the baseline
`OrgUser` role implicitly, so you never grant that one by hand.

### Creating an app's spaces is a platform-operator action, not a reason to elevate

This is how a foundation acquires stray OrgManagers. A new app needs its two spaces, only
an OrgManager can create them, so the app's own developer gets promoted "just to get
started" — and the elevation outlives the thirty seconds it was for. The result is a
developer who can grant themselves any role in any space, which makes the app-side shapes'
boundaries decorative: a boundary its holder can lift is not a boundary.

Create the spaces **for** the team, then apply the app-side shape. What the team actually wanted
from OrgManager — adding a teammate to their own app's spaces — is **SpaceManager** on
those two spaces — the **app team lead** shape, `--with-space-manager`, which grants nothing beyond
them.

If you do elevate someone, revoke it the same day:

```bash
cf unset-org-role "<user>" "<CF_ORG>" OrgManager --origin "<SSO_ORIGIN>"
```

`OrgUser` survives that — it is the baseline every role holder needs — so the person keeps
every space role and loses only the org-wide powers.

To find existing cases, look at who has actually *used* the role. Space and role management
are audited, so a lone `space.create` from months ago is the signature of an elevation
nobody rolled back:

```bash
cf curl "/v3/audit_events?organization_guids=<ORG_GUID>&types=audit.space.create,audit.space.delete&order_by=-created_at&per_page=100" \
  | jq -r '.resources[] | "\(.created_at)\t\(.type)\t\(.actor.name)\t\(.target.name)"'
```

Note the `order_by=-created_at`: the endpoint returns **oldest first** by default, which is
what makes a busy org's event feed look stale when you glance at page 1.

### Only six role types are needed

`OrgManager`, `OrgUser`, `SpaceDeveloper`, `SpaceManager` for the working shapes, and
`OrgAuditor` + `SpaceAuditor` for the **Auditor** shape only. Reach for
`OrgBillingManager` only on request, and never mix an auditor role into a working shape —
note that **SpaceAuditor is not a cheaper way to grant log access**: CF restricts *service-key credential* reads to
SpaceDeveloper, so an auditor can see that a service instance exists but cannot read the
credentials that log access depends on. Verify on your own foundation before relying on
it either way.

### Grants are idempotent

`cf set-org-role` / `cf set-space-role` re-run cleanly (`User … already has role …`), so
the onboarding script is safe to re-run after a new space is added.

---

## Reading drained logs needs a role in the shared-services space

CF keeps only a **~1-minute in-memory log buffer**, so real incident forensics happens in
the shared per-stage LogMe (OpenSearch) store provisioned by
[`cloud-foundry-logme-service`](../cloud-foundry-logme-service/SKILL.md). Two facts decide
who can read it:

1. The store — `<stackit-project>-logs-<stage>` — lives in **`services-<stage>`**, not in the app
   space. The app space only holds the `<space>-logs` drain CUPS that *writes* into it.
2. The Dashboards login is the store's **service-key** credentials
   (`cf service-key <stackit-project>-logs-<stage> <stackit-project>-logs-<stage>-key`), and reading a
   service key requires **SpaceDeveloper in the space holding the instance**.

So an app developer with perfect access to their own two spaces still cannot open the
Dashboards. Both app-side shapes close that with SpaceDeveloper on `services-live` and
`services-preview`.

**Be explicit about what that costs**, because it is a real trade-off and whoever approves
it should know:

- SpaceDeveloper in `services-<stage>` also exposes that space's **other** credentials —
  the shared service's DB operator/migrator CUPS, its info CUPS — and allows restarting or
  scaling the shared service.
- The store is **shared per stage**: one `fluentd-*` index for every app. Separation
  between apps is a query convention (`host: <org>.<space>.<app>`), not a boundary. Anyone
  who can read it reads every app's logs for that stage.

Two alternatives, when that is not acceptable:

| Alternative | What it buys | What it costs |
| --- | --- | --- |
| **Credentials out-of-band** — an OrgManager fetches the service key once per stage and stores it in the app project's CI/CD variables or a vault entry | No CF role in `services-<stage>` at all | A shared credential with no per-person revocation; still every app's logs |
| **Per-app LogMe instance** in the app's own space | Real isolation — the app team owns its store outright | An extra managed instance per app per stage; departs from one-store-per-stage |

Whichever is chosen, the drain itself is wired on the app side by
[`cloud-foundry-deployment`](../cloud-foundry-deployment/SKILL.md) (or
[`cloud-foundry-shared-docker-service`](../cloud-foundry-shared-docker-service/SKILL.md)
for shared services) — a role grant alone gives an app team nothing to read if its apps
were never drained. **Check that first**: a space with no `<space>-logs` CUPS has no
durable logs, and no permission change will conjure them.

```bash
cf target -o "<CF_ORG>" -s "<app>-<stage>"
cf services | grep -- "-logs"     # empty => not drained, fix the pipeline first
```

---

## Verification

One call renders the whole access matrix — far more useful than `cf space-users` per
space, and the fastest way to answer "what does this person actually have?":

```bash
bash scripts/cf-show-access.sh --org "<CF_ORG>"
bash scripts/cf-show-access.sh --org "<CF_ORG>" --user "<firstname.lastname@example.com>"
```

Spot checks:

```bash
cf org-users "<CF_ORG>"                 # OrgManagers / OrgUsers
cf space-users "<CF_ORG>" "<SPACE>"     # per-space roles
```

Then have the person verify for themselves — `cf login --sso`, `cf target -o <ORG> -s <SPACE>`,
`cf apps`. A grant the recipient cannot demonstrate is not done.

## Revoking

```bash
cf unset-space-role "<user>" "<CF_ORG>" "<SPACE>" SpaceDeveloper --origin "<SSO_ORIGIN>"
cf unset-org-role   "<user>" "<CF_ORG>" OrgManager               --origin "<SSO_ORIGIN>"
```

For an auditor, the same with `SpaceAuditor` per space and `OrgAuditor` on the org. On
STACKIT, remove the modern role (`stackit project member remove … --role reader`), never
its `project.auditor` companion.

Removing the org role does not remove space roles — revoke space roles first, then the org
role, or the person keeps working access to every space they were ever added to.

---

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `No user exists with the username '<user>'` | Missing `--origin`, or the person never logged in, or they have no platform account to log in *with* | Pass `--origin <SSO_ORIGIN>`; otherwise send them **Step 0** |
| Person has no cf CLI, or is unsure what to install | Step 0 was skipped | **Step 0** carries per-OS install commands for Windows, macOS and Linux |
| `cf login --sso` prints a URL and appears to hang | It is waiting for the one-time passcode | Open the URL, copy the code, paste it back into the terminal — **Step 0**, item 4 |
| Person cannot complete `cf login --sso` — the SSO page offers them "create an account" | No STACKIT account: plane 0 was skipped | They self-register at `https://portal.stackit.cloud/`, or their IdP admin provisions them if the domain is federated |
| "But they need no STACKIT role, so why is STACKIT involved?" | Conflating the plane-0 account with a plane-1 IAM grant | The app-side shapes need the account and zero IAM roles — see **Plane 0** |
| Person not listed by `cf org-users` | They hold no role yet | Enumerate via `cf curl /v3/users`; `cf org-users` only shows role holders |
| OrgManager sees no apps/services anywhere | Org roles do not imply space roles | Grant SpaceDeveloper per space (platform operator, step 4) |
| `cloud-foundry-postgres-database` fails resolving the admin CUPS | No role in the `services` space | Grant SpaceDeveloper on `services` (platform operator, step 3) |
| `cf target -o <org>` reports `Organization '<org>' not found`, yet their roles are present in `/v3/roles` | Their CF session predates the grant. It fails at *org* resolution, so the message names the org and never mentions the space or the roles | Have them `cf logout` + `cf login --sso`, or wait out one access-token lifetime (20 min on STACKIT). Do **not** re-run the grant — see **Step 0**, item 3 |
| Developer can deploy preview but not live | Space roles do not cascade | Second `cf set-space-role` for the live space |
| Developer cannot open OpenSearch Dashboards | The store lives in `services-<stage>`; service-key reads need SpaceDeveloper there | App-side shape, step 2, or one of the two alternatives above |
| Dashboards open but empty for this app | The app space has no `<space>-logs` CUPS — never drained | Wire the drain in the app's pipeline; a role grant cannot fix it |
| Auditor sees a bound service but not its credentials, or cannot open Dashboards | `SpaceAuditor` cannot read CUPS, service keys or app env — by design | Nothing to fix; that is the read-only boundary. Hand over specific values out-of-band if needed |
| Auditor cannot see a newly created app's spaces | Space roles are per space; the grant covered the spaces that existed then | Re-run `cf-onboard-user.sh --profile auditor` |
| `cf-show-access.sh` fails with `did not return a role list` | The operator's cf session expired | `cf login --sso -a <CF_API>` and re-run |
| An app developer holds OrgManager | Elevated once to create the app's spaces, never revoked | `cf unset-org-role`; give SpaceManager on their own spaces instead |
| STACKIT search box "finds nothing" when typing an email | It echoes unmatched input instead of showing a match | Click **+ Add** anyway — the subject is added |

---

## References

- [`stackit-cloud-foundry-knowledge`](../stackit-cloud-foundry-knowledge/SKILL.md) — topology, service tiers, naming conventions
- [`cloud-foundry-postgres-database`](../cloud-foundry-postgres-database/SKILL.md) — what the platform operator's `services` grant unlocks
- [`cloud-foundry-logme-service`](../cloud-foundry-logme-service/SKILL.md) — the store the app-side shapes read
- [`cloud-foundry-deployment`](../cloud-foundry-deployment/SKILL.md) — CI service accounts and the app-side drain
- [CF roles reference](https://docs.cloudfoundry.org/concepts/roles.html) — the authoritative per-role permission matrix
