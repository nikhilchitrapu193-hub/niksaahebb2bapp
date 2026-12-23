// =============================================================================
// dashboard.js — headline numbers for the day, the launch-mode banner
// (Settings → Launch, migration 014), the receivables tiles (migration 015),
// and — migration 019 — a city filter (for people who see several) plus the
// last 14 days of orders / revenue as a small bar chart.
// Migration 033 adds "Needs a look": the security alerts the database worked
// out (failed sign-ins, permission changes, a missing safeguard…), for anyone
// who may see the audit log. A super admin can dismiss one; it is then logged.
// =============================================================================

import { html, mount, on, formatINR, formatDateTime, STATUS_LABELS, statusBadge, reportError, withBusy } from '../../core/ui.js';
import { getDashboardStats, listProducts, listSectors, listCities, listSecurityAlerts, dismissAlert } from '../../core/api.js';
import { stockLevel } from './inventory.js';
import { isSimpleStock, launchSummary } from '../../core/launch.js';
import { can } from '../../core/permissions.js';
import { barHeights, shortDate } from '../../core/reports.js';

const OPEN_STATUSES = ['placed', 'confirmed', 'packed', 'out_for_delivery'];

const ALERTS_SHOWN = 6;
const SEVERITY_BADGE = { high: 'rejected', medium: 'pending', low: 'approved' };
const SEVERITY_LABEL = { high: 'Look now', medium: 'Worth a look', low: 'For information' };

/** The "Needs a look" card (migration 033). Exported so the audit screen can show the full list the same way. */
export function alertsList(alerts, { canDismiss, limit = alerts.length } = {}) {
  return html`<ul class="alert-list">${alerts.slice(0, limit).map((a) => html`<li class="alert-item">
      <span class="badge ${SEVERITY_BADGE[a.severity] ?? 'pending'}">${SEVERITY_LABEL[a.severity] ?? a.severity}</span>
      <div class="alert-text"><strong>${a.title}</strong><div class="small muted">${a.detail} · ${formatDateTime(a.at)}</div></div>
      ${canDismiss ? html`<button class="btn small" data-dismiss-alert="${a.key}" title="Mark as looked at. It will not show again.">Dismiss</button>` : ''}
    </li>`)}</ul>`;
}

