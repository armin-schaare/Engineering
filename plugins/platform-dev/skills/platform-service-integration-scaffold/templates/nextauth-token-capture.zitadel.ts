// nextauth-token-capture.zitadel.ts — Next.js + NextAuth (ZITADEL) B1 wiring snippets.
//
// ZITADEL-specific: urn:zitadel:… scopes, the /oauth/v2/token grant endpoint, and the
// /oidc/v1/end_session logout endpoint. For another IdP copy this as
// nextauth-token-capture.{idp}.ts and adapt the login scope, token endpoint, the refresh
// helper, and the end_session URL (Keycloak/Cognito expose their own logout endpoints).
//
// These pieces make the logged-in user's access token usable against the Platform Service
// (user-token-first). They belong in your existing NextAuth config (auth.config.ts / auth.ts);
// this file documents them in one place. The server-only accessor getPlatformUserToken()
// lives in platform-token.ts. Reading it: the token must be captured (jwt callback), scoped
// (provider authorization), refreshed (rotation), and NEVER put in the client session.

// ── 1. Login scope (auth.ts provider + reused by the refresh below) ──────────────────
// The access token must be valid against every resource server it's forwarded to:
// offline_access (refresh), one :id:{id}:aud scope PER target audience, and :projects:roles
// (the user's roles; plural, project-agnostic). For ZITADEL the PS :aud is also the
// precondition for the roles claim to be emitted.
//   OIDC_PLATFORM_AUDIENCE = the Platform Service's ZITADEL project id (downstream RS) — required.
//   OIDC_APP_AUDIENCE      = this app's OWN ZITADEL project id — optional. Add it once the app's
//                            backend (or a service behind it) also validates the AT as a resource
//                            server, so aud = [app, platform-service] (trust-domain audience — see
//                            the "audience vs. actor" note in the knowledge skill). The PS still
//                            accepts it (its project stays in aud) and the PS user-plane authz is
//                            audience-strategy-agnostic. For a hop that crosses a trust boundary
//                            prefer RFC 8693 token exchange over a shared multi-aud token.
const audScopes = [
  `urn:zitadel:iam:org:project:id:${process.env.OIDC_PLATFORM_AUDIENCE}:aud`,
  ...(process.env.OIDC_APP_AUDIENCE
    ? [`urn:zitadel:iam:org:project:id:${process.env.OIDC_APP_AUDIENCE}:aud`]
    : []),
];
export const PLATFORM_OIDC_SCOPE = `openid profile email offline_access ${audScopes.join(' ')} urn:zitadel:iam:org:projects:roles`;

// In auth.ts, on the OIDC provider:
//   { id: 'zitadel', type: 'oidc', issuer: process.env.OIDC_ISSUER!, clientId: process.env.OIDC_CLIENT_ID!,
//     authorization: { params: { scope: PLATFORM_OIDC_SCOPE } } }   // public PKCE — no clientSecret
//   NextAuth({ ..., trustHost: true })

// ── 2. Refresh-token rotation helper (with concurrency de-dup) ───────────────────────
type RefreshResult = { access_token: string; expires_in: number; refresh_token?: string };

// ZITADEL ROTATES the refresh token: the first refresh_token grant invalidates the old token.
// So concurrent callers racing on the SAME token — parallel React Server Components / server
// actions in one navigation — would each POST it and all but the winner get HTTP 400. De-dup
// in-flight refreshes by refresh token: the first call owns the request, the rest await its
// promise; evict once settled so stale entries don't accumulate. (Module-scoped Map = per Node
// instance, which is the right scope: rotation conflicts happen within a single request burst,
// not across instances.) Without this the 400s surface as console errors on any page that fires
// several PS calls right as the token expires.
const refreshInFlight = new Map<string, Promise<RefreshResult>>();

