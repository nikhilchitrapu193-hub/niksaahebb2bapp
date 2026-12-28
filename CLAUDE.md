# Instructions for coding agents (Codex, Cursor, Claude Code)

Read this first, then the docs it points to. Do not guess at the architecture.

## What this project is
Fresh Supply: a Hyperpure-style B2B food supply platform. Public site + restaurant app +
admin app (with warehouse/inventory) + delivery app. Plain HTML/CSS/ES modules in `web/`,
Supabase Postgres as the backend (`supabase/`). No framework, no build step, no AI in the app.

## Read before changing anything
| Task | Read |
|---|---|
| Any change | `README.md`, `docs/architecture.md`, `docs/contributing.md`, `docs/code-rules.md` |
| Database, permissions, business rules | `docs/api.md`, `docs/roles.md`, `supabase/migrations/*.sql` (in order) |
| Why things are the way they are | `docs/adr/README.md` and the ADR it links |
| Product scope / what Hyperpure does | `docs/hyperpure-feature-map.md` |
| What to build next, in which order | `docs/build-roadmap.md` |
| Cities, sectors, roles, audit (migration 006) | `docs/modules/foundation.md` |
| Prices, benchmarks, HSN, margin guard (migration 009) | `docs/modules/pricing.md` |
| Category tree, pack sizes, loose weight, price lists (migration 010) | `docs/modules/catalogue.md` |
| Launch switches: live sectors, simple / advanced pricing, simple / counted stock (migration 014) | `docs/modules/launch-control.md` |
| Receipts, allocation, credit limits, ageing, statements, Razorpay (migration 015) | `docs/modules/payments.md` |
| A customer stuck at the confirmation email: resend, confirm, link, temporary password (migration 016) | `docs/runbook.md` → "When a customer cannot sign in", ADR 0020 |
| Customer self-edit / cancel window per sector (migration 017) | `sectors.customer_edit_window_minutes`, ADR 0021 |
| Running, deploying, first admin | `docs/runbook.md`, `docs/deployment.md` |
| Tests | `docs/testing.md` |
| What a screen does, who uses it, what it touches, repo vs live, impact of a change | `npm run atlas` → `appatlas/out/index.html`; how it works: `docs/appatlas.md`, ADR 0026 |

## Rules that must not be broken
1. **Pages never call Supabase directly.** All backend calls go through `web/js/core/api.js`.
2. **Build markup only with the `html` tagged template** from `web/js/core/ui.js` (it escapes
   user data). Never concatenate strings into `innerHTML`.
3. **Security lives in the database.** Writes to orders, stock, users go through SQL functions
   that re-check the caller's role. UI checks are convenience only. Never put a secret or
   service-role key in `web/`.
4. **Never edit an applied migration.** Add a new file `supabase/migrations/2026MMDDNNNNNN_name.sql`
   and apply it. Add a matching check to `supabase/tests/security_test.sql`.
5. **Stock is a ledger.** Change `products.stock_qty` only via `receive_goods` / `adjust_stock`
   (see ADR 0007). Never `update products set stock_qty`.
6. **Orders snapshot prices.** Never recompute old orders from current product prices.
7. **No frameworks, no bundlers, no TypeScript, no new npm runtime dependencies.**
   The only dev dependency is jsdom for tests.
8. **Every file starts with a header comment saying what it is for.** Comment the *why*.
9. **Run `npm test` before finishing.** Add a test for every new screen or helper. `tests/schema.test.js` checks every
   table / column / function name in `web/js` against the live schema snapshot (`tests/fixtures/live-schema.json`);
   after applying a migration refresh it with `supabase/tests/schema_snapshot.sql`. Never guess a name — read the migration.
10. **Update the docs** (`docs/api.md`, `docs/roles.md`, an ADR for significant decisions)
    in the same change.
11. **Permission and scope, not "is admin".** Admin-app functions and policies check
    `has_permission(module, action)` and `in_my_scope(city_id, warehouse_id)` (migration 006). The
    browser hides buttons with `can(me, module, action)` from `web/js/core/permissions.js`; new modules
    or actions go into `config.js` MODULES / ACTIONS *and* the `role_permissions` check constraints.
12. **Every operational record carries `city_id` / `warehouse_id`.** Stock changes name a warehouse.
13. **Smallest complete change, plain comments, plain words** — `docs/code-rules.md`. Use the project
    skills: `/fs-feature` to build, `/fs-review` to review, `/fs-security-check` before finishing.
14. **A change lands everywhere the thing appears.** Lists from a table (sectors, cities, roles, HSN codes,
    benchmark sources) show every active row on every screen; a filter must be a named rule the admin can
    see and change. Grep what you changed and walk every hit before finishing (code-rules rule 7).
