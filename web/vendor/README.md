# vendor/

Third-party code that is committed to the repo on purpose, so the app runs
with no CDN and no build step, and a CDN outage or compromise can't affect you.

| File          | Package                  | Version | Source |
|---------------|--------------------------|---------|--------|
| supabase.js   | @supabase/supabase-js    | 2.117.2 | `dist/umd/supabase.js` from the npm package (MIT licence) |

**SHA-256 of `supabase.js`:** `59d39487c3589843b410322d8a3d562ce022aba1e5ccb16898ef3fb2a0da2ecd`

That is the checksum of the file exactly as published on npm, checked on 23 Dec 2026 by downloading
`@supabase/supabase-js@2.117.2` and comparing. `npm test` recomputes it on every run (ignoring Windows
line endings, which git may add on checkout) and fails if the file is anything else. This file runs on
every page with the full power of the page, so a change to it has to be a decision, not an accident.

It is loaded with a plain `<script>` tag and exposes `window.supabase`.

## Upgrading
```bash
mkdir /tmp/sb && cd /tmp/sb && npm init -y && npm install @supabase/supabase-js
cp node_modules/@supabase/supabase-js/dist/umd/supabase.js <repo>/web/vendor/supabase.js
```
Update the version **and the SHA-256** above, then run the test suite (`npm test`).
To get the checksum of the new file: `certutil -hashfile web\vendor\supabase.js SHA256` (Windows) or
`sha256sum web/vendor/supabase.js` (Mac / Linux). If the two differ only because of line endings, the
test tells you the value it computed.
