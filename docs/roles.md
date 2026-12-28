# Roles & permissions

Two things decide what a login can do:

1. **App role** (`profiles.role`: `restaurant`, `admin`, `delivery`) — which app they sign in to.
2. **Team role** (`profiles.team_role`, admin-app users only) — what they may do inside the admin app,
   through the permission matrix below. Plus a **scope** (`profiles.city_id`, `profiles.warehouse_id`):
   which rows they see. `NULL` = all cities / all warehouses.

The database enforces all of it (`has_permission()`, `in_my_scope()`, RLS policies, migration 006).
The browser only hides buttons and menu items (`web/js/core/permissions.js`). On top of the matrix, Settings → Launch
(migration 014) can hide whole modules — Pricing in simple pricing mode, Inventory and Procurement in simple stock mode
(`web/js/core/launch.js`); a hidden module is not granted by being switched on again.

## Customers and drivers

| Capability | Customer (`restaurant`) | Driver (`delivery`) |
|---|:-:|:-:|
| Browse products listed in their city | ✅ (once signed in) | – |
| Place order (approved, has a warehouse, sector live, meets sector terms and credit rules) | ✅ | – |
| See orders | own | assigned to them |
| Cancel order | own, while `placed` | – |
| Dispatch / deliver | – | assigned orders |
| Edit own details, city and pin code | ✅ | – |
| Resend their own confirmation email from the sign-in page | ✅ (logged out) | – |
| View / print GST invoice | own orders | – |
| See own receivables, receipts, credit notes; print a statement; pay online (when Razorpay is set up) | ✅ | – |

Logged-out visitors can browse the public catalogue, read the city and sector lists, and check a pin code.

## Team roles (admin app)

| Team role | Meant for |
|---|---|
| `super_admin` | The owner. Every permission, every city. Only a super admin can grant or remove super admin, or change the matrix. |
| `city_manager` | Runs one city (scope = city). |
| `warehouse_manager` | Runs one warehouse (scope = warehouse). |
| `procurement_buyer` | Plans the buying list, keeps rate cards and raises purchase orders (procurement: view, edit, export); types the morning mandi rates (pricing: view, edit). |
| `dispatcher` | Builds and dispatches trips; reads the pick list (fulfilment: view, edit; orders: view, edit). |
| `logistics_partner` | A third-party delivery partner: sees fulfilment for its own city only (fulfilment: view, edit). |
| `pricing_manager` | Sets and approves prices (pricing: view, edit, approve, export). |
| `finance` | Payments, credit, invoices: records and voids receipts, raises debit notes, reads the ageing report and statements (payments: view, edit, approve, export). |
| `sales` | Signs up and approves customers, sets their terms. |
| `support` | Edits and cancels orders. |
| `dispatcher` | Assigns drivers, dispatches. |
| `picker` | Packs orders. Can assign drivers while it holds **Fulfilment: Assign drivers** (below). |
| `driver` | Delivery app only; no admin permissions. |

The list lives in `team_roles`; add a role with a migration, then tick its boxes on Settings → Roles.

## Who is responsible for what (day to day)

