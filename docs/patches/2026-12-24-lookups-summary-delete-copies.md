# Patch — 24 December 2026 — Look-ups on record, a daily summary, deleting old records, copies of the app

Five things asked for on 23 December, built on the 24th. Decision records: ADR 0038–0041.

## Where things stand (24 Dec, midnight India time)
| | State |
|---|---|
| Migrations 039–042 (this patch) | **Live.** Applied on 24 Dec at 23:44 India time in one approved run (an earlier prompt at noon went unanswered and changed nothing). The live database matches the tested copy on every fingerprint: 42 migrations, 72 tables, 225 functions, and its own safeguards check reports nothing |
| The front end in this zip | **Not pushed yet.** The live site is still serving the 23 Dec pages against the updated database |
| GitHub | `preview` is still `b4175de` (23 Dec). The small snapshot zip of 23 Dec was never pushed; its files are in this zip |
| The repository | Still public. Backups and the weekly scan of the live site wait for it to be private |
| The domain's DNS | Still at DigitalPlat. Steps for moving it: `docs/deployment.md`, "Moving the domain's DNS to Cloudflare" |
| Email service | Not connected: alert emails and the daily summary would be logged as *skipped* |

**To finish: push** (commands at the end). One zip, one push, and every check is green.

**Until you push,** one thing is different on the live site: the admin Orders screen shows **no delivery codes**,
because the database now gives a code to office staff only through the recorded look-up, and the old pages do not
know how to ask. Customers still see their own code. Everything else works as before.

## What was built
1. **A delivery code is looked up, not listed** (039, ADR 0038). The Orders list shows no codes. Inside an order
   that is out for delivery, *Show delivery code* fetches it, and every press is recorded with the person's name
   and the order number (Audit log → Views & exports). Five look-ups by one person in an hour raise an alert.
2. **The driver's Call button, limited and recorded** (039). The customer's number is no longer on the driver's
   screen. *Call* and *WhatsApp* appear only while the order is out for delivery; the number is fetched for that one
   order at the tap; each tap is recorded; 60 an hour at most; fifteen in an hour raise an alert. A delivered order
   leaves the driver's screen after 24 hours. Numbers are real, not masked: masking needs a paid telephony service.
3. **A daily summary email** (042, ADR 0041). Settings → Security & privacy → *Also send a daily summary*. One
   email a day to each super admin from the chosen hour (8 am by default). The subject says "all quiet", "N new
   alerts" or "a background job is failing". Counts and alert titles only, no names, no link. *Read today's
   summary* shows it on the screen. Off until ticked.
4. **Delete old records** (040, ADR 0039). Same screen, super admins only, two-step login required. Closed
   tickets, sent messages, documents of customers who stopped ordering, and log lines. It counts first, deletes
   only the number counted, leaves one line in the change log, raises an alert each time. It cannot touch orders,
   invoices, payments, stock, customers or the change log.
5. **Copies of the app** (041 and plain files, ADR 0040). Four measures, and the ADR says what none of them can do:
   * `robots.txt` turns away 214 named AI crawlers and assistants (`npm run robots:update` refreshes the list);
   * an ownership notice: `LICENSE`, the footer of the public pages, a section in the Terms page, and a rule in
     `AGENTS.md` / `CLAUDE.md` telling any AI assistant working here not to reproduce the code elsewhere;
   * the app writes down every web address it is opened from, and alerts when one is not on your list;
   * tripwires: fake keys stored with the data that email you if a stolen copy is searched for keys.

## Changed from what was agreed, and why
**The delete tool takes nothing younger than one year, for every kind.** The first version allowed tickets and
messages from 90 days and documents from 180. The project's own privacy notes (`docs/data-protection.md`, section
2) say the DPDP Rules ask for personal data and logs to be kept at least a year. A tool that offers less would
invite a mistake that cannot be undone. The floor is one number per kind in the database; a lawyer's answer can
raise it, or lower it, by a one-line migration.

