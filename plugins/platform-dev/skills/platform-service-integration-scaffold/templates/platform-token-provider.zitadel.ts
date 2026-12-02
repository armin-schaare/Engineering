// platform-token-provider.zitadel.ts — ZITADEL instantiation of the machine-token mint.
//
// Shared minting mechanics for the app's B2 machine identities: turns a service identity's
// JSON key into an access token via private-key JWT (jwt-bearer), caches it until shortly
// before expiry, and de-dups concurrent mints. It knows nothing about WHICH identity it
// mints for — that is the job of the two identity modules, one each, deliberately:
//
//   platform-service-token.ts  least-privilege B2-service identity (platform/service-account)
//                              — the only machine identity the app and worker runtime use
//   platform-admin-token.ts    instance-wide B2-admin identity (platform/admin) — out-of-band
//                              ops scripts only, never a request path
//
// Keeping them in separate modules makes importing the admin plane a visible, greppable act
// instead of a matter of picking a different export from a module the request path already
// imports. Why they must be two identities at all (PS ≥ 1.6.2 treats the planes as mutually
// exclusive): knowledge base § B2.
//
// Worker-safe on purpose: no 'server-only', no 'next/headers' — the worker mints through
// this module too. Never import it from client code.
//
// ZITADEL-specific bits: the JSON-key shape, iss=sub=userId, the /oauth/v2/token endpoint,
// and the reserved roles scope. For another IdP, copy this as platform-token-provider.{idp}.ts
// and adapt those; the two identity modules stay unchanged.
//
// Env (set as deploy/CI secrets, never committed):
//   OIDC_ISSUER             the IdP issuer base URL (the token endpoint lives under it)
//   OIDC_PLATFORM_AUDIENCE  ZITADEL project id — required: it is both the :aud scope and what
//                           makes the roles claim assert; the instance must allow-list it
//   the identity's JSON key — { type, keyId, key, userId } — under the env var the calling
//   identity module names (PLATFORM_SVC_KEY_JSON / PLATFORM_ADMIN_KEY_JSON)

import { Buffer } from 'node:buffer';
import { createPrivateKey } from 'node:crypto';

import { SignJWT } from 'jose';

type ServiceKey = { type: string; keyId: string; key: string; userId: string };

/** Verifies a freshly minted token before it is cached or handed out. */
export type TokenVerifier = (token: string, keyEnv: string) => void;

// Cache + in-flight dedup PER key env var: the identities mint independently.
const cached = new Map<string, { token: string; exp: number }>();
const inflight = new Map<string, Promise<string>>();

/**
 * Access token for the identity whose JSON key is in `keyEnv`, cached until shortly before
 * expiry. `verify` runs on every fresh mint, before the token is cached.
 */
export function getCachedToken(keyEnv: string, verify?: TokenVerifier): Promise<string> {
  const hit = cached.get(keyEnv);
  if (hit && Date.now() < hit.exp - 30_000) {
    return Promise.resolve(hit.token);
  }
  // De-dup concurrent mints: a burst of parallel calls past the cache window (the worker
  // starting several jobs at once) would each sign an assertion and POST the token endpoint —
  // a cache stampede. Share one in-flight mint; the rest await it. jwt-bearer is repeatable
  // (no rotation 400, unlike Plane A's refresh token), so this is a load guard, not a bugfix.
  const running = inflight.get(keyEnv);
  if (running) {
    return running;
  }
  const promise = mintToken(keyEnv, verify);
  inflight.set(keyEnv, promise);
  // Every real caller handles the rejection via its own await; the trailing no-op catch keeps
  // this bookkeeping chain from surfacing as an unhandledRejection when a mint fails.
  promise
    .finally(() => {
      inflight.delete(keyEnv);
    })
    .catch(() => {});
  return promise;
}

/**
 * ZITADEL project roles asserted in a token. They arrive as an object keyed by role, under a
 * claim namespaced per project (`urn:zitadel:iam:org:project:<projectId>:roles`) plus the
 * un-namespaced legacy form; both shapes are scanned.
 *
 * The token is one we just minted ourselves and is only INSPECTED here, never trusted as an
 * authorization decision — the PS verifies it. Hence no signature check.
 */
