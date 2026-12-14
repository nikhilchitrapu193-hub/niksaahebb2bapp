// =============================================================================
// user-login — Supabase Edge Function (14 Dec 2026)
//
// A SUPER ADMIN corrects any login (staff, driver or customer) from the Team
// screen, so nobody is stuck waiting for an email that never arrives:
//   set_email     change the email address (mistyped, lost mailbox)
//   set_password  set a password to pass on by phone or WhatsApp
// Both need the service-role key, so they run here. Both mark the email as
// confirmed, so nothing has to be delivered for the login to work.
// One audit_log row per action: who, whose login, old and new address — never
// the password.
//
// Deploy:  supabase functions deploy user-login
// Call:    supabase.functions.invoke('user-login', { body: { action, user_id, email? , password? } })
// =============================================================================

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
function json(status: number, body: unknown) {
  return new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(405, { error: "POST only" });

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

  // ---- 1. Who is calling? An active super admin, nobody else.
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token) return json(401, { error: "Not signed in" });
  const { data: caller, error: callerError } = await admin.auth.getUser(token);
  if (callerError || !caller?.user) return json(401, { error: "Invalid session" });
  const { data: profile } = await admin.from("profiles").select("role, team_role, is_active").eq("id", caller.user.id).maybeSingle();
  if (!profile || !profile.is_active || profile.role !== "admin" || profile.team_role !== "super_admin") {
    return json(403, { error: "Only a super admin can change another person's login" });
  }

  // ---- 2. Whose login, which action?
  let body: { action?: string; user_id?: string; email?: string; password?: string };
  try { body = await req.json(); } catch { return json(400, { error: "Invalid JSON" }); }
  if (body.action !== "set_email" && body.action !== "set_password") return json(400, { error: `Unknown action: ${body.action}` });
  if (!body.user_id) return json(400, { error: "user_id is required" });
  const { data: target, error: targetError } = await admin.auth.admin.getUserById(body.user_id);
  if (targetError || !target?.user) return json(404, { error: "User not found" });
  const oldEmail = target.user.email ?? "";

  let changes: Record<string, unknown>;
  if (body.action === "set_email") {
    const email = (body.email ?? "").trim().toLowerCase();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) || email.length > 254) return json(400, { error: "Enter a valid email address" });
    if (oldEmail.toLowerCase() === email) return json(400, { error: "That is already this user's email address" });
    // Supabase refuses an address another login already uses.
    const { error } = await admin.auth.admin.updateUserById(body.user_id, { email, email_confirm: true });
    if (error) {
      return json(400, { error: /already (been )?registered|already exists|duplicate/i.test(error.message) ? "Another login already uses that email address." : error.message });
    }
    changes = { email: { old: oldEmail, new: email } };
  } else {
    const password = body.password ?? "";
    if (password.length < 8 || password.length > 72) return json(400, { error: "The password needs 8 to 72 characters" });
    const { error } = await admin.auth.admin.updateUserById(body.user_id, { password, email_confirm: true });
    if (error) return json(400, { error: error.message });
    changes = { password_set: { email: oldEmail } };
  }

  // ---- 3. Audit (never the password).
  await admin.from("audit_log").insert({
    table_name: "auth.users", row_id: body.user_id, action: "update", changed_by: caller.user.id, changes,
  });
  return json(200, { ok: true, action: body.action, user_id: body.user_id });
});
