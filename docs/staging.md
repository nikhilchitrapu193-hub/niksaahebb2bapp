# The staging copy

A second copy of Fresh Supply that holds **test data only**. A database change, a risky screen or a security scan
is tried here first. Decision record: `docs/adr/0037`.

## What is already built
| Piece | Where | State |
|---|---|---|
| The site picks its backend from its **address** | `web/js/core/config.js` (`BACKENDS`, `environmentFor`) | Built. Staging entry is blank |
| A staging address with no staging backend stops with a notice, and never falls back to production | `web/js/core/supabase.js` | Built, tested |
| An orange strip on every page of a staging copy | `web/js/core/environment.js` | Built, tested |
| The staging database is built from this repository | `scripts/apply-migrations.sh`, `.github/workflows/staging.yml` | Built; rehearsed on a local database, **never yet run against a real Supabase project** |
| The staging site | Cloudflare Pages publishes a branch named `staging` at `https://staging.<project>.pages.dev` by itself | Needs the branch |

## What is missing: a place for the database
Supabase's free plan allows **two running projects per person**, counted across every organisation where that
person is Owner or Administrator. Paused projects do not count. Both are in use today, so pick one:

1. **Pause another project while staging is in use.** Supabase → that project → Settings → General → Pause. Free;
   about two minutes each way; the paused project is offline meanwhile.
2. **The second founder creates the staging project** under their own Supabase login. Free, and nothing has to be
   paused. They add you to the project with the *Developer* role (an Owner or Administrator would count against
   your two again).
3. **A paid plan** removes the limit. Not needed for this.

## Setting it up (once a project exists)
1. **Create the project**: region *ap-south-1 (Mumbai)*, any name with "staging" in it. Never reuse a database
   password from production.
2. **Tell the code about it.** Two public values from Supabase → Project Settings → API:
   * in `web/js/core/config.js`, fill `BACKENDS.staging.supabaseUrl` and `supabaseKey` (the *publishable* key);
   * in `web/_headers`, add the staging address to `img-src` and `connect-src` (and `wss://…` to `connect-src`),
     beside the production one. `npm test` fails until both files agree.
3. **Give GitHub the connection string**: Supabase → Connect → *Session pooler* → copy; GitHub → Settings →
   Secrets and variables → Actions → New repository secret `STAGING_DB_URL`. Paste it only there.
   Optional, both public, under *Variables*: `STAGING_PROJECT_URL` and `STAGING_PUBLISHABLE_KEY` — give both and the
   staging copy also runs its timed jobs.
4. **Make the branch**: `git checkout -b staging; git push origin staging; git checkout preview`.
   Cloudflare publishes it at `https://staging.<project>.pages.dev`; the workflow **Staging database** builds the
   database (Actions tab; run it by hand the first time and read its summary).
5. **Supabase settings on the staging project** (the same as production, `docs/deployment.md` §2): Authentication →
   URL configuration → Site URL = the staging address; email confirmation as on production.
6. **Deploy the Edge Functions** to it: `supabase functions deploy --project-ref <staging-ref>` for each folder
   under `supabase/functions/` (or paste them in the dashboard).
7. **Sign up on the staging site and make yourself the first admin**, exactly as in `docs/runbook.md`,
   "Bootstrap the first admin".

## Using it
* **A database change:** add the migration, `git checkout staging; git merge preview; git push origin staging`.
  The workflow applies it to staging. Try it there. Only then is it applied to production.
* **A screen change:** push it to `staging` first and look at `https://staging.<project>.pages.dev`.
* **A security scan that pokes at forms** (the active OWASP ZAP scan) may be pointed at the staging address. It is
  never pointed at the real site.
* Staging pauses itself after a week without use, like any free project. Restore it from the Supabase dashboard
  when you next need it; nothing is lost.

## The three refusals
`scripts/apply-migrations.sh` stops, before changing anything, when:
* the connection string contains the production project's reference (read from `config.js`, so it cannot go stale);
* the connection string equals `SUPABASE_DB_URL`, the production secret;
* the database already holds the app but was not set up by this script (it writes a "staging" marker on its first
  run; production has none).

`npm test` asks it to run against production in three different forms and checks that it refuses each.

## What staging is not
* Not a backup: it holds none of the real data.
* Not a copy of production's data: real customers' details never go there. If a real bug needs real-looking data,
  type test data in.
* Not kept in step by hand: if staging and the repository disagree, the repository wins — delete the staging
  project's data (Supabase → Database → reset, or a fresh project) and run the workflow again.
