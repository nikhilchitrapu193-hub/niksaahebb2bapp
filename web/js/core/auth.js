// =============================================================================
// auth.js — sign-in, sign-up, sign-out and the per-page access guard.
//
// Roles live in the database (profiles.role). The browser can READ its own
// role to decide which screens to show, but it can never CHANGE it — and every
// database call re-checks the role server-side, so hiding a button here is a
// convenience, not the security boundary.
// =============================================================================

import { supabase } from './supabase.js';
import { ROLE_HOME, ROLE_LOGIN, webRoot } from './config.js';
import { toPermissionSet } from './permissions.js';

/** Throw a readable Error if a Supabase call returned one. */
function check({ data, error }) {
  if (error) throw new Error(error.message);
  return data;
}

/**
 * May this address try this email right now? Asked before the password is sent
 * (migration 033). Five wrong passwords from one network address make that
 * address wait. A failure to answer never blocks sign-in.
 *
 * What this is not: a lock inside Supabase. Someone guessing passwords with a
 * script, not through these pages, never asks this question — two-step login
 * is what stops them. This slows guessing through the site and leaves a record.
 */
export async function loginGate(email) {
  try {
    const { data, error } = await supabase.rpc('login_gate', { p_email: email });
    if (error || !data) return { allowed: true, wait_seconds: 0 };
    return data;
  } catch { return { allowed: true, wait_seconds: 0 }; }
}

/** History only: never let a logging failure stop someone signing in. */
export async function recordLoginAttempt(email, succeeded, app) {
  try { await supabase.rpc('record_login_attempt', { p_email: email, p_succeeded: succeeded, p_app: app ?? null }); } catch { /* ignore */ }
}

/** "Try again in 1 minute" / "in 12 minutes". */
export function waitMessage(seconds) {
  const minutes = Math.max(1, Math.ceil(Number(seconds || 0) / 60));
  return `Too many wrong passwords. Try again in ${minutes} minute${minutes === 1 ? '' : 's'}, or use "Forgot password".`;
}

/**
 * Log in with email + password. Returns the Supabase session.
 * `app` ('admin' | 'restaurant' | 'delivery') only labels the sign-in history.
 */
export async function signIn(email, password, app) {
  const address = email.trim();
  const gate = await loginGate(address);
  if (!gate.allowed) throw new Error(waitMessage(gate.wait_seconds));
  const { data, error } = await supabase.auth.signInWithPassword({ email: address, password });
  if (error) {
    // Only a wrong password counts as a failed attempt; "email not confirmed" is not a guess.
    if (/invalid login credentials/i.test(error.message)) await recordLoginAttempt(address, false, app);
    throw new Error(error.message);
  }
  await recordLoginAttempt(address, true, app);
  return data.session;
}

/**
 * After a correct password: does this account still owe a 6-digit code?
 * Supabase answers from the session — nextLevel is aal2 when an authenticator is
 * set up, currentLevel is aal2 only once the code has been accepted. A failure
 * to answer never blocks sign-in; the database gates still protect the dangerous
 * actions (migration 031).
 */
export async function twoStepPending() {
  try {
    const { data, error } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    if (error) return false;
    return data?.nextLevel === 'aal2' && data?.currentLevel !== 'aal2';
  } catch { return false; }
}

/**
 * Register a new RESTAURANT account. The database trigger handle_new_user()
 * reads these metadata fields and creates the profile + restaurant rows.
 * The role is never taken from here: sign-up always produces a restaurant.
 *
 * Returns { needsEmailConfirmation } — true when Supabase has "Confirm email"
 * switched on and no session was issued yet.
 */
export async function signUpRestaurant({ email, password, fullName, phone, restaurantName, address, gstin, fssai, cityId, pincode, sectorCode, lat, lng }) {
  const data = check(await supabase.auth.signUp({
    email: email.trim(),
    password,
    options: {
      data: {
        full_name: fullName, phone, restaurant_name: restaurantName, address, gstin, fssai,
        city_id: cityId || null, pincode: pincode || null, sector_code: sectorCode || 'restaurant',
        lat: lat ? Number(lat) : null, lng: lng ? Number(lng) : null,   // map pin from "Use my location" (migration 018)
      },
      emailRedirectTo: `${webRoot}restaurant/login.html`,
    },
  }));
  return { needsEmailConfirmation: !data.session };
}

