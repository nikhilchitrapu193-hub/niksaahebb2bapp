# Patch guide — Batch B: two-step login and reset guards (18 Dec 2026)

Already applied to the live database and the Edge Functions. **Push this to get the screens.**

## Already live (done, nothing for you to do)
| What | State |
|---|---|
| Migration `two_step_login` (031) | Applied; live log now 31 rows |
| Edge Function `user-login` | v2 — checks two-step |
| Edge Function `invite-staff` | v5 — checks two-step |

Right now it refuses nothing: the gate passes for any account with no authenticator, and nobody has one
yet. It starts protecting your account the moment you scan the QR, which needs these screens.

## What to push
| File | Change |
|---|---|
| `supabase/migrations/20261218000001_two_step_login.sql` | **New.** The record of what was applied |
| `web/js/core/api.js` | Set up, confirm, list and remove the authenticator; `two_step_status` |
| `web/js/core/auth.js` | `twoStepPending()` — does this sign-in still owe a code? |
| `web/js/pages/login.js` | The code screen after the password |
| `web/js/pages/admin/settings.js` | The Two-step login panel and the test-mode switch |
| `web/css/components.css` | QR panel and code box, stacking on a phone |
| `supabase/functions/{user-login,invite-staff}/index.ts` | The deployed source, for the record |
| `scripts/check-security.js` | **New.** `npm run check:security` |
| `package.json`, `package-lock.json` | The three check commands; `ws` advisory fixed |
| `.github/workflows/test.yml` | GitHub now runs the security and dependency checks too |
| `tests/*`, `supabase/tests/*` | 5 page tests, 7 database tests, the authenticator in the fake client |
| `appatlas/*`, `docs/appatlas/out/*` | Knowledge Base brought up to date |
| `docs/runbook.md`, `docs/adr/0029-two-step-login.md`, `CLAUDE.md` | Setup, recovery, the decision |

## Push
```
git checkout preview
git add -A
git commit -m "feat: two-step login for super admin, reset guards, standing security checks"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```

## Then, on the live site
1. Sign in as super admin → **Settings** → **Two-step login** → **Set up two-step login**.
2. Scan with Google Authenticator (or any equivalent) and type the 6-digit code.
3. **Scan the same QR on a second phone** before leaving the screen. That spare is your way back in.
4. Sign out and sign in again: you should now be asked for a code.
5. Try one guarded action (a delivery hold, say) to see it work with the code.
6. Once that is proved, tick **Require two-step for every super admin**.

## What is guarded
Setting another person's password · changing another person's email · inviting staff · holding or
releasing deliveries · changing what a role may do · adding or removing roles · `reset_test_data` · the
two-step and test-mode switches · removing the authenticator.

Untouched: orders, picking, dispatch, delivery, payments, products, prices, stock, purchase orders,
customers, reports, invoices. No picker, driver or customer sees any change.

## Checks
`npm test` 202/202 · `npm run atlas:check` OK · `npm run check:security` OK · `npm run check:deps`
0 vulnerabilities · `supabase/tests/security_test.sql` 335 PASS, 0 FAIL on a clean Postgres 16.

The database tests T73a–T73g prove: nothing refused before enrolling; the hold, the permissions and the
reset all refused once enrolled without a code; all three allowed with the code; the service key still
passes so the Edge Functions work; the switch makes it compulsory; test mode off disables the reset.

## If it goes wrong
The gate is reversible without touching data:
```sql
drop trigger if exists two_step_role_permissions on public.role_permissions;
drop trigger if exists two_step_team_roles on public.team_roles;
drop trigger if exists two_step_company_settings on public.company_settings;
-- and re-create set_outlet_hold / reset_test_data from migration 027 and 028 without the guard line
```
The Edge Functions can be redeployed from their previous versions (user-login v1, invite-staff v4).

## Still to come
Batch C (logging gaps, login events, the append-only audit log, the watchlist and alerts) — `check:security`
already says the audit log is not yet append-only, and will stop saying so once Batch C lands.
