-- =============================================================================
-- Migration 037: security alerts by email, and a scheduler that needs nobody
--
-- Until now an alert waited on the dashboard for someone to sign in and look.
-- This sends it: a short email to every active super admin, a few minutes after
-- the alert first appears.
--
-- How it travels (nothing new is invented; ADR 0035)
--   1. Every five minutes pg_cron runs notifications_tick().
--   2. queue_alert_emails() works out the alerts that have not been emailed yet
--      and puts ONE email per super admin into the existing outbox
--      (notifications, event 'security_alert'). alert_emails remembers which
--      alerts have gone, so each is emailed once.
--   3. The tick then asks the send-notifications Edge Function to send them,
--      through whichever email service is configured there (Resend or Brevo).
--      With no service configured the row is marked "skipped" with the reason,
--      exactly as customer messages are, and an alert says so.
--
-- The email carries the titles only ("Permissions were changed"), never the
-- names, addresses or figures behind them: those stay in the app, behind the
-- login. An email passes through other companies' servers.
--
-- The scheduler
--   The database calls the Edge Function itself (pg_net), so no outside cron
--   service and no GitHub workflow is involved. The function has to know the
--   call really comes from this database: the database makes a long random
--   secret, keeps it in Vault (encrypted, readable by no app role), sends it in
--   a header, and the function asks check_cron_secret() whether it matches. No
--   person ever sees or types the secret.
--   configure_scheduler(project address, publishable key) is run once per
--   environment (docs/deployment.md); until then, and wherever pg_net or Vault
--   is missing, the tick does everything except the call.
--
-- Switches (company_settings), all off until someone turns them on:
--   alert_emails_enabled   email security alerts to super admins
--   alert_email_level      'high' = serious alerts only, 'medium' = serious and medium
--   auto_send_messages     also send customer messages, payment reminders and
--                          standing orders on the five-minute tick (until now
--                          these waited for "Send now")
--
-- Additive. security_alerts() keeps its name, arguments and output; its body
-- moves to security_alerts_all() so the emailer can use it without a login.
-- =============================================================================

alter table public.company_settings
  add column if not exists alert_emails_enabled boolean not null default false,
  add column if not exists alert_email_level    text    not null default 'high' check (alert_email_level in ('high', 'medium')),
  add column if not exists auto_send_messages   boolean not null default false;
comment on column public.company_settings.alert_email_level is
  'high = email serious alerts only; medium = serious and medium. Low alerts are never emailed.';
comment on column public.company_settings.auto_send_messages is
  'On: queued customer messages, payment reminders and standing orders run every five minutes. Off: they wait for "Send now".';

-- Switching the alarm off is one of the things a stolen password should not be able to do quietly.
create or replace function public.enforce_two_step_settings()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.require_two_step is distinct from old.require_two_step
     or new.test_mode is distinct from old.test_mode then
    perform public.require_two_step('change the two-step or test-mode switch');
  end if;
  if old.alert_emails_enabled and not new.alert_emails_enabled then
    perform public.require_two_step('switch security alert emails off');
  end if;
  return new;
end;
$$;
revoke execute on function public.enforce_two_step_settings() from public, anon, authenticated;

-- ---------- Which alerts have been emailed -------------------------------------
create table if not exists public.alert_emails (
  alert_key  text primary key,
  severity   text        not null,
  title      text        not null,
  emailed_at timestamptz not null default now()
);
alter table public.alert_emails enable row level security;
drop policy if exists alert_emails_select on public.alert_emails;
create policy alert_emails_select on public.alert_emails for select to authenticated
  using ((select public.has_permission('audit', 'view')));
revoke all on public.alert_emails from anon, authenticated;
grant select on public.alert_emails to authenticated;

-- ---------- The background jobs and how their last run went --------------------
create table if not exists public.scheduled_jobs (
  job             text primary key check (job in ('send', 'alerts', 'tidy_files')),
  last_request_id bigint,
  last_run_at     timestamptz,
  last_status     integer,      -- HTTP status of that run once the answer is in; 0 = no answer; null = still waiting
  last_error      text,
  answered_at     timestamptz
);
alter table public.scheduled_jobs enable row level security;
drop policy if exists scheduled_jobs_select on public.scheduled_jobs;
create policy scheduled_jobs_select on public.scheduled_jobs for select to authenticated
  using ((select public.has_permission('settings', 'view')));
revoke all on public.scheduled_jobs from anon, authenticated;
grant select on public.scheduled_jobs to authenticated;

