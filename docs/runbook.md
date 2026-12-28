# Runbook

## Where to sign in
* Restaurants: `/restaurant/login.html` (also "Partner login" on the home page)
* Admins: `/admin/login.html`
* Delivery staff: `/delivery/login.html`

## Bootstrap the first admin (no SQL needed)
1. Open `/admin/login.html` → **First time here? Set up the first admin.**
2. Fill in name, email, password. If email confirmation is on, confirm the email, then sign in on the same page.
3. The first sign-in on the admin page becomes the admin automatically. This works only while there is no admin at all (`claim_first_admin()`, migration 005); afterwards the link does nothing.
4. Fill in Admin → **Settings** (company name, address, GSTIN, FSSAI) so invoices are correct.

Fallback if you ever lock yourself out: Supabase → SQL editor →
`update public.profiles set role = 'admin' where id = (select id from auth.users where email = 'you@example.com');`

## Add another admin or a delivery person
Admin → **Team** → *Invite a team member*: email, name, app (admin / delivery), **team role** → **Send invite**.
They get an email link, choose a password on `reset.html`, and sign in at their role's login page.
Once they appear in the table, set their **city** and **warehouse** scope if they should see only one
(leave both blank for "everything"). Behind the scenes this calls the `invite-staff` Edge Function
(`supabase/functions/invite-staff/`), which checks the caller is an admin, sends the invite with the
service-role key, and sets the role and team role.

What a team role may do: Admin → **Settings → Roles & permissions** (super admin only). See [roles.md](roles.md).

## Switch on a new city
Admin → **Settings → Cities & warehouses**:
1. **Add city** (name, GST state code).
2. **Add warehouse** under it and tick *Default warehouse for this city*.
3. **Add pin code** for every area that warehouse delivers to. Customers sign up with a pin code; if it
   matches, they are served from that warehouse automatically. The public site's "Do you deliver here?"
   box answers from the same list.
4. Receive stock into the new warehouse (Inventory → pick the warehouse → Receive stock, or Procurement → Receipts).
5. Invite a city manager and set their scope to the city.

Products are listed everywhere by default; untick a city on the product form to hide one there.

## Sectors and trading terms
Admin → **Settings → Sectors & terms**: minimum order value, delivery fee below it, credit days, whether a
PO number is required, whether orders need approval (Phase 2), and whether the sector may self-register
(all five may by default since migration 008; untick a sector to take it off the public sign-up form).
Rule: below the minimum, the fee is charged; if the fee is ₹0 the order is refused.
Per-customer overrides: Customers → **Terms** (also sets sector, city, pin code and warehouse).

Requirements: the Edge Function must be deployed (`supabase functions deploy invite-staff`, already done
for this project), and your site URL (e.g. `http://localhost:3000/**`) must be in Supabase →
Authentication → URL configuration → Redirect URLs, or the emailed link will not land on `reset.html`.
Supabase's built-in mailer allows only a few emails per hour on the free tier; set up custom SMTP before launch.

## When a customer cannot sign in (the confirmation email never came)
Every new customer must confirm their email once before signing in. The built-in Supabase mailer is slow, rate-limited
and often lands in spam, so the app has backups at every step:
* **Customer side:** after registering, and on the sign-in page when it says "email not confirmed", a **Resend the
  confirmation email** button sends it again (a few per hour per address). The text tells them to check spam and call us.
* **Staff side:** Admin → **Customers** shows each customer's email and *confirmed / not confirmed*; a banner counts
  those who cannot sign in. Click **Access** (needs `customers: approve`) and pick the lightest fix that works:
  1. **Resend confirmation** — ask them to check spam.
  2. **Confirm email** — you have them on the phone and the address is right; they sign in at once with their password.
  3. **Password link** — a one-time link (valid about an hour) that confirms the email and lets them choose a password;
     **Send on WhatsApp** opens a message to the number on file, or copy it. Use when they forgot the password too.
  4. **Temporary password** — set one and tell them by phone; they can change it later with *Forgot password*.
  Each action is written to the Audit log (who, which customer, which action — never the link or password).
* **Approval is separate.** Confirm gets them signing in; **Approve** on the Customers list lets them order. Do both.
* **Fix the cause:** set a custom SMTP sender in Supabase (Authentication → SMTP; Resend or Brevo have free tiers) —
  or switch *Confirm email* off under Authentication → Providers → Email, since approval is already the gate. Steps in
  `docs/deployment.md`.

## Approve a customer
Admin → **Customers** → *Approve*. Until then they can browse but not order. Approval is refused while the
customer has **no warehouse** (their pin code is not in any zone): open **Terms**, pick the warehouse (or add
their pin code under Settings → Cities & warehouses), then approve. Needs the `customers:approve` permission.

## Deactivate someone
Admin → Team → untick *Active* → Save. They lose all access immediately.

## Change prices / photos / GST
Admin → Products for photos, HSN code, pack size (what one selling unit holds: 1 kg, 15 litre tin, tray of
30), GST, grade, origin, veg / non-veg, shelf life and storage note. Clicking the stock or listed badge
toggles it instantly. Past orders keep their original prices. A price published from the price board is
read-only here — change it on the board.

**Categories** (Products → Categories): two levels. Add "Leafy greens" under Vegetables; products can sit
at either level. A sub-category without its own pricing rule uses its parent's.

**Pack sizes**: add the 25 kg bag as its own product (own SKU, price, stock) and set *Pack size of* to the
main product with a label ("25 kg bag"). Customers see one card with a pack picker.

**Sold by weight**: tick it on leafy greens, meat, fish. Customers order in kg; after packing, open the order
(Orders → row → *Packed* column) and type the actual weight — within the tolerance you set — and *Save packed
quantities*. The order is re-totalled and the invoice shows "ordered 5, billed 5.2". Other items may only be
marked short the same way.

**Upload CSV** (Products): a file with `sku, name, category, price, unit` for new products and any other
column to update existing ones (see the dialog for the list). Prices published from the board are left alone.

## Price lists (Pricing → Price lists)
A % over or under the published price per city and / or sector (hotels −3 %), plus fixed prices for chosen
products. The most specific active list wins: city + sector, then sector, then city. Customers see "Your
price" with the published one struck through, and are charged the same at checkout.

## Prices: the morning routine (Pricing)
1. **Benchmarks** — pick the source (Rythu Bazaar board, NECC, DoCA, METRO…) and today's date, type the
   rates, *Save rates*. Or *Upload CSV* (`sku,price` and optionally `source,date,market`).
2. **Price board** — type today's supplier quote where it changed (saved when you leave the box). Every row
   shows cost basis, landed cost, markup, the suggested price, the current price, the benchmark and its age,
   margin and flags (*No cost on file*, *Below cost*, *Under minimum markup*, *Held at benchmark cap*,
   *Benchmark older than 3 days*, *Cost moved > 10 %*). Edit a suggested price if you must.
3. Tick the rows (or *Select all shown*), **Publish**, give a reason. Pick *At a set time…* to prepare
   tomorrow's prices today: they go live by themselves (every 5 minutes where pg_cron is on, and whenever
   someone opens the board). A pending change is shown at the top and can be cancelled.
4. Below cost or under the minimum markup the publish asks for *Publish anyway*; a category whose rule
   says *block* refuses outright.

The *…* button on a row explains the price step by step, shows the price history chart, and holds the
product's override: how to price (cost + markup / benchmark + fixed amount / manual), where the cost comes
from, yield % (chicken ~70 %), and any variable the category rule should not apply to this product.

**Rules** — one card per category (and the global default): markup, minimum markup, wastage, transport and
handling per kg, packing per unit, market fee, rounding step, benchmark cap and source, cost method, margin
guard. *Change* saves a new rule from a chosen date and keeps the old one on record; the test box shows what
₹100 of cost would sell for. Needs `pricing:edit`; publishing needs `pricing:approve`.

Customers see the benchmark as the struck-through "market rate" with its source and date. Settings →
*Show catalogue prices including GST* switches the catalogue display; invoices always show the split.

