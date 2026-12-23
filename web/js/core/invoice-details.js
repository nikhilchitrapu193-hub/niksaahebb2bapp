// =============================================================================
// invoice-details.js — whose details an invoice prints.
//
// When an order is delivered the database copies the seller's details and the
// buyer's GSTIN onto it (orders.invoice_snapshot, migration 034). The invoice
// prints that copy, so changing the address or GSTIN in Settings next year does
// not rewrite an invoice that went out this year.
//
// Field by field, a blank in the copy falls back to today's setting. That keeps
// two cases working: an order not yet delivered (no copy at all), and details
// that were simply not filled in at the time. It does mean a detail left blank
// at delivery and filled in later appears on the earlier invoice too.
// Pure functions: unit-tested, no network.
// =============================================================================

const FIELDS = ['name', 'address', 'phone', 'email', 'gstin', 'fssai', 'invoice_note'];
const filled = (value) => String(value ?? '').trim() !== '';

/** The seller block: { name, address, phone, email, gstin, fssai, invoice_note }. */
export function sellerDetails(order, live = {}) {
  const copy = order?.invoice_snapshot?.seller ?? {};
  return Object.fromEntries(FIELDS.map((key) => [key, filled(copy[key]) ? copy[key] : (live?.[key] ?? '')]));
}

/** The buyer's GSTIN: the copy taken at delivery, else the first non-blank fallback (today's value). */
export function buyerGstin(order, ...fallbacks) {
  const copy = order?.invoice_snapshot?.buyer?.gstin;
  if (filled(copy)) return String(copy).trim();
  const found = fallbacks.find(filled);
  return found ? String(found).trim() : '';
}
