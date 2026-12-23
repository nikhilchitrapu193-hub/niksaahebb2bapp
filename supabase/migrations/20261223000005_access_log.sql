-- =============================================================================
-- Migration 036: who looked at, exported or printed personal data
--
-- The change log (audit_log) records every CHANGE. It has never recorded a
-- LOOK: a member of staff could open every customer, export the whole list and
-- leave no trace. India's data-protection rules ask for exactly that trace
-- (DPDP Rules 2025, rule 6: logs that give visibility of who accessed personal
-- data, kept for a year).
--
-- What this adds
--   access_log        one line per screen opened, record or file opened, export
--                     or print-out, by staff of the admin app. Read by people
--                     with audit:view; written only by log_access().
--   log_access()      the one way in. The admin app calls it from three central
--                     places: the screen router, the export helper and the
--                     private-file helper (web/js/core/access-log.js).
--
-- What it does not do, said plainly
--   The app reports its own use. Someone who signs in and then talks to the
--   database service with their own tools, not through these screens, reads
--   only what their role allows but leaves no line here. Recording that needs
--   every read to go through a server function, or a paid log drain; a normal
--   table read cannot write a log line because the database serves it in
--   read-only mode. docs/adr/0034 has the reasoning.
--
-- Also here: the safeguard check (security_guard) learns the three new tables of
-- 036-037 that keep their own history, so it stays quiet about them.
--
-- Additive: nothing existing changes shape or behaviour.
-- =============================================================================

create table if not exists public.access_log (
  id         bigint generated always as identity primary key,
  user_id    uuid        not null,
  user_name  text,                 -- as it was at the time; a later rename does not rewrite history
  user_role  text,
  kind       text        not null check (kind in ('view', 'export', 'print')),
  subject    text        not null, -- a screen ('customers'), a record ('order'), a file ('file:delivery-pod') or an export ('customers')
  subject_id text,                 -- which record or file; null for a whole screen or list
  row_count  integer,              -- rows in an export
  ip         text,
  created_at timestamptz not null default now()
);
create index if not exists access_log_when on public.access_log (created_at desc);
create index if not exists access_log_who  on public.access_log (user_id, created_at desc);

alter table public.access_log enable row level security;
drop policy if exists access_log_select on public.access_log;
create policy access_log_select on public.access_log for select to authenticated
  using ((select public.has_permission('audit', 'view')));
revoke all on public.access_log from anon, authenticated;
grant select on public.access_log to authenticated;

-- Never raises: a logging fault must not stop someone doing their work.
create or replace function public.log_access(p_kind text, p_subject text, p_subject_id text default null, p_rows integer default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid     uuid := (select auth.uid());
  v_subject text := lower(left(trim(coalesce(p_subject, '')), 60));
  v_id      text := nullif(left(trim(coalesce(p_subject_id, '')), 200), '');
  v_name    text;
  v_role    text;
begin
  if v_uid is null or p_kind is null or p_kind not in ('view', 'export', 'print') then return; end if;
  if v_subject !~ '^[a-z0-9][a-z0-9:_.-]*$' then return; end if;
  -- Staff of the admin app only. Customers and drivers see their own records and nothing else.
  select p.full_name, coalesce(p.team_role, p.role::text) into v_name, v_role
    from public.profiles p where p.id = v_uid and p.role = 'admin';
  if not found then return; end if;
  -- The same screen or record opened again within ten minutes is one visit, not ten.
  if p_kind = 'view' and exists (
       select 1 from public.access_log a
        where a.user_id = v_uid and a.kind = 'view' and a.subject = v_subject
          and a.subject_id is not distinct from v_id
          and a.created_at > now() - interval '10 minutes') then
    return;
  end if;
  if not public.rate_limit_ok('access_log', 600, 3600) then return; end if;
  insert into public.access_log (user_id, user_name, user_role, kind, subject, subject_id, row_count, ip)
  values (v_uid, v_name, v_role, p_kind, v_subject, v_id,
          case when p_rows between 0 and 10000000 then p_rows end, public.request_ip());
end;
$$;
revoke execute on function public.log_access(text, text, text, integer) from public, anon;
grant  execute on function public.log_access(text, text, text, integer) to authenticated;

-- ---------- The safeguard check learns the new tables --------------------------
-- Identical to migration 033 except for three names added to the list of tables
-- that are a log themselves: access_log (above), alert_emails and scheduled_jobs
-- (migration 037). A name on the list for a table that does not exist is ignored.

create or replace function public.security_guard()
returns table (check_name text, object text, detail text)
language plpgsql stable security definer set search_path = ''
as $$
declare
  -- Reached only through functions, never directly: no policy is correct.
  c_no_policy constant text[] := array['order_submissions', 'rate_limit_hits'];
  -- Keep their own history, or are a log themselves, or hold nothing a person edits.
  c_no_log constant text[] := array[
    'audit_log', 'access_log', 'alert_dismissals', 'alert_emails', 'benchmark_prices', 'client_errors',
    'consents', 'login_attempts', 'notifications', 'order_line_costs', 'order_status_history',
    'order_submissions', 'price_history', 'rate_limit_hits', 'scheduled_jobs', 'stock_batches',
    'stock_movements', 'ticket_messages', 'warehouse_stock'];
  -- What a visitor with no login may read, and call.
  c_public_tables constant text[] := array['categories', 'cities', 'content_pages', 'help_articles', 'products', 'sectors'];
  c_public_functions constant text[] := array['check_pincode', 'compute_price_from', 'round_price', 'support_channels',
                                              'login_gate', 'record_login_attempt', 'log_client_error'];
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
