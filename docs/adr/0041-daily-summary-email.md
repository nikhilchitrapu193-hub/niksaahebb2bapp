# ADR 0041 — A daily summary, so that silence means something

**Date:** 24 December 2026 · **Status:** accepted · **Migration:** 042

## Context
Alert emails (ADR 0035) go out when something happens. On a quiet day nothing arrives, and "nothing happened"
looks the same as "the alerts are broken".

## Decision
One email a day to each active super admin, from the hour chosen in Settings → Security & privacy (default 8 in
the morning, India time), sent at the first five-minute run at or after it. Off until ticked.

* **Same road as alert emails:** `notifications_tick()` calls `queue_daily_summary()`, which writes to the outbox;
  the existing worker sends it. No new job, no new secret.
* **Once a day:** the ledger `alert_emails` holds one key per day (`summary:YYYY-MM-DD`).
* **The subject says the state:** "all quiet", "N new alerts" or "a background job is failing". A failing job is
  never a quiet day.
* **Counts and titles only.** New alerts of the last 24 hours by title and time, alerts still open, then counts:
  sign-ins, orders, exports, delivery codes looked up, customer numbers opened by drivers, uses of the delete
  tool, app faults, foreign addresses, messages waiting, and when each background job last ran. No names, no
  addresses, no amounts, and no link: nothing in a genuine email from this app asks to be clicked.
* **Read and test:** a super admin can read today's summary on the screen (`daily_summary_preview`) or send it to
  themselves now (`send_daily_summary_now`, five an hour).
* **Switching it off** asks for the authenticator code, like switching alert emails off. The alert "Alert emails
  are not going out" now watches the summary too.

## Also in migration 042
Five new alerts: many delivery codes looked up, a driver opening many numbers (ADR 0038), old records deleted
(ADR 0039), the app opened from a foreign address, and a stored key removed (ADR 0040).

## What this does not do
No email leaves until an email service is connected (`docs/deployment.md`). Until then the summary is written
to the outbox, marked *skipped*, and the Security screen says so. The dashboard and Audit log → Alerts need no
email.

## Tests
SQL suite T89a–c (T89d covers the page repair that shipped alongside); `tests/pages.test.js` and
`tests/unit.test.js` (Security screen).
