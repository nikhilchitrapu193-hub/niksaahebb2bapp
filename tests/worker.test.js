// The send-notifications Edge Function (supabase/functions/send-notifications/index.ts), run here with
// a stand-in for Deno and for the Supabase client. It is the one piece of server code outside the
// database, and since migrations 037-038 it does three jobs: send messages, send alert emails only,
// and delete expired delivery photos. These tests pin down who may ask for which, and that each job
// touches only what it should.
//
// The source is TypeScript; Node strips the types (module.stripTypeScriptTypes, Node 22.13+). On an
// older Node the tests are skipped with a note rather than failing.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import module from 'node:module';
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const canRun = typeof module.stripTypeScriptTypes === 'function';
const skip = canRun ? false : 'needs Node 22.13 or newer to read the TypeScript source';

let handler = null;
const env = {};
let state = null;

/** A stand-in for createClient(url, serviceKey): records every call, answers from `state`. */
function fakeAdmin() {
  const answer = (value) => Promise.resolve(value ?? { data: null, error: null });
  const table = (name) => {
    const chain = {
      select: () => chain, eq: () => chain,
      maybeSingle: () => answer(state.tables?.[name]),
      insert: (row) => { state.calls.push(['insert', name, row]); return answer(); },
      then: (ok, fail) => answer({ count: state.queued ?? 0, error: null }).then(ok, fail),
    };
    return chain;
  };
  return {
    rpc: (name, args) => { state.calls.push(['rpc', name, args]); const r = state.rpc?.[name]; return answer(typeof r === 'function' ? r(args) : r); },
    from: table,
    auth: { getUser: (token) => answer(state.users?.[token] ? { data: { user: { id: state.users[token] } }, error: null } : { data: null, error: { message: 'bad token' } }) },
    storage: { from: (bucket) => ({ remove: (paths) => { state.calls.push(['remove', bucket, paths]); return answer(state.remove?.(bucket, paths) ?? { data: paths.map((name) => ({ name })), error: null }); } }) },
  };
}

async function load() {
  if (handler) return handler;
  const source = readFileSync(join(ROOT, 'supabase/functions/send-notifications/index.ts'), 'utf8')
    .replace(/^import "jsr:[^"]+";\n/m, '')
    .replace(/^import \{ createClient \} from "npm:[^"]+";\n/m, 'const createClient = (...args) => globalThis.__fakeCreateClient(...args);\n');
  assert.ok(!/^import /m.test(source), 'the function gained an import this test does not know how to stand in for');
  const js = module.stripTypeScriptTypes(source);
  const file = join(mkdtempSync(join(tmpdir(), 'fs-worker-')), 'index.mjs');
  writeFileSync(file, js);
  globalThis.__fakeCreateClient = () => fakeAdmin();
  globalThis.Deno = { env: { get: (key) => env[key] }, serve: (fn) => { handler = fn; } };
  await import(pathToFileURL(file).href);
  assert.equal(typeof handler, 'function', 'the function did not call Deno.serve');
  return handler;
}

