---
name: fs-security-check
description: Run the Fresh Supply security checklist on the current changes — RLS, grants, permission and scope checks, secrets, escaping — and the SQL security test. Use before finishing any change that touches supabase/ or api.js, or /fs-security-check.
---

# Security check

The database is the only security boundary in this app (docs/architecture.md). Walk this list against the diff; answer each item with the file and line that proves it, or "N/A".

## Migrations
- [ ] Every new table: `enable row level security`; `revoke all on <table> from anon` unless the public site must read it (then a `for select to anon` policy with an explicit `using`).
- [ ] Every write path is either a `security definer` function or a policy whose `using` / `with check` calls `has_permission()` (and `in_my_scope()` for rows with a city / warehouse).
- [ ] Every function: `set search_path = ''`, fully qualified names, caller checked in its first lines, `revoke execute ... from public, anon` and `grant ... to authenticated` (anon only for the public pin-code style helpers).
- [ ] Nothing the browser sends decides price, role, stock, status or permission. Prices come from `products`, roles change only through `admin_set_team_member` / `admin_set_user_role`, stock only through `apply_stock_movement`.
- [ ] Rows are locked (`for update`) before a check-then-write (stock, order status, customer status).
- [ ] Replaced functions with a new signature are renamed `*_legacy` and revoked; applied migrations are untouched.
- [ ] New sensitive tables (costs, margins, audit) are never granted to anon and never readable by customers.
- [ ] Every new table has a change-log trigger (`write_audit_log`) — or its name was added, with the reason, to the lists at the top of `security_guard()` in the same migration. `select * from public.security_guard();` returns no rows.
- [ ] A value cast out of `audit_log.changes` (in `security_alerts()` or anywhere) is guarded by CASE, and test T75r has a malformed row for it.

## Browser
- [ ] Pages import only `api.js` (grep `from '../core/supabase.js'` outside core/ → must be empty).
- [ ] All markup goes through `html``` (grep `innerHTML =` outside ui.js → must be empty).
- [ ] No `sb_secret_`, `service_role` or private key in `web/` (`tests/static.test.js` checks this).
- [ ] Buttons hidden with `can()` have a matching SQL check; the UI is never the only gate.
- [ ] Nothing the content security policy refuses: no inline `<script>`, no `on…=` attribute in HTML or templates, no `javascript:` link, no `eval`, nothing loaded from another host (`web/_headers`, ADR 0031). A new outside host is added to the policy deliberately; never `'unsafe-inline'` / `'unsafe-eval'` in `script-src`.
- [ ] Uploads go through the `api.js` helpers (they call `assertFileContent`), never `supabase.storage` from a page.
- [ ] A screen registers `on(container, …)` once and redraws through an inner `draw()`.

## Run
1. `npm run check:all` — tests, Knowledge Base, security snapshot and dependencies, all green. (`check:security` is red while a migration in the repo is not live: say so, do not work around it.)
2. `supabase/tests/security_test.sql` in the Supabase SQL editor (or locally after `local_postgres_stub.sql`): every line starts with PASS. Add a T-check for each new rule, including a negative one (wrong role refused).

Report: the checklist with evidence, the two test results, and anything you could not verify.
