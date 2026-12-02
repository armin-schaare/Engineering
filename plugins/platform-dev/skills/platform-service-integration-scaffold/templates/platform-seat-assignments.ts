// platform-seat-assignments.ts — SERVER-ONLY. What an organization owner does with the seats of
// the organization's subscriptions: give a member a seat, take it away, move a member to another
// plan (upgrade/downgrade), and release all of a leaving member's seats.
//
// Runs as the LOGGED-IN OWNER (B1, via ./platform-token). Seat writes need
// `pltf:organizations:manage-members` in the organization (built-in owner and maintainer); if
// your app owns its organization roles, put that FQN into them.
//
// Creating or changing the subscriptions themselves (createSubscription/removeSubscription) is
// NOT here: it is the subscription provisioning process's sync from billing, on the app's service
// identity (knowledge base § Creating and changing subscriptions). The owner's renewal switch (`active`) is
// not a seat operation either (knowledge base § Switching renewal is owner work).
//
// Why this file does work the PS "should" do: as of PS 1.10.0 the PS neither enforces `numSeats`
// nor checks that a seat holder belongs to the organization, and keeps a member's seats after the
// member leaves (knowledge base § What the PS enforces). Each such gap is filled here and marked
// `PS-GAP`, so the checks can be deleted once platform-service#104 lands.

import 'server-only';

import { type SubscriptionResponse, UserKind } from '@itemis-solutions/platform-client-sdk';

import {
  currentMember,
  isStatus,
  isValidSubscription,
  rethrow,
  SubscriptionError,
  subscriptionsApi,
} from './platform-feature-access';

/**
 * Give a member a seat in the organization's subscription to `planFqn`.
 * PS-GAP: the PS checks neither the seat limit nor membership; both are checked here.
 * The count-then-assign is not atomic. Serialize per (organization, plan) if concurrent
 * owners are realistic for your product.
 */
export async function assignSeat(params: {
  organizationId: string;
  planFqn: string;
  memberId: string;
  /** Sent on every call: a PUT without it CLEARS an existing seat expiry. */
  expirationDate: string | null;
}): Promise<void> {
  const { organizationId, planFqn, memberId, expirationDate } = params;
  try {
    const member = await currentMember(organizationId, memberId);
    if (!member) throw new SubscriptionError('Not a member of this organization', 'NOT_A_MEMBER');
    if (member.kind !== UserKind.Human) throw new SubscriptionError('Only people can hold seats', 'NOT_A_PERSON');

    const subscription = (await subscriptionsApi.getSubscription({ organizationId, planFqn })).data;
    if (!isValidSubscription(subscription)) {
      throw new SubscriptionError(`No valid subscription to ${planFqn}`, 'NO_VALID_SUBSCRIPTION');
    }

    const seats = (await subscriptionsApi.getSeatAssignments({ organizationId, planFqn })).data;
    const alreadyHolds = seats.some((s) => s.memberId === memberId);
    // `null` = unlimited, and then every member has access without a seat (platform-service#283).
    // Since PS 1.8.0 a negative count is refused; rows stored earlier (older PS tests used -1)
    // count as zero seats here.
    const limit = subscription.numSeats == null ? Infinity : Math.max(subscription.numSeats, 0);
    if (!alreadyHolds && seats.length >= limit) {
      throw new SubscriptionError(`All ${limit} seats of ${planFqn} are assigned`, 'SEAT_LIMIT_REACHED');
    }

    await subscriptionsApi.updateSeatAssignment({
      organizationId,
      planFqn,
      memberId,
      updateSeatAssignmentRequest: { expirationDate }, // upsert
    });
  } catch (err) {
    if (isStatus(err, 404)) {
      throw new SubscriptionError(`No subscription to ${planFqn}`, 'NO_VALID_SUBSCRIPTION');
    }
    rethrow(err);
  }
}

/** Take a member's seat away. Idempotent: an absent seat is not an error. */
export async function revokeSeat(params: { organizationId: string; planFqn: string; memberId: string }): Promise<void> {
  try {
    await subscriptionsApi.removeSeatAssignment(params);
  } catch (err) {
    if (isStatus(err, 404)) return;
    rethrow(err);
  }
}

/**
 * Upgrade/downgrade: move a member from one subscription to another. Make before break: the
 * member is never without a seat mid-move. A failure between the two calls leaves a double
 * seat (harmless, repaired by the next move), never a member with no access.
 */
export async function moveSeat(params: {
  organizationId: string;
  memberId: string;
  fromPlanFqn: string;
  toPlanFqn: string;
  expirationDate: string | null;
}): Promise<void> {
  const { organizationId, memberId, fromPlanFqn, toPlanFqn, expirationDate } = params;
  await assignSeat({ organizationId, planFqn: toPlanFqn, memberId, expirationDate });
  await revokeSeat({ organizationId, planFqn: fromPlanFqn, memberId });
}

/**
 * PS-GAP: removing an organization membership does NOT release the member's seats.
 * Call this BEFORE removeOrganizationMember, in the same action, and let a failure abort it.
 */
export async function releaseAllSeats(organizationId: string, memberId: string): Promise<void> {
  let subscriptions: SubscriptionResponse[];
  try {
    // All subscriptions, including lapsed ones: a lapsed subscription can be renewed with its seats.
    subscriptions = (await subscriptionsApi.getSubscriptions({ organizationId })).data;
  } catch (err) {
    rethrow(err);
  }
  for (const s of subscriptions) {
    await revokeSeat({ organizationId, planFqn: s.planFqn, memberId });
  }
}

// Seat pickers: list members with getMembersOfOrganization and keep `type === MemberType.User`
// and `kind === UserKind.Human` — machine principals cannot hold seats (422 MEMBER_IS_NOT_HUMAN).
