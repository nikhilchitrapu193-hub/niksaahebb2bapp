// =============================================================================
// security-tools.js — three cards on Settings → Security & privacy that arrived
// with migrations 040 and 041:
//
//   Copies of your app   every address the app has been opened from, and the
//                        list of addresses that are yours. A stranger's address
//                        means the site, or a copy of it, is being served from
//                        somewhere else; the database raises an alert.
//   Tripwires            keys that open nothing, stored with the data so they
//                        are in every backup. Whoever steals a backup and tries
//                        one tells you so (canarytokens.org sends the email).
//   Delete old records   closed tickets, sent messages, documents of idle
//                        customers and old log lines. Counted first, then
//                        deleted, with the authenticator code, on record.
//
// The rules for all three live in the database (site_hosts / note_site_address,
// service_credentials, retention_preview / retention_delete). Nothing here
// decides anything; it shows and asks. security.js owns the page and calls
// drawSecurityTools() after each redraw and wireSecurityTools() once.
// =============================================================================

import { html, mount, on, $, withBusy, toast, reportError, confirmDialog, formatDateTime, formatDate } from '../../core/ui.js';
import { saveCompanySettings, listSiteAddresses, listTripwires, saveTripwire, removeTripwire,
         retentionPreview, retentionDelete, listRetentionRuns } from '../../core/api.js';
import { RETENTION_KINDS } from '../../core/config.js';

// ---------- Pure helpers (exported for tests) ------------------------------------

/**
 * The "your addresses" box → { hosts } or { error }. People paste whole links, so https://, a path and a port
 * are dropped. The pattern is the one the database checks (site_hosts_ok); the database has the last word.
 */