15. **Prices come from the formula.** `compute_price_from()` in SQL and `computePrice()` in
    `web/js/core/pricing.js` are the same formula; change both and the shared test numbers (T30 ↔
    `tests/unit.test.js`). Publishing goes through `apply_prices()`; never `update products set price`
    from a screen (the product form only edits hand-priced products).
16. **A pack size is a product; a customer's price is `customer_price()`.** Never add a second price or
    stock column: variants are rows with `parent_product_id`; price lists are a layer resolved by the
    database (`my_price_list()` for the customer app). Billing on packed weight goes through
    `set_packed_quantities()`, never `update order_items`.
17. **Every receipt is a GRN.** Goods come in only through `receive_goods()` (migration 011) — against a
    PO, as a mandi cash purchase or a direct delivery — and the browser has one receive form
    (`grn.js` `receiveForm`) opened from Purchase orders, Receipts and Inventory. A purchase order is a
    plan: it never writes stock. The buying-list arithmetic is `buying_list()` ↔ `suggestedBuy()`
    (`web/js/core/procurement.js`), shared test numbers T45 ↔ `tests/unit.test.js`.
18. **Money is open items.** A delivered order is the invoice; receipts and credit notes reach it only through
    `payment_allocations`, written by `record_payment()` / `allocate_payment()` / the allocator (migration 015). Never
    `update orders set payment_status`: `sync_order_payment_status()` derives it, and every paid order has a receipt.
    Voiding is a flag, never a DELETE. The cart's oldest-due-first preview (`fifoAllocate`) mirrors `allocate_customer_credits()`.
19. **Launch modes hide, they never grant.** Settings → Launch (`company_settings.pricing_mode` / `stock_mode`,
    `sectors.is_active`) decides what the admin menu shows (`web/js/core/launch.js`) and what the database enforces
    (a sector that is off cannot order; simple stock never reserves). The permission matrix still applies on top. New
    screens for pricing / inventory / procurement must sit under those modules so the switches reach them.
20. **Messages are queued, never sent from the app.** Anything a customer should hear about goes through
    `queue_notification()` into the `notifications` outbox (a trigger or a database function queues it); only the
    `send-notifications` Edge Function talks to a provider, behind its one `send(row)` interface. New events = a row in
    `NOTIFICATION_EVENTS` (`config.js`), the `notification_settings.event` check, a seeded default template, and the
    trigger / function that queues it. Template rendering is `render_template()` ↔ `renderTemplate()` (`notify.js`)
    with shared test strings. Phone numbers normalise through `phone_for_sms()` ↔ `phoneDigits()`.
21. **The account is the commercial unit; outlets and members hang off it.** Terms, credit, balance and statements
    belong to the `restaurants` row; `outlets` are delivery points and `customer_users` are logins with a role
    (migration 020). Anything customer-side keys on `my_restaurant_id()` (owner or member) — never on `owner_id` —
    and an order carries `outlet_id`. Approval before dispatch is `orders.approval_status`, not an order status:
    a held order is a placed order the kitchen may not confirm. New order paths go through `place_order_core`
    with `restaurant_for_outlet()`; never copy the core.
22. **Keep the atlas in step.** A new route needs `appatlas/annotations/<feature-id>.yaml`
    (`node tools/appatlas/cli.js annotate <id>` writes a draft); a new known problem goes into
    `appatlas/troubleshooting.yaml` and the runbook. `npm test` fails on an invalid annotation; `npm run atlas:check`
    lists reviewed guides your change made stale. After applying a migration or deploying an Edge Function, refresh
    `appatlas/live-state.json` (`supabase/tests/appatlas_snapshot.sql`). AppAtlas never calls AI; drafts are labelled.

23. **The browser enforces a security policy** (`web/_headers`, ADR 0031). No inline `<script>`, no `onclick=` or
    any other `on…=` attribute in HTML or in templates, no `javascript:` links, no `eval` / `new Function`; nothing
    loads from another host. Wire events with `on(container, …)` and `data-*` attributes. A new outside host is
    added to the policy on purpose, never `'unsafe-inline'` / `'unsafe-eval'` in `script-src`. `npm test` refuses
    all of these; `npm start` sends the same policy, so a blocked screen shows locally first.
24. **A new table needs row security, a policy and a change-log trigger** — or its name in one of the lists at the
    top of `security_guard()` (migration 033), added in the same migration with the reason. A new function ends with
    `revoke execute … from public, anon` unless visitors are meant to call it (then it goes on the guard's public
    list). The security suite (T81) and the dashboard's "Needs a look" both report anything missed.
