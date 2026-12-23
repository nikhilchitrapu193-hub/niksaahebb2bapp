// =============================================================================
// idle.js — sign the admin app out when nobody has touched it for a while.
//
// A warehouse tablet or an office laptop left open is the easiest way into the
// admin screens: no password to guess. After `minutes` without a tap, a key or
// a scroll, the session is ended. Activity is shared between tabs through
// localStorage, so working in one admin tab keeps the others alive, and a tab
// that was asleep (a closed laptop lid) is checked the moment it wakes.
//
// Used by the admin app only. Drivers and customers are not signed out: a
// driver's phone has to stay usable through a delivery round.
// =============================================================================

const KEY = 'fs:last-activity';

/** Pure: 'active', 'warn' (the last `warnSeconds`) or 'expired'. Times are in milliseconds. */
export function idleState(lastActivity, now, limitMinutes, warnSeconds = 60) {
  const idle = now - lastActivity;
  const limit = limitMinutes * 60_000;
  if (idle >= limit) return 'expired';
  if (idle >= limit - warnSeconds * 1000) return 'warn';
  return 'active';
}

/**
 * Start watching. onWarn fires once, a minute before; onExpire fires once.
 * Returns { check, mark, stop } — check() and mark() are exposed for tests.
 */
export function startIdleSignOut({ minutes, onExpire, onWarn, win = window, storage = win.localStorage, now = () => Date.now(), everyMs = 15_000 }) {
  if (!minutes || minutes <= 0) return { check() {}, mark() {}, stop() {} };
  let local = now();
  let lastWrite = 0;
  let warned = false;
  let stopped = false;

  const shared = () => { try { return Number(storage.getItem(KEY)) || 0; } catch { return 0; } };
  const mark = () => {
    local = now();
    warned = false;
    // Writing on every mouse move would be wasteful; once every few seconds is plenty.
    if (local - lastWrite > 5000) { lastWrite = local; try { storage.setItem(KEY, String(local)); } catch { /* private mode */ } }
  };
  const check = () => {
    if (stopped) return 'stopped';
    const state = idleState(Math.max(local, shared()), now(), minutes);
    if (state === 'expired') { stop(); onExpire?.(); } else if (state === 'warn' && !warned) { warned = true; onWarn?.(); }
    return state;
  };
  const activity = ['pointerdown', 'keydown', 'wheel', 'touchstart'];
  const onVisible = () => { if (!win.document?.hidden) check(); };
  const stop = () => {
    stopped = true;
    win.clearInterval(timer);
    activity.forEach((type) => win.removeEventListener(type, mark));
    win.document?.removeEventListener('visibilitychange', onVisible);
  };

  activity.forEach((type) => win.addEventListener(type, mark, { passive: true }));
  win.document?.addEventListener('visibilitychange', onVisible);
  const timer = win.setInterval(check, everyMs);
  lastWrite = 0;
  mark();
  return { check, mark, stop };
}