-- ---------- pg_net: lets the database call the Edge Function -------------------
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_net')
     and not exists (select 1 from pg_extension where extname = 'pg_net') then
    create extension pg_net;
  end if;
exception when others then
  raise notice 'pg_net could not be switched on here (%). Switch it on under Database -> Extensions; until then nothing is sent on a schedule.', sqlerrm;
end $$;

-- ---------- The scheduler's settings, kept in Vault ----------------------------
create or replace function public.scheduler_ready()
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if to_regclass('vault.decrypted_secrets') is null
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                     where n.nspname = 'net' and p.proname = 'http_post') then
    return false;
  end if;
  return (select count(*) = 3 from vault.decrypted_secrets
           where name in ('project_url', 'publishable_key', 'cron_secret') and coalesce(decrypted_secret, '') <> '');
end;
$$;

-- Run once per environment, as the database owner (docs/deployment.md):
--   select public.configure_scheduler('https://<project-ref>.supabase.co', '<the publishable key from web/js/core/config.js>');
-- Both values are public (the browser already has them). The secret is made here.
create or replace function public.configure_scheduler(p_project_url text, p_publishable_key text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_url text := rtrim(trim(coalesce(p_project_url, '')), '/');
  v_key text := trim(coalesce(p_publishable_key, ''));
  v_id  uuid;
begin
  if to_regclass('vault.decrypted_secrets') is null then
    return 'Vault is not available on this database, so nothing was saved.';
  end if;
  if v_url !~ '^https?://[A-Za-z0-9.:-]+$' then
    raise exception 'Give the project address like https://abcdefgh.supabase.co, with nothing after it';
  end if;
  if v_key !~ '^[A-Za-z0-9._-]{20,}$' or v_key like 'sb_secret_%' then
    raise exception 'Give the publishable key (the one in web/js/core/config.js), never a secret key';
  end if;
  select id into v_id from vault.decrypted_secrets where name = 'project_url';
  if v_id is null then perform vault.create_secret(v_url, 'project_url', 'Address of this project, for run_scheduled_job()');
  else perform vault.update_secret(v_id, v_url); end if;
  v_id := null;
  select id into v_id from vault.decrypted_secrets where name = 'publishable_key';
  if v_id is null then perform vault.create_secret(v_key, 'publishable_key', 'The public key the browser also uses; lets the call through the API gateway');
  else perform vault.update_secret(v_id, v_key); end if;
  if not exists (select 1 from vault.decrypted_secrets where name = 'cron_secret') then
    perform vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'cron_secret',
      'Proves to the send-notifications function that a call comes from this database. Made by the database; nobody needs to know it.');
  end if;
  return case when public.scheduler_ready() then 'Scheduler configured.' else 'Saved, but pg_net is not switched on yet: Database -> Extensions -> pg_net.' end;
end;
$$;

