// Static checks: every file referenced by the HTML pages and every relative
// ES-module import actually exists. Catches typos that only show up in a browser.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, existsSync, statSync } from 'node:fs';
import { join, dirname, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const WEB = resolve(dirname(fileURLToPath(import.meta.url)), '../web');

function walk(dir) {
  return readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    return statSync(full).isDirectory() ? walk(full) : [full];
  });
}
// path.sep: on Windows the folder is web\vendor, not web/vendor.
const files = walk(WEB).filter((f) => !f.includes(`${sep}vendor${sep}`));

test('HTML pages reference existing scripts and stylesheets', () => {
  for (const page of files.filter((f) => f.endsWith('.html'))) {
    const source = readFileSync(page, 'utf8');
    for (const [, ref] of source.matchAll(/(?:src|href)="([^"#]+)"/g)) {
      if (/^(https?:|mailto:|tel:)/.test(ref)) continue;
      assert.ok(existsSync(resolve(dirname(page), ref.split('?')[0])), `${page} references missing ${ref}`);   // page.html?slug=… (019)
    }
  }
});

// The page tests build their own DOM, so they never load these HTML files. A shell missing
// the vendored client or the #app-header / #view mount points shows a blank page in the
// browser while every other test passes (this happened on 2026-10-28).
test('app shells load the Supabase client and have the header and view mount points', () => {
  for (const role of ['admin', 'restaurant', 'delivery']) {
    const source = readFileSync(join(WEB, role, 'index.html'), 'utf8');
    const vendor = source.indexOf('vendor/supabase.js');
    const module = source.indexOf(`js/pages/${role}/main.js`);
    assert.ok(vendor !== -1 && vendor < module, `${role}/index.html must load ../vendor/supabase.js before main.js`);
    assert.match(source, /id="app-header"/, `${role}/index.html needs <header id="app-header">`);
    assert.match(source, /id="view"/, `${role}/index.html needs <main id="view">`);
    assert.match(source, /css\/components\.css/, `${role}/index.html must load components.css`);
  }
});

test('relative JS imports resolve to real files', () => {
  for (const file of files.filter((f) => f.endsWith('.js'))) {
    const source = readFileSync(file, 'utf8');
    for (const [, ref] of source.matchAll(/from\s+'(\.[^']+)'/g)) {
      assert.ok(existsSync(resolve(dirname(file), ref)), `${file} imports missing ${ref}`);
    }
  }
});

test('no secret keys are shipped to the browser', () => {
  for (const file of files) {
    const source = readFileSync(file, 'utf8');
    assert.ok(!/service_role|sb_secret_/.test(source), `${file} mentions a secret key`);
  }
});

// A page's static HTML is what a search engine indexes, what shows on a slow
// connection before any script runs, and what remains if the data call fails.
// An invented GSTIN, FSSAI number, phone or email must never be sitting there:
// real-looking contact details that belong to nobody are worse than none at all.
// (18 Dec 2026: the home page shipped "GSTIN 36XXXXXXXXXXXXX" and
// "help@example.com" for weeks, and the live site served both.)
test('no invented contact or company details are shipped in any page', () => {
  const INVENTED = [
    [/\bhelp@example\.com\b/i, 'an example.com address'],
    [/\+?91[\s-]?0{5}[\s-]?0{5}/, 'a made-up phone number'],
    [/GSTIN\s*[0-9]{0,2}X{3,}/i, 'a made-up GSTIN'],
    [/FSSAI[^<\n]{0,20}0{8,}/i, 'a made-up FSSAI number'],
    [/Your Company\b/i, 'a placeholder company name'],
    [/Address line\b/i, 'a placeholder address'],
  ];
  for (const file of files) {
    if (file.endsWith('.test.js')) continue;
    const source = readFileSync(file, 'utf8');
    for (const [pattern, what] of INVENTED) {
      const hit = source.match(pattern);
      assert.ok(!hit, `${file} ships ${what} (${hit?.[0]}). Leave it empty and fill it from company settings.`);
    }
  }
});

