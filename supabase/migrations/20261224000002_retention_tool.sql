-- =============================================================================
-- Migration 040: a super admin can delete old records, on purpose and on record
--
-- India's data-protection rules say personal data goes when there is no longer
-- a reason to keep it. Until now nothing old could be deleted at all except by
-- typing SQL. This adds a tool for the four kinds of record that have no
-- legal keep-period of their own, and nothing else:
--
--   kind         what goes
--   tickets      support tickets that are resolved or closed, with their messages
--   messages     the outbox: SMS and emails already sent, failed or skipped
--                (never one still waiting)
--   documents    FSSAI / GST files of customers who have not ordered since the
--                date (the customer stays)
--   logs         sign-in history, browser error reports and the record of views
--                and exports
--
-- Nothing younger than 365 days, for any kind. The DPDP Rules 2025 (rule 8(3))
-- ask for personal data and the logs of its processing to be kept at least a
-- year, so the tool will not go below that; whether a kind must be kept longer
-- is the lawyer's answer (docs/data-protection.md, section 2). The floor is one
-- number per kind in retention_min_days(), so a later migration can raise one.
--
-- Never deletable here: orders, order lines, invoices, payments, credit notes,
-- stock, consents and the change log. How long those must be kept is a question
-- for the accountant and the lawyer (docs/data-protection.md); the change log
-- cannot be deleted by anyone at all (migration 032).
--
-- How it is kept honest
--   - Super admin only, and only in a session that passed the authenticator
--     code. A password alone is not enough, whatever the company switch says.
--   - retention_preview() counts first. retention_delete() must be given that
--     same count; if the number changed in between, nothing is deleted.
--   - One line goes into the change log: who, which kind, older than what, how
--     many. The deleted records themselves are NOT copied into the change log
--     (normally a deleted row is), because that would keep for ever exactly
--     what was meant to go. write_audit_log() learns that one exception, and
--     from now on leaves a ticket's subject line out of the log altogether (a
--     ticket's messages were never in it).
--     The limit: whatever the change log recorded BEFORE this migration stays,
--     because nobody can edit it. In production that is nothing: no ticket had
--     been opened when this was applied.
--   - Every use raises a serious alert (added with the others in migration 042).
--   - Files are removed through the Storage API by the worker that already
--     removes old delivery photos (migration 038, ADR 0036): the two functions
--     it calls now also serve the customer-documents bucket. They keep their
--     names so the worker already running needs no change.
--
-- What it cannot do: reach copies. The nightly database backup keeps a deleted
-- record for up to 30 more days and the weekly files backup for up to 35.
--
-- Additive: one nullable column, one changed line in the change-log writer.
-- =============================================================================

alter table public.restaurants add column if not exists docs_removal_paths text[];
comment on column public.restaurants.docs_removal_paths is
  'Document files waiting to be removed from storage after retention_delete(''documents''). Cleared by the worker once the files are gone.';

-- ---------- The change log: two small changes ------------------------------------
-- Identical to migration 032 except for the first statement of the body, and the
-- three lines that keep a ticket's subject out of the log from now on.
create or replace function public.write_audit_log()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old     jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_new     jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  v_changes jsonb;
  v_row     jsonb := coalesce(v_new, v_old);
  -- Most tables have an id. role_permissions, sectors and the join tables do
  -- not, so build something a person can still recognise.
  v_row_id  text := coalesce(
                      v_row ->> 'id',
                      v_row ->> 'code',
                      nullif(concat_ws('/', v_row ->> 'team_role', v_row ->> 'module', v_row ->> 'action'), ''),
                      nullif(concat_ws('/', v_row ->> 'trip_id', v_row ->> 'order_id'), ''),
                      nullif(concat_ws('/', v_row ->> 'order_id', v_row ->> 'product_id'), ''),
                      nullif(concat_ws('/', v_row ->> 'warehouse_id', v_row ->> 'product_id'), ''),
                      v_row ->> 'user_id',
                      v_row ->> 'order_id',
                      v_row ->> 'product_id',
                      -- Never null: row_id is NOT NULL, and a log entry that cannot
                      -- be written would stop the thing it was only meant to record.
                      -- (customer_users is keyed by user_id and has no id at all;
                      -- getting this wrong broke sign-up in testing.)
                      '');
  v_uid     uuid := (select auth.uid());
  v_name    text;
  v_role    text;
