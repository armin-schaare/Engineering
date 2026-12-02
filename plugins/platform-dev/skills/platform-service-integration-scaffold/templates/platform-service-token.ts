// platform-service-token.ts — the app's LEAST-PRIVILEGE machine identity (B2-service).
//
// Carries the IdP role `platform/service-account`, which CLASSIFIES the token as a machine
// principal but authorizes nothing: all of its authority comes from the PS organization role
// `service` (base read + secret read, read-only) that each tenant organization grants it.
// This is the only machine identity the running app and the worker need — typically for
// secret reads (Phase 3·B2-secrets) and other genuinely user-less reads.
//
// The instance-wide ADMIN identity lives in platform-admin-token.ts, for ops scripts only.
// There is no `itemis-on-behalf-of-user-id` from here: the PS honors that header only on an
// admin token and refuses it on any other with 403, so delegation is not available to the
// app runtime at all (knowledge base § Delegation).
//
// Worker-safe: no 'server-only', no 'next/headers'. Shared between the Next.js server and the
// worker. Never import it from client code.
//
// Env:
//   PLATFORM_SVC_KEY_JSON  (secret) the service identity's JSON key — mandatory in every
//                          runtime that reads through this module
//   plus OIDC_ISSUER / OIDC_PLATFORM_AUDIENCE (see platform-token-provider.zitadel.ts)

import { Configuration } from '@itemis-solutions/platform-client-sdk';

import { getCachedToken, projectRoles } from './platform-token-provider.zitadel';
import { platformServiceUrl } from './platform-url';

/** IdP role that puts a token on the PS admin plane (PS setting `admin_roles`). */
const PLATFORM_ADMIN_ROLE = 'platform/admin';

const SERVICE_KEY_ENV = 'PLATFORM_SVC_KEY_JSON';
const ADMIN_KEY_ENV = 'PLATFORM_ADMIN_KEY_JSON';

/** Access token of the least-privilege SERVICE identity. Never an admin token — see below. */
export function getServiceToken(): Promise<string> {
  return getCachedToken(SERVICE_KEY_ENV, assertNotAdmin);
}

/**
 * Fails closed when the service key belongs to an admin-capable identity. An environment that
 * still holds an older single-identity key (one that carried `platform/admin`) would otherwise
 * keep instance-wide access silently — and because a token holding both roles stays on the
 * admin plane, the org-level `service` grants would be inert too. Checking the minted token,
 * rather than trusting the deployment, turns that into a loud failure on the first call.
 */
function assertNotAdmin(token: string, keyEnv: string): void {
  if (!projectRoles(token).has(PLATFORM_ADMIN_ROLE)) {
    return;
  }
  throw new Error(
    `${keyEnv} belongs to an identity carrying the role "${PLATFORM_ADMIN_ROLE}". It must hold `
    + 'the least-privilege service identity (role "platform/service-account", PS organization '
    + `role "service"); the admin identity belongs in ${ADMIN_KEY_ENV}, for ops scripts only.`,
  );
}

let configuration: Configuration | undefined;

/**
 * SDK configuration for calls made AS the service identity. A separate Configuration from the
 * user-plane `platformConfig` (platform-token.ts) — not a flag on a shared one — so no request
 * path can switch planes by accident. Built lazily, so the mock/dev path that never calls the
 * SDK works without a configured Platform Service.
 */
export function serviceConfiguration(): Configuration {
  configuration ??= new Configuration({
    basePath: requirePlatformUrl(),
    accessToken: () => getServiceToken(),
  });
  return configuration;
}

function requirePlatformUrl(): string {
  const url = platformServiceUrl();
  if (!url) {
    throw new Error(
      'Platform Service URL not configured: no "platform" service in VCAP_SERVICES and PLATFORM_URL unset',
    );
  }
  return url;
}
