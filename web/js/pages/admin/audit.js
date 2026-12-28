// =============================================================================
// audit.js — who changed what and when, and what deserves a second look.
//
// Four tabs:
//   Changes     every recorded change (audit_log, migrations 006 and 032) —
//               filter by table or person, export as CSV. The log cannot be
//               edited or deleted by anyone, service key included.
//   Alerts      the full "Needs a look" list from the dashboard (security_alerts).
//   Sign-ins    attempts made through this app's login pages, with the address.
//   App errors  faults the app reported from people's browsers.
// Stock changes are not here: Inventory → Ledger is their own history.
// =============================================================================

import { html, mount, on, $, formatDateTime, reportError, withBusy } from '../../core/ui.js';
import { listAuditLog, listUsers, listSecurityAlerts, dismissAlert, listSignIns, listClientErrors, listAccessLog } from '../../core/api.js';
import { can } from '../../core/permissions.js';
import { downloadCsv } from '../../core/csv.js';
import { RETENTION_KINDS } from '../../core/config.js';
import { alertsList } from './dashboard.js';

/** Every table (and event stream) that writes to the log, in words. Unlisted names show as they are. */
export const TABLE_LABELS = {
  products: 'Products', orders: 'Orders', order_items: 'Order lines', restaurants: 'Customers', profiles: 'Team / users',
  customer_users: 'Customer logins', outlets: 'Outlets', role_permissions: 'Permissions', team_roles: 'Roles',
  sectors: 'Sectors', cities: 'Cities', warehouses: 'Warehouses', service_zones: 'Pin codes', company_settings: 'Company settings',
  categories: 'Categories', hsn_codes: 'HSN codes', product_city_availability: 'City availability',
  pricing_rules: 'Pricing rules', product_pricing: 'Product pricing', benchmark_sources: 'Benchmark sources',
  price_lists: 'Price lists', price_list_items: 'Price list items', scheduled_prices: 'Scheduled prices',
  payments: 'Payments', payment_allocations: 'Payment allocations', credit_notes: 'Credit notes', debit_notes: 'Debit notes',
  coupons: 'Coupons', coupon_redemptions: 'Coupons used', quotes: 'Quotes', standing_orders: 'Standing orders',
  suppliers: 'Suppliers', supplier_products: 'Supplier rate cards', purchase_orders: 'Purchase orders',
  purchase_order_items: 'Purchase order lines', goods_receipts: 'Goods received', goods_receipt_items: 'Goods received lines',
  trips: 'Trips', trip_orders: 'Trip stops', vehicles: 'Vehicles', driver_cash: 'Driver cash', cash_settlements: 'Cash settlements',
  delivery_returns: 'Returns', delivery_charge_rules: 'Delivery charges', slot_config: 'Delivery slots',
  order_delivery_codes: 'Delivery codes', order_issues: 'Order issues', support_tickets: 'Support tickets',
  content_pages: 'Website pages', help_articles: 'Help articles', notification_settings: 'Notification settings',
  'auth.users': 'Logins (password / email set)', two_step: 'Two-step login', sessions: 'Sessions ended',
  alerts: 'Alerts dismissed', privacy: 'Privacy requests',
  retention: 'Old records deleted', service_credentials: 'Tripwires', delivery_code: 'Delivery codes: wrong tries and locks',
};

const TABS = [['changes', 'Changes'], ['access', 'Views & exports'], ['alerts', 'Alerts'], ['signins', 'Sign-ins'], ['errors', 'App errors']];

/** access_log.subject for a screen → the name on the screen. Unlisted subjects show as they are. */
const SCREEN_LABELS = {
  customers: 'Customers', orders: 'Orders', quotes: 'Quotes', issues: 'Order issues', tickets: 'Support tickets', team: 'Team',
  'audit-log': 'Audit log', 'signed-in-devices': 'Security & privacy', messages: 'Message log', receivables: 'Receivables',
  receipts: 'Payment receipts', reports: 'Reports', 'pick-list': 'Pick list', trips: 'Trips', 'driver-cash': 'Driver cash',
  'purchase-orders': 'Purchase orders', 'goods-receipts': 'Goods receipts', 'supplier-rates': 'Supplier rates',
};
const FILE_LABELS = {
  'file:delivery-pod': 'a delivery photo', 'file:trip-photos': 'a loading photo',
  'file:customer-documents': 'a customer document', 'file:purchase-bills': 'a purchase bill',
};

