// =============================================================================
// back.js — one "go back" that always goes somewhere.
//
// history.back() alone does nothing on a page that was opened in a new tab
// (an invoice, a statement, a purchase order): the tab has no history, and on
// a phone the person is stuck. goBack() steps back when there is a page to step
// back to; otherwise it closes the tab (which returns to the app underneath),
// and if the browser will not close it, opens `fallback`.
// Mark any element with data-back (optionally data-back="<url>") and call
// wireBack() once on the page. The same call wires [data-print] buttons.
// =============================================================================

import { webRoot } from './config.js';

/** Where "back" lands when there is no history and the tab cannot close: the page that linked here, else the home page. */
export function backFallback(doc = document) {
  try {
    const from = new URL(doc.referrer);
    if (from.origin === location.origin && from.href !== location.href) return from.href;
  } catch { /* no referrer */ }
  return webRoot;
}

export function goBack(fallback = backFallback(), win = window) {
  if (win.history.length > 1) { win.history.back(); return 'history'; }
  win.close();
  // Still here a moment later = the browser refused to close a tab it did not open by script.
  win.setTimeout(() => { if (!win.closed) win.location.assign(fallback); }, 250);
  return 'close';
}

/**
 * Make every [data-back] under `root` call goBack(), and every [data-print]
 * open the print dialog. (Print used to be an onclick="print()" in the HTML;
 * the content security policy refuses inline handlers, so it lives here.)
 */
export function wireBack(root = document, win = window) {
  root.addEventListener('click', (event) => {
    if (event.target.closest?.('[data-print]')) { event.preventDefault(); win.print(); return; }
    const el = event.target.closest?.('[data-back]');
    if (!el) return;
    event.preventDefault();
    goBack(el.dataset.back || backFallback());
  });
}
