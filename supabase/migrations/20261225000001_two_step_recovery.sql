-- =============================================================================
-- 043 — A super admin can remove another person's authenticator (lost phone)
--
-- Until now a lost authenticator had one way back besides a spare phone: the
-- Supabase dashboard, which is outside the app and open only to members of the
-- Supabase project. One super admin could do nothing for the other from inside
-- the app. This adds an in-app route, on the Team screen, with one rule that
-- matters more than the rest:
--
--   THE HELPER MUST BE SIGNED IN WITH THEIR OWN AUTHENTICATOR CODE.
--
-- Not "passes if they have none", as most guarded actions do. If a password
-- alone could remove somebody else's second step, then one stolen password
-- would undo two-step login for every account: remove the other person's
-- authenticator, set their password (already possible), sign in as them. With
-- the rule, taking over an account still needs a password AND a phone.
--
-- Two more checks close the hour in which a sign-in token outlives what it was
-- issued for. The helper must HAVE an authenticator right now (so an account
-- whose own was just removed cannot turn round and remove the remover's), and
-- the session the token names must still exist (so "End session" stops this
-- action at once, not within the hour).
--
-- What it does, in one transaction: deletes the person's factors in
-- auth.mfa_factors (their challenges go with them), ends every session they
-- have (so a stolen phone is signed out too), and writes one line to the change
-- log. The alert built from that line names both people. It cannot be used on
-- yourself (your own removal asks for your own code, in Settings), and five an
-- hour is the limit.
--
-- The same effect as the dashboard's "remove factor". Supabase Auth keeps no
-- other record that depends on a factor: checked on the live database, the only
-- tables that reference auth.mfa_factors are its challenges and recovery sets,
-- both ON DELETE CASCADE.  ADR 0042.
-- =============================================================================

-- ---------- 1. Who has two-step login (for the Team screen) -------------------
-- User ids only, and only for a super admin. A person's own status is
-- two_step_status(), as before.
create or replace function public.two_step_users()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can see who has two-step login' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(distinct f.user_id), '[]'::jsonb)
            from auth.mfa_factors f where f.status::text = 'verified');
end;
$$;

-- ---------- 2. Remove another person's authenticator --------------------------
create or replace function public.remove_two_step_for(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid      uuid := (select auth.uid());
  v_sid      text := nullif((select auth.jwt()) ->> 'session_id', '');
  v_name     text;
  v_factors  integer;
  v_sessions integer;
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can remove someone''s two-step login' using errcode = '42501';
  end if;
  if p_user_id is null then raise exception 'Choose a person'; end if;
  if p_user_id = v_uid then
    raise exception 'This is for someone else''s account. Remove your own under Settings, Two-step login.';
  end if;
  -- Strictly the caller's own second step: entered in this session, and still set up now. An account with no
  -- authenticator of its own cannot do this at all.
  if not ((select public.two_step_verified()) and (select public.has_two_step_factor())) then
    raise exception 'Removing someone else''s two-step login needs your own. Set it up under Settings, sign in again and enter the 6-digit code from your authenticator app.'
      using errcode = '42501';
  end if;
  -- A token is honoured for up to an hour after its session is ended. Not here.
  if v_sid is not null and not exists (select 1 from auth.sessions s where s.id::text = v_sid and s.user_id = v_uid) then
    raise exception 'This session has been ended. Sign in again with the 6-digit code from your authenticator app.'
      using errcode = '42501';
  end if;
  if not public.rate_limit_ok('two_step_recovery', 5, 3600) then
    raise exception 'Several were removed in the last hour. Wait a while before the next one.';
  end if;

  select coalesce(nullif(trim(p.full_name), ''), 'This person') into v_name from public.profiles p where p.id = p_user_id;
  if not found then raise exception 'Person not found'; end if;

  delete from auth.mfa_factors f where f.user_id = p_user_id;
  get diagnostics v_factors = row_count;
  if v_factors = 0 then raise exception '% has no two-step login set up', v_name; end if;

  -- Sign them out everywhere: if the phone was stolen and not merely lost, whoever holds it is signed out as well.
  delete from auth.sessions s where s.user_id = p_user_id;
  get diagnostics v_sessions = row_count;

  perform public.write_audit_event('two_step', p_user_id::text, 'delete',
            jsonb_build_object('event', 'removed', 'by_other', true, 'for', v_name, 'sessions_ended', v_sessions));
  return jsonb_build_object('name', v_name, 'sessions_ended', v_sessions);
end;
$$;

revoke execute on function public.two_step_users(), public.remove_two_step_for(uuid) from public, anon;
grant  execute on function public.two_step_users(), public.remove_two_step_for(uuid) to authenticated;

-- ---------- 3. The alert names both people ------------------------------------
-- security_alerts_all() as in 042, with one branch changed: "two-step login was
-- removed". Everything else is word for word the same.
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
    -- Removed by the person themselves (their own code was asked for), or by another super admin for someone who
    -- lost their phone (043). The second kind names both people: it is the one a thief would want to cause.
    select 'twostep:' || id, 'high',
           case when changes ->> 'by_other' = 'true' then 'A super admin removed someone else''s two-step login'
                else 'Two-step login was removed from an account' end,
           case when changes ->> 'by_other' = 'true'
                then coalesce(nullif(changes ->> 'for', ''), 'Someone') || ' — by ' || actor
                     || '. They sign in with a password alone until they set it up again. If the two of you did not agree this, treat both accounts as taken over.'
                else actor end,
           changed_at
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
