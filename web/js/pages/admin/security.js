// =============================================================================
// security.js — Settings → Security & privacy.
//
//   * Who is signed in right now, on what, from where — and a way to end a
//     session (your own for anyone; anybody's for a super admin).
//   * The hours your business works, so "a sensitive change at 3 a.m." means
//     something on the dashboard's alerts.
//   * The privacy notice switch and the grievance contact (migration 035).
//
// Nothing on this screen is the security itself: sessions live in Supabase, the
// alert rules live in the database (security_alerts), and ending someone else's
// session is refused there unless you are a super admin with the code step
// passed. This is the window onto it. Two-step login is on the Company tab.
// =============================================================================

import { html, mount, on, $, withBusy, toast, reportError, confirmDialog, formatDateTime } from '../../core/ui.js';
import { getCompanySettings, saveCompanySettings, listActiveSessions, endSession, signOutOtherSessions } from '../../core/api.js';
import { can } from '../../core/permissions.js';
import { deviceLabel } from '../../core/account-dialog.js';
import { settingsTabs } from './settings.js';
import { config } from '../../core/config.js';

const HOURS = Array.from({ length: 25 }, (_, h) => h);
/** 0 → "12 midnight", 6 → "6 am", 13 → "1 pm", 24 → "12 midnight (end of day)". */
export function hourLabel(h) {
  if (h === 0) return '12 midnight';
  if (h === 24) return '12 midnight (end of day)';
  if (h === 12) return '12 noon';
  return h < 12 ? `${h} am` : `${h - 12} pm`;
}

