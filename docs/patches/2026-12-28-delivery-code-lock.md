# Patch — 28 December 2026 — A delivery code that cannot be guessed, and one trusted address

Asked for on 28 December ("build it"), from two findings of the desk audit of 25 December (H2 and M1).
Decision record: ADR 0043.

## Where things stand (28 Dec, 19:19 India time)
| | State |
|---|---|
| Migration 044 (this patch) | **Not live.** Written, tested, and rehearsed in one transaction on a copy of the live database |
| The pages in this zip | Not pushed. They work with the database as it is today and as it will be after 044 |
| GitHub | `preview` is `8251095` (28 Dec, 18:37) |
| `npm run check:security` | **Red until 044 is live, by design**: "migration not applied: delivery_code_lock". Everything else is green |

## The order matters this time: push first, then the database
Usually the database goes first. Not here. The driver app that is live today accepts exactly four digits and
finishes a delivery through the old function. After 044, codes have six digits and the old function refuses. If
the database went first, no driver could finish a delivery until the pages were pushed.

The pages in this zip work both ways, so pushing them first breaks nothing at any point.

1. **Unzip over `C:\Projects\fresh-supply` and push** (commands at the end).
2. **Write "apply"** to the assistant. It checks that GitHub has the new pages, applies 044, and compares the live
   database with the tested copy.
3. **Push the small follow-up zip** it sends (the record files). That turns the security check green.

## What changes for people
**The driver.** The code is six digits. A wrong code no longer just says "does not match": it says how many tries
are left. The fifth wrong code locks the delivery, and the screen then takes no more codes.

**The office.** A locked delivery raises a serious alert on the dashboard, with the order and the person who typed
the last wrong code. Open the order: it says **Locked**, with an **Unlock delivery** button for anyone who may
edit orders or deliveries. Speak to the customer first. An order with one to four wrong codes shows the count.
Every wrong code, lock and unlock is in the Audit log with names, never with the code.

**The customer.** Nothing to learn. Their app shows a six-digit code where it showed four.

**The two test orders out for delivery today** (ORD-1069 and ORD-1070) get new six-digit codes when 044 is applied.

## What was built
* **Six digits from the strong random source**, made in one place (`new_delivery_code()`). Before: four digits from
  `random()`, which is not meant for secrets, in two separate places.
* **Wrong tries are counted on the order itself, and the fifth locks it.** Not per driver and not per network
  address: either can be changed to get more tries.
* **A wrong code is answered, not raised.** This is the part that is easy to get wrong. A database function that
  raises an error undoes everything it did in that call, including a count of wrong tries. So the count would never
  move and the lock would never happen. The fix suggested in the audit had exactly that fault and would have locked
  nothing. `finish_delivery()` returns `{ok: false, …}` for a wrong code, so the count is kept.
* **The old function now only tells an old page to reload.** Anything that still raised on a wrong code would stay
  an uncounted way to guess.
* **Unlocking**: office staff with Orders: Edit or Fulfilment: Edit, for that city or warehouse. Not a driver. The
  code stays the same.
* **Two alerts**: a delivery locked (serious, emailed when alert emails are on), and six wrong codes by one person
  within an hour.
* **One trusted header for a caller's address.** `request_ip()` believed `cf-connecting-ip`, then fell back to two
  headers a caller can send as they please. Only the first is believed now. A third alert says so if sign-ins start
  arriving with no address at all.

## Found on the way and fixed
| What | Why it mattered |
|---|---|
| **The change log would have recorded delivery codes.** It names a row by its `id`, then by a column called `code`; for the table of delivery codes that column is the code itself | The code would have sat in the log beside its order, readable by anyone with Audit: View, with no look-up on record. **It has not happened on the live database:** no code has been issued since the log began to cover that table (23 December), and the live log holds no such line. Fixed before the next order goes out. My fault, from 23 December |
| The test meant to catch that (T74c) checked nothing | It matched log lines to codes by the order id, found none, and passed. It now asks outright, and a deliberate fault makes it fail |
| Database test T89a failed in the first five minutes of every hour | Two test alerts are dated a few minutes past the hour and pushed the alert it looked for out of the summary's list. Not a fault in the app. It now checks that a serious alert is listed, not which one |

## Not built from that audit, and why
| Item | Why |
|---|---|
| Leaked-password check (H1a) | Paid plan. A longer minimum password is a setting in Supabase → Authentication, yours to choose |
| Saaheb's two-step login, then "Require two-step" (H1b) | Yours and his. It is also what makes Remove two-step useful |
| Lock the server functions to your own web addresses (M3) | Not asked for in this batch. It is worth doing; it touches all five server functions and each must be redeployed. Say if you want it next |
| Paid plan, API behind your own Cloudflare (M4) | Paid, and needs the domain's DNS on Cloudflare first |
| Bot Fight Mode (M4b) | Leave it off: it adds a script the site's security policy refuses and can stop the GitHub checks (decided 24 December) |
| Cap what the browser-error log stores (M5) | Already done: 500 characters, 20 an hour per address |
| Move `pg_net` out of `public` (M5) | Cosmetic, and a risk to the scheduler for no gain |