## Found on the way and fixed
| What | Why it mattered |
|---|---|
| **All nine website pages (About, Terms, Privacy, Refund policy, the five sector pages) showed as one solid block.** They were stored in October with the two characters `\n` where line breaks were meant. Terms, which starts with a heading mark, showed as one giant heading | The public pages a customer or a lawyer reads were unreadable. The site now reads such text correctly (works at once on push) and migration 041 repairs the stored text |
| **Every refusal from the database for lack of permission showed as "You do not have permission"**, whatever the database actually said | "Sign in again with your authenticator code" and similar explanations never reached the screen. The database's own sentence is now shown |
| The trip list, which the driver app also loads, fetched every stop's phone number though no screen showed it | Removed from the request |
| My advice on 23 Dec to switch on Cloudflare's AI-bot block | Wrong for a domain whose DNS is not at Cloudflare: there is nowhere to switch it on. The DNS steps fix that. Also changed: Bot Fight Mode should stay **off** (it adds a script the site's security policy refuses, and can stop the GitHub checks) |
| The domain carries email records as well as the `www` record | A second look-up on 24 Dec found two TXT records on the root and one on `_dmarc`, for Brevo. Without them in Cloudflare before the nameserver switch, sign-up and reset emails could bounce or go to spam. Sent to you as an addition to the DNS steps, and listed in `docs/deployment.md` |
| A hint on the new *Copies of your app* card used "example.com" as its example, and the launch checklist (`npm run check:launch`) then reported "placeholder details still in the website" | Mine, from this patch, found late on the 24th when I ran the checklist: the first zip of this patch had it. Reworded, and a test now runs the checklist's placeholder scan in every build, so it cannot slip through again |
| `CLAUDE.md` still listed Razorpay as a go-live blocker; the runbook said viewing is never logged; `docs/testing.md` and the README gave old test counts | Corrected |

## Files
* **New:** `supabase/migrations/20261224000001_delivery_code_and_contact_log.sql`, `…000002_retention_tool.sql`,
  `…000003_site_addresses_and_stored_keys.sql`, `…000004_daily_summary_and_alerts.sql`,
  `web/js/pages/admin/security-tools.js`, `scripts/update-ai-robots.js`, `LICENSE`, ADRs 0038–0041, this guide.
* **Changed:** `web/js/core/{api,config,errors}.js`, `web/js/pages/admin/{orders,security,audit,notifications}.js`,
  `web/js/pages/delivery/main.js`, `web/js/pages/page.js`, `web/index.html`, `web/page.html`, `web/robots.txt`,
  `web/sitemap.xml`, `package.json`, `supabase/tests/security_test.sql`, `tests/{unit,pages,static,worker}.test.js`,
  `tests/helpers/fake-supabase.js`, `tests/fixtures/live-schema.json`, `README.md`, `AGENTS.md`, `CLAUDE.md`,
  `docs/{api,roles,runbook,deployment,data-protection,testing}.md`, `docs/modules/notifications.md`,
  `docs/adr/README.md`, `docs/patches/2026-12-23-security-build-complete.md` (one correction), 24 Knowledge
  Base entries, `appatlas/troubleshooting.yaml`, the record of the live state (`appatlas/live-state.json`), the
  built Knowledge Base (`docs/appatlas/out/`).
* **Also inside, from the unpushed 23 Dec snapshot zip:** the files that went with that day's live-state record.

## The Knowledge Base
Rebuilt, and it now shows all of this as live. What changed in it:

* **24 of the 64 guides were updated.** The screens that changed: Orders, Trips, the driver app, Audit log,
  Security & privacy, Dashboard, Settings, Notifications, Support tickets, Customers, Roles, Website, the public
  page, the home page, the sign-in pages and the customer's account. The jobs: alert emails (now with the daily
  summary), sending messages, removing old photos and documents, the nightly tidy-up. The services: database,
  storage, Edge Functions, sign-in.
* One guide was out of date from before and is corrected: *Sending messages* still said an outside scheduler was
  needed. The database has run that itself since migration 037.
* **Six new entries under "Something went wrong"**: a code shown as not recorded, no Call button, the delete tool
  refusing, an address that is not yours, a page showing as one block, a card asking for a database update. The
  existing delivery-code entry was rewritten.
* **Repo vs live** lists 42 migrations, none waiting, and the two new tables and seventeen new functions as live.
* Every guide is still marked *draft*: none has been checked by a person against the app. That is true of all 64
  and is not new.

