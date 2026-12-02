import type { Locator, Page, Request } from '@playwright/test';
import { expect } from '@playwright/test';

// ─────────────────────────────────────────────────────────────────────────────
// Reusable driver for the REAL ZITADEL Login-v2 OIDC flow — the IdP-level half
// of the Phase 3 "full" integration tests (platform-service-integration-planning
// skill, §3). App-agnostic: it drives the login UI up to landing back on the app
// origin and leaves the per-persona assertions to the caller.
//
// Extracted from curaibo MR !70, hardened in !100 (tests/e2e/full/helpers.ts). Adapt
// the two CONFIG values below to your app; the ZITADEL testids are IdP-level and portable.
//
// These back tests that run ONLY in a "FULL" mode against the compose auth stack
// (real ZITADEL, not the mock webServer) — e.g. gate them in playwright.config.ts
// so the default suite ignores `tests/e2e/full/**` unless E2E_FULL=true. Bring the
// stack up ONCE (see docker-compose.platform-service.yml, APP_ENV_FILE) and reuse
// it; let the test runner start only the app (webServer + reuseExistingServer).
// ─────────────────────────────────────────────────────────────────────────────

// ── CONFIG (adapt to your app) ───────────────────────────────────────────────
/** ZITADEL proxy host — the login UI runs behind Traefik on this origin (see the compose template). */
export const ZITADEL_HOST = 'zitadel.localtest.me';

/** Accessible name of the "sign in with your org account" button on YOUR app's sign-in page. */
const ZITADEL_LOGIN_BUTTON = process.env.ZITADEL_LOGIN_BUTTON ?? 'Sign in with your organization';

/**
 * Path of your app's sign-in page (localized apps: include the locale prefix, e.g. /de/sign-in).
 *
 * If the page FORWARDS to the IdP on its own (the single-IdP pattern — see the knowledge skill,
 * § "The public entry points of an invite-only app must agree with it"), point this at the
 * product's escape hatch instead, e.g. `/de/sign-in?auto=false`. The helper needs the card to
 * render: it clicks a button, and the MissingCSRF retry below reloads this URL expecting the
 * button back in its initial state. Cover the forward itself in its own test.
 */
const SIGN_IN_PATH = process.env.SIGN_IN_PATH ?? '/sign-in';

/** Shared seed password for the ZITADEL seed users (docker/zitadel/seed.sh). */
export const SEED_PASSWORD = process.env.ZITADEL_SEED_PASSWORD ?? 'Test123!';

/**
 * Drive the app sign-in page through the real ZITADEL login UI for the given seed
 * user, up to (but NOT asserting) the post-login destination. Leaves the browser
 * back on the app origin, off the sign-in page. The caller decides what the
 * authenticated destination should be (onboarding / wizard / dashboard /
 * invite-only notice), keeping this helper reusable across personas.
 */
export async function signInThroughZitadel(
  page: Page,
  user: { login: string; email?: string },
  password: string = SEED_PASSWORD,
): Promise<void> {
  // ── 1) Start on the app sign-in page ────────────────────────────────────────
  await page.goto(SIGN_IN_PATH);

  // Guard: mock-mode stacks (AUTH_LOCAL_MOCK=true) hide the ZITADEL button. Fail
  // fast with a clear message instead of timing out on the ZITADEL URL.
  const zitadelButton = page.getByRole('button', { name: ZITADEL_LOGIN_BUTTON });

  await expect(
    zitadelButton,
    'ZITADEL login button missing — is the stack running with AUTH_LOCAL_MOCK=false (real IdP)?',
  ).toBeVisible();

  // ── 2) Redirect to the ZITADEL login UI ─────────────────────────────────────
  // Robust against the transient Auth.js v5 MissingCSRF race — see clickThroughToZitadel.
  await clickThroughToZitadel(page, zitadelButton, SIGN_IN_PATH);

  // ── 3) Login-name step (ZITADEL Login v2 testids — IdP-level, portable) ─────
  await fillAndSubmit(page, 'username-text-input', user.login);

  // ── 4) Password step ────────────────────────────────────────────────────────
  await fillAndSubmit(page, 'password-text-input', password);

  // ── 5) Back on the app (callback done, no longer on ZITADEL, not on sign-in) ─
  await page.waitForURL(
    url => url.hostname === 'localhost' && !url.pathname.includes('/sign-in'),
    { timeout: 60_000 },
  );

  // A failed login would throw us back onto the sign-in/error page.
  await expect(page).not.toHaveURL(/\/sign-in/);
}

