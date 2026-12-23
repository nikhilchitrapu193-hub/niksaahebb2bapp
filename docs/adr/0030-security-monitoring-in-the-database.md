# ADR 0030 — Alerts are worked out by the database, and the safeguards check themselves

**Date:** 23 December 2026 · **Status:** accepted · **Migration:** 033

## Context
The change log (migrations 006 and 032) records who changed what. A log nobody reads protects nothing:
the question was how something unusual reaches the owner without the owner going looking — on the free
plans, with no monitoring service, no scheduled email that can be relied on, and one person watching.

## Decision
1. **Alerts are computed, not stored.** `security_alerts()` reads the change log, the sign-in history,
   Supabase's own session table and the safeguard check, and returns what deserves a look. Nothing is
   written when something happens, so there is no queue to fall behind, no job that can fail silently, and
   nothing that can go stale. "Dismissed" is the only state kept (`alert_dismissals`), by key, with the
   name of the super admin who dismissed it written to the change log.
2. **The rules live in the database.** Which changes count as sensitive is in one SQL function, where a
   browser cannot edit it and a test can call it. The screens only display.
3. **The safeguards are one function.** `security_guard()` returns every rule this app relies on that is
   *not* in place: a table without row security, without a policy, or without a change log; a privileged
   function with a loose search path; anything a visitor can call or read beyond a short written list; a
   change log that could be rewritten or forged; a view that ignores row security; a public storage
   bucket. It is read in three places — the alert list (a gap shows on the dashboard at once), the test
   suite (a migration that forgets a rule fails before it ships), and a nightly GitHub job (a change made
   directly in the Supabase dashboard, with nobody looking).
   An exception has to be written into the lists at the top of that function to exist.
4. **Sign-in attempts are recorded by our pages, and the lock is per address.** `login_gate()` makes an
   address wait after five wrong passwords for one email (1, then 5, then 15 minutes). It is keyed on
   email *and* address so that a stranger failing on purpose cannot lock the owner out; with no address
   known it does not lock at all. A success is only believed from the signed-in account itself.
5. **The caller's address comes from `cf-connecting-ip`.** Supabase sits behind Cloudflare, which sets
   that header and overwrites anything a visitor sends under the name. `x-forwarded-for` is the fallback
   only, because its first entry can be supplied by the caller.

## What this does not do — stated plainly
* **It is not a lock inside Supabase.** The gate is asked by our login pages. Someone guessing passwords
  with a script against Supabase directly never asks it, and those attempts do not appear in the sign-in
  history. Supabase's own rate limits apply there; the hook that would let us refuse such attempts
  ourselves (Password Verification) exists only on the Teams plan. **Two-step login is what actually
  protects the super admin**; one alert *is* independent of our pages — "a password was accepted but the
  code was never entered" is read from Supabase's session table.
* **No email is sent.** The mail pipeline is customer-facing and nothing runs it on a schedule until
  `pg_net` is enabled. Alerts are in the app: the dashboard card, a count on the menu, Audit log → Alerts.
* **Viewing is not logged.** Who opened a customer's details or exported a list is not recorded (plan
  item C8). The log covers changes.
* **The address test is unverified against a live request.** It is tested with the header set by hand.
  The first real sign-in after this ships shows whether Supabase passes the header through; if the
  "Network address" column in Audit log → Sign-ins is empty, the gate simply never locks (it fails open).

## Consequences
* Three new tables hold personal data (an email and a network address per sign-in attempt; a network
  address and browser name per reported fault). They are readable only by staff who may see the audit
  log, and are kept for a year and a month, then deleted (`tidy_housekeeping`, migration 035): India's
  data-protection rules ask for logs to be kept at least one year.
* Any new table must have row security, a policy and a change-log trigger, or a line in
  `security_guard()` saying why not — otherwise the test suite fails and the dashboard says so.