## Checks run
| Check | Result |
|---|---|
| `supabase/tests/security_test.sql` on a database built from scratch (42 migrations) | **412 PASS, 0 FAIL** (17 new: T85 a–d, T86 a–d, T87 a–c, T88 a–b, T89 a–d) |
| The same suite on a copy of the live state after the one combined update, run as one transaction | 412 PASS. Functions, policy rules, columns and grants have the same fingerprints as the from-scratch build; `security_guard()` reports nothing |
| The live database before the attempt, compared with that local copy's starting point | Identical on all six fingerprints, so the rehearsal started from what production really holds |
| The live database after the unanswered prompt at noon | Unchanged: 38 migrations, none of the new functions or columns |
| **The live database after the update (23:44)** | 42 migrations. Functions, policy rules, columns, visitor grants, signed-in grants and table grants: all six fingerprints equal to the from-scratch build. 72 tables, 225 functions. `security_guard()` reports nothing. The nine pages are repaired and Terms has its ownership section once. The new settings are at their defaults (summary off, 8 am, six addresses). The only new function a visitor can call is `note_site_address`. Orders and customers untouched (4 and 1) |
| The record of the live state (`appatlas/live-state.json`) | Rebuilt from the copy that matches live, with row counts, bucket list and permission matrix read from live; every part compared with live by checksum (functions, policies, triggers, row security, migration list, permissions, roles). Edge Functions listed again: unchanged |
| Four deliberate faults put into the migrations | Each caught by the tests named for it |
| `npm test` | **301 pass, 0 fail** (was 272). Includes each new screen against a database one update behind |
| `npm run atlas:check` | OK, 64 features, none without a guide; 42 migrations, none waiting |
| `npm run check:deps` | 0 vulnerabilities |
| `npm run check:launch` | 1 item outstanding that it can see (`reset_test_data` still exists, kept on purpose while testing); 18 for you to confirm |
| `npm run robots:update -- --check` against the saved list | Nothing to change (214 names) |
| `npm run check:security` | **Passes** now that 039–042 are live and the record is refreshed (it failed, on purpose, while they waited) |
| Every page and screen in headless Chrome under the real security policy | 56 loaded, 0 policy violations, 0 script errors; the five test attacks on the home page were all refused |
| This zip (74 files) unpacked over the last pushed commit (`b4175de`) | Every file equal to the tested tree, bar two files that differ only in line endings and were left out. `npm test` 301 pass; `atlas:check` OK; `check:security` OK; `check:launch` confirms every migration in the repository is live and finds no placeholder in the site |

## Not verified, said plainly
* **Nobody has used the new functions on the live database yet.** They are in place and identical to the tested
  copy; the first look-up, Call tap, count or summary in the app will be their first real use.
* **Whether the browser's address reaches the database through Supabase.** The list of addresses depends on it.
  It was tested with the address set by hand. One visit after the push shows it: Settings → Security &
  privacy → *Copies of your app* lists your own address. If the list stays empty, tell me.
* **No email has been sent**, summary or alert: no email service is connected.
* **The DNS move** is yours to do; nothing about Cloudflare's behaviour afterwards has been seen on this domain.
  The `_domainkey` records could not be read from here: copy what DigitalPlat's list shows.
* **GitHub's check results cannot be read from this session.** Look at the Actions tab after pushing.
* **After this robots.txt is live, the assistant that builds this project can no longer open the live site** to
  check a page: its reader is one of the 214 names. That is the rule doing what was asked. To allow it again, add
  `Claude-User` to `KEEP_OUT` in `scripts/update-ai-robots.js` and run `npm run robots:update`.

## What none of this can do
* Stop someone saving the public pages of the site, or rebuilding a similar app from scratch.
* See a copy that runs on its own database.
* Stop a driver who queries the database with their own tools, instead of the app, from reading the number on an
  order assigned to them that is not finished yet. They cannot read anyone else's, or anything after 24 hours.
* Bring back deleted records once the backups have expired (30 days for the database, 35 for files). While the
  repository is public there are no backups at all.

## Yours
**Now**
1. **Push** (commands below). Until then the admin Orders screen shows no delivery codes.
2. After the push: sign in, open an order that is out for delivery and try *Show delivery code*; then Settings →
   Security & privacy, and look at the four new cards. *Copies of your app* should list your own address.
3. The DNS move, if you want Cloudflare's blocks: `docs/deployment.md`. Copy the email records first.

**Soon**
4. Tripwires: make one or two free tokens at canarytokens.org and store them (runbook, "Copies of your app").
5. Connect an email service (`docs/deployment.md`), then tick alert emails and the daily summary.
6. Note the domain's expiry date at DigitalPlat.
7. Tell me the legal owner's name for `LICENSE` once the company is registered; it says "Fresh Supply and its
   owners" until then.
8. Lawyer: the "Ownership and copying" text in Terms is a starting draft; and how long tickets, messages and
   documents must be kept.

**Still open from before:** make the repository private and add the two backup secrets · Saaheb sets up two-step
login, then tick "Require two-step" · working hours · company details once registered.

## Push
```
git checkout preview
git add -A
git commit -m "feat: recorded delivery-code look-ups and driver calls, daily summary, delete tool, copies of the app"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```