## Files
```
supabase/migrations/20261228000001_delivery_code_lock.sql   new (044)
supabase/tests/security_test.sql                             T91 a–i, T92 a–c (428 checks); T74c made real; T89a made steady
web/js/core/api.js                                           completeDelivery() goes through finish_delivery(), with a way
                                                             back for an older database; deliveryCodeState(), unlockDeliveryCode()
web/js/pages/delivery/main.js                                the driver's sheet: four to six digits, tries left, locked
web/js/pages/admin/orders.js                                 the count of wrong tries, Locked, Unlock delivery
web/js/pages/admin/audit.js                                  wording for wrong tries, locks and unlocks
tests/pages.test.js, tests/unit.test.js                      7 new tests (313)
tests/fixtures/live-schema.json                              built from migrations 001–044; says 044 is not live
docs/adr/0043-delivery-code-lock-and-trusted-address.md      new, and the index
docs/runbook.md, docs/api.md, docs/roles.md, docs/testing.md "When a delivery is locked", three alerts, the calls, who may
docs/modules/fulfilment.md, docs/modules/payments.md         the new function and columns
docs/adr/0016…, docs/adr/0038…                               one line each pointing to ADR 0043
README.md, AGENTS.md, CLAUDE.md                              counts, rules 35 to 37, build state
appatlas/annotations/ (7 guides), appatlas/troubleshooting.yaml (4 new entries, 75)
docs/appatlas/out/                                           Knowledge Base rebuilt
docs/patches/2026-12-28-delivery-code-lock.md                this file
```

## Checked
* Database suite: 428 pass, 0 fail, on a database built from scratch (44 migrations) and on a copy of the live
  state after 044, run repeatedly. The fix to T89a was checked at one minute past the hour, where it used to fail.
* Rehearsal on a copy of the live state, with two four-digit codes staged as on live: 044 applied in one
  transaction; both codes came out as six digits; the copy then equals the from-scratch build on functions, policy
  rules, columns, grants, triggers and row security; `security_guard()` returns nothing.
* Fifteen deliberate faults in the new database code, one at a time: the tests caught every one. Among them: wrong
  tries not counted, a locked delivery still looking at the code, locking one try late, a locked delivery answering
  a right code differently, the old function comparing codes, anyone unlocking, anyone finishing a delivery, codes
  from `random()` again, a forwarded address believed.
* Nine deliberate faults in the screens: caught. Among them: a wrong-code answer shown as a delivery.
* `npm test` 313 pass · Knowledge Base check OK (64 guides) · 0 known vulnerabilities · 56 pages and screens in a
  real browser under the security policy: 0 violations, 0 script errors.
* Read from the live database on 28 December, nothing changed: two codes in use, both four digits (ORD-1069 and
  ORD-1070); no line for the code table in the change log; the rule on the code column has the name this update
  removes; none of the four new functions exists yet; 43 updates in the log; the built-in random source present;
  Supabase's own request log shows `cf-connecting-ip` on requests to the API.

## Left small, on purpose
The driver's page takes four to six digits, so that it works on both sides of this update. After the update every
code has six, and a shorter one typed in full counts as a wrong try like any other. Making the page insist on six
digits is a one-line change for the next batch.

## Not verified
* **That the live database receives `cf-connecting-ip`.** Everything points that way: the function live today
  already reads that header first, Supabase's request log shows it, and a public report from another Supabase user
  (April 2025, https://github.com/orgs/supabase/discussions/34647) shows it carrying the real address while
  `x-forwarded-for` carried a forged one. That report is one person's test, not Supabase's word. The proof is the
  first sign-in after 044: its line under Audit log → Sign-ins must still show a network address, and the assistant
  checks that as soon as anyone has opened the site. With the header there, nothing changes for anyone. Without
  it, signing in still works but the wait after wrong passwords does not; the dashboard raises *Sign-ins are
  arriving without a network address* after three attempts, and the old function goes back with one statement.
* **No person has typed a wrong code.** The lock, the unlock and the driver's messages have run only in tests: the
  database tests on a test database, the screen tests against a fake client. A five-minute drill after the update,
  with ORD-1069: as the driver, type a wrong code twice; as the office, open the order and see the count.
* That a wrong code's count survives on the real service. It rests on the database keeping the work of a call that
  ends normally, which is how every other call in the app saves anything.
* GitHub's own check results, and the live pages, cannot be read from here.

## Push (this zip)
```
git checkout preview
git add -A
git commit -m "feat: six-digit delivery codes that lock after five wrong tries (044); one trusted address header"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```
Then write "apply".
