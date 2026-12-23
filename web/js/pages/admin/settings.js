// =============================================================================
// settings.js — company details printed on every invoice, plus the tab strip
// that leads to the other settings screens (launch, locations, sectors, slots,
// notifications, help centre, security & privacy, roles).
// =============================================================================

import { html, mount, on, $, withBusy, toast, reportError, confirmDialog } from '../../core/ui.js';
import { getCompanySettings, saveCompanySettings, resetTestData, twoStepStatus, listTwoStepFactors,
  startTwoStepEnrolment, confirmTwoStepCode, recordTwoStepEvent, removeTwoStep } from '../../core/api.js';
import { can } from '../../core/permissions.js';

/** Shared tab strip for every settings screen. `active` is the route, e.g. '#locations'. */
export function settingsTabs(me, active) {
  const tabs = [
    { href: '#settings', label: 'Company', show: true },
    { href: '#launch', label: 'Launch', show: true },
    { href: '#locations', label: 'Cities & warehouses', show: true },
    { href: '#sectors', label: 'Sectors & terms', show: true },
    { href: '#slots', label: 'Delivery slots', show: true },
    { href: '#notifications', label: 'Notifications', show: true },
    { href: '#help-centre', label: 'Help centre', show: true },
    { href: '#website', label: 'Website', show: true },
    { href: '#coupons', label: 'Coupons', show: true },
    { href: '#security', label: 'Security & privacy', show: true },
    { href: '#roles', label: 'Roles & permissions', show: can(me, 'team', 'view') },
  ];
  return html`<div class="tabs" role="tablist">
    ${tabs.filter((t) => t.show).map((t) => html`<a role="tab" href="${t.href}" aria-selected="${String(t.href === active)}">${t.label}</a>`)}
  </div>`;
}

