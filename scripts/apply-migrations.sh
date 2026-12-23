#!/usr/bin/env bash
# =============================================================================
# apply-migrations.sh — build or update the STAGING database from this repo.
#
#   STAGING_DB_URL='postgresql://…' scripts/apply-migrations.sh [--seed]
#
# What it does, in order:
#   1. Refuses to run against production. Three separate checks, any one stops it:
#        - the address contains the production project's reference
#          (read from web/js/core/config.js, so the two cannot drift apart);
#        - the address is the same as SUPABASE_DB_URL (the production secret);
#        - the database already holds the app but was not set up by this script
#          (production was not, so it carries no "staging" marker).
#   2. On an empty database: marks it as staging, switches on the extensions the
#      app uses, and gives new tables and functions the same starting privileges
#      the production project has (so a migration behaves the same in both).
#   3. Applies, in file order, every migration in supabase/migrations/ that the
#      database has not had yet, each in one transaction, and records it.
#   4. With --seed and an empty catalogue: loads supabase/seed.sql (sample products).
#   5. Optionally points the scheduler at the staging project
#      (STAGING_PROJECT_URL + STAGING_PUBLISHABLE_KEY, both public values).
#   6. Asks the database whether any safeguard is missing, and fails if one is.
#
# Production is never updated with this script. Production updates are applied
# through the Supabase connector after review (AGENTS.md); this exists so the
# same SQL can be tried on staging first. docs/staging.md has the walk-through.
# =============================================================================
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"
seed=no
[ "${1:-}" = "--seed" ] && seed=yes

url="${STAGING_DB_URL:-}"
if [ -z "$url" ]; then
  echo "STAGING_DB_URL is not set. Give the staging database's connection string (Supabase → Connect → Session pooler)." >&2
  exit 2
fi

# ---- 1. Never production -----------------------------------------------------
prod_ref="$(grep -oP "supabaseUrl:\s*'https://\K[a-z0-9]+(?=\.supabase\.co')" "$repo/web/js/core/config.js" | head -1)"
if [ -z "$prod_ref" ]; then
  echo "Could not read the production project reference from web/js/core/config.js, so cannot be sure this is not production. Stopping." >&2
  exit 2
fi
case "$url" in
  *"$prod_ref"*)
    echo "REFUSED: STAGING_DB_URL points at the production project ($prod_ref). This script never touches production." >&2
    exit 3 ;;
esac
if [ -n "${SUPABASE_DB_URL:-}" ] && [ "$url" = "$SUPABASE_DB_URL" ]; then
  echo "REFUSED: STAGING_DB_URL is the same as SUPABASE_DB_URL (production)." >&2
  exit 3
fi

run_sql()  { psql "$url" -v ON_ERROR_STOP=1 -q -At "$@"; }
run_file() { psql "$url" -v ON_ERROR_STOP=1 -q --single-transaction -f "$1"; }
export PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-30}"

has_app="$(run_sql -c "select to_regclass('public.company_settings') is not null")"
has_marker="$(run_sql -c "select to_regclass('supabase_migrations.environment') is not null")"
marker=""
[ "$has_marker" = "t" ] && marker="$(run_sql -c "select name from supabase_migrations.environment limit 1")"

if [ "$has_app" = "t" ] && [ "$marker" != "staging" ]; then
  echo "REFUSED: this database already holds the app but was not set up by this script (no staging marker)." >&2
  echo "If it really is a staging copy built some other way, mark it by hand, after checking twice:" >&2
  echo "  create schema if not exists supabase_migrations; create table supabase_migrations.environment (name text primary key); insert into supabase_migrations.environment values ('staging');" >&2
  exit 3
fi

# ---- 2. First run on an empty database ----------------------------------------
if [ "$has_app" != "t" ]; then
  echo "Empty database: preparing it as a staging copy."
  run_sql <<'SQL'
create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (version text primary key, statements text[], name text);
create table if not exists supabase_migrations.environment (name text primary key);
insert into supabase_migrations.environment values ('staging') on conflict do nothing;

-- The same starting privileges the production project has: a new table or function in public is
-- granted to the three API roles, and each migration then takes away what should not be there.
alter default privileges for role postgres in schema public grant all on tables    to anon, authenticated, service_role;
alter default privileges for role postgres in schema public grant all on functions to anon, authenticated, service_role;
alter default privileges for role postgres in schema public grant all on sequences to anon, authenticated, service_role;

do $$ begin
  create extension if not exists pg_cron with schema pg_catalog;
  grant usage on schema cron to postgres;
exception when others then
  raise notice 'pg_cron could not be switched on (%): timed jobs will not run on this copy until it is (Database -> Extensions).', sqlerrm;
end $$;
SQL
fi

# ---- 3. Apply what is missing --------------------------------------------------
applied=0
for file in $(ls "$repo"/supabase/migrations/*.sql | sort); do
  base="$(basename "$file" .sql)"
  version="${base%%_*}"
  name="${base#*_}"
  done_already="$(run_sql -c "select exists (select 1 from supabase_migrations.schema_migrations where name = '$name')")"
  [ "$done_already" = "t" ] && continue
  echo "Applying $base"
  run_file "$file"
  run_sql -c "insert into supabase_migrations.schema_migrations (version, name) values ('$version', '$name') on conflict (version) do nothing"
  applied=$((applied + 1))
done
echo "Migrations applied this run: $applied"

# ---- 4. Sample catalogue --------------------------------------------------------
if [ "$seed" = "yes" ]; then
  if [ "$(run_sql -c "select count(*) from public.products")" = "0" ]; then
    echo "Loading the sample catalogue (supabase/seed.sql)"
    run_file "$repo/supabase/seed.sql"
  else
    echo "The catalogue is not empty: seed skipped."
  fi
fi

# ---- 5. Scheduler ---------------------------------------------------------------
if [ -n "${STAGING_PROJECT_URL:-}" ] && [ -n "${STAGING_PUBLISHABLE_KEY:-}" ]; then
  case "$STAGING_PROJECT_URL" in *"$prod_ref"*) echo "REFUSED: STAGING_PROJECT_URL is the production project." >&2; exit 3 ;; esac
  echo "Scheduler: $(psql "$url" -v ON_ERROR_STOP=1 -q -At -v u="$STAGING_PROJECT_URL" -v k="$STAGING_PUBLISHABLE_KEY" <<'SQL'
select public.configure_scheduler(:'u', :'k');
SQL
)"
fi

# ---- 6. Is every safeguard in place? -------------------------------------------
missing="$(run_sql -F ' | ' -c "select check_name, object, detail from public.security_guard() order by 1, 2")"
echo "Tables: $(run_sql -c "select count(*) from pg_tables where schemaname = 'public'") · functions: $(run_sql -c "select count(*) from pg_proc where pronamespace = 'public'::regnamespace") · migrations recorded: $(run_sql -c "select count(*) from supabase_migrations.schema_migrations")"
if [ -n "$missing" ]; then
  echo "Safeguards missing on this copy:" >&2
  printf '%s\n' "$missing" >&2
  exit 1
fi
echo "All safeguards are in place."