// Migration 026: a visitor (anon) may read only the granted columns. The public pages must ask
// for exactly those, or the database refuses the whole request and the home page shows nothing.
test('public pages read only the columns granted to visitors (migration 026)', () => {
  const api = readFileSync(join(WEB, 'js/core/api.js'), 'utf8');
  const migration = readFileSync(resolve(WEB, '../supabase/migrations/20261214000001_security_hardening.sql'), 'utf8');
  const list = (text) => text.split(',').map((c) => c.trim()).filter(Boolean).sort();
  for (const [constant, table] of [['PUBLIC_PRODUCT_COLUMNS', 'products'], ['PUBLIC_SECTOR_COLUMNS', 'sectors']]) {
    const inApi = api.match(new RegExp(`const ${constant} = '([^']+)'`))[1];
    const granted = migration.match(new RegExp(`grant select \\(([^)]+)\\)\\s+on public\\.${table} to anon`))[1];
    assert.deepEqual(list(inApi), list(granted), `${constant} and the anon grant on ${table} differ`);
  }
  for (const page of ['js/pages/landing.js', 'js/pages/login.js']) {
    const source = readFileSync(join(WEB, page), 'utf8');
    assert.ok(!/\blist(Products|Sectors)\b/.test(source), `${page} must use listPublicProducts / listPublicSectors (select * is refused for visitors)`);
  }
});

// The /appatlas/ guard runs on the host, outside web/, so it carries its own copy of the two public values.
test('the appatlas guard points at the same Supabase project as config.js', () => {
  const guard = readFileSync(resolve(WEB, '../functions/appatlas/_middleware.js'), 'utf8');
  const cfg = readFileSync(join(WEB, 'js/core/config.js'), 'utf8');
  for (const [constant, key] of [['SUPABASE_URL', 'supabaseUrl'], ['SUPABASE_KEY', 'supabaseKey']]) {
    const inGuard = guard.match(new RegExp(`const ${constant} = '([^']+)'`))[1];
    const inConfig = cfg.match(new RegExp(`${key}: '([^']+)'`))[1];
    assert.equal(inGuard, inConfig, `${constant} differs from config.${key}`);
  }
  assert.ok(!/service_role|sb_secret_/.test(guard), 'no secret key in the guard');
});

// Pages that open in a new tab (invoice, statement, purchase order) have no history: a plain
// history.back() leaves a phone user stuck. They must use the shared Back (web/js/core/back.js).
test('stand-alone pages have a working Back: data-back wired by back.js, never a bare history.back()', () => {
  for (const page of ['invoice', 'po', 'statement']) {
    const markup = readFileSync(join(WEB, `${page}.html`), 'utf8');
    assert.ok(/data-back/.test(markup), `${page}.html has no Back button`);
    assert.ok(!/history\.back\(\)/.test(markup), `${page}.html still calls history.back() directly`);
    assert.ok(/wireBack\(\)/.test(readFileSync(join(WEB, `js/pages/${page}.js`), 'utf8')), `${page}.js does not wire Back`);
  }
  for (const page of ['page', 'reset']) {
    assert.ok(/wireBack\(\)/.test(readFileSync(join(WEB, `js/pages/${page}.js`), 'utf8')), `${page}.js does not wire Back`);
  }
  assert.ok(/id="nav-back"/.test(readFileSync(join(WEB, 'js/core/shell.js'), 'utf8')), 'the app header has no Back button');
});

// -----------------------------------------------------------------------------
// The content security policy (web/_headers) and the things it depends on.
// The policy was tested in a real browser when it was written; these keep it
// true: a new inline handler, a page without the error reporter, a rebuilt
// Knowledge Base whose script no longer matches — each fails here, not on the
// live site.
// -----------------------------------------------------------------------------
const { parseHeadersFile, headersFor, parsePolicy, patternMatches } = await import('../scripts/headers-file.js');
const { createHash } = await import('node:crypto');
const ROOT = resolve(WEB, '..');
const headerRules = parseHeadersFile(readFileSync(join(WEB, '_headers'), 'utf8'));
const policy = parsePolicy(headersFor(headerRules, '/admin/index.html')['Content-Security-Policy']);
const htmlPages = files.filter((f) => f.endsWith('.html') && !f.includes(`${sep}appatlas${sep}`));

