# Patch guide — delivery hold, logins without email, private Knowledge Base (14 Dec 2026, third patch)

Follows `2026-12-14-operations-fixes.md` (live). See "Live status" at the end for what is already applied.

## What is new

| Asked | What you get |
|---|---|
| Hold deliveries to a location until paid, with the choice of blocking new orders, dispatch, or both | Customers → Account → outlet → **Hold** (super admin). Two ticks and a reason; untick both to release. The customer sees a banner with the reason. Migration 028, ADR 0028 |
| Set a password from the app | Team → **Set password** on any row (super admin). The login works at once; no email |
| Avoid invite emails altogether | Team → add a person **with a password**: the login is created at once and no email is sent |
| Reminders without a paid provider | Payments → **Remind on WhatsApp** next to every overdue customer: opens WhatsApp with the message written; you tap Send. The customer app already shows an overdue banner |
| Knowledge Base private | `/appatlas/` is served only to a signed-in role with Knowledge Base: View (Cloudflare Pages Function, checked by the database) |

`user-email` (this morning's function) is replaced by `user-login`, which does both email and password.

## Files

New: `supabase/migrations/20261214000003_delivery_hold.sql`, `supabase/functions/user-login/index.ts`,
`functions/appatlas/_middleware.js`, `docs/adr/0028-delivery-hold-and-private-atlas.md`, this file.

Removed: `supabase/functions/user-email/` (delete the folder).

Changed: `supabase/functions/invite-staff/index.ts`, `web/js/core/api.js`, `web/js/pages/admin/atlas.js`,
`web/js/pages/admin/customers.js`, `web/js/pages/admin/payments.js`, `web/js/pages/admin/team.js`,
`web/js/pages/restaurant/main.js`, `supabase/tests/security_test.sql`, `tests/pages.test.js`, `tests/static.test.js`,
`tests/fixtures/live-schema.json`, `appatlas/troubleshooting.yaml`, `docs/api.md`, `docs/roles.md`, `docs/runbook.md`,
`docs/deployment.md`, `docs/adr/README.md`, `CLAUDE.md`.

## Order to go live

1. Migration `20261214000003_delivery_hold.sql` and the Edge Functions `user-login` and `invite-staff` **first** (done, see Live status).
2. Then delete `supabase/functions/user-email/` locally, unzip the patch, commit and push to `preview`.
3. In Cloudflare → Workers & Pages → fresh-supply → Settings → Builds: the **root directory must be `/`** so the
   `functions/` folder is found.
4. Check in a private window: `https://www.freshsupply.dpdns.org/appatlas/out/knowledge-graph.json` must answer
   `401` with "Sign in…", not JSON. Then signed in as super admin: Knowledge Base opens.
5. Check: Team → Set password on a test login and sign in with it; add a test person with a password; Customers →
   Account → Hold on a test outlet, try to order as that customer, release.
6. GitHub → repository Settings → General → Danger zone → **Change visibility → Private**.

## Test results

* `npm test`: 191 / 191 (6 new). `npm run atlas:check`: OK.
* `security_test.sql` on a clean local Postgres 16 with all 28 migrations: 324 PASS, 0 FAIL (4 new, T70a–d).
* The `/appatlas/` guard is unit-tested (no token 401, no permission 403, allowed 200), but it has **not run on
  Cloudflare**; step 4 is the real check. `user-login` and the changed `invite-staff` have not handled a real request.

## Not built

* Automatic WhatsApp messages (needs a paid business API). The reminder is a tap-to-send link.
* Automatic SMS / email reminders stay queued until a provider and a scheduler are set.
* Moving the delivery code out of the order row (a driver can read it through the API).
* Customer members invited with a password (owners still invite members by email; staff can then Set password).

## Live status (14 Dec 2026, 11:50 IST)

* Done: migration 028 applied (log name `delivery_hold`); `user-login` v1 and `invite-staff` v4 deployed. The site as
  it is today keeps working with them.
* To do: steps 2 to 6 above (push, Cloudflare root directory, the 401 check, the screen checks, make the repo private),
  then delete the old `user-email` function in Supabase → Edge Functions.
