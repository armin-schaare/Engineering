import { Client } from 'pg';
import { PgBoss } from 'pg-boss';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

import { grantOperatorOnPgboss } from './pgboss-grant';

// Integration test — needs a running PostgreSQL test DB; skipped when
// DATABASE_URL_TEST is unset. The admin user must be allowed to CREATE ROLE
// (locally: a Docker superuser; CI: a postgres service container).
//
// Verifies the pgboss owner/operator split: the operator is denied BEFORE the
// (migrator-run) grant and can enqueue AFTER it. Uses a dedicated schema
// ('pgboss_grant_test') so a real 'pgboss' schema is never touched.
const DB_URL = process.env.DATABASE_URL_TEST;

const SCHEMA = 'pgboss_grant_test';
const MIG_USER = 'pgb_grant_test_migrator';
const OP_USER = 'pgb_grant_test_operator';
const PW = 'pgb_grant_test_pw';
// pg-boss v12+ restricts queue names to letters, numbers, '-', '_' and '.' — no colons.
const QUEUE = 'pgbtest.grant';

function withUser(uri: string, user: string, pass: string): string {
  const u = new URL(uri.replace(/^postgres:\/\//, 'postgresql://'));
  u.username = user;
  u.password = pass;
  return u.toString();
}

describe.skipIf(!DB_URL)('grantOperatorOnPgboss (integration)', () => {
  let admin: Client;
  let dbName: string;
  let migUri: string;
  let opUri: string;
  let migBoss: PgBoss;

  beforeAll(async () => {
    admin = new Client({ connectionString: DB_URL });
    await admin.connect();
    dbName = new URL(DB_URL!.replace(/^postgres:\/\//, 'postgresql://')).pathname.slice(1);
    migUri = withUser(DB_URL!, MIG_USER, PW);
    opUri = withUser(DB_URL!, OP_USER, PW);

    await admin.query(`DROP SCHEMA IF EXISTS ${SCHEMA} CASCADE`);
    for (const u of [MIG_USER, OP_USER]) {
      await admin.query(`DO $$ BEGIN IF EXISTS (SELECT FROM pg_roles WHERE rolname='${u}') THEN EXECUTE 'DROP OWNED BY "${u}"'; END IF; END $$`);
      await admin.query(`DROP ROLE IF EXISTS "${u}"`);
    }
    await admin.query(`CREATE ROLE "${MIG_USER}" LOGIN PASSWORD '${PW}'`);
    await admin.query(`CREATE ROLE "${OP_USER}" LOGIN PASSWORD '${PW}'`);
    await admin.query(`GRANT ALL ON DATABASE "${dbName}" TO "${MIG_USER}"`);
    await admin.query(`GRANT CONNECT ON DATABASE "${dbName}" TO "${OP_USER}"`);

    // Migrator creates the pgboss schema + a queue (owner = migrator)
    migBoss = new PgBoss({ connectionString: migUri, schema: SCHEMA });
    await migBoss.start();
    await migBoss.createQueue(QUEUE);
  }, 60_000);

  afterAll(async () => {
    // stop() (v12) resolves only after graceful shutdown AND pool close, so the
    // pg_terminate_backend below cannot hit pg-boss's own pool connection anymore
    // (which used to surface as an async unhandled 57P01 failing the whole run).
    try {
      await migBoss?.stop({ graceful: true });
    } catch { /* best-effort */ }
    try {
      await admin.query(`SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename IN ('${MIG_USER}','${OP_USER}') AND pid <> pg_backend_pid()`);
    } catch { /* best-effort */ }
    try {
      await admin.query(`DROP SCHEMA IF EXISTS ${SCHEMA} CASCADE`);
    } catch { /* best-effort */ }
    for (const u of [MIG_USER, OP_USER]) {
      try {
        await admin.query(`DROP OWNED BY "${u}"`);
      } catch { /* best-effort */ }
      try {
        await admin.query(`DROP ROLE IF EXISTS "${u}"`);
      } catch { /* best-effort */ }
    }
    try {
      await admin.end();
    } catch { /* best-effort */ }
  });

  it('denies the operator pgboss access BEFORE the grant', async () => {
    const op = new Client({ connectionString: opUri });
    await op.connect();
    try {
      await expect(op.query(`SELECT 1 FROM ${SCHEMA}.version`)).rejects.toThrow(/permission denied/i);
    } finally {
      await op.end();
    }
  });

  it('lets the operator enqueue (send) AFTER the grant', async () => {
    const result = await grantOperatorOnPgboss({
      migratorConnectionString: migUri,
      operatorUri: opUri,
      schema: SCHEMA,
    });

    expect(result).toBe('granted');

    // Operator side: send-only, no migrate/supervise/schedule.
    const opBoss = new PgBoss({ connectionString: opUri, schema: SCHEMA, supervise: false, schedule: false, migrate: false });
    await opBoss.start();
    try {
      const jobId = await opBoss.send(QUEUE, { hello: 'world' });

      expect(jobId).toBeTruthy();

      const { rows } = await admin.query(`SELECT count(*)::int AS n FROM ${SCHEMA}.job`);

      expect(rows[0].n).toBeGreaterThan(0);
    } finally {
      await opBoss.stop();
    }
  });

  it('skips cleanly when no separate operator is resolvable', async () => {
    const r = await grantOperatorOnPgboss({ migratorConnectionString: migUri, operatorUri: migUri, schema: SCHEMA });

    expect(r).toBe('skipped');
  });
});
