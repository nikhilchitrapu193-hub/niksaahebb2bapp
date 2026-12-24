-- =============================================================================
-- Migration 041: noticing a copy of the app, and noticing a stolen copy of the data
--
-- Nothing can stop a web page being copied: whatever a browser downloads, a
-- person or a program can save. What can be done is to notice.
--
-- 1. Which addresses the app is opened from
--    A copy of the site that somebody puts on their own address still has to
--    talk to THIS database to show anything real - and the browser tells the
--    database which address the page came from (the Origin header; a page
--    cannot fake its own). So:
--      company_settings.site_hosts   the addresses that are ours
--      site_addresses                every address the app has been opened from
--      note_site_address()           writes it down. Called by every page once
--                                    per visit, and again from inside the two
--                                    functions every sign-in already calls, so
--                                    a copy with the first call stripped out is
--                                    still seen the moment anyone signs in on it.
--    An address that is not ours raises a serious alert (added with the other
--    new alerts in migration 042).
--    Limits, said plainly: a copy that talks to its OWN database never reaches
--    this one and cannot be seen from here; and a program that is not a browser
--    can send any Origin it likes, which is why strangers are rate-limited and
--    capped at twenty new addresses a day.
--
-- 2. Tripwires
--    service_credentials holds keys that open nothing. They are made on
--    canarytokens.org (free), which emails the owner the moment anyone tries one.
--    Nothing in the app reads them: they exist so that a stolen backup or a
--    leaked copy of the database gives itself away when the thief tries the
--    "credentials" found in it. Real secrets never live here - they are in the
--    Edge Function secrets and in Vault (ADR 0035).
--    The table's name is deliberately plain, and nothing stored IN the database
--    says what it is - not a comment on the table, not a word in a function
--    body, not this migration's name in the migration log. The explanation is
--    here (comments are stripped before a migration is applied to production),
--    in ADR 0040 and in the runbook. Tests keep it that way (T88b, static).
--
-- 3. The website pages
--    a. Since October the nine website pages (About, Terms, Privacy, Refund
--       policy and the sector pages) have held the two characters "\n" where a
--       line break was meant, so each showed as one block of text with "\n\n"
--       printed in it. Fixed here.
--    b. The Terms page gains a short section on ownership and copying. Like the
--       rest of the terms it is a draft for the lawyer to read.
--
-- Additive.
-- =============================================================================

-- ---------- 1. Addresses ---------------------------------------------------------
create or replace function public.site_hosts_ok(p_hosts text[])
returns boolean language sql immutable set search_path = '' as $$
  select p_hosts is not null and cardinality(p_hosts) between 1 and 20
     and not exists (select 1 from unnest(p_hosts) as h where h is null or h !~ '^(\*\.)?[a-z0-9]([a-z0-9.-]{0,100}[a-z0-9])?$');
$$;

alter table public.company_settings
  add column if not exists site_hosts text[] not null
    default array['www.freshsupply.dpdns.org', 'freshsupply.dpdns.org', 'fresh-supply.pages.dev', '*.fresh-supply.pages.dev', 'localhost', '127.0.0.1'];
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'company_settings_site_hosts_ok') then
    alter table public.company_settings add constraint company_settings_site_hosts_ok check (public.site_hosts_ok(site_hosts));
  end if;
end $$;
comment on column public.company_settings.site_hosts is
  'The addresses this app is served from, lower case, no https://. "*.example.com" covers every sub-address. Anything else it is opened from raises an alert.';

create or replace function public.host_is_ours(p_host text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.company_settings s cross join lateral unnest(s.site_hosts) as h
                  where s.id and (lower(p_host) = h or (h like '*.%' and lower(p_host) like '%' || substr(h, 2))));
$$;

create table if not exists public.site_addresses (
  origin     text primary key,             -- as the browser sent it: 'https://www.example.com', lower case
  host       text        not null,         -- the same without https:// and the port
  first_seen timestamptz not null default now(),
  last_seen  timestamptz not null default now(),
  hits       bigint      not null default 1,   -- counted for addresses that are not ours
  last_ip    text                              -- kept for addresses that are not ours
);
alter table public.site_addresses enable row level security;
drop policy if exists site_addresses_select on public.site_addresses;
create policy site_addresses_select on public.site_addresses for select to authenticated
  using ((select public.has_permission('audit', 'view')));
revoke all on public.site_addresses from anon, authenticated;
grant select on public.site_addresses to authenticated;

-- Never raises, returns nothing: it must not be in anybody's way, and it tells a stranger nothing.
create or replace function public.note_site_address()
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_origin text;
  v_host   text;
