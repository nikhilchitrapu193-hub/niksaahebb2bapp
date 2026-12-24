// =============================================================================
// errors.js — when a page breaks in someone's browser, write it down.
//
// Customers rarely report a fault; they just stop ordering. This listens for
// the three ways a page can fail quietly — a script error, a promise nobody
// caught, and something the content security policy refused to load — and sends
// one short line to the database (log_client_error, migration 033). Admins see
// them under Audit log → App errors, and on the dashboard when there are any.
//
// Limits, on purpose: at most 5 reports per page load, each one once, nothing
// from browser extensions, no personal data — the message, the file and line,
// and the page address without its query string. The database caps it again
// per network address, so this cannot be used to fill the table.
// =============================================================================

import { logClientError, noteSiteAddress } from './api.js';
import { showEnvironmentBanner } from './environment.js';

// Every page loads this module, so this is also where a staging copy announces itself (environment.js)…
showEnvironmentBanner();
// …and where the database is told which address the app was opened from (migration 041). A copy of this site
// running on somebody else's address shows up under Settings → Security & privacy and raises an alert.
noteSiteAddress();

const MAX_PER_PAGE = 5;
const seen = new Set();
let sent = 0;

/** The page address without ?query or #hash: enough to find the screen, nothing personal. */
export function pageLabel(loc = globalThis.location) {
  return `${loc?.pathname ?? ''}${loc?.hash ? loc.hash.split('?')[0] : ''}`.slice(0, 200);
}

/** True for faults that are not ours to fix: extensions, and scripts from other sites the browser will not describe. */
export function ignorable(message, source) {
  const text = `${message ?? ''} ${source ?? ''}`;
  return /^(chrome|moz|safari|safari-web)-extension:/i.test(String(source ?? ''))
    || /extension:\/\//i.test(text)
    || /^Script error\.?$/i.test(String(message ?? '').trim())
    || /ResizeObserver loop/i.test(text);
}

/**
 * Things the policy blocks on purpose, that are not a fault and not an attack. Cloudflare adds its visitor-counting
 * script to pages of a free domain unless that is switched off in its dashboard (docs/deployment.md); the policy
 * refuses it, which is what we want, and a line in the error log for every page view would bury real faults.
 */
export function expectedBlock(blockedUri) {
  return /^https:\/\/static\.cloudflareinsights\.com\//i.test(String(blockedUri ?? ''));
}

/** Report one fault (deduplicated, capped). Returns true if it was sent. Exported for tests. */
export function report(kind, message, source) {
  const text = String(message ?? '').trim();
  if (!text || ignorable(text, source)) return false;
  const key = `${kind}|${text}|${source ?? ''}`;
  if (seen.has(key) || sent >= MAX_PER_PAGE) return false;
  seen.add(key);
  sent += 1;
  logClientError(kind, text, source ? String(source).slice(0, 300) : null, pageLabel());
  return true;
}

/** Start listening. Safe to call more than once per page. */
export function startErrorReporting(target = globalThis.window) {
  if (!target || target.__fsErrorReporting) return;
  target.__fsErrorReporting = true;
  target.addEventListener('error', (event) => {
    // Only script errors: a picture that fails to load is not a fault in the app.
    if (!event?.message) return;
    report('error', event.message, event.filename ? `${event.filename}:${event.lineno ?? 0}:${event.colno ?? 0}` : null);
  });
  target.addEventListener('unhandledrejection', (event) => {
    const reason = event?.reason;
    report('rejection', reason?.message ?? String(reason ?? ''), reason?.stack ? String(reason.stack).split('\n')[1]?.trim() : null);
  });
  // The browser tells us what the content security policy refused. In normal
  // use this never fires; if it does, either a page needs something the policy
  // does not allow, or something tried to load that should not have.
  target.document?.addEventListener('securitypolicyviolation', (event) => {
    if (expectedBlock(event.blockedURI)) return;
    report('csp', `Blocked ${event.effectiveDirective || event.violatedDirective}: ${event.blockedURI || 'inline'}`,
      event.sourceFile ? `${event.sourceFile}:${event.lineNumber ?? 0}` : null);
  });
}

/** For tests: forget what was reported. */
export function resetErrorReporting() {
  seen.clear();
  sent = 0;
}

// Loaded by its own <script type="module"> tag on every page, ahead of the
// page's own module, so a page whose script fails to start is still reported.
if (typeof window !== 'undefined') startErrorReporting(window);
