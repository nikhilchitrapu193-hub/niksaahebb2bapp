# Deployment

The app is a folder of static files (`web/`). There is nothing to build.

## 1. Database (once)
Migrations are already applied to the project named in `web/js/core/config.js`. For a new project,
run the files in `supabase/migrations/` in order in the Supabase SQL editor, then `supabase/seed.sql`,
and put the new project URL and publishable key into `config.js`.

### Applying migrations
Each migration is one file, applied once, never edited afterwards (AGENTS.md rule 4). Two ways:
* **Supabase SQL editor** — paste the file, run it. Works for every migration. The editor warns before a
  statement that changes or removes rows without a WHERE; the migrations only ever do that inside a
  function with a WHERE, so answer *Run* when it asks.
* **Supabase MCP tool** (`apply_migration`, used by the coding agent) — also records the migration in the
  project's history, but it refuses any migration whose text contains a `DROP` or a row-removal
  statement, even inside a function body. Migrations 001–010 were applied this way; **011 (`procurement`), 012 (`fulfilment`), 013 (`orders_plus`)
  and 014 (`launch_control`) contain such a statement inside a function and must be applied from the SQL editor** (013's `edit_order`
  and 014's replacement of `rebuild_order_lines` clear an order's lines with a DELETE). 015 (`payments_credit`) has none.
  Do not rewrite a migration to disguise the statement from the tool.

## 2. Supabase settings
* **Authentication → URL configuration:** set *Site URL* to your live address and add it plus
  `http://localhost:3000/**` to *Redirect URLs* (needed for password-reset links).
* **Authentication → Providers → Email:** decide whether to keep *Confirm email* on. Every customer is approved by a
  person before they can order, so switching it **off** removes the step that most often strands a new customer (the
  built-in mailer is slow, rate-limited and lands in spam). If you keep it on, set up SMTP (next point). Either way the
  app has backups: customers can resend the email; staff can confirm, send a link or set a password from Customers →
  Access (migration 016, `docs/runbook.md`).
* **Authentication → SMTP settings (recommended before launch):** the built-in sender
  (`noreply@mail.app.supabase.io`) is for testing only — a few emails an hour, often filtered. Create a free account at
  Resend (3,000 emails / month) or Brevo (300 / day), verify your sending domain or address, and enter host, port,
  user, password and sender name here. Confirmation, password-reset and staff-invite emails then arrive reliably.
* **Email limits and Gmail (14 Dec 2026).** The built-in sender is fixed at 2 emails an hour for the whole project and
  cannot be raised. With custom SMTP the limit starts at 30 an hour; raise it under Authentication → Rate Limits. A
  custom sender only helps if receivers trust its domain: mail sent as `@freshsupply.dpdns.org` (a free shared domain)
  was rejected by Gmail as unsolicited (550 5.7.1), and its DKIM records were saved with the domain appended to the
  target (corrected since: the records at DigitalPlat now end in `dkim.brevo.com.`). Add an SPF record too
  (`TXT @ "v=spf1 include:spf.brevo.com ~all"`), then test with a non-Gmail address and read *Authentication-Results*
  in the received message: `dkim=pass` and `dmarc=pass` are needed. If Gmail still refuses with all three passing, the
  shared free domain's reputation is the cause and only a domain you own fixes it. Until then, do not depend on email:
  switch *Confirm email* off, and use Team → Set password / Change email / add staff with a password, Customers → Access (confirm / password link / temporary
  password) and WhatsApp to hand over links.
* Free-tier note: projects pause after a week of inactivity. Keep it active or upgrade before launch.

## 3. Host the files (all free)
Upload the contents of `web/` to any static host: Cloudflare Pages, Netlify, GitHub Pages, Vercel.
Set the publish directory to `web` and leave the build command empty.

### Knowledge Base files are private (14 Dec 2026)
`functions/appatlas/_middleware.js` is a Cloudflare Pages Function: every request under `/appatlas/` must carry a
Supabase session token whose role has Knowledge Base: View, checked by the database. For it to run, the Pages project's
**root directory must be `/`** (the repository root, so Cloudflare finds `functions/`), with build output `dist`. Check
after each deploy: open `https://<site>/appatlas/out/knowledge-graph.json` in a private window; it must answer
`401 Sign in…`, not JSON. Other static hosts ignore the `functions/` folder: on those, do not publish `appatlas/out/`.
Make the GitHub repository private too (Settings → General → Danger zone → Change visibility); the Cloudflare
connection keeps working.

### Domain and DNS
The site uses `www.freshsupply.dpdns.org` by CNAME at DigitalPlat. To use the root address, Cloudflare security rules
and Cloudflare-managed records, move the domain's DNS to Cloudflare: add the domain as a site in Cloudflare, then in
DigitalPlat → DNS → *Use other nameservers* enter the two nameservers Cloudflare gives you (re-create the records
there first: the `www` CNAME, the two Brevo DKIM CNAMEs, the `_dmarc` and `brevo-code` TXT records).

