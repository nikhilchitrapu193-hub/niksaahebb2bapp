-- =============================================================================
-- Migration 039: looking up a delivery code, and calling a customer, leave a line
--
-- Two places where one person's access to a customer was invisible.
--
-- 1. The delivery code
--    The 4-digit code proves the customer received the goods. Office staff can
--    read it so that they can tell a customer who cannot find it (migration
--    029). Until now they read it straight from the table, and the Orders list
--    printed every code on the screen. A code read out to a driver instead of a
--    customer "delivers" an order nobody received, and nothing recorded who
--    had looked.
--      - Staff no longer read order_delivery_codes directly. The customer still
--        does (their own orders only).
--      - reveal_delivery_code(order) is the one way in for staff: same people
--        as before (orders: view, in scope), only while the order is out for
--        delivery, and every call writes a line to the record of views
--        (access_log, migration 036) with who, which order and from where.
--
-- 2. The customer's phone number, for the driver
--    A driver could read the phone number of every order ever assigned to them,
--    for ever, and the app showed it from the moment an order was packed.
--    Hiding the number behind a relay number needs a paid call-masking service,
--    so instead it is limited and recorded:
--      - delivery_contact(order, 'call' | 'whatsapp') hands the number to the
--        assigned driver only while the order is out for delivery, and writes
--        a line each time.
--      - A driver's view of an order now ends 24 hours after it was delivered
--        or cancelled. Before that it works exactly as it did.
--
-- What this does not do, said plainly
--    While an order is assigned and not yet finished (and for 24 hours after),
--    its row - phone number included - is still readable by that driver's login
--    with their own tools, without a line here. Closing that needs the phone
--    number moved out of the order row into a table of its own, which touches
--    every screen that shows an order; it is not done here.
--
-- The alerts for "many codes viewed" and "many numbers opened" are added with
-- the other new alerts in migration 042, because the alert list is one function.
--
-- Until the matching front end is published, the admin app simply shows no
-- delivery code (it finds none to show); customers are not affected.
-- =============================================================================

-- ---------- 1. The delivery code -----------------------------------------------
drop policy if exists order_delivery_codes_select on public.order_delivery_codes;
create policy order_delivery_codes_select on public.order_delivery_codes for select to authenticated
  using (exists (
    select 1 from public.orders o
    where o.id = order_delivery_codes.order_id
      and o.restaurant_id = (select public.my_restaurant_id())
  ));

create or replace function public.reveal_delivery_code(p_order_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := (select auth.uid());
  v_order public.orders;
  v_code  text;
  v_name  text;
  v_role  text;
begin
  select * into v_order from public.orders where id = p_order_id;
  if not found then raise exception 'Order not found'; end if;
  if not ((select public.has_permission('orders', 'view')) and (select public.in_my_scope(v_order.city_id, v_order.warehouse_id))) then
    raise exception 'You do not have permission to see delivery codes' using errcode = '42501';
  end if;
  if v_order.status <> 'out_for_delivery' then
    raise exception 'Order % is %: a delivery code is only needed while an order is out for delivery', v_order.order_number, v_order.status;
  end if;
  select dc.code into v_code from public.order_delivery_codes dc where dc.order_id = p_order_id;
  if v_code is null then raise exception 'Order % has no delivery code', v_order.order_number; end if;

  select p.full_name, coalesce(p.team_role, p.role::text) into v_name, v_role from public.profiles p where p.id = v_uid;
  insert into public.access_log (user_id, user_name, user_role, kind, subject, subject_id, ip)
  values (v_uid, v_name, v_role, 'view', 'delivery-code', v_order.order_number, public.request_ip());
  return v_code;
end;
$$;
revoke execute on function public.reveal_delivery_code(uuid) from public, anon;
grant  execute on function public.reveal_delivery_code(uuid) to authenticated;

-- ---------- 2. The customer's number, for the driver ---------------------------
create or replace function public.delivery_contact(p_order_id uuid, p_channel text default 'call')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid     uuid := (select auth.uid());
  v_order   public.orders;
  v_channel text := case when p_channel = 'whatsapp' then 'whatsapp' else 'call' end;
  v_name    text;
begin
  if v_uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select * into v_order from public.orders where id = p_order_id;
  if not found or v_order.assigned_to is distinct from v_uid then
    raise exception 'This delivery is not assigned to you' using errcode = '42501';
  end if;
  if v_order.status <> 'out_for_delivery' then
    raise exception 'The customer''s number is available only while the order is out for delivery';
  end if;
  if coalesce(trim(v_order.contact_phone), '') = '' then
    return jsonb_build_object('phone', null, 'order_number', v_order.order_number);
  end if;
  -- Far more than a round needs; it stops a script walking through numbers.
  if not public.rate_limit_ok('delivery_contact', 60, 3600) then
    raise exception 'Too many numbers opened in the last hour. Call the office.';
  end if;
  select p.full_name into v_name from public.profiles p where p.id = v_uid;
  insert into public.access_log (user_id, user_name, user_role, kind, subject, subject_id, ip)
  values (v_uid, v_name, 'driver', 'view', 'contact-' || v_channel, v_order.order_number, public.request_ip());
  return jsonb_build_object('phone', v_order.contact_phone, 'order_number', v_order.order_number);
end;
$$;
revoke execute on function public.delivery_contact(uuid, text) from public, anon;
grant  execute on function public.delivery_contact(uuid, text) to authenticated;

-- A driver sees an assigned order until 24 hours after it is delivered or cancelled. The first two lines are
-- unchanged from migration 020 (staff by scope; the customer's own account, an outlet manager their outlet only).
alter policy orders_select on public.orders using (
  (select public.in_my_scope(city_id, warehouse_id))
  or (restaurant_id = (select public.my_restaurant_id()) and ((select public.my_outlet_id()) is null or outlet_id = (select public.my_outlet_id())))
  or (assigned_to = (select auth.uid())
      and (status not in ('delivered', 'cancelled') or coalesce(delivered_at, updated_at) > now() - interval '24 hours'))
);
