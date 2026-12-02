#!/usr/bin/env node
// Fails when a branch's lockfiles resolve a dependency lower than they did at <base>.
//
// Keeping one side of a lockfile conflict silently takes back every update merged since the
// branch was created, and no other check fails, because the older versions still satisfy the
// ranges in the manifest. This check flags:
//
// - a direct dependency of any workspace package resolved lower than at <base>, and
// - a package whose highest version within one release line (a major, or a 0.x minor) went down
//   although nothing that requires it changed.
//
// Comparing release lines rather than a package's overall highest version keeps a removed
// dependency from looking like a downgrade: dropping the last user of highlight.js 11 leaves
// highlight.js 10 behind, which is a different line and not flagged. Requiring the package's
// dependents to be unchanged keeps a narrowed range from looking like one: astro 7.4.11 moved its
// rolldown range from ^1.2.16 to ~1.2.16, which correctly takes rolldown from 1.3.1 to 1.2.19. A
// stale lockfile reverts the dependents as well, so the direct dependencies at its root are
// what it is caught by.
//
// Usage: node check-lockfile-downgrades.mjs <base> [--head <commit>] [--direct-only]
//                                           [--lockfile <path>]...
//   <base>             a commit to compare the lockfiles against
//   --head <commit>    read the lockfiles from that commit instead of the working tree
//   --direct-only      flag direct dependencies only (for lock file maintenance, which
//                      re-resolves every transitive dependency from scratch)
//   --lockfile <path>  a lockfile to check; repeatable. Default: pnpm-lock.yaml and
//                      package-lock.json at the root, whichever exist. A pnpm workspace kept
//                      separate from the root one (its own pnpm-workspace.yaml) has its own
//                      lockfile and needs its own --lockfile.
//
// Exit codes: 0 no downgrade, 1 downgrades found, 2 a commit is missing from the clone or a
// lockfile the branch changed cannot be read.
//
// Only the branch's own lockfile can fail the check. A lockfile the branch leaves as it is at
// <base> is not read, and one that cannot be read at <base> is reported and not compared, so a
// broken lockfile on the base branch fails neither the branches started from it nor the one that
// repairs it.
//
// Supports pnpm-lock.yaml (lockfileVersion 9) and package-lock.json (lockfileVersion 2 and 3).
// pnpm's lockfile is read line by line instead of with a YAML parser, so the check runs before and
// without the install, with no dependency; a key listed twice in one mapping, at any depth, which
// a merge can leave behind and a YAML parser rejects, is reported as an error.
//
// Template from the `renovate-onboarding` skill (`dev-essentials` plugin).

import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';

const args = process.argv.slice(2);
const takesValue = new Set(['--head', '--lockfile']);
let base;
let head;
let directOnly = false;
const lockfiles = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === '--direct-only') directOnly = true;
  else if (takesValue.has(args[i])) {
    const value = args[++i];
    if (value === undefined) {
      base = undefined;
      break;
    }
    else if (args[i - 1] === '--head') head = value;
    else lockfiles.push(value);
  } else if (!args[i].startsWith('--') && base === undefined) base = args[i];
  else {
    base = undefined;
    break;
  }
}
if (!base) {
  console.error(
    'Usage: check-lockfile-downgrades.mjs <base> [--head <commit>] [--direct-only] [--lockfile <path>]...',
  );
  process.exit(2);
}

/** `1.2.3` or `1.2.3-rc.1` (anything after `(` is a peer suffix); undefined for link:, git, … */
function parseVersion(text) {
  const m = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?/.exec(String(text).replace(/\(.*$/, ''));
  if (!m) return undefined;
  return { raw: m[0], nums: [+m[1], +m[2], +m[3]], pre: m[4] };
}

function compare(a, b) {
  for (let i = 0; i < 3; i++) if (a.nums[i] !== b.nums[i]) return a.nums[i] - b.nums[i];
  if (a.pre === b.pre) return 0;
  if (a.pre === undefined) return 1;
  if (b.pre === undefined) return -1;
  const pa = a.pre.split('.');
  const pb = b.pre.split('.');
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    if (pa[i] === undefined) return -1;
    if (pb[i] === undefined) return 1;
    const na = /^\d+$/.test(pa[i]);
    const nb = /^\d+$/.test(pb[i]);
    if (na && nb && +pa[i] !== +pb[i]) return +pa[i] - +pb[i];
    if (na !== nb) return na ? -1 : 1;
    if (pa[i] !== pb[i]) return pa[i] < pb[i] ? -1 : 1;
  }
  return 0;
}

