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

// ---------- Views record, staging, backups (migrations 036-038) ----------


test('every admin screen is classified for the views record: it shows people\'s details (opening it is recorded) or it does not', () => {
  const main = readFileSync(join(WEB, 'js/pages/admin/main.js'), 'utf8');
  const routes = [...main.matchAll(/^\s*'(#[a-z-]+)':\s*guard\(/gm)].map((m) => m[1]);
  assert.ok(routes.length >= 30, `found only ${routes.length} routes: has admin/main.js changed shape?`);
  // Read from the source (this file runs without a browser or a database client to import it with).
  const source = readFileSync(join(WEB, 'js/core/access-log.js'), 'utf8');
  const personal = source.match(/export const PERSONAL_SCREENS = Object\.freeze\(\{([\s\S]*?)\}\);/)[1];
  const other = source.match(/export const OTHER_SCREENS = Object\.freeze\(\[([\s\S]*?)\]\);/)[1];
  const classified = new Set([...[...personal.matchAll(/'(#[a-z-]+)':/g)].map((m) => m[1]), ...[...other.matchAll(/'(#[a-z-]+)'/g)].map((m) => m[1])]);
  assert.deepEqual(routes.filter((route) => !classified.has(route)), [],
    'a new admin screen must be added to PERSONAL_SCREENS or OTHER_SCREENS in web/js/core/access-log.js');
  assert.deepEqual([...classified].filter((route) => !routes.includes(route)), [], 'access-log.js lists a screen that no longer exists');
  assert.match(main, /onRoute:[^\n]*noteScreen\(key\)/, 'the router must report every screen change');
  assert.match(main, /startAccessLog\(\)/);
});

test('only the admin app switches the views record on', () => {
  const users = files.filter((f) => f.endsWith('.js') && /startAccessLog\(\)|enableAccessLog\(\)/.test(readFileSync(f, 'utf8')))
    .map((f) => f.slice(WEB.length + 1).split(sep).join('/')).sort();
  assert.deepEqual(users, ['js/core/access-log.js', 'js/core/api.js', 'js/pages/admin/main.js']);
});

test('production is the first backend in config.js, and a staging backend is allowed by the security policy before it is used', async () => {
  const source = readFileSync(join(WEB, 'js/core/config.js'), 'utf8');
  const { BACKENDS } = await import('../web/js/core/config.js');
  const first = source.match(/supabaseUrl:\s*'([^']+)'/)[1];
  assert.equal(first, BACKENDS.production.supabaseUrl, 'keep-alive.yml and files-backup.yml read the FIRST supabaseUrl in config.js: production must stay first');
  const headers = readFileSync(join(WEB, '_headers'), 'utf8');
  for (const [name, backend] of Object.entries(BACKENDS)) {
    if (!backend.supabaseUrl) continue;
    assert.match(backend.supabaseKey, /^sb_publishable_|^eyJ/, `${name}: the key in config.js must be the publishable one`);
    const origin = new URL(backend.supabaseUrl).origin;
    assert.ok(headers.includes(origin), `${name}: ${origin} is in config.js but not allowed in web/_headers (connect-src and img-src), so that copy of the site could not reach its database`);
    assert.ok(headers.includes(origin.replace('https://', 'wss://')), `${name}: ${origin.replace('https://', 'wss://')} is missing from connect-src in web/_headers`);
  }
  const client = readFileSync(join(WEB, 'js/core/supabase.js'), 'utf8');
  assert.match(client, /if \(!config\.supabaseUrl \|\| !config\.supabaseKey\)[\s\S]*throw new Error/, 'a staging address with no staging backend must stop, never fall back to production');
});