test('the headers file reader matches Cloudflare: comments ignored, every matching block applies', () => {
  const rules = parseHeadersFile('# note\n/*\n  A: 1\n  B: x: y\n\n/docs/*\n  A: 2\n');
  assert.deepEqual(headersFor(rules, '/docs/a.html'), { A: '2', B: 'x: y' });
  assert.deepEqual(headersFor(rules, '/index.html'), { A: '1', B: 'x: y' });
  assert.ok(patternMatches('/robots.txt', '/robots.txt') && !patternMatches('/robots.txt', '/robots.txt.bak'));
  assert.deepEqual(parsePolicy("default-src 'self'; img-src 'self' data:"), { 'default-src': ["'self'"], 'img-src': ["'self'", 'data:'] });
});

test('every page is served with a content security policy that allows no inline script, no eval and no outside script', () => {
  for (const path of ['/', '/index.html', '/admin/index.html', '/restaurant/login.html', '/invoice.html', '/appatlas/out/index.html']) {
    assert.ok(headersFor(headerRules, path)['Content-Security-Policy'], `${path} has no Content-Security-Policy`);
  }
  assert.deepEqual(policy['default-src'], ["'self'"]);
  const scripts = policy['script-src'];
  assert.ok(scripts.includes("'self'"));
  for (const loose of ["'unsafe-inline'", "'unsafe-eval'", "'unsafe-hashes'", '*', 'https:', 'http:', 'data:', 'blob:']) {
    assert.ok(!scripts.includes(loose), `script-src must not contain ${loose}`);
  }
  // Besides 'self', exactly one thing: the Knowledge Base script, by hash (checked below).
  assert.deepEqual(scripts.filter((s) => s !== "'self'").map((s) => s.slice(0, 8)), ["'sha256-"]);
  assert.deepEqual(policy['object-src'], ["'none'"]);
  assert.deepEqual(policy['base-uri'], ["'self'"]);
  assert.deepEqual(policy['frame-ancestors'], ["'self'"]);
  assert.deepEqual(policy['form-action'], ["'self'"]);
});

test('the policy lets the app reach its own Supabase project and nowhere else', async () => {
  const { config } = await import('../web/js/core/config.js');
  const host = new URL(config.supabaseUrl).host;
  assert.deepEqual([...policy['connect-src']].sort(), ["'self'", `https://${host}`, `wss://${host}`].sort());
  assert.ok(policy['img-src'].includes(`https://${host}`), 'product photos come from Supabase storage');
  assert.ok(policy['img-src'].includes('data:'), 'the two-step QR code is a data: image');
  assert.ok(policy['frame-src'].includes('blob:'), 'the Knowledge Base opens as a blob: page inside the admin app');
});

test('online payments cannot be switched on without the policy allowing the payment page', async () => {
  const { config } = await import('../web/js/core/config.js');
  if (!config.razorpayKeyId) return;   // off today: nothing from Razorpay may load, which is what the policy says
  assert.ok(policy['script-src'].includes('https://checkout.razorpay.com'),
    'config.js has a Razorpay key, but web/_headers does not allow https://checkout.razorpay.com in script-src (see the note at the top of that file)');
  assert.ok(policy['frame-src'].some((s) => s.includes('razorpay.com')), 'frame-src must allow the Razorpay checkout frame');
});

test('the one inline script the policy allows is the Knowledge Base viewer, and the hash is current', async () => {
  const { inlineScriptHash } = await import('../tools/appatlas/lib/site.js');
  const allowed = policy['script-src'].find((s) => s.startsWith("'sha256-")).slice(1, -1);
  assert.equal(allowed, inlineScriptHash(), 'web/_headers has an old hash for the Knowledge Base script — run: npm run atlas');
  // …and the page that is actually deployed carries that same script.
  const built = readFileSync(join(ROOT, 'docs/appatlas/out/index.html'), 'utf8');
  const inline = [...built.matchAll(/<script>([\s\S]*?)<\/script>/g)].map((m) => m[1]);
  assert.equal(inline.length, 1, 'the Knowledge Base page should contain exactly one inline script');
  assert.equal(`sha256-${createHash('sha256').update(inline[0], 'utf8').digest('base64')}`, allowed,
    'docs/appatlas/out/index.html was built from different viewer code than web/_headers allows — run: npm run atlas, then copy appatlas/out/index.html and knowledge-graph.json into docs/appatlas/out/');
});