const releaseLine = (v) => (v.nums[0] === 0 ? `0.${v.nums[1]}` : `${v.nums[0]}`);
const unquote = (s) => s.replace(/^'(.*)'$/, '$1');

function addRequirer(requirers, name, requirer) {
  if (!requirers.has(name)) requirers.set(name, new Set());
  requirers.get(name).add(requirer);
}

const sameSet = (a, b) => a?.size === b?.size && [...(a ?? [])].every((x) => b.has(x));

function addToLine(lines, name, version) {
  const id = `${name}@${releaseLine(version)}`;
  if (!lines.has(id) || compare(version, lines.get(id)) > 0) lines.set(id, version);
}

/**
 * Highest version per `name@line` from `packages:`, resolved direct dependencies, and per package
 * what requires it: the dependent snapshots (`name@version`) and the importers' specifiers.
 */
function parsePnpm(text, label) {
  const lines = new Map();
  const direct = new Map();
  const requirers = new Map();
  const seen = new Set();
  const path = []; // the keys enclosing the current line, as [indent, key]
  let section;
  let importer;
  let directName;
  let snapshot;
  let inDependencies = false;

  for (const line of text.split(/\r?\n/)) {
    // pnpm 11 and later write two YAML documents, the package manager's own lock and then the
    // project's, each with its own sections, so a key may appear once per document.
    if (line === '---') {
      section = undefined;
      seen.clear();
      path.length = 0;
      continue;
    }
    // Every mapping in the lockfile may hold a key once: a section's entries, an importer's
    // dependencies, a snapshot's fields. A bad merge can duplicate one at any depth, and a YAML
    // reader then silently keeps one of the two.
    const entry = /^( *)('(?:[^']|'')*'|[^\s'#-][^:]*?):(?: |$)/.exec(line);
    if (entry) {
      const indent = entry[1].length;
      while (path.length && path.at(-1)[0] >= indent) path.pop();
      path.push([indent, unquote(entry[2])]);
      const id = path.map(([, key]) => key).join(' → ');
      if (seen.has(id)) throw new Error(`${label}: duplicated key ${id}`);
      seen.add(id);
    }
    if (/^\S/.test(line)) {
      section = line.replace(/:.*$/, '');
      continue;
    }
    if (section === 'packages') {
      const m = /^ {2}(\S.*):$/.exec(line);
      if (!m) continue;
      const key = unquote(m[1]);
      const at = key.lastIndexOf('@');
      if (at <= 0) continue;
      const version = parseVersion(key.slice(at + 1));
      if (version) addToLine(lines, key.slice(0, at), version);
    } else if (section === 'importers') {
      const importerKey = /^ {2}(\S.*):$/.exec(line);
      const dependencyKey = /^ {6}(\S.*):$/.exec(line);
      const specifier = /^ {8}specifier: (.+)$/.exec(line);
      const resolved = /^ {8}version: (.+)$/.exec(line);
      if (importerKey) importer = unquote(importerKey[1]);
      else if (/^ {4}\S/.test(line)) directName = undefined;
      else if (dependencyKey) directName = unquote(dependencyKey[1]);
      else if (specifier && directName) {
        addRequirer(requirers, directName, `${importer} ${unquote(specifier[1])}`);
      } else if (resolved && directName) {
        const version = parseVersion(unquote(resolved[1]));
        if (version) direct.set(`${importer} → ${directName}`, version);
      }
    } else if (section === 'snapshots') {
      const snapshotKey = /^ {2}(\S.*):$/.exec(line);
      const field = /^ {4}(\S+):/.exec(line);
      const dependency = /^ {6}(\S.*?): /.exec(line);
      if (snapshotKey) {
        snapshot = unquote(snapshotKey[1]).replace(/\(.*$/, '');
        inDependencies = false;
      } else if (field) {
        inDependencies = field[1] === 'dependencies' || field[1] === 'optionalDependencies';
      } else if (dependency && inDependencies) {
        addRequirer(requirers, unquote(dependency[1]), snapshot);
      }
    }
  }
  return { lines, direct, requirers };
}

