// =============================================================================
// account-dialog.js — "Your account": the 👤 button in every app's header.
//
// Three things every person is entitled to, in one place, whichever app they
// use (admin, customer, delivery):
//   * the devices their account is signed in on, and a way to sign the others out
//   * a copy of the data held about them; a request to correct it or delete it
//   * (customers) whether they want offers — a separate yes, off by default
//
// A deletion request deletes nothing by itself: a person answers it, because
// invoices and tax records have to be kept for a period the law sets. The
// dialog says so, so nobody thinks a button has erased their account.
// (Migrations 033 and 035; docs/data-protection.md.)
// =============================================================================

import { html, mount, on, $, toast, reportError, confirmDialog, withBusy, openModal, formatDateTime } from './ui.js';
import { listActiveSessions, endSession, signOutOtherSessions, myDataExport, requestDataAction,
  consentStatus, setMarketingConsent } from './api.js';
import { downloadFile } from './csv.js';
import { config, webRoot } from './config.js';

/** "Chrome on Windows" from a user-agent string; "Unknown device" when there is nothing to go on. */
export function deviceLabel(userAgent) {
  const ua = String(userAgent ?? '');
  if (!ua) return 'Unknown device';
  const browser = /Edg\//.test(ua) ? 'Edge' : /OPR\/|Opera/.test(ua) ? 'Opera' : /SamsungBrowser/.test(ua) ? 'Samsung Internet'
    : /Firefox\//.test(ua) ? 'Firefox' : /Chrome\//.test(ua) ? 'Chrome' : /Safari\//.test(ua) ? 'Safari' : 'Browser';
  const system = /iPhone/.test(ua) ? 'iPhone' : /iPad/.test(ua) ? 'iPad' : /Android/.test(ua) ? 'Android'
    : /Windows/.test(ua) ? 'Windows' : /Mac OS X|Macintosh/.test(ua) ? 'Mac' : /Linux/.test(ua) ? 'Linux' : '';
  return system ? `${browser} on ${system}` : browser;
}

/** The export as a file name and text. Pure, so it can be tested without a browser download. */
export function exportFile(data, today = new Date()) {
  return { name: `my-data-${today.toISOString().slice(0, 10)}.json`, text: JSON.stringify(data, null, 2) };
}

export async function openAccountDialog(me) {
  const isCustomer = me.profile?.role === 'restaurant';
  const { el, close } = openModal(html`<div class="empty">Loading…</div>`, { title: 'Your account', wide: true });

  async function draw() {
    const [sessions, consent] = await Promise.all([listActiveSessions().catch(() => null), consentStatus()]);
    const mine = (sessions ?? []).filter((s) => s.user_id === me.user.id);
    mount(el, html`
      <div class="stack">
        <section>
          <h3>Signed-in devices</h3>
          ${sessions === null ? html`<p class="muted small">This list is unavailable right now.</p>`
            : mine.length === 0 ? html`<p class="muted small">Only this device.</p>`
            : html`<div class="table-wrap"><table class="table">
                <thead><tr><th>Device</th><th>Signed in</th><th>Last active</th><th></th></tr></thead>
                <tbody>${mine.map((s) => html`<tr>
                  <td>${deviceLabel(s.device)}<div class="tiny muted">${s.ip ?? ''}</div></td>
                  <td class="small nowrap">${formatDateTime(s.signed_in_at)}</td>
                  <td class="small nowrap">${formatDateTime(s.last_active_at)}</td>
                  <td class="right">${s.is_current ? html`<span class="badge approved">This device</span>`
                    : html`<button class="btn small" data-end-session="${s.id}">Sign out</button>`}</td>
                </tr>`)}</tbody></table></div>`}
          ${mine.some((s) => !s.is_current) ? html`<div style="margin-top:var(--space-3)"><button class="btn" id="sign-out-others">Sign out everywhere else</button>
            <p class="small muted" style="margin-top:var(--space-2)">A device you sign out stops within the hour at most, and cannot sign back in without your password.</p></div>` : ''}
        </section>

        <section>
          <h3>Your data</h3>
          <p class="small muted">A copy of what ${config.appName} holds about you${isCustomer ? ' and your business' : ''}, as a file you can open or keep.</p>
          <div class="row-wrap">
            <button class="btn" id="data-download">Download my data</button>
            <button class="btn" id="data-correct-open">Ask for a correction</button>
            <button class="btn" id="data-delete">Ask for my data to be deleted</button>
          </div>
          <form id="data-correct" class="stack-sm" hidden style="margin-top:var(--space-3)">
            <label class="field"><span class="label">What is wrong, and what should it say?</span>
              <textarea class="textarea" name="note" rows="3" maxlength="1000" required></textarea></label>
            <div><button class="btn primary" type="submit">Send request</button></div>
          </form>
        </section>

        ${isCustomer ? html`<section>
          <h3>Offers</h3>
          <label class="check"><input type="checkbox" id="offers" ${consent.marketing ? 'checked' : ''}>
            Send me offers and price updates <span class="muted small">(order and delivery messages are sent either way)</span></label>
        </section>` : ''}

        <p class="small muted"><a href="${webRoot}page.html?slug=privacy" target="_blank" rel="noopener">Privacy policy</a></p>
      </div>`);
  }

  on(el, 'click', '[data-end-session]', async (_e, button) => {
    try { await withBusy(button, () => endSession(button.dataset.endSession)); toast('That device has been signed out.', 'success'); await draw(); }
    catch (error) { reportError(error); }
  });
  on(el, 'click', '#sign-out-others', async (_e, button) => {
    try { await withBusy(button, () => signOutOtherSessions()); toast('Signed out everywhere else.', 'success'); await draw(); }
    catch (error) { reportError(error); }
  });
  on(el, 'click', '#data-download', async (_e, button) => {
    try {
      const file = exportFile(await withBusy(button, () => myDataExport()));
      downloadFile(file.name, file.text, 'application/json;charset=utf-8');
    } catch (error) { reportError(error); }
  });
  on(el, 'click', '#data-correct-open', () => { const form = $('#data-correct', el); form.hidden = !form.hidden; if (!form.hidden) form.elements.note.focus(); });
  on(el, 'submit', '#data-correct', async (event, form) => {
    event.preventDefault();
    const note = form.elements.note.value.trim();
    if (!note) return;
    try {
      const done = await withBusy($('button[type="submit"]', form), () => requestDataAction('correction', note));
      toast(done?.ticket_number ? `Sent — ticket ${done.ticket_number}. We will reply there.` : 'Sent. We will be in touch.', 'success');
      form.reset(); form.hidden = true;
    } catch (error) { reportError(error); }
  });
  on(el, 'click', '#data-delete', async (_e, button) => {
    const ok = await confirmDialog(
      'Ask us to delete the personal data we hold about you? Nothing is deleted straight away: a person will review the request and reply. Invoices and tax records have to be kept for the period the law requires.',
      { confirmText: 'Send request', danger: true });
    if (!ok) return;
    try {
      const done = await withBusy(button, () => requestDataAction('deletion'));
      toast(done?.ticket_number ? `Request sent — ticket ${done.ticket_number}.` : 'Request sent. We will be in touch.', 'success');
    } catch (error) { reportError(error); }
  });
  on(el, 'change', '#offers', async (_e, box) => {
    try { await setMarketingConsent(box.checked); toast(box.checked ? 'You will get offers and price updates.' : 'No offers will be sent.', 'success'); }
    catch (error) { box.checked = !box.checked; reportError(error); }
  });

  await draw().catch(reportError);
  return { close };
}
