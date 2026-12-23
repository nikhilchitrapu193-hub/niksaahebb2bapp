-- =============================================================================
-- 033 · security_monitoring — sign-in history, a lockout, app errors, and the
--       things worth a super admin's attention, gathered in one place
--
-- What this can and cannot do on the free plan, stated plainly:
--   * Sign-in attempts made through this app's login pages are recorded, and
--     repeated failures from one address are made to wait.
--   * Someone guessing passwords by calling Supabase directly never touches this
--     code. Supabase's own rate limits apply there, and the hook that would let
--     us refuse those attempts ourselves exists only on the Teams plan.
--   * Two-step login (031) is therefore what actually protects the super admin;
--     this migration is what makes an attempt visible.
-- =============================================================================

alter table public.company_settings
  add column if not exists work_start_hour smallint not null default 6  check (work_start_hour between 0 and 23),
  add column if not exists work_end_hour   smallint not null default 23 check (work_end_hour between 1 and 24);

comment on column public.company_settings.work_start_hour is
  'Hour of the day (India time) the business starts. A sensitive change by staff outside start..end raises an alert.';

-- ---------- Who is asking -----------------------------------------------------
-- PostgREST hands the request headers to the database. Supabase sits behind
-- Cloudflare, which sets cf-connecting-ip itself and overwrites anything a
-- visitor sends under that name; x-forwarded-for is only the fallback, because
-- its first entry can be supplied by the caller. Null when there is no HTTP
-- request at all (migrations, scheduled jobs).
create or replace function public.request_ip()
returns text language sql stable security definer set search_path = '' as $$
  select nullif(trim(coalesce(
           nullif(h ->> 'cf-connecting-ip', ''),
           nullif(h ->> 'x-real-ip', ''),
           split_part(coalesce(h ->> 'x-forwarded-for', ''), ',', 1))), '')
  from (select nullif(current_setting('request.headers', true), '')::json as h) r;
$$;
revoke execute on function public.request_ip() from public, anon, authenticated;

