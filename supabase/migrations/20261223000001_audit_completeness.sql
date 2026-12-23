-- =============================================================================
-- 032 · audit_completeness — the change log covers what it should, keeps who did
--       it, and cannot be rewritten
--
-- Three faults, found by auditing the live database on 17 Dec 2026:
--
--   1. Nineteen tables had no trail at all. The worst was order_items: a
--      quantity or a price could change inside an order and the log recorded
--      only that the order had been "touched". For a business where the order
--      becomes the invoice, that is the one line that matters.
--   2. The log stored the account id and the screen looked the name up. Remove
--      a staff member and their history became an unknown id.
--   3. service_role held UPDATE, DELETE and TRUNCATE on audit_log. The Edge
--      Functions run with that key, so anything holding it could quietly rewrite
--      history — which is precisely what an audit log exists to prevent.
--
-- A delivery code is never copied into the log. Staff with audit access are not
-- the same people as staff allowed to read a customer's code (migration 029).
-- =============================================================================

-- ---------- 1. Who, as they were at the time --------------------------------
alter table public.audit_log
  add column if not exists changed_by_name text,
  add column if not exists changed_by_role text;

comment on column public.audit_log.changed_by_name is
  'The person''s name at the moment of the change, so history stays readable after an account is removed.';

-- ---------- 2. The writer -----------------------------------------------------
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

-- ---------- 3. The tables that had no trail ----------------------------------
-- order_items first: this is the gap that mattered.
drop trigger if exists audit_order_items on public.order_items;
create trigger audit_order_items              after insert or update or delete on public.order_items
  for each row execute function public.write_audit_log();

drop trigger if exists audit_team_roles on public.team_roles;
create trigger audit_team_roles               after insert or update or delete on public.team_roles
  for each row execute function public.write_audit_log();

drop trigger if exists audit_driver_cash on public.driver_cash;
create trigger audit_driver_cash              after insert or update or delete on public.driver_cash
  for each row execute function public.write_audit_log();

drop trigger if exists audit_delivery_returns on public.delivery_returns;
create trigger audit_delivery_returns         after insert or delete           on public.delivery_returns
  for each row execute function public.write_audit_log();

-- Insert and delete only, and the code itself is stripped above: this records
-- that a code existed for an order, never what it was.
drop trigger if exists audit_order_delivery_codes on public.order_delivery_codes;
create trigger audit_order_delivery_codes     after insert or delete           on public.order_delivery_codes
  for each row execute function public.write_audit_log();

drop trigger if exists audit_goods_receipt_items on public.goods_receipt_items;
create trigger audit_goods_receipt_items      after insert or update or delete on public.goods_receipt_items
  for each row execute function public.write_audit_log();

drop trigger if exists audit_trip_orders on public.trip_orders;
create trigger audit_trip_orders              after insert or delete           on public.trip_orders
  for each row execute function public.write_audit_log();

drop trigger if exists audit_coupon_redemptions on public.coupon_redemptions;
create trigger audit_coupon_redemptions       after insert or delete           on public.coupon_redemptions
  for each row execute function public.write_audit_log();

drop trigger if exists audit_scheduled_prices on public.scheduled_prices;
create trigger audit_scheduled_prices         after insert or update or delete on public.scheduled_prices
  for each row execute function public.write_audit_log();

drop trigger if exists audit_product_city_availability on public.product_city_availability;
create trigger audit_product_city_availability after insert or update or delete on public.product_city_availability
  for each row execute function public.write_audit_log();

-- Deliberately still without a trigger, and why:
--   stock_movements, stock_batches, warehouse_stock, price_history,
--   order_status_history  — each is already its own ledger
--   notifications, ticket_messages                 — machine-written / their own record
--   order_line_costs, benchmark_prices             — derived or reference data
--   audit_log                                      — it must not log itself

-- ---------- 4. Append-only, for everyone -------------------------------------
-- A trigger rather than a grant alone, because a trigger also stops the service
-- key, which is what the Edge Functions hold.
create or replace function public.block_audit_log_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'The audit log is a record of what happened: entries cannot be changed or deleted, by anyone.'
    using errcode = '42501';
end;
$$;
revoke execute on function public.block_audit_log_write() from public, anon, authenticated;

drop trigger if exists audit_log_no_update on public.audit_log;
create trigger audit_log_no_update   before update   on public.audit_log for each row       execute function public.block_audit_log_write();

drop trigger if exists audit_log_no_delete on public.audit_log;
create trigger audit_log_no_delete   before delete   on public.audit_log for each row       execute function public.block_audit_log_write();

drop trigger if exists audit_log_no_truncate on public.audit_log;
create trigger audit_log_no_truncate before truncate on public.audit_log for each statement execute function public.block_audit_log_write();

revoke update, delete, truncate on public.audit_log from anon, authenticated, service_role;
