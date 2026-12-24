# Data protection — what Fresh Supply holds, how long, and what to do if it leaks

**Written 23 December 2026. This is a working document for the business, not legal advice.**
It records what the software does, proposes what is still a decision, and marks plainly which parts need
a lawyer or your CA. The law referred to is India's Digital Personal Data Protection Act 2023 and the
DPDP Rules 2025 (notified 13 November 2025; the main duties on a business apply from May 2027).

Fresh Supply sells to businesses, but it holds personal data of *people*: the contact person at each
customer, your staff, your drivers. That is what this is about.

---

## 1. What is held, and where

| What | Whose | Where it sits | Who can see it |
|---|---|---|---|
| Name, phone, email, role | Customers' contact people, staff, drivers | Supabase (Mumbai): `profiles`, Supabase Auth | The person; staff with Customers or Team permission |
| Business name, address, pin code, map pin, GSTIN, FSSAI no. | Customer businesses (a sole proprietor's are personal data) | `restaurants`, `outlets` | The customer; staff in that city |
| FSSAI and GST certificates (PDF or photo) | Customers | Storage bucket `customer-documents` (private) | The customer; staff, through links that expire |
| Orders, invoices, payments, statements | Customers | `orders`, `order_items`, `payments`, … | The customer; staff by permission |
| Delivery address, contact phone on each order | Customers | `orders` | The customer; staff; the driver for that delivery, who gets the number one order at a time while it is out for delivery, each time recorded (migration 039) |
| Proof-of-delivery photo, loading photo | May show people or premises | Buckets `delivery-pod`, `trip-photos` (private) | Staff; the driver who took it |
| Support tickets and messages | Customers, staff | `support_tickets`, `ticket_messages` | The customer; support staff |
| Sign-in attempts: email, time, network address, which app | Everyone who signs in | `login_attempts` | Staff with Audit permission |
| Signed-in devices: browser, network address | Everyone signed in | Supabase Auth (`auth.sessions`) | The person; super admins |
| Browser fault reports: message, page, browser, network address | Whoever was using the page | `client_errors` | Staff with Audit permission |
| Which screens, records and files staff opened, and what they exported or printed; with the network address | Staff of the admin app | `access_log` (migration 036) | Staff with Audit permission |
| Each delivery code looked up by office staff, and each customer number opened by a driver, with the order number | Staff, drivers | `access_log` (migration 039) | Staff with Audit permission |
| The web addresses the app was opened from; for an address that is not the business's, also the visitor's network address | Whoever opened it | `site_addresses` (migration 041) | Staff with Audit permission |
| Security alert emails and the daily summary: titles, times and counts only, no names or amounts | Super admins | `notifications`, and the email service's own logs | Staff with Settings permission |
| Who changed what, with their name and role at the time | Staff, customers | `audit_log` (cannot be edited or deleted) | Staff with Audit permission |
| Notice accepted / offers yes-or-no, with time and address | Everyone | `consents` | The person; staff with Audit permission |
| Messages queued to customers (phone, email, text) | Customers | `notifications` | Staff with Notifications permission |

**Others who process it for you** (your "data processors"):

| Who | What they hold | Where |
|---|---|---|
| Supabase | The database, logins, uploaded files | Mumbai (ap-south-1) |
| Cloudflare | Serves the website; sees each visitor's network address. Stores no customer records | Worldwide |
| GitHub | The code. **And, once backups are on, an encrypted copy of the whole database** | USA |
| Brevo | Email addresses and message text of emails you send | EU |
| Google (Gmail) | Whatever arrives at your support inbox | Worldwide |

Not held anywhere: card numbers or bank details (online payment is off; when on, Razorpay holds them),
passwords (Supabase stores only a one-way hash), delivery codes in the change log (stripped by design).

> **For the lawyer:** the encrypted backup leaves India (GitHub). The DPDP Act allows transfer abroad
> except to countries the government restricts; confirm that is still the position and whether your
> privacy policy needs to say so.

---

## 2. How long things are kept

**Enforced by the software today** (`tidy_housekeeping()`, every night at 02:53):

| What | Kept | Why |
|---|---|---|
| Rate-limit counters | 1 day | They look back one hour. Everything they count is also in the rows below |
| Order submission keys | 7 days | Only stop a double tap; the order itself stays |
| Sign-in history | 400 days | An access log. The DPDP Rules ask for logs to be kept **at least one year** |
| Browser fault reports | 400 days | The same |
| The record of views and exports | 400 days | The access log that rule 6(1)(c) of the DPDP Rules asks for; kept a year under rules 6(1)(e) and 8(3) |
| Which alerts were emailed | 400 days | A log |
| Addresses the app was opened from | 400 days after last seen | A log |
| An order on a driver's screen | Until 24 hours after delivery | The driver's job is done (migration 039) |
| Delivery and loading photos | **180 days after delivery by default** (Settings → Security & privacy; 30 to 1095), once the order is paid and nothing about it is in dispute; three years at most whatever its state | Their purpose is settling "was it delivered". Migration 038, `docs/adr/0036` |
| Encrypted copies of uploaded files | 35 days each (five weekly copies) | A removed photo therefore survives in a backup for at most five weeks |
| Encrypted backups | 30 days each | A rolling month to restore from |

**Never deleted by the software by itself:** orders, invoices, payments, credit and debit notes, the change log,
consent records, support tickets, customer documents, purchase bills, product photos, queued messages.

**Deleted only when a super admin decides** (Settings → Security & privacy → *Delete old records*, migration 040,
`docs/adr/0039`): closed support tickets, messages already sent, the documents of customers who stopped ordering,
and log lines. The tool refuses anything younger than **one year**, which is the floor in the last paragraph of
this section, and cannot touch orders, money or the change log at all. It needs two-step login, counts before it
deletes, and leaves one line in the change log each time. A ticket's subject line is no longer copied into the
change log, so deleting a ticket removes the customer's words everywhere but the backups.

**A proposal for the rest — each line is a decision for you, with advice:**

| What | Proposed | The question to ask |
|---|---|---|
| Invoices, payments, GST records | 8 years | Your CA. GST law (CGST Act s.36) asks for 72 months from the annual return's due date; a company's books must be kept 8 financial years (Companies Act s.128). Eight covers both |
| Orders and their lines | Same as invoices | They are the invoice's working papers |
| Change log | Indefinitely | It is small. It is also personal data (names). Lawyer: is "indefinitely" defensible? |
| Delivery and loading photos | **Built (migration 038): 180 days by default, your choice of 30 to 1095** | Is 180 days right for your disputes? A lawyer may prefer the full limitation period for unpaid orders; the software already keeps an unpaid or disputed order's photo up to three years |
| Customer documents (FSSAI, GST certificates) | While the account is open, plus 1 year. *The delete tool can do this by hand today* | Lawyer / CA |
| Support tickets | 3 years. *The delete tool allows from 1 year; wait for the answer before using it at less than 3* | Limitation period for a contract claim — lawyer |
| Queued and sent messages | 1 year. *The delete tool can do this by hand today* | They are logs of processing |
| An account that asks to be deleted | Name, phone, email erased; invoices kept with the business name | Lawyer: what must survive for tax, and how to word the reply |

The DPDP Rules' one-year floor for "personal data, associated traffic data and logs" (rule 8(3)) means
nothing in the tables above should be shorter than a year, even where you would like it to be.

---

## 3. What a person can do, and what happens

From the **👤 button** in the header of all three apps:

| They ask | What the software does | What a person has to do |
|---|---|---|
| "Give me a copy" | Downloads a file with their account, business, orders, payments, tickets, consents and sign-ins. Logged | Nothing |
| "This is wrong" | Customers: opens a high-priority support ticket. Everyone: an alert on the dashboard, an entry in the change log | Fix it (Customers / Team screens), reply on the ticket |
| "Delete my data" | The same as above. **Nothing is deleted** | Decide what can go and what tax law makes you keep; do it; reply. Write down what you did |
| "Stop sending me offers" | Recorded at once, with the time | Nothing. (Nothing sends offers today) |
| "Sign my other devices out" | Done at once | Nothing |

More than three requests a day from one person are refused, so the form cannot be used to flood you.

**Not built:** a button that erases an account. Erasing correctly means knowing which invoices must
survive; that is a judgement, and a wrong automatic deletion cannot be undone. The delete tool (section 2)
removes old tickets, messages, documents and logs across all customers by age; it does not erase a person.

---

## 4. If personal data leaks — the first 72 hours

A "breach" is not only a hacker. It is also: a laptop with a signed-in admin session stolen; a staff
member exporting the customer list and leaving; the backup passphrase and a backup file both exposed;
an email with customers' details sent to the wrong person; an email from canarytokens.org saying a tripwire
key was tried (somebody holds a copy of the database or a backup and is testing the keys in it); the alert
*The app was opened from an address that is not yours* for an address nobody here recognises.

**Who decides:** Nikhil. If unreachable: Saaheb. (Change these names when the people change.)

### Hour 0 — stop it getting worse
1. **Sign everyone out:** Settings → Security & privacy → end the sessions you do not recognise; or, for
   everything at once, Supabase dashboard → Authentication → Users → sign the user out.
2. **Change what was exposed:** that person's password (Team → Set password). If the *service key* may be
   exposed: Supabase → Settings → API → roll the key, then update the Edge Function secrets.
3. **Hold the evidence.** Do not delete anything. Export Audit log → Changes and → Sign-ins as CSV now.
4. If the site itself is serving something it should not: Cloudflare Pages → Deployments → roll back to
   the last good one.

### Hours 0–6 — find out what happened
* Audit log → **Alerts**: what fired, and when it started.
* Audit log → **Sign-ins**: which account, from which network address, how many failures first.
* Audit log → **Changes**, filtered by that person: what they changed.
* Settings → Security & privacy: which devices are still signed in.
* What cannot be seen: what somebody *looked at* without changing it. Assume they saw everything that
  account's role can see. (Viewing is not logged; that is a known gap.)

> **For the lawyer, before you ever need it:** CERT-In's directions (April 2022) require certain cyber
> incidents to be reported to CERT-In within **6 hours** of noticing them. Find out now whether that
> applies to you, and what the report needs to contain.

### Within 72 hours — tell the people the law says to tell
From May 2027 the DPDP Rules (rule 7) require, for a personal data breach:
1. **The Data Protection Board:** a first notice *without delay* — what happened, its extent, when, where,
   the likely impact — and a detailed report **within 72 hours** of becoming aware: the cause, the
   measures taken, who has been informed.
2. **Each affected person:** *without delay*, in plain language — what happened, what it means for them,
   what you have done, what they should do, and who to contact.

Have the wording drafted **before** an incident. A template, to be checked by your lawyer:

> We are writing to tell you about a security incident at Fresh Supply. On [date] we found that [what
> happened, in one sentence]. The information involved was [name, phone number, business address, order
> history — list exactly]. It did not include [passwords / payment details — only if true].
> We have [what you did]. We recommend that you [change your password / watch for calls claiming to be
> from us]. If you have questions, contact [grievance officer's name], [email], [phone].

### Afterwards
Write one page: what happened, how it was found, how long it took, what changes. Put it in `docs/`.

---

## 5. Before real customers — the list that is not software

- [ ] **A lawyer reads the privacy policy and terms** now published on the site (Settings → Website).
      They were written as drafts. They must now also say: sign-in attempts and network addresses are
      recorded; browser faults are reported; logs are kept a year; backups are held encrypted outside India.
- [ ] **A named grievance officer**, with an email and a phone that are answered. Settings → Security &
      privacy. The site shows it once filled in.
- [ ] **Only then:** switch on "Ask every account to accept the privacy notice".
- [ ] **A written agreement or accepted terms with each processor** (Supabase, Cloudflare, GitHub, Brevo
      all publish a data-processing addendum; accept and file them).
- [ ] **Decide the retention periods** in section 2 with your CA and lawyer; tell me and they become jobs.
- [ ] **Ask your CA** whether your FSSAI licence number must print on invoices, and whether the delivery
      fee should carry GST. Today the invoice charges the delivery fee without tax.
- [ ] **Decide who may export.** Anyone with a module's Export permission can download that list as a
      spreadsheet. Roles & permissions shows who.
- [ ] **Children:** the app is for businesses and asks nobody's age. If a customer's contact could be
      under 18, the Act has extra rules — say so to the lawyer.
