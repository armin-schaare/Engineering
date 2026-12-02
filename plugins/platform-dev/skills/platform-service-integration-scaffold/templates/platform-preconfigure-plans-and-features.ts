// platform-preconfigure-plans-and-features.ts — OPS / DEPLOY STEP. Never imported by the app runtime.
//
// Defines which FEATURES the app offers and which PLANS bundle them, and writes those
// definitions onto a Platform Service instance through its /preconfiguration endpoints.
// Subscriptions (which organization uses which plan) are NOT created here. Neither are they
// changed: that is `updateSubscription` (PS >= 1.8.0) in the subscription provisioning process.
//
// It works as a declarative sync: the desired features and plans are declared below, each run
// brings the instance in line with them, and a re-run changes nothing. That replaces the
// imperative "timestamped migration + version marker" pattern, which cannot be re-run after a
// partial failure: the preconfiguration POSTs are create-only and answer 409 for an FQN that
// already exists.
//
// Rules this file encodes (knowledge base § Subscriptions):
//   - FQNs follow the naming conventions (§ Naming plan and feature FQNs) and are validated
//     against the app's namespace before anything is written. An FQN cannot be renamed, so a
//     typo is permanent.
//   - Features before plans: a plan naming an unknown feature is 406 INVALID_FEATURE_SET.
//   - POST, and on 409 PATCH. The PATCH of a plan REPLACES its feature set for every
//     organization subscribed to it, at once, so the script prints the diff and refuses to REMOVE
//     features unless --allow-feature-removal is passed.
//   - Never delete a plan. deletePreconfiguredPlan cascade-deletes every subscription to it, and
//     every seat assignment. A plan missing from DESIRED_PLANS is reported, not removed; retire it
//     by hand after moving its subscribers.
//   - A plan's `description` is the customer-facing sentence an upgrade prompt or pricing page
//     shows (PS >= 1.10.0 and SDK >= 1.10.0; an older SDK has no such field — drop it there).
//   - The app's subscription provisioning identity (B2-service) owns the namespace, which is what
//     lets it create, change and remove the subscriptions to these plans in every organization
//     (PS >= 1.10.0, platform-service#284). The owner list is desired state like the plans: pass
//     the stage's subject ids and the script registers them when they differ. The PUT REPLACES the
//     whole list, so pass every owner. An identity can be registered only once it has
//     authenticated (404 NO_SUCH_SERVICE_ACCOUNT before); pass nothing to leave the list alone.
//
// Auth: ADMIN plane (platform/admin). Build `config` with adminConfiguration() from
// platform-admin-token.ts and supply PLATFORM_ADMIN_KEY_JSON for this run only. Never put it in
// the app or worker environment.
//
// Wire it into a real deploy step (knowledge base § Preconfiguration is a deploy step). A script
// that runs nowhere preconfigures nothing, and a fail-closed feature access check then denies
// everyone without any error. Exits non-zero on any failure; there is no "skipping" branch that
// exits 0.
//
// Usage: node platform-preconfigure-plans-and-features.js [--dry-run] [--allow-feature-removal]

import {
  type Configuration,
  FeaturesApi,
  type PlanResponse,
  PlansApi,
  ResponseError,
  SubscriptionsApi,
} from '@itemis-solutions/platform-client-sdk';

// ── Desired features and plans — adapt ─────────────────────────────────────────────────────
// Namespace = the app's short product name, the same one its permissions and roles use.
// FQN: `<namespace>:<kebab-case-name>`, max 36 chars in total, immutable once created.
//   feature → what the member can DO   (myapp:export-models)
//   plan    → what the customer BUYS   (myapp:standard), no price/seat count/period/year in it
const NAMESPACE = 'myapp';

type FeatureSpec = { fqn: string; name: string; description: string };
type PlanSpec = { fqn: string; name: string; description: string; featureFqns: string[] };

export const DESIRED_FEATURES: FeatureSpec[] = [
  { fqn: 'myapp:read-models', name: 'Read models', description: 'Open and view stored models' },
  { fqn: 'myapp:export-models', name: 'Export models', description: 'Export models to files' },
];