/**
 * Fill one field of the ZITADEL Login v2 UI and submit it.
 *
 * Deliberately not a plain `fill()` + `click()`: the login UI hydrates AFTER its first paint and
 * resets the field's value while doing so, leaving the submit button disabled forever. Refill
 * until the button actually enables — that is the observable signal that React has taken the
 * value. Without this, roughly one login in three hangs for the full test timeout, which reads
 * like a broken IdP rather than a race. (curaibo #138.)
 */
async function fillAndSubmit(page: Page, testId: string, value: string): Promise<void> {
  const input = page.getByTestId(testId);

  await expect(input).toBeVisible({ timeout: 30_000 });

  const submit = page.getByTestId('submit-button');

  await expect
    .poll(
      async () => {
        await input.fill(value);
        return submit.isEnabled();
      },
      { message: `ZITADEL never accepted the value for ${testId}`, timeout: 30_000, intervals: [300] },
    )
    .toBe(true);

  await submit.click();
}

/** OIDC authorize endpoint of the IdP — the handoff every sign-in/register CTA must reach.
 *  ZITADEL: /oauth/v2/authorize. Keycloak: /protocol/openid-connect/auth. Adapt per IdP. */
const AUTHORIZE_PATH = '/oauth/v2/authorize';

/**
 * Click a button that hands off to the IdP (the sign-in or register CTA) and return the
 * OIDC authorize request the browser sends. Use this instead of a bare
 * `button.click()` + `waitForURL(ZITADEL_HOST)` in EVERY test that starts a login.
 *
 * Auth.js v5 has a transient CSRF double-submit race: signIn() first GETs /api/auth/csrf
 * for the double-submit cookie and then immediately POSTs — occasionally the POST is
 * validated before the cookie settles, so Auth.js answers with /sign-in?error=MissingCSRF
 * instead of redirecting to the IdP. It is not a real auth failure (the product itself
 * renders a "try again" button) but it randomly reds the whole full-stack login suite. It
 * is retried here by reloading `reloadUrl` (fresh CSRF token/cookie) and clicking again. A
 * genuine failure (button gone, IdP down) still surfaces as a clear error once the
 * attempts are exhausted. `reloadUrl` is the sign-in URL reloaded between attempts and
 * must render `button` in its initial state — pass the sign-in URL *with* its query string
 * when the CTA only appears for certain entrypoints (e.g. a ?callbackUrl-gated register CTA).
 */
export async function clickThroughToZitadel(
  page: Page,
  button: Locator,
  reloadUrl: string = SIGN_IN_PATH,
  maxAttempts = 3,
): Promise<Request> {
  const isAuthorize = (req: Request): boolean => req.url().includes(AUTHORIZE_PATH);
  const isMissingCsrfNav = (req: Request): boolean => {
    if (!req.isNavigationRequest()) {
      return false;
    }
    try {
      return new URL(req.url()).searchParams.get('error') === 'MissingCSRF';
    } catch {
      return false;
    }
  };

  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    if (attempt > 1) {
      // Reload so signIn() fetches a fresh CSRF token/cookie. This ALSO restores the
      // pristine page: the error page relabels the button ("try again") and may drop
      // conditionally rendered CTAs, so the original locator would no longer match.
      await page.goto(reloadUrl);

      await expect(button).toBeVisible();
    }

    // Settle on the FIRST outcome the click produces — the OIDC authorize handoff (success)
    // or the MissingCSRF bounce (retry) — and detach the listener as soon as one fires, so no
    // waiter lingers into the next attempt or past the return. Arm BEFORE the click.
    const outcome = await new Promise<{ kind: 'authorize'; req: Request } | { kind: 'retry' }>(
      (resolve) => {
        const onRequest = (req: Request): void => {
          if (isAuthorize(req)) {
            finish({ kind: 'authorize', req });
          } else if (isMissingCsrfNav(req)) {
            finish({ kind: 'retry' });
          }
        };
        const timer = setTimeout(finish, 30_000, { kind: 'retry' });
        function finish(result: { kind: 'authorize'; req: Request } | { kind: 'retry' }): void {
          clearTimeout(timer);
          page.off('request', onRequest);
          resolve(result);
        }
        page.on('request', onRequest);
        // Click only after the listener is armed; a click failure surfaces via the exhausted-
        // attempts error below, not as an unhandled rejection here.
        void button.click().catch(() => {});
      },
    );

    if (outcome.kind === 'authorize') {
      return outcome.req;
    }
  }

  // Every attempt bounced with MissingCSRF (or stalled) — surface a clear, actionable error
  // instead of a bare navigation/timeout further up the stack.
  throw new Error(
    `IdP handoff never reached ${AUTHORIZE_PATH} after ${maxAttempts} attempts `
    + `(last URL: ${page.url()}). Transient Auth.js MissingCSRF race did not clear.`,
  );
}