export async function refreshZitadelToken(refreshToken: string): Promise<RefreshResult> {
  const existing = refreshInFlight.get(refreshToken);
  if (existing) {
    return existing;
  }
  const promise = (async () => {
    const res = await fetch(`${process.env.OIDC_ISSUER}/oauth/v2/token`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        grant_type: 'refresh_token',
        refresh_token: refreshToken,
        client_id: process.env.OIDC_CLIENT_ID!, // public PKCE client — no secret
        scope: PLATFORM_OIDC_SCOPE,
      }),
    });
    if (!res.ok) {
      throw new Error(`ZITADEL refresh_token grant ${res.status}`);
    }
    return res.json() as Promise<RefreshResult>;
  })();
  refreshInFlight.set(refreshToken, promise);
  // Each caller handles rejection via its own await/catch; this no-op handler only stops Node
  // from reporting the SHARED promise's rejection as unhandledRejection before they attach one.
  promise.catch(() => {});
  promise.finally(() => refreshInFlight.delete(refreshToken));
  return promise;
}

// ── 3. jwt callback additions (auth.config.ts) ───────────────────────────────────────
// On initial OIDC sign-in (account present) persist the tokens; on later calls, refresh
// shortly before expiry. Augment the JWT type (next-auth.d.ts) with:
//   access_token?: string; refresh_token?: string; expires_at?: number; error?: 'RefreshTokenError'
//
//   async jwt({ token, account /*, profile, user */ }) {
//     if (account && account.type !== 'credentials') {
//       token.access_token  = account.access_token;
//       token.refresh_token = account.refresh_token;
//       token.expires_at    = account.expires_at; // unix seconds
//     } else if (token.refresh_token && token.expires_at
//                // Once a refresh has failed, the token is dead at ZITADEL (rotation conflict or
//                // expired session) — stop retrying it on every request; the user must re-login.
//                && token.error !== 'RefreshTokenError'
//                && token.expires_at * 1000 - Date.now() < 60_000) {
//       try {
//         const r = await refreshZitadelToken(token.refresh_token);
//         token.access_token = r.access_token;
//         token.expires_at   = Math.floor(Date.now() / 1000) + r.expires_in;
//         if (r.refresh_token) token.refresh_token = r.refresh_token;
//         delete token.error;
//       } catch (e) { console.error('[auth] token refresh failed', e); token.error = 'RefreshTokenError'; }
//     }
//     return token;
//   },
//
// Callers should treat token.error === 'RefreshTokenError' as "re-authenticate": redirect to
// the sign-in page rather than letting a server action throw an unhandled error.

// ── 4. session callback: DO NOT expose the token to the client ───────────────────────
// Do not copy access_token/refresh_token into the session object. Read it server-side via
// getPlatformUserToken() (platform-token.ts) instead.