export function parseHosts(text) {
  const hosts = [...new Set(String(text ?? '').split(/[\s,]+/)
    .map((h) => h.trim().toLowerCase().replace(/^https?:\/\//, '').replace(/\/.*$/, '').replace(/:\d+$/, ''))
    .filter(Boolean))];
  if (hosts.length === 0) return { error: 'List at least one address.' };
  if (hosts.length > 20) return { error: 'Twenty addresses at most.' };
  const bad = hosts.find((h) => !/^(\*\.)?[a-z0-9]([a-z0-9.-]{0,100}[a-z0-9])?$/.test(h));
  if (bad) return { error: `“${bad}” is not an address. Write the name only, with no https:// and no slash. Start a line with *. to cover every sub-address.` };
  return { hosts };
}

/** Is this host on the list? A line starting "*." covers every sub-address of that name, not the bare name itself. Mirrors host_is_ours(). */
export function hostIsOurs(host, hosts) {
  const h = String(host ?? '').toLowerCase();
  return (hosts ?? []).some((x) => h === x || (x.startsWith('*.') && h.endsWith(x.slice(1))));
}

/** The latest date the delete tool accepts for a kind: today in India minus its keep-period, as 'YYYY-MM-DD'. */
export function latestAllowed(kind, now = new Date()) {
  const india = new Date(now.getTime() + 5.5 * 3600 * 1000);   // India time has no daylight saving
  india.setUTCDate(india.getUTCDate() - RETENTION_KINDS[kind].minDays);
  return india.toISOString().slice(0, 10);
}

const plural = (n, one, many = `${one}s`) => `${n} ${Number(n) === 1 ? one : many}`;

/** What a count from retention_preview() means, as one sentence. */
export function retentionSentence(kind, p) {
  const before = formatDate(p.before);
  const n = Number(p.records) || 0;
  if (kind === 'tickets') {
    return n === 0 ? `Nothing to delete: no closed ticket has been quiet since before ${before}.`
      : `${plural(n, 'closed support ticket')}, with ${plural(p.ticket_messages ?? 0, 'message')}, quiet since before ${before}.`;
  }
  if (kind === 'messages') {
    return n === 0 ? `Nothing to delete: no message was sent, failed or skipped before ${before}.`
      : `${plural(n, 'message')} sent, failed or skipped before ${before}.`;
  }
  if (kind === 'documents') {
    return n === 0 ? `Nothing to delete: every customer with a document on file has ordered since ${before}.`
      : `${plural(n, 'document file')} of ${plural(p.customers ?? 0, 'customer')} who ${Number(p.customers) === 1 ? 'has' : 'have'} not ordered since ${before}.`;
  }
  return n === 0 ? `Nothing to delete: there are no log lines from before ${before}.`
    : `${plural(n, 'log line')} from before ${before}: ${plural(p.sign_ins ?? 0, 'sign-in')}, ${plural(p.app_errors ?? 0, 'app error report')} and ${plural(p.views_and_exports ?? 0, 'view or export', 'views and exports')}.`;
}

/** One line of "Earlier deletions", from a change-log entry written by retention_delete(). */
export function retentionRunLine(entry) {
  const c = entry.changes ?? {};
  return `${c.count ?? '?'} × ${RETENTION_KINDS[c.kind]?.label.toLowerCase() ?? c.kind ?? 'records'}, from before ${c.before ? formatDate(c.before) : '?'}`;
}

// ---------- The cards ------------------------------------------------------------

let counted = null;   // the last count on the delete card: { kind, before, preview }

function notYet(title, migration) {
  return html`<div><h2 style="margin-bottom:var(--space-1)">${title}</h2></div>
    <p class="banner warn" style="margin:0">Not available yet: this needs a database update (${migration}) that has not been applied to the live database.</p>`;
}

async function drawAddresses(box, { s, readOnly }) {
  if (s.site_hosts === undefined) { mount(box, notYet('Copies of your app', 'migration 041, “site addresses and stored keys”')); return; }
  const seen = await listSiteAddresses().catch(() => null);
  const strangers = (seen ?? []).filter((x) => !hostIsOurs(x.host, s.site_hosts));
  mount(box, html`
    <div><h2 style="margin-bottom:var(--space-1)">Copies of your app</h2>
      <p class="small muted" style="margin:0">Every page tells the database which address it was opened from. An address that is not on your list below raises a serious alert:
        it means your site, or a copy of it, is being served from somewhere else, and anyone who signs in there may be giving their password away.
        A copy that uses its own database, and none of yours, cannot be seen from here.</p></div>
    ${seen === null ? html`<p class="small muted" style="margin:0">The list of addresses needs permission to see the audit log.</p>`
      : strangers.length > 0 ? html`<p class="banner warn" style="margin:0" data-strangers>Opened from ${plural(strangers.length, 'address', 'addresses')} that ${strangers.length === 1 ? 'is' : 'are'} not yours.
          If you recognise one, add it below. If you do not, do not sign in there; tell your customers the real address and ask whoever hosts the copy to take it down.</p>`
      : seen.length > 0 ? html`<p class="small muted" style="margin:0" data-all-ours>Only your own addresses so far.</p>`
      : html`<p class="small muted" style="margin:0">Nothing recorded yet. Your own address appears here after the next visit to the site.</p>`}
    ${seen && seen.length > 0 ? html`<div class="table-wrap"><table class="table">
      <thead><tr><th>Opened from</th><th>Whose</th><th>First seen</th><th>Last seen</th><th class="right">Times</th><th>Network address</th></tr></thead>
      <tbody>${seen.map((x) => { const ours = hostIsOurs(x.host, s.site_hosts); return html`<tr>
        <td class="small">${x.origin}</td>
        <td>${ours ? html`<span class="badge approved">Yours</span>` : html`<span class="badge pending">Not on your list</span>`}</td>
        <td class="small nowrap">${formatDateTime(x.first_seen)}</td>
        <td class="small nowrap">${formatDateTime(x.last_seen)}</td>
        <td class="right num small">${ours ? '—' : x.hits}</td>
        <td class="small muted">${ours ? '—' : (x.last_ip ?? '—')}</td></tr>`; })}</tbody></table></div>` : ''}
    <form id="hosts-form" class="stack" novalidate>
      <label class="field" style="max-width:520px"><span class="label">Your addresses, one per line</span>
        <textarea class="textarea" name="site_hosts" rows="6" maxlength="2000" spellcheck="false" ${readOnly ? 'disabled' : ''}>${(s.site_hosts ?? []).join('\n')}</textarea>
        <span class="hint">Without https://. A line that starts with “*.” covers every sub-address of that name. “localhost” is listed so that you can test on your own computer;
          anyone who downloads the site can run it on theirs too, so remove it if nobody tests that way.</span></label>
      ${readOnly ? '' : html`<div><button class="btn primary" type="submit">Save addresses</button></div>`}
      <p class="small muted" style="margin:0">Changing this list asks for your authenticator code if you have two-step login: adding a stranger's address would silence the alert about it.</p>
    </form>`);
}

/** The three cards arrived in one database update; a settings row without site_hosts is a database from before it. */
const before041 = (ctx) => Boolean(ctx) && ctx.s.site_hosts === undefined;

async function drawTripwires(box, ctx) {
  if (before041(ctx)) { mount(box, notYet('Tripwires', 'migration 041, “site addresses and stored keys”')); return; }
  let list;
  try { list = await listTripwires(); } catch { mount(box, notYet('Tripwires', 'migration 041, “site addresses and stored keys”')); return; }
  mount(box, html`
    <div><h2 style="margin-bottom:var(--space-1)">Tripwires</h2>
      <p class="small muted" style="margin:0">A tripwire is a key that opens nothing. It is stored with your data, so it is in every backup too. If a backup or a copy of the
        database is ever stolen and the thief tries the keys found in it, you get an email within minutes, with the address it was tried from.
        Make one free at canarytokens.org (choose “AWS keys”, give your email and a note such as “database backup”), then paste what it gives you here.
        Nothing in the app uses it or shows it again. Real keys are never kept here.</p></div>
    ${list.length === 0 ? html`<p class="small muted" style="margin:0" data-no-tripwires>None stored yet.</p>` : html`<div class="table-wrap"><table class="table">
      <thead><tr><th>Name</th><th>Stored by</th><th>When</th><th></th></tr></thead>
      <tbody>${list.map((t) => html`<tr><td>${t.name}</td><td class="small">${t.added_by ?? '—'}</td><td class="small nowrap">${formatDateTime(t.added_at)}</td>
        <td class="right"><button class="btn small danger" type="button" data-remove-tripwire="${t.id}" data-name="${t.name}">Remove</button></td></tr>`)}</tbody></table></div>`}
    <form id="tripwire-form" class="stack" novalidate>
      <div class="form-grid">
        <label class="field"><span class="label">Name</span><input class="input" name="name" maxlength="80" required placeholder="Database backup key">
          <span class="hint">Name it as you would a real key. The name is stored next to the key, so leave out words like “tripwire”, “decoy” or “fake”.
            You will see this name in the alert if it is ever removed.</span></label>
        <label class="field"><span class="label">The key, as it was given to you</span><textarea class="textarea" name="credential" rows="3" maxlength="4000" required spellcheck="false" autocomplete="off"></textarea></label>
      </div>
      <div><button class="btn primary" type="submit">Store tripwire</button></div>
      <p class="small muted" style="margin:0">Removing one needs your authenticator code and raises an alert, because it is the first thing an intruder would do.</p>
    </form>`);
}

async function drawRetention(box, ctx) {
  if (before041(ctx)) { mount(box, notYet('Delete old records', 'migration 040, “retention tool”')); return; }
  let runs;
  try { runs = await listRetentionRuns(); } catch { runs = []; }
  const kind = counted?.kind ?? 'tickets';
  const latest = latestAllowed(kind);
  mount(box, html`
    <div><h2 style="margin-bottom:var(--space-1)">Delete old records</h2>
      <p class="small muted" style="margin:0">For records there is no longer a reason to keep. Orders, invoices, payments, stock and the change log cannot be deleted here or anywhere else in the app.
        A deletion is counted first, needs your authenticator code, is written into the change log (who, what, how many) and raises an alert.
        It cannot be undone. Backups keep a deleted record for up to 35 more days.</p></div>
    <form id="retention-form" class="stack" novalidate>
      <div class="form-grid">
        <label class="field"><span class="label">What</span><select class="select" name="kind">
          ${Object.entries(RETENTION_KINDS).map(([key, k]) => html`<option value="${key}" ${key === kind ? 'selected' : ''}>${k.label}</option>`)}</select>
          <span class="hint" data-kind-hint>${RETENTION_KINDS[kind].what}</span></label>
        <label class="field"><span class="label">From before</span><input class="input" type="date" name="before" required max="${latest}" value="${counted?.before ?? latest}">
          <span class="hint" data-date-hint>${formatDate(latest)} or earlier: these are kept for at least ${RETENTION_KINDS[kind].minDays} days.</span></label>
      </div>
      <div><button class="btn" type="submit">Count</button></div>
    </form>
    <div id="retention-result">${counted ? resultMarkup() : ''}</div>
    ${runs.length > 0 ? html`<div><h3 style="margin:var(--space-2) 0">Earlier deletions</h3>
      <ul class="small" style="margin:0;padding-left:1.1rem" data-retention-runs>${runs.map((r) => html`<li>${formatDateTime(r.changed_at)} · ${r.changed_by_name ?? 'someone'} · ${retentionRunLine(r)}</li>`)}</ul></div>` : ''}`);
}

function resultMarkup() {
  const n = Number(counted.preview.records) || 0;
  return html`<p class="${n > 0 ? 'banner warn' : 'small muted'}" style="margin:0" data-retention-count>${retentionSentence(counted.kind, counted.preview)}</p>
    ${n > 0 ? html`<form id="retention-confirm" class="row" style="align-items:flex-end;margin-top:var(--space-3)" novalidate>
      <label class="field" style="margin:0"><span class="label">Type DELETE to confirm</span><input class="input" name="word" autocomplete="off" autocapitalize="characters" required style="max-width:180px"></label>
      <button class="btn danger" type="submit">Delete ${n === 1 ? 'it' : `all ${n}`} for good</button></form>` : ''}`;
}

/** Fill the three cards. Called by security.js after every redraw of the page. */
export async function drawSecurityTools(container, ctx) {
  const jobs = [];
  const addresses = $('#addresses-card', container);
  if (addresses) jobs.push(drawAddresses(addresses, ctx));
  const tripwires = $('#tripwires-card', container);
  if (tripwires) jobs.push(drawTripwires(tripwires, ctx));
  const retention = $('#retention-card', container);
  if (retention) jobs.push(drawRetention(retention, ctx));
  await Promise.all(jobs);
}

/** Wire the three cards. Called by security.js once per visit; `redraw` redraws the whole page. */
export function wireSecurityTools(container, redraw) {
  counted = null;

  on(container, 'submit', '#hosts-form', async (event, form) => {
    event.preventDefault();
    const { hosts, error } = parseHosts(form.elements.site_hosts.value);
    if (error) { toast(error, 'error'); return; }
    try {
      await withBusy($('button[type="submit"]', form), () => saveCompanySettings({ site_hosts: hosts }));
      toast('Addresses saved', 'success');
      await redraw();
    } catch (err) { reportError(err); }
  });

  on(container, 'submit', '#tripwire-form', async (event, form) => {
    event.preventDefault();
    const name = form.elements.name.value.trim();
    const credential = form.elements.credential.value.trim();
    if (!name) { toast('Give it a name you will recognise.', 'error'); return; }
    if (credential.length < 8) { toast('Paste the whole key as it was given to you.', 'error'); return; }
    try {
      await withBusy($('button[type="submit"]', form), () => saveTripwire(name, credential));
      toast('Tripwire stored. It is in tonight\'s backup and every one after.', 'success');
      await drawTripwires($('#tripwires-card', container));
    } catch (err) { reportError(err); }
  });

  on(container, 'click', '[data-remove-tripwire]', async (_e, button) => {
    const ok = await confirmDialog(`Remove the tripwire “${button.dataset.name}”? A stolen copy made after this will no longer give itself away through it.`, { confirmText: 'Remove', danger: true });
    if (!ok) return;
    try {
      await withBusy(button, () => removeTripwire(Number(button.dataset.removeTripwire)));
      toast('Tripwire removed.', 'success');
      await drawTripwires($('#tripwires-card', container));
    } catch (err) { reportError(err); }
  });

  on(container, 'change', '#retention-form [name="kind"]', (_e, select) => {
    const form = select.form;
    const latest = latestAllowed(select.value);
    counted = null;
    form.elements.before.max = latest;
    form.elements.before.value = latest;
    $('[data-kind-hint]', form).textContent = RETENTION_KINDS[select.value].what;
    $('[data-date-hint]', form).textContent = `${formatDate(latest)} or earlier: these are kept for at least ${RETENTION_KINDS[select.value].minDays} days.`;
    mount($('#retention-result', container), '');
  });

  on(container, 'submit', '#retention-form', async (event, form) => {
    event.preventDefault();
    const kind = form.elements.kind.value;
    const before = form.elements.before.value;
    if (!before) { toast('Choose a date.', 'error'); return; }
    if (before > latestAllowed(kind)) { toast(`Choose ${formatDate(latestAllowed(kind))} or earlier.`, 'error'); return; }
    try {
      const preview = await withBusy($('button[type="submit"]', form), () => retentionPreview(kind, before));
      counted = { kind, before, preview };
      mount($('#retention-result', container), resultMarkup());
    } catch (err) { reportError(err); }
  });

  on(container, 'submit', '#retention-confirm', async (event, form) => {
    event.preventDefault();
    if (!counted) return;
    if (form.elements.word.value.trim() !== 'DELETE') { toast('Type DELETE, in capitals, to confirm.', 'error'); return; }
    try {
      const done = await withBusy($('button[type="submit"]', form), () => retentionDelete(counted.kind, counted.before, Number(counted.preview.records)));
      toast(`Deleted ${done.deleted}. It is in the change log and under Alerts.`, 'success');
      counted = null;
      await drawRetention($('#retention-card', container));
    } catch (err) { reportError(err); }
  });
}
