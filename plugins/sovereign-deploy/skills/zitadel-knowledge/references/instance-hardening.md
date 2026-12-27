# Instance security defaults: domain verification and organization registration

Two instance defaults decide whether a stranger can get a foothold in an instance. ZITADEL
published an advisory for each and mailed ZITADEL Cloud customers about them on 2026-12-23
(`security@zitadel.com`, subject *ZITADEL Cloud: Please check your domain and registration
settings*):

| Setting (Console → **Default settings**) | Safe value | While unsafe | Advisory |
| --- | --- | --- | --- |
| **Domain settings** → *Organization Domain verification required (DNS or HTTP challenge)* | **on** | An org owner adds a domain without proving ownership; users in *other* orgs whose usernames end in that domain are renamed, and their old usernames become free to take | [GHSA-2xh6-jqcg-mh5j](https://github.com/zitadel/zitadel/security/advisories/GHSA-2xh6-jqcg-mh5j) |
| **Login Behavior and Security** → *Login Form* → *Organization Registration allowed* | **off** | Anyone creates an organization in the instance and becomes its owner | [GHSA-mvhg-4765-h2p5](https://github.com/zitadel/zitadel/security/advisories/GHSA-mvhg-4765-h2p5) |

Together they are a takeover path: register an org, claim the operator's mail domain unverified,
take the freed usernames.

**An existing instance keeps the old defaults.** ZITADEL changed them for *new* instances only,
and a ZITADEL Cloud upgrade does not touch the settings. An instance created on 2026-05-06 still
had verification **off** and organization registration **on** on 2026-12-23. Check every
instance once, whatever its age, and a new one right after its bootstrap.

## Two "registration" checkboxes, one above the other

*Organization Registration allowed* is **not** self-registration. In the same *Login Form*
section, directly above it, *User Registration allowed* is the login policy's `allowRegister`
([`self-registration.md`](self-registration.md)) — the flag invitation flows need, set on the
**org's** policy. Turning organization registration off does not affect it: on the checked
instance, user registration stayed enabled on the org's custom policy while organization
registration went off at instance level.

## Checking and changing: the Console, not the MCP

The ZITADEL MCP reads and writes neither setting, and lists neither organizations nor events
(`zitadel-mcp` as of 2026-12-23). `zitadel_get_login_policy` reports the org's `allowRegister`
only. So this is a Console job for an instance administrator (IAM_OWNER), and a sync run can
only hand it to the user. Deep links, all on `https://<instance-domain>/ui/console/`:

| Page | Path |
| --- | --- |
| Instance domain settings | `instance?id=domain` |
| Instance login behavior (the *Login Form* section is at the bottom) | `instance?id=login` |
| Instance events | `instance?id=events` |
| All organizations | `orgs` |
| Current org's domains | `org-settings?id=verified_domains` |
| Current org's domain settings | `org-settings?id=domain` |

Each settings page has its own **Save** button; a change made on one page is lost when leaving
it unsaved. Saving the domain settings answers *Policy set successfully!* and writes a *Domain
policy changed* event with the payload `{"validateOrgDomains": true}` — the Admin API field
behind the checkbox (`/admin/v1/policies/domain`).

## Turning the settings safe is not enough — look for earlier abuse

Neither change removes what was created while the setting was unsafe.

1. **Organizations** — `orgs`: every org is one you recognize. Publicly registered ones are
   under Events with editor `LOGIN` and type *Organization added* (`org.added`).
2. **Organization domains** — per org, `org-settings?id=verified_domains`: only domains you
   recognize. A fresh org has exactly its generated `<org>.<region>.zitadel.cloud` domain.
3. **Renamed users** — usernames containing `@temporary.`, and Events with type *Domain claimed*
   (`user.domain.claimed`). In the events filter, tick **Filter by Type**, pick the type from the
   long alphabetical list, close the list with `Esc`, then **Apply**.
4. **Org-level domain settings** — an org with its own domain settings does not follow the
   instance default; check `org-settings?id=domain` in each org. An org that inherits shows the
   new value at once.

Events reach back only as far as the plan's audit-log retention, so an empty list is not proof;
the org and domain lists themselves are.

## After turning verification on

Verified domains keep working. From then on an org owner confirms each new domain by DNS record
or HTTP file. An instance administrator can still skip that: *Add as verified* when adding a
domain, or *Mark as verified* on a pending one.
