// =============================================================================
// environment.js — a strip across the top of every page of a copy that is not
// the real app (the staging copy), so nobody takes test data for real or types
// a real customer's details into it. On production it does nothing at all.
//
// Loaded by errors.js, the one module every page already loads.
// =============================================================================

import { config } from './config.js';

/** The strip for an environment, or null for production. Pure apart from creating the element; exported for tests. */
export function environmentBanner(environment = config.environment) {
  if (!environment || environment === 'production') return null;
  const bar = document.createElement('div');
  bar.id = 'env-banner';
  bar.setAttribute('role', 'status');
  bar.textContent = `${String(environment).toUpperCase()} COPY — test data only. Nothing done here reaches real customers.`;
  bar.style.cssText = 'position:sticky;top:0;z-index:1000;background:#b45309;color:#fff;font:600 13px/1.4 system-ui,sans-serif;text-align:center;padding:4px 8px';
  return bar;
}

/** Put the strip at the top of the page, once. */
export function showEnvironmentBanner() {
  if (typeof document === 'undefined' || !document.body || document.getElementById('env-banner')) return;
  const bar = environmentBanner();
  if (bar) document.body.prepend(bar);
}
