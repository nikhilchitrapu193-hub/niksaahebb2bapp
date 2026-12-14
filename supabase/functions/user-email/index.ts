// =============================================================================
// user-email — Supabase Edge Function (14 Dec 2026)
//
// A SUPER ADMIN changes the email address of any login (staff, driver or
// customer) from the Team screen: a mistyped address, a person who lost their
// mailbox, an invite that never arrived. Changing another user's email needs
// the service-role key, so it runs here. The new address is marked confirmed,
// so nothing has to be delivered for the change to work; the password stays.
// One audit_log row per change (old and new address, who did it).
//
// Deploy:  supabase functions deploy user-email
// Call:    supabase.functions.invoke('user-email', { body: { user_id, email } })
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
    return json(403, { error: "Only a super admin can change an email address" });
  }

  // ---- 2. Whose email, to what?
  let body: { user_id?: string; email?: string };
  try { body = await req.json(); } catch { return json(400, { error: "Invalid JSON" }); }
  const email = (body.email ?? "").trim().toLowerCase();
  if (!body.user_id) return json(400, { error: "user_id is required" });
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) || email.length > 254) return json(400, { error: "Enter a valid email address" });

  const { data: target, error: targetError } = await admin.auth.admin.getUserById(body.user_id);
  if (targetError || !target?.user) return json(404, { error: "User not found" });
  const oldEmail = target.user.email ?? "";
  if (oldEmail.toLowerCase() === email) return json(400, { error: "That is already this user's email address" });

  // ---- 3. Change it. Supabase refuses an address another login already uses.
  const { error } = await admin.auth.admin.updateUserById(body.user_id, { email, email_confirm: true });
  if (error) {
    const message = /already (been )?registered|already exists|duplicate/i.test(error.message)
      ? "Another login already uses that email address."
      : error.message;
    return json(400, { error: message });
  }

  // ---- 4. Audit.
  await admin.from("audit_log").insert({
    table_name: "auth.users", row_id: body.user_id, action: "update", changed_by: caller.user.id,
    changes: { email: { old: oldEmail, new: email } },
  });
  return json(200, { ok: true, user_id: body.user_id, email });
});
