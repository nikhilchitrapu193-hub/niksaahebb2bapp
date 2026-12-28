# Patch — 25 December 2026 — One super admin can remove another person's two-step login

Asked for on 25 December ("if one super admin loses access, can another super admin help him gain access?").
Decision record: ADR 0042.

## Where things stand (25 Dec, 02:05 India time)
| | State |
|---|---|
| Migration 043 (this patch) | **Live.** Applied on 25 Dec at 01:51 India time, on the third attempt. The first was stopped by the assistant's own safety check, because the request had not itself asked for a database change. The second was asked for ("apply"), but Supabase's confirmation could not be shown in the phone app and was cancelled; nothing ran. After the third, the live database matches the tested copy on every fingerprint (functions, policy rules, columns, grants, triggers, row security); 43 migrations, 72 tables, 227 functions; its own safeguards check reports nothing |
| The front end | **Pushed** on 25 Dec at 01:48 (`889769e`, merged to `main` as `16c51ad`), three minutes before the database update. Every file on GitHub equals the tested one |
| GitHub's check on that push | **Expected red on the security check.** At 01:48 the files said, correctly, that 043 was not live. The record files in the follow-up zip say it is, and turn it green |
| Still to push | The follow-up zip `fresh-supply-remove-two-step-records.zip`: the record of the live database, the schema record, `CLAUDE.md`, the snapshot query, this guide and the rebuilt Knowledge Base. No screen or database change |

## To finish
**Unzip the follow-up zip over the project and push** (commands at the end). That is all.

## What to expect in the app
Nothing new shows yet, and that is correct. **Remove two-step** appears only on the row of another person who has
two-step login, and today only your own account has it. Your own row on the Team screen now reads "two-step
login on". The button appears on Saaheb's row once he has set his up, and on yours when he looks.

## What was built
**Team → a person's row → Remove two-step.** For someone who has lost the phone with their authenticator app.

* It shows only to a super admin, only on another person's row, and only when that person has two-step login on.
  The row now says "two-step login on" for those who have it.
* **The helper must be signed in with their own authenticator code.** The database refuses a password alone, and
  refuses an account that has no two-step login of its own. Without that rule, one stolen password would be
  enough to strip the second step from every other account.
* It also refuses a session that has been ended, and an account whose own authenticator was removed in the last
  hour, even though the sign-in token of either still looks valid for up to an hour.
* It cannot be used on yourself. Your own is removed under Settings → Two-step login, with your own code.
* The person's authenticator is removed and they are signed out on every device. They sign in with their password
  and set two-step login up again.
* One line in the change log names both people. A serious alert, *A super admin removed someone else's two-step
  login*, appears on the dashboard and goes out by email when alert emails are on.
* Five an hour at most.

## What this means for the two of you
**A super admin without two-step login can rescue nobody.** Today only Nikhil has it, so today this button can
rescue nobody: Saaheb has nothing to remove, and Saaheb cannot remove Nikhil's. Once Saaheb sets his up, each can
rescue the other. Until then a lost phone still means the spare phone or the Supabase dashboard.

If the phone was stolen and not just lost, press **Set password** on the person's row first and tell them the new
one by voice. A phone often has the password saved, and after the removal the password alone opens the account.

## Changed from what was announced, and why
Two checks were added during testing. The announcement said "the helper must be signed in with their own
authenticator code". A sign-in token is honoured for up to an hour after it is issued, so that rule alone left
two gaps: an account whose own authenticator had just been removed could have removed the remover's, and a
session ended with **End session** could still have done this for the rest of the hour. Both are now refused.

## Found on the way and fixed
| What | Why it mattered |
|---|---|
| Database test T83c failed when the suite was run between 11 pm and 6 am India time | The exports it creates also counted as "outside working hours", so two alerts were held back where it expected one. The test now sets the hours it needs. Not a fault in the app |
| Database test T84b failed about one run in three | Which five orders it picked varied from run to run, and one could already have a photo change on record. It now counts before and after. Not a fault in the app |
| The runbook said `npm test` runs 244 tests | It runs 306 |
| The query that takes the record of the live database dated it by the database's clock, which is UTC | Taken between midnight and 5:30 am India time it carried yesterday's date, and `npm run check:security` would then call a fresh record stale. It now uses the India date, like the migration file names |