/** Look-ups the database records itself, at the moment it hands something over (migration 039). */
const LOOKUP_LABELS = {
  'delivery-code': 'Looked up the delivery code of', 'contact-call': 'Opened the customer\'s number to call, for', 'contact-whatsapp': 'Opened the customer\'s number for WhatsApp, for',
};

/** One line of the views-and-exports record, in words. Pure; exported for tests. */
export function describeAccess(x) {
  const rows = x.row_count == null ? '' : ` (${x.row_count} row${x.row_count === 1 ? '' : 's'})`;
  if (LOOKUP_LABELS[x.subject]) return `${LOOKUP_LABELS[x.subject]} ${x.subject_id ?? 'an order'}`;
  if (x.kind === 'export') return `Exported ${x.subject}${rows}`;
  if (x.kind === 'print') return `Printed ${SCREEN_LABELS[x.subject] ?? x.subject}${x.subject_id ? ` ${x.subject_id}` : ''}`;
  if (FILE_LABELS[x.subject]) return `Opened ${FILE_LABELS[x.subject]}`;
  if (x.subject_id) return `Opened ${x.subject} ${x.subject_id}`;
  return `Opened the ${SCREEN_LABELS[x.subject] ?? x.subject} screen`;
}

/** "price: 32 → 33" lines for an update; a short "created"/"deleted" otherwise. */
export function describeChanges(entry) {
  // Two event streams carry their own short story (migrations 040 and 041).
  if (entry.table_name === 'retention' && entry.changes?.event === 'purged') {
    const c = entry.changes;
    return [{ key: `deleted ${c.count} × ${RETENTION_KINDS[c.kind]?.label.toLowerCase() ?? c.kind}, from before ${c.before}`, old: null, new: null }];
  }
  if (entry.table_name === 'service_credentials') {
    return [{ key: `${entry.action === 'insert' ? 'stored' : 'removed'}: ${entry.changes?.name ?? 'a tripwire'}`, old: null, new: null }];
  }
  // Wrong delivery codes, the lock after five, and the unlock (migration 044). The code itself is never in the log.
  if (entry.table_name === 'delivery_code' && entry.changes?.event) {
    const c = entry.changes;
    const order = c.order ?? 'an order';
    const story = {
      wrong_try: `entered a wrong delivery code for ${order} (wrong try ${c.tries} of 5)`,
      locked: `entered a fifth wrong delivery code for ${order}: the delivery is locked`,
      unlocked: `unlocked the delivery of ${order} after ${c.tries} wrong ${c.tries === 1 ? 'code' : 'codes'}`,
      reissued: `${c.count} delivery ${c.count === 1 ? 'code was' : 'codes were'} issued again as 6 digits`,
    };
    return [{ key: story[c.event] ?? c.event, old: null, new: null }];
  }
  if (entry.table_name === 'two_step' && entry.changes?.event) {
    const c = entry.changes;
    // Removed for someone else (migration 043) reads differently from removing your own: it names whose it was.
    if (c.event === 'removed' && c.by_other) {
      const out = c.sessions_ended ? `, and signed them out of ${c.sessions_ended} device${c.sessions_ended === 1 ? '' : 's'}` : '';
      return [{ key: `removed two-step login for ${c.for ?? 'someone else'}${out}`, old: null, new: null }];
    }
    const own = { enrolled: 'set up two-step login', removed: 'removed their own two-step login', code_rejected: 'entered a wrong two-step code' };
    return [{ key: own[c.event] ?? c.event, old: null, new: null }];
  }
  if (entry.action !== 'update') return [{ key: entry.action === 'insert' ? 'created' : 'deleted', old: null, new: null }];
  return Object.entries(entry.changes).map(([key, v]) => ({ key, old: show(v.old), new: show(v.new) }));
}
function show(value) {
  if (value === null || value === undefined) return '—';
  return typeof value === 'object' ? JSON.stringify(value) : String(value);
}

