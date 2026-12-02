// platform-admin-token.ts — the app's ADMIN machine identity (B2-admin). OPS SCRIPTS ONLY.
//
// Carries the IdP role `platform/admin`: instance-wide access to every endpoint and every
// tenant's secrets, bypassing membership checks entirely. It exists for operations that are
// genuinely instance-wide and cannot be expressed as an organization membership — registering
// a global permission catalog, preconfiguring plans and features
// (platform-preconfigure-plans-and-features.ts), creating subscriptions, one-off diagnosis.
//
// Deliberately a module of its own rather than a second export next to getServiceToken: the
// point of the split is to keep this plane out of the running app, and a separate module makes
// every use visible in an import list. Nothing under the app's request paths or the worker may
// import it — `grep -rn platform-admin-token src/ worker/` should list no hits.
//
// PLATFORM_ADMIN_KEY_JSON must NOT be set in the app or worker environment. It lives in the
// ops secret store (e.g. a protected CI variable scoped to the deploy job that runs the script)
// and is supplied for a single script run.
//
// If you are reaching for this from anything that serves a request, the answer is the end-user
// token (platform-token.ts, B1) or the service identity (platform-service-token.ts) instead.

import { Configuration } from '@itemis-solutions/platform-client-sdk';

import { getCachedToken } from './platform-token-provider.zitadel';

const ADMIN_KEY_ENV = 'PLATFORM_ADMIN_KEY_JSON';

/**
 * Access token of the ADMIN identity. No counterpart to the service identity's assertNotAdmin
 * guard: this identity is SUPPOSED to carry `platform/admin`, and a key that does not simply
 * fails at the PS with 403 on the first admin-plane call.
 */
export function getAdminToken(): Promise<string> {
  return getCachedToken(ADMIN_KEY_ENV);
}

/**
 * SDK configuration for an ops script. The base URL is passed in rather than read from
 * VCAP_SERVICES: an ops script usually runs from CI or a workstation against the instance's
 * public route, not inside the app container (knowledge base § ops scripts).
 */
export function adminConfiguration(basePath: string): Configuration {
  return new Configuration({ basePath, accessToken: () => getAdminToken() });
}
