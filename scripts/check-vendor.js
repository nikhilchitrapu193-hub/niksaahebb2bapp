// =============================================================================
// check-vendor.js — is the Supabase client we ship a version with a known hole?
//
//   npm run check:vendor
//
// web/vendor/supabase.js is the one piece of third-party code that runs in your
// customers' browsers. It is committed to the repository rather than installed,
// so `npm audit` never looks at it. This asks the public OSV vulnerability
// database (osv.dev — the one Google's osv-scanner uses) about the exact version
// named in web/vendor/README.md, and says how far behind the latest release it is.
//
// Exit code 1 only when a published vulnerability affects the shipped version.
// If the database cannot be reached, it says so and exits 0: "could not check"
// must not be mistaken for "checked and fine", but it must not block work either.
// =============================================================================

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const PACKAGE = '@supabase/supabase-js';

/** The version in the README's table row for supabase.js, e.g. "2.117.2". */
export function vendoredVersion(readme) {
  const row = readme.split('\n').find((line) => /^\|\s*supabase\.js\s*\|/.test(line));
  return row?.split('|')[3]?.trim() ?? null;
}

/** Numeric comparison of dotted versions: -1, 0 or 1. */
export function compareVersions(a, b) {
  const x = String(a).split('.').map(Number);
  const y = String(b).split('.').map(Number);
  for (let i = 0; i < Math.max(x.length, y.length); i += 1) {
    if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) < (y[i] ?? 0) ? -1 : 1;
  }
  return 0;
}

async function main() {
  const readme = readFileSync(fileURLToPath(new URL('../web/vendor/README.md', import.meta.url)), 'utf8');
  const version = vendoredVersion(readme);
  if (!version) { console.error('check:vendor — could not read the version from web/vendor/README.md'); process.exit(1); }
  console.log(`check:vendor — ${PACKAGE} ${version} is the version shipped in web/vendor/supabase.js`);

  let vulns = null;
  try {
    const res = await fetch('https://api.osv.dev/v1/query', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ version, package: { name: PACKAGE, ecosystem: 'npm' } }),
      signal: AbortSignal.timeout(20_000),
    });
    if (res.ok) vulns = (await res.json()).vulns ?? [];
    else console.log(`  could not check: osv.dev answered ${res.status}`);
  } catch (error) {
    console.log(`  could not check: osv.dev was not reachable (${error.message}). This is not the same as "no vulnerabilities".`);
  }

  try {
    const res = await fetch(`https://registry.npmjs.org/${PACKAGE.replace('/', '%2f')}/latest`, { signal: AbortSignal.timeout(20_000) });
    if (res.ok) {
      const latest = (await res.json()).version;
      console.log(compareVersions(version, latest) < 0
        ? `  newer release available: ${latest}. Upgrading is described in web/vendor/README.md; it is a decision, not an emergency, unless a vulnerability is listed below.`
        : '  this is the latest release.');
    }
  } catch { /* the latest version is information only */ }

  if (vulns === null) return;
  if (vulns.length === 0) { console.log('  OK: no published vulnerability affects this version.'); return; }
  console.error(`  ${vulns.length} published vulnerabilit${vulns.length === 1 ? 'y affects' : 'ies affect'} this version:`);
  for (const v of vulns) console.error(`    ${v.id}: ${v.summary ?? '(no summary)'}  https://osv.dev/vulnerability/${v.id}`);
  console.error('  Upgrade web/vendor/supabase.js (web/vendor/README.md), update its version and SHA-256, run npm test.');
  process.exit(1);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await main();
