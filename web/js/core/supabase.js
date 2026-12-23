// =============================================================================
// supabase.js — creates the single shared Supabase client.
//
// supabase-js is vendored (web/vendor/supabase.js) and loaded with a classic
// <script> tag BEFORE any module, which defines window.supabase.
// =============================================================================

import { config } from './config.js';

if (!globalThis.supabase?.createClient) {
  throw new Error(
    'supabase-js not loaded. Add <script src="../vendor/supabase.js"></script> before your module script.'
  );
}

// A staging address must never quietly talk to the production database (config.js). Until the
// staging backend is filled in, say so and stop.
if (!config.supabaseUrl || !config.supabaseKey) {
  const note = `This is the ${config.environment} address of ${config.appName}, and no ${config.environment} database is connected to it yet. Nothing here touches the real app.`;
  try {
    document.body.innerHTML = '';
    const box = document.createElement('p');
    box.setAttribute('role', 'alert');
    box.style.cssText = 'max-width:34rem;margin:20vh auto;padding:1.5rem;font:16px/1.5 system-ui,sans-serif;border:1px solid #d97706;border-radius:8px;background:#fffbeb';
    box.textContent = note;
    document.body.append(box);
  } catch { /* no page to write on (tests) */ }
  throw new Error(note);
}

export const supabase = globalThis.supabase.createClient(config.supabaseUrl, config.supabaseKey, {
  auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
});