/** The same from package-lock.json's `packages` map (lockfileVersion 2 and 3). */
function parseNpm(text, label) {
  let doc;
  try {
    doc = JSON.parse(text);
  } catch (error) {
    throw new Error(`${label}: ${error.message}`);
  }
  const packages = doc.packages;
  if (!packages) throw new Error(`${label}: lockfileVersion ${doc.lockfileVersion} is not supported`);
  const lines = new Map();
  const direct = new Map();
  const requirers = new Map();
  const workspaces = [];
  for (const [path, entry] of Object.entries(packages)) {
    const at = path.lastIndexOf('node_modules/');
    const name = at < 0 ? path || '.' : (entry.name ?? path.slice(at + 'node_modules/'.length));
    const requirer = at < 0 ? name : `${name}@${entry.version}`;
    for (const section of ['dependencies', 'optionalDependencies', 'peerDependencies']) {
      for (const [dependency, range] of Object.entries(entry[section] ?? {})) {
        addRequirer(requirers, dependency, `${requirer} ${range}`);
      }
    }
    if (at < 0) {
      workspaces.push([path || '.', entry]); // the root or a workspace package
      continue;
    }
    if (entry.link) continue;
    const version = parseVersion(entry.version ?? '');
    if (version) addToLine(lines, name, version);
  }
  for (const [path, entry] of workspaces) {
    const declared = {
      ...entry.dependencies,
      ...entry.devDependencies,
      ...entry.optionalDependencies,
    };
    for (const name of Object.keys(declared)) {
      // npm hoists: the workspace's own node_modules first, then the root's.
      const resolved =
        packages[path === '.' ? `node_modules/${name}` : `${path}/node_modules/${name}`] ??
        packages[`node_modules/${name}`];
      const version = resolved && !resolved.link && parseVersion(resolved.version ?? '');
      if (version) direct.set(`${path} → ${name}`, version);
    }
  }
  return { lines, direct, requirers };
}

function parseLockfile(path, text, label) {
  if (path.endsWith('package-lock.json')) return parseNpm(text, label);
  if (path.endsWith('pnpm-lock.yaml')) return parsePnpm(text, label);
  throw new Error(`${path}: only pnpm-lock.yaml and package-lock.json are supported`);
}

// A commit missing from the clone (a shallow fetch) would read as "no lockfile at that commit"
// and pass every branch, so it is an error instead.
for (const rev of [base, head]) {
  if (rev === undefined) continue;
  try {
    execFileSync('git', ['cat-file', '-e', `${rev}^{commit}`], { stdio: 'ignore' });
  } catch {
    console.error(`${rev}: no such commit in this clone; fetch the full history (GIT_DEPTH: 0)`);
    process.exit(2);
  }
}

function readAt(rev, path) {
  if (rev === undefined) return existsSync(path) ? readFileSync(path, 'utf8') : undefined;
  try {
    return execFileSync('git', ['show', `${rev}:${path}`], {
      encoding: 'utf8',
      maxBuffer: 256 * 1024 * 1024,
      stdio: ['ignore', 'pipe', 'ignore'],
    });
  } catch {
    return undefined; // the commit exists, so the lockfile does not exist at it
  }
}

if (!lockfiles.length) {
  for (const path of ['pnpm-lock.yaml', 'package-lock.json']) {
    if (readAt(head, path) !== undefined) lockfiles.push(path);
  }
}

let downgrades = 0;
try {
  for (const path of lockfiles) {
    const baseText = readAt(base, path);
    const headText = readAt(head, path);
    if (baseText === undefined || headText === undefined || baseText === headText) continue;
    const after = parseLockfile(path, headText, head ? `${path} at ${head}` : path);
    let before;
    try {
      before = parseLockfile(path, baseText, `${path} at ${base}`);
    } catch (error) {
      console.warn(`${error.message}\n  The base cannot be compared with; ${path} itself reads fine.`);
      continue;
    }

    const found = [];
    for (const [id, v] of after.direct) {
      const was = before.direct.get(id);
      if (was && compare(v, was) < 0) found.push(`direct dependency ${id}: ${was.raw} → ${v.raw}`);
    }
    if (!directOnly) {
      for (const [id, v] of after.lines) {
        const was = before.lines.get(id);
        const name = id.slice(0, id.lastIndexOf('@'));
        const requirersUnchanged = sameSet(before.requirers.get(name), after.requirers.get(name));
        if (was && compare(v, was) < 0 && requirersUnchanged) {
          found.push(`${name}: ${was.raw} → ${v.raw}`);
        }
      }
    }
    if (found.length) {
      console.log(`${path} resolves ${found.length} package(s) lower than ${base}:`);
      for (const f of found.sort()) console.log(`  ${f}`);
      downgrades += found.length;
    }
  }
} catch (error) {
  console.error(error.message);
  process.exit(2);
}

if (downgrades) {
  console.log(
    "\nTake the base branch's lockfile and regenerate it instead of keeping one side of a" +
      ' conflict. For an intended downgrade, add the trailer "Lockfile-Downgrade: intended" to a' +
      ' commit of the branch; it lets every downgrade of the branch through, so check the list' +
      ' above each time it changes.',
  );
  process.exit(1);
}
console.log(`No dependency resolves lower than at ${base}.`);
