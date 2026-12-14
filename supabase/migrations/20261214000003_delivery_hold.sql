-- =============================================================================
-- Migration 028: delivery hold per location (14 Dec 2026)
--
-- A super admin can put ONE delivery location (outlet) of a customer on hold,
-- for example until an overdue invoice is paid, and release it again. Two
-- switches, used alone or together:
--   hold_orders    no new order can be placed for the outlet (by the customer,
--                  by staff on their behalf, by a standing order or a quote);
--   hold_dispatch  orders already placed stay in the warehouse: they cannot go
--                  out for delivery (trip dispatch or a manual status change).
-- The rest of the account is untouched: other outlets order and receive as usual.
-- (Whole account: Customers -> Suspend. Credit only: Sectors -> block credit when overdue.)
--
-- The rule is a trigger on orders, so every path that creates or dispatches an
-- order meets it without changing the order core (place_order_core, dispatch_trip).
-- =============================================================================

alter table public.outlets
  add column hold_orders   boolean not null default false,
  add column hold_dispatch boolean not null default false,
  add column hold_reason   text,
  add column hold_set_by   uuid references public.profiles (id),
  add column hold_set_at   timestamptz;
comment on column public.outlets.hold_orders   is 'Delivery hold: no new orders for this outlet. Set only by set_outlet_hold() (super admin).';
comment on column public.outlets.hold_dispatch is 'Delivery hold: this outlet''s orders cannot go out for delivery. Set only by set_outlet_hold() (super admin).';

-- Every change is in the audit log already: the audit_outlets trigger (020) covers all outlet updates.

-- Rule: only a super admin places or releases a hold; a hold needs a reason the customer can be told.
create function public.set_outlet_hold(p_outlet_id uuid, p_hold_orders boolean, p_hold_dispatch boolean, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_on boolean := coalesce(p_hold_orders, false) or coalesce(p_hold_dispatch, false);
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
begin
  if not (select public.is_super_admin()) then
    raise exception 'Only a super admin can hold or release deliveries to a location' using errcode = '42501';
  end if;
  if v_on and v_reason is null then
    raise exception 'Give a reason for the hold (the customer sees it), for example "Invoice ORD-1042 unpaid"';
  end if;
  update public.outlets
  set hold_orders   = coalesce(p_hold_orders, false),
      hold_dispatch = coalesce(p_hold_dispatch, false),
      hold_reason   = case when v_on then left(v_reason, 300) end,
      hold_set_by   = case when v_on then (select auth.uid()) end,
      hold_set_at   = case when v_on then now() end
  where id = p_outlet_id;
  if not found then raise exception 'Outlet not found'; end if;
end;
$$;
revoke execute on function public.set_outlet_hold(uuid, boolean, boolean, text) from public, anon;
grant  execute on function public.set_outlet_hold(uuid, boolean, boolean, text) to authenticated;

-- Rule: an outlet on hold takes no new order (hold_orders) and sends none out (hold_dispatch).
-- An order gets its outlet either at insert or by the update that stamps outlet_id right after
-- (place_order, migration 020), so both are checked; the error undoes the whole order.
create function public.enforce_outlet_hold()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_outlet public.outlets;
begin
  if new.outlet_id is null then return new; end if;
  select * into v_outlet from public.outlets where id = new.outlet_id;
  if not found then return new; end if;

  if v_outlet.hold_orders and (tg_op = 'INSERT' or old.outlet_id is distinct from new.outlet_id) then
    raise exception 'Orders for % are on hold: %. Please contact us to release it.', v_outlet.name, v_outlet.hold_reason using errcode = 'P0001';
  end if;
  if v_outlet.hold_dispatch and tg_op = 'UPDATE' and new.status = 'out_for_delivery' and old.status is distinct from new.status then
    raise exception 'Order % cannot go out: deliveries to % are on hold (%). A super admin releases the hold under Customers -> Account; or take the order off the trip.',
      new.order_number, v_outlet.name, v_outlet.hold_reason using errcode = 'P0001';
  end if;
  return new;
end;
$$;
revoke execute on function public.enforce_outlet_hold() from public, anon, authenticated;
create trigger orders_enforce_outlet_hold before insert or update of outlet_id, status on public.orders
  for each row execute function public.enforce_outlet_hold();