## Buying: rate cards, buying list, purchase orders (Procurement)
Admin → **Procurement** (needs `procurement:view`; the `procurement_buyer` role has it).
1. **Rate cards** once per supplier: for each product they supply, price, MOQ, lead days, valid-to date, and tick
   *Preferred* on the supplier you normally buy from (one per product). Suppliers themselves are added under
   Inventory → Suppliers (name, phone — the phone is what "Share on WhatsApp" uses).
2. **Buying list** every afternoon: pick the warehouse and tomorrow's date. Per product you see the demand on
   open orders, free stock, what is already on order, the alert level and a suggested quantity
   (demand × days of cover + alert level − free stock − on order, rounded up to the MOQ). Raise *Days of cover*
   to buy for more than one day. Tick the rows, adjust the quantities, **Create purchase orders** → one draft
   per supplier (products without a preferred supplier ask you to choose one).
3. **Purchase orders**: open a draft, check the lines (costs come from the rate card unless you typed one),
   **Edit** if needed, then **Approve & send** (needs `procurement:approve`). **Print / PDF** gives the supplier
   a copy; **Share on WhatsApp** opens a message with the lines. A PO can be **Cancelled** until something is
   received, and **Closed short** when the supplier will not deliver the rest.
4. **Receive goods** when the truck arrives (needs `inventory:edit`): open the PO → Receive goods. Each line
   is pre-filled with the outstanding quantity; type what you accepted and what you rejected (a reason is
   required for rejections), the grade and the actual unit cost if it differs. Accepted stock goes into the
   warehouse at once; the PO becomes *part received* or *closed* by itself. Every receipt gets a GRN number.
5. **Mandi cash purchase** (Procurement → Receipts → Mandi cash purchase): the lines you bought, the bill
   amount, *Paid in cash*, a photo of the bill from the phone camera. No PO needed.
6. **Receipts** lists every GRN with its quality check; **Export CSV** gives one row per line.

## Warehouse: receive, count, write off
Admin → **Inventory**. With several warehouses, pick one in the dropdown (totals are read-only).
* **Receive stock** when goods arrive without a purchase order: it opens the same goods-receipt form as Procurement (warehouse, supplier, lines with accepted / rejected / unit cost) and writes a GRN. Stock goes up and the catalogue updates immediately. Deliveries against a PO are received from the PO itself (above).
* **Adjust** a product after a physical count (reason: count correction), to write off spoilage (wastage), or to accept a return. This sets that warehouse's count.
* **History** shows every movement for a product; **Ledger** shows the warehouse's feed.
* **Export CSV** downloads the list you are looking at.
* The low-stock banner lists products at or below their alert level (set per product under Products → Edit).

## Fulfilment: pick, trip, deliver (Fulfilment)
Admin → **Fulfilment** (needs `fulfilment:view`; the `dispatcher` role has it).
1. **Pick list**: pick a warehouse and the delivery day. You get the quantity to pick per product across that
   day's confirmed orders, plus a **Expiring soon** panel — **Write off expired** posts the wastage in one click
   (needs `inventory:edit`). Receiving with an expiry date (Procurement / Inventory → Receive) is what fills this.
2. **Trips**: **New trip** → pick the day, slot, driver and vehicle, tick the confirmed/packed orders, create.
   Open a draft and **Dispatch**: every packed order goes out for delivery under that driver, each with a 6-digit
   delivery code. **Close** the trip once everything is delivered. (Vehicles are added from the trip form's list;
   manage them in the database or a later screen.)
3. **Driver cash**: for each driver, COD cash collected vs settled. **Settle** records cash handed back
   (needs `fulfilment:approve` or `payments:edit`).
4. **Delivery charges**: a fee per city / slot with a free-above threshold; the most specific active rule wins,
   and with no rule an order falls back to the sector's minimum-order fee.

## The driver's app (delivery)
The driver sees the orders on their trip. **Start delivery** (if not already dispatched), then **Complete
delivery**: snap a photo, enter the customer's delivery code, note anything refused at the door (it goes back to
stock and the bill drops), and mark delivered. A COD order shows the cash to collect.

**Call** and **WhatsApp** appear once the order is *Out for delivery*, not before. The customer's number is not on
the screen: the driver taps, the app fetches the number for that one order and dials. Each tap is recorded (Audit
log → Views & exports). A driver can open 60 numbers an hour; fifteen within an hour raises an alert. A delivered
order leaves the driver's screen 24 hours after delivery.

## When a customer cannot find their delivery code (Orders)
The customer sees the code in their app: My orders → the order. If they cannot find it, open the order under
**Orders** while it is *Out for delivery* and press **Show delivery code**. Read it out to the customer only, never
to the driver. The list itself shows no codes. Each look-up is recorded with your name and the order number, and
five within an hour by one person raises a serious alert. Needs Orders: View for that city or warehouse.

"Not recorded: the database is one update behind" under the code means the pages were released before migration
039 was applied to the database. The code is right; apply the migration so that look-ups are recorded.

## When a delivery is locked (Orders)
Five wrong delivery codes lock a delivery (migration 044). The driver's screen says so and takes no more codes;
the dashboard shows a serious alert, *A delivery was locked after wrong delivery codes*, with the order and the
person who entered the last one.

1. **Speak to the customer first**, on a call that you make. Did they receive the goods? What code do they see?
2. Open the order under **Orders**. It says **Locked**, and below that how it got there.
3. Press **Unlock delivery** and confirm. The code stays the same; the driver gets five more tries.
4. If the customer has the goods and the driver still cannot get the code right, an office user with Orders: Edit
   can mark the order delivered with the status button. That is recorded with their name.

Unlocking needs Orders: Edit or Fulfilment: Edit for that city or warehouse. A driver cannot unlock. Each wrong try,
the lock and the unlock are in Audit log → Changes → *Delivery codes: wrong tries and locks*, with names and never
the code. One wrong code now and then is a muddle. A lock on several orders of one driver is a pattern: a second
alert, *Many wrong delivery codes by one person*, appears at six wrong codes within an hour.

A driver who sees "This page is out of date. Close it, open the delivery app again…" has the app open from
before the update. Closing and reopening it is the whole fix.

## Delivery slots (Settings → Delivery slots)
Set a **cut-off hour** (when a slot stops taking orders) and an optional **capacity** per city and slot. No row =
always open and uncapped. Express closes at the cut-off the same day; scheduled slots close a next-day order at
the cut-off the day before.

## Edit, cancel, order for a customer, issues
* A customer can **edit** or **cancel** their own placed order within the sector's **edit window** (Settings →
  Sectors & terms → *Edit window (min)*; default 15, 0 = none). The customer sees "X minutes left" on the order; when
  the window has passed the buttons go and the detail says "Call us to make changes." Staff can edit until the order is
  packed and cancel any order that is not delivered — the window is only for self-service.
* **New order for a customer** (Orders → the button) places an order on someone's behalf (`orders:edit`); it may
  go in past the cut-off.
* A customer **reports an issue** on a delivered order. Admin → Orders → **Issues & credits**: resolve it and,
  if due, raise a **credit note** (applied to the balance in the payments batch).

## Launch switches (Settings → Launch)
Three switches decide who can order and how much of the app the team sees (`docs/modules/launch-control.md`):
* **Live sectors** — one switch per customer type. Off = no sign-up, no orders; their customers see "not taking orders
  yet". The table shows customers, approvals and orders in 30 days per sector, so you can see when one is ready.
* **Pricing: Simple / Advanced.** Simple = type each price on the product form (the Pricing menu is hidden).
* **Stock: Simple / Counted.** Simple = a product is in stock or out of stock (the toggle on Products); no quantities,
  no reservations; Inventory and Procurement are hidden.
First launch: army cantonments on, the rest off, Simple + Simple. Saving the modes reloads the page.

