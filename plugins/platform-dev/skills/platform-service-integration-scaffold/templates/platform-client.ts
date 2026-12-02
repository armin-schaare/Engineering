// platform-client.ts — SERVER-ONLY. Thin facade over @itemis-solutions/platform-client-sdk.
//
// Purpose: decouple app code from generated SDK method names, unwrap the `{ data }` envelope,
// translate ResponseError → a typed app error (keeping the status code), and provide a single
// place to short-circuit to a local-dev mock. The SDK auth/base come from the shared
// Configuration exported by ./platform-token (user-token-first; see that file).
//
// Adapt the methods below to the operations YOUR app actually calls — the two shown are
// illustrative. Keep the unwrap/error/mock scaffolding. on-behalf is intentionally absent:
// user-context calls run as the user (B1). User-less reads go through a separate client built
// on serviceConfiguration() (platform-service-token.ts), never through this facade's config.

import 'server-only';

import { OrganizationsApi, ResponseError, UsersApi } from '@itemis-solutions/platform-client-sdk';
import type { OrganizationResponse, UserResponse } from '@itemis-solutions/platform-client-sdk';

import { platformConfig } from './platform-token';

// One instance per API class, all sharing the single Configuration. (The typescript-fetch
// generator replaced the old static `XService.method()` namespaces with these classes.)
const usersApi = new UsersApi(platformConfig);
const organizationsApi = new OrganizationsApi(platformConfig);

export type { OrganizationResponse, UserResponse };

/** Identity of the acting user. In prod it's derived from the forwarded token; the hint is
 *  used only by the local-dev mock below. Drop it if you don't keep a mock. */
export type Actor = { subjectId: string; email: string; name: string };

export class PlatformServiceError extends Error {
  constructor(message: string, public readonly statusCode?: number) {
    super(message);
    this.name = 'PlatformServiceError';
  }
}

// Unwrap the `{ data }` envelope and map ResponseError (status preserved, e.g. 409, or 404 vs
// 410 on invitations). typescript-fetch throws with the raw, UNREAD Response — reading its body
// consumes it, so clone first and fall back to statusText for a non-JSON body.
async function responseMessage(response: Response): Promise<string> {
  try {
    const body = (await response.clone().json()) as { message?: string } | undefined;
    if (body?.message) {
      return body.message;
    }
  } catch {
    // non-JSON body → statusText
  }
  return response.statusText;
}

async function unwrap<T>(p: PromiseLike<{ data: T }>): Promise<T> {
  try {
    return (await p).data;
  } catch (err) {
    if (err instanceof ResponseError) {
      const status = err.response.status;
      throw new PlatformServiceError(
        `Platform Service ${status}: ${await responseMessage(err.response)}`,
        status,
      );
    }
    throw err;
  }
}

// Optional local-dev mock: active only when the app runs without a real IdP token (so the
// SDK/token resolver is never hit). Delete this block if you don't need offline dev.
function isMockMode(): boolean {
  return process.env.AUTH_LOCAL_MOCK === 'true' || process.env.PLATFORM_MOCK === 'true';
}
// ...keep your mock store on globalThis here if used...

// ── Example facade methods — replace with the ops your app needs ─────────────────────

export const UsersService = {
  /** Current user (PS derives identity from the forwarded token). */
  async getCurrentUser(_actor: Actor): Promise<UserResponse> {
    if (isMockMode()) {
      /* return a mock user keyed by _actor.subjectId */ throw new Error('mock not implemented');
    }
    return unwrap(usersApi.getCurrentUser({}));
  },
};

export const OrganizationsService = {
  /**
   * Create an organization (B1). The calling user becomes a member on `roleFqn` — pass the app's
   * admin role if the app owns its roles; without it the PS assigns the built-in `owner`, and
   * switching roles afterwards is refused from PS 1.8.0 on. From PS 1.10.0 the role must hold
   * `pltf:organizations:delete` (else 400 CREATOR_ROLE_GRANTS_NO_OWNERSHIP, nothing created).
   * `serviceAccountSubjectId` (the service identity's token `sub`) grants that identity the
   * `service` role in the same transaction, or `serviceAccountRoleFqn` (PS >= 1.10.0) instead.
   * Both need PS >= 1.7.0; an older PS ignores them.
   */
  async createOrganization(params: {
    requestBody: {
      name: string;
      slug: string;
      roleFqn?: string;
      serviceAccountSubjectId?: string;
      serviceAccountRoleFqn?: string;
    };
    actor: Actor;
  }): Promise<OrganizationResponse> {
    if (isMockMode()) {
      /* create + return a mock org, add params.actor on requestBody.roleFqn ?? 'owner' */ throw new Error('mock not implemented');
    }
    return unwrap(organizationsApi.createOrganization({ createOrganizationRequest: params.requestBody }));
  },
};

// ── If your app manages invitations, note two contract points (knowledge base § Invitations):
// `createInvitation` returns a MemberResponse — persist `member_id` (name the column
// `platform_member_id`), NOT `identifier` (that's the invitee's email). The invitation id reaches
// only the invitee (via `getInvitations`), so revoke/renew are keyed on
// `{ memberId, organizationId }`, while accept/reject take the id the invitee's claim page reads
// from `getInvitations`. `app_url` is the claim page with a literal `{orgslug}` (PS >= 1.8.0).
// Any local join on the accept path must use the member_id — after login `getCurrentUser().id` IS it.
