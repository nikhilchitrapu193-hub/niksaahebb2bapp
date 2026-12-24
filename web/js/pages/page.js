// =============================================================================
// page.js — renders one public content page (About, Terms, Privacy, Refund
// policy…) from content_pages by ?slug=…, plus the shared footer (company
// details, page links, contact) from support_channels() and content_pages.
// Migration 019; edited under Admin → Settings → Website.
// =============================================================================

import { html, mount, $, formatDate } from '../core/ui.js';
import { getContentPage, listContentPages, getSupportChannels } from '../core/api.js';
import { telHref, whatsappHref } from '../core/notify.js';
import { wireBack } from '../core/back.js';

wireBack();   // Back works even when this page was opened in a new tab (back.js)

/**
 * Plain text → headings ("## ") and paragraphs (blank-line separated). Exported for the unit test.
 * A page saved with the two characters "\n" where a line break was meant is read as if it had the line break:
 * the first nine pages were seeded that way (fixed in the database by migration 041) and showed as one block.
 */
export function renderBody(text) {
  return String(text ?? '').replace(/\\n/g, '\n').split(/\n\s*\n/).map((block) => block.trim()).filter(Boolean)
    .map((block) => (block.startsWith('## ') ? html`<h2>${block.slice(3).trim()}</h2>` : html`<p>${block}</p>`));
}

/** "© 2026 Fresh Supply. All rights reserved." The name is the company's own (Settings → Company), never invented. Pure; exported for tests. */
export function rightsLine(name, year = new Date().getFullYear()) {
  return `© ${year} ${String(name ?? '').trim() || 'Fresh Supply'}. All rights reserved.`;
}

/** Footer pieces shared with the home page: links to published pages and the contact block. */
export async function fillFooter() {
  const [pages, ch] = await Promise.all([listContentPages().catch(() => []), getSupportChannels().catch(() => null)]);
  const linked = pages.filter((p) => p.is_published && p.show_in_footer);
  const pagesEl = $('#footer-pages');
  if (pagesEl && linked.length) mount(pagesEl, html`<h4>Company</h4>${linked.map((p) => html`<a href="page.html?slug=${p.slug}">${p.title}</a>`)}`);
  const contactEl = $('#footer-contact');
  const hasContact = Boolean(ch && (ch.phone || ch.email || ch.whatsapp));
  // The grievance contact the data-protection rules ask a business to publish (Settings → Security & privacy).
  const hasGrievance = Boolean(ch && (ch.grievance_name || ch.grievance_email || ch.grievance_phone));
  // Nothing set yet: show nothing at all rather than a heading over an empty gap.
  if (contactEl && !(hasContact || hasGrievance)) contactEl.hidden = true;
  if (contactEl && (hasContact || hasGrievance)) {
    contactEl.hidden = false;
    mount(contactEl, html`${hasContact ? html`<h4>Contact</h4>
      ${ch.phone ? html`<a href="${telHref(ch.phone) ?? '#'}">${ch.phone}</a>` : ''}
      ${ch.whatsapp ? html`<a href="${whatsappHref(ch.whatsapp)}" target="_blank" rel="noopener">WhatsApp us</a>` : ''}
      ${ch.email ? html`<a href="mailto:${ch.email}">${ch.email}</a>` : ''}` : ''}
      ${hasGrievance ? html`<h4 id="footer-grievance">Grievance officer</h4>
      ${ch.grievance_name ? html`<span>${ch.grievance_name}</span>` : ''}
      ${ch.grievance_email ? html`<a href="mailto:${ch.grievance_email}">${ch.grievance_email}</a>` : ''}
      ${ch.grievance_phone ? html`<a href="${telHref(ch.grievance_phone) ?? '#'}">${ch.grievance_phone}</a>` : ''}` : ''}`);
  }
  const rightsEl = $('#footer-rights');
  if (rightsEl) rightsEl.textContent = rightsLine(ch?.name);
  const companyEl = $('#footer-company');
  if (companyEl && ch) mount(companyEl, html`${ch.name ?? ''}${ch.address ? html`<br>${ch.address}` : ''}${ch.fssai ? html`<br>FSSAI Lic. No. ${ch.fssai}` : ''}${ch.gstin ? html` · GSTIN ${ch.gstin}` : ''}`);
  return ch;
}

async function main() {
  const slug = new URLSearchParams(location.search).get('slug') || 'about';
  const root = $('#page');
  const [page] = await Promise.all([getContentPage(slug).catch(() => null), fillFooter()]);
  if (!page) {
    mount(root, html`<h1>Page not found</h1><p>There is no page at <code>${slug}</code>. <a href="./">Back to the home page</a>.</p>`);
    return;
  }
  document.title = `${page.title} — Fresh Supply`;
  // A sector page (slug sector-<code>, migration 020) ends with a register button that pre-selects the sector.
  const sectorCode = slug.startsWith('sector-') ? slug.slice(7) : null;
  mount(root, html`<p><a href="./" data-back>← Back</a></p><h1>${page.title}</h1>${renderBody(page.body)}
    ${sectorCode ? html`<p style="margin-top:var(--space-5)"><a class="btn primary large" href="restaurant/login.html#register&sector=${sectorCode}">Register your business</a> <a class="btn large" href="restaurant/login.html">Partner login</a></p>` : ''}
    <p class="updated">Last updated ${formatDate(page.updated_at)}</p>`);
}

if ($('#page')) main().catch((error) => { console.error(error); mount($('#page'), html`<p class="muted">This page is unavailable right now.</p>`); });
