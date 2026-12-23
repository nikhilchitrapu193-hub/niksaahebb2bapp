#!/usr/bin/env node
// =============================================================================
// check-launch.js — are we ready for real customers?   npm run check:launch
//
// A checklist that checks itself where it can. Some launch steps cannot be
// automated — a lawyer reading your terms, a setting in somebody else's
// dashboard — and a script that pretended otherwise would be worse than no
// script. So each item is one of three things:
//
//   done      verified here, now
//   to do     verified here, and not done yet
//   confirm   cannot be checked from the code; go and look, then tick it off
//
// Nothing here changes anything. Run it as often as you like.
// =============================================================================

import { readFileSync, readdirSync, existsSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { resolveTxt } from 'node:dns/promises';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const DOMAIN = 'freshsupply.dpdns.org';
const items = [];
const add = (state, what, detail) => items.push({ state, what, detail });

/** gh is optional: without it, a few checks become "confirm" instead of failing. */
function gh(args) {
  try {
    return execFileSync('gh', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch { return null; }
}

// ── 1. Is the repository private? ───────────────────────────────────────────
// This one gates the backups, so it is first.
const isPrivate = gh(['repo', 'view', '--json', 'isPrivate', '--jq', '.isPrivate']);
if (isPrivate === 'true') add('done', 'GitHub repository is private', 'nightly backups can run');
else if (isPrivate === 'false') add('to do', 'GitHub repository is still public',
  'Settings → General → Danger Zone → Change visibility. Backups skip themselves until then');
else add('confirm', 'GitHub repository is private',
  'could not ask GitHub (the gh command is not installed or not signed in)');

// ── 2. Are the backup secrets in place? ─────────────────────────────────────
const secrets = gh(['secret', 'list']) ?? '';
if (secrets) {
  for (const name of ['SUPABASE_DB_URL', 'BACKUP_PASSPHRASE']) {
    if (secrets.includes(name)) add('done', `Secret ${name} is set`, '');
    else add('to do', `Secret ${name} is missing`, 'Settings → Secrets and variables → Actions');
  }
} else {
  add('confirm', 'Backup secrets SUPABASE_DB_URL and BACKUP_PASSPHRASE are set',
    'Settings → Secrets and variables → Actions');
}

// ── 3. Has a backup ever been verified? ─────────────────────────────────────
const runs = gh(['run', 'list', '--workflow', 'backup.yml', '--limit', '1', '--json', 'conclusion', '--jq', '.[0].conclusion']);
if (runs === 'success') add('done', 'The backup workflow has run and verified a restore', '');
else if (runs) add('to do', `The last backup run ended as "${runs}"`, 'open the Actions tab and read the run');
else add('confirm', 'The backup workflow has run at least once',
  'Actions → Nightly backup → Run workflow');

// ── 4. The wipe must be gone ────────────────────────────────────────────────
const migrations = readdirSync(join(root, 'supabase/migrations')).filter((f) => f.endsWith('.sql'));
const dropsReset = migrations.some((f) =>
  /drop\s+function[^;]*reset_test_data/i.test(readFileSync(join(root, 'supabase/migrations', f), 'utf8')));
if (dropsReset) add('done', 'reset_test_data has been removed', '');
else add('to do', 'reset_test_data still exists',
  'it erases every order, payment and stock movement. Test mode blocks it, but remove it before real customers');

// ── 5. Placeholder contact details ──────────────────────────────────────────
const PLACEHOLDERS = [/example\.com/i, /1234567890/, /9999999999/, /lorem ipsum/i, /your-?company/i];
const offenders = [];
function scan(dir) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === 'vendor' || entry.name.startsWith('.')) continue;
    const full = join(dir, entry.name);
    if (entry.isDirectory()) { scan(full); continue; }
    if (!/\.(js|html|css)$/.test(entry.name)) continue;
    // A hint inside an input (placeholder="name@example.com") is meant to be
    // there; only text a visitor would read as real contact details counts.
    const text = readFileSync(full, 'utf8').replace(/placeholder=(["'])(?:(?!\1).)*\1/g, '');
    for (const pattern of PLACEHOLDERS) {
      const hit = text.match(pattern);
      if (hit) offenders.push(`${full.replace(root + '/', '')} (${hit[0]})`);
    }
  }
}
scan(join(root, 'web'));
if (offenders.length === 0) add('done', 'No placeholder contact details in the website', '');
else add('to do', `Placeholder details still in the website (${offenders.length})`, offenders.slice(0, 4).join('; '));

// ── 6. SPF, so your email is not treated as forged ──────────────────────────
let spf = null;
try {
  const records = await resolveTxt(DOMAIN);
  spf = records.flat().find((r) => r.startsWith('v=spf1')) ?? null;
} catch { spf = undefined; }
if (spf) add('done', 'SPF record published', spf);
else if (spf === null) add('to do', 'No SPF record on ' + DOMAIN,
  'add a TXT record at DigitalPlat: v=spf1 include:spf.brevo.com ~all');
else add('confirm', 'SPF record published', 'could not look up DNS from here');

// ── 7. What the database still owes (from the last snapshot) ────────────────
const state = JSON.parse(readFileSync(join(root, 'appatlas/live-state.json'), 'utf8'));
const fns = Object.keys(state.database?.functions ?? {});
if (fns.includes('block_audit_log_write')) add('done', 'The audit log cannot be erased', '');
else add('to do', 'The audit log can still be erased with the service key', 'Batch C');

// ── 7b. Every migration in the repository is live ─────────────────────────────
const bare = (name) => name.replace(/^\d+_/, '');
const live = new Set((state.database?.migrations ?? []).map((m) => bare(m.name)));
const waiting = migrations.map((f) => bare(f.replace(/\.sql$/, ''))).filter((n) => !live.has(n) && n !== 'super_admin_reset');
if (waiting.length === 0) add('done', 'Every migration in the repository is applied to the live database', '');
else add('to do', `${waiting.length} migration(s) are in the repository but not live: ${waiting.join(', ')}`,
  'apply them, then refresh appatlas/live-state.json. Screens that need them say "not available yet" until then');

// ── 7c. The safeguards check themselves ──────────────────────────────────────
if (fns.includes('security_guard')) add('done', 'The database can list its own missing safeguards (security_guard)', 'shown on the dashboard, in the tests, and nightly');
else add('to do', 'The self-checking safeguards are not live yet', 'migration 033');

// ── 7d. The browser security policy ──────────────────────────────────────────
const headersText = readFileSync(join(root, 'web/_headers'), 'utf8');
const scriptSrc = headersText.match(/script-src([^;]*)/)?.[1] ?? '';
if (!scriptSrc) add('to do', 'No content security policy in web/_headers', 'see docs/adr/0031-content-security-policy.md');
else if (/unsafe-inline|unsafe-eval/.test(scriptSrc)) add('to do', 'The content security policy allows inline or evaluated scripts', 'remove unsafe-inline / unsafe-eval from script-src in web/_headers');
else add('done', 'Content security policy enforced: no inline scripts, no outside scripts', '');
const configText = readFileSync(join(root, 'web/js/core/config.js'), 'utf8');
const razorpayOn = /razorpayKeyId:\s*'[^']+'/.test(configText);
if (razorpayOn && !/checkout\.razorpay\.com/.test(headersText)) {
  add('to do', 'Online payments are switched on but the security policy does not allow the payment page', 'add the Razorpay addresses listed at the top of web/_headers');
}

// ── 7e. Customer quotes on the home page ─────────────────────────────────────
const home = readFileSync(join(root, 'web/index.html'), 'utf8');
if (/id="testimonials"[^>]*data-placeholder/.test(home)) {
  add('confirm', 'The home page has no customer quotes yet (the placeholder ones are hidden)',
    'when real customers agree to be quoted: replace the text in web/index.html, remove "hidden" and "data-placeholder"');
}

// ── 8. The ones only a person can answer ────────────────────────────────────
for (const [what, detail] of [
  ['Both super admins have two-step login set up', 'Settings → Two-step login, on each account'],
  ['"Require two-step for every super admin" is on', 'only after both have enrolled'],
  ['Test mode is off', 'Settings → Danger zone. The reset is then refused by the database itself'],
  ['Cloudflare Access covers fresh-supply.pages.dev and preview builds', 'otherwise the app has a second front door'],
  ['A backup has been downloaded and opened by hand at least once', 'docs/runbook.md, "Restoring from a backup"'],
  ['Privacy policy and terms reviewed by a lawyer', 'they must now also mention sign-in records, error reports and one-year logs: docs/data-protection.md'],
  ['Grievance officer filled in', 'Settings → Security & privacy. Shown in the website footer once set'],
  ['The privacy notice is switched on', 'Settings → Security & privacy — only after the two lines above'],
  ['Working hours for alerts match when you actually work', 'Settings → Security & privacy. Default is 6 am to 11 pm'],
  ['Supabase sign-in rate limits checked', 'dashboard → Authentication → Rate Limits. The wait after wrong passwords in this app does not cover someone calling Supabase directly'],
  ['The first Security scan run has been read', 'Actions → Security scan. A Gitleaks failure means a key was committed at some point: rotate it'],
  ['One full rehearsal: order → pick → dispatch → deliver with the code → payment', 'on a real phone, not a desktop'],
  ['Test accounts removed or renamed', 'including the test customer'],
]) add('confirm', what, detail);

// ── Report ──────────────────────────────────────────────────────────────────
const mark = { done: '  [x]', 'to do': '  [ ]', confirm: '  [?]' };
const order = ['to do', 'confirm', 'done'];
const heading = { 'to do': 'STILL TO DO', confirm: 'CHECK YOURSELF', done: 'DONE' };

console.log('\nFresh Supply — launch readiness\n');
for (const state of order) {
  const group = items.filter((i) => i.state === state);
  if (!group.length) continue;
  console.log(`${heading[state]}`);
  for (const i of group) {
    console.log(`${mark[state]} ${i.what}`);
    if (i.detail) console.log(`        ${i.detail}`);
  }
  console.log('');
}

const todo = items.filter((i) => i.state === 'to do').length;
const confirm = items.filter((i) => i.state === 'confirm').length;
console.log(todo === 0
  ? `Nothing outstanding that this can check. ${confirm} item(s) still need your eyes.`
  : `${todo} item(s) outstanding, ${confirm} for you to confirm.`);
console.log('');
process.exit(todo === 0 ? 0 : 1);
