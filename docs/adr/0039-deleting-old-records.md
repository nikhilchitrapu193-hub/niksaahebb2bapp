# ADR 0039 — Old records are deleted by a person, through one tool, with floors the database enforces

**Date:** 24 December 2026 · **Status:** accepted · **Migration:** 040

## Context
Closed support tickets, sent messages and customers' FSSAI and GST files were kept for ever. Logs were trimmed at
400 days. How long each should be kept is a question for the lawyer and the accountant, and their answer is not in
yet (`docs/data-protection.md`). The owner asked for a way to delete in the meantime.

Deleting is the one action that cannot be undone, so the design starts from what must never be deletable.

## Decision
One tool, on Settings → Security & privacy, for **super admins only**. It never runs by itself.

| Kind | What goes |
|---|---|
| Support tickets | resolved or closed tickets and their messages, by last activity |
| Messages | SMS and emails already sent, failed or skipped (never queued ones) |
| Customer documents | FSSAI and GST files of customers who have not ordered since the date |
| Logs | sign-in attempts, app errors, the record of views and exports |

**Nothing younger than one year**, for any kind. The DPDP Rules (rule 8(3)) ask for personal data and the logs of
its processing to be kept at least a year, so the tool does not go below that. A kind may well have to be kept
longer; that is the lawyer's answer, and the floor is one number per kind (`retention_min_days`).

**Never deletable, by this tool or any screen:** orders, invoices, payments, credit notes, stock, prices, customers,
and the change log. The tool has no code path to them (`retention_min_days` knows four kinds and refuses the rest).

The rules live in the database (`retention_preview`, `retention_delete`):
1. **Count first.** The screen asks how many records the date would take. Deleting needs that same number back; if
   it changed in between, the database refuses and asks for a new count.
2. **The floor.** A date younger than a year is refused. The screen shows the same number
   (`RETENTION_KINDS` in `config.js`; a test compares the two).
3. **The authenticator code, always.** `retention_delete` needs a session that passed two-step login. Unlike other
   guarded actions, an account without two-step cannot run it at all.
4. **Ten runs an hour.**
5. **One line in the change log:** who, which kind, before which date, how many. Not a copy of what went. For
   tickets the per-row copies the change-log trigger would write are switched off for that one transaction,
   and a ticket's subject is no longer copied into the change log at any time.
6. **Every run raises a serious alert**, "Old records were deleted", and counts in the daily summary.

**Files.** A document's path is taken off the customer's account at once and queued in
`restaurants.docs_removal_paths`. The file worker (ADR 0036) deletes the files and reports back; a file the
customer uploaded again in the meantime is never removed. The worker needed no change.

## What this does not do
* It does not decide the keep-periods. The one-year floor is a guard against a slip, not legal advice.
* Deleted records stay in the backups until those expire: about 30 days for the database, five weeks for files.
* It does not delete a customer. Closing an account is the privacy tools' job (ADR 0033).

## Tests
SQL suite T86a–d; `tests/unit.test.js` and `tests/pages.test.js` (Security screen); `tests/worker.test.js`
(customer documents travel the same road); `tests/static.test.js` (keep-periods match).
