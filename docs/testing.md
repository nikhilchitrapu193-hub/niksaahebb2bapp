# Testing

```bash
npm test
```

| Suite | File | What it proves |
|---|---|---|
| Unit | `tests/unit.test.js` | HTML escaping, INR formatting, cart maths, order preview (MOV / fee), CSV export and parsing, permissions, audit wording, **the pricing formula** (same numbers as SQL T30), rule picker, GST display, category tree, catalogue filters, variant grouping, CSV product import, price-list arithmetic, **the buying-list arithmetic** (same numbers as SQL T45), MOQ rounding, PO totals and message, **launch rules** (hidden modules, banner), **oldest-due-first allocation preview** and ageing buckets, **customer edit window** (canCustomerChange, minutesLeftToChange) |
| Page smoke | `tests/pages.test.js` | Each screen renders against a fake backend and calls the right functions (incl. locations, sectors, roles, audit, customer terms, per-warehouse GRN, PO / fee in the cart, pin-code check, all sectors on sign-up, price board, rules, benchmarks, product HSN / pack size, catalogue benchmark label, invoice HSN, catalogue filters / packs / your price, product page, product details, CSV upload, price lists, packed quantities, inherited rules, buying list → draft POs, PO approve and receive, mandi purchase, rate cards, inventory receive via GRN, pick list + expiry write-off, trip build + dispatch, driver cash settle, delivery charges, delivery completion with OTP + returns, order edit, report issue → credit note, order-on-behalf, Launch screen, lite menu + simple product form, sector-off banner + credit disabled in the cart, live sectors on sign-up, credit limit on sectors / customers, receivables + record receipt, receipts + void, record payment from a delivered order, customer Payments page, statement page, payments no-access, resend confirmation on the login page, Customers → Access, customer edit window) |
| Static | `tests/static.test.js` | No broken script/CSS/import paths; no secret keys shipped; each app shell (`admin`, `restaurant`, `delivery` `index.html`) loads `vendor/supabase.js` before its module, loads `components.css` and has `#app-header` + `#view` (page tests build their own DOM, so only this catches a broken shell) |
| Schema contract | `tests/schema.test.js` | Every `.from()` table, selected column, embed (needs a foreign key), filter / order column, write payload key and `.rpc()` name + argument names in `web/js` exists in the live database, per the snapshot `tests/fixtures/live-schema.json`. The fake backend accepts any name, so this is the only test that catches "Could not find the table / relationship …" before the browser does |
| AppAtlas | `tests/appatlas.test.js` | The knowledge engine: YAML subset, SQL / web / test scanners, graph reach, migration status (applied / by hand / not applied / live only), every route has a valid annotation, every rpc api.js calls is defined in a migration, a new migration makes the right reviewed features stale (and only those), the site renders every view with data escaped, and the build is deterministic |
| Database security | `supabase/tests/security_test.sql` | 428 role / RLS / inventory / state-machine / permission / scope / audit / pricing / catalogue / procurement / fulfilment / orders+ / launch / payments / notifications & support / reports / customer organisation checks (run in the SQL editor; it rolls back and leaves no data) |

The fake backend lives in `tests/helpers/fake-supabase.js`. These tests do **not** replace trying the
real app in a browser.

### Keeping the schema snapshot current
`tests/fixtures/live-schema.json` is a copy of the live tables, columns, foreign keys and function arguments.
After you apply a migration, run `supabase/tests/schema_snapshot.sql` in the Supabase SQL editor (read-only),
paste the `snapshot` cell over the file and run `npm test`. Never edit the snapshot by hand to make a test pass:
if a name is missing, either the migration has not been applied or the code is asking for something that does not exist.

### Running the SQL test on a local Postgres (optional)
The SQL test also runs on a plain Postgres 16 if you first create the parts of Supabase it touches
(roles `anon` / `authenticated` / `service_role`, `auth.users`, `auth.uid()`, `storage.buckets` / `storage.objects`, and
default privileges for new tables): run `supabase/tests/local_postgres_stub.sql` first, then the migrations,
the seed and the test, as its header shows. The Supabase SQL editor needs none of this.

