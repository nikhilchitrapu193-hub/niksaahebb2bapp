#!/usr/bin/env node
// =============================================================================
// check-security.js — the standing security guard.  npm run check:security
//
// Reads what the live database actually looked like at the last snapshot
// (appatlas/live-state.json) and the migrations in the repo, and fails loudly if
// any of the rules this project depends on has slipped. It needs no database
// connection, so it runs in GitHub on every push as well as on demand.
//
// Each rule below exists because its absence would be a real hole, not because
// it is tidy. The message names the fix, not just the fault.
// =============================================================================

import { readFileSync, readdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const state = JSON.parse(readFileSync(join(root, 'appatlas/live-state.json'), 'utf8'));
const db = state.database ?? {};
const failures = [];
const notes = [];

function fail(rule, detail, fix) { failures.push({ rule, detail, fix }); }

// 1 ─ Row-level security on every table. Without it, one customer can read
//     another's orders: the single most serious failure this app could have.
const noRls = Object.entries(db.tables ?? {}).filter(([, t]) => t.rls === false).map(([name]) => name);
if (noRls.length) {
  fail('row-level security', `${noRls.length} table(s) without it: ${noRls.join(', ')}`,
    'add "alter table public.<name> enable row level security;" and a policy, in a new migration');
}

// 2 ─ Every SECURITY DEFINER function pins its search_path. Without it, a
//     function running with the owner's rights can be tricked into calling
//     somebody else's code.
const unpinned = Object.entries(db.functions ?? {})
  .filter(([, f]) => f.security_definer && !f.search_path_set).map(([name]) => name);
if (unpinned.length) {
  fail('function search path', `${unpinned.length} privileged function(s) unpinned: ${unpinned.join(', ')}`,
    'add "set search_path = \'\'" to each, in a new migration');
}

// 3 ─ The snapshot must not be older than the newest migration, or every answer
//     above (and the whole Knowledge Base) is describing a database that has
//     moved on. This is the guard that would have caught the drift in Dec 2026.
const migrationFiles = readdirSync(join(root, 'supabase/migrations')).filter((f) => f.endsWith('.sql')).sort();
const newestFile = migrationFiles.at(-1) ?? '';
const newestDate = `${newestFile.slice(0, 4)}-${newestFile.slice(4, 6)}-${newestFile.slice(6, 8)}`;
if (db.generated && newestDate > db.generated) {
  fail('snapshot is stale', `the newest migration is dated ${newestDate}, the snapshot ${db.generated}`,
    'refresh appatlas/live-state.json from the live database (see docs/runbook.md), then run npm run atlas');
}

// 4 ─ Every migration in the repo is recorded as applied, bar the ones we know
//     were applied by hand and have since been superseded.
const APPLIED_BY_HAND = new Set(['super_admin_reset']);
// A recorded name sometimes carries the file's own number prefix (the live log
// has "20261028000002_ordering_plus" for 20261028000002_ordering_plus.sql), so
// strip a leading number from both sides before comparing.
const bare = (name) => name.replace(/^\d+_/, '');
const applied = new Set((db.migrations ?? []).map((m) => bare(m.name)));
const missing = migrationFiles
  .map((f) => bare(f.replace(/\.sql$/, '')))
  .filter((name) => !applied.has(name) && !APPLIED_BY_HAND.has(name));
if (missing.length) {
  fail('migration not applied', `in the repo but not in the live log: ${missing.join(', ')}`,
    'apply it to the live database, then refresh appatlas/live-state.json');
}

// 5 ─ Nothing in the Knowledge Base may carry a customer's personal details.
//     The guides are generated from the code and the schema; a phone number or
//     an address in there means a snapshot picked up real rows.
const PERSONAL = [
  [/\b[6-9]\d{9}\b/, 'what looks like an Indian mobile number'],
  [/[A-Za-z0-9._%+-]+@(?!example\.|test\.|freshsupply\.|files\.test)[A-Za-z0-9.-]+\.[A-Za-z]{2,}/, 'what looks like a real email address'],
];
for (const file of ['appatlas/live-state.json', 'appatlas/troubleshooting.yaml']) {
  let text;
  try { text = readFileSync(join(root, file), 'utf8'); } catch { continue; }
  for (const [pattern, what] of PERSONAL) {
    const hit = text.match(pattern);
    if (hit) fail('personal data in the knowledge base', `${file} contains ${what}: ${hit[0]}`,
      'remove it; the snapshot must carry structure and counts, never rows');
  }
}

// 6 ─ The audit log must be append-only for everyone, the service key included.
//     (Batch C adds the database rule; this records whether it is in place yet.)
const auditGuard = Object.keys(db.functions ?? {}).some((n) => n === 'block_audit_log_write');
if (!auditGuard) notes.push('the audit log is not yet append-only at the database level (Batch C)');

// ─ Report ───────────────────────────────────────────────────────────────────
const checked = [
  `${Object.keys(db.tables ?? {}).length} tables`,
  `${Object.keys(db.functions ?? {}).length} functions`,
  `${migrationFiles.length} migrations`,
  `snapshot ${db.generated ?? 'unknown'}`,
].join(' · ');

if (failures.length === 0) {
  console.log(`Security check: OK — ${checked}`);
  for (const note of notes) console.log(`  note: ${note}`);
  process.exit(0);
}
console.error(`Security check FAILED — ${checked}\n`);
for (const f of failures) {
  console.error(`  ✗ ${f.rule}\n      ${f.detail}\n      fix: ${f.fix}\n`);
}
process.exit(1);
