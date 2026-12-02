// platform-token.ts — SERVER-ONLY. Next.js + NextAuth (ZITADEL) template. User plane (B1).
//
// Wires @itemis-solutions/platform-client-sdk for backend → Platform Service calls made while
// handling a user request: the Configuration's accessToken resolver returns the *logged-in
// user's own* access token, read from the session cookie — or, in the jwt callback where the
// token isn't cookie-readable yet, from an in-hand override (runWithUserToken). No x-api-key,
// no itemis-on-behalf-of-user-id.
//
// This module resolves the END-USER plane only. Machine identities (B2) are separate modules
// with their own Configuration, never a flag on this one:
//   platform-service-token.ts  least-privilege service identity — app + worker runtime
//   platform-admin-token.ts    instance-wide admin identity — out-of-band ops scripts only
//
// Companion files: nextauth-token-capture.zitadel.ts (captures/refreshes the user token + the
// login scope), platform-client.ts (the SDK facade) and platform-url.ts. See the scaffold skill
// Phase 3·B1.
//
// Env:
//   OIDC_PLATFORM_AUDIENCE  the Platform Service's ZITADEL *project id* — the audience the user
//                        token must carry; requested at login (nextauth-token-capture.zitadel.ts)
//   NEXTAUTH_SECRET      (or AUTH_SECRET) — to decrypt the session cookie server-side
//   PLATFORM_URL         local-dev fallback base URL (in CF, comes from VCAP_SERVICES)

import 'server-only';

import { AsyncLocalStorage } from 'node:async_hooks';

import { Configuration } from '@itemis-solutions/platform-client-sdk';
import { getToken } from 'next-auth/jwt';
import { cookies } from 'next/headers';

import { platformServiceUrl } from './platform-url';

// ── B1 in-hand override: pass an explicit user token into the resolver ───────────────
// For calls where the token is NOT yet readable from the session cookie — chiefly the
// NextAuth `jwt` callback, where the freshly issued/rotated access token is in hand
// (`token.access_token`) but not yet set as a cookie that getPlatformUserToken() reads.
// The resolver checks this store BEFORE the cookie (see platformConfig below).
const userTokenContext = new AsyncLocalStorage<string>();

/** Run `fn` with an explicitly supplied user access token — needed in the NextAuth
 *  `jwt` callback, where the token is in hand but not yet in the cookie the default
 *  resolver (getPlatformUserToken) reads. */
export function runWithUserToken<T>(accessToken: string, fn: () => Promise<T>): Promise<T> {
  return userTokenContext.run(accessToken, fn);
}

// ── B1: the logged-in user's own access token (server-only) ─────────────────────────
/**
 * The current user's IdP access token, read from the encrypted NextAuth session cookie.
 * Never expose this to the client — keep it out of the session callback.
 */
export async function getPlatformUserToken(): Promise<string | undefined> {
  // Read from the MUTABLE cookies() store, NOT the immutable request headers(): in a
  // server action a preceding auth() rotates the access token and persists it via
  // cookies().set(...). cookies() reflects that in-request write; headers() (the original
  // request cookie) does not — else we'd forward an already-expired token → PS 403.
  const cookieStore = await cookies();
  const allCookies = cookieStore.getAll();
  const cookieHeader = allCookies.map(c => `${c.name}=${c.value}`).join('; ');
  const jwt = await getToken({
    req: { headers: new Headers({ cookie: cookieHeader }) },
    secret: process.env.AUTH_SECRET ?? process.env.NEXTAUTH_SECRET!,
    // Auth.js prefixes the session cookie with `__Secure-` on https, and getToken() only finds
    // it when told so. DERIVE that from the cookies the browser actually sent — do NOT guess
    // from an env var (`NEXTAUTH_URL.startsWith('https://')`): Auth.js v5 reads AUTH_URL /
    // trustHost / X-Forwarded-*, so behind a TLS-terminating proxy (CF's Go Router) NEXTAUTH_URL
    // is frequently unset or divergent → wrong cookie name → getToken() returns null → the PS
    // call goes out with no Authorization header → 401/403, for EVERY B1 call, not just logout.
    // The prefix check also covers Auth.js CHUNKED cookies (`<name>.0`, `<name>.1`, …).
    secureCookie: allCookies.some(c => c.name.startsWith('__Secure-authjs.session-token')),
  });
  return (jwt?.access_token as string | undefined) || undefined;
}

// ── SDK wiring ──────────────────────────────────────────────────────────────────────
const platformBaseUrl = platformServiceUrl();

// ONE shared Configuration for every user-plane *Api instance (see platform-client.ts). The
// typescript-fetch generator has no global config object — `OpenAPI.BASE`/`OpenAPI.TOKEN` are
// from the retired openapi-typescript-codegen and no longer exist. on-behalf is NOT set here —
// B1 already acts as the user, and a header on a shared config would leak into every request.
export const platformConfig = new Configuration({
  basePath: platformBaseUrl,
  accessToken: async () => {
    if (!platformBaseUrl) {
      throw new Error(
        'Platform Service URL not configured: no "platform" service in VCAP_SERVICES and PLATFORM_URL unset',
      );
    }
    // In-hand token (jwt callback) takes precedence over the cookie resolver.
    const inHandToken = userTokenContext.getStore();
    if (inHandToken) {
      return inHandToken;
    }
    const userToken = await getPlatformUserToken();
    if (!userToken) {
      throw new Error('No authenticated user token available for Platform Service call');
    }
    return userToken;
  },
});