### Two copies of one formula
`compute_price_from()` (SQL) and `computePrice()` (`web/js/core/pricing.js`) must give the same numbers.
`security_test.sql` T30a–e and the `computePrice` tests in `tests/unit.test.js` use the **same inputs**;
when you change the formula, change both and both tests (docs/code-rules.md rule 8). The same holds for
`buying_list()` ↔ `suggestedBuy()` (`web/js/core/procurement.js`): T45c–d and the `suggestedBuy` unit test share their numbers. `allocate_customer_credits()` ↔ `fifoAllocate()`
(`web/js/core/receivables.js`) follow the same oldest-due-first rule (T58c–d, the `fifoAllocate` unit test).

## Adding a test
* New helper → `tests/unit.test.js`.
* New screen → a case in `tests/pages.test.js` using `setup({ session, profile, tables, rpc })`.
* New database rule → a numbered check in `security_test.sql`.

## Notifications & support (migration 018)
T63 a–o: placing / delivering an order and recording a receipt queue messages; `queue_payment_reminders()` queues an
overdue reminder once (second run deduped); the sender claims a batch (status sending, attempts 1) and marks one sent;
`claim_notifications` is service-role only; a customer opens a ticket, a staff reply sets waiting_customer + assigns +
notifies, another customer neither sees nor replies, the customer may close but not reopen; the website reads public
help articles only, a picker cannot edit them; the customer drops a map pin and an impossible one is refused;
`render_template` leaves unknown placeholders visible. The JS twin (`renderTemplate`, `phoneDigits`) is checked in
`tests/unit.test.js` with the same strings; `tests/pages.test.js` covers Settings → Notifications (template edit with
preview, support channels, log + Retry + Send now), Orders → Tickets (reply + update), Settings → Help centre, the
website FAQ / footer, the customer Help page and the Account map pin + the driver's pin link.
Local stub note: `supabase/tests/local_postgres_stub.sql` gives `service_role` BYPASSRLS and default table grants, as
Supabase does, so the sender's direct reads behave as in production.

## Reports & dashboard (migration 019)
T64 a–o: `sales_report` by day / product / sector (sector totals equal the non-cancelled order total), a reversed range
is refused, `receivables_trend` returns one row per week with open ≥ overdue, the dashboard narrows to a city and
carries 14 days + open tickets, a city manager's report never shows the other city, a picker cannot run reports;
documents: the customer records their own FSSAI path, a path outside their folder is refused, the storage policy lets
them upload into their own folder only, another customer cannot see the object while staff can; content pages: the
website reads the four published pages, a picker cannot edit them, `support_channels()` carries the SEO title.
`tests/unit.test.js` checks `reportTotals` / `reportColumns` / `barHeights` and `renderBody`; `tests/pages.test.js`
covers the Reports screen (totals, regroup, city filter, CSV name, trend), the picker's missing menu, the dashboard
filter + chart, Settings → Website, `page.html` + footer, and the Account document upload.
Local stub note: `local_postgres_stub.sql` now has `storage.foldername()` and grants on `storage.objects`, as Supabase does.

## Customer organisation (migration 020)
T65 a–o: every account has a primary outlet mirroring its address and the two stay in sync both ways; invited members
join the account (owner + manager + approver, no new account); the owner adds an outlet (warehouse from its pin code)
and `my_order_terms` lists both; a member resolves to the account with role and outlet scope; an outlet manager's order
carries the outlet address and is held; they cannot order for another outlet, see only their outlet's orders and
cannot approve; staff cannot confirm a held order; an approver's own order is not held; approve keeps it placed and
staff then confirm; the owner's rejection cancels it and returns stock; another customer sees no outlets / members while
staff list them. `tests/pages.test.js` covers the cart outlet picker (+ slot, `p_outlet_id`, Approvals badge), the
Approvals tab, the outlet manager's limits, Team invite + outlet save, the admin filter and held notice, the login
sector preselect and the landing tiles.

## Look-ups, the delete tool, copies of the app, the daily summary (migrations 039–042)
T85 a–d: a delivery code reaches office staff only through the recorded look-up, only while the order is out, and
another city's staff, the driver and a customer of another account get nothing; the assigned driver gets the number
only while the order is out, each tap leaves a line; a driver sees an order until 24 hours after delivery; five
codes or fifteen numbers in an hour raise alerts. T86 a–d: the delete tool counts first, for a super admin only,
refuses anything younger than a year and anything that is not one of its four kinds, deletes nothing with a
password alone or with a count that does not match, removes exactly the old closed ticket and old sent message,
hands documents of an idle customer to the file worker and never a file uploaded again, and leaves one change-log
line with no copy of what went. T87 a–c: the app writes down each address it is opened from, alerts on a
stranger's, cannot be flooded, and the owner's list takes well-formed names and the authenticator code. T88 a–b: a
stored key is write-only, removing it needs the code and raises an alert, and no function body or comment in the
database says what the table is for. T89 a–d: the daily summary goes once a day from the chosen hour to each super
admin with counts and titles only, says "All quiet" on a quiet day and not when a job is failing, and the website
pages hold real line breaks with one ownership section in Terms.

