# Patch guide — Knowledge Base refreshed from the live database (14 Dec 2026, seventh patch)

No code change, no database change. Data and guides only.

## What was refreshed
| File | From | What changed |
|---|---|---|
| `appatlas/live-state.json` | The live database (same query as `supabase/tests/appatlas_snapshot.sql`) and the Edge Function list | Was the 30 Oct snapshot: 24 migrations, 60 tables, 156 functions, 4 Edge Functions. Now 30 migrations, 61 tables, 160 function names (161 with overloads), 92 policies, 80 triggers, 109 permission rows, 5 Edge Functions |
| `tests/fixtures/live-schema.json` | The live database (same query as `supabase/tests/schema_snapshot.sql`) | Regenerated. The hand-kept copy differed from live in one line only (a foreign key, `outlets.hold_set_by`) |
| 13 guides in `appatlas/annotations/` | Today's six patches | Team (add with a password, Set password, Change email), Customers (delivery hold), Orders (delivery code for staff, Assign drivers permission), Roles, Payments (WhatsApp reminder), Knowledge Base (private files), customer Orders and the Delivery app (delivery code), Trips (hold message), Edge Functions, invoice / statement / PO pages (Back) |
| `docs/appatlas/out/` | `npm run atlas` | The committed copy of the built Knowledge Base, rebuilt |
| `CLAUDE.md` | — | "Current build state" rewritten for 14 Dec 2026 |

## What the Repo vs live page now says
30 migrations in the repo: 29 applied, 1 applied by hand (`super_admin_reset`, superseded by `ops_fixes`), 0 not applied.
1 live-only row (`customer_organisation_v2`, an empty marker).

## Checks on the live snapshot
Every table has row-level security on. Every SECURITY DEFINER function sets `search_path`.

## Still drafts
All 60 guides are still marked *draft*: they were written by AI and no person has reviewed them. To mark one reviewed:
`node tools/appatlas/cli.js review <feature-id> --by "Your name"`.

## Tests
`npm test` 197 / 197. `npm run atlas:check`: no stale or invalid annotations.
