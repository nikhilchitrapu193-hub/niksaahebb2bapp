// =============================================================================
// headers-file.js — reads web/_headers the way Cloudflare Pages does.
//
// web/_headers is where the site's security headers live (the content security
// policy above all). Two things use this reader so that file stays the single
// source of truth:
//   * the dev server sends the same headers locally, so a screen the policy
//     would break breaks on your machine first, not on the live site;
//   * tests check the policy says what the app needs and nothing looser.
// Format: a path pattern on its own line, then indented "Name: value" lines.
// A trailing * matches anything; every matching block applies, in file order.
// =============================================================================

/** [{ pattern, headers: [[name, value], …] }] */
export function parseHeadersFile(text) {
  const rules = [];
  let current = null;
  for (const raw of String(text).split(/\r?\n/)) {
    if (!raw.trim() || raw.trim().startsWith('#')) continue;
    if (!/^\s/.test(raw)) { current = { pattern: raw.trim(), headers: [] }; rules.push(current); continue; }
    const at = raw.indexOf(':');
    if (current && at > 0) current.headers.push([raw.slice(0, at).trim(), raw.slice(at + 1).trim()]);
  }
  return rules;
}

/** Does a _headers pattern ("/*", "/appatlas/*", "/robots.txt") cover this path? */
export function patternMatches(pattern, pathname) {
  return pattern.endsWith('*') ? pathname.startsWith(pattern.slice(0, -1)) : pattern === pathname;
}

/** The headers a path is served with: { 'Header-Name': 'value' }. */
export function headersFor(rules, pathname) {
  const out = {};
  for (const rule of rules) {
    if (patternMatches(rule.pattern, pathname)) for (const [name, value] of rule.headers) out[name] = value;
  }
  return out;
}

/** A Content-Security-Policy value as { directive: [sources…] }. */
export function parsePolicy(value) {
  return Object.fromEntries(String(value ?? '').split(';').map((part) => part.trim()).filter(Boolean)
    .map((part) => { const [name, ...sources] = part.split(/\s+/); return [name, sources]; }));
}
