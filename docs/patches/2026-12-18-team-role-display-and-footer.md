# Patch guide — the Team screen told the truth about roles, and the footer stopped inventing contacts (18 Dec 2026)

Files only. No database change, no Edge Function change.

## 1. A driver appeared to be a Super admin — and could have become one

The Team screen's team-role list deliberately leaves out `driver`, because you do not assign that
from there. A driver's real role is therefore not in the list, so the browser fell back to showing the
**first** option, which is "Super admin". The same happened to a customer account, which showed
"Support agent".

That was alarming to read, and it was not only cosmetic. Saving a row sent whatever that box was
showing, so switching a driver's app to **admin** and pressing Save would have made them a
**super admin** — silently, without anyone choosing it. Only a super admin could do it, and the audit
log would have recorded it, but nobody would have meant to.

**Fixed:**
* A role that is not an admin role is shown as itself — "Driver — delivery app", or "No admin role" —
  and the box stays closed.
* Moving someone into the admin app clears the box, so a team role has to be chosen.
* Saving without a chosen role refuses, with a message.

## 2. The home page showed a phone number and an email that do not exist

`help@example.com` and `+91 00000 00000` sat in the footer of the live site. They were meant to be
replaced from Settings → Notifications → Support channels, and that code does run — but your support
phone, email and WhatsApp are all empty, so it had nothing to put there and left the placeholders
showing.

**Fixed:** the footer is empty and hidden until real details exist. An invented address shown to
customers is worse than none.

**This one needs you:** fill in Settings → Notifications → Support channels. Until you do, the
website shows no contact details at all — which is correct, but not helpful to a customer.

While you are there, the company address, GSTIN and FSSAI are also blank, and those print on invoices.

## Files
| File | Change |
|---|---|
| `web/js/pages/admin/team.js` | Real role shown; promotion clears the box; save refuses without a role |
| `web/index.html` | The invented contact details removed |
| `web/js/pages/page.js` | The contact block hides itself when there is nothing to show |
| `tests/pages.test.js` | 3 tests: the driver's row, the promotion path, the empty footer |
| `appatlas/annotations/admin-team.yaml`, `docs/appatlas/out/*` | Knowledge Base |

## Checks
`npm test` 205/205 · `atlas:check` OK · `check:security` OK · `check:deps` 0 vulnerabilities.

## Push
```
git checkout preview
git add -A
git commit -m "fix: show real team roles on the Team screen; stop showing invented contact details"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```