// ── 5. RP-initiated logout (end_session) ─────────────────────────────────────────────
// Clearing the NextAuth cookie alone leaves ZITADEL's SSO session alive — the next login then
// silently re-issues tokens with no credential prompt. Terminate BOTH: read the id_token (the
// end_session hint) BEFORE signOut() drops the cookie, clear the local session cookie, then
// redirect to ZITADEL's end_session endpoint. Route handler at app/api/auth/logout/route.ts:
//
//   import { cookies } from 'next/headers';
//   import { NextResponse } from 'next/server';
//   import { getToken } from 'next-auth/jwt';
//   import { signOut } from '@/auth';
//   import { getBaseUrl } from '@/utils/Helpers';   // your app's single canonical-origin helper
//
//   const SESSION_COOKIE_BASES = ['authjs.session-token', '__Secure-authjs.session-token'];
//
//   export async function GET() {
//     // Use the app's canonical PUBLIC origin — the ONE source of truth for every app URL
//     // (metadata, sitemap, links, this). Do NOT derive it from request.url (see caveats). The
//     // helper returns a slash-free origin, e.g. new URL(process.env.NEXT_PUBLIC_APP_URL).origin.
//     const appOrigin = getBaseUrl();
//
//     // Read the id_token FROM THE COOKIE, BEFORE signOut() deletes it — see gotcha (e).
//     const allCookies = (await cookies()).getAll();
//     const cookieHeader = allCookies.map(c => `${c.name}=${c.value}`).join('; ');
//     const jwt = await getToken({
//       req: { headers: new Headers({ cookie: cookieHeader }) },
//       secret: process.env.AUTH_SECRET ?? process.env.NEXTAUTH_SECRET!,
//       // Derive the __Secure- prefix from what the browser ACTUALLY sent — see gotcha (f).
//       secureCookie: allCookies.some(c => c.name.startsWith('__Secure-authjs.session-token')),
//     });
//     const idToken = jwt?.id_token as string | undefined;
//
//     await signOut({ redirect: false });   // queues the session-cookie deletion (see gotcha (g))
//
//     const url = new URL(`${process.env.OIDC_ISSUER}/oidc/v1/end_session`);
//     if (idToken) url.searchParams.set('id_token_hint', idToken);
//     url.searchParams.set('client_id', process.env.OIDC_CLIENT_ID!);   // fallback: mock login has no id_token
//     url.searchParams.set('post_logout_redirect_uri', appOrigin);
//
//     // NextResponse — NEVER a bare Response.redirect (gotcha (g)) — plus belt-and-braces
//     // clearing of every session cookie the browser actually sent, chunks included.
//     const response = NextResponse.redirect(url.toString());
//     for (const { name } of allCookies) {
//       if (SESSION_COOKIE_BASES.some(b => name === b || name.startsWith(`${b}.`))) {
//         response.cookies.set(name, '', { path: '/', maxAge: 0, secure: name.startsWith('__Secure-') });
//       }
//     }
//     return response;
//   }
//
// Trigger it with a FULL-PAGE navigation, NOT a client-side signOut()/<Link>: the browser must
// issue a real GET to /api/auth/logout and then follow the cross-origin redirect to ZITADEL.
//   onClick={() => { window.location.href = '/api/auth/logout'; }}
//
// Logout gotchas — every one of them fails SILENTLY: the redirect looks right, the user lands
// back on the app, and only the next "sign in" reveals that they were never logged out:
//   (a) post_logout_redirect_uri must be REGISTERED on the IdP client as an allowed
//       post-logout redirect URI, for EVERY environment (live/preview/local). An unregistered
//       URI → the IdP refuses the redirect back to the app. The match is EXACT (string compare,
//       unlike the looser callback redirect_uri matching): register the value WITHOUT a trailing
//       slash, because new URL(...).origin is always slash-free (https://app, not https://app/).
//       A registered https://app/ will NOT match the emitted https://app → silent logout fail.
//   (b) Do NOT build that URI from `new URL(request.url).origin`. NextAuth's /api/auth/* routes
//       are typically EXCLUDED from the host-normalizing middleware (the matcher skips api/auth),
//       so behind Cloud Foundry's Go Router request.url carries the internal :8080 port — the
//       emitted origin (https://app:8080) then matches no registered URI. Use the app's canonical
//       public-origin var via a shared helper instead; that also means only ONE origin per
//       environment needs registering, regardless of which host (apex/www) the user signed in on.
//   (c) Pick the RIGHT origin var. The app's canonical public URL is conventionally a
//       NEXT_PUBLIC_*_URL (NEXT_PUBLIC_APP_URL / NEXT_PUBLIC_SITE_URL) — the same value metadata,
//       sitemap and links use. Do NOT repurpose NEXTAUTH_URL/AUTH_URL: it's auth-specific and, with
//       trustHost, mostly optional in Auth.js v5. BUT NEXT_PUBLIC_* is INLINED AT BUILD TIME — it
//       must be set in the BUILD step (CI), not just the runtime manifest/env, or it's undefined
//       server-side and the origin silently falls back (e.g. localhost). On a non-Vercel host
//       (Cloud Foundry, Docker, …) where the build runs in CI, set it per environment there.
//   (d) Read it via process.env / the helper, NOT a whole-schema env validator (e.g.
//       @t3-oss/env-nextjs). Such wrappers validate the ENTIRE env on module import; if this route
//       is the only runtime consumer, that validation runs here for the first time and 500s the
//       logout ("Invalid environment variables") whenever any unrelated required var is missing.
//   (e) The id_token_hint must actually be POPULATED. Without it ZITADEL keeps the SSO session
//       (or wants a confirmation that never happens in a redirect flow). It breaks in two places:
//       the id_token is not persisted at all (see §3 — NextAuth drops it unless the jwt callback
//       does token.id_token = account.id_token), or it is read AFTER signOut(), which has already
//       deleted the cookie, so getToken() returns null and the hint is silently omitted.
//   (f) secureCookie must be DERIVED FROM THE REQUEST, not guessed from an env var. Auth.js
//       prefixes the session cookie with __Secure- on https, and getToken() only finds it when
//       told so. Do NOT use `(process.env.NEXTAUTH_URL ?? '').startsWith('https://')`: Auth.js v5
//       reads AUTH_URL / trustHost / X-Forwarded-*, so NEXTAUTH_URL is frequently unset or
//       divergent behind a TLS-terminating proxy (Cloud Foundry's Go Router) → wrong cookie name
//       → id_token undefined → no hint → silent re-login. Sniff the prefix off the cookies the
//       browser sent; that is env-independent and also covers Auth.js CHUNKED cookies (large
//       tokens are split into `<name>.0`, `<name>.1`, …), which a fixed base-name check misses.
//   (g) The handler must return a NextResponse, not a hand-built Response.redirect(). In an App
//       Router route handler the cookie mutations signOut() queues via next/headers are flushed
//       ONLY onto a NextResponse; on a bare Response the Set-Cookie headers are dropped, the
//       session cookie survives, and the user stays logged in even though ZITADEL's SSO session
//       was terminated. Clear the session cookies explicitly on the response as well — matching
//       `secure` to the `__Secure-` prefix, because a browser REJECTS a Set-Cookie that clears a
//       __Secure- cookie without the Secure attribute, so the cookie would quietly survive.