begin
  v_origin := lower(trim(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'origin', '')));
  -- No address (a server, a script, this database's own jobs), or not what a browser sends.
  if v_origin = '' or length(v_origin) > 200 or v_origin !~ '^https?://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$' then return; end if;
  v_host := regexp_replace(regexp_replace(v_origin, '^https?://', ''), ':[0-9]+$', '');

  if public.host_is_ours(v_host) then
    -- Ours: remember when it was last used, at most one write a minute.
    insert into public.site_addresses as s (origin, host) values (v_origin, v_host)
    on conflict (origin) do update set last_seen = now() where s.last_seen < now() - interval '1 minute';
    return;
  end if;

  if not public.rate_limit_ok('site_address', 20, 3600) then return; end if;
  if not exists (select 1 from public.site_addresses s where s.origin = v_origin)
     and (select count(*) from public.site_addresses s
           where s.first_seen > now() - interval '1 day' and not public.host_is_ours(s.host)) >= 20 then
    return;
  end if;
  insert into public.site_addresses as s (origin, host, last_ip) values (v_origin, v_host, public.request_ip())
  on conflict (origin) do update set last_seen = now(), hits = s.hits + 1, last_ip = excluded.last_ip;
exception when others then
  null;
end;
$$;
-- site_hosts_ok is used by the check on company_settings, which runs as whoever saves the settings, so signed-in
-- users keep it (it only says whether a list is well formed). host_is_ours is for the functions here alone.
revoke execute on function public.site_hosts_ok(text[]) from public, anon;
grant  execute on function public.site_hosts_ok(text[]) to authenticated;
revoke execute on function public.host_is_ours(text) from public, anon, authenticated;
revoke execute on function public.note_site_address() from public;
grant  execute on function public.note_site_address() to anon, authenticated;

-- The two functions every sign-in already goes through. Each is as in migration 033 with one line added at the top.
create or replace function public.record_login_attempt(p_email text, p_succeeded boolean, p_app text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_email text := lower(trim(coalesce(p_email, '')));
  v_hash  text := encode(sha256(convert_to(v_email, 'UTF8')), 'hex');
  v_uid   uuid := (select auth.uid());
  v_user  uuid;
begin
  perform public.note_site_address();
  if v_email = '' or length(v_email) > 254 then return; end if;
  if p_succeeded then
    if v_uid is null then return; end if;
    select u.id into v_user from auth.users u where u.id = v_uid and lower(u.email) = v_email;
    if v_user is null then return; end if;
  else
    if not public.rate_limit_ok('login_fail', 30, 3600) then return; end if;
    select u.id into v_user from auth.users u where lower(u.email) = v_email;
  end if;
  insert into public.login_attempts (email, email_hash, user_id, succeeded, ip, app)
  values (case when v_user is not null then v_email end, v_hash, v_user, p_succeeded, public.request_ip(), left(p_app, 20));
end;
$$;

create or replace function public.log_client_error(p_kind text, p_message text, p_source text default null, p_page text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.note_site_address();
  if coalesce(trim(p_message), '') = '' then return; end if;
  if not public.rate_limit_ok('client_error', 20, 3600) then return; end if;
  insert into public.client_errors (kind, message, source, page, user_id, user_agent, ip)
  values (case when p_kind in ('error', 'rejection', 'csp') then p_kind else 'error' end,
          left(p_message, 500), left(p_source, 300), left(p_page, 200), (select auth.uid()),
          left(nullif(current_setting('request.headers', true), '')::json ->> 'user-agent', 200),
          public.request_ip());
end;
$$;

-- ---------- 2. Tripwires -----------------------------------------------------------
create table if not exists public.service_credentials (
  id            bigint generated always as identity primary key,
  name          text        not null check (length(trim(name)) between 1 and 80),
  credential    text        not null check (length(credential) between 8 and 4000),
  added_by      uuid,
  added_by_name text,
  added_at      timestamptz not null default now()
);
alter table public.service_credentials enable row level security;     -- no policy: reached only through the three functions below
revoke all on public.service_credentials from anon, authenticated;

create or replace function public.save_service_credential(p_name text, p_credential text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  v_uid  uuid := (select auth.uid());
  v_name text := left(trim(coalesce(p_name, '')), 80);
  v_id   bigint;
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can do this' using errcode = '42501';
  end if;
  if v_name = '' then raise exception 'Give it a name you will recognise in the alert email'; end if;
  if length(trim(coalesce(p_credential, ''))) < 8 then raise exception 'Paste the whole key as it was given to you'; end if;
  if length(p_credential) > 4000 then raise exception 'That is too long to be a key (4000 characters at most)'; end if;
  if (select count(*) from public.service_credentials) >= 10 then raise exception 'Ten are stored already. Remove one first.'; end if;
  if not public.rate_limit_ok('service_credential', 20, 3600) then raise exception 'Too many changes just now. Try again in a while.'; end if;
  insert into public.service_credentials (name, credential, added_by, added_by_name)
  values (v_name, trim(p_credential), v_uid, (select p.full_name from public.profiles p where p.id = v_uid))
  returning id into v_id;
  perform public.write_audit_event('service_credentials', v_id::text, 'insert', jsonb_build_object('name', v_name));
  return v_id;
end;
$$;

-- Names and dates only. What was pasted is never shown again: nobody needs to read it, and a screen is one more place to leak from.
create or replace function public.service_credential_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can see this' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'added_by', c.added_by_name, 'added_at', c.added_at)
                                    order by c.added_at), '[]'::jsonb)
            from public.service_credentials c);
end;
$$;

-- Taking one away is what an intruder would do first, so it needs the authenticator code and raises an alert.
create or replace function public.remove_service_credential(p_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_name text;
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can do this' using errcode = '42501';
  end if;
  if not (select public.two_step_verified()) then
    raise exception 'Removing one needs two-step login. Set it up under Settings, sign in again and enter the 6-digit code from your authenticator app.'
      using errcode = '42501';
  end if;
  delete from public.service_credentials where id = p_id returning name into v_name;
  if v_name is null then raise exception 'Not found'; end if;
  perform public.write_audit_event('service_credentials', p_id::text, 'delete', jsonb_build_object('name', v_name));
end;
$$;

revoke execute on function public.save_service_credential(text, text), public.service_credential_list(), public.remove_service_credential(bigint)
  from public, anon;
grant execute on function public.save_service_credential(text, text), public.service_credential_list(), public.remove_service_credential(bigint)
  to authenticated;

-- ---------- The safeguard check learns the two tables and the one public function ----
-- Identical to migration 036 except for three names: service_credentials (reached only through functions; not
-- copied into the change log), site_addresses (a log itself) and note_site_address (visitors are meant to call it).
create or replace function public.security_guard()
returns table (check_name text, object text, detail text)
language plpgsql stable security definer set search_path = ''
as $$
declare
  -- Reached only through functions, never directly: no policy is correct.
  c_no_policy constant text[] := array['order_submissions', 'rate_limit_hits', 'service_credentials'];
  -- Keep their own history, or are a log themselves, or hold nothing a person edits.
  c_no_log constant text[] := array[
    'audit_log', 'access_log', 'alert_dismissals', 'alert_emails', 'benchmark_prices', 'client_errors',
    'consents', 'login_attempts', 'notifications', 'order_line_costs', 'order_status_history',
    'order_submissions', 'price_history', 'rate_limit_hits', 'scheduled_jobs', 'service_credentials',
    'site_addresses', 'stock_batches', 'stock_movements', 'ticket_messages', 'warehouse_stock'];
  -- What a visitor with no login may read, and call.
  c_public_tables constant text[] := array['categories', 'cities', 'content_pages', 'help_articles', 'products', 'sectors'];
  c_public_functions constant text[] := array['check_pincode', 'compute_price_from', 'round_price', 'support_channels',
                                              'login_gate', 'record_login_attempt', 'log_client_error', 'note_site_address'];
begin
  return query
  select 'row_security_off'::text, c.relname::text, 'Row security is off: anyone signed in could read or change every row.'::text
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and not c.relrowsecurity;

  return query
  select 'no_policy'::text, c.relname::text, 'Row security is on but there is no policy, and the table is not on the functions-only list.'::text
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and c.relrowsecurity
    and c.relname <> all (c_no_policy)
    and not exists (select 1 from pg_catalog.pg_policy p where p.polrelid = c.oid);

  return query
  select 'no_change_log'::text, c.relname::text, 'Changes to this table are not recorded, and it is not on the list of tables that keep their own history.'::text
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
    and c.relname <> all (c_no_log)
    and not exists (select 1 from pg_catalog.pg_trigger g join pg_catalog.pg_proc f on f.oid = g.tgfoid
                    where g.tgrelid = c.oid and not g.tgisinternal and g.tgenabled <> 'D'
                      and f.proname = 'write_audit_log' and f.pronamespace = 'public'::regnamespace);

  return query
  select 'function_search_path'::text, p.proname::text, 'Runs with the owner''s rights but without a fixed search path, so it can be tricked into running someone else''s code.'::text
  from pg_catalog.pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.prosecdef
    and not exists (select 1 from unnest(coalesce(p.proconfig, '{}'::text[])) cfg where cfg like 'search_path=%');

  return query
  select 'visitor_can_call'::text, p.proname::text, 'A visitor with no login can call this function, and it is not on the public list.'::text
  from pg_catalog.pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and p.prorettype <> 'trigger'::regtype
    and p.proname <> all (c_public_functions)
    and has_function_privilege('anon', p.oid, 'execute');

  return query
  select 'visitor_can_read'::text, c.relname::text, 'A visitor with no login can read this table, and it is not part of the public catalogue.'::text
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
    and c.relname <> all (c_public_tables)
    and (has_table_privilege('anon', c.oid, 'select') or has_any_column_privilege('anon', c.oid, 'select'));

  return query
  select 'visitor_can_write'::text, c.relname::text, 'A visitor with no login has more than read access to this table.'::text
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
    and (has_table_privilege('anon', c.oid, 'insert') or has_table_privilege('anon', c.oid, 'update')
      or has_table_privilege('anon', c.oid, 'delete') or has_table_privilege('anon', c.oid, 'truncate')
      or has_table_privilege('anon', c.oid, 'references') or has_table_privilege('anon', c.oid, 'trigger')
      or has_any_column_privilege('anon', c.oid, 'insert') or has_any_column_privilege('anon', c.oid, 'update'));

  return query
  select 'stray_privilege'::text, c.relname::text, 'Signed-in users may empty this table, attach triggers to it or reference it. Nothing needs that.'::text
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
    and (has_table_privilege('authenticated', c.oid, 'truncate') or has_table_privilege('authenticated', c.oid, 'trigger')
      or has_table_privilege('authenticated', c.oid, 'references'));

  return query
  select 'change_log_rewritable'::text, r.rolname::text, 'This role may change or delete entries in the change log.'::text
  from pg_catalog.pg_roles r
  where r.rolname in ('anon', 'authenticated', 'service_role')
    and (has_table_privilege(r.oid, 'public.audit_log', 'update') or has_table_privilege(r.oid, 'public.audit_log', 'delete')
      or has_table_privilege(r.oid, 'public.audit_log', 'truncate'));

  return query
  select 'change_log_forgeable'::text, r.rolname::text, 'This role may write its own entries into the change log. Only the database and the server functions should.'::text
  from pg_catalog.pg_roles r
  where r.rolname in ('anon', 'authenticated') and has_table_privilege(r.oid, 'public.audit_log', 'insert');

  return query
  select 'change_log_rewritable'::text, t.name, 'The lock that stops the change log being edited is missing or switched off.'::text
  from unnest(array['audit_log_no_update', 'audit_log_no_delete', 'audit_log_no_truncate']) as t(name)
  where not exists (select 1 from pg_catalog.pg_trigger g
                    where g.tgrelid = 'public.audit_log'::regclass and g.tgname = t.name and g.tgenabled <> 'D');

  return query
  select 'view_ignores_row_security'::text, c.relname::text, 'This view runs with its owner''s rights, so it shows rows the reader is not allowed to see.'::text
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind = 'v'
    and not coalesce(c.reloptions::text[] @> array['security_invoker=true'], false);

  -- Supabase's storage schema is not present in a plain test database.
  if to_regclass('storage.buckets') is not null then
    return query execute
      $q$select 'public_bucket'::text, b.id::text, 'Files in this storage bucket can be opened by anyone with the address.'::text
         from storage.buckets b where b.public and b.id <> 'product-photos'$q$;
  end if;
end;
$$;
revoke execute on function public.security_guard() from public, anon, authenticated;

-- ---------- 3. The website pages -----------------------------------------------------
-- a. Line breaks. chr(92) is a backslash and chr(10) a line break: written this way so that no layer between this
--    file and the database (a shell, a JSON body) can change what is meant.
update public.content_pages set body = replace(body, chr(92) || 'n', chr(10)) where position(chr(92) || 'n' in body) > 0;

-- b. Ownership and copying. Added once; a page somebody has already given such a section is left alone.
update public.content_pages
   set body = body || chr(10) || chr(10) || '## Ownership and copying' || chr(10) || chr(10)
     || 'This website and app, including the software, its design, text, images, prices and data, belong to '
     || (select coalesce(nullif(trim(name), ''), 'Fresh Supply') from public.company_settings where id)
     || ' and are protected by copyright. All rights reserved. You may use them to browse our catalogue and to place and manage orders for your own business, and for nothing else.'
     || chr(10) || chr(10)
     || 'Without our written permission you may not copy or republish any part of them, build a similar service from them, collect their content by automated means (scraping, crawlers or bots), or use them to train or test artificial-intelligence systems.'
 where slug = 'terms' and body not like '%## Ownership and copying%';
