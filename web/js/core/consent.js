// =============================================================================
// consent.js — the privacy notice people agree to before using the app.
//
// OFF by default. It appears only when "Ask every account to accept the privacy
// notice" is switched on under Settings → Security & privacy (migration 035).
// Then each account is asked once per notice version; the agreement is stored
// with its version, time and network address, and never edited afterwards.
//
// The box cannot be closed without choosing: agree, or sign out. Offers are a
// separate, unticked choice — agreeing to the notice is not agreeing to them.
//
// The wording here is a summary that points at the full policy. Whether it is
// the right wording is a legal question; see docs/data-protection.md.
// =============================================================================

import { html } from './ui.js';
import { consentStatus, recordConsent, setMarketingConsent } from './api.js';
import { signOut } from './auth.js';
import { config, webRoot } from './config.js';

/**
 * Ask if this account still owes an answer. Resolves true once agreed (or when
 * there was nothing to ask). Never throws: a notice that cannot load must not
 * lock anyone out of placing an order.
 */
export async function ensureConsent(me, { doc = document } = {}) {
  let status;
  try { status = await consentStatus(); } catch { return true; }
  if (!status?.required) return true;
  const isCustomer = me.profile?.role === 'restaurant';

  return new Promise((resolve) => {
    const overlay = doc.createElement('div');
    overlay.className = 'overlay center';
    overlay.id = 'consent-overlay';
    overlay.innerHTML = html`
      <div class="modal" role="dialog" aria-modal="true" aria-labelledby="consent-title">
        <div class="modal-head"><h2 id="consent-title">Before you continue</h2></div>
        <div class="modal-body stack">
          <p>${config.appName} keeps the details needed to take and deliver orders: names and phone numbers, business and delivery
            addresses, orders and payments, delivery photos, and a record of sign-ins.</p>
          <p>The <a href="${webRoot}page.html?slug=privacy" target="_blank" rel="noopener">privacy policy</a> says what is kept, why, for how long,
            and how to get a copy, a correction or deletion. The <a href="${webRoot}page.html?slug=terms" target="_blank" rel="noopener">terms of service</a> apply to using the app.</p>
          ${isCustomer ? html`<label class="check"><input type="checkbox" id="consent-offers"> Also send me offers and price updates <span class="muted small">(optional — you can change this any time under Your account)</span></label>` : ''}
          <p class="form-error" id="consent-error" role="alert"></p>
          <div class="row" style="justify-content:flex-end">
            <button class="btn" type="button" id="consent-decline">Not now — sign out</button>
            <button class="btn primary" type="button" id="consent-agree">I have read it and agree</button>
          </div>
        </div>
      </div>`.toString();
    doc.body.append(overlay);

    overlay.querySelector('#consent-decline').addEventListener('click', () => signOut(me.profile?.role));
    overlay.querySelector('#consent-agree').addEventListener('click', async (event) => {
      const button = event.currentTarget;
      button.disabled = true;
      try {
        await recordConsent(status.version);
        if (overlay.querySelector('#consent-offers')?.checked) await setMarketingConsent(true).catch(() => {});
        overlay.remove();
        resolve(true);
      } catch (error) {
        button.disabled = false;
        overlay.querySelector('#consent-error').textContent = error.message;
      }
    });
  });
}