Both test faults were mine, from 23 December. Anyone who pasted the suite into the SQL editor at night would have
seen a red line with nothing wrong behind it.

## Files
```
supabase/migrations/20261225000001_two_step_recovery.sql      new: two_step_users(), remove_two_step_for(), the alert
supabase/tests/security_test.sql                              T90 a–d (416 checks); T83c and T84b made steady
web/js/core/api.js                                            listTwoStepUsers(), removeTwoStepFor()
web/js/pages/admin/team.js                                    the note, the button, the dialog
web/js/pages/admin/audit.js                                   change-log wording for two-step events
tests/pages.test.js, tests/unit.test.js                       5 new tests (306)
tests/fixtures/live-schema.json                               built from migrations 001–043; the live database matches it
appatlas/live-state.json                                      the record of the live database, refreshed after 043
supabase/tests/appatlas_snapshot.sql                          dates the record in India time
docs/adr/0042-removing-someone-elses-two-step-login.md        new, and the index
docs/runbook.md, docs/api.md, docs/roles.md, docs/testing.md  the recovery route, the alert, the calls, who may, the tests
README.md, AGENTS.md, CLAUDE.md                               counts, rule 34, build state
appatlas/annotations/{admin-team,admin-settings,admin-audit,infra-supabase-auth,page-login}.yaml
appatlas/troubleshooting.yaml                                 2 new entries (71)
docs/appatlas/out/                                            Knowledge Base rebuilt
docs/patches/2026-12-25-remove-two-step.md                    this file
```

## Checked
* Database suite: 416 pass, 0 fail, on a database built from scratch (43 migrations) and on a copy of the live
  state with 043 applied in one transaction. Five runs in a row, all green.
* The rehearsed copy equals the from-scratch build: functions, policy rules, columns and grants have the same
  fingerprints; `security_guard()` returns nothing.
* Seven deliberate faults in the new function (password alone accepted, no authenticator needed, ended session
  accepted, somebody else's session accepted, usable on yourself, no hourly limit, open to anyone signed in): the
  tests caught every one. Four deliberate faults in the Team screen: caught.
* `npm test` 306 pass · Knowledge Base check OK (64 guides) · 0 known vulnerabilities · 56 pages and screens in a
  real browser under the security policy: 0 violations, 0 script errors.
* After the apply, read from the live database: the function fingerprint equals the from-scratch build's
  (`3962d35f…`, 227); policy rules, columns, grants, triggers and row security equal as well; a visitor with no
  login can call neither new function; the alerts list still answers (the same five alerts as before); the timed
  jobs ran at 01:50 and succeeded; the five server functions are unchanged.
* What was pushed at 01:48, fetched from GitHub and compared file by file with the tested version: identical
  (two older files differ in line endings only, as before).

## Not verified
* **No person has pressed the button.** The removal has run only in tests: database tests against a stand-in for
  Supabase's own login tables, screen tests against a fake client. Supabase's tables were inspected on the live
  database (what references a factor, who may delete), but the first real use is the real test. A two-minute
  drill once Saaheb has enrolled: Nikhil removes Saaheb's, Saaheb sets it up again.
* GitHub's own check results cannot be read from here. Nor can the live pages: the site's robots.txt turns the
  assistant's reader away, as asked. Cloudflare normally publishes a push within a minute or two.

## Push (the follow-up zip)
```
git checkout preview
git rm -r tests/web tests/docs tests/supabase tests/tests tests/AGENTS.md tests/CLAUDE.md
git add -A
git commit -m "docs: migration 043 is live; records refreshed; stray copies under tests removed"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```
The second line removes 35 stray files under `tests/`, left from a patch once unzipped into the wrong folder
(open since 24 December). Tried on a copy of exactly this push: all 306 tests and every check pass without them.
Leave that line out to keep them.