export async function renderDashboard(container, me, settings = {}, cityId = null) {
  const seesAlerts = can(me, 'audit', 'view');
  const isSuperAdmin = me.profile?.team_role === 'super_admin';

  // Listeners are wired once per visit; choosing a city or dismissing an alert only redraws.
  on(container, 'change', '#dash-city', (_e, el) => { cityId = el.value || null; draw().catch(reportError); });
  on(container, 'click', '[data-dismiss-alert]', async (_e, button) => {
    try { await withBusy(button, () => dismissAlert(button.dataset.dismissAlert)); await draw(); }
    catch (error) { reportError(error); }
  });
  await draw();

  async function draw() {
  const [s, products, sectors, cities, alerts] = await Promise.all([getDashboardStats(cityId), listProducts(), listSectors().catch(() => []), listCities().catch(() => []),
    seesAlerts ? listSecurityAlerts().catch(() => null) : null]);
  const scopedCity = me.profile?.city_id ?? null;
  const daily = s.daily_14d ?? [];
  const heights = barHeights(daily.map((d) => d.revenue));
  const open = s.open_orders_by_status ?? {};
  const simpleStock = isSimpleStock(settings);
  const lowStock = simpleStock ? products.filter((p) => p.is_active && !p.in_stock) : products.filter((p) => p.is_active && stockLevel(p) !== 'ok');
  const launch = launchSummary(settings, sectors);

  mount(container, html`
    <div class="page-head"><div><h1>Dashboard</h1><p>Today's activity (India time)</p></div>
      ${!scopedCity && cities.length > 1 ? html`<select class="select" id="dash-city" aria-label="City" style="max-width:240px"><option value="">All cities</option>
        ${cities.map((c) => html`<option value="${c.id}" ${c.id === cityId ? 'selected' : ''}>${c.name}</option>`)}</select>` : ''}</div>
    ${launch.length ? html`<div class="banner info" id="launch-banner"><div><strong>Launch mode.</strong> ${launch.join(' · ')}.
      ${can(me, 'settings', 'view') ? html`<a href="#launch">Change</a>` : ''}</div></div>` : ''}
    ${s.pending_restaurants > 0 ? html`<div class="banner warn">
      ${s.pending_restaurants} customer${s.pending_restaurants === 1 ? '' : 's'} waiting for approval. <a href="#customers">Review</a></div>` : ''}
    ${alerts && alerts.length ? html`<section class="card card-pad" id="alerts" style="margin-bottom:var(--space-5)">
      <div class="spread"><h2>Needs a look <span class="badge ${alerts.some((a) => a.severity === 'high') ? 'rejected' : 'pending'}">${alerts.length}</span></h2>
        <a href="#audit" class="small">Audit log</a></div>
      ${alertsList(alerts, { canDismiss: isSuperAdmin, limit: ALERTS_SHOWN })}
      ${alerts.length > ALERTS_SHOWN ? html`<p class="small muted" style="margin:var(--space-3) 0 0">and ${alerts.length - ALERTS_SHOWN} more under <a href="#audit">Audit log → Alerts</a></p>` : ''}
    </section>` : ''}
    <div class="stat-grid">
      <div class="card stat"><div class="stat-label">Orders today</div><div class="stat-value">${s.orders_today}</div></div>
      <div class="card stat"><div class="stat-label">Revenue today</div><div class="stat-value">${formatINR(s.revenue_today)}</div><div class="stat-note">excludes cancelled</div></div>
      <div class="card stat"><div class="stat-label">Revenue, 7 days</div><div class="stat-value">${formatINR(s.revenue_7d)}</div></div>
      <div class="card stat"><div class="stat-label">Awaiting approval</div><div class="stat-value">${s.pending_restaurants}</div></div>
      ${simpleStock
        ? html`<div class="card stat"><div class="stat-label">Out of stock</div><div class="stat-value">${lowStock.length}</div><div class="stat-note"><a href="#products">Open products</a></div></div>`
        : html`<div class="card stat"><div class="stat-label">Low / empty stock</div><div class="stat-value">${lowStock.length}</div><div class="stat-note"><a href="#inventory">Open inventory</a></div></div>`}
      ${s.receivables_open != null ? html`<div class="card stat"><div class="stat-label">Receivables</div><div class="stat-value">${formatINR(s.receivables_open)}</div>
        <div class="stat-note" style="${Number(s.receivables_overdue) > 0 ? 'color:var(--danger)' : ''}">${formatINR(s.receivables_overdue)} overdue${can(me, 'payments', 'view') ? html` · <a href="#payments">Payments</a>` : ''}</div></div>` : ''}
      ${s.open_tickets != null ? html`<div class="card stat"><div class="stat-label">Open tickets</div><div class="stat-value">${s.open_tickets}</div><div class="stat-note">${can(me, 'orders', 'view') ? html`<a href="#tickets">Support tickets</a>` : 'support'}</div></div>` : ''}
    </div>

    ${daily.length ? html`<section class="card card-pad" style="margin-top:var(--space-5)" id="daily-chart">
      <div class="spread"><h2>Last 14 days</h2><span class="muted small">${formatINR(daily.reduce((t, d) => t + Number(d.revenue), 0))} · ${daily.reduce((t, d) => t + Number(d.orders), 0)} orders${can(me, 'reports', 'view') ? html` · <a href="#reports">Reports</a>` : ''}</span></div>
      <div class="bars" style="height:120px;margin-top:var(--space-3)" role="img" aria-label="Revenue per day, last 14 days">${daily.map((d, i) => html`<div class="bar-col" title="${shortDate(d.day)}: ${d.orders} orders, ${formatINR(d.revenue)}"><div class="bar" style="height:${heights[i]}%"></div><span class="bar-label">${shortDate(d.day).split(' ')[0]}</span></div>`)}</div>
    </section>` : ''}

    <div class="form-grid" style="margin-top:var(--space-5);align-items:start">
      <section class="card">
        <div class="card-head"><h2>Open orders</h2><a href="#orders" class="small">View all</a></div>
        <div class="card-pad stack-sm">
          ${OPEN_STATUSES.map((st) => html`<div class="spread">${statusBadge(st)}<span class="num"><strong>${open[st] ?? 0}</strong></span></div>`)}
        </div>
      </section>
      <section class="card">
        <div class="card-head"><h2>Top products, 30 days</h2></div>
        ${s.top_products_30d.length === 0
          ? html`<div class="empty">No sales yet.</div>`
          : html`<div class="table-wrap"><table class="table"><thead><tr><th>Product</th><th class="right">Qty</th><th class="right">Revenue</th></tr></thead>
            <tbody>${s.top_products_30d.map((p) => html`<tr><td>${p.name}</td><td class="right num">${Number(p.quantity)}</td><td class="right money">${formatINR(p.revenue)}</td></tr>`)}</tbody></table></div>`}
      </section>
    </div>`);

  }
}