begin
  -- retention_delete() (migration 040) removes old records on purpose and writes
  -- ONE line saying what, how many and who. Copying each removed record in here
  -- would keep it for ever. Only that function sets this; no app role can.
  if tg_op = 'DELETE' and current_setting('fresh.retention_purge', true) = 'on' then return old; end if;

  if tg_op = 'UPDATE' then
    -- Only the columns that actually changed; updated_at alone is not a change.
    select coalesce(jsonb_object_agg(n.key, jsonb_build_object('old', v_old -> n.key, 'new', n.value)), '{}'::jsonb)
    into v_changes
    from jsonb_each(v_new) as n
    where n.key <> 'updated_at' and v_old -> n.key is distinct from n.value;
    if v_changes = '{}'::jsonb then return new; end if;
  else
    v_changes := coalesce(v_new, v_old);
  end if;

  -- A delivery code must not travel into the log. Both shapes above key on the
  -- column name, so removing the key is enough.
  if tg_table_name = 'order_delivery_codes' then
    v_changes := v_changes - 'code';
  end if;
  -- Nor a support ticket's subject line (migration 040). An old ticket can be
  -- deleted; this log cannot, and would otherwise keep what the customer wrote.
  -- Who opened it, when, and each change of status are still recorded.
  if tg_table_name = 'support_tickets' then
    v_changes := v_changes - 'subject';
  end if;

  -- Written down now, not looked up later: the account may be gone by then.
  if v_uid is not null then
    select p.full_name, p.team_role into v_name, v_role
    from public.profiles p where p.id = v_uid;
  end if;

  insert into public.audit_log (table_name, row_id, action, changed_by, changed_by_name, changed_by_role, changes)
  values (tg_table_name, v_row_id, lower(tg_op), v_uid,
          coalesce(v_name, case when v_uid is null then 'system' end), v_role, v_changes);
  return coalesce(new, old);
end;
$$;
revoke execute on function public.write_audit_log() from public, anon, authenticated;

-- ---------- The rules, in one place --------------------------------------------
-- The youngest a record of each kind may be when it is deleted, in days.
create or replace function public.retention_min_days(p_kind text)
returns integer language sql immutable set search_path = '' as $$
  select case p_kind when 'tickets' then 365 when 'messages' then 365 when 'documents' then 365 when 'logs' then 365 end;
$$;

-- What retention_delete(p_kind, …) would remove for records older than p_cut. 'records' is the number that must match.
create or replace function public.retention_count(p_kind text, p_cut timestamptz)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_a bigint; v_b bigint; v_c bigint;
begin
  if p_kind = 'tickets' then
    select count(*), coalesce(sum((select count(*) from public.ticket_messages m where m.ticket_id = t.id)), 0) into v_a, v_b
      from public.support_tickets t
     where t.status in ('resolved', 'closed') and greatest(t.last_message_at, t.updated_at) < p_cut;
    return jsonb_build_object('records', v_a, 'ticket_messages', v_b);
  elsif p_kind = 'messages' then
    select count(*) into v_a from public.notifications n
     where n.status in ('sent', 'failed', 'skipped') and n.created_at < p_cut;
    return jsonb_build_object('records', v_a);
  elsif p_kind = 'documents' then
    select coalesce(sum((r.fssai_doc_path is not null)::int + (r.gst_doc_path is not null)::int), 0), count(*) into v_a, v_b
      from public.restaurants r
     where (r.fssai_doc_path is not null or r.gst_doc_path is not null) and r.created_at < p_cut
       and not exists (select 1 from public.orders o where o.restaurant_id = r.id and o.created_at >= p_cut);
    return jsonb_build_object('records', v_a, 'customers', v_b);
  elsif p_kind = 'logs' then
    select count(*) into v_a from public.login_attempts where created_at < p_cut;
    select count(*) into v_b from public.client_errors  where created_at < p_cut;
    select count(*) into v_c from public.access_log     where created_at < p_cut;
    return jsonb_build_object('records', v_a + v_b + v_c, 'sign_ins', v_a, 'app_errors', v_b, 'views_and_exports', v_c);
  end if;
  raise exception 'Choose tickets, messages, documents or logs';
