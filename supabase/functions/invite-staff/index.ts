// =============================================================================
// invite-staff — Supabase Edge Function
//
// Lets an ADMIN invite a new admin or delivery person by email, straight from
// the Team screen. Creating users needs the service-role key, which must never
// reach a browser, so this small server-side function does it:
//
//   1. Check the caller's JWT belongs to an active admin with team:edit, and
//      that two-step login was satisfied this sign-in (migration 031).
//   2. auth.admin.inviteUserByEmail() — Supabase emails a magic link; or, when
//      a password is given, auth.admin.createUser() and no email at all.
//   3. Set the new profile's role (the sign-up trigger always creates
//      'restaurant'; only this function and admin_set_team_member change it).
//
// Deploy:  supabase functions deploy invite-staff   (or via the dashboard)
// Call:    supabase.functions.invoke('invite-staff', { body: { email, role, full_name, redirect_to } })
// The invitee follows the emailed link to /reset.html?role=<role>, sets a
// password, and signs in on their role's login page.
// =============================================================================

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(status: number, body: unknown) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(405, { error: "POST only" });

  const url = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });

  // ---- 1. Who is calling? Must be an active admin. ------------------------
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token) return json(401, { error: "Not signed in" });

  const { data: caller, error: callerError } = await admin.auth.getUser(token);
  if (callerError || !caller?.user) return json(401, { error: "Invalid session" });

  const { data: profile } = await admin
    .from("profiles").select("role, team_role, is_active").eq("id", caller.user.id).maybeSingle();
  if (!profile || profile.role !== "admin" || !profile.is_active) {
    return json(403, { error: "Admins only" });
  }
  // Same rule as admin_set_team_member(): team:edit, and super admins have everything.
  if (profile.team_role !== "super_admin") {
    const { data: perm } = await admin.from("role_permissions").select("team_role")
      .eq("team_role", profile.team_role).eq("module", "team").eq("action", "edit").maybeSingle();
    if (!perm) return json(403, { error: "Needs team: edit" });
  }

  // ---- 1b. Two-step login (migration 031) ----------------------------------
  // This function acts with the service key, so the database cannot see who
  // asked. We open a second connection carrying the caller's OWN token and let
  // the database apply the very same rule it applies to holds, roles and the
  // reset — one rule, one wording, in one place. It passes for an account with
  // no authenticator set up, so nobody is locked out by this shipping.
  const asCaller = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
    auth: { persistSession: false },
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { error: twoStepError } = await asCaller.rpc("require_two_step", { p_action: "invite or create a staff login" });
  if (twoStepError) return json(403, { error: twoStepError.message });

  // ---- 2. Validate input ----------------------------------------------------
  let body: { email?: string; role?: string; full_name?: string; team_role?: string | null; redirect_to?: string; password?: string };
  try { body = await req.json(); } catch { return json(400, { error: "Invalid JSON" }); }

  const email = (body.email ?? "").trim().toLowerCase();
  const role = body.role;
  const fullName = (body.full_name ?? "").trim().slice(0, 120);
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return json(400, { error: "Enter a valid email" });
  if (role !== "admin" && role !== "delivery") return json(400, { error: "Role must be admin or delivery" });

  // The team role (city manager, picker, ...) decides what an admin-app user
  // may do. Drivers are always 'driver'. Missing = the database default
  // (super_admin for admins), so the Team screen should always send one.
  // Only a super admin may invite another super admin.
  const teamRole = role === "delivery" ? "driver" : (body.team_role ?? "super_admin");
  const { data: roleRow } = await admin.from("team_roles").select("code").eq("code", teamRole).maybeSingle();
  if (!roleRow) return json(400, { error: `Unknown team role: ${teamRole}` });
  if (teamRole === "super_admin" && profile.team_role !== "super_admin") {
    return json(403, { error: "Only a super admin can invite a super admin" });
  }

  // ---- 3. Create the login ------------------------------------------------
  // With a password: the login exists at once and no email is sent (the admin
  // passes the password on). Without: Supabase emails an invite link.
  const password = body.password ?? "";
  if (password && (password.length < 8 || password.length > 72)) return json(400, { error: "The password needs 8 to 72 characters" });
  const { data: invited, error: inviteError } = password
    ? await admin.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { full_name: fullName } })
    : await admin.auth.admin.inviteUserByEmail(email, { data: { full_name: fullName }, redirectTo: body.redirect_to || undefined });
  if (inviteError) {
    const msg = /already (been )?registered|already exists/i.test(inviteError.message)
      ? "That email already has an account. Change its role in the table below instead."
      : inviteError.message;
    return json(400, { error: msg });
  }

  // ---- 4. Promote the fresh profile (created by the sign-up trigger) ------
  const { error: roleError } = await admin
    .from("profiles").update({ role, team_role: teamRole, full_name: fullName || null }).eq("id", invited.user.id);
  if (roleError) return json(500, { error: `Invited, but could not set role: ${roleError.message}` });

  return json(200, { ok: true, user_id: invited.user.id, email, role, team_role: teamRole, emailed: !password });
});