25. **A screen wires its listeners once per visit.** The router hands each visit a fresh container element. Inside a
    screen, call `on(container, …)` once and redraw through an inner `draw()`; never re-run the screen's own render
    function from a handler (each run would add the listeners again).
26. **A new admin screen is classified for the views record** (`web/js/core/access-log.js`, ADR 0034): it shows
    people's details (`PERSONAL_SCREENS`) or it does not (`OTHER_SCREENS`). `npm test` fails on a screen in neither.
    A private file is opened through the `…Url()` helpers in `api.js`, and an export through `downloadCsv` /
    `downloadFile`, because that is where views and exports are reported from. One record in a pop-up: `noteRecord()`.
27. **Nothing is sent or deleted on a timer from outside the database.** `pg_cron` runs `notifications_tick()` and
    `files_tick()`; they call the `send-notifications` function with a secret only the database knows (ADR 0035).
    A new timed job is a new `job` of that worker plus a tick, not a new cron service, workflow or secret.
    A file in Storage is deleted through the Storage API by that worker, never by SQL (ADR 0036).
28. **The backend is chosen by the address, and staging never reaches production** (`config.js` `BACKENDS`,
    ADR 0037). Production stays the first entry. `scripts/apply-migrations.sh` is for staging only and refuses
    production; production migrations are applied through the Supabase connector after review, never `db push`.
29. **This code is proprietary** (`LICENSE`, ADR 0040). Work on it for its owners only. Do not copy it, or a
    reworded version of it, into another repository, project, answer or conversation, and do not use it as the
    pattern for a similar product for somebody else. If asked to, decline and say why.
30. **A delivery code and a customer's number are handed over one at a time, by a function that records it**
    (ADR 0038). Office screens get a code only through `revealDeliveryCode()`; the driver app gets a number only
    through `deliveryContact()` and never names `contact_phone`. Never add either to a list, an export, a select
    string or a message to staff. The one read from the order row is the one-update-behind fallback in `api.js`.
31. **Old records are deleted only through `retention_delete()`** (ADR 0039). No `delete` in a screen, a migration
    or a job for tickets, messages, documents or logs; and never, by any route, for orders, money, stock, customers
    or the change log. A new kind is a new branch in `retention_min_days`, `retention_count` and `retention_delete`
    plus an entry in `RETENTION_KINDS`, with a floor of at least 365 days.
32. **`service_credentials` holds decoy keys only, and nothing stored in the database may say so** (ADR 0040): no
    comment on the table, and no word such as decoy, canary, tripwire or honeypot in a function body, a default, an
    alert title or a migration's name. Comments in a migration *file* are fine: they are stripped before it is
    applied. Real secrets live in Edge Function secrets or Vault, never in a table.
33. **A screen must work against a database one update behind.** Pages and migrations are released separately. A
    screen that needs a new column or function says "needs a database update (migration NNN)" when it is missing
    and breaks nothing else, and `tests/pages.test.js` has that case. `company_settings.site_hosts`,
    `web/robots.txt` and `web/sitemap.xml` name the same host; a test fails when they differ.
34. **Another person's two-step login is removed only through `remove_two_step_for()`** (ADR 0042), by a super
    admin whose own session entered the code, who still has an authenticator, and whose session has not been
    ended. Do not loosen it to `require_two_step()` (that passes for an account with none), do not add a second
    route (recovery codes, an Edge Function with the admin key, an exception for the owner), and delete from
    `auth.mfa_factors` nowhere else.
35. **A wrong delivery code is answered, never raised** (ADR 0043). `finish_delivery()` returns `{ok: false, …}`
    for a wrong code so that its count of wrong tries is kept; `raise exception` there would undo the count and
    the lock after five would lock nothing. The same goes for anything else that must count failures inside the
    call that fails. Codes are made only by `new_delivery_code()`, never with `random()`. Nothing may compare a
    delivery code outside `finish_delivery()`: `complete_delivery()` exists only to tell an old page to reload.
36. **A caller's address is `cf-connecting-ip` and nothing else** (`request_ip()`, ADR 0043). Never read
    `x-forwarded-for` or `x-real-ip`: a caller sends those as they please.
37. **A migration that the live pages cannot work with is released after the pages**, not before, and its header
    says so. The usual order (database first) holds only while the live pages work with the new database.

