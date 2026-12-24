# Patch — 23 December 2026 — Who looked, alert emails, photo removal, files backup, staging

Five things asked for after the security build. Decision records: ADR 0034–0037.

## Where things stand (updated 23 Dec, 16:50 India time)
| | State |
|---|---|
| Migrations 033–035 (the earlier security build) | **Live** since 23 Dec, 11:56 |
| Migrations 036–038 (this patch) | **Live** since 23 Dec, 16:44. One approved run; checked afterwards |
| `send-notifications` function, version 2 | **Deployed** 23 Dec, 16:46 |
| The database scheduler | **Running.** Its first call to the worker was answered 200 |
| The front end | **Pushed** by you at 16:09 (`b4175de` on `preview`, merged to `main`) |
| Email service | **Not connected** — alert emails would be logged as skipped. They are switched off until you tick the box |

After the apply, a second small zip (`fresh-supply-live-snapshot.zip`) refreshes the files that record the live
state: `appatlas/live-state.json`, the Knowledge Base copy, `tests/fixtures/live-schema.json` (comment only),
`CLAUDE.md`, two Knowledge Base entries and this guide. **Push it and `npm run check:security` goes green** (it
is red on GitHub until then, on purpose, because the pushed snapshot still says 036–038 are not live).

How the apply was checked on the live database: 38 rows in the migration log; 70 tables, 208 functions, 97
triggers; every function, policy, trigger and row-security flag has the same fingerprint as a database built
from this repository; `security_guard()` reports nothing missing; a visitor can call exactly the seven public
functions; four timed jobs exist; pg_net is on and the scheduler's three settings are in Vault.

## What was built
1. **A record of who viewed or exported data** (036, ADR 0034). Audit log → *Views & exports*: every admin screen
   with people's details that staff opened, every order, ticket, photo, bill and document opened, every export and
   print-out with its row count. Three new alerts. It records use of the app, not of the database: the screen and the
   ADR say exactly what that leaves out and why.
2. **Alert emails to super admins** (037, ADR 0035). Settings → Security & privacy. Titles and times only, no link,
   each alert once, twelve a day at most, a test button, and a plain warning while no email service is connected.
   The database is its own scheduler (pg_cron + pg_net); nobody types a secret. Also new: *Send automatically* for
   customer messages (Settings → Notifications → Message log), off by default.
3. **Old delivery photos are removed** (038, ADR 0036). 180 days by default once the order is paid and undisputed;
   three years at most otherwise. Setting on the same screen. The database decides, the worker deletes through the
   Storage API, the database re-checks before it clears anything.
4. **Backup of uploaded files** (ADR 0037). `scripts/storage-files.js` and `.github/workflows/files-backup.yml`:
   weekly, encrypted, verified, five copies. Needs the repository private and one new secret.
5. **Staging** (ADR 0037, `docs/staging.md`). The site picks its backend from its address; a staging address can never
   reach production; a workflow builds the staging database from the repository and refuses production three ways.
   **Not usable yet:** Supabase's free plan allows two running projects per person and both are taken.

## Files
* New: `supabase/migrations/20261223000005_access_log.sql`, `…000006_alert_emails.sql`, `…000007_photo_retention.sql`,
  `web/js/core/access-log.js`, `web/js/core/environment.js`, `scripts/storage-files.js`, `scripts/apply-migrations.sh`,
  `.github/workflows/files-backup.yml`, `.github/workflows/staging.yml`, `tests/worker.test.js`, `tests/scripts.test.js`,
  `docs/staging.md`, ADRs 0034–0037, two Knowledge Base entries.
* Changed: `supabase/functions/send-notifications/index.ts`, `web/js/core/{api,csv,config,supabase,errors}.js`,
  `web/js/pages/admin/{main,audit,security,notifications,orders,tickets,trips}.js`, `.github/workflows/keep-alive.yml`,
  `supabase/tests/{security_test.sql,local_postgres_stub.sql}`, `tests/{unit,pages,static}.test.js`,
  `tests/fixtures/live-schema.json`, `appatlas/live-state.json` (refreshed from live), the docs listed in the ADRs.

## Checks run
| Check | Result |
|---|---|
| `supabase/tests/security_test.sql` on a database built from scratch (38 migrations) | **395 PASS, 0 FAIL** (13 new: T82 a–c, T83 a–g, T84 a–c) |
| The same suite on a copy of the live state after the one combined update | 395 PASS; every function identical to the from-scratch build |
| `npm test` | **272 pass** (was 244): views record, alert-email card, photo setting, the worker's three jobs, files backup against a stand-in Storage, the staging runner refusing production |
| Every page and screen in headless Chrome under the real security policy | 56 loaded, 0 policy violations, 0 script errors |
| `npm run atlas:check` | OK, 64 features |
| `npm run check:security` | **Fails, on purpose**: 036–038 not live |
| `scripts/apply-migrations.sh` on an empty local database | 38 migrations applied, second run applies none, result identical to the usual build |
| The zip unpacked over the last pushed commit | `npm test` 272 pass, `atlas:check` OK |

## Not verified, said plainly
* **No email has actually been sent.** The worker answered the scheduler with `email_provider: none`. The first
  real proof is the test button after a service is connected.
* **The scheduler's call is proven; a full alert email run is not** (alert emails are off, so nothing was queued).
* **The staging runner has never met a real Supabase project.** Expect small first-run fixes.
* **The files backup and photo removal have had no real files**: the live buckets are empty today.
* **The views record cannot see someone reading the database with their own tools** instead of the app's screens
  (ADR 0034). That is a limit of the approach on this stack, not a gap in the build.
* **The GitHub Actions results for the push could not be read from here** (the repository is not attached to this
  session with API access). Look at the Actions tab.

## What is left to do
1. Push `fresh-supply-live-snapshot.zip` (commands in the chat).
2. Sign in, open Audit log → Views & exports, then Settings → Security & privacy.
3. Connect an email service (`docs/deployment.md` §7, about ten minutes), press **Send me a test email**, then tick
   **Email security alerts to super admins**.
4. Make the repository private; then add `SUPABASE_SERVICE_KEY` and run *Weekly files backup* once (`docs/runbook.md`).
5. Staging: choose where its database lives (`docs/staging.md`).
