# Patch guide — Encrypted nightly backup and the launch checklist (18 Dec 2026)

Files only: no database change, no Edge Function change. Nothing runs until you add two secrets.

## What this adds
| File | What it does |
|---|---|
| `.github/workflows/backup.yml` | **New.** Nightly encrypted backup, then restores it into a throwaway database and counts the rows |
| `scripts/check-launch.js` | **New.** `npm run check:launch` — the go-live checklist, checking itself where it can |
| `package.json` | The `check:launch` command |
| `docs/runbook.md` | Setting up the backup, and the exact restore steps |

## Why it skips while the repository is public
Files produced by a build in a public repository can be downloaded by anyone. Rather than a switch you
have to remember at launch, the workflow asks GitHub whether the repository is private and skips with a
warning if it is not. Make it private and the next run backs up by itself.

It skips rather than fails on purpose: a red cross every night for weeks teaches you to ignore red
crosses, and then a real failure goes unnoticed. `npm run check:launch` reports it as outstanding instead.

## Setting it up (two secrets)
**Settings → Secrets and variables → Actions → New repository secret**

* `SUPABASE_DB_URL` — Supabase → Project Settings → Database → Connection string → URI.
  Use the **Session pooler** one. GitHub's machines have no IPv6 and the direct host is IPv6-only.
* `BACKUP_PASSPHRASE` — a long random passphrase (20 characters minimum). Keep it with your recovery
  codes. If it is lost the backups cannot be opened by anyone.

Then: Actions → Nightly backup → **Run workflow** to try it now.

## What was tested, and what was not
Tested here, end to end, with the same commands the workflow uses: dump → encrypt → confirm no readable
text survives → a wrong passphrase fails → decrypt → restore into a clean database → every row count
matches (26 products, 40 categories, 112 permission rows, 63 tables, 169 functions, zero restore
warnings).

**Not tested:** the workflow itself running on GitHub, because I cannot run GitHub Actions. The first
manual run is the test. If it fails it will be the connection string or the client version, and the log
will say which.

One thing I got right only by checking: your live database is PostgreSQL 17.11, and a version 16 client
refuses to dump it. The workflow installs the 17 client.

## Push
```
git checkout preview
git add -A
git commit -m "feat: encrypted nightly backup with restore verification, and the launch checklist"
git push origin preview
git checkout main
git merge preview --no-edit
git push origin main
git checkout preview
```

## What the launch check says today
3 outstanding that it can see: `reset_test_data` still exists, a placeholder email on the home page
(`help@example.com` in `web/index.html`), and the audit log still erasable with the service key (Batch C).
12 more need your eyes — the repository being private, the two secrets, both super admins enrolled, test
mode off, Cloudflare Access, a restore done by hand, the legal pages, and one full rehearsal.

## Still not covered
Supabase Storage — product photos, delivery photos, customer documents — is not in the dump. Database
only. That is the next piece of Batch E.
