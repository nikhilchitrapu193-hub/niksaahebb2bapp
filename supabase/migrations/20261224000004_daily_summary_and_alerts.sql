-- =============================================================================
-- Migration 042: a daily summary by email, and the alerts for migrations 039-041
--
-- 1. The daily summary
--    Alert emails (migration 037) only go out when something happens, so a
--    silent inbox means either "nothing happened" or "the alarm is broken", and
--    the two look the same. This sends one short email a day, at an hour you
--    choose (8 in the morning, India time, unless changed), to every active
--    super admin - including on days when there is nothing to say, which then
--    says "All quiet". A day with no email at all is now itself the warning.
--
--    It carries counts and alert titles only: no names, addresses, amounts or
--    links (the same rule as alert emails, and for the same reason: an email
--    passes through other companies' servers).
--
--    How it travels: the five-minute tick that already queues alert emails
--    (notifications_tick) asks queue_daily_summary() too. It queues at the
--    first tick at or after the chosen hour, once per calendar day (alert_emails
--    remembers 'summary:<date>'), so a database that was asleep at that hour
--    still sends when it wakes. It goes out through the same sender, as the
--    same kind of message (event 'security_alert'), so everything that watches
--    alert emails - the "not going out" alert, the status on the Security
--    screen - watches it as well.
--
--    Switches (company_settings): daily_summary_enabled (off until switched
--    on, like alert emails) and daily_summary_hour (0-23).
--
-- 2. The alerts that belong to migrations 039-041
--    The list of alerts is one function, so the five new kinds are added here
--    in one go: many delivery codes looked up, a driver opening many customer
--    numbers, every use of the delete tool, the app opened from an address
--    that is not yours, and a tripwire removed. (The last one is worded "a
--    stored key was removed": function bodies are stored in the database, and
--    nothing stored there says what service_credentials is. Migration 041.)
--
-- 3. Two more things a stolen password must not do quietly: switching the
--    daily summary off, and changing the list of your site's addresses (adding
--    a stranger's address there would silence the alert about it). Both ask
--    for the authenticator code, as switching alert emails off already does.
--
-- Additive.
-- =============================================================================

alter table public.company_settings
  add column if not exists daily_summary_enabled boolean not null default false,
  add column if not exists daily_summary_hour    integer not null default 8 check (daily_summary_hour between 0 and 23);
comment on column public.company_settings.daily_summary_hour is
  'Hour of the day (India time) from which the daily summary email is sent. It goes at the first five-minute run at or after it.';

-- As in migration 037, plus the last two checks.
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
  if old.daily_summary_enabled and not new.daily_summary_enabled then
    perform public.require_two_step('switch the daily summary email off');
  end if;
  if new.site_hosts is distinct from old.site_hosts then
    perform public.require_two_step('change the list of your site''s addresses');
  end if;
  return new;
end;
$$;
revoke execute on function public.enforce_two_step_settings() from public, anon, authenticated;

-- ---------- The alerts ----------------------------------------------------------
-- The body of migration 037, unchanged, plus: five new kinds (marked NEW in 042),
-- "alert emails are not going out" now also watches the daily summary, and the
-- file job is named for what it now removes.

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
    where (select alert_emails_enabled or daily_summary_enabled from public.company_settings where id)
      and (n.status in ('failed', 'skipped')
        or (n.status in ('queued', 'sending') and n.created_at < now() - interval '30 minutes'))

    union all
    -- The background jobs that send messages and remove old photos.
    select 'job:' || j.job || ':' || current_date, 'medium', 'A background job is failing',
           case j.job when 'send' then 'Sending messages' when 'alerts' then 'Sending alert emails' else 'Removing old photos and documents' end
           || ': ' || coalesce(nullif(j.last_error, ''), 'the server answered ' || j.last_status), j.last_run_at
    from public.scheduled_jobs j
    where j.last_run_at > now() - interval '2 days' and j.last_status is not null and j.last_status not between 200 and 299

    union all
    -- NEW in 042, for migration 039. Delivery codes looked up by office staff: five or more by one person in an hour.
    -- A code is read out when a customer rings to say they cannot find it, which is rare.
    select 'codeviews:' || min(x.id), 'high', 'Many delivery codes were looked up',
           count(*) || ' delivery code(s) looked up by ' || coalesce(max(x.user_name), 'someone') || ' within an hour', max(x.created_at)
    from public.access_log x
    where x.subject = 'delivery-code' and x.created_at >= v_since
    group by x.user_id, date_trunc('hour', x.created_at) having count(*) >= 5

    union all
    -- A driver opening customers' numbers faster than a delivery round needs.
    select 'calls:' || min(x.id), 'medium', 'A driver opened many customer numbers',
           count(*) || ' customer number(s) opened by ' || coalesce(max(x.user_name), 'a driver') || ' within an hour', max(x.created_at)
    from public.access_log x
    where x.subject in ('contact-call', 'contact-whatsapp') and x.created_at >= v_since
    group by x.user_id, date_trunc('hour', x.created_at) having count(*) >= 15

    union all
    -- For migration 040. Every use of the delete tool, whoever used it.
    select 'purge:' || id, 'high', 'Old records were deleted',
           coalesce(changes ->> 'count', '?') || ' '
           || case changes ->> 'kind' when 'tickets' then 'closed support ticket(s)' when 'messages' then 'sent message(s)'
                                      when 'documents' then 'customer document file(s)' else 'log line(s)' end
           || ' from before '
           || case when changes ->> 'before' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then to_char((changes ->> 'before')::date, 'DD Mon YYYY') else 'an unknown date' end
           || ' — by ' || actor, changed_at
    from a where table_name = 'retention' and changes ->> 'event' = 'purged'

    union all
    -- For migration 041. The app opened from an address that is not on the list of ours.
    select 'foreign:' || s.origin, 'high', 'The app was opened from an address that is not yours',
           s.origin || ', ' || s.hits || ' time(s), first on ' || to_char(s.first_seen at time zone 'Asia/Kolkata', 'DD Mon')
           || '. If it is yours, add it under Settings, Security and privacy. If it is not, somebody may be running a copy of your site there: '
           || 'do not sign in on it, and tell your customers the real address.', s.last_seen
    from public.site_addresses s
    where s.last_seen >= v_since and not public.host_is_ours(s.host)

    union all
    -- An entry of service_credentials taken away (adding one is routine and is only in the change log).
    select 'storedkey:' || id, 'high', 'A stored key was removed',
           coalesce(nullif(changes ->> 'name', ''), 'One of them') || ' — by ' || actor
           || '. See Settings, Security and privacy.', changed_at
    from a where table_name = 'service_credentials' and action = 'delete'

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

revoke execute on function public.security_alerts_all(integer) from public, anon, authenticated;

-- ---------- The daily summary ------------------------------------------------------
-- What today's email says. Counts and alert titles only.
create or replace function public.daily_summary_text()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  -- Alerts that describe a state rather than an event: they stay until somebody fixes the cause.
  c_open  constant text := '^(no2fa:|testmode$|guard:)';
  -- States of the machinery, reported in their own section below.
  c_state constant text := '^(alertmail:|job:|errors:)';
  v_now     timestamptz := now();
  v_since   timestamptz := now() - interval '24 hours';
  v_company text;
  v_alerts  jsonb := public.security_alerts_all(2);
  v_new     integer;
  v_new_lines  text;
  v_open_lines text;
  v_jobs    text;
  v_failing boolean;
  v_ok int; v_bad int; v_orders int; v_exports int; v_codes int; v_calls int; v_purges int; v_faults int; v_foreign int; v_waiting int;
  v_subject text;
  v_body    text;
begin
  select coalesce(nullif(trim(name), ''), 'Fresh Supply') into v_company from public.company_settings where id;

  select count(*),
         string_agg('- ' || case x.a ->> 'severity' when 'high' then 'Serious' when 'medium' then 'Medium' else 'Low' end || ': ' || (x.a ->> 'title')
                    || ' (' || to_char((x.a ->> 'at')::timestamptz at time zone 'Asia/Kolkata', 'DD Mon, HH24:MI') || ')',
                    E'\n' order by x.rn) filter (where x.rn <= 15)
    into v_new, v_new_lines
  from (select a, row_number() over (order by a ->> 'at' desc) as rn
          from jsonb_array_elements(v_alerts) a
         where a ->> 'key' !~ c_open and a ->> 'key' !~ c_state and (a ->> 'at')::timestamptz >= v_since) x;

  select string_agg('- ' || t.title || case when t.n > 1 then ' (' || t.n || ')' else '' end, E'\n' order by t.title)
    into v_open_lines
  from (select a ->> 'title' as title, count(*) as n from jsonb_array_elements(v_alerts) a
         where a ->> 'key' ~ c_open group by 1) t;

  select string_agg('- ' || case j.job when 'send' then 'Sending messages' when 'alerts' then 'Sending alert emails' else 'Removing old photos and documents' end
                    || ': last ran ' || coalesce(to_char(j.last_run_at at time zone 'Asia/Kolkata', 'DD Mon, HH24:MI'), 'never')
                    || case when j.last_status is null then ', no answer yet'
                            when j.last_status between 200 and 299 then ', fine'
                            else ', FAILED (the reason is on the Security screen)' end, E'\n' order by j.job),
         coalesce(bool_or(j.last_status is not null and j.last_status not between 200 and 299 and j.last_run_at > v_now - interval '2 days'), false)
    into v_jobs, v_failing
  from public.scheduled_jobs j;

  select count(*) filter (where l.succeeded), count(*) filter (where not l.succeeded) into v_ok, v_bad
    from public.login_attempts l where l.created_at >= v_since;
  select count(*) into v_orders  from public.orders o where o.created_at >= v_since;
  select count(*) filter (where x.kind in ('export', 'print')), count(*) filter (where x.subject = 'delivery-code'),
         count(*) filter (where x.subject in ('contact-call', 'contact-whatsapp'))
    into v_exports, v_codes, v_calls
    from public.access_log x where x.created_at >= v_since;
  select count(*) into v_purges  from public.audit_log al where al.table_name = 'retention' and al.changed_at >= v_since;
  select count(*) into v_faults  from public.client_errors e where e.created_at >= v_since;
  select count(*) into v_foreign from public.site_addresses s where s.last_seen >= v_since and not public.host_is_ours(s.host);
  select count(*) into v_waiting from public.notifications n where n.status = 'queued';

  v_subject := v_company || ': daily summary for ' || to_char(v_now at time zone 'Asia/Kolkata', 'DD Mon') || ', '
            || case when v_new = 0 and not v_failing then 'all quiet'
                    when v_new = 0 then 'a background job is failing'
                    when v_new = 1 then '1 new alert'
                    else v_new || ' new alerts' end;

  v_body := 'Daily summary for ' || to_char(v_now at time zone 'Asia/Kolkata', 'Dy DD Mon YYYY') || ', covering the last 24 hours.' || E'\n\n'
    || case when v_new = 0 then 'All quiet: no new security alerts.'
            else v_new || case when v_new = 1 then ' new security alert:' else ' new security alerts:' end || E'\n' || v_new_lines
                 || case when v_new > 15 then E'\n' || '...and ' || (v_new - 15) || ' more' else '' end end
    || case when v_open_lines is not null then E'\n\n' || 'Still open until somebody deals with them:' || E'\n' || v_open_lines else '' end
    || E'\n\n' || 'Activity' || E'\n'
    || '- Sign-ins: ' || v_ok || ' successful, ' || v_bad || ' failed' || E'\n'
    || '- Orders placed: ' || v_orders || E'\n'
    || '- Exports and print-outs by staff: ' || v_exports || E'\n'
    || '- Delivery codes looked up by staff: ' || v_codes || E'\n'
    || '- Customer numbers opened by drivers: ' || v_calls || E'\n'
    || '- Uses of the delete tool: ' || v_purges || E'\n'
    || '- Faults the app reported: ' || v_faults || E'\n'
    || '- Addresses the app was opened from that are not yours: ' || v_foreign
    || E'\n\n' || 'Behind the scenes' || E'\n'
    || '- Messages waiting to be sent: ' || v_waiting || E'\n'
    || coalesce(v_jobs, '- No background job has run yet')
    || E'\n\n' || 'To see who, what and when, sign in to the admin app the way you always do and open Audit log. '
    || 'This email carries counts and titles only, and no link, on purpose: nothing in a genuine email from this app asks you to click.'
    || E'\n\n' || 'You are getting this because you are a super admin of ' || v_company
    || '. The daily summary is switched on and off under Settings, Security and privacy.';

  return jsonb_build_object('subject', v_subject, 'body', v_body, 'new_alerts', v_new, 'quiet', v_new = 0 and not v_failing);
end;
$$;

-- Called by the five-minute tick. Returns 1 when today's summary was queued just now.
create or replace function public.queue_daily_summary()
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_on    boolean;
  v_hour  integer;
  v_local timestamp := now() at time zone 'Asia/Kolkata';
  v_key   text := 'summary:' || to_char(now() at time zone 'Asia/Kolkata', 'YYYY-MM-DD');
  v_s     jsonb;
begin
  select daily_summary_enabled, daily_summary_hour into v_on, v_hour from public.company_settings where id;
  if not coalesce(v_on, false) or extract(hour from v_local)::integer < v_hour then return 0; end if;
  if exists (select 1 from public.alert_emails e where e.alert_key = v_key) then return 0; end if;
  if not exists (select 1 from public.profiles p join auth.users u on u.id = p.id
                  where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active and u.email is not null) then
    return 0;
  end if;
  v_s := public.daily_summary_text();
  insert into public.alert_emails (alert_key, severity, title, emailed_at)
  values (v_key, 'summary', left(v_s ->> 'subject', 200), now());
  insert into public.notifications (event, channel, user_id, to_address, subject, body)
  select 'security_alert', 'email', p.id, u.email, v_s ->> 'subject', v_s ->> 'body'
  from public.profiles p join auth.users u on u.id = p.id
  where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active and u.email is not null;
  return 1;
end;
$$;

-- The Security screen: read what today's summary would say, without sending anything.
create or replace function public.daily_summary_preview()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can see the daily summary' using errcode = '42501';
  end if;
  return public.daily_summary_text();
end;
$$;

-- "Send it to me now": one copy to the super admin who asks, whether or not the daily summary is switched on.
create or replace function public.send_daily_summary_now()
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := (select auth.uid());
  v_email text;
  v_s     jsonb;
  v_id    uuid;
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can send the daily summary' using errcode = '42501';
  end if;
  if not public.rate_limit_ok('summary_now', 5, 3600) then
    raise exception 'You have sent it several times in the last hour. Try again later.';
  end if;
  select u.email into v_email from auth.users u where u.id = v_uid;
  if v_email is null then raise exception 'Your login has no email address'; end if;
  v_s := public.daily_summary_text();
  insert into public.notifications (event, channel, user_id, to_address, subject, body)
  values ('security_alert', 'email', v_uid, v_email, v_s ->> 'subject', v_s ->> 'body')
  returning id into v_id;
  return v_id;
end;
$$;

-- As in migration 037, plus the three summary fields.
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
                     from public.scheduled_jobs j),
    'summary_enabled', s.daily_summary_enabled,
    'summary_hour',    s.daily_summary_hour,
    'summary_last',    (select max(e.emailed_at) from public.alert_emails e where e.alert_key like 'summary:%'))
    into v_out
  from public.company_settings s where s.id;
  return v_out;
