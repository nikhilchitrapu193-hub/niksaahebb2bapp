// The two maintenance scripts that are run for real only in GitHub Actions:
//   scripts/storage-files.js      the backup (and restore) of uploaded files
//   scripts/apply-migrations.sh   builds the staging database; must never touch production
// Here the first runs against a small stand-in for Supabase Storage, and the second is asked
// to run against production to prove that it refuses.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync, existsSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const { download, verify, restore } = await import('../scripts/storage-files.js');

/** A stand-in for Supabase Storage: buckets → { path: { body, type } }. Records what it is asked. */
async function fakeStorage(buckets, key = 'service-key') {
  const seen = [];
  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = Buffer.concat(chunks);
      const url = new URL(req.url, 'http://x');
      const path = decodeURIComponent(url.pathname);
      seen.push(`${req.method} ${path}`);
      const send = (status, payload, type = 'application/json') => { res.writeHead(status, { 'Content-Type': type }); res.end(typeof payload === 'string' || Buffer.isBuffer(payload) ? payload : JSON.stringify(payload)); };
      if (req.headers.authorization !== `Bearer ${key}` || req.headers.apikey !== key) return send(401, { message: 'no key' });
      if (req.method === 'GET' && path === '/storage/v1/bucket') return send(200, Object.keys(buckets).map((id) => ({ id })));
      let m = path.match(/^\/storage\/v1\/object\/list\/([^/]+)$/);
      if (req.method === 'POST' && m) {
        const { prefix = '', limit, offset } = JSON.parse(body.toString());
        const names = new Map();
        for (const [name, file] of Object.entries(buckets[m[1]] ?? {})) {
          if (prefix && !name.startsWith(`${prefix}/`)) continue;
          const rest = prefix ? name.slice(prefix.length + 1) : name;
          const [head, ...tail] = rest.split('/');
          names.set(head, tail.length > 0 ? { name: head, id: null } : { name: head, id: `id-${name}`, metadata: { size: file.body.length, mimetype: file.type } });
        }
        return send(200, [...names.values()].sort((a, b) => a.name.localeCompare(b.name)).slice(offset, offset + limit));
      }
      m = path.match(/^\/storage\/v1\/object\/authenticated\/([^/]+)\/(.+)$/);
      if (req.method === 'GET' && m) {
        const file = buckets[m[1]]?.[m[2]];
        return file ? send(200, file.body, file.type) : send(404, { message: 'not found' });
      }
      m = path.match(/^\/storage\/v1\/object\/([^/]+)\/(.+)$/);
      if (req.method === 'POST' && m) {
        if (req.headers['x-upsert'] !== 'true') return send(409, { message: 'exists' });
        (buckets[m[1]] ??= {})[m[2]] = { body, type: req.headers['content-type'] };
        return send(200, { Key: `${m[1]}/${m[2]}` });
      }
      return send(404, { message: `no route for ${req.method} ${path}` });
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  return { url: `http://127.0.0.1:${server.address().port}`, host: `127.0.0.1:${server.address().port}`, seen, buckets, close: () => new Promise((r) => server.close(r)) };
}

const jpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4, 5]);
const pdf = Buffer.from('%PDF-1.7 a customer document');
const FILES = () => ({
  'delivery-pod': { 'o-1/pod.jpg': { body: jpeg, type: 'image/jpeg' }, 'o-2/deep/er/pod 2.jpg': { body: Buffer.from('second'), type: 'image/jpeg' } },
  'customer-documents': { 'r-1/fssai.pdf': { body: pdf, type: 'application/pdf' } },
  'product-photos': {},
});

test('files backup: every file in every bucket is copied out with a manifest, and the copy checks out', async () => {
  const storage = await fakeStorage(FILES());
  const dir = mkdtempSync(join(tmpdir(), 'fs-files-'));
  try {
    const manifest = await download({ url: storage.url, key: 'service-key', dir, log: () => {} });
    assert.deepEqual(manifest.files.map((f) => `${f.bucket}/${f.path} ${f.bytes} ${f.type}`), [
      'customer-documents/r-1/fssai.pdf 28 application/pdf', 'delivery-pod/o-1/pod.jpg 9 image/jpeg', 'delivery-pod/o-2/deep/er/pod 2.jpg 6 image/jpeg']);
    assert.deepEqual(readFileSync(join(dir, 'delivery-pod', 'o-1', 'pod.jpg')), jpeg);
    assert.equal(JSON.parse(readFileSync(join(dir, 'manifest.json'), 'utf8')).files.length, 3);
    assert.deepEqual(await verify({ dir }), { files: 3, bytes: 43, problems: [] });

    writeFileSync(join(dir, 'delivery-pod', 'o-1', 'pod.jpg'), 'tampered');
    rmSync(join(dir, 'customer-documents', 'r-1', 'fssai.pdf'));
    writeFileSync(join(dir, 'delivery-pod', 'stray.txt'), 'x');
    assert.deepEqual((await verify({ dir })).problems.sort(), [
      'customer-documents/r-1/fssai.pdf: missing', 'delivery-pod/o-1/pod.jpg: the file does not match the manifest', 'delivery-pod/stray.txt: not in the manifest']);
  } finally { await storage.close(); rmSync(dir, { recursive: true, force: true }); }
});

