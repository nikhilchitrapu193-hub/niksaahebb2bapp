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