/** Sign out and return to the login page for `role` (or the public home page). */
/**
 * Create a staff login (used only by the first-admin setup). The database
 * trigger makes every sign-up a restaurant with no restaurant row; the caller
 * then promotes it with claimFirstAdmin().
 */
export async function signUpStaff({ email, password, fullName, phone }) {
  const data = check(await supabase.auth.signUp({
    email: email.trim(),
    password,
    options: { data: { full_name: fullName, phone }, emailRedirectTo: `${webRoot}admin/login.html` },
  }));
  return { needsEmailConfirmation: !data.session };
}

export async function signOut(role) {
  await supabase.auth.signOut();
  location.href = role ? loginFor(role) : webRoot;
}

/**
 * Send the sign-up confirmation email again (the first one went to spam, or
 * never arrived). Public: Supabase rate-limits it per address. Returns nothing;
 * the message to the person is the same whether or not the address exists.
 */
export async function resendConfirmation(email) {
  check(await supabase.auth.resend({ type: 'signup', email: email.trim(), options: { emailRedirectTo: `${webRoot}restaurant/login.html` } }));
}

/** Send a password-reset email that returns to reset.html. */
export async function requestPasswordReset(email) {
  check(await supabase.auth.resetPasswordForEmail(email.trim(), {
    redirectTo: `${webRoot}reset.html`,
  }));
}

export async function updatePassword(newPassword) {
  check(await supabase.auth.updateUser({ password: newPassword }));
}

/** The current session, or null. */
export async function getSession() {
  return check(await supabase.auth.getSession()).session;
}

/**
 * Load { user, profile, restaurant, permissions } for the logged-in user.
 * `restaurant` is null for staff. `permissions` is a Set of 'module:action'
 * for admin-app users (empty for everyone else; super admins need none).
 */
export async function loadCurrentUser() {
  const session = await getSession();
  if (!session) return null;

  const { data: profile, error } = await supabase
    .from('profiles').select('*').eq('id', session.user.id).maybeSingle();
  if (error) throw new Error(error.message);
  // No readable profile = account deactivated (RLS hides the row).
  if (!profile || !profile.is_active) return { user: session.user, profile: null, restaurant: null, permissions: new Set() };

  let restaurant = null;
  let permissions = new Set();
  if (profile.role === 'restaurant') {
    // The account this login belongs to: the owner's own, or — migration 020 — the one a member was invited to.
    const { data: rid } = await supabase.rpc('my_restaurant_id');
    const res = rid
      ? await supabase.from('restaurants').select('*').eq('id', rid).maybeSingle()
      : await supabase.from('restaurants').select('*').eq('owner_id', profile.id).maybeSingle();
    restaurant = check(res);
  } else if (profile.role === 'admin' && profile.team_role && profile.team_role !== 'super_admin') {
    const rows = check(await supabase.from('role_permissions').select('module, action').eq('team_role', profile.team_role));
    permissions = toPermissionSet(rows);
  }
  return { user: session.user, profile, restaurant, permissions };
}

/** Where a role should land after login. */
export function homeFor(role) {
  return `${webRoot}${ROLE_HOME[role] ?? ''}`;
}

/** The sign-in page for a role. */
export function loginFor(role) {
  return `${webRoot}${ROLE_LOGIN[role] ?? ''}`;
}

/**
 * Call at the top of every protected page.
 *   const me = await requireRole('admin');
 * Redirects to the login page (or to the user's own home if they have the
 * wrong role) and returns null so the caller can stop. Otherwise returns the
 * current user context.
 */
export async function requireRole(role) {
  const me = await loadCurrentUser();
  if (!me) { location.replace(loginFor(role)); return null; }
  if (!me.profile) {
    await supabase.auth.signOut();
    location.replace(`${loginFor(role)}?reason=disabled`);
    return null;
  }
  if (me.profile.role !== role) { location.replace(homeFor(me.profile.role)); return null; }
  return me;
}
