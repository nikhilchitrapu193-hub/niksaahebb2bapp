# Patch guide — public page check-up (18 Dec 2026)

A sweep of every public page for the kind of fault found on the footer. Files only.

## What was checked
| Check | Result |
|---|---|
| Placeholder text anywhere in `web/` | **One left** — the home page's company block (below) |
| Hardcoded phone or email in markup | None left |
| Links between public pages | All resolve |
| Content pages (About, Terms, Privacy, Refund, 5 sector pages) | All 9 published, real text, no filler |
| Help articles | 8 published, across public / customer / driver |
| Other app shells (admin, restaurant, delivery) | No baked-in company details |

## What was wrong
The home page carried an invented company block in its HTML: a placeholder company name, address,
`FSSAI Lic. No. 00000000000000` and `GSTIN 36XXXXXXXXXXXXX`. A browser replaces it from your settings
a moment after loading, so you would rarely see it — but the raw HTML is what a search engine indexes,
what shows on a slow connection before the script runs, and what stays if the data call fails. A made-up
GSTIN is not something to have sitting in a page that customers and crawlers read.

Fixed the same way as the contact block: empty, filled from Settings, nothing invented.

## The guard
`tests/static.test.js` now fails the build if any shipped page contains a placeholder company name,
address, phone, `example.com` address, an all-X GSTIN or an all-zero FSSAI number. This class of fault
cannot come back quietly.

## What this cannot fix — your company details are blank
`company_settings` has no address, phone, email, GSTIN, FSSAI or support contacts. Consequences:
* The website footer shows no contact details at all.
* **Invoices print with your company name and nothing else** — no address, no GSTIN. A customer claiming
  input tax credit needs the seller's GSTIN and address on the invoice.

Fill in Admin → Settings → Company, and Settings → Notifications → Support channels.

## Checks
`npm test` 206/206 · `atlas:check` OK · `check:security` OK · `check:deps` 0 vulnerabilities.

## Push
```
git checkout preview
git add -A
git commit -m "fix: remove invented company details from the home page, and guard against them returning"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```
