-- =============================================================================
-- Migration 038: delivery photos are removed once they have done their job
--
-- A proof-of-delivery photo (bucket delivery-pod) shows a customer's premises
-- and sometimes a person; a loading photo (bucket trip-photos) shows the van.
-- They exist to settle "was it delivered, and in what state". Once the order is
-- paid and nobody is disputing it, keeping them for ever serves no purpose, and
-- India's data-protection rules say personal data goes when its purpose is done.
--
-- The rule (docs/data-protection.md, ADR 0036)
--   A delivery photo is removed when ALL of these are true:
--     - the order was delivered (or cancelled) more than delivery_photo_days ago
--       (company_settings, default 180, never less than 30),
--     - the order is paid (a cancelled order needs no payment),
--     - no support ticket and no reported issue on the order is still open.
--   An unpaid or disputed order keeps its photo until that is settled, but never
--   longer than three years after delivery.
--   A loading photo is removed delivery_photo_days after its trip was closed.
--
-- How
--   Files in Supabase Storage must be deleted through the Storage API; deleting
--   the database row leaves the file behind, and the platform now blocks it. So:
--     files_tick()                (pg_cron, nightly) asks the send-notifications
--                                 Edge Function to run its tidy_files job, only
--                                 when something is due;
--     delivery_photos_due()       tells that job which files to delete;
--     delivery_photos_removed()   records it: the path is cleared and the date
--                                 written on the order or trip. The change log
--                                 records that update like any other.
--   The job can only ever delete what delivery_photos_due() lists, and
--   delivery_photos_removed() re-checks the same rule before it clears anything.
--
-- Additive: three nullable or defaulted columns, four functions, one cron job.
-- =============================================================================

alter table public.company_settings
  add column if not exists delivery_photo_days integer not null default 180 check (delivery_photo_days between 30 and 1095);
comment on column public.company_settings.delivery_photo_days is
  'Days after delivery that a delivery photo is kept, once the order is paid and undisputed. See delivery_photos_due().';

alter table public.orders add column if not exists pod_photo_removed_at timestamptz;
alter table public.trips  add column if not exists pre_departure_photo_removed_at timestamptz;
comment on column public.orders.pod_photo_removed_at is
  'When the proof-of-delivery photo was removed under the keep-period. pod_photo_path is cleared at the same moment.';

-- The rule, in one place, for an order's proof-of-delivery photo.
create or replace function public.pod_photo_due(o public.orders)
returns boolean language sql stable security definer set search_path = '' as $$
  select o.pod_photo_path is not null
     and o.status in ('delivered', 'cancelled')
     and coalesce(o.delivered_at, o.updated_at) < now() - make_interval(days => (select delivery_photo_days from public.company_settings where id))
     and (
           coalesce(o.delivered_at, o.updated_at) < now() - interval '3 years'
        or (    (o.status = 'cancelled' or o.payment_status = 'paid')
            and not exists (select 1 from public.support_tickets t where t.order_id = o.id and t.status not in ('resolved', 'closed'))
            and not exists (select 1 from public.order_issues i where i.order_id = o.id and i.status = 'open'))
         );
$$;

-- …and for a trip's loading photo.
create or replace function public.trip_photo_due(t public.trips)
returns boolean language sql stable security definer set search_path = '' as $$
  select t.pre_departure_photo_path is not null
     and t.status in ('closed', 'cancelled')
     and coalesce(t.closed_at, t.updated_at) < now() - make_interval(days => (select delivery_photo_days from public.company_settings where id));
$$;

-- What the tidy job may delete now. Oldest first, at most 1000 a run (the Storage API's limit per call).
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
    limit greatest(1, least(coalesce(p_limit, 500), 1000)));
$$;

-- Called by the tidy job after the Storage API has deleted the files. Clears only what the rule allows.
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
  else
    raise exception 'Unknown bucket %', p_bucket;
  end if;
  return v_n;
end;
$$;

-- Nightly: wake the tidy job only when there is something for it to do.
create or replace function public.files_tick()
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.resolve_job_answers();
  if exists (select 1 from public.delivery_photos_due(1)) then
    perform public.run_scheduled_job('tidy_files');
  end if;
end;
$$;

revoke execute on function public.pod_photo_due(public.orders), public.trip_photo_due(public.trips),
  public.delivery_photos_due(integer), public.delivery_photos_removed(text, text[]), public.files_tick()
  from public, anon, authenticated;
grant execute on function public.delivery_photos_due(integer), public.delivery_photos_removed(text, text[]) to service_role;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('files-tick', '37 21 * * *', 'select public.files_tick()');
    raise notice 'pg_cron job files-tick scheduled (03:07 India time)';
  else
    raise notice 'pg_cron is not installed: old delivery photos are not removed automatically';
  end if;
end $$;