test('the workflows that read config.js take the first address, and none of them carries a secret', () => {
  const dir = join(ROOT, '.github/workflows');
  for (const name of ['keep-alive.yml', 'files-backup.yml']) {
    assert.match(readFileSync(join(dir, name), 'utf8'), /supabaseUrl:\\s\*'\\K\[\^'\]\+" web\/js\/core\/config\.js \| head -1/, `${name} must take the first supabaseUrl (production)`);
  }
  for (const name of readdirSync(dir)) {
    const text = readFileSync(join(dir, name), 'utf8');
    assert.ok(!/sb_secret_[A-Za-z0-9]|eyJhbGciOi|postgres(ql)?:\/\/[^\s'"$]*:[^\s'"$@]+@/.test(text), `${name} contains what looks like a key or a connection string: secrets go in GitHub secrets`);
  }
  const staging = readFileSync(join(dir, 'staging.yml'), 'utf8');
  assert.match(staging, /bash scripts\/apply-migrations\.sh/);
  assert.match(staging, /branches: \[staging\]/);
  const runner = readFileSync(join(ROOT, 'scripts/apply-migrations.sh'), 'utf8');
  assert.match(runner, /web\/js\/core\/config\.js/, 'the runner must read the production reference from config.js, not carry its own copy');
  assert.equal((runner.match(/REFUSED:/g) ?? []).length >= 4, true, 'the refusals to touch production must stay');
});

// ---------- 24 Dec 2026: who may read the site by machine, who owns it, and the delete tool's numbers ----------

test('robots.txt turns AI crawlers away by name, keeps ordinary search, and points at a sitemap on the real address', () => {
  const robots = readFileSync(join(WEB, 'robots.txt'), 'utf8');
  const start = robots.indexOf('# BEGIN AI CRAWLERS');
  const end = robots.indexOf('# END AI CRAWLERS');
  assert.ok(start >= 0 && end > start, 'the marked block that "npm run robots:update" rewrites is missing');
  const block = robots.slice(start, end);
  const names = [...block.matchAll(/^User-agent: (.+)$/gm)].map((m) => m[1]);
  assert.ok(names.length >= 100, `only ${names.length} AI crawlers are named; the open list has over 150`);
  for (const name of ['GPTBot', 'ChatGPT-User', 'ClaudeBot', 'Claude-User', 'Claude-Code', 'CCBot', 'Google-Extended', 'PerplexityBot', 'Bytespider', 'meta-externalagent', 'Applebot-Extended']) {
    assert.ok(names.includes(name), `${name} is not turned away`);
  }
  assert.match(block, /\nDisallow: \/\n$/, 'the block must end by refusing the whole site');
  for (const name of ['Googlebot', 'bingbot', 'Applebot', 'facebookexternalhit', '*']) {
    assert.ok(!names.includes(name), `${name} must not be in the AI block: it is ordinary search or a link preview`);
  }
  const rest = robots.slice(end);
  assert.match(rest, /User-agent: \*\nContent-Signal: search=yes, ai-input=no, ai-train=no\nAllow: \/\n/);
  for (const path of ['/admin/', '/restaurant/', '/delivery/', '/appatlas/', '/invoice.html', '/statement.html', '/po.html', '/reset.html']) {
    assert.ok(rest.includes(`Disallow: ${path}\n`), `${path} must stay out of search results`);
  }
  const sitemapUrl = rest.match(/^Sitemap: (https:\/\/[^\s]+)$/m)?.[1];
  assert.ok(sitemapUrl, 'robots.txt needs a Sitemap line');
  const host = new URL(sitemapUrl).host;
  const sitemap = readFileSync(join(WEB, 'sitemap.xml'), 'utf8');
  const locs = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => m[1]);
  assert.ok(locs.length >= 5);
  for (const loc of locs) {
    assert.equal(new URL(loc).host, host, `${loc} is not on the address robots.txt names`);
    assert.ok(!/\/(admin|restaurant|delivery)\//.test(new URL(loc).pathname), `${loc} is listed in the sitemap but robots.txt keeps it out`);
  }
  // The same address is the first one the database treats as ours (migration 041), so a move of the site is one change in each.
  const migration = readFileSync(join(ROOT, 'supabase/migrations/20261224000003_site_addresses_and_stored_keys.sql'), 'utf8');
  assert.ok(migration.includes(`default array['${host}',`), `site_hosts in migration 041 does not start with ${host}`);
});

test('no placeholder address is left anywhere in the site', () => {
  for (const file of [...files, join(WEB, 'robots.txt'), join(WEB, 'sitemap.xml')]) {
    assert.ok(!/YOUR-DOMAIN|example\.com\/sitemap/i.test(readFileSync(file, 'utf8')), `${file} still has a placeholder address`);
  }
});

test('nothing in the shipped site trips the launch checklist\'s placeholder scan (npm run check:launch)', () => {
  // The launch checklist is run by hand, so a hint that used "example.com" as its example went out unnoticed and
  // the checklist then reported "placeholder details still in the website". This runs the same scan in every build.
  const script = readFileSync(join(ROOT, 'scripts/check-launch.js'), 'utf8');
  const listed = script.match(/const PLACEHOLDERS = (\[[^\n]*\]);/);
  assert.ok(listed, 'scripts/check-launch.js still declares PLACEHOLDERS on one line');
  const patterns = [...listed[1].matchAll(/\/((?:[^\/\\]|\\.)+)\/([a-z]*)/g)].map((m) => new RegExp(m[1], m[2]));
  assert.ok(patterns.length >= 5, 'every pattern of the checklist was read');
  const shipped = walk(WEB).filter((file) => /\.(js|html|css)$/.test(file) && !file.includes(`${sep}vendor${sep}`));
  assert.ok(shipped.length > 50, 'the scan reads the whole site');
  for (const file of shipped) {
    const text = readFileSync(file, 'utf8').replace(/placeholder=(["'])(?:(?!\1).)*\1/g, '');   // a hint inside an input is meant to be there
    for (const pattern of patterns) assert.ok(!pattern.test(text), `${file.replace(ROOT + sep, '')} contains ${pattern}: the launch checklist would call it a placeholder`);
  }
});

test('the repository says who owns it: a licence file that grants nothing, and package.json that agrees', () => {
  const licence = readFileSync(join(ROOT, 'LICENSE'), 'utf8');
  assert.match(licence, /All rights reserved/);
  assert.match(licence, /No licence is granted/);
  assert.match(licence, /artificial-intelligence system/);
  assert.match(licence, /supabase-js, MIT/, 'third-party parts keep their own licences and must be named');
  const pkg = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8'));
  assert.equal(pkg.private, true, 'private: true stops an accidental npm publish');
  assert.equal(pkg.license, 'UNLICENSED');
  for (const page of ['index.html', 'page.html']) {
    assert.match(readFileSync(join(WEB, page), 'utf8'), /id="footer-rights">© Fresh Supply\. All rights reserved\.</, `${page} needs the rights line in its footer`);
  }
});

test('the delete tool shows the same keep-periods the database enforces', async () => {
  const { RETENTION_KINDS } = await import('../web/js/core/config.js');
  const sql = readFileSync(join(ROOT, 'supabase/migrations/20261224000002_retention_tool.sql'), 'utf8');
  const rule = sql.match(/select case p_kind ([^;]+) end;/)?.[1] ?? '';
  const inDatabase = Object.fromEntries([...rule.matchAll(/when '(\w+)' then (\d+)/g)].map((m) => [m[1], Number(m[2])]));
  assert.deepEqual(Object.fromEntries(Object.entries(RETENTION_KINDS).map(([kind, k]) => [kind, k.minDays])), inDatabase);
  assert.ok(!('orders' in inDatabase) && !('audit_log' in inDatabase) && !('payments' in inDatabase));
});

test('the driver app never puts the customer\'s number on the page, and the admin app never embeds a delivery code in a list', () => {
  const driver = readFileSync(join(WEB, 'js/pages/delivery/main.js'), 'utf8');
  assert.ok(!/contact_phone/.test(driver), 'the driver app must ask delivery_contact() for the number at the tap, not read it from the order row');
  assert.match(driver, /deliveryContact\(/);
  const orders = readFileSync(join(WEB, 'js/pages/admin/orders.js'), 'utf8');
  assert.ok(!/deliveryCode\(/.test(orders), 'office staff look a code up with revealDeliveryCode(), which records it');
  assert.match(orders, /revealDeliveryCode\(order\)/);
});

test('the only place that reads a number or a code off the order row is the one-update-behind fallback in api.js', () => {
  // Until migration 039 is on the database there is no look-up function, and the rows still carry what they always
  // did. api.js falls back to the row in exactly that case (the answer is "no such function") and in no other.
  const api = readFileSync(join(WEB, 'js/core/api.js'), 'utf8');
  const reveal = api.match(/export async function revealDeliveryCode[\s\S]*?\n}\n/)?.[0] ?? '';
  const contact = api.match(/export async function deliveryContact[\s\S]*?\n}\n/)?.[0] ?? '';
  assert.match(reveal, /if \(error && missingFunction\(error\)\) return \{ code: deliveryCode\(order\), recorded: false \}/);
  assert.match(contact, /if \(error && missingFunction\(error\)\) return \{ phone: order\.contact_phone \?\? null/);
  assert.equal(api.match(/contact_phone/g).length, 1, 'the data layer names contact_phone in one place only: that fallback');
  assert.ok(!/contact_phone/.test(api.match(/const TRIP_SELECT[\s\S]*?;/)[0]), 'the trip list (which the driver app loads) asks for no customer numbers');
});

test('nothing stored inside the database says what the tripwire table is for', () => {
  // The explanation belongs in the migrations' comments (stripped before they are applied), the ADR and the runbook.
  // A function body, a table comment or a default is stored in the database and would be in a stolen copy of it.
  // (The SQL suite checks the built database the same way, T88b.)
  for (const name of readdirSync(join(ROOT, 'supabase/migrations')).filter((f) => f.startsWith('20261224'))) {
    const sql = readFileSync(join(ROOT, 'supabase/migrations', name), 'utf8');
    for (const [, body] of sql.matchAll(/\bas \$\$([\s\S]*?)\n\$\$;/g)) {
      const hit = body.match(/decoy|canary|tripwire|honeypot/i);
      assert.ok(!hit, `${name}: a function body says "${hit?.[0]}"`);
    }
    assert.ok(!/comment on (table|column) public\.service_credentials/i.test(sql), `${name}: a comment on service_credentials is stored with it`);
  }
});