export const DESIRED_PLANS: PlanSpec[] = [
  { fqn: 'myapp:free', name: 'Free', description: 'Look at models others share with you', featureFqns: ['myapp:read-models'] },
  {
    fqn: 'myapp:standard',
    name: 'Standard',
    description: 'Work with your models and take them anywhere',
    featureFqns: ['myapp:read-models', 'myapp:export-models'],
  },
];

// ── Sync ─────────────────────────────────────────────────────────────────────────────────────

const FQN = /^[a-z0-9-]+(:[a-z0-9-]+)*$/;

function validate(features: FeatureSpec[], plans: PlanSpec[]): void {
  const featureFqns = new Set(features.map((f) => f.fqn));
  const planFqns = new Set(plans.map((p) => p.fqn));
  for (const { fqn } of [...features, ...plans]) {
    // The namespace check is what catches a typo like `anaylze:` before it becomes permanent.
    if (!fqn.startsWith(`${NAMESPACE}:`)) throw new Error(`${fqn}: not in namespace '${NAMESPACE}'`);
    if (fqn.length > 36 || !FQN.test(fqn)) throw new Error(`${fqn}: not a valid FQN`);
    if (fqn.split(':').length !== 2) throw new Error(`${fqn}: use exactly <namespace>:<name>`);
    if (featureFqns.has(fqn) && planFqns.has(fqn)) throw new Error(`${fqn}: used for both a plan and a feature`);
  }
  for (const plan of plans) {
    for (const f of plan.featureFqns) {
      // Referencing a feature not declared here couples you to someone else's definitions.
      if (!featureFqns.has(f)) throw new Error(`${plan.fqn}: feature ${f} is not in DESIRED_FEATURES`);
    }
  }
}

const is409 = (err: unknown) => err instanceof ResponseError && err.response.status === 409;
const is404 = (err: unknown) => err instanceof ResponseError && err.response.status === 404;

export async function preconfigurePlansAndFeatures(
  config: Configuration,
  features = DESIRED_FEATURES,
  plans = DESIRED_PLANS,
  opts: { dryRun?: boolean; allowFeatureRemoval?: boolean; namespaceOwners?: string[] } = {},
): Promise<void> {
  validate(features, plans);
  const featuresApi = new FeaturesApi(config);
  const plansApi = new PlansApi(config);
  const log = (msg: string) => console.log(`${opts.dryRun ? '[dry-run] ' : ''}${msg}`);

  // 1. Features — create, or bring name/description up to date.
  for (const f of features) {
    if (opts.dryRun) {
      log(`feature ${f.fqn}: ensure`);
      continue;
    }
    try {
      await featuresApi.preconfigureFeature({ createFeatureRequest: f });
      log(`feature ${f.fqn}: created`);
    } catch (err) {
      if (!is409(err)) throw err;
      await featuresApi.updatePreconfiguredFeature({
        featureFqn: f.fqn,
        updateFeatureRequest: { name: f.name, description: f.description },
      });
      log(`feature ${f.fqn}: updated`);
    }
  }

  // 2. Plans — read the current state first, so the diff is visible before anything changes.
  //    A failed read is an error, never "no plans yet": that would turn an outage into a
  //    wave of POSTs.
  const current = new Map<string, PlanResponse>(
    (await plansApi.getPreconfiguredPlans()).data
      .filter((p) => p.fqn.startsWith(`${NAMESPACE}:`))
      .map((p) => [p.fqn, p]),
  );

  for (const p of plans) {
    const existing = current.get(p.fqn);
    if (!existing) {
      log(`plan ${p.fqn}: create with [${p.featureFqns.join(', ')}]`);
      if (!opts.dryRun) {
        try {
          await plansApi.preconfigurePlan({ createPlanRequest: p });
        } catch (err) {
          // A concurrent run created it between our read and this write — fall through to PATCH.
          if (!is409(err)) throw err;
          await plansApi.updatePreconfiguredPlan({
            planFqn: p.fqn,
            updatePlanRequest: { name: p.name, description: p.description, featureFqns: p.featureFqns },
          });
        }
      }
      continue;
    }

    const added = p.featureFqns.filter((f) => !existing.featureFqns.includes(f));
    const removed = existing.featureFqns.filter((f) => !p.featureFqns.includes(f));
    if (
      added.length === 0 &&
      removed.length === 0 &&
      existing.name === p.name &&
      existing.description === p.description
    ) {
      log(`plan ${p.fqn}: unchanged`);
      continue;
    }
    log(`plan ${p.fqn}: +[${added.join(', ')}] -[${removed.join(', ')}]`);
    if (removed.length > 0 && !opts.allowFeatureRemoval) {
      // Removing a feature takes it away from EVERY organization subscribed to this plan, at once.
      throw new Error(
        `plan ${p.fqn} would lose [${removed.join(', ')}] for all its subscribers; ` +
          're-run with --allow-feature-removal once that is intended and announced',
      );
    }
    if (!opts.dryRun) {
      await plansApi.updatePreconfiguredPlan({
        planFqn: p.fqn,
        updatePlanRequest: { name: p.name, description: p.description, featureFqns: p.featureFqns },
      });
    }
  }

  // 3. Plans no longer desired — report only. Deleting would cascade to subscriptions + seats.
  const wanted = new Set(plans.map((p) => p.fqn));
  for (const fqn of current.keys()) {
    if (!wanted.has(fqn)) {
      console.warn(`plan ${fqn}: not in DESIRED_PLANS — left in place (retire it by hand, see header)`);
    }
  }
  // Features no longer desired are likewise left alone: deleting one silently removes it from
  // every plan, including plans whose subscribers have not been moved yet.

  // 4. Namespace owners — the service accounts that provision subscriptions to these plans.
  //    Last, so a not-yet-authenticated identity does not hold up the plans.
  if (opts.namespaceOwners) await syncNamespaceOwners(new SubscriptionsApi(config), opts.namespaceOwners, log, opts.dryRun);
}

