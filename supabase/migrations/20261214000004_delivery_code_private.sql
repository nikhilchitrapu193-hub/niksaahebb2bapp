-- =============================================================================
-- Migration 029: the delivery code is private to the customer (14 Dec 2026)
--
-- The 4-digit delivery code proves the customer received the goods: the driver
-- must ask for it. It sat on the order row (orders.pod_otp), and a driver may
-- read the rows assigned to them, so a driver could look the code up through
-- the API and "deliver" without the customer. The code now lives in its own
-- table that only the customer's account and order staff can read; the driver's
-- app sends what the customer says and complete_delivery() compares it here.
--
--   1. order_delivery_codes (order_id, code) with its own RLS.
--   2. dispatch_trip() writes the code there; complete_delivery() checks it
--      there; notify_order_status() reads it there for the SMS.
--   3. orders.pod_otp is copied over and dropped.
-- =============================================================================

create table public.order_delivery_codes (
  order_id   uuid primary key references public.orders (id) on delete cascade,
  code       text not null check (code ~ '^[0-9]{4}$'),
  created_at timestamptz not null default now()
);
comment on table public.order_delivery_codes is
  'The 4-digit code a customer gives the driver on delivery. Written by dispatch_trip(), checked by complete_delivery(). Never readable by delivery staff.';

alter table public.order_delivery_codes enable row level security;
revoke all on public.order_delivery_codes from anon, authenticated;
grant select on public.order_delivery_codes to authenticated;
grant all on public.order_delivery_codes to service_role;

-- Who may read a code: the customer account the order belongs to, and staff who can see the order
-- (orders:view, in scope) so support can read it out to a customer on the phone. Not the driver.
create policy order_delivery_codes_select on public.order_delivery_codes for select to authenticated
  using (exists (
    select 1 from public.orders o
    where o.id = order_delivery_codes.order_id
      and (o.restaurant_id = (select public.my_restaurant_id())
           or ((select public.has_permission('orders', 'view')) and (select public.in_my_scope(o.city_id, o.warehouse_id))))
  ));

insert into public.order_delivery_codes (order_id, code)
select id, pod_otp from public.orders where pod_otp ~ '^[0-9]{4}$';

