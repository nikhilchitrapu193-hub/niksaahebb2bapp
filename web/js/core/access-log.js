// =============================================================================
// access-log.js — the admin app says which screens, records and files staff
// open, and what they export or print (migration 036, ADR 0034).
//
// Three central places report, so no page has to remember to:
//   • the screen router      → noteScreen('#customers')      (admin/main.js)
//   • the export helper      → every downloadCsv / downloadFile (csv.js)
//   • the private-file links → podPhotoUrl, customerDocumentUrl… (api.js)
// plus the browser's own "about to print" event. A page that opens one record
// in a pop-up says so with noteRecord('order', 'ORD-1042').
//
// Only the admin app calls startAccessLog(). The database ignores the call from
// anyone who is not staff, and never lets a logging fault reach the person.
//
// What this cannot see: someone reading the database with their own tools
// instead of these screens. They read only what their role allows, but leave no
// line. The Audit log → Views & exports tab says so too.
// =============================================================================

import { logAccess, enableAccessLog } from './api.js';
import { onDownload } from './csv.js';

/**
 * Admin screens that show people's details (customers, staff, suppliers, drivers), and the name each is recorded
 * under. Every admin route is in exactly one of these two lists; tests/static.test.js fails on a route in neither.
 */
export const PERSONAL_SCREENS = Object.freeze({
  '#customers': 'customers', '#orders': 'orders', '#quotes': 'quotes', '#issues': 'issues', '#tickets': 'tickets',
  '#team': 'team', '#audit': 'audit-log', '#security': 'signed-in-devices', '#notifications': 'messages',
  '#payments': 'receivables', '#payments-receipts': 'receipts', '#reports': 'reports',
  '#fulfilment': 'pick-list', '#trips': 'trips', '#driver-cash': 'driver-cash',
  '#purchase-orders': 'purchase-orders', '#receipts': 'goods-receipts', '#rate-cards': 'supplier-rates',
});
/** Screens about products, prices, stock and settings: no person's details, so opening them is not recorded. */
export const OTHER_SCREENS = Object.freeze([
  '#dashboard', '#products', '#inventory', '#settings', '#launch', '#locations', '#sectors', '#roles',
  '#pricing', '#pricing-rules', '#benchmarks', '#price-lists', '#procurement', '#delivery-charges', '#slots',
  '#help-centre', '#website', '#coupons', '#atlas',
]);

/** 'sales-city-2026-12-01-to-2026-12-23.csv' → 'sales-city'. Pure. The dates would make every export look different. */
export function exportSubject(filename) {
  const stem = String(filename ?? '').toLowerCase().replace(/\.[a-z0-9]+$/, '')
    .replace(/(-to)?-\d{4}-\d{2}-\d{2}/g, '')
    .replace(/[^a-z0-9:_.-]+/g, '-').replace(/^[^a-z0-9]+|-+$/g, '');
  return (stem || 'file').slice(0, 60);
}

let current = null;

/** The router calls this on every screen change. */
export function noteScreen(route) {
  current = PERSONAL_SCREENS[route] ?? null;
  if (current) logAccess('view', current);
}

/** One record opened in a pop-up: noteRecord('order', 'ORD-1042'). */
export function noteRecord(subject, id) {
  if (id != null && id !== '') logAccess('view', subject, String(id));
}

/** Start reporting. Call once, from the admin app only. */
export function startAccessLog() {
  enableAccessLog();
  onDownload(({ name, rows }) => logAccess('export', exportSubject(name), null, rows));
  window.addEventListener('beforeprint', () => { if (current) logAccess('print', current); });
}