/** Call the function. Returns { status, body, rpcs: [names], calls }. */
async function call({ headers = {}, body = {}, method = 'POST', ...rest } = {}) {
  for (const key of Object.keys(env)) delete env[key];
  Object.assign(env, { SUPABASE_URL: 'https://test.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'service', ...(rest.env ?? {}) });
  state = { calls: [], rpc: {}, users: {}, tables: {}, ...rest };
  const fn = await load();
  const response = await fn(new Request('https://test.supabase.co/functions/v1/send-notifications', {
    method, headers: { 'Content-Type': 'application/json', ...headers }, body: method === 'POST' ? JSON.stringify(body) : undefined }));
  return { status: response.status, body: await response.json().catch(() => null), calls: state.calls, rpcs: state.calls.filter((c) => c[0] === 'rpc').map((c) => c[1]) };
}

const SECRET = 'a'.repeat(64);
const fromDatabase = { headers: { 'x-cron-secret': SECRET }, rpc: { check_cron_secret: ({ p_secret }) => ({ data: p_secret === SECRET, error: null }) } };
const ALERT_ROW = { id: 'n-1', event: 'security_alert', channel: 'email', to_address: 'asha@x.com', subject: 'Fresh Supply: 1 security alert needs a look', body: 'A new security alert needs a look:\n\n- Serious: Permissions were changed' };

test('worker: nobody without a login or the scheduler secret gets in, and a wrong secret is refused before anything runs', { skip }, async () => {
  const none = await call();
  assert.equal(none.status, 401);
  assert.deepEqual(none.rpcs, []);
  const wrong = await call({ headers: { 'x-cron-secret': 'b'.repeat(64) }, rpc: fromDatabase.rpc });
  assert.equal(wrong.status, 401);
  assert.deepEqual(wrong.rpcs, ['check_cron_secret'], 'the database is asked about the secret, and nothing else happens');
  const get = await call({ method: 'GET' });
  assert.equal(get.status, 405);
});

test('worker: the database scheduler is recognised by the secret only the database can check; an outside scheduler by CRON_SECRET', { skip }, async () => {
  const viaDatabase = await call({ ...fromDatabase, body: { job: 'alerts' }, rpc: { ...fromDatabase.rpc, claim_alert_emails: { data: [], error: null } } });
  assert.equal(viaDatabase.status, 200);
  const viaEnv = await call({ headers: { 'x-cron-secret': 'outside-secret' }, env: { CRON_SECRET: 'outside-secret' }, body: { job: 'alerts' }, rpc: { claim_alert_emails: { data: [], error: null } } });
  assert.equal(viaEnv.status, 200);
  assert.deepEqual(viaEnv.rpcs, ['claim_alert_emails'], 'a matching CRON_SECRET needs no question to the database');
});

test('worker: the alerts job sends alert emails only: no standing orders, no reminders, no customer messages', { skip }, async () => {
  const result = await call({ ...fromDatabase, body: { job: 'alerts', limit: 20 },
    rpc: { ...fromDatabase.rpc, claim_alert_emails: { data: [ALERT_ROW], error: null } } });
  assert.equal(result.status, 200);
  assert.deepEqual(result.rpcs, ['check_cron_secret', 'claim_alert_emails', 'mark_notification']);
  assert.deepEqual(result.calls.find((c) => c[1] === 'claim_alert_emails')[2], { p_limit: 20 });
  const mark = result.calls.find((c) => c[1] === 'mark_notification')[2];
  assert.equal(mark.p_status, 'skipped', 'with no email service configured the row is marked skipped, with the reason');
  assert.match(mark.p_error, /EMAIL_PROVIDER is not set/);
  assert.deepEqual({ job: result.body.job, claimed: result.body.claimed, skipped: result.body.skipped, sent: result.body.sent }, { job: 'alerts', claimed: 1, skipped: 1, sent: 0 });
});

test('worker: with an email service set, an alert email goes out as plain text and is marked sent', { skip }, async () => {
  const sent = [];
  const realFetch = globalThis.fetch;
  globalThis.fetch = async (url, init) => { sent.push({ url: String(url), init }); return new Response(JSON.stringify({ id: 're_123' }), { status: 200 }); };
  try {
    const result = await call({ ...fromDatabase, body: { job: 'alerts' }, env: { EMAIL_PROVIDER: 'resend', RESEND_API_KEY: 'key', EMAIL_FROM: 'Fresh Supply <alerts@example.in>' },
      rpc: { ...fromDatabase.rpc, claim_alert_emails: { data: [ALERT_ROW], error: null } } });
    assert.equal(result.body.sent, 1);
    assert.equal(sent.length, 1);
    assert.equal(sent[0].url, 'https://api.resend.com/emails');
    const mail = JSON.parse(sent[0].init.body);
    assert.deepEqual(mail.to, ['asha@x.com']);
    assert.equal(mail.text, ALERT_ROW.body);
    assert.equal(mail.html, undefined, 'plain text: nothing to click');
    assert.deepEqual(result.calls.find((c) => c[1] === 'mark_notification')[2], { p_id: 'n-1', p_status: 'sent', p_provider: 'resend', p_provider_ref: 're_123' });
  } finally { globalThis.fetch = realFetch; }
});

test('worker: the tidy job deletes exactly the files the database lists, then tells the database; no person can run it', { skip }, async () => {
  const due = [{ bucket: 'delivery-pod', path: 'o1/pod.jpg' }, { bucket: 'delivery-pod', path: 'o2/pod.jpg' }, { bucket: 'trip-photos', path: 't1/load.jpg' }];
  const result = await call({ ...fromDatabase, body: { job: 'tidy_files' },
    rpc: { ...fromDatabase.rpc, delivery_photos_due: { data: due, error: null }, delivery_photos_removed: ({ p_paths }) => ({ data: p_paths.length, error: null }) } });
  assert.equal(result.status, 200);
  assert.deepEqual(result.calls.filter((c) => c[0] === 'remove'), [['remove', 'delivery-pod', ['o1/pod.jpg', 'o2/pod.jpg']], ['remove', 'trip-photos', ['t1/load.jpg']]]);
  assert.deepEqual(result.calls.filter((c) => c[1] === 'delivery_photos_removed').map((c) => c[2]),
    [{ p_bucket: 'delivery-pod', p_paths: ['o1/pod.jpg', 'o2/pod.jpg'] }, { p_bucket: 'trip-photos', p_paths: ['t1/load.jpg'] }]);
  assert.deepEqual({ due: result.body.due, deleted: result.body.deleted, cleared: result.body.cleared }, { due: 3, deleted: 3, cleared: 3 });
  assert.ok(!result.rpcs.includes('claim_notifications') && !result.rpcs.includes('run_standing_orders'));

  const admin = await call({ headers: { Authorization: 'Bearer good-token' }, body: { job: 'tidy_files' }, users: { 'good-token': 'u-admin' },
    tables: { profiles: { data: { role: 'admin', team_role: 'super_admin', is_active: true }, error: null } } });
  assert.equal(admin.status, 403, 'even a super admin cannot trigger deletions by hand');
  assert.deepEqual(admin.calls.filter((c) => c[0] === 'remove'), []);
});

test('worker: files the delete tool queues (customer documents, migration 040) travel the same road, with no change to the worker', { skip }, async () => {
  const due = [{ bucket: 'customer-documents', path: 'r-9/fssai.pdf' }, { bucket: 'customer-documents', path: 'r-9/gst.pdf' }, { bucket: 'delivery-pod', path: 'o1/pod.jpg' }];
  const result = await call({ ...fromDatabase, body: { job: 'tidy_files' },
    rpc: { ...fromDatabase.rpc, delivery_photos_due: { data: due, error: null }, delivery_photos_removed: ({ p_paths }) => ({ data: p_paths.length, error: null }) } });
  assert.equal(result.status, 200);
  assert.deepEqual(result.calls.filter((c) => c[0] === 'remove'), [['remove', 'customer-documents', ['r-9/fssai.pdf', 'r-9/gst.pdf']], ['remove', 'delivery-pod', ['o1/pod.jpg']]]);
  assert.deepEqual(result.calls.filter((c) => c[1] === 'delivery_photos_removed').map((c) => c[2].p_bucket), ['customer-documents', 'delivery-pod']);
  assert.deepEqual({ due: result.body.due, deleted: result.body.deleted, cleared: result.body.cleared }, { due: 3, deleted: 3, cleared: 3 });
});

test('worker: when Storage refuses a delete, the path is NOT cleared in the database, and the run reports failure', { skip }, async () => {
  const result = await call({ ...fromDatabase, body: { job: 'tidy_files' },
    remove: (bucket) => (bucket === 'delivery-pod' ? { data: null, error: { message: 'storage is down' } } : undefined),
    rpc: { ...fromDatabase.rpc, delivery_photos_due: { data: [{ bucket: 'delivery-pod', path: 'o1/pod.jpg' }, { bucket: 'trip-photos', path: 't1/load.jpg' }], error: null },
      delivery_photos_removed: { data: 1, error: null } } });
  assert.equal(result.status, 500);
  assert.deepEqual(result.body.errors, ['delivery-pod: storage is down']);
  assert.deepEqual(result.calls.filter((c) => c[1] === 'delivery_photos_removed').map((c) => c[2].p_bucket), ['trip-photos'], 'the bucket that worked is still recorded');
});

test('worker: the default job is unchanged: standing orders, reminders, then the whole outbox; an unknown job is refused', { skip }, async () => {
  const result = await call({ ...fromDatabase, body: {},
    rpc: { ...fromDatabase.rpc, run_standing_orders: { data: 0, error: null }, queue_payment_reminders: { data: 2, error: null },
      claim_notifications: { data: [{ id: 'n-2', event: 'order_placed', channel: 'sms', to_address: '919000000001', subject: null, body: 'x' }], error: null } } });
  assert.equal(result.status, 200);
  assert.deepEqual(result.rpcs, ['check_cron_secret', 'run_standing_orders', 'queue_payment_reminders', 'claim_notifications', 'mark_notification']);
  assert.equal(result.body.reminders_queued, 2);
  assert.equal(result.body.skipped, 1);
  const unknown = await call({ ...fromDatabase, body: { job: 'drop_everything' } });
  assert.equal(unknown.status, 400);
  assert.deepEqual(unknown.rpcs, ['check_cron_secret']);
});

test('worker: a signed-in admin may send the alert emails (the test button), and a customer may not call the function at all', { skip }, async () => {
  const admin = await call({ headers: { Authorization: 'Bearer good-token' }, body: { job: 'alerts' }, users: { 'good-token': 'u-admin' },
    tables: { profiles: { data: { role: 'admin', team_role: 'super_admin', is_active: true }, error: null } },
    rpc: { claim_alert_emails: { data: [ALERT_ROW], error: null } } });
  assert.equal(admin.status, 200);
  assert.equal(admin.body.claimed, 1);
  const customer = await call({ headers: { Authorization: 'Bearer cust-token' }, body: { job: 'alerts' }, users: { 'cust-token': 'u-r' },
    tables: { profiles: { data: { role: 'restaurant', team_role: null, is_active: true }, error: null } } });
  assert.equal(customer.status, 403);
  assert.deepEqual(customer.rpcs, []);
});