## Money: receipts, credit, statements (Payments)
* **Receivables** (Payments): every customer with money open or on account, aged current / 1–30 / 31–60 / 61–90 / 90+
  days past due. An invoice is a *delivered* order; it falls due after the customer's credit days (cash on delivery:
  the delivery day). Open a customer to see open invoices, credit on account and recent receipts.
* **Record receipt** (`payments:edit`): amount, method (cash / UPI / bank / cheque / other — UPI, bank and cheque need
  the UTR or cheque number), date. Tick invoices to apply by hand; tick nothing and it applies oldest-due-first to
  pay-later invoices (the preview under the amount shows which). Also from Orders → a delivered order → **Record payment**.
* **Cash on delivery** needs nothing from you: when the order is delivered (driver's app or the Orders screen) the
  cash is booked to the driver and the receipt is written automatically (`RCT-…`, method cash, in the driver's name).
  The cash itself is settled under Fulfilment → Driver cash. If the driver collected nothing (a prepaid customer),
  **void** that receipt — the invoice reopens — then **Apply** the credit on account to it (Open the customer → On
  account → Apply).
* **Void** a receipt (`payments:approve`) with a reason: its invoices reopen; nothing is deleted.
* **Debit note**: an extra charge (crate not returned, late fee) — an open item like an invoice.
* **Credit notes** (Orders → Issues & credits) apply themselves to the customer's oldest pay-later invoice.
* **Credit limit and days**: per sector (Settings → Sectors & terms) with a per-customer override (Customers → Terms).
  A pay-later order is refused while an invoice is overdue (if the sector's *Block credit when overdue* is ticked) or when
  it would take the account over the limit; the customer's cart says why and offers cash on delivery instead.
* **Statement**: open a customer → **Statement** (printable, any date range). Customers print their own under Payments.
* **Online payments** (Razorpay): off until the keys are set — `docs/modules/payments.md`.

## Messages to customers (Settings → Notifications)
* **Templates.** One row per event (order placed / confirmed / out for delivery / delivered / cancelled, payment received,
  payment due tomorrow, payment overdue, support reply, account approved). Tick SMS and / or email, edit the text with
  `{customer} {order} {total} {amount} {due_date} {company} {ticket} {code}`; the preview fills sample values and flags a
  typo'd placeholder. **Add a sector override** when one sector needs different wording (a cantonment's "indent received").
  Keep SMS under 160 characters.
* **Support channels.** The phone, WhatsApp number (digits with 91) and email shown on the website, the customer's Help
  page and every *Call · WhatsApp* button; the company name used as `{company}`; and the master switch **Send customers
  SMS / email** (off = nothing is queued at all — use it during testing).
* **Message log.** Every message with its status: *queued* (waiting for the next run), *sent* (with the provider's
  reference), *failed* (the provider refused — the error is shown; **Retry** re-queues), *skipped* (no provider set up
  yet; also retryable once it is). **Check queue** shows how many are waiting and which providers are configured;
  **Send now** runs the sender immediately instead of waiting for the scheduler.
* **Nothing goes out until a provider is set up** (`docs/deployment.md` §7). The app works fully without one: messages
  are logged as skipped so you can see what customers *would* have received.
* **Payment reminders** go to credit customers the day before an invoice is due, then at most once a week while
  overdue. They stop the moment the invoice is paid (the reminder is computed at send time, never pre-scheduled).

## Support tickets (Orders → Support tickets) and the Help page
* A customer raises a ticket from **Help** in their app (optionally about an order); it lands under Orders → Support
  tickets as *Open*. Reply there: the customer gets an SMS / email ("we replied to TKT-1003"), the ticket shows *Waiting
  for customer*, and you are assigned to it unless someone already is. Set priority, reassign, mark *Resolved* or
  *Closed*; the customer can close their own. **Open a ticket for a customer** after a phone call so it is on record.
* Customers *Call* / *WhatsApp* buttons sit on Customers, every order, every ticket and the driver's delivery card; the
  WhatsApp link pre-fills the order or ticket number.
* **Help centre** (Settings → Help centre): plain-text articles with an audience — *Everyone* also shows as the FAQ on
  the public website; *Customers* under Help in the customer app; *Delivery staff* for drivers. Unpublished = draft.
  The website keeps a built-in FAQ until at least one public article exists.

## Map pin (where exactly is the gate?)
At sign-up and under Account the customer can tap **Use my location** while standing at the delivery entrance; the
driver's **Open map pin** then goes to that spot instead of searching the typed address. Staff see *Map pin / Find on
map* on Customers. A pin is optional; the address still prints on the challan.

## Logins without email (Team)

Email is the part most likely to fail (limits, spam filters). None of these need an email to arrive; all are super admin only and audited.

| Need | Do |
|---|---|
| A new staff member or driver | Team → fill the form **with a password** → Add. Tell them the password; they sign in at once. (Leave the password empty to send an email invite instead.) |
| Someone forgot their password, or the reset email never came | Team → **Set password** on their row, and tell them the new one |
| The address was typed wrong or the mailbox is gone | Team → **Change email** |
| A customer cannot confirm their email | Customers → Access → Confirm email / Set a temporary password (customers:approve) |

Ask people to change a password you set once they are in (their profile). A super admin can do this for another super
admin too, so keep super admin to the owners.

## Hold deliveries to one location until it is paid (Customers → Account)

Super admin only. Customers → **Account** on the customer → the outlet's **Hold** button:

* **Stop new orders** — nobody can place an order for that location (the customer, staff on their behalf, a standing order or an accepted quote). The customer sees a banner with your reason.
* **Stop dispatch** — orders already placed stay in the warehouse: the trip will not dispatch and the status cannot move to *Out for delivery*. The dispatcher gets a message naming the order and the location; take it off the trip or get the hold released.
* Tick both for a full stop. A reason is required and the customer sees it. Untick both to release.

Only that location is affected. For the whole account use *Suspend*; to refuse credit but still take cash orders use
Settings → Sectors → *Block credit when overdue*.

## Chasing payments without a paid provider

* The customer app already shows an overdue banner on every page and the open invoices under Payments.
* Payments → the receivables list shows **Remind on WhatsApp** next to every overdue customer with a phone number. It opens WhatsApp with the message written (amount overdue, oldest due date, total outstanding); you tap Send. Nothing is sent by itself, and it costs nothing.
* Automatic SMS / email reminders exist (`payment_due`, `payment_overdue`) but only go out once a provider and a scheduler are set (deployment.md, section 7). The free SMS route is an Android phone running httpSMS.

## A full copy for another server (offline / self-hosted)

Everything the app needs lives in four places. Copy all four; one without the others is not a working system.

| What | Where it is | How to copy |
|---|---|---|
| Schema, functions, policies | `supabase/migrations/*.sql` in this repo (the live log's `customer_organisation_v2` row is an empty marker: there is no SQL outside the repo) | Already in git. To double-check against live: `supabase db dump --linked -f backup/schema.sql` |
| Data | The live database | `supabase db dump --linked --data-only --use-copy -f backup/data.sql` |
| Logins (emails, password hashes) | `auth` schema | `supabase db dump --linked --data-only --schema auth -f backup/auth.sql` — keep this file private; it holds password hashes |
| Files | Storage buckets `product-photos`, `purchase-bills`, `delivery-pod`, `customer-documents`, `trip-photos` | Dashboard → Storage → download each bucket, or `supabase storage cp -r ss:///<bucket> backup/storage/<bucket> --experimental` |

Also write down (names only; the values are in your provider dashboards): the Edge Function secrets
(`supabase secrets list`), the Auth settings (Site URL, Redirect URLs, SMTP, rate limits) and the pg_cron job
(`publish-due-prices`, every 5 minutes). `supabase link --project-ref bzxygscjhvcwahwqgqin` once before the commands;
they need Docker Desktop running and the database password.

To restore on a plain Postgres 16: run `supabase/tests/local_postgres_stub.sql`, then every migration in order, then
`backup/auth.sql` and `backup/data.sql`. The browser app still needs something that speaks the Supabase API
(self-hosted Supabase is the direct route); a plain Postgres alone runs the database and the security test, not the site.

## Backups and monitoring
* **Database backups.** Supabase keeps daily backups on the free tier for 7 days (Project → Database → Backups; paid
  plans add point-in-time recovery). Once a week, also download a logical dump: Database → Backups → Download, or
  `pg_dump` with the connection string from Project settings, and keep it off the laptop (Google Drive / a second disk).
  Restoring is a support request on the free tier or *Restore* on a paid one; test a restore into a fresh project once
  before launch so the steps are familiar.
* **Files.** Product photos, bills and POD photos live in Storage buckets; they are included in Supabase's backups, but
  the weekly dump does not contain them. Keep the originals of product photos in a folder you own.
* **What to look at every morning (five minutes).**
  1. Dashboard → launch banner and pending customers.
  2. Settings → Notifications → Message log filtered to *Failed*: a stuck SIM phone (httpSMS offline) shows as rows
     stuck in *queued*; a wrong key shows as *failed* with the provider's words.
  3. Supabase → Logs → Edge Functions: `send-notifications` should show a run every 5 minutes; Auth logs for bounced
     confirmation emails.
  4. Supabase → Advisors once a week; the `SECURITY DEFINER` warnings are intentional (ADR 0002).
* **Alerts without extra tools.** cron-job.org (the scheduler) emails you when the sender URL fails; Supabase sends
  emails for project pauses (free projects pause after a week of inactivity — the scheduler's calls count as activity)
  and for resource limits. Put both on a shared inbox.
* **Before a change goes live.** `npm test`, the SQL security test in the SQL editor (it rolls back), then apply the
  migration and deploy the Edge Function named in the patch guide. Every migration is forward-only; never edit an
  applied one.

## Outlets, members and approvals (customer accounts)
* A customer with several kitchens adds **outlets** under Account → Outlets (name, address, pin code, phone, usual slot,
  map pin). The cart then asks which outlet the order is for; the order carries that address and is picked from that
  outlet's warehouse. Staff add outlets too: Customers → **Account** → Add an outlet.
* The owner **invites members** under Account → Team: *approver* (sees everything, signs off orders) or *outlet manager*
  (orders for one outlet or all). The invitee gets an email, sets a password and signs in on the customer login page.
  Staff can invite or disable members from Customers → Account; a stuck invite is fixed with Customers → Access like any login.
* **Approval before dispatch** is a sector setting (Settings → Sectors & terms — on for army cantonments and
  institutions) or a per-customer override (Customers → Terms). When it is on, an order placed by an *outlet manager*
  shows **Awaiting approval** on Orders: you can see and cancel it but not confirm it until an owner / approver approves
  it in their app (Approvals tab). Orders placed by the owner, an approver or by staff are never held.
* Rejected orders appear as *cancelled* with the approver's note in the history; their stock is back.
* Each sector has a public page (Settings → Website: slugs `sector-<code>`) linked from "Who we serve" on the home page;
  its Register button pre-selects the sector on the sign-up form.

## Reports (Reports menu)
* **Sales**: pick a range (default the last 30 days) and a grouping — by day, city, sector, customer, product or
  category. Cancelled orders are counted in their own column and left out of the money. **Export CSV** opens in Excel.
* **Receivables trend**: what customers owed at the end of each week (the darker part of each bar is overdue), with
  invoiced and collected per week. It is computed from the orders and receipts as they stood then, so it always agrees
  with Payments.
* A city manager sees their own city only; everyone else gets a city filter. The dashboard has the same filter, a
  14-day chart and an *Open tickets* tile.

## Customer documents
Customers upload their FSSAI licence and GST certificate under Account → Documents (the pending banner asks them to).
On Customers each row shows *FSSAI ✓ / GST ✓* with a view link (a short-lived private link) and an *upload* link for
staff who received the document on WhatsApp. Approve once the FSSAI document (or number) is on file.
Documents stay until a super admin removes old ones with the delete tool ("Deleting old records" below).

## Website pages and search listing (Settings → Website)
* **Pages**: About, Terms, Privacy and Refund policy are seeded; edit them or add pages (slug = the address,
  `page.html?slug=…`). Blank line = paragraph, a line starting with `## ` = heading. *Link in the website footer* puts
  the page in the footer of every public page; unpublished pages are hidden from the site.
* **SEO**: the home page title and description shown by Google. `robots.txt` keeps the apps out of search; add a
  `<url>` to `sitemap.xml` when you publish a new page and submit the sitemap once in Google Search Console.
* **Terms → "Ownership and copying"** was added by migration 041 as a starting text. Have the lawyer read it, then
  edit it here like any other page.
* A page that shows as one solid block, with `\n` printed in the text, was saved with the two characters `\n`
  instead of line breaks. The first nine pages were seeded that way; the site now reads them correctly and
  migration 041 repairs the stored text. When typing a page, press Enter twice between paragraphs.

## Who changed what, and what needs a look
Admin → **Audit log** has four tabs.

* **Changes** — every change to prices, orders and the lines inside them, payments, customers, team
  members, permissions and settings, with the person, their role at the time, and the old and new values.
  Filter by table or person; export as CSV. Nobody can edit or delete an entry, the service key included.
* **Alerts** — the things the database thinks deserve a second look (below).
* **Sign-ins** — attempts made through this app's login pages: the account, right or wrong password,
  which app, and the network address. Kept a year.
* **App errors** — faults the app reported from people's browsers, including anything the security
  policy refused to load. Kept a year. A customer rarely tells you a page broke; this does.

### Needs a look (the dashboard card)
Anyone who may see the audit log gets a **Needs a look** card on the dashboard, with a count on the
Dashboard menu item. A super admin can **Dismiss** an alert; it then stays dismissed, and the dismissal
is itself logged with their name.

| Alert | What it means | What to do |
|---|---|---|
| Repeated failed sign-ins | Five or more wrong passwords for one account within an hour | If it was not that person: change their password; check they have two-step |
| A password was accepted but the two-step code was never entered | Somebody has the password and stopped at the code screen. Either the owner walked away, or it is not the owner | If it was not you, change that password **now**. This one is read from Supabase itself, so it shows even if our login page was not used |
| Permissions were changed · A person's access was changed · A new staff account was created | Somebody's power in the app changed | Confirm you meant it |
| A password was set for someone · A login email was changed | Done from Team by a super admin | Confirm you meant it |
| Two-step login was removed from an account | Someone removed their own, with their own code | Confirm; re-enrol |
| A super admin removed someone else's two-step login | Done from Team → **Remove two-step**, for a lost phone. The alert names both people. That account opens with a password alone until it is set up again | If the two of you agreed it: have them set it up again today. If not: treat **both** accounts as taken over — new passwords, End session on every device, then read Audit log → Changes for both |
| A delivery was locked after wrong delivery codes | Five wrong codes were entered for one order (migration 044). The alert names the order and who entered the last one. The driver cannot finish it until someone unlocks it | Speak to the customer, then Orders → the order → **Unlock delivery**. See "When a delivery is locked" |
| Many wrong delivery codes by one person | Six or more wrong codes by one person within an hour. Five lock one order, so this is more than one order | Ask them what happened. If it is a driver, look at their other deliveries of the day before unlocking anything |
| Sign-ins are arriving without a network address | The database trusts one header for a caller's address (`cf-connecting-ip`, migration 044) and it is missing from recent sign-ins. The wait after wrong passwords is not working while this shows | Tell the developer. Two-step login still protects super admins |
| Wrong two-step codes entered | Three or more rejected codes in an hour | Usually a phone with the wrong time. If not, someone has the password |
| A price was cut by more than 30% | One change, one product | A typo (₹320 → ₹32) or deliberate |
| An order was changed after it left | Office staff altered lines after dispatch. A driver recording a doorstep return is normal and not flagged | Ask why |
| Sensitive changes outside working hours | Permissions, logins, settings, payments or price lists changed by staff outside the hours set under Settings → Security & privacy | If you work late, widen the hours — an alert you expect teaches you to ignore alerts |
| Many records were deleted at once | Twenty or more deletions by one person in an hour | Ask why |
| A super admin has no two-step login | Their password alone opens everything | Have them set it up (Settings → Company → Two-step login) |
| Test mode is still on | *Reset test data* can still erase every order | Switch it off before real customers |
| Someone asked for their data to be deleted / corrected | A privacy request (👤 → Your data) | Answer it — see `docs/data-protection.md` |
| A safeguard is missing: *name* | The database has checked itself and a rule is not in place: a table without row security, a function a visitor can call, a change log that could be rewritten | Treat as urgent. It names what and why. Fix by migration |
| The app reported errors | Faults in people's browsers in the last day | Open Audit log → App errors |
| Many delivery codes were looked up | Five or more by one person within an hour | Ask why. One or two a day for customers who cannot find theirs is normal |
| A driver opened many customer numbers | Fifteen or more Call / WhatsApp taps by one driver within an hour | Ask why; a trip rarely has that many stops in an hour |
| Old records were deleted | A super admin used the delete tool (every use raises this) | Confirm it was meant. The change log has who, what kind and how many |
| The app was opened from an address that is not yours | A browser loaded the app's pages from a web address not on your list and talked to your database | If the address is yours (a new domain), add it under Settings → Security & privacy. If not, see "Copies of your app" below |
| A stored key was removed | A tripwire was removed under Settings → Security & privacy | Confirm it was meant; put a new one in |

**Looking alone** raises an alert only in the patterns above and under "Who looked at what": many exports, an
export at night, many records or delivery codes opened in an hour.

## Who looked at what, and who exported (Audit log → Views & exports)
The change log shows what was *changed*. This tab shows what was *seen*: every admin screen with people's details
that someone opened, every order, ticket, delivery photo, purchase bill or customer document they opened, and every
export or print-out with its number of rows. Filter by person or by kind; export it (that export is recorded too).

* The same screen or record opened again within ten minutes counts once.
* Kept for a year and a little; nobody signed in can add, change or delete a line, a super admin included.
* Three alerts watch it: eight exports in an hour by one person, an export outside working hours, forty records
  opened in an hour.
* Since migration 039 it also holds every **delivery code looked up** by office staff and every **customer number
  opened by a driver** (Call or WhatsApp), each with the order number. These are written by the database itself
  at the moment it hands the code or number over, so they cannot be skipped.
* **What it cannot see:** someone reading the database with their own tools instead of these screens. They still
  read only what their role allows. `docs/adr/0034` explains why this stack cannot record that.

## Security alerts by email (Settings → Security & privacy)
Tick **Email security alerts to super admins** and choose *serious only* or *serious and medium*. A few minutes
after a new alert appears each active super admin gets one short email: titles and times only, no names or
amounts, and never a link. Each alert is emailed once; nobody gets more than twelve emails in a day.

* **Send me a test email** queues one to you and sends it straight away. *Sent* means the email service accepted
  it; check the spam folder the first time.
* "Not sent: no email service is connected yet" — follow `docs/deployment.md`, "Email for alerts and customer
  messages". Nothing is lost meanwhile: alerts still show on the dashboard and under Audit log → Alerts.
* Alert emails that stop arriving raise their own alert, **Alert emails are not going out**, with the reason.
* Switching them off asks for your authenticator code if you have two-step login, and is itself a serious alert.
* A super admin who should stop receiving them: deactivate the account or change its role (Team).

## The daily summary email (Settings → Security & privacy)
Alert emails arrive only when something happens. Tick **Also send a daily summary** and pick the hour
(8 in the morning by default, India time) to also get one email every day. Its subject line tells you the state
without opening it:

* "…daily summary for 24 Dec, **all quiet**": no new alert in the last 24 hours and the background jobs ran.
* "…**3 new alerts**": their titles and times are inside.
* "…**a background job is failing**": sending or tidying has stopped; the Security screen has the reason.

Below that: alerts still open, then counts for the last 24 hours (sign-ins, orders, exports, delivery codes looked
up, customer numbers opened by drivers, uses of the delete tool, app faults, foreign addresses, messages waiting).
Counts and titles only: no names, no amounts, no link. To see who and what, sign in and open Audit log.

* **Read today's summary** shows it on the screen. **Send the summary to me now** emails it to you (five times an
  hour at most). Both are for super admins.
* A day with no summary email by mid-morning is itself the warning. Check Settings → Security & privacy.
* Switching it off asks for your authenticator code if you have two-step login.
* No email service connected yet? The summary is written and marked *skipped*; nothing reaches your inbox until
  one is connected (`docs/deployment.md`).

## Deleting old records (Settings → Security & privacy → Delete old records)
For super admins, and only with two-step login: the button asks the database, and the database refuses a session
that has not entered the authenticator code. Nothing here runs by itself.

| What | Goes |
|---|---|
| Closed support tickets | resolved or closed tickets with no activity since the date, and their messages |
| Sent messages | SMS and emails already sent, failed or skipped |
| Documents of idle customers | FSSAI and GST files of customers with no order since the date |
| Old log lines | sign-ins, app errors, views and exports |

**Nothing younger than one year can be deleted**, whatever the kind. The screen offers the latest date allowed.

1. Choose the kind and a date. Press **Count**. The screen says how many records are older.
2. Read the number. Press **Delete all N for good**, and confirm. If the number changed in between, it asks you
   to count again.
3. The change log gets one line (who, kind, date, how many), an alert is raised, and the daily summary counts it.

* **It cannot delete** orders, invoices, payments, stock, prices, customers or the change log. There is no option.
* **It cannot be undone** from the app. The nightly database backup keeps deleted rows for 30 days and the weekly
  files backup keeps files for 35 days (`Backups` below); after that they are gone.
* Document files are removed by the nightly file job (or at once if the worker is reachable). A customer who
  uploads the document again keeps the new file.
* The one-year floor follows the privacy rules' minimum for records and logs. It is not legal advice: how long the
  business *must* keep each kind is the lawyer's and the accountant's answer (`docs/data-protection.md`).

## Copies of your app (Settings → Security & privacy)
Nobody can be stopped from saving the public pages of a website. What you can know is whether a copy is being
used against your database. `docs/adr/0040` has the reasoning and the limits.

**Addresses the app is opened from.** The card lists every web address a browser loaded the app from, with first
and last time and a count. Yours are marked. A stranger's raises the alert *The app was opened from an address
that is not yours*.
* If the address is yours (a new domain, a new Cloudflare preview name): add it to **Your addresses**, one per
  line, without `https://`, then **Save addresses**. `*.example.com` covers every sub-address. Saving asks for
  the authenticator code.
* If it is not yours: somebody is serving a copy of your pages that talks to your database, most likely to
  collect passwords. Do not sign in on it. Tell customers the real address. Report the page to its host (the
  address shows who that is) and to Cloudflare or Google Safe Browsing as phishing. Then change the passwords of
  anyone who may have signed in there; Audit log → Sign-ins shows attempts and their network addresses.
* A copy that uses its own database never contacts yours and cannot be seen here.

**Tripwires.** A tripwire is a fake key that does nothing except email you when somebody tries to use it.
1. Open canarytokens.org (free). Create a token, for example *AWS keys*; give your email and a note such as
   "Fresh Supply database". It gives you a key.
2. Settings → Security & privacy → **Tripwires** → give it a name and paste the key → **Store tripwire**. Name it
   as you would a real key ("AWS backup key"). Do not put "tripwire", "decoy" or "fake" in the name: the name is
   stored next to the key, and a thief would read it.
3. If that email ever arrives, somebody has a copy of your database or a backup of it and is trying its keys:
   change every real password and key (`docs/runbook.md`, "When someone leaves" lists them), and find out which
   copy leaked.

The key is never shown again, to anyone. Removing one asks for the authenticator code and raises an alert.
**Never store a real key here.** Real keys live in Supabase Edge Function secrets.

**AI crawlers.** `robots.txt` turns away 214 named AI crawlers and assistants. New ones appear every few weeks:
run `npm run robots:update` now and then, check the summary it prints, and push. It is a request, not a lock;
blocking at the door is a Cloudflare setting once the domain's DNS is there (`docs/deployment.md`).

## Delivery photos: how long they are kept
Settings → Security & privacy → **Delivery photos**: the number of days (default 180, between 30 and 1095). A
proof-of-delivery photo is removed by itself once the order was delivered that long ago, is paid, and has no open
ticket or reported issue; an unpaid or disputed order keeps its photo until settled, three years at most. A loading
photo goes the same number of days after its trip closed. The trip screen then says when it was removed, and the
change log has the line. Nothing else is removed: documents, bills and product photos stay.

It runs at 03:07 India time and only when something is due. If it fails, the dashboard shows **A background job is
failing — Removing old photos and documents** with the reason, and the photo stays until the next night.

## Sign-ins, the wait after wrong passwords, and signed-in devices
* **Five wrong passwords** for one account from one network address make that address wait: one minute,
  then five, then fifteen. Another address — the real owner at home — is not affected, so a stranger
  cannot lock anyone out by failing on purpose. A successful sign-in clears it.
* **What this is not:** a lock inside Supabase. It is asked by our login pages. Someone guessing passwords
  with a script, not through the site, never asks it. Supabase's own rate limits apply there, and the
  feature that would let us refuse those attempts ourselves is on a paid plan. **Two-step login is what
  protects the super admin.** Confirm Supabase's limits once: dashboard → Authentication → Rate Limits.
* **Settings → Security & privacy → Signed-in devices** lists who is signed in, on what, from where. A
  super admin sees everyone and can **End session** (it asks for confirmation; with two-step set up, the
  database requires the code step). Anyone can see and end their *own* other devices from the **👤**
  button in the header. An ended session cannot renew itself; what that device already holds runs out
  within the hour.
* **The admin app signs itself out** after 30 minutes without a tap, a key or a scroll, and the login
  page says why. Working in one admin tab keeps the others alive. Change the time in `web/js/core/config.js`
  (`adminIdleMinutes`; 0 switches it off). Drivers and customers are not signed out.

## When someone leaves
1. **Team → their row → Inactive.** The database stops answering them at once, whatever they have open.
2. **Settings → Security & privacy → End session** on each of their devices.
3. If they were a **super admin**: change the password of any shared login they knew; in the Supabase
   dashboard remove them from the project's members if they were one; remove them as a collaborator on
   GitHub and from Cloudflare. If they knew the **backup passphrase**, change the `BACKUP_PASSPHRASE`
   secret — older backups stay readable with the old one, so keep it written down until they expire (30 days).
4. **Audit log → Changes**, filtered by them, for their last week. You are looking for exports of nothing
   (not logged) — so also ask yourself what they could see, and whether any customer needs telling.
5. Their name stays in the change log. That is deliberate: history must survive the account.

## The security policy in the browser (content security policy)
Every page is served with a policy (`web/_headers`) saying what the browser may load: this site's own
scripts, the Supabase project, and nothing else. An injected script does not run; a script that did get
in could not send data to another server.

* **If a screen misbehaves after a change:** Audit log → App errors → look for *Blocked by security
  policy*. It names what was refused.
* **The Knowledge Base** is the one page with an inline script; the policy allows it by its fingerprint.
  `npm run atlas` rewrites that fingerprint; `npm run atlas:check` fails if the two disagree.
* **Before switching on online payments**, add Razorpay's addresses to the policy — the note at the top
  of `web/_headers` lists them, and a test fails if you set a key without them.
* `npm start` sends the same policy, so you see a blocked screen on your own machine first.
* Never add `'unsafe-inline'` or `'unsafe-eval'` to `script-src` to "fix" something. A test refuses it.

## Your account, privacy requests and the notice
The **👤** button in every app's header opens *Your account*: signed-in devices, **Download my data**,
**Ask for a correction**, **Ask for my data to be deleted**, and (customers) whether they want offers.
A request deletes nothing by itself — it opens a ticket and raises an alert; a person decides.
The privacy notice people must accept is **off**; Settings → Security & privacy switches it on, and holds
the grievance contact shown in the website footer. What to do with a request, how long things are kept,
and the first 72 hours of a breach: `docs/data-protection.md`.

## Troubleshooting
| Symptom | Likely cause |
|---|---|
| Blank page, console says modules blocked | Opened via `file://`. Use `npm start`. |
| Price board shows "No cost on file" for everything | No receipts with a unit cost yet: type supplier quotes on the board, or receive stock with costs under Inventory. |
| Scheduled price did not go live | pg_cron is not enabled on the project (Database → Extensions); opening the price board applies anything due. |
| "You do not have permission to publish prices" | The team role lacks `pricing:approve`; tick it under Settings → Roles & permissions. |
| "Packed … is more than 10 % away from the ordered …" | The weighed quantity is outside the product's tolerance: raise it under Products → Edit, or split the difference with the customer. |
| Customer says the cart price differs from the catalogue | Both come from `my_price_list()`; reload the page — a price list changed while they were browsing. |
| Driver's screen asks for a delivery code and the customer does not have it | Every order gets a 6-digit code the moment it goes *Out for delivery*, however it got there (trip dispatch, the status button, or the driver starting it; migration 030). The customer sees it in their app: My orders → the order (card and detail). It is also sent by SMS once an SMS provider is set (Settings → Notifications). The driver's app never receives the code (migration 029): the driver types what the customer says, and cannot finish a delivery without it. If the customer cannot find it, staff with Orders: View open the order and press **Show delivery code** (recorded with their name, migration 039), then read it out to the customer, never to the driver. |
| A picker or dispatcher sees no drivers in the dropdown, or no dropdown | The role lacks **Fulfilment → Assign drivers** (Settings → Roles). The list no longer depends on the Team screen. |
| "Choose a team role" when turning a customer login into staff | On Team, pick *admin* in the App column, then a team role in the next column, then Save. |
| An invited person never gets the email, or typed the wrong address | Team → **Change email** (super admin) sets a working address without any email; then Customers → Access (customers) or a fresh invite. Gmail rejecting everything from the sending domain is a domain-reputation problem: see deployment.md, section 2. |
| "Orders for … are on hold" when ordering, or "… cannot go out: deliveries to … are on hold" when dispatching | A super admin put that location on a delivery hold. Customers → Account → the outlet → Change / release. |
| Knowledge Base says "not available" or "Sign in…" | The files under `/appatlas/` are served only to a signed-in role with Knowledge Base: View. Sign in again (the session expired) or ask a super admin for the tick. |
| Customers get no SMS / email about orders or dues | Nothing sends until an SMS / email provider is set **and** a scheduler calls `send-notifications` every 5 minutes (deployment.md, section 7). Settings → Notifications → Check queue shows both. |
| "Invalid login credentials" | Wrong password. |
| "Your email is not confirmed yet" | The confirmation email was not used: the customer resends it from that page, or staff open Customers → **Access** (confirm, link or temporary password). |
| Access says "The email service is rate-limited" | Supabase's built-in mailer allows a few emails an hour. Use Confirm email or Password link now; set up custom SMTP for good. |
| Reset link goes to the wrong place | Fix *Site URL / Redirect URLs* in Supabase. |
| User signs in but is bounced to login | Account deactivated (`is_active = false`). |
| Customer cannot order | Status is `pending`/`suspended`, no delivery address, **no warehouse** (pin code not served), below the minimum order with no delivery fee, **their sector is switched off** (Settings → Launch), or — pay later only — an overdue invoice / the credit limit (Payments). |
| Order fails with "Only 0 kg available" but you do not count stock | Stock mode is *Counted* (Settings → Launch). Switch to *Simple* to sell on the in-stock flag alone, or receive stock under Inventory. |
| A module is missing from the menu | Hidden by the launch mode (Settings → Launch) or not granted to the team role (Settings → Roles). |
| "Enter the UTR / transaction or cheque number" | UPI, bank transfer and cheque receipts need a reference; cash and other do not. |
| A COD order shows unpaid after delivery | Its cash receipt was voided; record the cash under Payments → Record receipt (tick the invoice), or apply credit on account. |
| Cannot approve a customer | They have no warehouse yet: set one under Customers → Terms. |
| Team member sees "No access" | Their team role lacks `view` on that module (Settings → Roles), or the rows are outside their city / warehouse scope. |
| "Choose a warehouse" when receiving stock | The person has no warehouse scope and the city has no default warehouse; pick one in the GRN form or mark a warehouse default. |
| Buying list suggests 0 for everything | Stock already covers tomorrow's orders (orders reserve stock when placed) and no alert levels are set. Set a low-stock alert level per product (Products → Edit) or raise *Days of cover*. |
| "Another supplier is already preferred for that product" | Only one supplier can be preferred per product; untick it on the other supplier's rate card first. |
| "Purchase order is not a draft" | Only drafts can be edited; cancel it (nothing received) or close it short and raise a new one. |
| "A rejected quantity needs a reason" | Type why in the *Reject reason* box on that line (bruised, short, wrong grade). |
| Messages stay *queued* and never move | The scheduler is not calling `send-notifications` (check cron-job.org / the secret), or press **Send now**. |
| Messages are *skipped* with "SMS_PROVIDER is not set" | No provider configured yet: `docs/deployment.md` §7. Retry them once it is. |
| Messages *failed* with "401" or "invalid key" | The provider secret is wrong or expired; fix the Edge Function secret and Retry. |
| SMS *sent* but the customer did not get it | httpSMS: the phone is offline / out of credit / hit the carrier's daily cap — open the httpSMS app on the phone. MSG91: DLT template mismatch. |
| A customer got no "order placed" text | Their phone number is missing or not 10 digits (Customers), the master switch is off, or the template's SMS is unticked. |
| Website FAQ shows the old built-in questions | No published article with audience *Everyone (website FAQ + apps)* yet. |
| Driver's map opens a search, not a pin | The customer has not set a map pin (Account → Use my location); the address is used instead. |
| "Choose a range of at most a year" | Reports cover up to 370 days per query; split the range. |
| Reports menu missing | The team role lacks `reports:view` (Settings → Roles & permissions). |
| Document upload says "Please choose a PDF, JPG, PNG or WebP file" | Other types (Word, HEIC) are not accepted; ask for a photo or PDF. |
| A new website page shows "Page not found" | It is unpublished, or the slug in the address differs from the one saved (lower-case letters, digits and dashes only). |
| "This order is waiting for the customer's approval" | Approval before dispatch is on for that account and an outlet manager placed it; the customer's owner / approver must approve it in their app (Approvals). You can still cancel it. |
| A member says they see no orders / cannot order for an outlet | They are an outlet manager scoped to another outlet: the owner changes the outlet under Account → Team (or staff under Customers → Account). |
| "Only the account owner can change the business details" | A member tried to edit the account; only the owner (sign-up login) can. |
| "A mandi purchase needs the bill amount" | Type the total on the bill; the *Paid in cash* tick and the photo are how finance reconciles it later. |
| Dispatch fails | No driver assigned to the order. |
| Everything fails after weeks idle | Free project paused — resume it in the dashboard. |
| "Too many wrong passwords. Try again in N minutes" | Five wrong passwords from this network address. Wait, or use *Forgot password*; a super admin can set a new password under Team. |
| "You were signed out after 30 minutes without activity" | The admin app signs out when left idle. Sign in again; change `adminIdleMinutes` in `config.js` if 30 is wrong for you. |
| "This order was changed after you opened it" | Someone else changed the order while the edit box was open. Close it, open the order again, make the change on the latest version. |
| "Order … was already placed" | *Place order* was sent twice (a double tap, or a retry after a lost connection). There is one order, not two. |
| "This file is named as a picture but its contents are something else" | The file is not really a JPG/PNG/WebP/PDF — often a HEIC photo renamed by hand. Export it as JPG and upload that. |
| A screen is blank or half-drawn after a deploy | Audit log → App errors. *Blocked by security policy* means the page needs something `web/_headers` does not allow. |
| Audit log → Alerts / Sign-ins / App errors say "Not available yet" | Migration 033 has not been applied to the live database. |
| The driver sees no Call or WhatsApp button | The order is not *Out for delivery* yet. Start the delivery (or dispatch the trip) first. |
| "Too many numbers opened in the last hour. Call the office." | A driver opened 60 customer numbers in an hour. The office can read the number from the order. |
| "Deleting old records needs two-step login" | The delete tool works only in a session that entered the authenticator code. Set two-step up (Settings → Company), sign out, sign in with the code. |
| "Choose … or earlier: these records are kept for at least 365 days" | Nothing younger than a year can be deleted. Pick the date shown or an earlier one. |
| "The number has changed since you counted" | Records crossed the date, or were added, between Count and Delete. Count again. |
| Security screen: "…needs a database update (migration 041 / 042) that has not been applied yet" | The pages are newer than the database. Apply the migrations; nothing else is affected meanwhile. |
| A website page shows as one block with `\n` in it | See "Website pages" above. |
| The Knowledge Base opens blank | The viewer's script no longer matches the fingerprint in `web/_headers`: `npm run atlas`, copy `appatlas/out/index.html` and `knowledge-graph.json` into `docs/appatlas/out/`, push. |

---

## Two-step login (migration 031)

A 6-digit code from an authenticator app, asked for after the password. Free: Supabase Auth provides it
on every plan, and the code is generated on the phone itself, so there is no SMS and nothing to deliver.

### Setting it up
Settings → Two-step login → **Set up two-step login** → scan the QR code with Google Authenticator,
Microsoft Authenticator, Authy, 1Password or the iPhone Passwords app → type the 6-digit code once.
**Scan the same QR on a second phone at this point.** That spare is the quickest way back in if the first
phone is lost, and it costs nothing to set up.

### What it guards
Setting another person's password · changing another person's email · inviting or creating a staff login ·
placing or lifting a delivery hold · changing what a role may do · adding or removing a role ·
`reset_test_data` · the two-step and test-mode switches · removing the authenticator itself.

Three actions are stricter and need an account that **has** two-step login and entered the code: deleting old
records, removing a tripwire, and removing someone else's two-step login.

Everything else is untouched: orders, picking, dispatch, delivery, payments, products, prices, stock,
purchase orders, customers, reports and invoices all work exactly as before, for every role.

### Who it applies to
Nobody by default. The gate passes for any account that has not set up an authenticator, which is why
shipping it locks nobody out. It starts applying to an account the moment that account enrols. Once the
super admin has enrolled, tick **Require two-step for every super admin** to make it compulsory — then a
super admin with no authenticator is refused those actions outright.

### A code that is not accepted
Almost always the phone's clock. Turn on automatic date and time on the phone and try the next code.
Type the six digits with no spaces.

### A lost authenticator (the recovery route)
1. **Try the spare phone first.**
2. **Ask the other super admin** (migration 043). They open Team → the person's row → **Remove two-step** and
   confirm. It works only if the helper has two-step login themselves and signed in with their code; the database
   refuses a password alone. Do it only when asked in person, or on a call that you made: a message asking for it
   is what a thief would send.
   * If the phone may be in someone else's hands, press **Set password** on the same row first and tell the
     person the new one by voice. A phone often has the password saved, and after the removal the password alone
     opens the account.
   * The person is signed out on every device. What a device already holds runs out within the hour.
   * It is written to the change log with both names and raises a serious alert. Five an hour at most.
3. **Otherwise, the Supabase dashboard** → Authentication → Users → the person → remove the multi-factor
   authentication factor. This is the only route when the helper has no two-step login, or when both phones are
   lost. The dashboard login is itself protected by two-factor, which is why that protection matters.
4. The person signs in with their password alone and sets two-step login up again from Settings, the same day.

A super admin without two-step login can rescue nobody. With two super admins, both must have it set up for
either to help the other.

There are no printed recovery codes. That is deliberate: a recovery code is a way past the second step
using only something typed, which is the hole the second step exists to close. The decision is recorded
in `docs/adr/0029-two-step-login.md`.

### Test mode
`reset_test_data` erases every order, payment and stock movement. It now runs only while **test mode** is
on (Settings → Danger zone) and only for a super admin who has entered their code. Switch test mode off
before real customers; the database then refuses the reset itself, not just the screen.

## The standing checks

Run before every push, or any time you want reassurance:

    npm run check:all        # everything below, in order
    npm test                 # 313 tests: every screen, every page, the security policy, the fake backend
    npm run atlas:check      # the Knowledge Base matches the code, and the policy allows its script
    npm run check:security   # row security, privileged functions, snapshot freshness, personal data
    npm run check:deps       # known vulnerabilities in dependencies
    npm run check:vendor     # (on its own) is the shipped Supabase client a version with a known hole?

GitHub runs all of them on every push to `preview` and `main`. A red tick there means one of these failed;
open the run to see which rule, and the message names the fix.

`check:security` is **red on purpose** whenever a migration is in the repository but not in the live
database: screens that expect it would be describing a database that is not there yet.

### The security scan (`.github/workflows/security-scan.yml`)
Runs on every push, every Monday, and by hand (Actions → Security scan → Run workflow).

| Job | Question it answers | If it finds something |
|---|---|---|
| Secrets (Gitleaks) | Has a key or password ever been committed, in any commit? | **Fails.** Rotate that key first — it is already public if the repository was. Removing it from history comes second |
| Code (Semgrep) | Patterns that are usually vulnerabilities | Reports only. Read the run's summary. Findings about `innerHTML` are mostly the escaping template helper |
| Vendor (OSV) | Is the Supabase client shipped to browsers a version with a published vulnerability? | **Fails.** Upgrade it: `web/vendor/README.md` |
| Live site (ZAP baseline) | What can a visitor learn just by browsing? | Reports only. Waits until the repository is private |

None of these attacks the site. Nothing here is a penetration test; that belongs on a copy of the
system, run by someone accountable for the result.

### The safeguards, checked by the database (`security_guard()`)
The database can list every rule it relies on that is *not* in place. It is asked in three places: the
dashboard's **Needs a look**, the test suite, and nightly by GitHub (the `guard` job in the backup
workflow, once the repository is private and the database secret is set). To ask it yourself, in the
Supabase SQL editor: `select * from public.security_guard();` — no rows means everything is in place.
**Adding a table?** Give it row security, a policy and a change-log trigger, or add its name to one of
the lists at the top of that function, in the same migration, with the reason. Otherwise the tests fail.

---

## Backups

A backup runs every night at 01:12 IST (GitHub → Actions → **Nightly backup**), and can be run by hand
from that page at any time. Each one is encrypted, then restored into a throwaway database and its rows
counted — so a backup that would not come back fails loudly instead of sitting there looking fine.

**While the repository is public, the backup skips itself** and says so in the run summary. Files produced
by a build in a public repository can be downloaded by anyone, and your customers' details must not be
among them. Make the repository private and the next run backs up normally; there is no switch to set.

### Setting it up (once)
Two secrets, under **Settings → Secrets and variables → Actions → New repository secret**:

| Secret | Where it comes from |
|---|---|
| `SUPABASE_DB_URL` | Supabase → Project Settings → Database → Connection string → URI. **Use the Session pooler one**, not the direct host: GitHub's machines have no IPv6 and the direct host is IPv6-only |
| `BACKUP_PASSPHRASE` | A long random passphrase you make up (20 characters minimum; the workflow refuses anything shorter) |

Keep the passphrase where you keep your recovery codes — on paper, or somewhere that is not only the
phone you might lose. **If it is lost, the backups cannot be opened by anyone, including me.**

Giving GitHub the database address means someone who takes over your GitHub account could reach the
database. That is why branch protection and two-factor on GitHub matter, and why the dump is encrypted
with a passphrase GitHub never sees.

### Restoring from a backup
1. GitHub → Actions → Nightly backup → the run you want → **Artifacts** → download, and unzip.
2. Decrypt it (you will be asked for the passphrase):

```
openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 \
  -in fresh-supply-YYYY-MM-DD.dump.enc -out fresh-supply.dump
```

3. Restore into a database. Into a fresh local PostgreSQL 17 to inspect it:

```
createdb fresh_supply_restored
pg_restore --no-owner -d fresh_supply_restored fresh-supply.dump
```

   Into a Supabase project, use that project's Session pooler URI in place of `-d`:

```
pg_restore --no-owner -d "postgresql://...pooler..." fresh-supply.dump
```

4. Check it is all there:

```
psql -d fresh_supply_restored -c "select count(*) from public.products"
psql -d fresh_supply_restored -c "select count(*) from public.orders"
```

The client must be PostgreSQL **17** or newer — the live database is 17.11 and an older `pg_dump` or
`pg_restore` refuses to work with it.

**Do this by hand once**, even though the workflow verifies every night. The point is that *you* have
done it, on your own machine, before the day you need it.

### What the backup does not cover
The dump holds the database: every table, function, policy and row, including logins. It does not hold
the website files (those are in GitHub), the Edge Functions (also in GitHub, under
`supabase/functions/`), or anything stored in Supabase Storage — product photos, delivery photos,
customer documents. Storage is not yet backed up; it is on the list.

## Backup of uploaded files (weekly)
The nightly backup holds the database. Photos and documents are files, and are backed up separately, every Monday
at 01:42 India time, by `.github/workflows/files-backup.yml`: every file in every storage bucket is copied out,
bundled, encrypted with `BACKUP_PASSPHRASE`, kept for 35 days (five copies), then opened again and checked file by
file. Like the database backup it does nothing while the repository is public.

### Setting it up (once)
1. Supabase → Project Settings → API keys → **Create new secret key**, name it `files-backup`. Copy it once.
2. GitHub → the repository → Settings → Secrets and variables → Actions → New repository secret:
   `SUPABASE_SERVICE_KEY` = that key. (`BACKUP_PASSPHRASE` is already there from the database backup.)
   The key can read and write every file. It belongs in that one box: never in a chat, an email or the repository.
3. Actions → **Weekly files backup** → Run workflow. The run's summary says how many files and bytes.

### Restoring uploaded files
1. Actions → the run you want → Artifacts → download `files-backup-<date>`, unzip it.
2. Decrypt and unpack (Git Bash, macOS or Linux; it asks for the passphrase):
   `openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -in fresh-supply-files-<date>.tar.enc | tar -xf -`
3. Check the copy, with no network involved: `node scripts/storage-files.js verify files`
4. Put the files back. Set the two values for this one terminal window only, then name the project you mean:
   `SUPABASE_URL=https://<ref>.supabase.co SUPABASE_SERVICE_KEY=<secret key> node scripts/storage-files.js restore files --confirm <ref>.supabase.co`
   Every file returns to the bucket and path it came from, replacing what is there. Without `--confirm` and the
   exact host, nothing is uploaded.
5. Close that terminal. If the key was typed anywhere it could be read later, revoke it in Supabase and make a new one.

A photo removed under the keep-period (above) is still in the weekly copies until they expire, five weeks at most.
That is what a backup is; it is said in `docs/data-protection.md`.

### When the file backup grows
A free private repository has 500 MB for all stored artifacts, database backups included. The weekly run warns once
one bundle passes 80 MB. Then either shorten `retention-days` in the workflow, or send the bundle somewhere roomier
instead (any storage you control; the bundle is encrypted before it leaves the runner). Ask before changing it.

## The staging copy
A second copy of the app with test data only, for trying a change before it reaches the real one:
`docs/staging.md`. Its address begins with `staging.`, every page wears an orange strip saying so, and it cannot
talk to the production database.

