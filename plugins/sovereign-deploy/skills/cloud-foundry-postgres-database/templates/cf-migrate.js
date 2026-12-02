'use strict';

// Runs Prisma migrations using the migrator user, then re-grants DML
// privileges to the operator user on any tables and sequences created
// by the migration.
//
// Why re-grant? The migrator user owns all schema objects it creates.
// The operator user's grants only cover objects that existed at grant
// time. Re-running the grants after every migration ensures the operator
// user always has access to the latest tables and sequences.
//
// Reads credentials from VCAP_SERVICES (user-provided services bound to
// the app), using the convention:
//   *-db-migrator → migrator connection string
//   *-db-operator → operator username (extracted for the re-grant only)
//
// CF tasks inherit VCAP_SERVICES from the app's service bindings, so no
// extra configuration is needed beyond binding the CUPS to the app.

const { execSync } = require('child_process');
const fs = require('fs');

// Exit early when no migration directories exist yet. prisma migrate deploy
// connects to the database even with nothing to apply — skipping avoids any
// Prisma invocation before the first migration is created.
// CF tasks always run from the app root, so 'prisma/migrations' is correct.
if (
  !fs.existsSync('prisma/migrations') ||
  !fs.readdirSync('prisma/migrations').some(e => fs.statSync(`prisma/migrations/${e}`).isDirectory())
) {
  console.log('No Prisma migrations found — skipping.');
  process.exit(0);
}

// ── Extract credentials from VCAP_SERVICES ───────────────────────────────────
const vcap = JSON.parse(process.env.VCAP_SERVICES || '{}');
const ups  = vcap['user-provided'] || [];

const migratorSvc = ups.find(s => s.name.endsWith('-db-migrator'));
const operatorSvc = ups.find(s => s.name.endsWith('-db-operator'));

if (!migratorSvc || !migratorSvc.credentials || !migratorSvc.credentials.uri) {
  const bound = ups.map(s => s.name).join(', ') || '(none)';
  console.error(
    'ERROR: No user-provided service ending in "-db-migrator" with a "uri" credential is bound.\n' +
    `Bound user-provided services: ${bound}\n` +
    'Bind the migrator service before running migrations:\n' +
    '  cf bind-service <app> <space>-db-migrator'
  );
  process.exit(1);
}

if (!operatorSvc || !operatorSvc.credentials || !operatorSvc.credentials.uri) {
  const bound = ups.map(s => s.name).join(', ') || '(none)';
  console.error(
    'ERROR: No user-provided service ending in "-db-operator" with a "uri" credential is bound.\n' +
    `Bound user-provided services: ${bound}\n` +
    'The operator service is needed to re-grant DML privileges after the migration.'
  );
  process.exit(1);
}

// Pin sslmode=require/prefer/verify-ca -> verify-full at the source. node-postgres currently
// treats those as aliases for verify-full (identical behavior), but a future major (pg v9) will
// adopt weaker libpq semantics (require = encrypt, no cert/hostname verification). Pinning the URI
// variables here means every consumer inherits it: prisma migrate (via DATABASE_URL) AND the pg
// re-grant connection built from operatorUri — and the pg-connection-string deprecation warning
// is silenced everywhere. The CUPS keep sslmode=require (libpq-safe for the psql-based setup
// script); the Node runtime pins verify-full.
const pinVerifyFull = uri =>
  typeof uri === 'string' ? uri.replace(/([?&]sslmode=)(require|prefer|verify-ca)(?=&|$)/i, '$1verify-full') : uri;

const migratorUri = pinVerifyFull(migratorSvc.credentials.uri);
const operatorUri = pinVerifyFull(operatorSvc.credentials.uri);

// ── Run Prisma migrations and re-grant DML privileges ────────────────────────
// Temporarily override DATABASE_URL so Prisma uses the migrator connection.
process.env.DATABASE_URL = migratorUri;

// Prisma 7 reads the datasource URL from a prisma.config file. The CLI loads
// @prisma/config eagerly to read it, regardless of the config file's contents —
// @prisma/config is bundled self-contained under prisma-cli/node_modules/ (see
// cf-prepare-standalone.sh), which is why the CLI must carry its full dependency
// closure. We still write a minimal plain-JS prisma.config.js here only to inject
// the migrator DATABASE_URL for this run, and clean it up in `finally`.
const configPath = 'prisma.config.js';
fs.writeFileSync(
  configPath,
  '"use strict";\nmodule.exports = { datasource: { url: process.env.DATABASE_URL } };\n'
);

// Extract operator username from the operator URI for the re-grant SQL.
const operatorUser = new URL(
  operatorUri.replace(/^postgres:\/\//, 'postgresql://')
).username;

// Postgres GRANT … ON ALL TABLES only covers tables that exist at grant time.
// Tables created by a migration are not covered automatically. Re-running the
// grants after every migration keeps the operator user current.
const grantSql = [
  `GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES    IN SCHEMA public TO "${operatorUser}";`,
  `GRANT USAGE, SELECT                  ON ALL SEQUENCES IN SCHEMA public TO "${operatorUser}";`,
].join('\n');

try {
  console.log('Running Prisma migrations...');
  execSync('node prisma-cli/build/index.js migrate deploy', {
    stdio: 'inherit',
    env: process.env,
  });
  console.log('Migrations complete.');

  // Re-grant using prisma db execute --stdin (avoids PrismaClient constructor
  // issues in Prisma 7 when schema.prisma has no url field).
  execSync('node prisma-cli/build/index.js db execute --stdin', {
    input: grantSql,
    stdio: ['pipe', 'inherit', 'inherit'],
    env: process.env,
  });
  console.log(`DML privileges re-granted to operator user '${operatorUser}'.`);
} finally {
  fs.unlinkSync(configPath);
}