end;
$$;

-- Who may, and which dates are allowed. Returns the instant the date stands for (midnight, India time).
create or replace function public.retention_check(p_kind text, p_before date)
returns timestamptz language plpgsql stable security definer set search_path = '' as $$
declare
  v_days  integer := public.retention_min_days(p_kind);
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can delete old records' using errcode = '42501';
  end if;
  if v_days is null then raise exception 'Choose tickets, messages, documents or logs'; end if;
  if p_before is null then raise exception 'Choose a date'; end if;
  if p_before > v_today - v_days then
    raise exception 'Choose % or earlier: these records are kept for at least % days', to_char(v_today - v_days, 'DD Mon YYYY'), v_days;
  end if;
  return p_before::timestamp at time zone 'Asia/Kolkata';
end;
$$;

create or replace function public.retention_preview(p_kind text, p_before date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_cut timestamptz := public.retention_check(p_kind, p_before);
begin
  return public.retention_count(p_kind, v_cut)
      || jsonb_build_object('kind', p_kind, 'before', p_before, 'min_days', public.retention_min_days(p_kind));
end;
$$;

create or replace function public.retention_delete(p_kind text, p_before date, p_expected bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_cut    timestamptz := public.retention_check(p_kind, p_before);
  v_counts jsonb;
  v_n      bigint := 0;
  v_m      bigint;
begin
  if not (select public.two_step_verified()) then
    raise exception 'Deleting old records needs two-step login. Set it up under Settings, sign in again and enter the 6-digit code from your authenticator app.'
      using errcode = '42501';
  end if;
  if not public.rate_limit_ok('retention', 10, 3600) then
    raise exception 'Several deletions were run in the last hour. Wait a while before the next one.';
  end if;
  v_counts := public.retention_count(p_kind, v_cut);
  if (v_counts ->> 'records')::bigint is distinct from p_expected then
    raise exception 'The number has changed since you counted (% then, % now). Count again.', coalesce(p_expected::text, 'none'), v_counts ->> 'records';
  end if;

  if p_kind = 'tickets' then
    perform set_config('fresh.retention_purge', 'on', true);
    delete from public.support_tickets t
     where t.status in ('resolved', 'closed') and greatest(t.last_message_at, t.updated_at) < v_cut;
    get diagnostics v_n = row_count;
    perform set_config('fresh.retention_purge', 'off', true);
  elsif p_kind = 'messages' then
    delete from public.notifications n where n.status in ('sent', 'failed', 'skipped') and n.created_at < v_cut;
    get diagnostics v_n = row_count;
  elsif p_kind = 'documents' then
    -- The paths move to the waiting list and the customer shows "no document" at once; the worker removes the files.
    update public.restaurants r
       set docs_removal_paths = coalesce(r.docs_removal_paths, '{}'::text[]) || array_remove(array[r.fssai_doc_path, r.gst_doc_path], null),
           fssai_doc_path = null, gst_doc_path = null
     where (r.fssai_doc_path is not null or r.gst_doc_path is not null) and r.created_at < v_cut
       and not exists (select 1 from public.orders o where o.restaurant_id = r.id and o.created_at >= v_cut);
    v_n := (v_counts ->> 'records')::bigint;
    begin
      perform public.run_scheduled_job('tidy_files');      -- wake the worker now; the nightly run is the fallback
    exception when others then null;
    end;
  else
    delete from public.login_attempts where created_at < v_cut;  get diagnostics v_m = row_count; v_n := v_n + v_m;
    delete from public.client_errors  where created_at < v_cut;  get diagnostics v_m = row_count; v_n := v_n + v_m;
    delete from public.access_log     where created_at < v_cut;  get diagnostics v_m = row_count; v_n := v_n + v_m;
  end if;

  perform public.write_audit_event('retention', p_kind, 'delete',
            v_counts || jsonb_build_object('event', 'purged', 'kind', p_kind, 'before', p_before, 'count', v_n));
  return jsonb_build_object('kind', p_kind, 'before', p_before, 'deleted', v_n);
end;
$$;

revoke execute on function public.retention_min_days(text), public.retention_count(text, timestamptz), public.retention_check(text, date),
  public.retention_preview(text, date), public.retention_delete(text, date, bigint) from public, anon, authenticated;
grant execute on function public.retention_preview(text, date), public.retention_delete(text, date, bigint) to authenticated;

-- ---------- The worker's two functions also serve customer documents -----------
-- Unchanged from migration 038 for delivery-pod and trip-photos. New: the files
-- on restaurants.docs_removal_paths. A path the customer has uploaded to again
-- since (same file name) is no longer the old file, so it is never offered.
create or replace function public.delivery_photos_due(p_limit integer default 500)
returns table (bucket text, path text)
language sql stable security definer set search_path = '' as $$
  (select 'delivery-pod'::text, o.pod_photo_path
     from public.orders o
    where o.pod_photo_path is not null and public.pod_photo_due(o)
    order by o.delivered_at nulls first
    limit greatest(1, least(coalesce(p_limit, 500), 1000)))
  union all
  (select 'trip-photos'::text, t.pre_departure_photo_path
     from public.trips t
    where t.pre_departure_photo_path is not null and public.trip_photo_due(t)
    order by t.closed_at nulls first
    limit greatest(1, least(coalesce(p_limit, 500), 1000)))
  union all
  (select 'customer-documents'::text, d.path
     from public.restaurants r cross join lateral unnest(r.docs_removal_paths) as d(path)
    where r.docs_removal_paths is not null
      and d.path is distinct from r.fssai_doc_path and d.path is distinct from r.gst_doc_path
    limit greatest(1, least(coalesce(p_limit, 500), 1000)));
$$;

create or replace function public.delivery_photos_removed(p_bucket text, p_paths text[])
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_n integer := 0;
begin
  if p_paths is null or cardinality(p_paths) = 0 then return 0; end if;
  if p_bucket = 'delivery-pod' then
    update public.orders o set pod_photo_path = null, pod_photo_removed_at = now()
     where o.pod_photo_path = any (p_paths) and public.pod_photo_due(o);
    get diagnostics v_n = row_count;
  elsif p_bucket = 'trip-photos' then
    update public.trips t set pre_departure_photo_path = null, pre_departure_photo_removed_at = now()
     where t.pre_departure_photo_path = any (p_paths) and public.trip_photo_due(t);
    get diagnostics v_n = row_count;
  elsif p_bucket = 'customer-documents' then
    -- Only what is on a waiting list can be struck off it; nothing else in this bucket is touched.
    select count(*) into v_n
      from public.restaurants r cross join lateral unnest(r.docs_removal_paths) as d(path)
     where r.docs_removal_paths is not null and d.path = any (p_paths);
    update public.restaurants r
       set docs_removal_paths = nullif(array(select x from unnest(r.docs_removal_paths) as x
                                              where x <> all (p_paths)
                                                and x is distinct from r.fssai_doc_path and x is distinct from r.gst_doc_path), '{}'::text[])
     where r.docs_removal_paths is not null;
  else
    raise exception 'Unknown bucket %', p_bucket;
  end if;
  return v_n;
end;
$$;
revoke execute on function public.delivery_photos_due(integer), public.delivery_photos_removed(text, text[]) from public, anon, authenticated;
grant execute on function public.delivery_photos_due(integer), public.delivery_photos_removed(text, text[]) to service_role;

-- Nightly: as in migration 038, plus one tidy-up. A waiting path that the customer has since uploaded to again is
-- the new file, not the old one; it is never offered for removal, so strike it off here or it would wait for ever.
create or replace function public.files_tick()
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.resolve_job_answers();
  update public.restaurants r
     set docs_removal_paths = nullif(array(select x from unnest(r.docs_removal_paths) as x
                                            where x is distinct from r.fssai_doc_path and x is distinct from r.gst_doc_path), '{}'::text[])
   where r.docs_removal_paths is not null
     and (r.fssai_doc_path = any (r.docs_removal_paths) or r.gst_doc_path = any (r.docs_removal_paths));
  if exists (select 1 from public.delivery_photos_due(1)) then
    perform public.run_scheduled_job('tidy_files');
  end if;
end;
$$;
revoke execute on function public.files_tick() from public, anon, authenticated;
