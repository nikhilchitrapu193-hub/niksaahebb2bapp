// =============================================================================
// security.js — Settings → Security & privacy.
//
//   * Who is signed in right now, on what, from where — and a way to end a
//     session (your own for anyone; anybody's for a super admin).
//   * The hours your business works, so "a sensitive change at 3 a.m." means
//     something on the dashboard's alerts.
//   * The privacy notice switch and the grievance contact (migration 035).
//   * Security alerts by email to super admins, with a test button (migration 037),
//     and the daily summary that also arrives on quiet days (migration 042).
//   * How long delivery photos are kept before they are removed (migration 038).
//   * Copies of your app, tripwires and deleting old records: security-tools.js
//     (migrations 040 and 041).
//
// Nothing on this screen is the security itself: sessions live in Supabase, the
// alert rules live in the database (security_alerts), and ending someone else's
// session is refused there unless you are a super admin with the code step
// passed. This is the window onto it. Two-step login is on the Company tab.
// =============================================================================

import { html, mount, on, $, withBusy, toast, reportError, confirmDialog, formatDateTime, openModal } from '../../core/ui.js';
import { getCompanySettings, saveCompanySettings, listActiveSessions, endSession, signOutOtherSessions,
         alertEmailStatus, queueTestAlertEmail, sendNotificationsNow, dailySummaryPreview, queueDailySummaryNow } from '../../core/api.js';
import { drawSecurityTools, wireSecurityTools } from './security-tools.js';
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

const JOB_NAMES = { send: 'Sending messages', alerts: 'Sending alert emails', tidy_files: 'Removing old photos and documents' };

/**
 * What the "Security alerts by email" card says about the state of things, worst news first.
 * Pure; exported for tests. Returns [{ tone: 'warn' | 'ok' | 'info', text }].
 */
export function alertEmailNotes(mail) {
  const notes = [];
  const last = mail.last;
  if (last?.status === 'skipped') {
    notes.push({ tone: 'warn', text: `The last alert email was not sent: no email service is connected yet${last.error ? ` (${last.error})` : ''}. Connecting one is free and takes about ten minutes: docs/deployment.md, “Email for alerts and customer messages”.` });
  } else if (last?.status === 'failed') {
    notes.push({ tone: 'warn', text: `The email service refused the last alert email${last.error ? `: ${last.error}` : ''}.` });
  }
  for (const job of mail.jobs ?? []) {
    if (job.status != null && !(job.status >= 200 && job.status <= 299)) {
      notes.push({ tone: 'warn', text: `${JOB_NAMES[job.job] ?? job.job} failed on its last run${job.error ? `: ${job.error}` : ` (the server answered ${job.status})`}.` });
    }
  }
  if (!mail.scheduler_ready) {
    notes.push({ tone: 'warn', text: 'The automatic sender is not set up on this database, so an alert email waits until someone presses “Send now” under Notifications. One command fixes it: docs/deployment.md, “The scheduler”.' });
  }
  if (Number(mail.waiting) > 0) notes.push({ tone: 'info', text: `${mail.waiting} alert email${Number(mail.waiting) === 1 ? ' is' : 's are'} waiting to be sent.` });
  if (last?.status === 'sent') notes.push({ tone: 'ok', text: `The last alert email was sent ${formatDateTime(last.at)}${last.provider ? ` through ${last.provider}` : ''}.` });
  if (!last && notes.length === 0) notes.push({ tone: 'info', text: 'No alert email has been sent yet. Use the test button to check that one reaches you.' });
  if (mail.summary_enabled) {
    notes.push({ tone: 'info', text: mail.summary_last
      ? `The last daily summary was queued ${formatDateTime(mail.summary_last)}.`
      : `The first daily summary goes out at the next ${hourLabel(Number(mail.summary_hour ?? 8))}.` });
  }
  return notes;
}

/** What happened to an email that was just queued and pushed out, as a toast. `what` is "Test email" or "The summary". */
function reportSend(result, what) {
  if (result.job !== 'alerts') toast('Queued. The server function has not been updated yet, so it goes out with the next “Send now”.', 'info');
  else if (result.sent > 0) toast(`${what} sent. Check your inbox, and the spam folder the first time.`, 'success');
  else if (result.skipped > 0) toast('Not sent: no email service is connected yet. The note on this card says how.', 'error');
  else if (result.failed > 0) toast('The email service refused it. The reason is shown on this card.', 'error');
  else toast('Queued. It goes out with the next five-minute run.', 'info');
}

