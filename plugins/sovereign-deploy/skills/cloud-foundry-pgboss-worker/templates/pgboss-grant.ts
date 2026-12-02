import { Client } from 'pg';

/**
 * Grants the operator user DML on the (worker/migrator-owned) `pgboss` schema so
 * the producer side (the web app, running as the DML-only operator) can enqueue
 * jobs (`boss.send()` → INSERT). Without it the producer fails with
 * "permission denied for schema pgboss".
 *
 * Call this from the worker AFTER `boss.start()` + `createQueue`, over the WORKER
 * connection (the migrator owns `pgboss`, so it may grant). Idempotent — safe to
 * run on every worker boot. `ALTER DEFAULT PRIVILEGES` also covers pg-boss's
 * future per-queue partition tables created by the migrator.
 *
 * Pure and testable: no module globals, no `process.env` reads — the caller
 * passes connections + logger explicitly.
 *
 * @returns 'granted' on success, 'skipped' when no separate operator is
 *   resolvable, 'failed' on a DB error (best-effort — it never throws).
 */
export async function grantOperatorOnPgboss(opts: {
  /** Worker/migrator connection (owns pgboss) — runs the GRANTs. */
  migratorConnectionString: string;
  /** Operator connection URI; its username is the grant target. */
  operatorUri: string | undefined;
  /** pg-boss schema (default 'pgboss', matching pg-boss itself). */
  schema?: string;
  log?: (msg: string) => void;
  warn?: (msg: string, err?: unknown) => void;
}): Promise<'granted' | 'skipped' | 'failed'> {
  const { migratorConnectionString, operatorUri } = opts;
  const schema = opts.schema ?? 'pgboss';
  const log = opts.log ?? (() => {});
  const warn = opts.warn ?? (() => {});

  if (!operatorUri || operatorUri === migratorConnectionString) {
    log('No separate operator user (DATABASE_URL == worker connection) — pgboss grant skipped.');
    return 'skipped';
  }
  if (!/^[a-z_][\w$]*$/i.test(schema)) {
    warn(`Invalid schema name '${schema}' — pgboss grant skipped.`);
    return 'skipped';
  }

  let operatorUser: string;
  try {
    operatorUser = new URL(operatorUri.replace(/^postgres:\/\//, 'postgresql://')).username;
  } catch {
    warn('Could not derive operator user from DATABASE_URL — pgboss grant skipped.');
    return 'skipped';
  }
  // Interpolated into SQL below — allow only safe characters.
  if (!/^[\w.-]+$/.test(operatorUser)) {
    warn(`Unexpected operator username '${operatorUser}' — pgboss grant skipped.`);
    return 'skipped';
  }

  const client = new Client({ connectionString: migratorConnectionString });
  await client.connect();
  try {
    await client.query(`
      GRANT USAGE ON SCHEMA ${schema} TO "${operatorUser}";
      GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES    IN SCHEMA ${schema} TO "${operatorUser}";
      GRANT USAGE, SELECT                  ON ALL SEQUENCES IN SCHEMA ${schema} TO "${operatorUser}";
      ALTER DEFAULT PRIVILEGES IN SCHEMA ${schema} GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES    TO "${operatorUser}";
      ALTER DEFAULT PRIVILEGES IN SCHEMA ${schema} GRANT USAGE, SELECT                 ON SEQUENCES TO "${operatorUser}";
    `);
    log(`pgboss DML privileges (schema '${schema}') granted to operator '${operatorUser}'.`);
    return 'granted';
  } catch (err) {
    warn('pgboss grant to operator failed (web enqueue may lack privileges):', err);
    return 'failed';
  } finally {
    await client.end();
  }
}
