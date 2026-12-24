// =============================================================================
// team.js — everyone with an account: app role, team role, city / warehouse
// scope, active flag. New ADMIN or DELIVERY staff are invited from this page:
// the invite-staff Edge Function emails them a link, they choose a password,
// and sign in on their role's login page. Sign-up on the public page can only
// ever create a customer. See docs/runbook.md and docs/roles.md.
//
// What a team role may do is set on Settings → Roles & permissions.
// Scope: a city or warehouse here limits WHICH rows the person sees.
// =============================================================================

import { html, mount, on, $, formatDate, reportError, toast, withBusy, openModal } from '../../core/ui.js';
import { listUsers, setTeamMember, inviteStaff, listTeamRoles, listCities, listWarehouses, changeUserEmail, setUserPassword,
         listTwoStepUsers, removeTwoStepFor } from '../../core/api.js';
import { can } from '../../core/permissions.js';

const ROLES = ['admin', 'restaurant', 'delivery'];

export async function renderTeam(container, me) {
  const editable = can(me, 'team', 'edit');
  const superAdmin = me.profile.team_role === 'super_admin';
  // Who has two-step login is for super admins only; anything short of a list (an older database, a refusal) shows nothing.
  const [users, teamRoles, cities, warehouses, twoStep] = await Promise.all([listUsers(), listTeamRoles(), listCities(), listWarehouses(),
    superAdmin ? listTwoStepUsers().catch(() => null) : null]);
  const hasTwoStep = (id) => Array.isArray(twoStep) && twoStep.includes(id);
  const staffRoles = teamRoles.filter((r) => r.code !== 'driver');
  /** A driver or a customer has no admin team role; say so rather than showing the first option. */
  const outsideLabel = (code) => (code === 'driver' ? 'Driver — delivery app' : code ? code : 'No admin role');
  const cityName = Object.fromEntries(cities.map((c) => [c.id, c.name]));

  // When the person's real role is not one of the admin roles (a driver, or a
  // customer with none at all) the browser would otherwise select the FIRST
  // option and show "Super admin" — which was both alarming to read and, on
  // save, actually granted. So the real role is offered as its own option.
  const teamRoleOptions = (current) => html`${staffRoles.some((r) => r.code === current) ? '' : html`
      <option value="${current ?? ''}" selected>${outsideLabel(current)}</option>
      ${current ? html`<option value="">Choose a role…</option>` : ''}`}
    ${staffRoles.map((r) => html`<option value="${r.code}" ${r.code === current ? 'selected' : ''}>${r.name}</option>`)}`;

  mount(container, html`
    <div class="page-head"><div><h1>Team &amp; users</h1><p>${users.length} accounts · roles are defined under <a href="#roles">Settings → Roles</a></p></div></div>
    ${editable ? html`<form class="card card-pad" id="invite-form" novalidate style="margin-bottom:var(--space-5)">
      <h2 style="margin-bottom:var(--space-3)">Invite a team member</h2>
      <div class="row-wrap" style="align-items:flex-end">
        <label class="field grow"><span class="label">Email</span><input class="input" name="email" type="email" required placeholder="name@example.com"></label>
        <label class="field grow"><span class="label">Name (optional)</span><input class="input" name="fullName" maxlength="120"></label>
        <label class="field"><span class="label">App</span><select class="select" name="role">
          <option value="admin">Admin app</option><option value="delivery">Delivery app</option></select></label>
        <label class="field"><span class="label">Team role</span><select class="select" name="teamRole">${teamRoleOptions('support')}</select></label>
        <label class="field"><span class="label">Password (optional)</span><input class="input" name="password" type="text" minlength="8" maxlength="72" autocomplete="off" placeholder="skip the email"></label>
        <button class="btn primary" type="submit">Add</button>
      </div>
      <p class="muted small" style="margin-top:var(--space-2)">With a password: the login works at once and no email is sent; tell them the password and they sign in at their app's login page. Without: they receive an email link and choose a password. Set their city / warehouse below once they appear.</p>
      <p class="form-error" id="invite-error" role="alert"></p>
    </form>` : ''}
    <div class="card"><div class="table-wrap"><table class="table">
      <thead><tr><th>User</th><th>App</th><th>Team role</th><th>City</th><th>Warehouse</th><th>Active</th><th>Joined</th><th></th></tr></thead>
      <tbody>${users.map((u) => {
        const self = u.id === me.user.id;
        const locked = self || !editable;
        const isStaff = u.role !== 'restaurant';
        return html`<tr data-row="${u.id}">
          <td><strong>${u.full_name || u.email}</strong><div class="muted small">${u.email}${u.restaurant_name ? ` · ${u.restaurant_name}` : ''}${hasTwoStep(u.id) ? html` · <span data-two-step-on>two-step login on</span>` : ''}</div>
            ${superAdmin ? html`<div class="row" style="margin-top:var(--space-1)"><button class="btn small" data-email="${u.email}">Change email</button><button class="btn small" data-password="${u.email}">Set password</button>${
              !self && hasTwoStep(u.id) ? html`<button class="btn small" data-two-step="${u.full_name || u.email}">Remove two-step</button>` : ''}</div>` : ''}</td>
          <td><select class="select small" data-role ${locked ? 'disabled' : ''} aria-label="App">
            ${ROLES.map((r) => html`<option value="${r}" ${r === u.role ? 'selected' : ''}>${r}</option>`)}</select></td>
          <td><select class="select small" data-team-role ${locked || u.role !== 'admin' ? 'disabled' : ''} aria-label="Team role">
            ${teamRoleOptions(u.team_role)}</select></td>
          <td>${isStaff ? html`<select class="select small" data-city ${locked ? 'disabled' : ''} aria-label="City scope">
            <option value="">All cities</option>${cities.map((c) => html`<option value="${c.id}" ${c.id === u.city_id ? 'selected' : ''}>${c.name}</option>`)}</select>` : ''}</td>
          <td>${isStaff ? html`<select class="select small" data-warehouse ${locked ? 'disabled' : ''} aria-label="Warehouse scope">
            <option value="">All warehouses</option>${warehouses.map((w) => html`<option value="${w.id}" data-city="${w.city_id}" ${w.id === u.warehouse_id ? 'selected' : ''}>${w.name} (${cityName[w.city_id] ?? ''})</option>`)}</select>` : ''}</td>
          <td><label class="check"><input type="checkbox" data-active ${u.is_active ? 'checked' : ''} ${locked ? 'disabled' : ''}> <span class="small">Active</span></label></td>
          <td class="muted nowrap">${formatDate(u.created_at)}</td>
          <td class="right">${self ? html`<span class="muted small">You</span>` : editable ? html`<button class="btn small" data-save>Save</button>` : ''}</td></tr>`;
      })}</tbody></table></div></div>`);

  on(container, 'submit', '#invite-form', async (event, form) => {
    event.preventDefault();
    const error = $('#invite-error', container);
    error.textContent = '';
    if (!form.checkValidity()) { error.textContent = 'Enter a valid email address.'; return; }
    const v = Object.fromEntries(new FormData(form));
    if (v.password && v.password.length < 8) { error.textContent = 'The password needs at least 8 characters (or leave it empty to send an email invite).'; return; }
    try {
      await withBusy($('button[type="submit"]', form), () => inviteStaff({ email: v.email, role: v.role, fullName: v.fullName, teamRole: v.role === 'delivery' ? 'driver' : v.teamRole, password: v.password }));
      toast(v.password ? `${v.email} can sign in now with that password` : `Invite sent to ${v.email}`, 'success');
      renderTeam(container, me);
    } catch (err) { error.textContent = err.message; }
  });

  // The team role belongs to admin-app users only: a driver is always 'driver', a customer has none.
  on(container, 'change', '[data-role]', (_e, select) => {
    const teamSelect = $('[data-team-role]', select.closest('tr'));
    const toAdmin = select.value === 'admin';
    teamSelect.disabled = !toAdmin;
    // Moving someone into the admin app from a driver or customer account clears
    // the box, so a team role has to be chosen. Nothing is granted just because
    // an option happened to be showing.
    if (toAdmin && !staffRoles.some((r) => r.code === teamSelect.value)) teamSelect.value = '';
  });

  // Super admin: correct a mistyped or dead email address. No email has to arrive for it to work.
  on(container, 'click', '[data-email]', (_e, button) => {
    const userId = button.closest('tr').dataset.row;
    const { el, close } = openModal(html`
      <form id="email-form" novalidate>
        <p class="muted small">Current: ${button.dataset.email}. The person signs in with the new address and the same password.</p>
        <label class="field"><span class="label">New email</span><input class="input" name="email" type="email" required autocomplete="off"></label>
        <p class="form-error" id="email-error" role="alert"></p>
        <div class="row" style="justify-content:flex-end"><button class="btn primary" type="submit">Change email</button></div>
      </form>`, { title: 'Change email address' });
    on(el, 'submit', '#email-form', async (event, form) => {
      event.preventDefault();
      const error = $('#email-error', el);
      error.textContent = '';
      if (!form.checkValidity()) { error.textContent = 'Enter a valid email address.'; return; }
      try {
        await withBusy($('button[type="submit"]', form), () => changeUserEmail(userId, form.elements.email.value.trim()));
        close();
        toast('Email changed', 'success');
        renderTeam(container, me);
      } catch (err) { error.textContent = err.message; }
    });
  });

  // Super admin: set a password to pass on by phone or WhatsApp (also confirms the email).
  on(container, 'click', '[data-password]', (_e, button) => {
    const userId = button.closest('tr').dataset.row;
    const { el, close } = openModal(html`
      <form id="password-form" novalidate>
        <p class="muted small">For ${button.dataset.password}. Tell them the password yourself; ask them to change it under their profile after signing in.</p>
        <label class="field"><span class="label">New password (8 characters or more)</span><input class="input" name="password" type="text" required minlength="8" maxlength="72" autocomplete="off"></label>
        <p class="form-error" id="password-error" role="alert"></p>
        <div class="row" style="justify-content:flex-end"><button class="btn primary" type="submit">Set password</button></div>
      </form>`, { title: 'Set a password' });
    on(el, 'submit', '#password-form', async (event, form) => {
      event.preventDefault();
      const error = $('#password-error', el);
      error.textContent = '';
      if (form.elements.password.value.length < 8) { error.textContent = 'The password needs at least 8 characters.'; return; }
      try {
        await withBusy($('button[type="submit"]', form), () => setUserPassword(userId, form.elements.password.value));
        close();
        toast('Password set. They can sign in with it now.', 'success');
      } catch (err) { error.textContent = err.message; }
    });
  });

  // Super admin: the way back in for someone who has lost the phone with their authenticator app (migration 043).
  // The database asks for the helper's own authenticator code; with a password alone it refuses, and says why.
  on(container, 'click', '[data-two-step]', (_e, button) => {
    const userId = button.closest('tr').dataset.row;
    const name = button.dataset.twoStep;
    const { el, close } = openModal(html`
      <form id="two-step-form" novalidate>
        <p>Do this only when <strong>${name}</strong> has lost the phone with their authenticator app and has asked you
          in person, or on a call that you made. A message asking for it is what a thief would send.</p>
        <ul class="small">
          <li>Their authenticator is removed and they are signed out on every device.</li>
          <li>Until they set two-step login up again (Settings → Two-step login), their password alone opens their account.
            If the phone may be in someone else’s hands, close this and use <strong>Set password</strong> first: a phone often has the password saved.</li>
          <li>It is recorded with your name and raises a serious alert.</li>
        </ul>
        <p class="muted small">You must be signed in with your own authenticator code.</p>
        <p class="form-error" id="two-step-error" role="alert"></p>
        <div class="row" style="justify-content:flex-end"><button class="btn danger" type="submit">Remove two-step login for ${name}</button></div>
      </form>`, { title: 'Remove someone else’s two-step login' });
    on(el, 'submit', '#two-step-form', async (event, form) => {
      event.preventDefault();
      const error = $('#two-step-error', el);
      error.textContent = '';
      try {
        const done = await withBusy($('button[type="submit"]', form), () => removeTwoStepFor(userId));
        close();
        toast(`Two-step login removed for ${done?.name ?? name}. They sign in with their password and set it up again.`, 'success');
        renderTeam(container, me);
      } catch (err) { error.textContent = err.message; }
    });
  });

  on(container, 'click', '[data-save]', async (_e, button) => {
    const row = button.closest('tr');
    const role = $('[data-role]', row).value;
    const teamRole = role === 'admin' ? $('[data-team-role]', row).value : role === 'delivery' ? 'driver' : null;
    if (role === 'admin' && !teamRole) {
      toast('Choose a team role before giving this person the admin app.', 'error');
      return;
    }
    try {
      await withBusy(button, () => setTeamMember(row.dataset.row, {
        role,
        isActive: $('[data-active]', row).checked,
        teamRole,
        cityId: $('[data-city]', row)?.value,
        warehouseId: $('[data-warehouse]', row)?.value,
      }));
      toast('User updated', 'success');
    } catch (error) { reportError(error); }
  });
}