export async function renderSettings(container, me) {
  const s = await getCompanySettings();
  // Never let this screen fail because two-step could not be read (an older
  // database, say): the panel just says it is unavailable.
  const two = await twoStepStatus().catch(() => null);
  const readOnly = !can(me, 'settings', 'edit');
  const isSuperAdmin = me.profile?.team_role === 'super_admin';

  mount(container, html`
    <div class="page-head"><div><h1>Settings</h1><p>Company details shown on invoices and used as the seller's details.</p></div></div>
    ${settingsTabs(me, '#settings')}
    <form class="card card-pad stack" id="settings-form" novalidate>
      <div class="form-grid">
        <label class="field span-2"><span class="label">Legal / trading name</span><input class="input" name="name" value="${s.name}" required maxlength="160" ${readOnly ? 'disabled' : ''}></label>
        <label class="field span-2"><span class="label">Address</span><textarea class="textarea" name="address" rows="2" maxlength="400" ${readOnly ? 'disabled' : ''}>${s.address}</textarea></label>
        <label class="field"><span class="label">Phone</span><input class="input" name="phone" value="${s.phone}" maxlength="20" ${readOnly ? 'disabled' : ''}></label>
        <label class="field"><span class="label">Email</span><input class="input" name="email" type="email" value="${s.email}" maxlength="120" ${readOnly ? 'disabled' : ''}></label>
        <label class="field"><span class="label">GSTIN</span><input class="input" name="gstin" value="${s.gstin}" maxlength="15" ${readOnly ? 'disabled' : ''}></label>
        <label class="field"><span class="label">FSSAI licence no.</span><input class="input" name="fssai" value="${s.fssai}" maxlength="20" ${readOnly ? 'disabled' : ''}></label>
        <label class="field span-2"><span class="label">Invoice footer note</span><input class="input" name="invoice_note" value="${s.invoice_note}" maxlength="300" ${readOnly ? 'disabled' : ''}></label>
        <label class="check span-2"><input type="checkbox" name="show_prices_incl_gst" ${s.show_prices_incl_gst ? 'checked' : ''} ${readOnly ? 'disabled' : ''}> Show catalogue prices including GST <span class="muted small">(invoices always show the split)</span></label>
      </div>
      ${readOnly ? html`<p class="muted small">You can view these settings but not change them (needs settings: edit).</p>`
                 : html`<div><button class="btn primary" type="submit">Save settings</button></div>`}
    </form>

    ${two ? html`
      <div class="card card-pad stack" id="two-step" style="margin-top:var(--space-6)">
        <div>
          <h2 style="margin-bottom:var(--space-1)">Two-step login</h2>
          <p class="small muted">A 6-digit code from an authenticator app on your phone, asked for after your password.
            Google Authenticator, Microsoft Authenticator, Authy, 1Password and the iPhone Passwords app all work, and all are free.
            With it set up, the dangerous actions — setting someone's password, changing an email, inviting staff,
            holding deliveries, changing roles — are refused unless the code was entered this sign-in.</p>
        </div>
        ${two.enrolled
          ? html`<p class="banner success" style="margin:0">Set up and active on this account.${two.session_verified ? '' : ' You have not entered a code this sign-in, so the guarded actions will ask you to sign in again.'}</p>
             <div class="row-wrap"><button class="btn danger" id="two-step-remove" ${two.session_verified ? '' : 'disabled'}>Remove two-step</button>
               ${two.session_verified ? '' : html`<span class="hint">To remove it, sign out and sign in again with your code.</span>`}</div>`
          : html`<p class="banner warn" style="margin:0">Not set up on this account.${two.is_super_admin ? ' As a super admin you are the account most worth protecting.' : ''}</p>
             <div><button class="btn primary" id="two-step-start">Set up two-step login</button></div>`}
        <div id="two-step-enrol" hidden></div>
        ${two.is_super_admin ? html`<label class="check" style="border-top:1px solid var(--line,#e5e7eb);padding-top:var(--space-4)">
            <input type="checkbox" id="require-two-step" ${s.require_two_step ? 'checked' : ''} ${two.enrolled ? '' : 'disabled'}>
            Require two-step for every super admin
            <span class="muted small">(${two.enrolled
              ? 'with this on, a super admin who has not set it up is refused those actions outright'
              : 'set yours up first, so turning this on cannot lock you out'})</span></label>` : ''}
      </div>` : ''}

    ${isSuperAdmin ? html`
      <div class="card card-pad" style="border:2px solid var(--danger,#dc2626);margin-top:var(--space-6)">
        <h2 style="color:var(--danger,#dc2626);margin-bottom:var(--space-2)">⚠️ Danger zone</h2>
        <p class="small muted" style="margin-bottom:var(--space-4)">These actions are irreversible and visible only to super admins.</p>

        <div style="display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:var(--space-3)">
          <div>
            <strong>Reset test data</strong>
            <p class="small muted" style="margin:var(--space-1) 0 0">
              Deletes all orders, trips, payments, stock movements, purchase orders, support tickets,
              notifications, quotes, standing orders and coupons — bringing the app back to launch state.
              Users, products, categories, pricing and configuration are kept.
            </p>
          </div>
          <button class="btn danger" id="reset-btn" ${s.test_mode ? '' : 'disabled'} style="white-space:nowrap">Reset test data</button>
        </div>

        <label class="check" style="border-top:1px solid var(--line,#e5e7eb);margin-top:var(--space-4);padding-top:var(--space-4)">
          <input type="checkbox" id="test-mode" ${s.test_mode ? 'checked' : ''}>
          Test mode — the reset above works only while this is on
          <span class="muted small">(switch it off before real customers; the reset is then refused by the database itself, not just hidden here)</span></label>
      </div>` : ''}
  `);

  on(container, 'submit', '#settings-form', async (event, form) => {
    event.preventDefault();
    const v = Object.fromEntries(new FormData(form));
    v.show_prices_incl_gst = form.elements.show_prices_incl_gst.checked;
    try {
      await withBusy($('button[type="submit"]', form), () => saveCompanySettings(v));
      toast('Settings saved', 'success');
    } catch (error) { reportError(error); }
  });

  // ---- Two-step login -------------------------------------------------------
  on(container, 'click', '#two-step-start', async (_e, btn) => {
    try {
      const { factorId, qr, secret } = await withBusy(btn, () => startTwoStepEnrolment());
      const box = $('#two-step-enrol', container);
      box.hidden = false;
      mount(box, html`
        <div class="stack" style="border-top:1px solid var(--line,#e5e7eb);padding-top:var(--space-4);margin-top:var(--space-4)">
          <p class="small"><strong>1.</strong> Open your authenticator app and scan this.
            <strong>2.</strong> Type the 6-digit code it shows.</p>
          <div class="qr-panel">${qr ? html`<img src="${qr}" alt="QR code for your authenticator app" width="200" height="200">` : ''}
            <div><p class="small muted" style="margin:0 0 var(--space-1)">Can't scan? Type this into the app by hand:</p>
              <code class="two-step-secret">${secret}</code>
              <p class="small muted" style="margin-top:var(--space-2)">Scan it on a second phone too if you have one — that spare is your way back in if this phone is lost.</p></div></div>
          <form id="two-step-form" class="row-wrap" novalidate>
            <input class="input code-input" name="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9 ]{6,9}" maxlength="9" required placeholder="123456">
            <input type="hidden" name="factorId" value="${factorId}">
            <button class="btn primary" type="submit">Confirm code</button>
          </form>
          <p class="form-error" id="two-step-error" role="alert"></p>
        </div>`);
    } catch (error) { reportError(error); }
  });

  on(container, 'submit', '#two-step-form', async (event, form) => {
    event.preventDefault();
    const { code, factorId } = Object.fromEntries(new FormData(form));
    const errorLine = $('#two-step-error', container);
    errorLine.textContent = '';
    if (!/^[0-9 ]{6,9}$/.test(code ?? '')) { errorLine.textContent = 'Type the 6 digits shown in the app.'; return; }
    try {
      await withBusy($('button[type="submit"]', form), () => confirmTwoStepCode(factorId, code));
      await recordTwoStepEvent('enrolled');
      toast('Two-step login is on. From the next sign-in you will be asked for a code.', 'success');
      await renderSettings(container, me);
    } catch (error) {
      await recordTwoStepEvent('code_rejected');
      errorLine.textContent = /invalid|expired/i.test(error.message)
        ? 'That code was not accepted. Wait for the next one and type it without spaces. If it keeps failing, check that your phone clock is set automatically.'
        : error.message;
    }
  });

  on(container, 'click', '#two-step-remove', async (_e, btn) => {
    const confirmed = await confirmDialog(
      'Remove two-step login from your account? Your password alone will then be enough for the guarded actions.',
      { confirmText: 'Remove it', danger: true });
    if (!confirmed) return;
    try {
      const [factor] = await listTwoStepFactors();
      if (factor) await withBusy(btn, () => removeTwoStep(factor.id));
      toast('Two-step login removed.', 'success');
      await renderSettings(container, me);
    } catch (error) { reportError(error); }
  });

  on(container, 'change', '#require-two-step', async (_e, box) => {
    try {
      await saveCompanySettings({ require_two_step: box.checked });
      toast(box.checked ? 'Two-step is now required for super admins.' : 'Two-step is no longer required.', 'success');
    } catch (error) { box.checked = !box.checked; reportError(error); }
  });

  if (isSuperAdmin) {
    on(container, 'change', '#test-mode', async (_e, box) => {
      if (!box.checked) {
        try { await saveCompanySettings({ test_mode: false }); toast('Test mode off — the reset is now disabled.', 'success'); await renderSettings(container, me); }
        catch (error) { box.checked = true; reportError(error); }
        return;
      }
      const confirmed = await confirmDialog(
        'Turning test mode back on re-enables "Reset test data", which erases every order, payment and stock movement.\n\nOnly do this if this system holds no real data.',
        { confirmText: 'Turn test mode on', danger: true });
      if (!confirmed) { box.checked = false; return; }
      try { await saveCompanySettings({ test_mode: true }); await renderSettings(container, me); }
      catch (error) { box.checked = false; reportError(error); }
    });

    on(container, 'click', '#reset-btn', async (_e, btn) => {
      const confirmed = await confirmDialog(
        'This will permanently delete all orders, trips, payments, stock, procurement, support tickets, notifications, quotes, standing orders and coupons.\n\nUsers, products, categories, pricing and configuration are kept.\n\nThis cannot be undone. Are you sure?',
        { confirmText: 'Yes, reset everything', danger: true },
      );
      if (!confirmed) return;

      // Double-confirm — they need to mean it
      const confirmed2 = await confirmDialog(
        'Last chance: all transactional data will be permanently erased. Continue?',
        { confirmText: 'Erase and reset', danger: true },
      );
      if (!confirmed2) return;

      try {
        const result = await withBusy(btn, () => resetTestData());
        const d = result.deleted ?? {};
        toast(
          `Reset complete — deleted ${d.orders ?? 0} orders, ${d.trips ?? 0} trips, ${d.payments ?? 0} payments, ${d.stock_movements ?? 0} stock movements`,
          'success',
        );
      } catch (error) { reportError(error); }
    });
  }
}
