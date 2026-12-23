# ADR 0032 — One tap one order, no silent overwrite, the invoice as issued

**Date:** 23 December 2026 · **Status:** accepted · **Migration:** 034

## Context
Three ways an order could end up wrong without anyone doing anything wrong:
1. A double tap, or a retry after "no connection", places the same order twice.
2. Two people in one customer account edit the same order; the second save replaces the first, silently.
3. The seller's address or GSTIN is changed in Settings, and every past invoice reprints with the new one.

While building the first, a fourth turned up in the screens themselves: **every admin and customer screen
ran its click handlers once per earlier visit to that screen.** Open Payments three times in a session and
one click on a button ran its handler three times.

## Decision
1. **`place_order` takes an optional submission key.** The same key from the same person returns the
   order already placed (`duplicate: true`) instead of placing another. The checkout makes one key per
   distinct basket-and-options while the dialog is open: an identical resend carries the same key; change
   anything and it is a new submission. Keys live in `order_submissions`, per person, for 7 days.
2. **`edit_order` takes the version it was made on** (`updated_at` exactly as read). If the order has
   changed since, the edit is refused with a message to reopen it. For another customer's order the check
   is skipped, so it cannot be used to learn that an order exists.
3. **On delivery, the order keeps a copy** of the seller's details and the buyer's GSTIN
   (`orders.invoice_snapshot`). The invoice prints the copy; a field left blank in it falls back to
   today's setting. That last rule is a choice: it means details that were simply missing at the time
   appear once filled in — useful now, while the company's details are blank — at the cost that a detail
   *legitimately* absent at delivery also appears later. Say so if you want the stricter rule.
4. **The router gives each screen visit a new container element**, so the previous visit's listeners are
   discarded with the old one. This also stops a slow screen that finishes loading after you have moved on
   from drawing over the screen you are on.

Both new arguments are optional and follow the house pattern (the old function is renamed `…_legacy` and
closed to callers; the new one wraps it). The screens also retry without the new argument if the database
answers "no such function", so neither deployment order can stop a customer ordering.

## Consequences
* Staff also print the buyer's GSTIN now. Before, an invoice opened by an admin showed it only for the
  customer's own login.
* The submission key protects against the *same* thing sent twice. If the first attempt reached the
  database, the reply was lost, and the customer then *changes* the basket and sends again, there are two
  orders — deliberately: silently dropping a changed order would be worse than a visible duplicate.
