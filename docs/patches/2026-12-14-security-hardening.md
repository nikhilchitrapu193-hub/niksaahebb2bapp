# Patch guide — security hardening (14 Dec 2026)

Fixes from the security audit of 14 Dec 2026 (`claude/security-audit-2026-12-14.md`, ADR 0027).
**Nothing in this patch is live yet.** Tested on a clean local Postgres 16 and with `npm test`.

## What changes

| # | Problem | Fix |
|---|---|---|
| 1 | A sign-up could join any customer account by sending `customer_user_of` in its own metadata | `handle_new_user()` ignores it; the `customer-users` Edge Function writes the member row |
| 2 | `invite-staff` let any admin-app login create staff | It now needs `team:edit` |
| 3 | `admin_set_user_role()` had no super-admin guard | Nobody can call it; the unused `setUserRole` wrapper is removed |
| 4 | Visitors could read stock counts and sector credit terms | `anon` reads listed columns only; the home page and sign-up form use `listPublicProducts()` / `listPublicSectors()` |
| 5 | Any driver could read every delivery / loading photo; any admin login could change catalogue photos | A driver reads what they uploaded; staff need `fulfilment:view`; catalogue photos need `products:edit` |
| 6 | Leftover grants | `anon` loses writes on `content_pages` and EXECUTE on `reset_test_data`, `record_trip_departure`, the legacy and trigger functions; API roles lose TRUNCATE |

One thing a visitor will notice: the home page's featured products are now those marked *in stock* (the stock
count is no longer public, so it cannot also require a count above zero).

## Files

| File | State |
|---|---|
| `supabase/migrations/20261214000001_security_hardening.sql` | **new** |
| `docs/adr/0027-sign-up-metadata-is-untrusted.md` | **new** |
| `docs/patches/2026-12-14-security-hardening.md` | **new** (this file) |
| `supabase/functions/customer-users/index.ts` | changed |
| `supabase/functions/invite-staff/index.ts` | changed |
| `web/js/core/api.js` | changed |
| `web/js/pages/landing.js` | changed |
| `web/js/pages/login.js` | changed |
| `supabase/tests/security_test.sql` | changed (6 new checks T68a–f; T12f and T65c updated) |
| `supabase/tests/local_postgres_stub.sql` | changed (`storage.objects.owner_id`) |
| `tests/static.test.js` | changed (1 new test) |
| `docs/api.md`, `docs/modules/customer-organisation.md`, `docs/adr/README.md`, `CLAUDE.md` | changed |

## Order to go live (each step is safe on its own; do not change the order)

1. **Deploy the two Edge Functions**: `supabase functions deploy customer-users` and `supabase functions deploy invite-staff`.
   They work with the database as it is today.
2. **Commit and push to `preview`.** Cloudflare Pages rebuilds the site. Open the home page logged out and check that
   the catalogue and the "Who we serve" tiles still show. The new pages work with the database as it is today.
3. **Apply the migration** in the Supabase SQL editor (paste the file, Run). It contains `drop policy`, so the MCP
   `apply_migration` tool will refuse it (`docs/deployment.md`). Then record it:
   `supabase migration repair --status applied 20261214000001`.
4. **Check:** run `supabase/tests/security_test.sql` in the SQL editor: every T68 line says PASS. Reload the home
   page logged out. Invite a test member from Account → Team and a test staff login from Team.
5. Refresh `appatlas/live-state.json` (`supabase/tests/appatlas_snapshot.sql`) and `tests/fixtures/live-schema.json`.

If step 3 runs before step 2, the home page catalogue is empty for visitors until step 2 is done.

## Test results

* `npm test`: 180 / 180 (was 179; one new test).
* `security_test.sql` on a clean local Postgres 16 with migrations 001–024 and this one: 314 PASS, 1 FAIL.
  The one failure is **T64o, which already failed before this patch** (see below).
* Not tested: the Edge Functions were not run (no Deno here, and no Supabase branch); the storage policies were
  tested against the local stub table, not Supabase Storage itself. Step 4 above covers both on the real project.

## Found on the way, not fixed here

* **`20261030000003_atlas_access.sql` cannot be applied.** It inserts into a column `role_permissions.allowed` that
  does not exist, and its view reads `profiles.email`, which does not exist either. That is why it is not live.
  It needs rewriting before Knowledge Base can be granted to anyone but a super admin.
* **`reset_test_data()` has never worked.** Its last statement updates `warehouse_stock.total_quantity`; the table's
  column is `qty`. Every call fails and rolls back, so it deletes nothing. Decide before launch: repair it for a
  test project only, or drop it and the Settings button.
* **T64o fails:** `support_channels()` lost `seo_title` in migration 022, so the home page's SEO title from
  Settings → Website is not applied.
* Still open from the audit: AppAtlas files and the GitHub repo are public; no `web/_headers`; leaked-password
  protection is off; the migration log needs repair; placeholders on the home page; 15 `_legacy` functions remain.