export async function renderAudit(container, me) {
  let tab = 'changes';
  let table = '';
  let userId = '';
  const users = can(me, 'team', 'view') ? await listUsers().catch(() => []) : [];
  const nameOf = Object.fromEntries(users.map((u) => [u.id, u.full_name || u.email]));
  const isSuperAdmin = me.profile?.team_role === 'super_admin';
  let entries = [];
  let signIns = [];
  let errors = [];
  let access = [];
  let accessWho = '';
  let accessKind = '';

  const tabStrip = () => html`<div class="tabs" role="tablist">${TABS.map(([key, label]) =>
    html`<a role="tab" href="#audit" data-tab="${key}" aria-selected="${String(key === tab)}">${label}</a>`)}</div>`;
  /** The name written into the log at the time wins: it survives the account being removed. */
  const who = (e) => e.changed_by_name || nameOf[e.changed_by] || (e.changed_by ? e.changed_by.slice(0, 8) : 'system');

  async function draw() {
    if (tab === 'access') return drawAccess();
    if (tab === 'alerts') return drawAlerts();
    if (tab === 'signins') return drawSignIns();
    if (tab === 'errors') return drawErrors();
    entries = await listAuditLog({ table: table || undefined, userId: userId || undefined });
    mount(container, html`
      <div class="page-head"><div><h1>Audit log</h1><p>Latest ${entries.length} changes${table ? ` in ${TABLE_LABELS[table] ?? table}` : ''}</p></div>
        ${can(me, 'audit', 'export') ? html`<button class="btn" id="export">Export CSV</button>` : ''}</div>
      ${tabStrip()}
      <div class="toolbar">
        <select class="select" id="table-filter" aria-label="Filter by table">
          <option value="">All tables</option>
          ${Object.entries(TABLE_LABELS).sort((a, b) => a[1].localeCompare(b[1])).map(([k, label]) => html`<option value="${k}" ${k === table ? 'selected' : ''}>${label}</option>`)}
        </select>
        ${users.length ? html`<select class="select" id="user-filter" aria-label="Filter by person">
          <option value="">Everyone</option>
          ${users.map((u) => html`<option value="${u.id}" ${u.id === userId ? 'selected' : ''}>${u.full_name || u.email}</option>`)}
        </select>` : ''}
      </div>
      <div class="card"><div class="table-wrap"><table class="table">
        <thead><tr><th>When</th><th>Who</th><th>Table</th><th>Record</th><th>Change</th></tr></thead>
        <tbody>${entries.length === 0 ? html`<tr><td colspan="5"><div class="empty">No changes recorded yet.</div></td></tr>`
          : entries.map((e) => html`<tr>
            <td class="nowrap muted small">${formatDateTime(e.changed_at)}</td>
            <td class="small">${who(e)}${e.changed_by_role ? html`<div class="tiny muted">${e.changed_by_role}</div>` : ''}</td>
            <td class="small">${TABLE_LABELS[e.table_name] ?? e.table_name}</td>
            <td class="tiny muted">${e.row_id.slice(0, 8)}</td>
            <td><ul class="diff">${describeChanges(e).map((c) => html`<li><strong>${c.key}</strong>${c.old === null ? '' : html`: <span class="old">${c.old}</span> <span class="new">${c.new}</span>`}</li>`)}</ul></td>
          </tr>`)}
        </tbody></table></div></div>`);
  }

  /** The three newer tabs read tables and functions from migration 033. Until that is applied, say so plainly. */
  const notYet = (title, update = 'migration 033, "security monitoring"') => mount(container, html`
    <div class="page-head"><div><h1>Audit log</h1><p>${title}</p></div></div>
    ${tabStrip()}
    <div class="card card-pad"><div class="empty"><strong>Not available yet.</strong>This list needs a database update (${update}) that has not been applied to the live database. The Changes tab works as before.</div></div>`);

  const shownAccess = () => access.filter((x) => (!accessWho || x.user_id === accessWho) && (!accessKind || x.kind === accessKind));

  /** Who opened which screen, record or private file, and who exported or printed what (migration 036). */
  async function drawAccess() {
    try { access = await listAccessLog(); } catch { return notYet('Views & exports', 'migration 036, "access log"'); }
    const people = [...new Map(access.map((x) => [x.user_id, x.user_name || nameOf[x.user_id] || x.user_id.slice(0, 8)])).entries()];
    const rows = shownAccess();
    mount(container, html`
      <div class="page-head"><div><h1>Audit log</h1><p>${rows.length} of the latest ${access.length} screens, records and files opened by staff, and exports and print-outs (kept for a year)</p></div>
        ${can(me, 'audit', 'export') ? html`<button class="btn" id="export-access">Export CSV</button>` : ''}</div>
      ${tabStrip()}
      <div class="toolbar">
        <select class="select" id="access-who" aria-label="Person" style="max-width:240px"><option value="">Everyone</option>
          ${people.map(([id, name]) => html`<option value="${id}" ${id === accessWho ? 'selected' : ''}>${name}</option>`)}</select>
        <select class="select" id="access-kind" aria-label="Kind" style="max-width:200px">
          ${[['', 'Opened, exported and printed'], ['view', 'Opened'], ['export', 'Exported'], ['print', 'Printed']].map(([value, label]) =>
            html`<option value="${value}" ${value === accessKind ? 'selected' : ''}>${label}</option>`)}</select>
      </div>
      <div class="card"><div class="table-wrap"><table class="table">
        <thead><tr><th>When</th><th>Who</th><th>What</th><th>Network address</th></tr></thead>
        <tbody>${rows.length === 0 ? html`<tr><td colspan="4"><div class="empty">Nothing recorded yet. Lines appear as staff use the admin app.</div></td></tr>`
          : rows.map((x) => html`<tr>
            <td class="nowrap muted small">${formatDateTime(x.created_at)}</td>
            <td class="small">${x.user_name || nameOf[x.user_id] || x.user_id.slice(0, 8)}${x.user_role ? html`<div class="tiny muted">${x.user_role.replace(/_/g, ' ')}</div>` : ''}</td>
            <td class="small">${x.kind === 'view' ? '' : html`<span class="badge ${x.kind === 'export' ? 'pending' : ''}">${x.kind === 'export' ? 'Export' : 'Print'}</span> `}${describeAccess(x)}${
              FILE_LABELS[x.subject] && x.subject_id ? html`<div class="tiny muted">${x.subject_id}</div>` : ''}</td>
            <td class="small muted">${x.ip ?? '—'}</td>
          </tr>`)}
        </tbody></table></div></div>
      <p class="small muted" style="margin-top:var(--space-3)">Recorded by the admin app itself as people use it: the same screen or record opened again within ten minutes
        counts once. Someone who reads the database with their own tools instead of these screens still sees only what their role allows, but leaves no line here.
        Two things are different, because the database itself hands them over and writes the line as it does: a delivery code looked up by staff, and a customer's number
        opened by a driver. Those are recorded every time, whatever tool is used.
        A burst of exports, an export outside working hours, many records opened in an hour, several delivery codes looked up or many numbers opened by one driver shows under Alerts.</p>`);
  }

  async function drawAlerts() {
    let alerts;
    try { alerts = await listSecurityAlerts(90); } catch { return notYet('Alerts'); }
    mount(container, html`
      <div class="page-head"><div><h1>Audit log</h1><p>${alerts.length} alert${alerts.length === 1 ? '' : 's'} from the last 90 days${isSuperAdmin ? '' : ' (a super admin can dismiss them)'}</p></div></div>
      ${tabStrip()}
      <div class="card card-pad">${alerts.length === 0
        ? html`<div class="empty"><strong>Nothing needs a look.</strong>Failed sign-ins, permission changes, deep price cuts, changes outside working hours, a missing safeguard and privacy requests appear here.</div>`
        : alertsList(alerts, { canDismiss: isSuperAdmin })}</div>
      <p class="small muted" style="margin-top:var(--space-3)">Working hours and who is signed in: <a href="#security">Settings → Security &amp; privacy</a>.</p>`);
  }

  async function drawSignIns() {
    try { signIns = await listSignIns(); } catch { return notYet('Sign-ins'); }
    mount(container, html`
      <div class="page-head"><div><h1>Audit log</h1><p>Latest ${signIns.length} sign-in attempts made through this app's pages (kept for a year)</p></div>
        ${can(me, 'audit', 'export') ? html`<button class="btn" id="export-signins">Export CSV</button>` : ''}</div>
      ${tabStrip()}
      <div class="card"><div class="table-wrap"><table class="table">
        <thead><tr><th>When</th><th>Account</th><th>Result</th><th>App</th><th>Network address</th></tr></thead>
        <tbody>${signIns.length === 0 ? html`<tr><td colspan="5"><div class="empty">No sign-ins recorded yet.</div></td></tr>`
          : signIns.map((x) => html`<tr>
            <td class="nowrap muted small">${formatDateTime(x.created_at)}</td>
            <td class="small">${x.email ?? html`<span class="muted">an address with no account</span>`}</td>
            <td>${x.succeeded ? html`<span class="badge approved">Signed in</span>` : html`<span class="badge rejected">Wrong password</span>`}</td>
            <td class="small">${x.app ?? '—'}</td>
            <td class="small muted">${x.ip ?? '—'}</td>
          </tr>`)}
        </tbody></table></div></div>
      <p class="small muted" style="margin-top:var(--space-3)">Five wrong passwords from one address make that address wait before trying again. An attempt made
        directly against the database service, not through these pages, does not appear here; two-step login is what protects against that.</p>`);
  }

  async function drawErrors() {
    try { errors = await listClientErrors(); } catch { return notYet('App errors'); }
    mount(container, html`
      <div class="page-head"><div><h1>Audit log</h1><p>Latest ${errors.length} faults the app reported from people's browsers (kept for a year)</p></div></div>
      ${tabStrip()}
      <div class="card"><div class="table-wrap"><table class="table">
        <thead><tr><th>When</th><th>Kind</th><th>What happened</th><th>Page</th><th>Who</th></tr></thead>
        <tbody>${errors.length === 0 ? html`<tr><td colspan="5"><div class="empty">No faults reported. Good.</div></td></tr>`
          : errors.map((x) => html`<tr>
            <td class="nowrap muted small">${formatDateTime(x.created_at)}</td>
            <td class="small">${{ error: 'Script error', rejection: 'Failed action', csp: 'Blocked by security policy' }[x.kind] ?? x.kind}</td>
            <td class="small">${x.message}${x.source ? html`<div class="tiny muted">${x.source}</div>` : ''}</td>
            <td class="small muted">${x.page ?? '—'}</td>
            <td class="small">${x.user_id ? (nameOf[x.user_id] ?? x.user_id.slice(0, 8)) : html`<span class="muted">not signed in</span>`}</td>
          </tr>`)}
        </tbody></table></div></div>`);
  }

  on(container, 'click', '[data-tab]', (event, el) => { event.preventDefault(); tab = el.dataset.tab; draw().catch(reportError); });
  on(container, 'click', '[data-dismiss-alert]', async (_e, button) => {
    try { await withBusy(button, () => dismissAlert(button.dataset.dismissAlert)); await draw(); }
    catch (error) { reportError(error); }
  });
  on(container, 'change', '#table-filter', (_e, el) => { table = el.value; draw().catch(reportError); });
  on(container, 'change', '#user-filter', (_e, el) => { userId = el.value; draw().catch(reportError); });
  on(container, 'click', '#export', () => downloadCsv('audit-log.csv', entries, [
    { key: 'changed_at', label: 'When' },
    { label: 'Who', value: (e) => who(e) },
    { key: 'changed_by_role', label: 'Role' },
    { key: 'table_name', label: 'Table' },
    { key: 'row_id', label: 'Record' },
    { key: 'action', label: 'Action' },
    { label: 'Changes', value: (e) => describeChanges(e).map((c) => c.old === null ? c.key : `${c.key}: ${c.old} -> ${c.new}`).join('; ') },
  ]));
  on(container, 'change', '#access-who', (_e, el) => { accessWho = el.value; draw().catch(reportError); });
  on(container, 'change', '#access-kind', (_e, el) => { accessKind = el.value; draw().catch(reportError); });
  on(container, 'click', '#export-access', () => downloadCsv('views-and-exports.csv', shownAccess(), [
    { key: 'created_at', label: 'When' }, { key: 'user_name', label: 'Who' }, { key: 'user_role', label: 'Role' },
    { label: 'What', value: (x) => describeAccess(x) }, { key: 'subject_id', label: 'Record or file' },
    { key: 'row_count', label: 'Rows' }, { key: 'ip', label: 'Network address' },
  ]));
  on(container, 'click', '#export-signins', () => downloadCsv('sign-ins.csv', signIns, [
    { key: 'created_at', label: 'When' }, { key: 'email', label: 'Account' },
    { label: 'Result', value: (x) => (x.succeeded ? 'Signed in' : 'Wrong password') },
    { key: 'app', label: 'App' }, { key: 'ip', label: 'Network address' },
  ]));

  await draw();
}