## Removing someone else's two-step login (migration 043)
T90 a–d: refused for anyone but a super admin; for a super admin with a password alone, with no authenticator of
their own (also on a token issued before it went), on an ended session or somebody else's; on yourself; and when
there is nothing to remove, and a refusal changes nothing. A super admin who entered their own code removes every
factor of the person and every session of theirs, touches nobody else, and leaves one change-log line naming both.
The alert is serious and names both; removing your own keeps its own alert. Five an hour.

`tests/pages.test.js`: the Team screen shows **Remove two-step** only to a super admin, only on another person's
row and only when that person has it; the dialog removes nothing until confirmed; a refusal is shown in the
dialog; **a database one update behind** shows no button and the rest of the row works; someone who is not a super
admin is never asked or told. `tests/unit.test.js`: the change log's wording for two-step events.

## The delivery code and the network address (migration 044)
T91 a–i: a code is six digits from the strong random source, made in one place nobody signed in can call; a wrong
code is answered and counted, not raised, and the order stays out for delivery; the fifth locks the delivery, after
which the right code is refused with the same answer as a wrong one; the old `complete_delivery()` answers the same
for a right code, a wrong one and none; another driver and a customer are turned away before the code is looked at;
only office staff who may edit orders or deliveries can unlock, and the code stays the same; the right code then
finishes the delivery; the log's lines name the order and the person and never a code; a lock raises a serious
alert, and six wrong codes by one person another; the table takes six digits and nothing else. T74c, which was
meant to keep codes out of the log, checked nothing (see ADR 0043) and now asks outright.

T92 a–c: forwarded headers a caller can send are ignored and only `cf-connecting-ip` is believed; five wrong
passwords from one address bring the wait whatever forwarded address is sent along; when sign-ins arrive with no
address, an alert says so.

Fifteen deliberate faults in the new database code and nine in the screens were each caught by a test.

`tests/pages.test.js`: the driver's sheet takes four to six digits and names no length; a wrong code is never
shown as a delivery, clears the box and shows the tries left; a locked delivery disables the sheet; **a database
one update behind** is finished through `complete_delivery`; the office sees the count of wrong tries, a locked
order offers **Unlock** only to those who may edit, and asks first.

A third test was made steady on 28 December 2026: T89a failed in the first five minutes of every hour (two test
alerts are dated a few minutes past the hour, and pushed the one it looked for out of the summary's list of
fifteen). It now checks that a serious alert is listed, not which. Not a fault in the app.

Two tests were made steady on 25 December 2026. T83c failed when run between 11 pm and 6 am India time (the
exports it creates also counted as "outside working hours"); it now sets the hours it needs. T84b failed about
one run in three (which five orders it picked varied, and one could already have a photo change on record); it
now counts before and after. Neither was a fault in the app.

`tests/pages.test.js`: the driver's Call / WhatsApp buttons (shown only when out for delivery, number fetched at the
tap, refusal shown, **and the case of a database one update behind**), the Orders pop-up's *Show delivery code*
(same four cases), the Security screen's summary controls, the three new cards and their "not available yet" state.
`tests/unit.test.js`: `parseHosts`, `hostIsOurs`, `latestAllowed`, `retentionSentence`, `rightsLine`, the crawler-list
tool, `renderBody` with a page saved with `\n` as text. `tests/static.test.js`: robots.txt, the sitemap and the
address list name the same host; no placeholder address is left; the licence files agree; the screen's keep-period
equals the database's; the driver page never names `contact_phone` and the data layer names it once (the
fallback); nothing stored in the database names the tripwire table. The launch checklist's placeholder scan
(`npm run check:launch` looks for `example.com`, dummy phone numbers and filler text in the shipped site) now runs
in every build too: a hint that used `example.com` as its example had gone out unnoticed. `tests/worker.test.js`: customer documents
travel the photo-removal road with no change to the worker.

**One update behind.** Pages and database are released separately, so every new screen is tested against a
database that does not have its migration yet: it must say so and break nothing.