-- The Edge Function asks this, with the service key, whether the secret a caller sent is ours.
create or replace function public.check_cron_secret(p_secret text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if length(coalesce(p_secret, '')) < 32 or to_regclass('vault.decrypted_secrets') is null then return false; end if;
  return exists (select 1 from vault.decrypted_secrets where name = 'cron_secret' and decrypted_secret = p_secret);
end;
$$;

-- Ask the Edge Function to do one job. Returns the request number, or null when the scheduler is not set up.
create or replace function public.run_scheduled_job(p_job text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  v_url    text;
  v_key    text;
  v_secret text;
  v_id     bigint;
begin
  if p_job is null or p_job not in ('send', 'alerts', 'tidy_files') then raise exception 'Unknown job %', p_job; end if;
  if not public.scheduler_ready() then return null; end if;
  select max(decrypted_secret) filter (where name = 'project_url'),
         max(decrypted_secret) filter (where name = 'publishable_key'),
         max(decrypted_secret) filter (where name = 'cron_secret')
    into v_url, v_key, v_secret
  from vault.decrypted_secrets where name in ('project_url', 'publishable_key', 'cron_secret');
  v_id := net.http_post(
    url := v_url || '/functions/v1/send-notifications',
    body := jsonb_build_object('job', p_job, 'limit', 20),
    headers := jsonb_build_object('Content-Type', 'application/json', 'apikey', v_key, 'x-cron-secret', v_secret),
    timeout_milliseconds := 30000);
  insert into public.scheduled_jobs (job, last_request_id, last_run_at)
  values (p_job, v_id, now())
  on conflict (job) do update
    set last_request_id = excluded.last_request_id, last_run_at = excluded.last_run_at,
        last_status = null, last_error = null, answered_at = null;
  return v_id;
end;
$$;

-- pg_net answers later; this copies the answer onto the job so the app can show it.
create or replace function public.resolve_job_answers()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if to_regclass('net._http_response') is null then return; end if;
  update public.scheduled_jobs j
     set last_status = coalesce(r.status_code, 0),
         last_error  = case when r.status_code between 200 and 299 then null
                            else left(coalesce(nullif(r.error_msg, ''), nullif(r.content, ''), 'no answer'), 300) end,
         answered_at = r.created
    from net._http_response r
   where r.id = j.last_request_id and j.last_status is null;
end;
$$;

revoke execute on function public.scheduler_ready(), public.configure_scheduler(text, text), public.check_cron_secret(text),
  public.run_scheduled_job(text), public.resolve_job_answers() from public, anon, authenticated;
grant execute on function public.check_cron_secret(text) to service_role;

-- ---------- The alerts, without the login check --------------------------------
-- security_alerts() below is what the app calls and still checks audit:view.
-- This is its body from migration 033, unchanged, plus six kinds of alert marked
-- NEW: bursts of exports, exports outside working hours, many records opened
-- (all from access_log, migration 036), alert emails switched off, alert emails
-- not going out, and a background job failing.

create or replace function public.security_alerts_all(p_days integer default 14)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_since timestamptz := now() - make_interval(days => least(greatest(coalesce(p_days, 14), 1), 90));
  v_start integer;
  v_end   integer;
  v_out   jsonb;
begin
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
    -- NEW in 037. Copies taken of the data: a burst of exports or print-outs by one person.
    select 'exports:' || min(x.id), 'high', 'Many exports in a short time',
           count(*) || ' export(s) or print-out(s) by ' || coalesce(max(x.user_name), 'someone')
           || coalesce(', ' || sum(x.row_count) || ' rows in all', ''), max(x.created_at)
    from public.access_log x
    where x.kind in ('export', 'print') and x.created_at >= v_since
    group by x.user_id, date_trunc('hour', x.created_at) having count(*) >= 8

    union all
    select 'exporthours:' || min(x.id), 'medium', 'Data was exported outside working hours',
           count(*) || ' export(s) by ' || coalesce(max(x.user_name), 'someone') || ': ' || string_agg(distinct x.subject, ', '),
           max(x.created_at)
    from public.access_log x
    where x.kind = 'export' and x.created_at >= v_since
      and (extract(hour from x.created_at at time zone 'Asia/Kolkata') < v_start
        or extract(hour from x.created_at at time zone 'Asia/Kolkata') >= v_end)
    group by x.user_id, (x.created_at at time zone 'Asia/Kolkata')::date

    union all
    -- One person opening record after record: customers, orders, private files.
    select 'views:' || min(x.id), 'medium', 'Many records opened in a short time',
           count(*) || ' customer, order or file records opened by ' || coalesce(max(x.user_name), 'someone'), max(x.created_at)
    from public.access_log x
    where x.kind = 'view' and x.subject_id is not null and x.created_at >= v_since
    group by x.user_id, date_trunc('hour', x.created_at) having count(*) >= 40

    union all
    -- The alarm itself being switched off.
    select 'alertsoff:' || id, 'high', 'Security alert emails were switched off', 'By ' || actor, changed_at
    from a where table_name = 'company_settings' and action = 'update'
      and changes -> 'alert_emails_enabled' ->> 'old' = 'true' and changes -> 'alert_emails_enabled' ->> 'new' = 'false'

    union all
    -- Alert emails that the email service refused, that nothing is set up to send, or that are stuck.
    select 'alertmail:' || current_date, 'medium', 'Alert emails are not going out',
           case n.status when 'skipped' then 'No email service is set up yet, so the last alert email was not sent'
                         when 'failed'  then 'The email service refused the last alert email'
                         else 'The last alert email has been waiting to be sent for more than half an hour' end
           || coalesce(' (' || nullif(n.error, '') || ')', '') || '. See Settings, Security and privacy.', n.created_at
    from (select status, error, created_at from public.notifications
           where event = 'security_alert' order by created_at desc limit 1) n
    where (select alert_emails_enabled from public.company_settings where id)
      and (n.status in ('failed', 'skipped')
        or (n.status in ('queued', 'sending') and n.created_at < now() - interval '30 minutes'))

    union all
    -- The background jobs that send messages and remove old photos.
    select 'job:' || j.job || ':' || current_date, 'medium', 'A background job is failing',
           case j.job when 'send' then 'Sending messages' when 'alerts' then 'Sending alert emails' else 'Removing old delivery photos' end
           || ': ' || coalesce(nullif(j.last_error, ''), 'the server answered ' || j.last_status), j.last_run_at
    from public.scheduled_jobs j
    where j.last_run_at > now() - interval '2 days' and j.last_status is not null and j.last_status not between 200 and 299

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

create or replace function public.security_alerts(p_days integer default 14)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (select public.has_permission('audit', 'view')) then
    raise exception 'You do not have permission to see security alerts' using errcode = '42501';
  end if;
  return public.security_alerts_all(p_days);
end;
$$;
revoke execute on function public.security_alerts_all(integer) from public, anon, authenticated;
revoke execute on function public.security_alerts(integer) from public, anon;
grant  execute on function public.security_alerts(integer) to authenticated;

-- ---------- Queue the email ----------------------------------------------------
create or replace function public.queue_alert_emails()
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_on      boolean;
  v_level   text;
  v_company text;
  v_new     jsonb;
  v_n       integer;
  v_lines   text;
  v_now     timestamptz := now();
begin
  select alert_emails_enabled, alert_email_level, coalesce(nullif(trim(name), ''), 'Fresh Supply')
    into v_on, v_level, v_company from public.company_settings where id;
  if not coalesce(v_on, false) then return 0; end if;
  -- However noisy a day gets, nobody receives more than twelve of these in 24 hours. What is held back goes in the next one.
  if (select count(distinct emailed_at) from public.alert_emails where emailed_at > v_now - interval '24 hours') >= 12 then return 0; end if;
  if not exists (select 1 from public.profiles p join auth.users u on u.id = p.id
                  where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active and u.email is not null) then
    return 0;
  end if;

  select jsonb_agg(x.a order by x.a ->> 'at' desc) into v_new
  from (select a from jsonb_array_elements(public.security_alerts_all(2)) a
         where (a ->> 'severity' = 'high' or (v_level = 'medium' and a ->> 'severity' = 'medium'))
           and a ->> 'key' not like 'alertmail:%'          -- an email about emails not arriving would not arrive either
           and not exists (select 1 from public.alert_emails e where e.alert_key = a ->> 'key')
         limit 30) x;
  v_n := coalesce(jsonb_array_length(v_new), 0);
  if v_n = 0 then return 0; end if;

  insert into public.alert_emails (alert_key, severity, title, emailed_at)
  select a ->> 'key', a ->> 'severity', a ->> 'title', v_now from jsonb_array_elements(v_new) a
  on conflict (alert_key) do nothing;

  select string_agg('- ' || case a ->> 'severity' when 'high' then 'Serious' else 'Medium' end || ': ' || (a ->> 'title')
                    || ' (' || to_char((a ->> 'at')::timestamptz at time zone 'Asia/Kolkata', 'DD Mon, HH24:MI') || ')',
                    E'\n' order by a ->> 'at' desc)
    into v_lines from jsonb_array_elements(v_new) a;

  insert into public.notifications (event, channel, user_id, to_address, subject, body)
  select 'security_alert', 'email', p.id, u.email,
         v_company || ': ' || v_n || case when v_n = 1 then ' security alert needs a look' else ' security alerts need a look' end,
         case when v_n = 1 then 'A new security alert needs a look:' else v_n || ' new security alerts need a look:' end
         || E'\n\n' || v_lines || E'\n\n'
         || 'Sign in to the admin app the way you always do and open Audit log, then Alerts, to see who, what and when. '
         || 'The details are kept out of this email on purpose, and it contains no link: nothing in a genuine alert email asks you to click.'
         || E'\n\n' || 'You are getting this because you are a super admin of ' || v_company
         || '. Alert emails are switched on and off under Settings, Security and privacy.'
  from public.profiles p join auth.users u on u.id = p.id
  where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active and u.email is not null;
  return v_n;
end;
$$;

-- The sender's claim for alert emails only, so sending them never also sends customer messages.
create or replace function public.claim_alert_emails(p_limit integer default 20)
returns setof public.notifications language plpgsql security definer set search_path = '' as $$
begin
  return query
    update public.notifications n
    set status = 'sending', attempts = attempts + 1
    where n.id in (select id from public.notifications
                    where status = 'queued' and event = 'security_alert'
                    order by created_at limit greatest(1, least(coalesce(p_limit, 20), 200)) for update skip locked)
    returning n.*;
end;
$$;

-- "Send me a test": one email to the super admin who asks, whether or not alert emails are switched on.
create or replace function public.send_test_alert_email()
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_uid     uuid := (select auth.uid());
  v_email   text;
  v_company text;
  v_id      uuid;
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can send a test alert email' using errcode = '42501';
  end if;
  if not public.rate_limit_ok('alert_test', 5, 3600) then
    raise exception 'You have sent several test emails in the last hour. Try again later.';
  end if;
  select u.email into v_email from auth.users u where u.id = v_uid;
  if v_email is null then raise exception 'Your login has no email address'; end if;
  select coalesce(nullif(trim(name), ''), 'Fresh Supply') into v_company from public.company_settings where id;
  insert into public.notifications (event, channel, user_id, to_address, subject, body)
  values ('security_alert', 'email', v_uid, v_email, v_company || ': test of security alert emails',
          'This is a test. Security alert emails from ' || v_company || ' can reach this address.' || E'\n\n' || 'Nothing needs doing.')
  returning id into v_id;
  return v_id;
end;
$$;

-- What the Security screen shows: is it on, who gets it, did the last one go, are the jobs running.
create or replace function public.alert_email_status()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_out jsonb;
begin
  if not (select public.has_permission('settings', 'view')) then
    raise exception 'You do not have permission to see this' using errcode = '42501';
  end if;
  select jsonb_build_object(
    'enabled',    s.alert_emails_enabled,
    'level',      s.alert_email_level,
    'auto_send',  s.auto_send_messages,
    'scheduler_ready', public.scheduler_ready(),
    'recipients', (select coalesce(jsonb_agg(coalesce(nullif(p.full_name, ''), 'A super admin') order by p.full_name), '[]'::jsonb)
                     from public.profiles p join auth.users u on u.id = p.id
                    where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active and u.email is not null),
    'waiting',    (select count(*) from public.notifications n where n.event = 'security_alert' and n.status in ('queued', 'sending')),
    'last',       (select jsonb_build_object('id', n.id, 'status', n.status, 'error', n.error, 'provider', n.provider,
                                             'at', coalesce(n.sent_at, n.created_at))
                     from public.notifications n where n.event = 'security_alert' order by n.created_at desc limit 1),
    'jobs',       (select coalesce(jsonb_agg(jsonb_build_object('job', j.job, 'last_run_at', j.last_run_at, 'status', j.last_status,
                                                                'error', j.last_error) order by j.job), '[]'::jsonb)
                     from public.scheduled_jobs j))
    into v_out
  from public.company_settings s where s.id;
  return v_out;
end;
$$;

-- ---------- The five-minute tick -----------------------------------------------
create or replace function public.notifications_tick()
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_auto boolean;
begin
  perform public.resolve_job_answers();
  perform public.queue_alert_emails();
  select auto_send_messages into v_auto from public.company_settings where id;
  if coalesce(v_auto, false) then
    perform public.run_scheduled_job('send');
  elsif exists (select 1 from public.notifications where event = 'security_alert' and status = 'queued') then
    perform public.run_scheduled_job('alerts');
  end if;
end;
$$;

revoke execute on function public.queue_alert_emails(), public.claim_alert_emails(integer), public.send_test_alert_email(),
  public.alert_email_status(), public.notifications_tick() from public, anon, authenticated;
grant execute on function public.claim_alert_emails(integer) to service_role;
grant execute on function public.send_test_alert_email(), public.alert_email_status() to authenticated;

-- ---------- Housekeeping also trims the two new logs ---------------------------
-- A year and a little, like the other logs (DPDP Rules 2025 ask for a year).
create or replace function public.tidy_housekeeping()
returns void language sql security definer set search_path = '' as $$
  delete from public.rate_limit_hits   where hit_at     < now() - interval '1 day';
  delete from public.order_submissions where created_at < now() - interval '7 days';
  delete from public.login_attempts    where created_at < now() - interval '400 days';
  delete from public.client_errors     where created_at < now() - interval '400 days';
  delete from public.access_log        where created_at < now() - interval '400 days';
  delete from public.alert_emails      where emailed_at < now() - interval '400 days';
$$;
revoke execute on function public.tidy_housekeeping() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('notifications-tick', '*/5 * * * *', 'select public.notifications_tick()');
    raise notice 'pg_cron job notifications-tick scheduled (every five minutes)';
  else
    raise notice 'pg_cron is not installed: nothing is queued or sent on a schedule; "Send now" still works';
  end if;
end $$;