-- One place that writes an event into the change log with the person's name and
-- role as they are today (032 does the same for row changes).
create or replace function public.write_audit_event(p_table text, p_row_id text, p_action text, p_changes jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid  uuid := (select auth.uid());
  v_name text;
  v_role text;
begin
  if v_uid is not null then
    select p.full_name, p.team_role into v_name, v_role from public.profiles p where p.id = v_uid;
  end if;
  insert into public.audit_log (table_name, row_id, action, changed_by, changed_by_name, changed_by_role, changes)
  values (p_table, coalesce(p_row_id, ''), p_action, v_uid, coalesce(v_name, case when v_uid is null then 'system' end), v_role, p_changes);
end;
$$;
revoke execute on function public.write_audit_event(text, text, text, jsonb) from public, anon, authenticated;

-- Left over from Supabase's defaults and used by nothing: the right to attach a
-- trigger to a table, to reference it from a new table, or to empty it.
revoke truncate, trigger, references on all tables in schema public from anon, authenticated;

-- ---------- A small rate limiter ----------------------------------------------
-- For the endpoints a visitor can WRITE through without signing in. It is not
-- used on read endpoints: by the time the database can count a request it has
-- already paid for it, so that kind of protection belongs at the edge.
create unlogged table if not exists public.rate_limit_hits (
  bucket text        not null,
  who    text        not null,
  hit_at timestamptz not null default now()
);
create index if not exists rate_limit_hits_lookup on public.rate_limit_hits (bucket, who, hit_at desc);
alter table public.rate_limit_hits enable row level security;   -- no policies: only the function below touches it
revoke all on public.rate_limit_hits from anon, authenticated;

create or replace function public.rate_limit_ok(p_bucket text, p_max integer, p_window_seconds integer)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_who text := coalesce(public.request_ip(), (select auth.uid())::text, 'unknown');
  v_n   integer;
begin
  select count(*) into v_n from public.rate_limit_hits
   where bucket = p_bucket and who = v_who and hit_at > now() - make_interval(secs => p_window_seconds);
  if v_n >= p_max then return false; end if;
  insert into public.rate_limit_hits (bucket, who) values (p_bucket, v_who);
  return true;
end;
$$;
revoke execute on function public.rate_limit_ok(text, integer, integer) from public, anon, authenticated;

-- ---------- Sign-in history ----------------------------------------------------
create table if not exists public.login_attempts (
  id         bigint generated always as identity primary key,
  email      text,                 -- kept only when it matches an account; a mistyped address is not stored
  email_hash text        not null, -- so repeated tries at one address can still be counted
  user_id    uuid,
  succeeded  boolean     not null,
  ip         text,
  app        text,
  created_at timestamptz not null default now()
);
create index if not exists login_attempts_recent on public.login_attempts (email_hash, created_at desc);
create index if not exists login_attempts_when   on public.login_attempts (created_at desc);
alter table public.login_attempts enable row level security;

drop policy if exists login_attempts_select on public.login_attempts;
create policy login_attempts_select on public.login_attempts for select to authenticated
  using ((select public.has_permission('audit', 'view')));
revoke all on public.login_attempts from anon, authenticated;
grant select on public.login_attempts to authenticated;

-- May this address try this email right now? Counted per email AND per address,
-- so somebody hammering an account from elsewhere cannot lock its owner out.
-- The answer is the same whether or not the account exists.
create or replace function public.login_gate(p_email text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_hash  text := encode(sha256(convert_to(lower(trim(coalesce(p_email, ''))), 'UTF8')), 'hex');
  v_ip    text := public.request_ip();
  v_fails integer;
  v_last  timestamptz;
  v_lock  integer;
  v_wait  integer := 0;
begin
  -- With no address to tell the owner from a stranger, a lock would only hand
  -- the stranger a way to keep the owner out. Fail open.
  if v_ip is null then return jsonb_build_object('allowed', true, 'wait_seconds', 0); end if;
  select count(*), max(a.created_at) into v_fails, v_last
    from public.login_attempts a
   where a.email_hash = v_hash and a.ip = v_ip and not a.succeeded
     and a.created_at > now() - interval '15 minutes'
     and a.created_at > coalesce((select max(s.created_at) from public.login_attempts s
                                   where s.email_hash = v_hash and s.succeeded), '-infinity'::timestamptz);
  v_lock := case when v_fails >= 10 then 900 when v_fails >= 8 then 300 when v_fails >= 5 then 60 else 0 end;
  if v_lock > 0 then
    v_wait := greatest(0, v_lock - extract(epoch from (now() - v_last))::integer);
  end if;
  return jsonb_build_object('allowed', v_wait = 0, 'wait_seconds', v_wait);
end;
$$;

-- A failure may be reported by anyone (capped per address). A success is only
-- believed from the signed-in account itself, so it cannot be faked to clear
-- somebody else's failures.
create or replace function public.record_login_attempt(p_email text, p_succeeded boolean, p_app text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_email text := lower(trim(coalesce(p_email, '')));
  v_hash  text := encode(sha256(convert_to(v_email, 'UTF8')), 'hex');
  v_uid   uuid := (select auth.uid());
  v_user  uuid;
begin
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

revoke execute on function public.login_gate(text), public.record_login_attempt(text, boolean, text) from public;
grant  execute on function public.login_gate(text), public.record_login_attempt(text, boolean, text) to anon, authenticated;

-- ---------- Faults in the browser ----------------------------------------------
-- A page that breaks for a customer normally goes unreported. This is where the
-- app writes such faults down, including anything the content security policy
-- refused to load.
create table if not exists public.client_errors (
  id         bigint generated always as identity primary key,
  kind       text        not null default 'error' check (kind in ('error', 'rejection', 'csp')),
  message    text        not null,
  source     text,
  page       text,
  user_id    uuid,
  user_agent text,
  ip         text,
  created_at timestamptz not null default now()
);
create index if not exists client_errors_when on public.client_errors (created_at desc);
alter table public.client_errors enable row level security;

drop policy if exists client_errors_select on public.client_errors;
create policy client_errors_select on public.client_errors for select to authenticated
  using ((select public.has_permission('audit', 'view')));
revoke all on public.client_errors from anon, authenticated;
grant select on public.client_errors to authenticated;

create or replace function public.log_client_error(p_kind text, p_message text, p_source text default null, p_page text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(trim(p_message), '') = '' then return; end if;
  if not public.rate_limit_ok('client_error', 20, 3600) then return; end if;
  insert into public.client_errors (kind, message, source, page, user_id, user_agent, ip)
  values (case when p_kind in ('error', 'rejection', 'csp') then p_kind else 'error' end,
          left(p_message, 500), left(p_source, 300), left(p_page, 200), (select auth.uid()),
          left(nullif(current_setting('request.headers', true), '')::json ->> 'user-agent', 200),
          public.request_ip());
end;
$$;
revoke execute on function public.log_client_error(text, text, text, text) from public;
grant  execute on function public.log_client_error(text, text, text, text) to anon, authenticated;

-- ---------- The safeguards, checked by the database itself ------------------------
-- Every rule this app relies on, as one question: "is anything missing?". No
-- rows means all is in place. It is read by the Alerts panel (so a gap shows on
-- the dashboard the moment it opens), by the test suite (so a migration that
-- forgets a rule fails before it ships) and by the nightly check in GitHub.
--
-- Adding a table? It needs row security, a policy and a change-log trigger — or
-- a line in one of the three lists below saying why not. That is deliberate:
-- an exception has to be written down here to exist.
create or replace function public.security_guard()
returns table (check_name text, object text, detail text)
language plpgsql stable security definer set search_path = ''
as $$
declare
  -- Reached only through functions, never directly: no policy is correct.
  c_no_policy constant text[] := array['order_submissions', 'rate_limit_hits'];
  -- Keep their own history, or are a log themselves, or hold nothing a person edits.
  c_no_log constant text[] := array[
    'audit_log', 'alert_dismissals', 'benchmark_prices', 'client_errors', 'consents', 'login_attempts',
    'notifications', 'order_line_costs', 'order_status_history', 'order_submissions', 'price_history',
    'rate_limit_hits', 'stock_batches', 'stock_movements', 'ticket_messages', 'warehouse_stock'];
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

-- ---------- Alerts ---------------------------------------------------------------
create table if not exists public.alert_dismissals (
  alert_key    text primary key,
  dismissed_by uuid references public.profiles (id),
  dismissed_at timestamptz not null default now()
);
alter table public.alert_dismissals enable row level security;
drop policy if exists alert_dismissals_select on public.alert_dismissals;
create policy alert_dismissals_select on public.alert_dismissals for select to authenticated
  using ((select public.has_permission('audit', 'view')));
revoke all on public.alert_dismissals from anon, authenticated;
grant select on public.alert_dismissals to authenticated;

-- Everything worth a second look, worked out from the change log and the sign-in
-- history each time it is asked for. Nothing is stored, so nothing can go stale;
-- "dismissed" is remembered by key.
create or replace function public.security_alerts(p_days integer default 14)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_since timestamptz := now() - make_interval(days => least(greatest(coalesce(p_days, 14), 1), 90));
  v_start integer;
  v_end   integer;
  v_out   jsonb;
begin
  if not (select public.has_permission('audit', 'view')) then
    raise exception 'You do not have permission to see security alerts' using errcode = '42501';
  end if;
  select work_start_hour, work_end_hour into v_start, v_end from public.company_settings where id;

  with a as (
    select al.id, al.table_name, al.row_id, al.action, al.changed_at, al.changes,
           coalesce(al.changed_by_name, p.full_name, 'system')  as actor,
           coalesce(al.changed_by_role, p.team_role)            as actor_role,
           extract(hour from al.changed_at at time zone 'Asia/Kolkata')::integer as hr
    from public.audit_log al
    left join public.profiles p on p.id = al.changed_by
    where al.changed_at >= v_since
  ),
  alerts (key, severity, title, detail, at) as (
    -- What a role may do, or which roles exist.
    select 'perm:' || min(id), 'high', 'Permissions were changed',
           count(*) || ' change(s) to roles and permissions by ' || actor, max(changed_at)
    from a where table_name in ('role_permissions', 'team_roles')
    group by actor, date_trunc('hour', changed_at)

    union all
    -- Somebody's login altered by another person.
    select 'login:' || id, 'high',
           case when changes ? 'password_set' then 'A password was set for someone' else 'A login email was changed' end,
           coalesce(changes -> 'password_set' ->> 'email',
                    (changes -> 'email' ->> 'old') || ' → ' || (changes -> 'email' ->> 'new'), 'a login') || ' — by ' || actor,
           changed_at
    from a where table_name = 'auth.users'

    union all
    -- A person's access.
    select 'role:' || a.id, 'high', 'A person''s access was changed',
           coalesce((select s.full_name from public.profiles s where s.id::text = a.row_id), 'Someone')
           || ': app ' || coalesce(changes -> 'role' ->> 'old', '—') || ' → ' || coalesce(changes -> 'role' ->> 'new', '—')
           || ', role ' || coalesce(changes -> 'team_role' ->> 'old', '—') || ' → ' || coalesce(changes -> 'team_role' ->> 'new', '—')
           || ' — by ' || actor,
           changed_at
    from a where table_name = 'profiles' and action = 'update' and (changes ? 'role' or changes ? 'team_role')

    union all
    -- Deliveries held or released.
    select 'hold:' || id, 'medium',
           case when coalesce((changes -> 'hold_orders' ->> 'new')::boolean, false)
                  or coalesce((changes -> 'hold_dispatch' ->> 'new')::boolean, false)
                then 'Deliveries were put on hold' else 'A delivery hold was released' end,
           coalesce(nullif(coalesce(changes -> 'hold_reason' ->> 'new', changes -> 'hold_reason' ->> 'old'), ''), 'no reason recorded')
           || ' — by ' || actor,
           changed_at
    from a where table_name = 'outlets' and action = 'update' and (changes ? 'hold_orders' or changes ? 'hold_dispatch')

    union all
    -- Two-step login taken off an account.
    select 'twostep:' || id, 'high', 'Two-step login was removed from an account', actor, changed_at
    from a where table_name = 'two_step' and changes ->> 'event' = 'removed'

    union all
    -- Wrong authenticator codes, three or more in an hour.
    select 'codes:' || min(id), 'medium', 'Wrong two-step codes entered',
           count(*) || ' rejected code(s) for ' || actor, max(changed_at)
    from a where table_name = 'two_step' and changes ->> 'event' = 'code_rejected'
    group by actor, date_trunc('hour', changed_at) having count(*) >= 3

    union all
    -- A price cut by more than 30% in one go.
    select 'price:' || a.id, 'medium', 'A price was cut by more than 30%',
           coalesce((select pr.name from public.products pr where pr.id::text = a.row_id), 'A product')
           || ': ₹' || (changes -> 'price' ->> 'old') || ' → ₹' || (changes -> 'price' ->> 'new') || ' — by ' || actor,
           changed_at
    from a where table_name = 'products' and action = 'update' and changes ? 'price'
      and (changes -> 'price' ->> 'old')::numeric > 0
      and (changes -> 'price' ->> 'new')::numeric < 0.7 * (changes -> 'price' ->> 'old')::numeric

    union all
    -- Order lines altered by office staff after the order had left. A driver
    -- recording a doorstep return is the normal case and is not flagged.
    select 'afterdispatch:' || min(a.id), 'high', 'An order was changed after it left',
           count(*) || ' line change(s) on ' || o.order_number || ' — by ' || a.actor, max(a.changed_at)
    from (select * from a where table_name = 'order_items' and action in ('update', 'delete')) a
    join public.orders o on o.id = coalesce(
           (select oi.order_id from public.order_items oi where oi.id::text = a.row_id),
           -- A deleted line carries its order in the row itself. CASE, so the cast is only
           -- ever tried on something that is a UUID: one odd row must not break the list.
           case when a.changes ->> 'order_id' ~ '^[0-9a-fA-F-]{36}$' then (a.changes ->> 'order_id')::uuid end)
    where a.actor_role is not null and a.actor_role <> 'driver'
      and a.changed_at > (select min(h.created_at) from public.order_status_history h
                           where h.order_id = o.id and h.to_status = 'out_for_delivery')
    group by o.order_number, a.actor

    union all
    -- Sensitive changes by staff outside working hours.
    select 'hours:' || min(id), 'medium', 'Sensitive changes outside working hours',
           count(*) || ' change(s) by ' || actor || ' between ' || to_char(min(changed_at) at time zone 'Asia/Kolkata', 'HH24:MI')
           || ' and ' || to_char(max(changed_at) at time zone 'Asia/Kolkata', 'HH24:MI'),
           max(changed_at)
    from a where table_name in ('role_permissions', 'team_roles', 'company_settings', 'profiles', 'auth.users', 'payments', 'price_lists', 'price_list_items')
      and actor_role is not null and (hr < v_start or hr >= v_end)
    group by actor, (changed_at at time zone 'Asia/Kolkata')::date

    union all
    -- Twenty or more deletions by one person within an hour.
    select 'bulk:' || min(id), 'high', 'Many records were deleted at once',
           count(*) || ' deletion(s) by ' || actor, max(changed_at)
    from a where action = 'delete'
    group by actor, date_trunc('hour', changed_at) having count(*) >= 20

    union all
    -- Five or more failed sign-ins at one address within an hour.
    select 'signin:' || min(l.id), 'high', 'Repeated failed sign-ins',
           count(*) || ' failed attempt(s) for ' || coalesce(max(l.email), 'an address with no account')
           || ' from ' || count(distinct coalesce(l.ip, 'unknown')) || ' network address(es)',
           max(l.created_at)
    from public.login_attempts l
    where not l.succeeded and l.created_at >= v_since
    group by l.email_hash, date_trunc('hour', l.created_at) having count(*) >= 5

    union all
    -- A staff login that did not exist before.
    select 'staff:' || id, 'medium', 'A new staff account was created',
           coalesce(nullif(changes ->> 'full_name', ''), 'Someone') || ' ('
           || coalesce(changes ->> 'team_role', changes ->> 'role') || ') — by ' || actor, changed_at
    from a where table_name = 'profiles' and action = 'insert' and changes ->> 'role' in ('admin', 'delivery')

    union all
    -- The password was right and the authenticator code never came. Either the
    -- owner walked away at the code screen, or somebody else has the password.
    -- Read from Supabase's own session table, so it does not depend on which
    -- page or script was used to sign in.
    select 'halfsignin:' || s.id, 'high', 'A password was accepted but the two-step code was never entered',
           coalesce(p.full_name, 'An account') || ' — from ' || coalesce(host(s.ip), 'an unknown address')
           || '. If that was not you, change that password now.', s.created_at
    from auth.sessions s join public.profiles p on p.id = s.user_id
    where s.aal::text = 'aal1' and s.created_at >= v_since and s.created_at < now() - interval '10 minutes'
      and (s.not_after is null or s.not_after > now())
      and exists (select 1 from auth.mfa_factors f where f.user_id = s.user_id and f.status::text = 'verified')

    union all
    -- A super admin whose password is still the only thing in the way.
    select 'no2fa:' || p.id, 'medium', 'A super admin has no two-step login',
           coalesce(p.full_name, 'A super admin') || ' can still do everything with a password alone', now()
    from public.profiles p
    where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active
      and not exists (select 1 from auth.mfa_factors f where f.user_id = p.id and f.status::text = 'verified')

    union all
    -- The data wipe is still armed although there is more than the test customer.
    select 'testmode', 'medium', 'Test mode is still on',
           'Reset test data can erase every order while this is on. Switch it off under Settings before real customers order.', now()
    where (select test_mode from public.company_settings where id) and (select count(*) from public.restaurants) > 1

    union all
    -- Someone used "my data" (035) to ask for deletion or a correction.
    select 'privacy:' || id, 'medium',
           case changes ->> 'event' when 'deletion_requested' then 'Someone asked for their data to be deleted'
                                    else 'Someone asked for their data to be corrected' end,
           actor || coalesce(' — ' || nullif(changes ->> 'note', ''), ''), changed_at
    from a where table_name = 'privacy' and changes ->> 'event' in ('deletion_requested', 'correction_requested')

    union all
    -- A safeguard that should be in place and is not (see security_guard above).
    select 'guard:' || g.check_name || ':' || g.object, 'high', 'A safeguard is missing: ' || g.object, g.detail, now()
    from public.security_guard() g

    union all
    -- Pages that broke for somebody in the last day.
    select 'errors:' || current_date, 'low', 'The app reported errors',
           count(*) || ' fault(s) in the last day, most recently: ' || (array_agg(left(message, 120) order by created_at desc))[1],
           max(created_at)
    from public.client_errors where created_at > now() - interval '1 day' having count(*) > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object('key', key, 'severity', severity, 'title', title, 'detail', detail, 'at', at)
                            order by at desc), '[]'::jsonb)
    into v_out
  from (select * from alerts al
         where not exists (select 1 from public.alert_dismissals d where d.alert_key = al.key)
         order by at desc limit 100) shown;
  return v_out;
end;
$$;

-- Dismissing is a judgement that something was looked at, so it is the super
-- admin's to make and it is remembered with their name.
create or replace function public.dismiss_alert(p_key text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can dismiss a security alert' using errcode = '42501';
  end if;
  insert into public.alert_dismissals (alert_key, dismissed_by) values (left(p_key, 200), (select auth.uid()))
  on conflict (alert_key) do nothing;
  if found then
    perform public.write_audit_event('alerts', left(p_key, 200), 'update', jsonb_build_object('event', 'dismissed'));
  end if;
end;
$$;

revoke execute on function public.security_alerts(integer), public.dismiss_alert(text) from public, anon;
grant  execute on function public.security_alerts(integer), public.dismiss_alert(text) to authenticated;

-- ---------- Who is signed in ---------------------------------------------------
-- Read from Supabase's own session table. Everyone sees their own sessions; a
-- super admin sees everybody's.
create or replace function public.active_sessions()
returns table (id uuid, user_id uuid, full_name text, role text, signed_in_at timestamptz,
               last_active_at timestamptz, two_step boolean, device text, ip text, is_current boolean)
language sql stable security definer set search_path = '' as $$
  select s.id, s.user_id, p.full_name, coalesce(p.team_role, p.role::text),
         s.created_at,
         coalesce(s.refreshed_at at time zone 'UTC', s.updated_at, s.created_at),
         s.aal::text = 'aal2',
         left(s.user_agent, 200), host(s.ip),
         s.id::text = ((select auth.jwt()) ->> 'session_id')
  from auth.sessions s
  left join public.profiles p on p.id = s.user_id
  where (s.not_after is null or s.not_after > now())
    and (s.user_id = (select auth.uid()) or (select public.is_super_admin()))
  order by s.created_at desc;
$$;

-- Ending a session removes it and its refresh token, so that device cannot
-- renew its access. Access it already holds lasts until its token expires (an
-- hour at most on the default setting) — that is how these tokens work.
create or replace function public.end_session(p_session_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid;
begin
  select s.user_id into v_owner from auth.sessions s where s.id = p_session_id;
  if v_owner is null then return; end if;
  if v_owner <> (select auth.uid()) then
    if not (select public.is_super_admin()) then
      raise exception 'Only a super admin can end someone else''s session' using errcode = '42501';
    end if;
    perform public.require_two_step('end another person''s session');
  end if;
  delete from auth.sessions where id = p_session_id;
  perform public.write_audit_event('sessions', v_owner::text, 'delete', jsonb_build_object('event', 'session_ended', 'session', p_session_id));
end;
$$;

revoke execute on function public.active_sessions(), public.end_session(uuid) from public, anon;
grant  execute on function public.active_sessions(), public.end_session(uuid) to authenticated;

-- Housekeeping for these tables (what is deleted, and when) is in 035, with the
-- rest of the retention rules.
