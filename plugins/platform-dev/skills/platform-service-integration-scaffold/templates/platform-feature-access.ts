// platform-feature-access.ts — SERVER-ONLY. Answers "which features may THIS member use in THIS
// organization?" from the Platform Service. Also exports the subscription/membership helpers that
// platform-seat-assignments.ts builds on.
//
// Runs as the LOGGED-IN USER (B1, via ./platform-token): the PS answers for the member the token
// belongs to. Reading seats (bridge only) needs `pltf:organizations:list-members` in the
// organization (built-in member and up); if your app owns its organization roles, put that FQN
// into them. The least-privilege `service` role does not hold it.
//
// The PS is the feature access check: `getAvailableFeaturesWithDetails` counts only subscriptions
// that have not expired (platform-service#281) and, under a seat limit, only plans in which the
// member holds a seat that has not expired (platform-service#283). Both ship with PS 1.10.0, so
// until every stage runs 1.10.0 or later, this file composes the same answer itself — the BRIDGE
// below, marked `PS-GAP` — and `PS_ENFORCES_FEATURE_ACCESS` picks the path. Once it is `true`
// everywhere, delete the bridge. Call it on the member's own token: a service identity gets the
// organization-level answer, seats not considered.
//
// `active` is the auto-renewal flag, not an access rule: a subscription with `active: false` keeps
// granting access until its `expirationDate`. Never filter on it.

import 'server-only';

import {
  FeaturesApi,
  MemberType,
  OrganizationsApi,
  PlansApi,
  ResponseError,
  type SeatAssignmentResponse,
  SubscriptionsApi,
  type SubscriptionResponse,
} from '@itemis-solutions/platform-client-sdk';

import { platformConfig } from './platform-token';

export const subscriptionsApi = new SubscriptionsApi(platformConfig);
const featuresApi = new FeaturesApi(platformConfig);
const plansApi = new PlansApi(platformConfig);
const organizationsApi = new OrganizationsApi(platformConfig);

/**
 * `true` once every stage runs PS 1.10.0 or later (platform-service#281 and #283). Then the PS
 * answers the whole question and the bridge below can be deleted.
 */
export const PS_ENFORCES_FEATURE_ACCESS = false;

/** Product decision the PS leaves open: may a pending invitee (MemberType.Invitation) hold a seat? */
export const PENDING_INVITEES_MAY_HOLD_SEATS = false;

export class SubscriptionError extends Error {
  constructor(
    message: string,
    public readonly code:
      | 'SEAT_LIMIT_REACHED'
      | 'NOT_A_MEMBER'
      | 'NOT_A_PERSON'
      | 'NO_VALID_SUBSCRIPTION'
      | 'PLATFORM_UNAVAILABLE',
  ) {
    super(message);
    this.name = 'SubscriptionError';
  }
}

export const isStatus = (err: unknown, status: number) =>
  err instanceof ResponseError && err.response.status === status;

/**
 * Fail closed: an outage means "no access right now", never "allowed" and never "not subscribed".
 * A 4xx is a contract answer (e.g. 403 ORGANIZATION_PERMISSION_DENIED) and is rethrown unchanged,
 * so the caller can map it to its own error type.
 */
export function rethrow(err: unknown): never {
  if (err instanceof SubscriptionError) throw err;
  if (err instanceof ResponseError && err.response.status < 500) throw err;
  const status = err instanceof ResponseError ? ` (HTTP ${err.response.status})` : '';
  throw new SubscriptionError(`Platform Service unavailable${status}`, 'PLATFORM_UNAVAILABLE');
}

// ── Validity ────────────────────────────────────────────────────────────────────────────────
// Timestamps are UTC (RFC 3339); `new Date()` parses them as such.
const notExpired = (iso: string | null | undefined, now: Date) => iso == null || new Date(iso) > now;

/**
 * A subscription grants access until its expirationDate, whether or not it renews (`active`).
 * Seat assignment uses this too: an owner may still hand out seats of a cancelled subscription
 * until it expires.
 */
export const isValidSubscription = (s: SubscriptionResponse, now = new Date()) =>
  notExpired(s.expirationDate, now);
const isValidSeat = (seat: SeatAssignmentResponse, now = new Date()) => notExpired(seat.expirationDate, now);

/** The member if they currently belong to the organization (per the invitee decision), else null. */
export async function currentMember(organizationId: string, memberId: string) {
  try {
    const m = (await organizationsApi.getOrganizationMember({ organizationIdOrSlug: organizationId, memberId })).data;
    if (m.type === MemberType.User) return m;
    return m.type === MemberType.Invitation && PENDING_INVITEES_MAY_HOLD_SEATS ? m : null;
  } catch (err) {
    if (isStatus(err, 404)) return null;
    throw err;
  }
}

async function seatOf(organizationId: string, planFqn: string, memberId: string) {
  try {
    return (await subscriptionsApi.getSeatAssignment({ organizationId, planFqn, memberId })).data;
  } catch (err) {
    if (isStatus(err, 404)) return null; // no seat (or no subscription) — a real "no"
    throw err;
  }
}

/**
 * The feature FQNs this member may use in this organization.
 * Call it once per session and cache the result next to app_role (knowledge base § Checking
 * feature access at runtime); don't call it per request.
 */
export async function getAccessibleFeatures(organizationId: string, memberId: string): Promise<Set<string>> {
  try {
    if (PS_ENFORCES_FEATURE_ACCESS) {
      const features = (await featuresApi.getAvailableFeaturesWithDetails({ organizationId })).data;
      return new Set(features.map((f) => f.fqn));
    }
    return await bridgedAccessibleFeatures(organizationId, memberId);
  } catch (err) {
    rethrow(err);
  }
}

// ── BRIDGE for PS below 1.10.0 (platform-service#281, #283) — delete with PS_ENFORCES_FEATURE_ACCESS ──
// PS-GAP: through 1.9.0 the PS lists every subscribed plan for every member, expired or not, seat
// or no seat.
async function bridgedAccessibleFeatures(organizationId: string, memberId: string): Promise<Set<string>> {
  const now = new Date();
  const subscriptions = (await subscriptionsApi.getSubscriptions({ organizationId })).data.filter((s) =>
    isValidSubscription(s, now),
  );
  if (subscriptions.length === 0) return new Set();

  // plan → features comes from the PS. Never keep a copy of this mapping in the app.
  const plans = new Map(
    (await plansApi.getAvailablePlansWithDetails({ organizationId })).data.map((p) => [p.fqn, p.featureFqns]),
  );

  // `numSeats: null` grants every member; a seat limit grants only valid seats of this member.
  const seats = await Promise.all(
    subscriptions.map((s) => (s.numSeats == null ? null : seatOf(organizationId, s.planFqn, memberId))),
  );

  // PS-GAP: seats survive the member leaving the organization — confirm membership as well.
  if (seats.some(Boolean) && !(await currentMember(organizationId, memberId))) return new Set();

  const features = new Set<string>();
  subscriptions.forEach((s, i) => {
    const seat = seats[i];
    const granted = s.numSeats == null || (seat != null && isValidSeat(seat, now));
    if (granted) plans.get(s.planFqn)?.forEach((f) => features.add(f));
  });
  return features;
}
