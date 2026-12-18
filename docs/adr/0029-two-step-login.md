# ADR 0029 — Two-step login, and no recovery codes

**Date:** 18 December 2026 · **Status:** accepted

## Context
The super-admin account can set any person's password, change any person's email, invite staff, hold
deliveries to a customer, change what every role may do, and erase the transactional data. Until now a
password was the only thing standing in front of all of that.

Supabase Auth provides authenticator-app login (TOTP) free on every plan: it issues the QR code, checks
the 6-digit code, and marks the session's token `aal2` once the code is accepted. Supabase's own
leaked-password checking and organisation-wide enforcement are paid features; this is not.

## Decision
1. **The code step is enforced in the database, not the app.** `two_step_ok()` reads the `aal` marker from
   the caller's token; triggers and the two super-admin functions call `require_two_step()` and refuse
   without it. Hiding a button would not stop anybody calling the database directly with a stolen
   password; this does.
2. **The gate passes for an account with no authenticator set up.** The alternative — refuse everyone
   until they enrol — would have locked the only super admin out of the screen where enrolling happens,
   the day it shipped. Compulsion comes from a switch (`company_settings.require_two_step`) that is turned
   on *after* enrolling.
3. **The Edge Functions ask the database with the caller's own token.** `user-login` and `invite-staff`
   act with the service key, so the database cannot see who asked. Rather than reimplement the rule in
   TypeScript, each opens a second connection carrying the caller's token and calls `require_two_step()`.
   One rule, one wording, one place to change it.
4. **No recovery codes in the app.** Recovery is a spare device enrolled from the same QR, and failing
   that, clearing the factor from the Supabase dashboard, which is protected by its own two-factor.

## Why no recovery codes
A recovery code is, by design, a way past the second step using only something typed — the exact hole the
second step closes. With a single super admin who already holds protected dashboard access, printed codes
would add a bypass to guard against a situation the dashboard already covers.

This is a judgement, not a certainty. If the dashboard route ever proves too slow in a real lock-out, the
reversal is small: ten single-use codes, stored only as hashes, each use rate-limited, audited and
emailed. Revisit it then, with the reason written down.

## Consequences
- A stolen super-admin password can no longer change logins, roles or holds, or wipe the data.
- A lost phone with no spare means a trip to the Supabase dashboard. Documented in `docs/runbook.md`.
- Removing the authenticator is itself gated, so the second step cannot be taken away by a password alone.
  The removal call is guarded in the app; Supabase Auth owns the endpoint, so confirm its own behaviour
  when testing on the live site.
- Daily operations are untouched: no picker, driver or customer sees any change.