| Role | Responsible for | Screens |
|---|---|---|
| Super admin (owner) | Launch switches, sectors and terms, roles and permissions, inviting and correcting logins (**Change email**, **Set password**, adding staff with a password), **delivery holds** on a customer location, company and website settings, the test reset | Settings, Team, Roles, Customers → Account |
| City manager | Everything operational in one city: approving customers, orders, stock, prices, receipts | Customers, Orders, Inventory, Pricing, Payments, Reports |
| Warehouse manager | Receiving goods, counts and write-offs, packed orders leaving on time | Inventory, Orders, Fulfilment |
| Procurement buyer | The buying list, rate cards, purchase orders, typing the morning mandi quotes | Procurement, Pricing (quotes) |
| Pricing manager | Pricing rules, benchmarks, approving and publishing prices, price lists | Pricing |
| Finance | Receipts, allocation, credit and debit notes, ageing, statements, driver cash settlement, chasing overdue accounts (**Remind on WhatsApp** on the receivables list), asking the owner for a delivery hold | Payments, Reports |
| Sales | Signing up and approving customers, their terms, outlets and members | Customers |
| Support | Tickets, order edits and cancellations, issues and credit decisions passed to finance | Orders, Tickets, Issues |
| Dispatcher | Trips: vehicle, driver, loading photo check, dispatch (this creates each order's delivery code) | Fulfilment, Trips |
| Picker | Picking and packing, packed weights; assigning a driver while there is no dispatcher | Orders, Fulfilment |
| Logistics partner | A third party's view of fulfilment for its own city | Fulfilment |
| Driver | Loading photo before leaving, delivery with photo and the customer's code, cash collected, returns | Delivery app |
| Customer owner | Orders, outlets, members, approvals, payments, documents | Customer app |
| Customer approver | Approving or rejecting held orders; may order | Customer app → Approvals |
| Customer outlet manager | Ordering for one outlet (held for approval where the account needs it) | Customer app |

**Assign drivers is its own tick (migration 027).** `fulfilment:assign` decides who sees the driver dropdown on an order
and who may call `assign_delivery`. Every role that had `orders:edit` got it, so nothing changed on the day. When a
dispatcher is hired, a super admin opens Settings → Roles, picks *Picker* and unticks **Fulfilment → Assign drivers**.
The driver list itself comes from `list_drivers()` (name and phone), so it no longer needs `team:view`.

## The permission matrix

Modules: dashboard, orders, products, inventory, customers, payments, team, settings, audit, reports, pricing (migration 009), procurement (migration 011), fulfilment (migration 012).
Actions: **view**, **edit** (create / change), **approve**, **export**. A tick = allowed.
Super admin needs no ticks. Starting ticks are seeded by migration 006; the owner changes them on
Settings → Roles & permissions (`role_permissions` table).

Where each permission is checked:

| Permission | Lets you |
|---|---|
| `dashboard:view` | open the dashboard (`admin_dashboard_stats`) |
| `orders:view` / `orders:edit` | see orders in scope and the support tickets of those customers / move status, assign drivers, cancel, record packed quantities, reply to / assign / close tickets, open a ticket on a customer's behalf, retry a failed message |
| `orders:export` | download the order list as CSV |
| `products:view` / `products:edit` | see / change products (details, pack sizes, loose weight), the category tree, photos, per-city listing, CSV upload |
| `inventory:view` / `inventory:edit` / `inventory:export` | see stock, suppliers and receipts / receive goods (GRN, against a PO or not), adjust, write off / export |
| `customers:view` / `customers:edit` / `customers:approve` / `customers:export` | see customers, their login state (email confirmed?), their FSSAI / GST documents, their outlets and members (Customers → Account) / upload documents, add outlets, invite or disable members, set the approval-before-dispatch override, change sector, area, terms / approve or suspend, and **Access**: confirm a stuck customer's email, resend it, hand over a password link or set a temporary password (customer-access Edge Function, 016) / export |
| `payments:view` / `payments:edit` / `payments:approve` / `payments:export` | open Payments (receivables, ageing, receipts, a customer's account and statement) / record receipts, apply them, raise debit notes / void a receipt (also settle driver cash) / export |
| `team:view` / `team:edit` | list the team / invite, change roles and scope |
| `settings:view` / `settings:edit` | see (and, for messages, read the whole log) / change company details, Launch switches (live sectors, pricing mode, stock mode), cities, warehouses, pin codes, sector terms, delivery slots, notification templates and support channels, help-centre articles, website pages and SEO; press Send now / Retry on the message log |
| `audit:view` / `audit:export` | read / export the audit log |
| `reports:view` / `reports:export` | open Reports (sales by day / city / sector / customer / product / category, receivables trend) / download them as CSV |
| `pricing:view` / `pricing:edit` / `pricing:approve` / `pricing:export` | open the price board, rules, benchmarks, history, price lists / enter benchmarks and quotes, change rules, overrides and price lists / publish, schedule and cancel prices / export |
| `procurement:view` / `procurement:edit` / `procurement:approve` / `procurement:export` | open the buying list, purchase orders, receipts, rate cards / keep rate cards, create and edit draft POs, close short, cancel / approve & send a PO to the supplier / export |
| `fulfilment:view` / `fulfilment:edit` / `fulfilment:approve` / `fulfilment:export` | open the pick list, trips, driver cash, delivery charges / build and dispatch trips, record returns, write off expiry / settle driver cash / export |

## Scope

`in_my_scope(city_id, warehouse_id)` is true when the row's city matches the person's city (or they have none)
and the row's warehouse matches their warehouse (or they have none). It filters `orders`, `restaurants`,
`stock_movements`, `warehouse_stock`, the dashboard and outstanding balances, and is re-checked by every
function that changes an order, a customer or stock.

**Login areas:** `/restaurant/login.html` (sign in + register), `/admin/login.html` and `/delivery/login.html` (sign in only).
An account that signs in on the wrong page is signed out with a hint; the database enforces the real restriction.

**Customer status:** `pending` (default) → `approved` → optionally `suspended`. Approval needs a warehouse.
**Deactivated users** (`is_active = false`) see nothing and are signed out of the apps.

## Adding a new app role

1. Add the value to the `user_role` enum in a new migration.
2. Extend RLS policies and role checks in the relevant functions.
3. Add an entry to `ROLE_HOME` in `web/js/core/config.js` and a new `web/<role>/` app.
4. Add cases to `supabase/tests/security_test.sql`.

## Adding a new module or action to the matrix

1. New migration: extend the check constraints on `role_permissions.module` / `.action`.
2. Add it to `MODULES` / `ACTIONS` in `web/js/core/config.js` (they must match).
3. Check it in the database function or RLS policy that guards the feature (`has_permission('x', 'y')`).
4. Add a security test case.

## Customer-side roles (migration 020)
Inside one customer account: **owner** (the sign-up login — everything), **approver** (sees every outlet, approves /
rejects held orders, may order without being held), **outlet manager** (orders for one outlet or all; held for approval
when the account needs it; sees only their outlet's orders). All three carry the app role `restaurant`; the customer
role comes from `customer_users` (`my_customer_role()`). Details in `docs/modules/customer-organisation.md`.

## Security monitoring and privacy (migrations 033 and 035) — no new permission

Nothing new to tick under Roles & permissions; the existing ones reach further.

| Permission | Now also allows |
|---|---|
| `audit: view` | The dashboard's **Needs a look** card and the count on the menu; Audit log → Alerts, Sign-ins, App errors. These show email addresses and network addresses, so give `audit: view` only to people who should see who signs in from where |
| `audit: export` | Export sign-ins as CSV |
| `settings: view` | Open Settings → Security & privacy and see **your own** signed-in devices |
| `settings: edit` | Save working hours, the privacy notice switch and version, the grievance contact |
| Super admin | See **everyone's** signed-in devices; end anyone's session (with the two-step code where one is set up); dismiss alerts |
| Everyone signed in (customers and drivers too) | 👤 → their own devices, a copy of their own data, a correction or deletion request, offers yes / no |

A customer can never see alerts, sign-ins or anybody else's sessions: the database refuses, not the screen.

## Look-ups, deleting, addresses, the daily summary (migrations 039–042) — no new permission

| Who | Now |
|---|---|
| `orders: view`, in scope | **Show delivery code** on an order that is out for delivery. Each press is recorded with the person's name. The Orders list shows no codes |
| The driver assigned to an order | **Call** / **WhatsApp** while it is out for delivery; the number is fetched at the tap and the tap recorded. The order leaves their screen 24 hours after delivery |
| `audit: view` | Audit log → Views & exports shows those look-ups; Settings → Security & privacy lists the addresses the app was opened from |
| `settings: edit` | The daily summary switch and hour; the list of the site's own addresses (asks for the authenticator code where the person has one) |
| Super admin | Read or send themselves the daily summary; store a tripwire |
| Super admin **signed in with two-step** | Delete old records; remove a tripwire. An account without two-step login cannot do either |
| Orders: Edit **or** Fulfilment: Edit, in scope (migration 044) | Orders → an order locked by five wrong delivery codes → **Unlock delivery**. A driver cannot. Orders: View alone shows the lock and the count of wrong tries, never the code |
| Super admin **signed in with two-step** (migration 043) | Team → **Remove two-step** on another person's row, for a lost phone. Never on their own row. The Team screen also shows them who has two-step login on. An account without two-step login cannot do it |

A customer can never look up another account's code, and never sees the addresses, tripwires or the delete tool:
the database refuses, not the screen.
