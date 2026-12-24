# Patch guide — the rest of the security build (23 Dec 2026)

One zip. It replaces the two earlier zips you have not pushed yet (the public-page check-up of 18 Dec and
the keep-alive / change-log zip of 23 Dec): everything since your last push (`3bdd9be` on `main`) is in here.

## Read this first: one step is waiting for you

**Update, 23 December, 11:56 India time: the three migrations (033–035) are LIVE.** They were applied in one approved run and checked straight after: 35 updates in the live log, every function identical to the tested copy, `security_guard()` reports nothing missing, the nightly tidy-up job is scheduled. `appatlas/live-state.json` is refreshed from the live database. The text below is as it was written before that, and step 2 of it is done.

**Do it in this order:**

1. **Apply the three migrations.** Either
   * reply **"apply"** to me and stay at the screen — three approval prompts appear, one per migration; or
   * paste them yourself: Supabase → SQL Editor → run, in this order,
     `supabase/migrations/20261223000002_security_monitoring.sql`, then `…000003_order_safeguards.sql`,
     then `…000004_privacy_tools.sql`. Then tell me, so I can verify them and record them in the log.
2. **I refresh two files** (`appatlas/live-state.json` and the Knowledge Base copy) and hand you those.
3. **Push** (commands at the end).

**If you push before step 1, nothing breaks for customers.** Orders are placed and edited exactly as
today — the screens notice an older database and fall back. What you would see: `npm run check:security`
fails with "migration not applied" (on purpose), and the new parts — alerts, sign-ins, signed-in devices,
"my data" — say *not available yet* or show an error when saved. So: possible, but do step 1 first.

**One date matters:** the free database pauses after about a week without activity, and the last real
activity was 18 December. The keep-alive in this zip starts working the moment it is pushed. Push by the 25th.

---

## What is in it

### 1. Things that were wrong and are fixed
| What | Why it mattered |
|---|---|
| **Every screen ran its click handlers once per earlier visit.** Open Payments three times in a session and one click ran three times | A save or a payment could be sent several times. Found while building duplicate-order protection; fixed in the router for every screen at once |
| **Exported spreadsheets could run formulas.** A customer naming their business `=HYPERLINK(…)` got a live formula into your Excel | Such text now exports as plain text |
| **Three invented customer quotes** were live on the home page ("— Owner, cloud kitchen"…) | You have no customers yet; they could not be real. The section is hidden until you have real ones. I missed these in the 18 Dec check-up |
| **"100+ products listed"** on the home page; the catalogue has 26 | The tile now shows the real number |
| **An invoice opened by staff did not show the buyer's GSTIN** | A B2B customer needs it to claim input credit |
| **Sign-in history would have been deleted after 90 days** (my first draft) | India's data-protection rules ask for logs to be kept at least a year. Corrected to 400 days before anything was applied |
| The home page's invented company block (18 Dec check-up, not yet pushed) | Included here |

### 2. Watching the app (needs migration 033)
* **Dashboard → Needs a look**, with a count on the menu: repeated failed sign-ins · a password accepted
  but the two-step code never entered · permissions or someone's access changed · a new staff account ·
  two-step removed · a price cut by more than 30% · an order changed after it left · sensitive changes
  outside working hours · bulk deletions · privacy requests · test mode still on · **any safeguard the
  database finds missing**. A super admin dismisses; the dismissal is logged.
* **Audit log** has tabs: Changes · Alerts · Sign-ins · App errors.
* **Five wrong passwords** from one network address make that address wait 1, then 5, then 15 minutes.
* **Settings → Security & privacy** (new tab): who is signed in, on what, from where; end a session;
  working hours for alerts.
* **The admin app signs out after 30 idle minutes**; the login page says why.
* **The database checks its own safeguards** — every table has row security, a policy and a change log;
  no function is callable by visitors that should not be; the change log cannot be edited or forged. The
  dashboard, the tests and a nightly GitHub job all ask it.
* **Browser faults are recorded** — a customer rarely tells you a page broke.

### 3. The browser security policy (no migration needed)
Every page is now served with an enforced policy: only this site's scripts run, the app talks only to your
Supabase project, nobody else can frame it. An injected script does not run, and could not send data out
if it did. Tested in a real browser — see "How it was checked".

### 4. Orders (needs migration 034)
* **One tap, one order.** A double tap or a retry after "no connection" returns the first order.
* **No silent overwrite.** Two people editing one order: the second is told to reopen it.
* **The invoice as issued.** On delivery the order keeps the seller's details and buyer's GSTIN as they
  stood. A field that was blank then is filled from today's settings — which suits you now, while the
  company details are blank. Tell me if you want the stricter rule (blank stays blank).
* **Uploads are checked by their first bytes**, not their name.

### 5. Privacy tools (needs migration 035)
* **👤 in the header of all three apps → Your account:** your signed-in devices, *Download my data*,
  *Ask for a correction*, *Ask for my data to be deleted*, and (customers) offers yes or no.
  A deletion request deletes nothing: it opens a ticket and raises an alert, and a person decides.
* **The privacy notice people must accept is built and OFF.** Settings → Security & privacy switches it
  on — after a lawyer has read your policy.
* **Grievance contact:** fill it in on the same tab; it then shows in the website footer. Blank until then.
* **`docs/data-protection.md`** — what you hold and where, how long to keep it, what to do with a
  request, and the first 72 hours of a breach. Read section 5: it is the list that is not software.