export function projectRoles(token: string): Set<string> {
  const roles = new Set<string>();
  const payload = token.split('.')[1];
  if (!payload) {
    return roles;
  }
  let claims: Record<string, unknown>;
  try {
    claims = JSON.parse(Buffer.from(payload, 'base64url').toString('utf8')) as Record<string, unknown>;
  } catch {
    return roles; // not a decodable JWT (opaque token) — nothing to assert against
  }
  for (const [claim, value] of Object.entries(claims)) {
    const isRoleClaim = claim === 'urn:zitadel:iam:org:project:roles'
      || (claim.startsWith('urn:zitadel:iam:org:project:') && claim.endsWith(':roles'));
    if (isRoleClaim && value && typeof value === 'object') {
      for (const role of Object.keys(value)) {
        roles.add(role);
      }
    }
  }
  return roles;
}

async function mintToken(keyEnv: string, verify?: TokenVerifier): Promise<string> {
  const keyJson = process.env[keyEnv];
  if (!keyJson) {
    throw new Error(`${keyEnv} not set — this machine identity is not provisioned here`);
  }
  if (!process.env.OIDC_ISSUER || !process.env.OIDC_PLATFORM_AUDIENCE) {
    throw new Error('OIDC_ISSUER and OIDC_PLATFORM_AUDIENCE must both be set to mint a machine token');
  }
  const k = JSON.parse(keyJson) as ServiceKey;
  const assertion = await new SignJWT({})
    .setProtectedHeader({ alg: 'RS256', kid: k.keyId })
    .setIssuer(k.userId) // ZITADEL JWT profile: iss = sub = service user id
    .setSubject(k.userId)
    .setAudience(process.env.OIDC_ISSUER)
    .setIssuedAt()
    .setExpirationTime('1h')
    .sign(createPrivateKey(k.key)); // handles PKCS1/PKCS8 PEM

  const res = await fetch(`${process.env.OIDC_ISSUER}/oauth/v2/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
      // ZITADEL role model — needs TWO scopes together so the identity's granted role
      // (platform/service-account or platform/admin) lands in the nested roles claim:
      //   :id:{pid}:aud      — puts the project in the token aud; ZITADEL only asserts a
      //                        project's roles when that project is in the audience.
      //   :projects:roles    — requests roles (project-agnostic, plural `projects`). There is
      //                        NO :id:{pid}:roles scope — the id-specific form is aud-only.
      // The :aud scope also puts the project id in `aud`, which the deployed instance MUST
      // allow-list (PLATFORM__OAUTH2__ALLOWED_AUDIENCES), since the PS validates aud
      // unconditionally. Deliberately NO `openid`: on a machine mint it only decides whether an
      // `id_token` we never read comes back — the access token is identical without it. The
      // human login path is the opposite. See references/idps/zitadel.md, trap 2.
      scope: `urn:zitadel:iam:org:project:id:${process.env.OIDC_PLATFORM_AUDIENCE}:aud urn:zitadel:iam:org:projects:roles`,
    }),
  });
  if (!res.ok) {
    throw new Error(`token endpoint ${res.status} minting ${keyEnv}`);
  }
  const { access_token, expires_in } = (await res.json()) as { access_token?: unknown; expires_in?: unknown };
  // Validate before caching: a missing expires_in gives exp = NaN, so the cache never hits and
  // every call re-mints; an empty access_token would be handed out for an hour.
  if (typeof access_token !== 'string' || access_token.length === 0) {
    throw new Error(`token endpoint returned no access_token for ${keyEnv}`);
  }
  if (typeof expires_in !== 'number' || !Number.isFinite(expires_in) || expires_in <= 0) {
    throw new Error(`token endpoint returned an invalid expires_in for ${keyEnv}`);
  }
  // Verify BEFORE caching, so a wrongly provisioned key fails on every attempt instead of
  // being served from the cache for an hour.
  verify?.(access_token, keyEnv);
  cached.set(keyEnv, { token: access_token, exp: Date.now() + expires_in * 1000 });
  return access_token;
}
