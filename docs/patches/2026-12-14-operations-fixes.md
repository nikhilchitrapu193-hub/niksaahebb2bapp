# Patch guide — operations fixes (14 Dec 2026, second patch of the day)

Follows `2026-12-14-security-hardening.md` (which is live). **Nothing in this patch is live yet.**

## What changes

| # | Reported | Cause found | Fix |
|---|---|---|---|
| 1 | The driver's screen asks for a delivery code; the customer has no way to get it | The code is made at dispatch and only sent by SMS, and no SMS provider is set | The customer app shows the code on the order card and in the order detail while the order is out for delivery |
| 2 | A picker cannot assign a driver | The driver dropdown was filled from the Team list, which needs `team:view`; pickers and dispatchers got an empty list | New `list_drivers()`; assigning is its own tick, **Fulfilment → Assign drivers** (`fulfilment:assign`), which a super admin can remove from pickers later |
| 3 | Super admin cannot save on Team | Not reproduced in the database (a super admin can save every kind of row). One real fault found: turning a customer login into staff failed with "Choose a team role" because the row had no team-role dropdown | Every row has the team-role dropdown; it unlocks when the App column is *admin* |
| 4 | Change anyone's email by hand | Did not exist | Team → **Change email** (super admin), `user-email` Edge Function, audited, no email needs to arrive |
| 5 | Knowledge Base permission migration could not run | It used two columns that do not exist | `20261030000003_atlas_access.sql` rewritten (it was never applied anywhere) |
| 6 | Reset button never worked | Wrong column names in its last statement | `reset_test_data()` repaired; it now keeps the audit log |
| 7 | Home page title from Settings → Website ignored | `support_channels()` lost the SEO fields in migration 022 | Fields returned again |
| 8 | No security headers | No `_headers` file | `web/_headers`: no framing by other sites, nosniff, referrer policy, HSTS, noindex for `/appatlas/` |
| 9 | Nothing checks a push | No CI | `.github/workflows/test.yml` runs `npm test` and `npm run atlas:check` on every push to `main` / `preview` |

## Files

New: `supabase/migrations/20261214000002_ops_fixes.sql`, `supabase/functions/user-email/index.ts`, `web/_headers`,
`.github/workflows/test.yml`, `docs/patches/2026-12-14-operations-fixes.md`.

Changed: `supabase/migrations/20261030000003_atlas_access.sql` (rewritten, never applied), `web/js/core/api.js`,
`web/js/core/config.js`, `web/js/pages/admin/orders.js`, `web/js/pages/admin/roles.js`, `web/js/pages/admin/team.js`,
`web/js/pages/admin/trips.js`, `web/js/pages/restaurant/orders.js`, `supabase/tests/security_test.sql`,
`tests/pages.test.js`, `tests/fixtures/live-schema.json`, `appatlas/troubleshooting.yaml`, `docs/api.md`,
`docs/roles.md`, `docs/runbook.md`, `docs/deployment.md`, `CLAUDE.md`.

## Order to go live

1. Apply `20261030000003_atlas_access.sql`, then `20261214000002_ops_fixes.sql` (SQL editor; the second contains DELETE
   statements inside `reset_test_data`, so answer *Run*). Safe with the current site: the old screens keep working,
   except that a role without the new tick can no longer assign drivers (every role that could before has the tick).
2. Deploy the Edge Function: `supabase functions deploy user-email`.
3. Commit and push to `preview`; Cloudflare rebuilds.
4. Check: as the picker, open an order and assign a driver; as a customer, open an order that is out for delivery
   and read the code; Team → Change email on a test login; Settings → Roles shows *Assign drivers* on the Fulfilment row;
   run `security_test.sql` (320 PASS expected).
5. Refresh `tests/fixtures/live-schema.json` and `appatlas/live-state.json` from live.

## Test results

* `npm test`: 185 / 185 (5 new). `npm run atlas:check`: OK.
* `security_test.sql` on a clean local Postgres 16 with all 27 migrations: 320 PASS, 0 FAIL (T64o now passes).
* Not tested: `user-email` was not run (no Deno here); `web/_headers` was not served by Cloudflare here; the GitHub
  workflow has not run.

## Known gap, not fixed here

* **A driver can read the delivery code through the API.** `orders.pod_otp` sits on the order row and a driver may read
  the rows assigned to them. The delivery app never shows it, but someone technical could look. The fix is to move the
  code to its own table that drivers cannot read and have `complete_delivery` compare it server-side. It touches
  `dispatch_trip`, `complete_delivery`, the notification trigger and the customer screen, so it is its own patch.

## Asked for, not built (needs a decision first)

* Hold deliveries to one location until payment is made, and release it.
* Payment reminders by WhatsApp; sending the queued SMS / email at all (provider + scheduler).
* Protecting the AppAtlas files and making the GitHub repo private.
* A domain of your own for the site and for email.