test('files backup: a wrong key stops the copy; an unsafe file name is skipped and reported, never written outside the folder', async () => {
  const storage = await fakeStorage({ 'delivery-pod': { '../../escape.jpg': { body: jpeg, type: 'image/jpeg' }, 'ok.jpg': { body: jpeg, type: 'image/jpeg' } } });
  const dir = mkdtempSync(join(tmpdir(), 'fs-files-'));
  try {
    await assert.rejects(() => download({ url: storage.url, key: 'wrong', dir, log: () => {} }), /401/);
    const manifest = await download({ url: storage.url, key: 'service-key', dir, log: () => {} });
    assert.deepEqual(manifest.files.map((f) => f.path), ['ok.jpg']);
    assert.equal(manifest.skipped.length, 1);
    assert.equal(existsSync(join(dir, '..', 'escape.jpg')), false);
    assert.equal(existsSync(join(dir, '..', '..', 'escape.jpg')), false);
  } finally { await storage.close(); rmSync(dir, { recursive: true, force: true }); }
});

test('files restore: needs the project host typed out, refuses a damaged copy, and puts every file back where it was', async () => {
  const source = await fakeStorage(FILES());
  const target = await fakeStorage({});
  const dir = mkdtempSync(join(tmpdir(), 'fs-files-'));
  try {
    await download({ url: source.url, key: 'service-key', dir, log: () => {} });
    await assert.rejects(() => restore({ url: target.url, key: 'service-key', dir, log: () => {} }), /add: --confirm 127\.0\.0\.1:\d+/);
    await assert.rejects(() => restore({ url: target.url, key: 'service-key', dir, confirm: source.host, log: () => {} }), /--confirm/, 'the host of another project is not a yes');
    assert.equal(target.seen.length, 0, 'nothing was sent before the confirmation');

    assert.equal(await restore({ url: target.url, key: 'service-key', dir, confirm: target.host, log: () => {} }), 3);
    assert.deepEqual(target.buckets['delivery-pod']['o-2/deep/er/pod 2.jpg'].body, Buffer.from('second'));
    assert.deepEqual(target.buckets['customer-documents']['r-1/fssai.pdf'], { body: pdf, type: 'application/pdf' });

    writeFileSync(join(dir, 'delivery-pod', 'o-1', 'pod.jpg'), 'tampered');
    const before = target.seen.length;
    await assert.rejects(() => restore({ url: target.url, key: 'service-key', dir, confirm: target.host, log: () => {} }), /does not match its manifest/);
    assert.equal(target.seen.length, before, 'a copy that fails its own check uploads nothing');
  } finally { await source.close(); await target.close(); rmSync(dir, { recursive: true, force: true }); }
});

// ---- the staging runner ----
const bash = spawnSync('bash', ['-c', 'echo ok | grep -oP "o\\Kk"'], { encoding: 'utf8' });
const noBash = bash.status === 0 && bash.stdout.trim() === 'k' ? false : 'needs bash with GNU grep (it runs in GitHub Actions; skipped on this machine)';

function runner(envExtra) {
  return spawnSync('bash', [join(ROOT, 'scripts/apply-migrations.sh')], { encoding: 'utf8', env: { PATH: process.env.PATH, ...envExtra } });
}

test('staging runner: refuses the production project whatever form its address takes, before it connects to anything', { skip: noBash }, () => {
  const ref = readFileSync(join(ROOT, 'web/js/core/config.js'), 'utf8').match(/supabaseUrl:\s*'https:\/\/([a-z0-9]+)\.supabase\.co'/)[1];
  for (const url of [
    `postgresql://postgres:pw@db.${ref}.supabase.co:5432/postgres`,
    `postgresql://postgres.${ref}:pw@aws-0-ap-south-1.pooler.supabase.com:6543/postgres`,
    `postgres://postgres.${ref}:pw@aws-0-ap-south-1.pooler.supabase.com:5432/postgres?sslmode=require`,
  ]) {
    const result = runner({ STAGING_DB_URL: url });
    assert.equal(result.status, 3, `${url.replace(/:pw@/, ':…@')} → exit ${result.status}: ${result.stderr}`);
    assert.match(result.stderr, /REFUSED: STAGING_DB_URL points at the production project/);
    assert.ok(!/psql|could not connect|connection/i.test(result.stderr), 'it must refuse before trying to connect');
  }
  const same = runner({ STAGING_DB_URL: 'postgresql://postgres:pw@db.somethingelse.supabase.co:5432/postgres', SUPABASE_DB_URL: 'postgresql://postgres:pw@db.somethingelse.supabase.co:5432/postgres' });
  assert.equal(same.status, 3);
  assert.match(same.stderr, /same as SUPABASE_DB_URL/);
  const none = runner({});
  assert.equal(none.status, 2);
  assert.match(none.stderr, /STAGING_DB_URL is not set/);
});
