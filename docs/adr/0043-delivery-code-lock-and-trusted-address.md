# ADR 0043 — A delivery code that cannot be guessed, and one trusted header for the address

**Date:** 28 December 2026 · **Status:** accepted · **Migration:** 044

## Context
A desk audit on 25 December 2026 raised two findings, and the owner asked for both to be fixed.

**The delivery code.** The code proves the customer received the goods: a driver cannot mark an order delivered
without it (ADR 0016, migrations 029 and 030). It was four digits from `random()`, and `complete_delivery()` checked
it with no limit on wrong tries. The assigned driver, or anyone with a driver's login, could try all 10,000 codes
through the API in seconds.

**The network address.** `request_ip()` preferred `cf-connecting-ip`, which Cloudflare sets and a caller cannot
forge, then fell back to `x-real-ip` and the first entry of `x-forwarded-for`, which a caller sends as they please.
The wait after wrong passwords, the per-address limits and every address in the logs rest on that function.

## Decision

### 1. Six digits, from the strong random source, made in one place
`new_delivery_code()` is the only thing that makes a code: `ensure_delivery_code()` and `dispatch_trip()` both call
it. It takes 48 random bits from `gen_random_uuid()`, which draws on the server's strong random source. Nobody
signed in can call it. The table accepts six digits and nothing else.

### 2. A wrong code is answered, not raised
The obvious fix does not work: count the wrong try, then `raise exception`. A database function that raises undoes
everything it did in that call, the count included. The count never moves, and a "lock after five" built that way
locks nothing. The audit's own suggested patch had exactly this fault.

So `finish_delivery()` **returns** a wrong code: `{ok: false, reason, message, tries_left}`. The call ends normally,
the count is kept. The fifth wrong code sets `locked_at`. A locked delivery refuses every code, the right one
included, with one fixed answer, so it gives nothing away.

The count lives on the code's own row (`wrong_tries`, `locked_at`), per order. It is not keyed on the caller or
their address: a limit per caller is a limit a second login or a second address steps around.

### 3. The old function tells nobody anything
`complete_delivery()` raised on a wrong code. Anything that still did so would remain an uncounted way to guess. It
could not be dropped either: a page loaded before the update would see "function not found". It keeps its name and
arguments and now raises one sentence, whatever it is given: the page is out of date, open the app again.

### 4. Unlocking is a person's decision
`unlock_delivery_code()`: office staff with `orders:edit` or `fulfilment:edit`, in scope. Those are the people who
can already finish an order without a code (the status button) or with one. A driver cannot. The code stays the
same: the customer still has it, and five wrong guesses rule out five codes in a million. Each wrong try, the lock
and the unlock are written to the change log with the person's name. A lock raises a serious alert; six wrong
codes by one person within an hour raise another (five on one order lock it, so six means more than one order).

### 5. The change log names a code row by its order
Found while building this. `write_audit_log()` names a row by its `id`, then by a column called `code`. For
`order_delivery_codes` that column is the delivery code, so the log would have held the code beside its order. No
such line exists on the live database: no code was issued between 23 December, when the log began to cover that
table, and this fix. The test that was meant to catch it (T74c) matched log lines to codes by the order id, found
none, and passed. It now asks outright.

### 6. One header for the address
`request_ip()` reads `cf-connecting-ip` and nothing else. With no address, the things keyed on it behave as they
already did for "address unknown": the wait after wrong passwords lets the sign-in through, and the limits fall
back to the signed-in person. An alert, *Sign-ins are arriving without a network address*, says so if it happens.

## Order of release: pages first, then the database
This is the reverse of the usual order, and deliberate. The driver app that was live accepted exactly four digits
and called `complete_delivery()`. After this migration codes have six digits and that function refuses. The new
pages work both ways: against the old database they call `complete_delivery()` and take four digits; against the
new one they call `finish_delivery()`. So: push the pages, then apply the migration.

## Why not
* **Keep four digits, add only the lock.** Five tries at a four-digit code is a 1-in-2,000 chance per lock, and
  every unlock gives five more. Six digits make it 1 in 200,000.
* **Lock for an hour, then open by itself.** A driver at the door cannot wait an hour, so a person has to be able
  to unlock anyway; and a lock that clears itself gives a patient guesser five tries an hour for ever.
* **A new code on unlock.** It would need a second message to the customer, and the old code would still be in
  their head. Nothing is gained: five wrong guesses say almost nothing about a six-digit code.
* **Answer with an HTTP error status and still commit** (PostgREST's `response.status`). It would have kept the old
  function's contract, but rests on behaviour that could not be tried from the build environment. The new function
  name needs no such assumption.
* **Fall back to the last entry of `x-forwarded-for`.** Not forgeable, but behind two proxies it is a proxy's
  address, not the caller's. A wrong address in the log is worse than none.

## Consequences
* A delivery can be locked by an honest muddle. The office unlocks it from the order; the alert tells them.
* Office staff with `orders:edit` can still mark an order delivered with no code (the status button). That was
  already so; the code protects against the driver, not the office.
* `finish_delivery()` must never raise on a wrong code. A future edit that "tidies" the answer into an exception
  silently removes the lock. Test T91b fails if the count does not move.
* If Supabase stops passing `cf-connecting-ip` to the database, every address goes blank and the wait after wrong
  passwords stops working. The alert above is the tripwire for that.
* **Not proven until someone signs in after the update:** that the live database does receive `cf-connecting-ip`.
  Supabase's own logs show Cloudflare setting it on every request, and addresses have been recorded since 23
  December through a function that preferred it; neither proves which header supplied them.
