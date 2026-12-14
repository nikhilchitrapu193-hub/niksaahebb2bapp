-- =============================================================================
-- Migration 030: every order that goes out for delivery has a delivery code (14 Dec 2026)
--
-- The code was created only by dispatch_trip(). An order moved to "out for
-- delivery" with the status button, or started by the driver, had none: the
-- customer saw no code and the driver could finish without asking for one.
--   1. A trigger gives an order its code the moment its status becomes
--      out_for_delivery, whichever way it got there (dispatch_trip() has
--      already written one, so the trigger leaves that alone).
--   2. Orders already out for delivery without a code get one now.
--   3. A driver can no longer mark an order delivered through
--      set_order_status(): with a code on the order, only complete_delivery()
--      (which compares the code) finishes it. Order staff keep the button:
--      they can see the code anyway, and their change is in the audit log.
-- =============================================================================

create function public.ensure_delivery_code()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'out_for_delivery' and old.status is distinct from new.status then
    insert into public.order_delivery_codes (order_id, code)
    values (new.id, lpad((floor(random() * 10000))::int::text, 4, '0'))
    on conflict (order_id) do nothing;
  end if;
  return new;
end;
$$;
revoke execute on function public.ensure_delivery_code() from public, anon, authenticated;
-- BEFORE, so the code exists when the AFTER trigger orders_notify builds the "on its way" message.
create trigger orders_ensure_delivery_code before update of status on public.orders
  for each row execute function public.ensure_delivery_code();

insert into public.order_delivery_codes (order_id, code)
select o.id, lpad((floor(random() * 10000))::int::text, 4, '0')
from public.orders o
where o.status = 'out_for_delivery'
on conflict (order_id) do nothing;

CREATE OR REPLACE FUNCTION public.set_order_status(p_order_id uuid, p_new order_status, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role    public.user_role := (select public.app_role());
  v_uid     uuid := (select auth.uid());
  v_order   public.orders;
  v_allowed boolean := false;
  v_item    record;
begin
  if v_role is null then raise exception 'Not authenticated' using errcode = '42501'; end if;
  select * into v_order from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;

  if v_role = 'admin' then
    v_allowed := (select public.has_permission('orders', 'edit'))
             and (select public.in_my_scope(v_order.city_id, v_order.warehouse_id))
             and case v_order.status
                   when 'placed'           then p_new in ('confirmed', 'cancelled')
                   when 'confirmed'        then p_new in ('packed', 'cancelled')
                   when 'packed'           then p_new in ('out_for_delivery', 'cancelled')
                   when 'out_for_delivery' then p_new in ('delivered', 'cancelled')
                   else false
                 end;
    if v_allowed and v_order.approval_status = 'pending' and p_new <> 'cancelled' then
      raise exception 'This order is waiting for the customer''s approval; it can be confirmed once they approve it.';
    end if;
  elsif v_role = 'restaurant' then
    v_allowed := v_order.restaurant_id = (select public.my_restaurant_id()) and v_order.status = 'placed' and p_new = 'cancelled';
  elsif v_role = 'delivery' then
    v_allowed := v_order.assigned_to = v_uid
                 and ((v_order.status = 'packed' and p_new = 'out_for_delivery') or (v_order.status = 'out_for_delivery' and p_new = 'delivered'));
  end if;
  if not v_allowed then
    raise exception 'You cannot move this order from % to %', v_order.status, p_new using errcode = '42501';
  end if;
  -- Rule (030): a driver finishes a delivery only through complete_delivery(), which checks the customer's code.
  if v_role = 'delivery' and p_new = 'delivered' and exists (select 1 from public.order_delivery_codes dc where dc.order_id = p_order_id) then
    raise exception 'Use Complete delivery and enter the 4-digit code the customer gives you';
  end if;
  if p_new = 'out_for_delivery' and v_order.assigned_to is null then
    raise exception 'Assign a delivery person before dispatching this order';
  end if;

  update public.orders set status = p_new where id = p_order_id;
  if p_new = 'cancelled' then
    for v_item in select product_id, quantity from public.order_items where order_id = p_order_id loop
      perform public.apply_stock_movement(v_order.warehouse_id, v_item.product_id, v_item.quantity, 'order_cancelled', null, p_order_id, null, v_order.order_number);
    end loop;
  end if;
  insert into public.order_status_history (order_id, from_status, to_status, changed_by, note)
  values (p_order_id, v_order.status, p_new, v_uid, left(p_note, 300));
end;
$function$;