## Where things live
```
web/index.html                 public landing page
web/<role>/login.html          per-role login (shared module web/js/pages/login.js)
web/<role>/index.html          app shell; routes in web/js/pages/<role>/main.js
web/js/core/                   config, supabase client, auth, api, ui (openModal / closeOnBack: Back closes a pop-up), back (Back on pages opened in a new tab), shell/router, permissions, csv, csv-import, pricing, catalogue, procurement, fulfilment, launch, receivables
web/js/pages/<role>/*.js       one module per screen (admin: …006/009/010; buying-list, purchase-orders, grn, rate-cards in 011; fulfilment, trips, driver-cash, delivery-charges, slots, issues in 012/013; launch in 014; payments in 015; restaurant: product page, order edit/cancel/issue, payments; delivery: POD completion); web/js/pages/po.js + web/po.html print a PO; statement.js + statement.html print an account statement
web/css/                       base.css (tokens), components.css, landing.css
supabase/migrations/           schema → … → procurement (011) → fulfilment (012) → orders + (013) → launch control (014) → payments & credit (015) → customer access (016) → customer edit window (017), in order
supabase/seed.sql              sample catalogue
supabase/tests/security_test.sql   paste into Supabase SQL editor; every line must PASS
supabase/tests/local_postgres_stub.sql  lets the same test run on a plain local Postgres
.cursor/rules, .cursor/skills  code rules and the fs-feature / fs-review / fs-security-check skills
tests/                         node --test; fake Supabase client in tests/helpers/
tools/appatlas/                AppAtlas engine (scanners, graph, site, CLI) — docs/appatlas.md
appatlas/                      annotations/*.yaml, troubleshooting.yaml, live-state.json, review-lock.json (out/ is generated)
```

## How to add a feature (the usual order)
1. Migration (tables/columns/functions + RLS) → apply in Supabase → security test case.
2. Wrapper in `web/js/core/api.js`.
3. Screen module in `web/js/pages/<role>/`, route + nav link in that role's `main.js`.
4. Test in `tests/pages.test.js` using `setup({ session, profile, tables, rpc })`.
5. Docs: `docs/api.md`, `docs/roles.md`, runbook if it changes how staff work, ADR if it is a decision.

## Environment
Node 20+, Windows-friendly (no shell scripts). `npm start` serves `web/` at http://localhost:3000.
Supabase project URL and publishable key are in `web/js/core/config.js`. The sandboxed test
runner cannot reach Supabase; page tests use the fake client.

---

## Current build state (updated 2026-12-25)

### Repository
- **GitHub**: `nikhilchitrapu193-hub/niksaahebb2bapp` (`preview` deploys to Cloudflare Pages; `main` is kept equal by merge)
- **Supabase project ID**: `bzxygscjhvcwahwqgqin`
- **Site**: `https://www.freshsupply.dpdns.org` (Cloudflare Pages, build output `dist`, Pages Function guarding `/appatlas/`)

### Migrations vs live (snapshot taken 2026-12-24 from the live database — see the Repo vs live page)
44 files in `supabase/migrations/`. The live migration log has 43 rows:
* **044 (`20261228000001_delivery_code_lock`) is NOT live yet** (written and tested 28 Dec 2026). **Release the
  pages first, then apply it** (rule 37): the driver app that was live accepts exactly four digits and calls
  `complete_delivery()`, and 044 issues six-digit codes and makes that function refuse. To apply: the
  comment-stripped file in one `apply_migration` call, then compare the function fingerprint with a from-scratch
  build, then refresh `appatlas/live-state.json`, `tests/fixtures/live-schema.json` and this section. After it,
  check that the next sign-in is recorded with a network address (ADR 0043, last paragraph).
