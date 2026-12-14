# Patch guide — every outgoing order has a delivery code (14 Dec 2026, fifth patch)

**Problem.** The code was created only when a trip was dispatched. An order moved to *Out for delivery* with the status
button, or started by the driver from their app, had no code: the customer saw nothing and the driver could finish
without asking. A driver could also finish any delivery through the plain status change, skipping the code check.

**Fix (migration 030, live).**
* Every order gets a 4-digit code the moment it becomes *Out for delivery*, however it got there.
* Orders that were already out for delivery got a code when the migration ran (ORD-1070).
* A driver can finish a delivery only through *Complete delivery*, with the right code. Order staff keep the
  *Mark delivered* button (they can see the code anyway; the change is in the audit log).

**Who sees the code.** The customer (My orders: card and detail). Staff with Orders: View, so every super admin: on the
Orders list under the status and inside the order. If a customer is not comfortable with the app, they call and staff
read it out. The driver never sees it.

## Files
New: `supabase/migrations/20261214000005_delivery_code_always.sql`, this file.
Changed: `web/js/pages/delivery/main.js` (the code is required), `web/js/pages/admin/orders.js` (code on the list),
`supabase/tests/security_test.sql`, `tests/pages.test.js`, `appatlas/troubleshooting.yaml`, `docs/runbook.md`, `CLAUDE.md`.

## Go live
The migration is applied. Push the files; either order was safe for this patch.

## Tests
`npm test` 194 / 194 (2 new). `security_test.sql`, clean local Postgres 16, 30 migrations: 328 PASS, 0 FAIL
(new: T72a an order sent out without a trip has a code the driver cannot read or skip; T72b no code, no delivery).
Not tested on the live site by a person.