### 6. Checks that run by themselves
* **Security scan workflow** (push, weekly, by hand): Gitleaks over the whole history (fails on a secret),
  Semgrep (reports), the shipped Supabase client against the public vulnerability database (fails on a
  hit), OWASP ZAP *baseline* against the live site (reports; waits until the repository is private).
* **Nightly safeguards check** added to the backup workflow (waits, like the backup, for a private
  repository and the database secret).
* **Keep-alive** every 6 hours (from the earlier zip).
* `npm run check:vendor`, and `npm run check:launch` knows about all of the above.
* `npm start` now sends the real security headers, so a blocked screen shows on your machine first.

---

## What this does NOT do — plainly
* **The wait after wrong passwords is not a lock inside Supabase.** Our login pages ask it. Someone
  guessing passwords with a script against Supabase directly never does, and does not appear under
  Sign-ins. The paid feature that would close this is on the Teams plan. **Two-step login is what protects
  you**; Saaheb still has none, and the dashboard will say so.
* **No alert emails.** Alerts are in the app. The mail pipeline is customer-facing and nothing runs it on
  a schedule until `pg_net` is enabled.
* **Viewing is not logged** — who opened a customer's details, who exported a list. Only changes are.
* **"Delete my data" does not delete.** Invoices must be kept for years; what goes is a decision.
* **Uploads are checked in the browser.** Someone bypassing the page is stopped only by the bucket's own
  limits (allowed types, size) and by `nosniff`. A server-side content check would need uploads to pass
  through an Edge Function. Not built.
* **Nothing here is a penetration test.** The scans look; they do not attack.
* **Not built:** the driver seeing a masked phone number (it changes what drivers see — your call);
  trimming old log entries (the one-year rule now argues against it); deleting old delivery photos;
  storage-bucket backup; a staging copy (needs a second Supabase project).

## How it was checked — and what was not
| Check | Result |
|---|---|
| Database suite on a database built from nothing (35 migrations + seed) | **382 pass, 0 fail** (was 341) |
| `security_guard()` on that database | 0 safeguards missing; a deliberately careless table is caught 7 ways |
| `npm test` | **244 pass** (was 206) |
| `npm run atlas:check` | OK, 62 guides, none missing |
| `npm run check:deps` | 0 vulnerabilities |
| Security policy, headless Chrome, all 56 pages and screens | **0 refusals**; Knowledge Base renders; inline script, inline handler, `javascript:` link, outside fetch and `eval` all blocked |
| Vendored Supabase client vs the npm release it claims to be | Identical (line endings aside); 0 known advisories for 2.117.2. Latest is 2.121.0 — not urgent |
| The three migrations with comments stripped (as applied) vs the files | Build an identical database |
| Live database, before and after my failed attempt | Unchanged. Its functions match the repository |
| `npm run check:security` | Was red for 033–035 until they were applied on 23 Dec; it is red again only for the three newer migrations of the follow-up patch (036–038) |

**Not checked, because it cannot be from here:**
* A real sign-in and a real photo upload under the new policy (the browser test used a stand-in for
  Supabase). Both use only the Supabase address the policy allows. **Do both on a phone after pushing.**
* Whether Supabase passes the visitor's network address through. If *Audit log → Sign-ins* shows an empty
  address after your first sign-in, tell me: the wait then never applies (it fails open, by design).
* The four scan jobs have never run. Expect the first Gitleaks run to be the interesting one: it reads
  every commit ever pushed to a public repository.

## After pushing — five minutes
1. Sign in on your phone. Take a photo upload through (a delivery proof, or a product photo).
2. Admin → Dashboard: is there a **Needs a look** card? (Expect "A super admin has no two-step login".)
3. Admin → Settings → **Security & privacy**: do you see your own device?
4. Admin → **Knowledge Base**: does it open? (It is the one page that needed special handling.)
5. Audit log → **App errors**: empty is good. Anything "Blocked by security policy": send it to me.
6. GitHub → Actions → **Security scan** → read the first run.

## Yours, in order
**Now:** apply the migrations (above) · push · the five minutes above · make the repository private ·
add the two backup secrets · Saaheb sets up two-step, then tick "Require two-step".
**Soon:** working hours (Security & privacy; default 6 am–11 pm — you often work later, and the alert will
say so) · Supabase → Authentication → Rate Limits, confirm the defaults · enable `pg_net` · branch
protection and Dependabot on GitHub · delete the stray copies under `tests/` (`tests/web`, `tests/docs`,
`tests/supabase`, `tests/tests`, `tests/AGENTS.md`, `tests/CLAUDE.md` — a patch unzipped into the wrong folder once).
**When registered:** company details · support channels · grievance officer · lawyer reads the policy and
terms · then switch the notice on · CA: FSSAI on invoices, and GST on the delivery fee (today it is charged
without tax).
**Cannot be done while the domain's DNS is at DigitalPlat:** Cloudflare's bot protection and rate-limit rules need
the domain on Cloudflare's own DNS — the same reason email routing was not possible. *Corrected 24 Dec 2026:* this
does not need a different domain. Moving this domain's DNS to Cloudflare, which is free, does it:
`docs/deployment.md`, "Moving the domain's DNS to Cloudflare".

## Push
```
git checkout preview
git add -A
git commit -m "feat: security monitoring, content security policy, order safeguards, privacy tools, scans"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```