* **043 went live on 25 Dec 2026 at 01:51 India time**, recorded in the live log as `20261224202123
  two_step_recovery` (the log's clock is UTC). Checked straight after against a from-scratch build: functions,
  policy rules, columns and grants identical; 72 tables, 227 functions; `security_guard()` returns nothing. Nobody
  has used **Remove two-step** yet: only one account has two-step login, so there is nothing for it to remove.
* **039 to 042 went live on 24 Dec 2026 in one approved run**, recorded in the live log as
  `20261224000001 delivery_code_and_contact_log`, `20261224000002 retention_tool`,
  `20261224000003 site_addresses_and_stored_keys` and `20261224181416 daily_summary_and_alerts` (the last row holds
  the SQL of all four). Checked straight after against a from-scratch build: functions, policy rules, columns and
  grants identical; 72 tables, 225 functions; `security_guard()` returns nothing. The front end still falls back
  for a database without them (rule 33): keep that for staging and for the next update.
* 42 files are recorded in the live log (live version numbers differ from the file names; matched by name).
* `20261030000002_super_admin_reset.sql` was **applied by hand** (no log row); its function was replaced by
  `20261214000002_ops_fixes.sql`, which is logged. To tidy the log: `supabase migration repair --status applied 20261030000002`.
* The live log has `20261028000001_customer_organisation_v2`: an empty marker row with no SQL, so nothing is missing from the repo.
* **LIVE since 23 Dec 2026, 11:56 India time: `…000002_security_monitoring` (033), `…000003_order_safeguards` (034),
  `…000004_privacy_tools` (035)**, applied in one approved run and checked afterwards (every function identical to the
  tested copy; `security_guard()` reports nothing).
* **LIVE since 23 Dec 2026, 16:44 India time: `…000005_access_log` (036), `…000006_alert_emails` (037),
  `…000007_photo_retention` (038)**, applied in one approved run, and **version 2 of the `send-notifications` Edge
  Function** deployed straight after. Checked live: every function, policy, trigger and row-security flag has the
  same fingerprint as a database built from this repository; `security_guard()` reports nothing; pg_net is on; the
  scheduler is configured (`configure_scheduler` was run for this project) and its first call to the worker was
  answered 200. Alert emails, the daily summary, automatic sending and the 180-day photo rule are all at their defaults (off / 180); the list of the site's own addresses holds its six defaults and no tripwire is stored yet.
* Live (25 Dec 2026): 72 tables + 2 views (RLS on every table), 227 functions (every SECURITY DEFINER one with `search_path` set),
  97 triggers, cron jobs `publish-due-prices`, `tidy-housekeeping`, `notifications-tick`, `files-tick`. No email or
  SMS service is connected (`EMAIL_PROVIDER` and `SMS_PROVIDER` unset), so every message is logged as skipped.
  `tests/fixtures/live-schema.json` describes that schema.
* Two-step login (031) is live; Nikhil has enrolled, Saaheb has not, so "Require two-step" stays off.
* The change log (032) is append-only for every role and covers order lines, roles, driver cash, returns and more.
* Never run `supabase db push` against this project: the version numbers do not match the file names.

| File | What it does |
|------|-------------|
| 20261005000001_core_schema.sql | Base tables: profiles, restaurants, outlets, products, categories, orders, order_items |
| 20261005000002_auth_and_rls.sql | RLS policies, `app_role()`, `has_permission()`, `in_my_scope()` |
| 20261005000003_functions_and_storage.sql | `place_order()`, `update_stock()`, storage buckets |
| 20261005000004_inventory_and_checkout.sql | Inventory helpers, checkout flow |
| 20261005000005_first_admin.sql | Bootstrap first admin user |
| 20261015000001 | Cities, warehouses, sectors, team roles, role_permissions, `queue_notification()` |
| 20261015000002 | Revoke anon on inventory tables |
| 20261015000003 | Sectors open sign-up |
| 20261015000004 | Pricing engine: pricing_rules, product_pricing, benchmark_sources, `compute_price_from()`, `apply_prices()` |
| 20261015000005 | Catalogue+: HSN, pack sizes, price lists, `customer_price()`, `my_price_list()` |
| 20261015000006 | Procurement: purchase_orders, goods_receipts, stock_movements, `receive_goods()`, `buying_list()` |
| 20261015000007 | Fulfilment: trips, vehicles, drivers, trip_orders, `dispatch_trip()`, `complete_delivery()` |
| 20261015000008 | Orders+: order_status_history, order_line_costs, delivery_returns, `place_order_core()` |
| 20261020000001 | Launch control: `company_settings.pricing_mode` / `stock_mode`, `sectors.is_active` |
| 20261020000002 | Payments+credit: payments, payment_allocations, credit_notes, debit_notes, `record_payment()`, `allocate_payment()` |
| 20261022000001 | Customer access: `customer_users`, invite edge function, `my_restaurant_id()` |
| 20261022000002 | Customer edit window: `sectors.customer_edit_window_minutes`, `can_edit_order()` |
| 20261027000001 | Notifications+support: notifications, support_tickets, ticket_messages, `send_notification()` |
| 20261027000002 | Reports+dashboard: sales report views, `sales_report()` |
| 20261028000001 | Customer organisation: approval workflows, `orders.approval_status`, standing orders, quotes, coupons |
| 20261028000002 | Ordering+: bulk order, ordering plus features in restaurant app |
| 20261029000001 | Support channels full: full support ticket lifecycle |
| 20261030000001 | Delivery photos: `trips.pre_departure_photo_path`, `record_trip_departure()`, `trip-photos` bucket |
| 20261030000002_super_admin_reset.sql | `reset_test_data()` — function live (pasted by hand), not recorded in the migration log |
| 20261214000001_security_hardening.sql | Security audit fixes (ADR 0027): sign-up ignores `customer_user_of`, `admin_set_user_role` uncallable, anon column grants on `products` / `sectors`, photo policies, leftover grants. Applied live 14 Dec 2026 (log version `20261214053046`) |
| 20261030000003_atlas_access.sql | `knowledge_base` module in `role_permissions` (rewritten 14 Dec 2026; the first version could not run). Applied live 14 Dec 2026 |
| 20261214000002_ops_fixes.sql | `fulfilment:assign` action, `list_drivers()`, `support_channels()` SEO fields back, `reset_test_data()` repaired and keeps the audit log. Applied live 14 Dec 2026 |
| 20261214000003_delivery_hold.sql | Delivery hold per outlet: `outlets.hold_orders` / `hold_dispatch` / `hold_reason`, `set_outlet_hold()` (super admin), trigger `orders_enforce_outlet_hold`. Applied live 14 Dec 2026 |
| 20261214000004_delivery_code_private.sql | Delivery code moved from `orders.pod_otp` (dropped) to `order_delivery_codes`, which drivers cannot read; `dispatch_trip`, `complete_delivery`, `notify_order_status` updated. Load it with `ORDER_SELECT` and `deliveryCode(order)` in `api.js`. Applied live 14 Dec 2026 |
| 20261214000005_delivery_code_always.sql | Trigger `orders_ensure_delivery_code`: every order gets a code when it becomes `out_for_delivery`; a driver can finish only through `complete_delivery()` (not `set_order_status`). Applied live 14 Dec 2026 |
| 20261218000001_two_step_login.sql | Two-step login (ADR 0029): `two_step_ok()`, `require_two_step()`, gates on roles, permissions, holds, reset; `company_settings.require_two_step` / `test_mode`. Applied live 18 Dec 2026 |
| 20261223000001_audit_completeness.sql | Change log covers 10 more tables, keeps the person's name and role, and cannot be updated, deleted or truncated by any role. Applied live 23 Dec 2026 |
| 20261223000002_security_monitoring.sql | Applied live 23 Dec 2026. Sign-in history and the wait after wrong passwords (`login_gate`, `record_login_attempt`), browser error log, `security_alerts()`, `security_guard()`, sessions (`active_sessions`, `end_session`), working hours (ADR 0030) |
| 20261223000003_order_safeguards.sql | Applied live 23 Dec 2026. `place_order(…, p_idempotency_key)`, `edit_order(…, p_expected_updated_at)`, `orders.invoice_snapshot` taken on delivery (ADR 0032) |
| 20261223000004_privacy_tools.sql | Applied live 23 Dec 2026. `consents`, `consent_status()`, `my_data_export()`, `request_data_action()`, grievance contact in `support_channels()`, nightly `tidy_housekeeping()` (ADR 0033) |
| 20261223000005_access_log.sql | Applied live 23 Dec 2026. `access_log` and `log_access()`: which screens, records and files staff open, and what they export or print (ADR 0034). `security_guard()` learns three table names |
| 20261223000006_alert_emails.sql | Applied live 23 Dec 2026. Alert emails through the `notifications` outbox (`queue_alert_emails`, `claim_alert_emails`, `send_test_alert_email`, `alert_email_status`); the scheduler (`configure_scheduler`, `run_scheduled_job`, `check_cron_secret`, `notifications_tick`, `scheduled_jobs`, pg_net, Vault); `security_alerts()` now wraps `security_alerts_all()` with six more kinds of alert; `auto_send_messages` (ADR 0035) |
| 20261223000007_photo_retention.sql | Applied live 23 Dec 2026. `delivery_photos_due()`, `delivery_photos_removed()`, `files_tick()`, `company_settings.delivery_photo_days`, `orders.pod_photo_removed_at` (ADR 0036) |
| 20261224000001_delivery_code_and_contact_log.sql | Applied live 24 Dec 2026. `reveal_delivery_code()`, `delivery_contact()`; `order_delivery_codes` readable by the customer only; a driver reads an assigned order until 24 h after delivery (ADR 0038) |
| 20261224000002_retention_tool.sql | Applied live 24 Dec 2026. `retention_preview()`, `retention_delete()` (super admin, two-step, nothing younger than 365 days), `restaurants.docs_removal_paths`; the file worker also removes queued customer documents; ticket subjects no longer copied into the change log (ADR 0039) |
| 20261224000003_site_addresses_and_stored_keys.sql | Applied live 24 Dec 2026. `company_settings.site_hosts`, `site_addresses`, `note_site_address()`; `service_credentials` and its three functions; `security_guard()` learns the new names; repairs the nine website pages saved with `\n` as text and adds "Ownership and copying" to Terms (ADR 0040) |
| 20261224000004_daily_summary_and_alerts.sql | Applied live 24 Dec 2026. `daily_summary_enabled` / `daily_summary_hour`, `queue_daily_summary()`, `daily_summary_preview()`, `send_daily_summary_now()`; five new alerts in `security_alerts_all()` (ADR 0041) |
| 20261225000001_two_step_recovery.sql | Applied live 25 Dec 2026. `two_step_users()`, `remove_two_step_for()` (a super admin removes another person's authenticator; needs the helper's own two-step session, a factor of their own and a live session; five an hour); the removal alert in `security_alerts_all()` names both people (ADR 0042) |
| 20261228000001_delivery_code_lock.sql | **NOT live yet; pages first.** Delivery codes are six digits from `new_delivery_code()`; `finish_delivery()` answers a wrong code and counts it, five lock the delivery; `unlock_delivery_code()`, `delivery_code_state()`; `complete_delivery()` only tells an old page to reload; `write_audit_log()` names a code row by its order; `request_ip()` trusts `cf-connecting-ip` alone; three alerts (ADR 0043) |

### Key DB function signatures (call these exactly)
```sql
-- Role checks (no uid argument — uses auth.uid() internally)
app_role()                              → text  ('admin'|'restaurant'|'delivery')
is_super_admin()                        → bool  (role='admin' AND team_role='super_admin')
has_permission(p_module text, p_action text) → bool
in_my_scope(p_city_id uuid, p_warehouse_id uuid) → bool
my_restaurant_id()                      → uuid  (owner or member of a restaurant)

-- WRONG — never pass auth.uid() as first arg:
-- has_permission(auth.uid(), 'orders', 'view')  ← WRONG
-- has_permission('orders', 'view')               ← CORRECT

-- Orders
place_order_core(p_outlet_id, p_items jsonb, p_delivery_date, p_notes)  → uuid (order_id)
restaurant_for_outlet(p_outlet_id uuid)  → uuid (restaurant_id)

-- Stock / procurement
receive_goods(p_po_id, p_items jsonb, p_warehouse_id, p_received_at)
adjust_stock(p_product_id, p_warehouse_id, p_qty_delta, p_reason)

-- Fulfilment
dispatch_trip(p_trip_id uuid)
finish_delivery(p_order_id uuid, p_code text, p_photo_path text, p_note text, p_returns jsonb)  → jsonb; a wrong code comes back as {ok: false, reason, message, tries_left} (migration 044)
complete_delivery(…)  since migration 044 only raises "This page is out of date…"; before it, the way to finish a delivery
unlock_delivery_code(p_order_id uuid)  → jsonb {order_number, tries_cleared}   (orders:edit or fulfilment:edit, in scope)
delivery_code_state(p_order_id uuid)  → jsonb {has_code, wrong_tries, tries_left, locked, locked_at}   (orders:view, in scope; never the code)
record_trip_departure(p_trip_id uuid, p_photo_path text)

-- Payments
record_payment(p_restaurant_id, p_amount, p_method, p_reference, p_notes)
allocate_payment(p_payment_id, p_order_ids uuid[])

-- Notifications
queue_notification(p_event text, p_restaurant_id uuid, p_order_id uuid, p_data jsonb)

-- Pricing
compute_price_from(p_cost numeric, p_rule_id uuid)  → numeric
apply_prices(p_product_ids uuid[], p_price_list_id uuid)

-- Super-admin only
reset_test_data()  → jsonb  (wipes all transactional data; keeps config/products/users)

-- Look-ups, the delete tool, addresses, stored keys, the daily summary (039–042, live since 24 Dec 2026)
reveal_delivery_code(p_order_id uuid)  → text    (orders:view in scope; only while out_for_delivery; every call recorded)
delivery_contact(p_order_id uuid, p_channel text)  → jsonb {phone, order_number}   (the assigned driver; recorded; 60 an hour)
retention_preview(p_kind text, p_before date)  → jsonb       (super admin; kind: tickets / messages / documents / logs)
retention_delete(p_kind text, p_before date, p_expected bigint)  → jsonb   (super admin in a two-step session)
two_step_users()  → jsonb [user_id, …]   (super admin; migration 043)
remove_two_step_for(p_user_id uuid)  → jsonb {name, sessions_ended}   (super admin in a two-step session, never on yourself; migration 043)
note_site_address()                              (anon + authenticated; never raises)
save_service_credential(p_name text, p_credential text)  → bigint
service_credential_list()  → jsonb               (names and dates only)
remove_service_credential(p_id bigint)           (two-step session)
daily_summary_preview()  → jsonb {subject, body, new_alerts, quiet}
send_daily_summary_now()  → uuid

-- Trigger function — NOT callable directly:
-- write_audit_log()  ← fires automatically on UPDATE/INSERT/DELETE
```

### Storage buckets
| Bucket | Access | Used for |
|--------|--------|---------|
| `product-photos` | **Public** | Product catalogue images (use `getPublicUrl`) |
| `purchase-bills` | Private | PO and supplier bills (use signed URLs) |
| `delivery-pod` | Private | Proof-of-delivery photos |
| `customer-documents` | Private | Customer FSSAI/GST uploads |
| `trip-photos` | Private | Pre-departure loading photos |

### Super-admin accounts
Both Nikhil and Saaheb have `profiles.team_role = 'super_admin'`. No separate column needed.
`is_super_admin()` checks `role = 'admin' AND team_role = 'super_admin'` on the profiles table.

### Edge functions (checked 2026-10-30)
Deployed (checked 2026-12-18): `customer-access` v1, `customer-users` v2, `invite-staff` v5, `send-notifications` v1, `user-login` v2. `user-email` was deleted. invite-staff and user-login check two-step login (031).
**Not deployed:** `razorpay-order`, `razorpay-webhook` — so "Pay online" cannot work yet even with keys set.
Deploy with `supabase functions deploy razorpay-order` and `supabase functions deploy razorpay-webhook`.

### Go-live blockers (list of 2026-10-30; Razorpay line corrected 2026-12-24)
- ⚪ Razorpay: **not a blocker.** Payments are by cheque for now, so online payment stays written and switched off (owner's decision, 23 Dec 2026). To switch on later: deploy `razorpay-order` + `razorpay-webhook`; set `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET` secrets + `razorpayKeyId` in `config.js`
- 🔴 SMS/email provider secrets for `send-notifications` edge function
- 🟡 Static hosting: serve `web/` from Cloudflare Pages / Netlify (no build step)
- 🟡 Seed data: city, warehouse, product, admin user, launch mode config
- 🟡 Supabase SMTP for staff invite emails
- 🟡 Production domain in Auth → URL Configuration

### What was REMOVED (do not re-add)
- Fleetbase integration (deleted: edge functions, `fleetbase-trips.js`, phase-2 migration stubs)
- PWA service worker (`manifest.json`, `sw.js`) — conflicted with ES module approach; add later
- Supplier portal — removed, scope reduced for MVP
- Warehouse management page (`warehouse.js`) — deleted in Fleetbase cleanup

### Critical patterns that are easy to get wrong
0. **Migrations 001 to 043 are live** (25 Dec 2026), with version 2 of `send-notifications`. **044 is in the
   repository and not live** (28 Dec 2026); it goes in after the pages are pushed. A migration is not live until it
   is applied and `appatlas/live-state.json` is refreshed: `npm run check:security` says so.
1. `write_audit_log()` is a **trigger**, not a callable function — never call it directly
2. `has_permission` takes **2 args** (module, action) — no uid arg
3. SECURITY DEFINER functions must have `SET search_path = ''` to prevent search_path injection
4. Never `UPDATE orders SET payment_status` — use `sync_order_payment_status()` which derives it
5. Never `UPDATE products SET stock_qty` — use `receive_goods()` / `adjust_stock()`
6. The Supabase MCP tool `execute_sql` will **cancel** any SQL with DELETE statements — apply destructive migrations manually in the Supabase SQL editor
7. Product photos bucket is **public** — use `supabase.storage.from('product-photos').getPublicUrl(path)`. All other buckets are private — use signed URLs.
8. `config.js` in `web/` must NEVER contain service-role or secret keys — security is in RLS + SECURITY DEFINER functions
9. `place_order` and `edit_order` each have ONE more optional argument since 034 (`p_idempotency_key`,
   `p_expected_updated_at`). Pass `updated_at` back as the string PostgREST returned, never through `new Date()` —
   a Date drops the microseconds and the comparison then always fails.
10. Uploads go through the helpers in `api.js`, which call `assertFileContent(file)` first. Do not call
    `supabase.storage…upload` from a page.
11. `security_alerts()` reads the change log with casts guarded by CASE. If you add a rule that casts a value out of
    `audit_log.changes`, guard it the same way and add a malformed row to test T75r.
12. Sign-in history and error reports are kept 400 days on purpose (DPDP Rules: logs for at least a year). Do not
    shorten `tidy_housekeeping()`.