export async function renderSecurity(container, me) {
  const readOnly = !can(me, 'settings', 'edit');
  const isSuperAdmin = me.profile?.team_role === 'super_admin';

  async function draw() {
    const [s, sessions, mail] = await Promise.all([getCompanySettings(), listActiveSessions().catch(() => null), alertEmailStatus().catch(() => null)]);
    const disabled = readOnly ? 'disabled' : '';
    mount(container, html`
      <div class="page-head"><div><h1>Settings</h1><p>Who is signed in, when alerts fire and who is emailed, how long delivery photos are kept, copies of your app, tripwires, deleting old records, and the privacy notice.</p></div></div>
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

      <form class="card card-pad stack" id="alert-email-form" style="margin-top:var(--space-6)" novalidate>
        <div><h2 style="margin-bottom:var(--space-1)">Security alerts by email</h2>
          <p class="small muted" style="margin:0">A few minutes after a new alert appears, every active super admin gets one short email saying what happened.
            It carries titles and times only — the names and figures stay in the app — and it never contains a link. Each alert is emailed once, and nobody gets more than twelve in a day.</p></div>
        ${mail === null ? html`<p class="banner warn" style="margin:0">Not available yet: this needs a database update (migration 037, “alert emails”) that has not been applied to the live database.</p>` : html`
          <label class="check"><input type="checkbox" name="alert_emails_enabled" ${mail.enabled ? 'checked' : ''} ${disabled}>
            Email security alerts to super admins
            <span class="muted small">(${mail.recipients.length === 0 ? 'no active super admin has an email address' : `goes to ${mail.recipients.join(' and ')}`})</span></label>
          <label class="field" style="max-width:340px"><span class="label">Which alerts</span><select class="select" name="alert_email_level" ${disabled}>
            <option value="high" ${mail.level === 'high' ? 'selected' : ''}>Serious alerts only</option>
            <option value="medium" ${mail.level === 'medium' ? 'selected' : ''}>Serious and medium alerts</option></select>
            <span class="hint">Serious: permissions, logins, two-step removed, bulk deletions or exports, repeated failed sign-ins, a missing safeguard.
              Medium adds delivery holds, deep price cuts, changes and exports outside working hours, and privacy requests.</span></label>
          ${mail.summary_enabled === undefined ? html`<p class="small muted" style="margin:0">The daily summary needs a database update (migration 042, “daily summary and alerts”) that has not been applied yet.</p>` : html`
          <label class="check"><input type="checkbox" name="daily_summary_enabled" ${mail.summary_enabled ? 'checked' : ''} ${disabled}>
            Also send a daily summary
            <span class="muted small">(one email a day to the same people, also when nothing happened: it then says “All quiet”. A day with no email at all means something is wrong.)</span></label>
          <label class="field" style="max-width:260px"><span class="label">Send the summary from</span><select class="select" name="daily_summary_hour" ${disabled}>
            ${HOURS.slice(0, 24).map((h) => html`<option value="${h}" ${h === Number(mail.summary_hour ?? 8) ? 'selected' : ''}>${hourLabel(h)}</option>`)}</select>
            <span class="hint">India time. It goes with the first five-minute run at or after this hour, once a day. Counts and alert titles only.</span></label>`}
          ${alertEmailNotes(mail).map((n) => html`<p class="${n.tone === 'warn' ? 'banner warn' : 'small muted'}" style="margin:0">${n.text}</p>`)}
          <div class="row">${readOnly ? '' : html`<button class="btn primary" type="submit">Save alert emails</button>`}
            ${isSuperAdmin ? html`<button class="btn" type="button" id="test-alert-email">Send me a test email</button>` : ''}
            ${isSuperAdmin && mail.summary_enabled !== undefined ? html`<button class="btn" type="button" id="read-summary">Read today's summary</button>
              <button class="btn" type="button" id="send-summary">Send the summary to me now</button>` : ''}</div>
          <p class="small muted" style="margin:0">Switching the alert emails or the daily summary off asks for your authenticator code if you have two-step login. Switching alert emails off is itself an alert.</p>`}
      </form>

      <form class="card card-pad stack" id="photo-form" style="margin-top:var(--space-6)" novalidate>
        <div><h2 style="margin-bottom:var(--space-1)">Delivery photos</h2>
          <p class="small muted" style="margin:0">A proof-of-delivery or loading photo is removed by itself once it has done its job: the order was delivered this many days ago,
            is paid, and has no open ticket or reported issue. An unpaid or disputed order keeps its photo until that is settled, three years at most. The removal is recorded on the order.</p></div>
        ${s.delivery_photo_days === undefined ? html`<p class="banner warn" style="margin:0">Not available yet: this needs a database update (migration 038, “photo retention”) that has not been applied to the live database.</p>` : html`
          <label class="field" style="max-width:260px"><span class="label">Keep delivery photos for (days)</span>
            <input class="input" type="number" name="delivery_photo_days" min="30" max="1095" step="1" required value="${s.delivery_photo_days}" ${disabled}>
            <span class="hint">Between 30 and 1095. 180 is about six months.</span></label>
          ${readOnly ? '' : html`<div><button class="btn primary" type="submit">Save</button></div>`}`}
      </form>

      <section class="card card-pad stack" id="addresses-card" style="margin-top:var(--space-6)"></section>
      ${isSuperAdmin ? html`<section class="card card-pad stack" id="tripwires-card" style="margin-top:var(--space-6)"></section>
      <section class="card card-pad stack" id="retention-card" style="margin-top:var(--space-6)"></section>` : ''}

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
    await drawSecurityTools(container, { s, readOnly });
  }

  wireSecurityTools(container, () => draw());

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
  on(container, 'submit', '#alert-email-form', async (event, form) => {
    event.preventDefault();
    const enabled = form.elements.alert_emails_enabled.checked;
    const changes = { alert_emails_enabled: enabled, alert_email_level: form.elements.alert_email_level.value };
    // The summary's two fields exist only once migration 042 is applied; sending them earlier would fail the whole save.
    const summary = form.elements.daily_summary_enabled;
    if (summary) Object.assign(changes, { daily_summary_enabled: summary.checked, daily_summary_hour: Number(form.elements.daily_summary_hour.value) });
    try {
      await withBusy($('button[type="submit"]', form), () => saveCompanySettings(changes));
      toast(`Alert emails are ${enabled ? 'on' : 'off'}${summary ? `; the daily summary is ${summary.checked ? 'on' : 'off'}` : ''}`, 'success');
      await draw();
    } catch (error) { reportError(error); }
  });
  on(container, 'click', '#read-summary', async (_e, button) => {
    try {
      const summary = await withBusy(button, () => dailySummaryPreview());
      openModal(html`<p><strong>${summary.subject}</strong></p>
        <pre class="small" style="white-space:pre-wrap;font-family:inherit;margin:var(--space-3) 0 0" data-summary-body>${summary.body}</pre>`, { title: 'Today\'s summary, as it would be emailed', wide: true });
    } catch (error) { reportError(error); }
  });
  on(container, 'click', '#send-summary', async (_e, button) => {
    try {
      const result = await withBusy(button, async () => {
        await queueDailySummaryNow();
        return sendNotificationsNow({ job: 'alerts' });
      });
      reportSend(result, 'The summary');
      await draw();
    } catch (error) { reportError(error); }
  });
  on(container, 'click', '#test-alert-email', async (_e, button) => {
    try {
      const result = await withBusy(button, async () => {
        await queueTestAlertEmail();
        return sendNotificationsNow({ job: 'alerts' });
      });
      reportSend(result, 'Test email');
      await draw();
    } catch (error) { reportError(error); }
  });
  on(container, 'submit', '#photo-form', async (event, form) => {
    event.preventDefault();
    const days = Number(form.elements.delivery_photo_days.value);
    if (!Number.isInteger(days) || days < 30 || days > 1095) { toast('Give a whole number of days between 30 and 1095.', 'error'); return; }
    try {
      await withBusy($('button[type="submit"]', form), () => saveCompanySettings({ delivery_photo_days: days }));
      toast('Delivery photos are now kept for ' + days + ' days', 'success');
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
