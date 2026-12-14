# Patch guide — a way back on every page, phone and desktop (14 Dec 2026, sixth patch)

No database change. Front-end files only.

## What was checked and what was found

| Where | Before | Now |
|---|---|---|
| Invoice, statement, purchase order (open in a new tab) | The Back button called `history.back()`, which does nothing in a new tab: on a phone there was no way out | Back closes the tab and returns to the app; if the browser will not close it, it opens the page you came from |
| Pop-ups (order detail, forms, confirmations) and the cart panel | Only × / Escape. The phone's back button left the screen or the app instead of closing the pop-up | Back closes the top pop-up and stays on the screen; × still works and tidies the history |
| Admin, customer and delivery apps | No Back button; on phones the menu showed one tab at a time | A Back arrow at the left of every header. On phones the menu has its own row, several tabs visible, the rest scroll sideways |
| Reset-password page | No link anywhere | "Back to sign in" |
| Content pages (About, Terms, sector pages) | Only the logo led home | A "Back" link above the title |
| Login pages | Already had "Home" and "Back to sign in" | Unchanged |
| Photos and documents opened in a new tab (bills, FSSAI / GST files, maps, WhatsApp) | The browser's own tab | Unchanged: these are not our pages, so the browser's or phone's own controls apply |

## Files
New: `web/js/core/back.js`, this file.
Changed: `web/js/core/ui.js` (`closeOnBack`, used by `openModal`), `web/js/core/shell.js`, `web/css/components.css`,
`web/invoice.html`, `web/po.html`, `web/statement.html`, `web/js/pages/invoice.js`, `web/js/pages/po.js`,
`web/js/pages/statement.js`, `web/js/pages/page.js`, `web/js/pages/reset.js`, `web/js/pages/restaurant/main.js`,
`tests/pages.test.js`, `tests/static.test.js`, `tests/helpers/dom.js`, `docs/code-rules.md` (new rule 6a), `AGENTS.md`,
`CLAUDE.md`.

## Tests
* `npm test`: 197 / 197 (3 new).
* In headless Chrome at 390 px and 1280 px, with the real `ui.js` and `shell.js`: Back closes a pop-up and keeps the
  screen; × closes it and removes its history entry; with two pop-ups Back closes only the top one; closing a child
  keeps its parent; closing a pop-up and going to another screen at once keeps the new screen; the Back button is
  41 × 40 px and visible at both widths.
* Not tested: a real phone (Android back button, iPhone swipe-back), and the close-the-tab behaviour of the invoice
  page on a phone browser. Please try both.