// ── 6. Stale-session invalidation (app/api/auth/stale-session/route.ts) ──────────────
// The SIBLING of §5, and you need BOTH. §5 is the sign-out the USER asks for: it must end the
// IdP SSO session, or the next login is waved through silently. THIS route is the sign-out the
// APP performs on a session it has just proven broken — the cached tenant_id points at a row that
// no longer exists (dev DB reset under a live cookie; a deleted tenant), a dead refresh, any
// "this session cannot be served" branch. Here the IdP session is NOT the thing that is wrong.
//
//   export async function GET() {
//     const signInUrl = new URL('/de/sign-in', getBaseUrl());   // your app's sign-in path
//     const allCookies = (await cookies()).getAll();
//
//     await signOut({ redirect: false });        // local cookie deletion only — no end_session
//
//     const response = NextResponse.redirect(signInUrl);        // NOT Response.redirect — gotcha (g)
//     for (const { name } of allCookies) {
//       if (SESSION_COOKIE_BASES.some(b => name === b || name.startsWith(`${b}.`))) {
//         response.cookies.set(name, '', { path: '/', maxAge: 0, secure: name.startsWith('__Secure-') });
//       }
//     }
//     return response;
//   }
//
// WHY NOT just redirect to /api/auth/logout — it is right there and it clears more:
//   (a) It destroys something valuable for nothing. The identity is fine; only app-side state
//       vanished. A fresh authorize over the surviving SSO session re-resolves the user against the
//       CURRENT database and lands them on org selection or their real tenant — silently, no
//       credential prompt. end_session throws that away and makes the user type a password to
//       recover from a bug that was never theirs.
//   (b) It can fail outright, and worse than the original error. After a local environment reset
//       (the DB *and* ZITADEL), the id_token was signed by a WebKey ZITADEL no longer holds, so it
//       REJECTS the id_token_hint — observed as `Errors.WebKey.NotFound` — and renders its own error
//       page. The user is now stranded OUTSIDE the app, which is a worse dead end than the P2025
//       crash being fixed. Omitting the hint is no escape either: that lands on ZITADEL's account
//       picker ("No accounts found") instead of honouring post_logout_redirect_uri — gotcha (e).
//   (c) It has no id_token to read anyway on the exact sessions that need this route most.
// Note what this route does NOT need as a result: no getToken(), no id_token, no secureCookie
// derivation, no post_logout_redirect_uri registration — gotchas (a)–(f) all fall away. Only (g)
// still applies, which is why the cookie-clearing block is shared verbatim with §5.
//
// The inverse mistake is just as real: do NOT use this route for the user-facing logout, and do
// NOT use it as the exit from an invite-only / onboarding notice. There the user must come back as
// a DIFFERENT subject, and a live SSO session returns the SAME one without prompting — that case
// genuinely needs §5. (curaibo #140 / MR !122; the invite-only case is #138.)
