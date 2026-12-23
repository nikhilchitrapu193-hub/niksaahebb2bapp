# ADR 0031 — An enforced content security policy, with one hashed exception

**Date:** 23 December 2026 · **Status:** accepted

## Context
Every value shown in the app goes through an escaping template helper, and tests check it. That is one
layer. If it ever fails — a missed escape, a compromised file — nothing stopped an injected script from
running with the signed-in person's session, or from sending what it read to another server.

## Decision
`web/_headers` now sends an enforced `Content-Security-Policy` on every page:

| Directive | Allows | Why |
|---|---|---|
| `script-src` | this site's files + one hash | No inline scripts, no `onclick=`, no `eval`, no outside scripts |
| `style-src` | this site's files + inline styles | The templates use `style=""` throughout; rewriting them all buys little |
| `connect-src` | this site + the Supabase project | A script that did get in could not send data anywhere else |
| `img-src` | this site, `data:`, `blob:`, Supabase storage | The two-step QR code, photo previews, product photos |
| `frame-src` | this site, `blob:` | The Knowledge Base opens as a `blob:` page inside the admin app |
| `object-src`, `base-uri`, `form-action`, `frame-ancestors` | none / self | The usual bypass routes, closed |

**The one inline script** is the Knowledge Base viewer. It is opened as a `blob:` page (an iframe cannot
send the session token the files are guarded by), and a `blob:` page inherits the policy of the page that
opened it. Its script is static — the data sits beside it in an inert JSON block — so it is allowed by its
SHA-256 hash and nothing else inline is. `npm run atlas` rewrites the hash whenever the viewer's code
changes; `npm run atlas:check` and `npm test` both fail if the two drift.

The three `onclick="print()"` buttons became `data-print`, wired by `back.js`.

## How it was tested
In headless Chrome against the dev server, which now sends the real `web/_headers`: all 56 pages and
screens of the three apps loaded with **zero** refusals, the Knowledge Base rendered inside its frame, and
five attacks attempted on the home page were all blocked — an inline script, an inline event handler, a
`javascript:` link, a fetch to another site, and `eval`.

That run used a stand-in for Supabase (the sandbox cannot reach the real one), so two things are **not**
verified until a real session: a sign-in and a photo upload against the live project. Both use only the
Supabase host the policy already allows.

## Consequences
* **Online payments:** Razorpay is off (`razorpayKeyId` is empty) and its hosts are *not* in the policy.
  Before switching payments on, add them — the note at the top of `web/_headers` lists which, and a test
  fails if a key is set without them.
* **Anything refused is reported**: `errors.js` listens for policy violations and writes them to
  Audit log → App errors. That is the first place to look if a screen ever breaks after a change here.
* **The dev server sends the same headers** (`scripts/headers-file.js`), so a screen the policy would
  break breaks locally first.
* `style-src 'unsafe-inline'` remains. It allows injected *styles*, not scripts; tightening it means
  removing every `style=""` from the templates.
