# ADR 0036 — Delivery photos are removed when their job is done

**Date:** 23 December 2026 · **Status:** accepted · **Migration:** 038

## Context
A proof-of-delivery photo shows a customer's premises and sometimes a person. It exists to settle "was it
delivered, and in what state". Nothing removed one, ever. The DPDP Act says personal data goes when its
purpose is served.

## Decision
A delivery photo is removed when **all** of these hold:
* the order was delivered (or cancelled) more than `delivery_photo_days` ago — Settings → Security &
  privacy, default **180**, minimum 30;
* the order is **paid** (a cancelled order needs no payment);
* **no support ticket and no reported issue** on the order is open.

An unpaid or disputed order keeps its photo until that is settled, but never more than **three years**
after delivery (the ordinary limitation period for recovering a debt). A loading photo goes
`delivery_photo_days` after its trip closed.

## How
Files in Supabase Storage must be deleted through the Storage API: deleting the database row leaves the
file behind, and the platform now blocks that. So the database decides and the worker acts:

1. `files_tick()` (pg_cron, 03:07 India time) wakes the worker's `tidy_files` job only if something is due.
2. The job asks `delivery_photos_due()`, deletes those files, then calls `delivery_photos_removed()`.
3. That function **re-checks the rule** before clearing a path, so even told the wrong thing it clears
   nothing the rule does not allow. It writes `pod_photo_removed_at`; the change log records the update.

If Storage refuses a delete, the path is not cleared and the run is reported as failed (an alert).

## Not covered
Customer documents (FSSAI, GST), purchase bills and product photos are business records or public
catalogue and are kept. Removed photos remain in the weekly files backup until it expires, five weeks at
most (`docs/runbook.md`).
