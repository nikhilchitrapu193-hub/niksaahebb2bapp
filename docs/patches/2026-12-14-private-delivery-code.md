# Patch guide — the delivery code is private to the customer (14 Dec 2026, fourth patch)

**Problem.** The 4-digit delivery code proves the customer received the goods. It was stored on the order row, and a
driver can read the rows assigned to them, so a driver could look the code up through the API and mark an order
delivered without the customer.

**Fix (migration 029).** The code lives in a new table, `order_delivery_codes`, that only the customer's own account
and staff with Orders: View can read. The driver's app never receives it: the driver types what the customer says and
the database compares. `orders.pod_otp` is removed.

**What people see.**
* Customer: unchanged. The code shows on the order card and in the order detail while the order is out for delivery.
* Order staff: the code now also shows on the admin order detail, to read out to a customer who calls.
* Driver: unchanged screen; a wrong or missing code is refused as before.

## Files
New: `supabase/migrations/20261214000004_delivery_code_private.sql`, this file.
Changed: `web/js/core/api.js` (`ORDER_SELECT`, new `deliveryCode(order)`), `web/js/pages/restaurant/orders.js`,
`web/js/pages/admin/orders.js`, `web/js/pages/delivery/main.js` (comment only), `supabase/tests/security_test.sql`,
`tests/pages.test.js`, `tests/fixtures/live-schema.json`, `docs/modules/fulfilment.md`, `docs/runbook.md`,
`docs/adr/0028-delivery-hold-and-private-atlas.md`, `CLAUDE.md`.

## Order to go live
1. **Migration first.** The new screens ask for the new table; without it every order list fails.
2. Then push. Between the two steps the customer app shows no code (the old screen reads the removed column).

## Tests
`npm test` 192 / 192 (1 new). `security_test.sql` on a clean local Postgres 16, 29 migrations: 326 PASS, 0 FAIL
(new: T71a a driver sees the order but not its code; T71b staff and the customer's own account read it).
Not tested against live Supabase: that the order list's embedded read (`order_delivery_codes(code)`) returns the code
through the API. Check after the push: dispatch a test trip, open the order as the customer, read the code.
