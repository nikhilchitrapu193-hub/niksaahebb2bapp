# ADR 0037 — A backup of uploaded files, and a staging copy that cannot reach production

**Date:** 23 December 2026 · **Status:** accepted · **Workflows:** files-backup.yml, staging.yml

## Files backup
The nightly backup holds database rows. Uploaded photos and documents live in Supabase Storage and are
in no database dump. `scripts/storage-files.js` copies every file in every bucket out with a manifest
(size and SHA-256 of each); `.github/workflows/files-backup.yml` runs it weekly, encrypts the bundle with
the same passphrase as the database backup, keeps five copies (35 days), then decrypts its own output
and checks every file against the manifest. Restore needs the project host typed out
(`--confirm <host>`) and refuses a copy that fails its own check.

It needs one new secret, `SUPABASE_SERVICE_KEY`, because only a secret key can read private buckets. It
does nothing while the repository is public. A free private repository has 500 MB for stored artifacts:
the run warns from 80 MB a week, which is when these copies should move elsewhere.

## Staging
**The backend is chosen by the address.** `config.js` lists `production` and `staging`;
`environmentFor(hostname)` picks staging only for an address beginning `staging.` or `staging-`
(Cloudflare Pages publishes a branch named `staging` at `staging.<project>.pages.dev`). There is no
switch to forget to switch back.

**A staging address never falls back to production.** While the staging entry is blank, the page stops
with "no staging database is connected". A staging copy wears a strip across the top of every page.

**The staging database is built from the repository** by `scripts/apply-migrations.sh`
(`.github/workflows/staging.yml`): every migration in order, each in a transaction, then the safeguard
check. It refuses production three ways: the address contains the production reference (read from
`config.js`), equals `SUPABASE_DB_URL`, or holds the app without the "staging" marker the script itself
writes on first run. Before the first migration it gives new tables and functions the same starting
privileges the production project has, so a migration behaves the same in both.

## Not decided here
Where the staging project lives. Supabase's free plan allows two running projects per person and both
are in use, so a third needs one of: pausing another project while staging is used, a project under the
second founder's login, or a paid plan. `docs/staging.md` covers each. Until then everything above is
built, tested against a local database, and switched off.