## 4. First admin
Follow [runbook.md](runbook.md#bootstrap-the-first-admin).

## 5. Launch switches
Settings → Launch decides who can order and how much of the app the team sees (`docs/modules/launch-control.md`).
For the first launch: army cantonments on, the other sectors off, pricing **Simple**, stock **Simple**.

## 6. Online payments (optional, Razorpay)
Create keys and a webhook in the Razorpay dashboard, set the secrets `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`,
`RAZORPAY_WEBHOOK_SECRET` under Edge Functions, deploy `razorpay-order` and `razorpay-webhook` (the webhook with
`--no-verify-jwt`), then put the key id into `config.js` → `razorpayKeyId`. Steps in `docs/modules/payments.md`. Until
then the customer app shows no "Pay online" button and receipts are recorded by staff.

## 7. Customer messages: SMS and email (optional, recommended before launch)
Messages are queued by the database and sent by the `send-notifications` Edge Function (`docs/modules/notifications.md`).
1. **Deploy the function:** `supabase functions deploy send-notifications` (or the dashboard). It is safe to deploy with
   no provider: messages are logged as *skipped* until step 2.
2. **Choose providers and set the secrets** (Project → Edge Functions → Secrets):
   * SMS, free: an Android phone with a company SIM running **httpSMS** (https://httpsms.com — the app on the phone plus
     an API key from their dashboard; or self-host the gateway, https://github.com/NdoleStudio/httpsms).
     `SMS_PROVIDER=httpsms`, `HTTPSMS_API_KEY=…`, `HTTPSMS_FROM=+91XXXXXXXXXX` (the phone's own number); self-hosted:
     also `HTTPSMS_BASE_URL=https://your-host`.
   * SMS, scale: `SMS_PROVIDER=msg91`, `MSG91_AUTH_KEY`, `MSG91_SENDER` (DLT sender id), `MSG91_TEMPLATE_ID` (a DLT
     template with one `##message##` variable).
   * Email: `EMAIL_PROVIDER=resend` + `RESEND_API_KEY`, or `EMAIL_PROVIDER=brevo` + `BREVO_API_KEY`; both need
     `EMAIL_FROM="Fresh Supply <orders@yourdomain.in>"` on a verified domain.
3. **The scheduler** (migration 037): the database calls the function itself, so no outside cron service is needed.
   Run once per project, in the SQL editor, with the two public values from `web/js/core/config.js`:
   `select public.configure_scheduler('https://<project-ref>.supabase.co', '<publishable key>');`
   It answers *Scheduler configured.* The database makes its own secret and keeps it in Vault; nobody types one.
   Then choose what runs on the five-minute tick:
   * Settings → Security & privacy → **Email security alerts to super admins** — alert emails only;
   * Settings → Notifications → Message log → **Send automatically every five minutes** — everything: queued
     customer messages, payment reminders, standing orders. Off, they wait for **Send now**.
   (An outside scheduler still works: set `CRON_SECRET` and POST with `x-cron-secret`, as before.)
4. **Check:** Settings → Notifications → **Check queue** shows the providers the function sees; **Send now** runs it;
   the Message log shows the result per message.
5. **Support channels:** Settings → Notifications → Support channels — phone, WhatsApp, email, company name.

### Email for alerts and customer messages (free, about ten minutes)
Security alert emails (Settings → Security & privacy) and customer emails go through the same email service. Until
one is connected every email is logged as *skipped*, and the Security screen says so.

1. Create a free account with **Brevo** (300 emails a day) or **Resend** (100 a day). No card is needed for either.
2. Tell the service who the emails come from: add and confirm a sender address, and authenticate the domain if it
   asks (it gives you DNS records to add where the domain's DNS is managed). Until the business has its own domain,
   use an address you really read; never an invented one.
3. Create an API key there. Paste it **only** into Supabase → Edge Functions → Secrets, never into a chat, an email or
   this repository: `EMAIL_PROVIDER=brevo` and `BREVO_API_KEY=…` (or `resend` and `RESEND_API_KEY=…`), and
   `EMAIL_FROM="Fresh Supply <the address from step 2>"`.
4. Settings → Security & privacy → **Send me a test email**. It says *sent*, or shows the service's own reason.
5. **Before step 3**, look at Settings → Notifications → Templates: from the moment an email service is connected,
   customer emails that are switched on there go out too whenever "Send now" is pressed or automatic sending is on.

Supabase Auth's own emails (confirmation, reset, invite) are separate: Authentication → SMTP settings, with the same
Resend / Brevo SMTP credentials (section 2).

## 8. Search engines (optional)
Edit `web/robots.txt` and `web/sitemap.xml`: replace `YOUR-DOMAIN` with the site's address. Set the home page title and
description under Admin → Settings → Website. Submit the sitemap once in Google Search Console.

## Before real customers
* Replace the sample prices (Admin → Products) with your real ones.
* Configure a custom SMTP sender in Supabase (section 2) — or switch *Confirm email* off.
* Edge Functions deployed: `invite-staff`, `customer-access`, `send-notifications`, `customer-users`, `user-login` (change a login's email or set its password, super admin) (the last three are live on the project already), and when you have Razorpay keys, `razorpay-order` / `razorpay-webhook`.
* A scheduler calling `send-notifications` every 5 minutes (section 7) and at least the SMS provider set, so customers hear about their orders.
* Review Supabase **Advisors**; the `SECURITY DEFINER` warnings are intentional ([ADR 0002](adr/0002-no-custom-api-server.md)).
* Do a full manual pass in a real browser (register → approve → order → assign → dispatch → deliver).