async function syncNamespaceOwners(
  api: SubscriptionsApi,
  wanted: string[],
  log: (msg: string) => void,
  dryRun?: boolean,
): Promise<void> {
  const current = (await api.getNamespaceOwners({ namespace: NAMESPACE })).data.serviceAccountSubjectIds;
  const same = current.length === wanted.length && wanted.every((id) => current.includes(id));
  if (same) {
    log(`namespace ${NAMESPACE} owners: unchanged`);
    return;
  }
  log(`namespace ${NAMESPACE} owners: [${current.join(', ')}] -> [${wanted.join(', ')}]`);
  if (dryRun) return;
  try {
    await api.registerNamespaceOwners({
      namespace: NAMESPACE,
      // The request field is a Set (`uniqueItems` in the spec); the response's is still an array
      // until platform-service#296 makes it a Set too — then compare the two sets directly.
      registerNamespaceOwnersRequest: { serviceAccountSubjectIds: new Set(wanted) },
    });
  } catch (err) {
    if (!is404(err)) throw err;
    throw new Error(
      `namespace ${NAMESPACE}: a subject id names no service account yet — ` +
        'the identity must authenticate against this instance once before it can be registered',
    );
  }
}

// ── Entry point ──────────────────────────────────────────────────────────────────────────────
// The ADMIN-identity Configuration comes from platform-admin-token.ts. PLATFORM_URL here is the
// instance's public route — an ops script runs from CI or a workstation, not the app container:
//
//   import { adminConfiguration } from './platform-admin-token';
//   const args = new Set(process.argv.slice(2));
//   // Per stage, comma-separated `sub` values of the provisioning identities; unset = leave alone.
//   const owners = process.env.PLATFORM_NAMESPACE_OWNER_SUBJECT_IDS;
//   preconfigurePlansAndFeatures(adminConfiguration(process.env.PLATFORM_URL!), DESIRED_FEATURES, DESIRED_PLANS, {
//     dryRun: args.has('--dry-run'),
//     allowFeatureRemoval: args.has('--allow-feature-removal'),
//     namespaceOwners: owners === undefined ? undefined : owners.split(',').map((s) => s.trim()).filter(Boolean),
//   }).catch((err) => {
//     // Log status + message only: an SDK error object can carry request details.
//     const status = err instanceof ResponseError ? ` (HTTP ${err.response.status})` : '';
//     console.error(`preconfiguring plans and features failed${status}: ${err.message}`);
//     process.exit(1);
//   });
