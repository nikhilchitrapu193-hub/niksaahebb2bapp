-- =============================================================================
-- local_postgres_stub.sql — run the migrations and security_test.sql on a plain
-- Postgres 16 (no Supabase). Creates the few Supabase pieces the SQL touches.
-- NOT needed on Supabase itself; never run it there.
--
--   createdb fs
--   psql -d fs -f supabase/tests/local_postgres_stub.sql
--   for f in supabase/migrations/*.sql; do psql -v ON_ERROR_STOP=1 -d fs -f "$f"; done
--   psql -d fs -f supabase/seed.sql
--   psql -d fs -f supabase/tests/security_test.sql     # the "error" is the report
-- =============================================================================

do $$ begin if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if; end $$;
do $$ begin if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if; end $$;
do $$ begin if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if; end $$;  -- Supabase's service role: bypasses RLS, granted every new table (migration 015+ grants functions to it)
grant usage on schema public to anon, authenticated, service_role;

create schema if not exists auth;
create table if not exists auth.users (
  id uuid primary key,
  aud text, role text, email text, email_confirmed_at timestamptz,
  raw_user_meta_data jsonb default '{}'::jsonb,
  confirmation_sent_at timestamptz, last_sign_in_at timestamptz,   -- read by admin_customer_logins (016)
  created_at timestamptz default now(), updated_at timestamptz default now()
);
-- Supabase's auth.uid() reads the JWT "sub" claim from a session setting.
create or replace function auth.uid() returns uuid language sql stable as $$
  select (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')::uuid;
$$;
-- Supabase's auth.jwt() returns the whole claim set; two_step_ok() (031) reads
-- "aal" (aal2 once the authenticator code was accepted) and "role".
create or replace function auth.jwt() returns jsonb language sql stable as $$
  select nullif(current_setting('request.jwt.claims', true), '')::jsonb;
$$;
-- Supabase records a confirmed authenticator app here; has_two_step_factor() (031) reads it.
create table if not exists auth.mfa_factors (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  friendly_name text,
  factor_type text not null default 'totp',
  status text not null default 'unverified',
  created_at timestamptz default now()
);
-- Supabase keeps one row per signed-in device here; active_sessions(), end_session()
-- and the "code never entered" alert (033) read it. Column types match the live table.
do $$ begin
  if not exists (select 1 from pg_type t join pg_namespace n on n.oid = t.typnamespace where n.nspname = 'auth' and t.typname = 'aal_level') then
    create type auth.aal_level as enum ('aal1', 'aal2', 'aal3');
  end if;
end $$;
create table if not exists auth.sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  created_at timestamptz default now(), updated_at timestamptz default now(),
  factor_id uuid, aal auth.aal_level default 'aal1', not_after timestamptz,
  refreshed_at timestamp, user_agent text, ip inet
);
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated;

create schema if not exists storage;
create table if not exists storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, owner uuid, owner_id text);   -- owner_id: read by the photo policies (026)
alter table storage.objects enable row level security;
-- storage.foldername(name) as Supabase defines it: the path split on '/', without the file name (migration 019 policies).
create or replace function storage.foldername(name text) returns text[] language sql immutable as $$ select (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1]; $$;
grant usage on schema storage to anon, authenticated;
grant all on storage.objects, storage.buckets to anon, authenticated, service_role;   -- as Supabase: RLS policies decide

-- Supabase grants every new public table / sequence / function to anon and
-- authenticated by default; the migrations then revoke what must not exist.
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated;

-- ---------- Vault and pg_net stand-ins (migration 037) -----------------------
-- Real Supabase encrypts Vault secrets and pg_net really makes the call. Here a
-- secret is a plain row and a "call" is a row in net.http_request_queue, which
-- is enough to test who may read the secret and what would have been sent.
create schema if not exists vault;
create table if not exists vault.secrets (
  id uuid primary key default gen_random_uuid(), name text unique, description text default '',
  secret text not null, created_at timestamptz default now(), updated_at timestamptz default now());
create or replace view vault.decrypted_secrets as
  select id, name, description, secret, secret as decrypted_secret, created_at, updated_at from vault.secrets;
create or replace function vault.create_secret(new_secret text, new_name text default null, new_description text default '', new_key_id uuid default null)
returns uuid language sql as $$ insert into vault.secrets (secret, name, description) values (new_secret, new_name, new_description) returning id $$;
create or replace function vault.update_secret(secret_id uuid, new_secret text default null, new_name text default null, new_description text default null, new_key_id uuid default null)
returns void language sql as $$
  update vault.secrets set secret = coalesce(new_secret, secret), name = coalesce(new_name, name),
         description = coalesce(new_description, description), updated_at = now() where id = secret_id $$;

create schema if not exists net;
create table if not exists net.http_request_queue (
  id bigint generated always as identity primary key, method text not null default 'POST', url text not null,
  headers jsonb not null, body jsonb, timeout_milliseconds integer not null);
create table if not exists net._http_response (
  id bigint, status_code integer, content_type text, headers jsonb, content text, timed_out boolean, error_msg text,
  created timestamptz not null default now());
create or replace function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
  headers jsonb default '{"Content-Type": "application/json"}'::jsonb, timeout_milliseconds integer default 2000)
returns bigint language sql as $$
  insert into net.http_request_queue (url, headers, body, timeout_milliseconds) values (url, headers, body, timeout_milliseconds) returning id $$;