-- ---------- The three functions that touch the code ------------------------------
CREATE OR REPLACE FUNCTION public.dispatch_trip(p_trip_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid  uuid := (select auth.uid());
  v_trip public.trips;
  v_o    record;
  v_n    int := 0;
  v_otp  text;
begin
  if not (select public.has_permission('fulfilment', 'edit')) then
    raise exception 'You do not have permission to dispatch trips' using errcode = '42501';
  end if;
  select * into v_trip from public.trips where id = p_trip_id for update;
  if not found then raise exception 'Trip not found'; end if;
  if not (select public.in_my_scope(v_trip.city_id, v_trip.warehouse_id)) then
    raise exception 'This trip is outside your scope' using errcode = '42501';
  end if;
  if v_trip.status <> 'draft' then raise exception 'This trip is already %', v_trip.status; end if;
  if v_trip.driver_id is null then raise exception 'Assign a driver before dispatching'; end if;
  if not exists (select 1 from public.trip_orders where trip_id = p_trip_id) then raise exception 'This trip has no orders'; end if;

  for v_o in
    select o.* from public.orders o join public.trip_orders t on t.order_id = o.id
    where t.trip_id = p_trip_id for update
  loop
    if v_o.status <> 'packed' then
      raise exception 'Order % is % — pack every order before dispatching the trip', v_o.order_number, v_o.status;
    end if;
    v_otp := lpad((floor(random() * 10000))::int::text, 4, '0');
    -- The code goes into its own table BEFORE the status changes: the notification trigger reads it there,
    -- and the driver, who can read the order row, cannot read that table (029).
    insert into public.order_delivery_codes (order_id, code) values (v_o.id, v_otp)
    on conflict (order_id) do update set code = excluded.code, created_at = now();
    update public.orders set assigned_to = v_trip.driver_id, status = 'out_for_delivery' where id = v_o.id;
    insert into public.order_status_history (order_id, from_status, to_status, changed_by, note)
    values (v_o.id, 'packed', 'out_for_delivery', v_uid, 'Dispatched on ' || v_trip.trip_number);
    v_n := v_n + 1;
  end loop;

  update public.trips set status = 'dispatched', dispatched_at = now() where id = p_trip_id;
  return jsonb_build_object('dispatched', v_n);
end;
$function$;

CREATE OR REPLACE FUNCTION public.complete_delivery(p_order_id uuid, p_otp text DEFAULT NULL::text, p_photo_path text DEFAULT NULL::text, p_note text DEFAULT NULL::text, p_returns jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid     uuid := (select auth.uid());
  v_role    public.user_role := (select public.app_role());
  v_order   public.orders;
  v_line    record;
  v_item    public.order_items;
  v_subtotal numeric(12,2);
  v_tax     numeric(12,2);
  v_total   numeric(12,2);
  v_returned numeric(12,2) := 0;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;

  -- The assigned driver, or staff with fulfilment:edit in scope.
  if not ((v_role = 'delivery' and v_order.assigned_to = v_uid)
          or ((select public.has_permission('fulfilment', 'edit')) and (select public.in_my_scope(v_order.city_id, v_order.warehouse_id)))) then
    raise exception 'You cannot complete this delivery' using errcode = '42501';
  end if;
  if v_order.status <> 'out_for_delivery' then
    raise exception 'Order % is % — only an out-for-delivery order can be completed', v_order.order_number, v_order.status;
  end if;
  -- Rule: an order with a delivery code is delivered only with that code (compared here, never sent to the driver's app).
  if exists (select 1 from public.order_delivery_codes dc where dc.order_id = v_order.id and dc.code is distinct from p_otp) then
    raise exception 'The delivery code does not match. Ask the customer for the 4-digit code.';
  end if;

  -- Doorstep returns: reduce the billed quantity, put the stock back.
  if p_returns is not null and jsonb_typeof(p_returns) = 'array' then
    for v_line in
      select (e ->> 'order_item_id')::uuid as item_id, (e ->> 'qty')::numeric as qty, e ->> 'reason' as reason
      from jsonb_array_elements(p_returns) as e
    loop
      select * into v_item from public.order_items where id = v_line.item_id and order_id = p_order_id for update;
      if not found then raise exception 'That line is not on this order'; end if;
      if v_line.qty is null or v_line.qty <= 0 then raise exception 'A return quantity must be more than 0'; end if;
      if v_line.qty >= v_item.quantity then
        raise exception 'Cannot return the whole "%" at the door — refuse the order instead (support cancels it)', v_item.product_name;
      end if;
      perform public.apply_stock_movement(v_order.warehouse_id, v_item.product_id, v_line.qty, 'returned', null, p_order_id, null,
                                          'doorstep return ' || v_order.order_number);
      update public.order_items set quantity = quantity - v_line.qty where id = v_item.id;
      insert into public.delivery_returns (order_id, order_item_id, product_id, qty, reason, created_by)
      values (p_order_id, v_item.id, v_item.product_id, v_line.qty, left(v_line.reason, 200), v_uid);
      v_returned := v_returned + round(v_item.unit_price * v_line.qty, 2);
    end loop;
  end if;

  -- Re-total if anything came back (delivery fee stays as decided at order time).
  if v_returned > 0 then
    select coalesce(sum(line_total), 0), coalesce(sum(tax_amount), 0) into v_subtotal, v_tax
    from public.order_items where order_id = p_order_id;
    update public.orders
    set subtotal = v_subtotal, tax_amount = v_tax, return_total = return_total + v_returned,
        total_amount = v_subtotal + v_tax + coalesce(delivery_fee, 0)
    where id = p_order_id;
  end if;

  select * into v_order from public.orders where id = p_order_id;   -- refresh totals

  update public.orders
  set status = 'delivered', delivered_at = now(),
      pod_photo_path = coalesce(p_photo_path, pod_photo_path), pod_note = left(p_note, 300)
  where id = p_order_id;
  insert into public.order_status_history (order_id, from_status, to_status, changed_by, note)
  values (p_order_id, 'out_for_delivery', 'delivered', v_uid, left(p_note, 300));

  -- COD cash collected at the door (= the final total). Credit orders settle later.
  if v_order.payment_method = 'cod' and v_order.payment_status <> 'paid' then
    insert into public.driver_cash (order_id, driver_id, amount)
    values (p_order_id, coalesce(v_order.assigned_to, v_uid), v_order.total_amount)
    on conflict (order_id) do nothing;
    update public.orders set payment_status = 'paid', paid_at = now() where id = p_order_id;
  end if;

  return jsonb_build_object('id', p_order_id, 'total_amount', v_order.total_amount, 'returned', v_returned,
                            'cash_collected', case when v_order.payment_method = 'cod' and v_order.payment_status <> 'paid' then v_order.total_amount else 0 end);
end;
$function$;

CREATE OR REPLACE FUNCTION public.notify_order_status()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_event text;
  v_vals  jsonb;
begin
  v_event := case new.status
    when 'placed' then 'order_placed'
    when 'confirmed' then 'order_confirmed'
    when 'out_for_delivery' then 'order_out_for_delivery'
    when 'delivered' then 'order_delivered'
    when 'cancelled' then 'order_cancelled'
    else null end;
  if v_event is null then return null; end if;
  -- An insert fires 'placed' only once the totals are in (place_order_core updates them right after).
  if tg_op = 'INSERT' then return null; end if;
  if tg_op = 'UPDATE' and old.status = new.status then
    -- The 'placed' message goes out when the totals land (first update after insert).
    if new.status = 'placed' and old.total_amount = 0 and new.total_amount > 0 then v_event := 'order_placed'; else return null; end if;
  end if;
  v_vals := jsonb_build_object('order', new.order_number, 'total', '₹' || to_char(new.total_amount, 'FM999999990.00'),
                               'due_date', to_char(coalesce(new.delivery_date, (now() at time zone 'Asia/Kolkata')::date), 'DD Mon'),
                               'code', coalesce((select dc.code from public.order_delivery_codes dc where dc.order_id = new.id), ''), 'status', new.status::text);
  perform public.queue_notification(v_event, new.restaurant_id, v_vals, new.id, null, null, v_event || ':' || new.id::text, 1);
  return null;
end;
$function$;

alter table public.orders drop column pod_otp;
