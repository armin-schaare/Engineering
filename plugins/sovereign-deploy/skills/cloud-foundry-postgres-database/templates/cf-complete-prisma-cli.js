'use strict';

// Completes the bundled Prisma CLI's dependency closure so it is self-contained.
// Runs at BUILD time only, from cf-prepare-standalone.sh — it is not invoked at
// runtime on the CF dyno.
//
// Why: cf-prepare-standalone.sh copies the bare prisma package to prisma-cli/
// (CLI entry: prisma-cli/build/index.js) and the @prisma/* scope into the app
// node_modules. But @prisma/config (loaded by `migrate deploy` to read the
// prisma.config) EAGERLY imports non-@prisma runtime deps (deepmerge-ts, c12,
// effect, empathic …) at module load. Those must not resolve from the app-root
// node_modules: Next only traces the files actually reached there (e.g. just
// deepmerge-ts/dist/index.cjs once a prod dep like mailparser→html-to-text@10
// pulls the CJS path), so the ESM-only @prisma/config import of index.mjs fails
// (ERR_MODULE_NOT_FOUND) and the migration crashes. This script mirrors the CLI's
// FULL dependency closure into prisma-cli/node_modules/ so the CLI resolves
// everything locally and completely (node resolves prisma-cli/build/index.js's
// requires from prisma-cli/node_modules/ first).
//
// Usage: node scripts/cf-complete-prisma-cli.js [standaloneDir]
//   standaloneDir defaults to ".next/standalone".

const fs = require('node:fs');
const path = require('node:path');
const process = require('node:process');

const STANDALONE = process.argv[2] || process.env.STANDALONE || '.next/standalone';

const ROOT = process.cwd();
const NM = path.join(ROOT, 'node_modules');
const CLI = path.resolve(ROOT, STANDALONE, 'prisma-cli', 'node_modules');

// Not needed by `migrate deploy` — don't traverse or copy (@prisma/dev = PGLite).
const EXCLUDE = new Set([
  '@prisma/dev', '@prisma/studio-core', '@prisma/client', '@prisma/client-runtime-utils',
]);

// Resolve a package dir via the node_modules chain (ignores exports maps on
// purpose — we only need the folder; ESM-only pkgs like deepmerge-ts would break
// require.resolve).
function pkgDir(name, fromDir) {
  let d = fromDir;
  for (;;) {
    const cand = path.join(d, 'node_modules', name, 'package.json');
    if (fs.existsSync(cand)) return path.dirname(cand);
    const parent = path.dirname(d);
    if (parent === d) return null;
    d = parent;
  }
}

const roots = ['prisma'];
for (const e of fs.readdirSync(path.join(NM, '@prisma'))) {
  if (!EXCLUDE.has('@prisma/' + e)) roots.push('@prisma/' + e);
}

const seen = new Set();
const queue = roots.map(name => ({ name, dir: pkgDir(name, ROOT) })).filter(x => x.dir);
const closure = [];
while (queue.length) {
  const { name, dir } = queue.shift();
  if (EXCLUDE.has(name) || seen.has(dir)) continue;
  seen.add(dir);
  closure.push({ name, dir });
  let pj;
  try { pj = JSON.parse(fs.readFileSync(path.join(dir, 'package.json'), 'utf8')); }
  catch { continue; }
  for (const dep of Object.keys({ ...pj.dependencies, ...pj.optionalDependencies })) {
    if (EXCLUDE.has(dep)) continue;
    const dd = pkgDir(dep, dir);
    if (dd && !seen.has(dd)) queue.push({ name: dep, dir: dd });
  }
}

let copied = 0;
for (const { name, dir } of closure) {
  if (name === 'prisma') continue; // the CLI itself already lives at prisma-cli/ (build/index.js)
  // Mirror the path relative to the top node_modules so nested node_modules
  // (multiple versions) are preserved.
  const rel = dir.startsWith(NM + path.sep) ? dir.slice(NM.length + 1) : path.basename(dir);
  const dest = path.join(CLI, rel);
  if (fs.existsSync(dest)) continue;
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.cpSync(dir, dest, { recursive: true, dereference: true });
  copied++;
}
console.log(
  `   prisma-cli self-contained: ${copied} packages copied into prisma-cli/node_modules/ `
  + `(${closure.length} in closure).`,
);