export async function renderSecurity(container, me) {
  const readOnly = !can(me, 'settings', 'edit');
  const isSuperAdmin = me.profile?.team_role === 'super_admin';

  async function draw() {
    const [s, sessions] = await Promise.all([getCompanySettings(), listActiveSessions().catch(() => null)]);
    const disabled = readOnly ? 'disabled' : '';
    mount(container, html`
      <div class="page-head"><div><h1>Settings</h1><p>Who is signed in, when alerts fire, and the privacy notice.</p></div></div>
      ${settingsTabs(me, '#security')}

      <section class="card card-pad stack" id="sessions">
        <div class="spread"><div><h2 style="margin-bottom:var(--space-1)">Signed-in devices</h2>
          <p class="small muted" style="margin:0">${isSuperAdmin ? 'Everyone who is signed in right now.' : 'The devices your own account is signed in on.'}
            Ending a session stops that device renewing its access; what it already holds runs out within the hour.</p></div>
          <button class="btn" id="sign-out-others">Sign me out everywhere else</button></div>
        ${sessions === null ? html`<p class="banner warn" style="margin:0">This list is unavailable right now.</p>`
          : html`<div class="table-wrap"><table class="table">
            <thead><tr><th>Person</th><th>Device</th><th>Address</th><th>Signed in</th><th>Last active</th><th>Two-step</th><th></th></tr></thead>
            <tbody>${sessions.length === 0 ? html`<tr><td colspan="7"><div class="empty">Nobody is signed in.</div></td></tr>`
              : sessions.map((x) => html`<tr>
                <td>${x.full_name || '—'}<div class="tiny muted">${x.role ?? ''}</div></td>
                <td class="small">${deviceLabel(x.device)}</td>
                <td class="small muted">${x.ip ?? '—'}</td>
                <td class="small nowrap">${formatDateTime(x.signed_in_at)}</td>
                <td class="small nowrap">${formatDateTime(x.last_active_at)}</td>
                <td class="small">${x.two_step ? 'Code entered' : '—'}</td>
                <td class="right">${x.is_current ? html`<span class="badge approved">This device</span>`
                  : html`<button class="btn small danger" data-end-session="${x.id}" data-name="${x.full_name || 'this person'}">End session</button>`}</td>
              </tr>`)}</tbody></table></div>`}
      </section>

      <form class="card card-pad stack" id="hours-form" style="margin-top:var(--space-6)" novalidate>
        <div><h2 style="margin-bottom:var(--space-1)">Working hours for alerts</h2>
          <p class="small muted" style="margin:0">A change to permissions, logins, settings, payments or price lists made by staff outside these hours
            (India time) shows on the dashboard under “Needs a look”. Nothing is blocked — it is only pointed out.</p></div>
        <div class="form-grid">
          <label class="field"><span class="label">Work starts</span><select class="select" name="work_start_hour" ${disabled}>
            ${HOURS.slice(0, 24).map((h) => html`<option value="${h}" ${h === Number(s.work_start_hour ?? 6) ? 'selected' : ''}>${hourLabel(h)}</option>`)}</select></label>
          <label class="field"><span class="label">Work ends</span><select class="select" name="work_end_hour" ${disabled}>
            ${HOURS.slice(1).map((h) => html`<option value="${h}" ${h === Number(s.work_end_hour ?? 23) ? 'selected' : ''}>${hourLabel(h)}</option>`)}</select></label>
        </div>
        ${readOnly ? '' : html`<div><button class="btn primary" type="submit">Save hours</button></div>`}
      </form>

      <form class="card card-pad stack" id="privacy-form" style="margin-top:var(--space-6)" novalidate>
        <div><h2 style="margin-bottom:var(--space-1)">Privacy notice and grievance contact</h2>
          <p class="small muted" style="margin:0">For India's data-protection rules. Everyone can already get a copy of their data and ask for a
            correction or deletion from the 👤 button in the header; requests show on the dashboard and, for customers, as a support ticket.</p></div>
        <label class="check"><input type="checkbox" name="consent_notice_enabled" ${s.consent_notice_enabled ? 'checked' : ''} ${disabled}>
          Ask every account to accept the privacy notice
          <span class="muted small">(off until your privacy policy has been checked by a lawyer; once on, each account is asked once, at its next visit)</span></label>
        <div class="form-grid">
          <label class="field"><span class="label">Notice version</span><input class="input" name="consent_version" value="${s.consent_version ?? '1'}" maxlength="20" required ${disabled}>
            <span class="hint">Change it when the policy changes in a way people must see again — everyone is then asked once more.</span></label>
          <label class="field"><span class="label">Grievance officer</span><input class="input" name="grievance_name" value="${s.grievance_name ?? ''}" maxlength="120" ${disabled}></label>
          <label class="field"><span class="label">Grievance email</span><input class="input" name="grievance_email" type="email" value="${s.grievance_email ?? ''}" maxlength="120" ${disabled}></label>
          <label class="field"><span class="label">Grievance phone</span><input class="input" name="grievance_phone" value="${s.grievance_phone ?? ''}" maxlength="20" ${disabled}></label>
        </div>
        <p class="small muted" style="margin:0">The grievance contact appears in the website footer once it is filled in. Leave it blank until it is real: ${config.appName} never shows invented contact details.</p>
        ${readOnly ? html`<p class="muted small">You can view these settings but not change them (needs settings: edit).</p>`
                   : html`<div><button class="btn primary" type="submit">Save privacy settings</button></div>`}
      </form>`);
  }

  on(container, 'click', '[data-end-session]', async (_e, button) => {
    const ok = await confirmDialog(`End the session of ${button.dataset.name}? They will have to sign in again.`, { confirmText: 'End session', danger: true });
    if (!ok) return;
    try { await withBusy(button, () => endSession(button.dataset.endSession)); toast('Session ended.', 'success'); await draw(); }
    catch (error) { reportError(error); }
  });
  on(container, 'click', '#sign-out-others', async (_e, button) => {
    try { await withBusy(button, () => signOutOtherSessions()); toast('Signed out everywhere else.', 'success'); await draw(); }
    catch (error) { reportError(error); }
  });
  on(container, 'submit', '#hours-form', async (event, form) => {
    event.preventDefault();
    const start = Number(form.elements.work_start_hour.value);
    const end = Number(form.elements.work_end_hour.value);
    if (end <= start) { toast('Work must end after it starts.', 'error'); return; }
    try {
      await withBusy($('button[type="submit"]', form), () => saveCompanySettings({ work_start_hour: start, work_end_hour: end }));
      toast('Working hours saved', 'success');
    } catch (error) { reportError(error); }
  });
  on(container, 'submit', '#privacy-form', async (event, form) => {
    event.preventDefault();
    if (!form.checkValidity()) { toast('Give the notice a version (for example 1).', 'error'); return; }
    const v = Object.fromEntries(new FormData(form));
    const turningOn = form.elements.consent_notice_enabled.checked;
    if (turningOn && !(await confirmDialog('Switch the privacy notice on? Every account — customers, drivers and staff — will be asked to accept it at their next visit.', { confirmText: 'Switch on' }))) return;
    try {
      await withBusy($('button[type="submit"]', form), () => saveCompanySettings({
        consent_notice_enabled: turningOn, consent_version: v.consent_version.trim(),
        grievance_name: v.grievance_name.trim(), grievance_email: v.grievance_email.trim(), grievance_phone: v.grievance_phone.trim(),
      }));
      toast('Privacy settings saved', 'success');
    } catch (error) { reportError(error); }
  });

  await draw();
}
