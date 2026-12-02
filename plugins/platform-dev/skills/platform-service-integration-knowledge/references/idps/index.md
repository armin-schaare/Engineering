# Identity providers (IdP-specific integration notes)

Per-IdP worked examples for integrating an app with the itemis Platform Service. The knowledge
base itself stays **IdP-agnostic**: it defines the generic contracts — the end-user OIDC plane, the
service-to-service plane, the 5-step service-identity provisioning shape, and the resource-server
`aud`/roles requirements. What differs per IdP — the concrete management-API calls, the claim shapes,
the console click-paths — lives in one file per IdP here.

## What's shared vs. what's here

The provider-agnostic mechanics live in [`../../SKILL.md`](../../SKILL.md):

- the **5-step service-identity** shape (service user → credential → role/scope → make the token
  *carry* it → allow-list the `client_id`),
- the **resource-server** rules (`aud` must match `allowed_audiences`; roles must be *requested*,
  not just granted), and
- the **SMTP notification provider** wiring (the relay-side credential/sender specifics live in
  the `transactional-email-knowledge` skill, `sovereign-deploy` plugin).

Each file below fills in the concrete steps for one IdP, so the generic 5-step shape stays the
contract.

## IdPs

| IdP | Doc | Status | Role model |
| --- | --- | --- | --- |
| ZITADEL | [`zitadel.md`](zitadel.md) | **current** (first instance) | Role-native → `admin_roles=platform/admin`; role surfaces in the nested `urn:zitadel:iam:org:project:{id}:roles` claim |
| Keycloak | *`keycloak.md` (not yet adopted)* | planned | Role-native → `admin_roles`; role in `realm_access.roles` / `resource_access.{client}.roles`, plus an audience mapper |

*To add an IdP: create `<idp>.md` next to `zitadel.md`, follow its shape (instance/project setup →
end-user client → service identity + credential → role grant → requesting the roles claim →
allow-listing the `client_id`), and add a row above. Keep the generic 5-step contract in the
knowledge base; the file only fills in the concrete calls.*
