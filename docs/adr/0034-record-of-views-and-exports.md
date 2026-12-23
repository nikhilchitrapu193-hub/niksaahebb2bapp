# ADR 0034 — A record of who looked and who exported, kept by the app itself

**Date:** 23 December 2026 · **Status:** accepted · **Migration:** 036

## Context
The change log records every change. It never recorded a look: staff could open every customer, export
the list and leave no trace. India's DPDP Rules 2025 ask for exactly that trace — rule 6(1)(c), "visibility
on the accessing of such personal data, through appropriate logs, monitoring and review" — and for logs to
be kept a year (rules 6(1)(e) and 8(3)).

## Decision
`access_log` gets one line per **screen** with people's details opened, per **record or private file**
opened, and per **export or print-out**, by staff of the admin app. It is written only through
`log_access()` and read by people with `audit:view` (Audit log → Views & exports).

The admin app reports from three central places, so no page has to remember to:

| Where | What it reports |
|---|---|
| The screen router (`admin/main.js` → `noteScreen`) | Every admin screen is in one of two lists in `core/access-log.js`: it shows people's details, or it does not. A test fails on a screen in neither |
| The export helper (`core/csv.js` → `onDownload`) | Every CSV or file download, with the number of rows |
| The private-file links (`core/api.js`) | Every delivery photo, loading photo, purchase bill and customer document opened |

plus the browser's "about to print" event, and `noteRecord()` where one record opens in a pop-up (an
order, a ticket). The same screen or record within ten minutes counts once. Three alerts read the table:
eight exports in an hour by one person (serious), an export outside working hours, forty records opened
in an hour.

## What it cannot do, and why
**It records use of the app, not use of the database.** A member of staff who signs in and then queries
the database service with their own tools reads only what their role allows, but leaves no line.

Closing that gap on this stack is not a small step:
* A table read arrives as a GET, and the database serves GETs in **read-only** mode: neither a policy nor
  the API's pre-request hook can write a log line during one (Supabase's own rate-limit example says the
  same: it can only count POST, PUT, PATCH and DELETE).
* Routing every read of customers, orders and staff through server functions would make them loggable,
  and is a rewrite of the admin app's data layer.
* A log drain that captures every query is a paid add-on.

So: the record is honest about what it is, the screen says so in words, and the things that stop a
determined insider remain row-level security (they cannot read outside their role) and the change log
(they cannot change anything unseen).

## Consequences
* A new admin screen must be classified, or `npm test` fails.
* The table is a log: kept 400 days by the nightly housekeeping, never editable by anyone signed in.
* Customers and drivers are not recorded: they see only their own records.