end;
$$;

-- The five-minute tick: as in migration 037, plus the daily summary.
create or replace function public.notifications_tick()
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_auto boolean;
begin
  perform public.resolve_job_answers();
  perform public.queue_alert_emails();
  perform public.queue_daily_summary();
  select auto_send_messages into v_auto from public.company_settings where id;
  if coalesce(v_auto, false) then
    perform public.run_scheduled_job('send');
  elsif exists (select 1 from public.notifications where event = 'security_alert' and status = 'queued') then
    perform public.run_scheduled_job('alerts');
  end if;
end;
$$;

revoke execute on function public.daily_summary_text(), public.queue_daily_summary(), public.daily_summary_preview(),
  public.send_daily_summary_now(), public.alert_email_status(), public.notifications_tick() from public, anon, authenticated;
grant execute on function public.daily_summary_preview(), public.send_daily_summary_now(), public.alert_email_status() to authenticated;

-- ---------- Housekeeping also forgets addresses not seen for over a year ---------
create or replace function public.tidy_housekeeping()
returns void language sql security definer set search_path = '' as $$
  delete from public.rate_limit_hits   where hit_at     < now() - interval '1 day';
  delete from public.order_submissions where created_at < now() - interval '7 days';
  delete from public.login_attempts    where created_at < now() - interval '400 days';
  delete from public.client_errors     where created_at < now() - interval '400 days';
  delete from public.access_log        where created_at < now() - interval '400 days';
  delete from public.alert_emails      where emailed_at < now() - interval '400 days';
  delete from public.site_addresses    where last_seen  < now() - interval '400 days';
$$;
revoke execute on function public.tidy_housekeeping() from public, anon, authenticated;
