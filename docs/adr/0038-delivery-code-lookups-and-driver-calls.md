# ADR 0038 — A delivery code is looked up, not listed; a driver asks for the number at the tap

**Date:** 24 December 2026 · **Status:** accepted · **Migration:** 039

## Context
The 4-digit delivery code (six digits since ADR 0043) proves a delivery reached the customer. Migration 029 kept it away from drivers, but
every office user with `orders:view` could read every code in their scope straight off the Orders list, and nothing
recorded that they had. A code read by the wrong person and passed to a driver defeats the check.

The driver app printed the customer's phone number on every assigned order, from the moment of assignment and for
as long as the order stayed assigned, which was for ever. Hiding the number completely would stop a driver calling
from the gate. Masked numbers (the driver dials a relay number) need a paid telephony service, and this project
uses no paid services for now.

## Decision
**The code.** The policy on `order_delivery_codes` now returns a row to the customer who owns the order and to
nobody else. Office staff call `reveal_delivery_code(order)`. It answers only for an order in the caller's scope
that is **out for delivery**, and every call writes a line to the record of views (ADR 0034): who, which order,
when, from where. Five look-ups by one person within an hour raise a serious alert.

**The number.** The driver app no longer reads `contact_phone`. Call and WhatsApp are buttons, shown only while the
order is out for delivery. The tap calls `delivery_contact(order, channel)`, which answers only the assigned driver,
only while the order is out, at most 60 times an hour, and writes a line for each tap. The button then becomes an
ordinary link. Fifteen numbers opened by one driver within an hour raise an alert. The trip list, which the driver
app also loads, no longer asks for customer numbers at all.

**Old deliveries.** A driver sees an assigned order until 24 hours after it was delivered or cancelled, then no
longer. Office staff see all of them as before.

## While the database is one update behind
Pages and database are released separately. If the pages arrive first, `reveal_delivery_code` and
`delivery_contact` do not exist yet. `web/js/core/api.js` then falls back to the order row, exactly as before 039,
and the Orders pop-up says the look-up was **not recorded**. The fallback fires only when the database answers
"no such function" (`PGRST202`); any other refusal is shown to the user. Once 039 is applied it can never fire.

## What this does not do
* Row security works on whole rows. A driver who queries the database with their own tools, instead of the app,
  can still read the number on an order assigned to them that is not yet finished. They cannot read anyone
  else's, and nothing after the 24 hours. Closing this fully means moving the number to its own table.
* A look-up that is recorded is not a look-up that is prevented. The record and the alert are the control.
* The number is real, not masked. Masking needs a paid telephony provider (`docs/build-roadmap.md`).

## Tests
SQL suite T85a–d; `tests/pages.test.js` (driver and Orders tests, including the one-update-behind cases);
`tests/static.test.js` ("the driver app never puts the customer's number on the page…").
