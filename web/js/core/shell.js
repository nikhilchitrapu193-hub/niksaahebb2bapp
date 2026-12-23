// =============================================================================
// shell.js — the shared header (brand, navigation, user, sign-out) used by the
// restaurant, admin and delivery apps. Each app passes its own nav links.
// =============================================================================

import { html, mount, $, on, reportError } from './ui.js';
import { signOut } from './auth.js';
import { config } from './config.js';
import { openAccountDialog } from './account-dialog.js';
import { ensureConsent } from './consent.js';

/**
 * Render the header into <header id="app-header"> .
 *   renderShell({ me, subtitle: 'Admin', links: [{ href: '#orders', label: 'Orders' }] })
 * Returns { setBadge(href, count), setActive(href) }.
 */
export function renderShell({ me, subtitle, links = [], extra = '' }) {
  const host = $('#app-header');
  mount(host, html`
    <button class="icon-btn nav-back" id="nav-back" type="button" aria-label="Back" title="Back">←</button>
    <a class="brand" href="./">
      <span class="brand-mark">F</span>
      <span>${config.appName}</span>
      <span class="brand-sub">${subtitle}</span>
    </a>
    <nav class="app-nav" aria-label="Main">
      ${links.map((l) => html`<a class="nav-link" href="${l.href}" data-href="${l.href}">${l.label}<span class="nav-badge" hidden></span></a>`)}
    </nav>
    <div class="header-end">
      ${extra}
      <span class="header-user small muted">${me.profile.full_name || me.user.email}</span>
      <button class="icon-btn" id="my-account" type="button" aria-label="Your account" title="Your account: devices and your data">👤</button>
      <button class="btn small" id="sign-out">Sign out</button>
    </div>`);
  on(host, 'click', '#sign-out', () => signOut(me.profile.role));
  // Devices signed in, a copy of your data, correction and deletion requests (account-dialog.js).
  on(host, 'click', '#my-account', () => openAccountDialog(me).catch(reportError));
  // The privacy notice, when it has been switched on (off by default; consent.js).
  ensureConsent(me).catch(() => {});
  // Back: the previous screen; with nothing to go back to, this app's first screen.
  on(host, 'click', '#nav-back', () => { if (history.length > 1) history.back(); else location.assign('./'); });

  return {
    setActive(href) {
      host.querySelectorAll('.nav-link').forEach((a) => {
        if (a.dataset.href === href) {
          a.setAttribute('aria-current', 'page');
          // The menu scrolls sideways once there are many modules; keep the active one visible.
          a.scrollIntoView?.({ inline: 'nearest', block: 'nearest' });
        } else a.removeAttribute('aria-current');
      });
    },
    setBadge(href, count) {
      const badge = host.querySelector(`.nav-link[data-href="${href}"] .nav-badge`);
      if (!badge) return;
      badge.textContent = count;
      badge.hidden = !count;
    },
  };
}

/**
 * Minimal hash router. routes: { '#orders': renderFn }. renderFn(container)
 * may be async. Unknown hashes fall back to `fallback`.
 */
export function startRouter({ container, routes, fallback, onRoute }) {
  let view = container;
  async function go() {
    // Exact match first; a route key ending in "/" matches a prefix and gets the rest
    // as a parameter ('#product/' → '#product/abc' → 'abc').
    const key = routes[location.hash] ? location.hash
      : Object.keys(routes).find((k) => k.endsWith('/') && location.hash.startsWith(k)) ?? fallback;
    const param = key.endsWith('/') ? decodeURIComponent(location.hash.slice(key.length)) : undefined;
    onRoute?.(key);
    // Every screen wires its click and submit listeners onto the element it is
    // given. Each visit therefore gets a NEW element (same id and classes):
    //   * the last screen's listeners go with the old one — otherwise a screen
    //     visited three times ran every click three times, sending each save or
    //     payment that many times;
    //   * a slow screen that finishes loading after you have moved on draws
    //     into its own, discarded element instead of over the screen you are on.
    const mine = view.cloneNode(false);
    view.replaceWith(mine);
    view = mine;
    mount(mine, html`<div class="loading"><span class="spinner"></span> Loading…</div>`);
    try {
      await routes[key](mine, param);
    } catch (error) {
      console.error(error);
      mount(mine, html`<div class="banner error">${error.message || 'Failed to load this page.'}</div>`);
    }
  }
  window.addEventListener('hashchange', go);
  return go();
}