test('no page has an inline script or an inline event handler (the policy would refuse them)', () => {
  for (const page of htmlPages) {
    const source = readFileSync(page, 'utf8');
    assert.ok(!/<script(?![^>]*\bsrc=)[^>]*>/i.test(source), `${page} has an inline <script>`);
    assert.ok(!/\son[a-z]+\s*=\s*["']/i.test(source), `${page} has an inline on…= handler`);
    assert.ok(!/href\s*=\s*["']\s*javascript:/i.test(source), `${page} has a javascript: link`);
  }
});

test('no template builds an inline handler, a javascript: link or a string to evaluate', () => {
  for (const file of files.filter((f) => f.endsWith('.js'))) {
    const source = readFileSync(file, 'utf8').replace(/\/\/.*$/gm, '').replace(/\/\*[\s\S]*?\*\//g, '');
    assert.ok(!/\son(click|change|submit|input|load|error|key\w+|focus|blur|mouse\w+|touch\w+|pointer\w+)\s*=\s*["'$\\]/i.test(source), `${file} writes an inline on…= handler into markup`);
    assert.ok(!/["'`]\s*javascript:/i.test(source), `${file} builds a javascript: link`);
    assert.ok(!/\beval\s*\(|new\s+Function\s*\(/.test(source), `${file} evaluates a string as code`);
  }
});

test('every page loads the error reporter before its own script', () => {
  for (const page of htmlPages) {
    const source = readFileSync(page, 'utf8');
    const reporter = source.search(/<script[^>]*src="[^"]*js\/core\/errors\.js"/);
    const own = source.search(/<script[^>]*src="[^"]*js\/pages\//);
    assert.ok(reporter > -1, `${page} does not load js/core/errors.js`);
    assert.ok(reporter < own, `${page} must load the error reporter before its own module`);
  }
});

test('print buttons are wired by back.js (data-print), never an inline handler', () => {
  for (const name of ['invoice.html', 'po.html', 'statement.html']) {
    assert.match(readFileSync(join(WEB, name), 'utf8'), /<button[^>]*\bdata-print\b/, `${name} needs a data-print button`);
  }
  assert.match(readFileSync(join(WEB, 'js/core/back.js'), 'utf8'), /\[data-print\]/);
});

// The Supabase client is the one file here nobody on this project wrote. It runs
// with the full power of the page, on every page. If it changes, that must be a
// decision — an upgrade, recorded in web/vendor/README.md — not an accident or
// something slipped into a commit.
test('the vendored Supabase client is byte-for-byte the release named in web/vendor/README.md', () => {
  // Git on Windows may check the file out with CRLF line endings; the published file has LF.
  const published = readFileSync(join(WEB, 'vendor/supabase.js'), 'utf8').replace(/\r\n/g, '\n');
  const digest = createHash('sha256').update(published, 'utf8').digest('hex');
  const readme = readFileSync(join(WEB, 'vendor/README.md'), 'utf8');
  assert.ok(readme.includes(digest), `web/vendor/supabase.js has changed (sha256 ${digest}). If you upgraded it on purpose, update the version and SHA-256 in web/vendor/README.md.`);
});

// Customer quotes on the home page are placeholders until real customers agree
// to be quoted. Placeholders must never be visible: that is passing invented
// endorsements off as real.
test('placeholder customer quotes on the home page stay hidden', () => {
  const home = readFileSync(join(WEB, 'index.html'), 'utf8');
  const section = home.match(/<section[^>]*id="testimonials"[^>]*>/);
  if (!section) return;   // the section was removed altogether: fine
  if (/\bdata-placeholder\b/.test(section[0])) {
    assert.match(section[0], /\bhidden\b/, 'the testimonials are still placeholders (data-placeholder) but the section is visible');
  }
  assert.ok(!/<strong>\s*\d+\+\s*<\/strong>\s*<span>products listed/.test(home), 'the "products listed" tile must come from the catalogue, not a typed number');
});
