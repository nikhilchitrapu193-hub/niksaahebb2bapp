# ADR 0035 — Alert emails through the existing outbox, sent by a scheduler inside the database

**Date:** 23 December 2026 · **Status:** accepted · **Migration:** 037 · **Function:** send-notifications v2

## Context
Alerts (ADR 0030) waited on the dashboard for someone to sign in. Two super admins who are not signed in
at 3 a.m. learn nothing until morning. Separately, nothing had ever called the message sender on a
schedule: customer messages, payment reminders and standing orders ran only when someone pressed
"Send now".

## Decision
**1. No new way of sending.** An alert email is one more row in the `notifications` outbox
(event `security_alert`), sent by the same `send-notifications` function through the same email service
(Resend or Brevo) as customer messages. With no service configured it is marked *skipped* with the
reason, like any other message — and an alert says alert emails are not going out.

**2. Each alert is emailed once.** `queue_alert_emails()` runs every five minutes, takes the alerts of the
last two days that are not in `alert_emails`, and queues one email per active super admin. At most
twelve emails a day; what is held back goes in the next one.

**3. Titles only, and no link.** The email says "Permissions were changed (23 Dec, 02:14)". Who, what and
how much stay in the app, behind the login: an email crosses other companies' servers. It carries no
link because a genuine security email that never contains one makes a forged one easier to spot.

**4. The database is the scheduler.** `pg_cron` runs `notifications_tick()`; it calls the function with
`pg_net`. No outside cron service and no GitHub workflow is involved, and nothing is called unless there
is something to send.

**5. No person handles the scheduler's secret.** The function must know a call comes from this database.
The database makes a 64-character secret, keeps it in Vault, sends it in a header, and the function asks
`check_cron_secret()` (service key only) whether it matches. `configure_scheduler(address, publishable
key)` is run once per environment with two public values.

**6. One worker, three jobs.** `send` (everything, as before), `alerts` (alert emails only — so switching
alert emails on never starts sending to customers), `tidy_files` (ADR 0036; scheduler only).

**7. The alarm watches itself.** A failing job, an unsent alert email and alert emails being switched off
are each an alert. Switching them off needs the authenticator code where the person has one.

## Switches, all off by default
| Setting | Where | Effect |
|---|---|---|
| Email security alerts to super admins | Settings → Security & privacy | Queues and sends alert emails |
| Serious only / serious and medium | same | Which alerts are emailed. Low ones never are |
| Send automatically every five minutes | Settings → Notifications → Message log | The full job runs on the tick: customer messages, reminders, standing orders |

## Consequences
* An email service is still needed (free tiers suffice: `docs/deployment.md` §7). Connecting one for alert
  emails is the same step that lets customer emails go out when "Send now" is pressed or automatic
  sending is on — check Settings → Notifications → Templates first.
* The scheduler cannot be verified on a database without pg_net and Vault (the local test database uses
  stand-ins that record what would have been sent).
