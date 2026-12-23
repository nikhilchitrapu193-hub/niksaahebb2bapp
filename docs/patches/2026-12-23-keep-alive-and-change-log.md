# Patch guide — keep-alive, and the change log made complete (23 Dec 2026)

Migration 032 is **already applied live**. Push this for the workflow, the tests and the Knowledge Base.

## 1. Keep-alive and uptime (E3)
`.github/workflows/keep-alive.yml` — every six hours it asks the database for one row and fetches the
home page. If either fails, the job fails and GitHub emails you.

The second purpose matters more right now: **a free Supabase project is paused after about a week of
inactivity.** With no users, nothing touches the database, so the clock just runs down. Your last real
activity was 18 Dec. This keeps it awake.

No secrets needed. It reads the publishable key straight from `web/js/core/config.js` — the same key
every visitor's browser already has — so the two can never drift apart.

## 2. The change log now covers what it should (C1, C3, C5)
| Was | Now |
|---|---|
| 19 tables had no trail at all | 10 of them now have one; the other 9 keep their own ledgers (stock, prices, order status, notifications) |
| A price or quantity could change **inside** an order and the log said only "order touched" | `order_items` records the line, old value and new |
| The log stored an account id; the name was looked up later | The person's name **and role at the time** are written down, so history survives their account being removed |
| `service_role` could update, delete or truncate the log | Nobody can — blocked by trigger, so the service key the Edge Functions hold cannot do it either |
| — | A delivery code is never copied into the log, even though the code table is now audited |

Also audited: team roles, driver cash, delivery returns, goods received, trip stops, coupon redemptions,
scheduled prices, product availability.

## 3. Three bugs found while testing — worth knowing
**a. My own change would have broken sign-up.** Tightening how a log entry identifies its row made
`row_id` null for `customer_users`, which has no `id` column. The insert failed, which failed the trigger,
which failed the sign-up that fired it. Caught by the database suite before it went near your database.

**b. A test that had never really run.** The gate on the two-step/test-mode switches was added on 18 Dec,
but the suite that "passed 335" was run against a database built *before* that trigger existed. On a clean
rebuild it failed immediately. Fixed, and the suite now runs 341 checks on a database built from scratch.

**c. A test that only fails at night.** The trips test computed "tomorrow" in UTC while the app computes
it in Asia/Kolkata. Between midnight and 05:30 IST those are different days, so it failed at 02:00 and
passed every other hour. Fixed to use the app's own rule; verified in both time zones.

## 4. A new dependency advisory, fixed
A high-severity advisory appeared in `parse5` since 18 Dec. It reaches you only through `jsdom`, which is
test-only and never ships to a browser, but `npm run check:deps` had started failing — meaning your next
push would have gone red. Pinned to the patched version with an `overrides` entry rather than forcing a
breaking upgrade of jsdom. Zero vulnerabilities again, and all 206 tests still pass.

## Checks
`npm test` 206/206 · `atlas:check` OK · `check:security` OK (the "not yet append-only" note is gone) ·
`check:deps` clean · `security_test.sql` **341 PASS, 0 FAIL** on a database built from scratch.

## Push
```
git checkout preview
git add -A
git commit -m "feat: keep-alive and uptime check; complete, attributed, append-only change log"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```

Then: Actions → **Keep-alive and uptime** → Run workflow, to prove it reaches both.

## Still to come in Batch C
Login and failed-password events (C2), the lockout (C4), and the alerts panel (C6). C7 — trimming old log
entries — I have deliberately **not** built: the log is append-only now, and a job whose purpose is to
delete from it is the one thing that could lose history. At 121 rows against a 500 MB limit it is years
away from mattering. `check:security` will tell us when it does.
