// =============================================================================
// functions/appatlas/_middleware.js — Cloudflare Pages Function
//
// Guards every request under /appatlas/ (the generated Knowledge Base: internal
// documentation of screens, tables, policies and migrations). The files are
// static, so without this anyone with the URL could read them, whatever the
// admin menu shows. The rule is the app's own permission, checked by the
// database: the caller sends their Supabase session token, and this function
// asks has_permission('knowledge_base', 'view') AS THAT USER. No secret lives
// here: the URL and the publishable key are the public ones from config.js
// (tests/static.test.js keeps the two copies the same).
//
// Cloudflare runs this for the paths under the folder it sits in. The folder
// must be `functions/` at the repository root (Pages project root directory "/").
// =============================================================================

const SUPABASE_URL = 'https://bzxygscjhvcwahwqgqin.supabase.co';
const SUPABASE_KEY = 'sb_publishable_DrQ5oEUzzdeshkS3tALJQw_vf8yvCFO';

function refuse(status, message) {
  return new Response(JSON.stringify({ error: message }), {
    status,
    headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Robots-Tag': 'noindex, nofollow' },
  });
}

/** True when the token's user holds knowledge_base:view (super admins hold everything). */
export async function mayViewAtlas(token, fetchImpl = fetch) {
  const res = await fetchImpl(`${SUPABASE_URL}/rest/v1/rpc/has_permission`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_module: 'knowledge_base', p_action: 'view' }),
  });
  if (!res.ok) return false;          // expired or forged token: Supabase answers 401
  return (await res.json()) === true;
}

export async function onRequest(context) {
  const token = (context.request.headers.get('Authorization') ?? '').replace(/^Bearer\s+/i, '');
  if (!token) return refuse(401, 'Sign in to the admin app and open Knowledge Base from the menu.');
  let allowed = false;
  try { allowed = await mayViewAtlas(token); } catch { return refuse(503, 'Could not check your permission. Try again.'); }
  if (!allowed) return refuse(403, 'Your role does not have Knowledge Base: View (Settings → Roles).');

  const response = await context.next();
  // Never let a shared cache or the browser keep a copy that a signed-out person could reuse.
  const guarded = new Response(response.body, response);
  guarded.headers.set('Cache-Control', 'private, no-store');
  return guarded;
}
