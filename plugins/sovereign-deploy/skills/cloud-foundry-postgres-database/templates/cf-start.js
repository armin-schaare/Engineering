'use strict';

// CF application entry point.
//
// Reads VCAP_SERVICES to extract database credentials from the bound CUPS, runs
// pending migrations (scripts/cf-migrate.js, using the migrator CUPS), then hands
// off to the real Next.js server.
//
// Convention — identifies services by name suffix:
//   *-db-operator → DATABASE_URL           (used by the running app: DML only)
//   *-db-migrator → MIGRATOR_DATABASE_URL  (used by cf-migrate.js: DDL)
//
// Why migrate here and not via a pre-start `cf run-task`:
// `cf push --no-start` does NOT stage a droplet, so a run-task before `cf start`
// has no droplet — or a STALE one from a prior deploy — to run against
// ("App is not staged", or migrations silently run old code). `cf start` stages
// the freshly-uploaded package, so migrating from the start command guarantees the
// new code + new migrations run against the new droplet before serving traffic.
//
// Usage in manifest.yml:
//   command: node scripts/cf-start.js
//
// Credential rotation (no CI pipeline needed):
//   cf update-user-provided-service <space>-db-operator -p '{"uri":"..."}'
//   cf restart <app>   # restage only if the build reads the credentials

const { execFileSync } = require('node:child_process');

const vcap = JSON.parse(process.env.VCAP_SERVICES || '{}');
const ups  = vcap['user-provided'] || [];

const operatorSvc = ups.find(s => s.name.endsWith('-db-operator'));
const migratorSvc = ups.find(s => s.name.endsWith('-db-migrator'));

if (!operatorSvc) {
  const bound = ups.map(s => s.name).join(', ') || '(none)';
  console.error(
    'ERROR: No user-provided service ending in "-db-operator" is bound to this app.\n' +
    `Bound user-provided services: ${bound}\n` +
    'Bind the operator service and restart:\n' +
    '  cf bind-service <app> <space>-db-operator\n' +
    '  cf restart <app>'
  );
  process.exit(1);
}

if (!operatorSvc.credentials || !operatorSvc.credentials.uri) {
  console.error(
    `ERROR: CUPS '${operatorSvc.name}' is bound but has no 'uri' credential.\n` +
    'Update it with: cf update-user-provided-service <name> -p \'{"uri":"postgresql://..."}\''
  );
  process.exit(1);
}

// Pin sslmode=require/prefer/verify-ca -> verify-full for the Node/node-postgres consumers.
// node-postgres treats those as aliases for verify-full today (identical behavior), but a future
// major (pg v9) will adopt weaker libpq semantics (require = no cert/hostname verification).
// Explicit verify-full keeps today's verifying behavior, prevents a silent downgrade on upgrade,
// and silences the pg-connection-string deprecation warning. The CUPS keep sslmode=require
// (libpq-safe for the psql-based setup script); the Node runtime pins verify-full here.
const pinVerifyFull = uri =>
  typeof uri === 'string' ? uri.replace(/([?&]sslmode=)(require|prefer|verify-ca)(?=&|$)/i, '$1verify-full') : uri;

process.env.DATABASE_URL = pinVerifyFull(operatorSvc.credentials.uri);

if (migratorSvc && migratorSvc.credentials && migratorSvc.credentials.uri) {
  process.env.MIGRATOR_DATABASE_URL = pinVerifyFull(migratorSvc.credentials.uri);
} else {
  console.log(
    'INFO: No "-db-migrator" service bound — migrations will fall back to the ' +
    'operator connection (DDL may be denied). Bind the migrator CUPS for DDL.'
  );
}

// Entry-aware: one script serves every process type. Defaults to the Next.js
// standalone server, so the single-process manifest `command: node
// scripts/cf-start.js` keeps working unchanged. A multi-process manifest passes
// the entry explicitly, e.g. `node scripts/cf-start.js worker/index.js`.
// Path is relative to this file (scripts/ → ../<entry>).
const entry = process.argv[2] || 'server.js';
const isWeb = /(?:^|\/)server\.js$/.test(entry);

// Run migrations against the freshly-staged droplet BEFORE serving — but only in
// the web process (the single migrator; other processes must not race it).
// cf-migrate.js resolves the migrator CUPS itself, applies migrations and re-grants
// the operator. A failure throws → the app does NOT start (no serving against a
// stale schema).
if (isWeb) {
  console.log('[cf-start] Running database migrations (scripts/cf-migrate.js)...');
  execFileSync('node', ['scripts/cf-migrate.js'], { stdio: 'inherit' });
  console.log('[cf-start] Migrations complete.');
}

require(`../${entry}`);
