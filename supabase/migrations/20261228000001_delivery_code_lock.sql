-- =============================================================================
-- Migration 044: a delivery code that cannot be guessed, and one trusted source
-- for a caller's network address
--
-- Asked for on 28 December 2026, from the desk audit of 25 December (findings
-- H2 and M1). Decision record: docs/adr/0043.
--
-- 1. The delivery code
--    The code proves the customer received the goods: the driver cannot mark an
--    order delivered without it. It had three weaknesses.
--
--    a. It was 4 digits from random(), which is not meant for secrets.
--       Now 6 digits from the database's strong random source, made in one
--       place: new_delivery_code().
--
--    b. Nothing counted wrong tries, so the assigned driver could try all
--       10,000 codes through the API in seconds. Counting them is harder than
--       it looks: a database function that RAISES on a wrong code undoes
--       everything it did in that call, the count included. So the count never
--       moves and a "lock after five" built that way locks nothing.
--
--       finish_delivery() therefore ANSWERS a wrong code instead of raising:
--       {ok: false, reason, message, tries_left}. The call ends normally, the
--       count is kept, and the fifth wrong code locks the delivery. A locked
--       delivery refuses every code, the right one included, until office
--       staff unlock it (unlock_delivery_code). Each wrong try, the lock and
--       the unlock are written to the change log with the person's name.
--
--       complete_delivery(), the old entry point, could not be kept as it was:
--       anything that still raised on a wrong code would stay an uncounted way
--       to guess. It now only tells a page loaded before this update to reload.
--
--    c. The change log would have recorded the code itself. write_audit_log()
--       names a row by its id, then by a column called "code". For this table
--       that column is the delivery code. Found while building this; no such
--       line exists on the live database, because no code has been issued since
--       the log began to cover this table (23 December). A row here is now
--       named by its order.
--
--    Codes already issued are re-issued as 6 digits (the customer sees the new
--    one in their app), so every code in use comes from the new source.
--
--    ORDER OF RELEASE: pages first, then this file. The driver app that was
--    live before this update accepts exactly four digits and calls
--    complete_delivery(). The new pages work with the database as it was and
--    as it is after this file.
--
-- 2. The network address
--    request_ip() preferred cf-connecting-ip, the header Cloudflare sets and a
--    caller cannot forge, but fell back to x-real-ip and the first entry of
--    x-forwarded-for, which a caller can send as they please. Wherever the
--    first header was missing, a caller could choose the address they were
--    recorded under, and step around the wait after wrong passwords. Only the
--    first header is trusted now. With no address, the things keyed on it
--    behave as they already did for "address unknown", and a new alert says so
--    if sign-ins start arriving without one.
-- =============================================================================

-- ---------- 1. One trusted header for the address ------------------------------
create or replace function public.request_ip()
returns text
language sql stable security definer set search_path = ''
as $$
  select nullif(left(trim((nullif(current_setting('request.headers', true), '')::json) ->> 'cf-connecting-ip'), 45), '');
$$;

-- ---------- 2. The change log names a code row by its order -------------------
create or replace function public.write_audit_log()
returns trigger
language plpgsql security definer set search_path = ''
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
  -- order_delivery_codes has no id, and the list above reaches for "code" next: for that table "code" is the
  -- delivery code itself, which would then sit in the log beside its order (found 28 Dec 2026, migration 044).
  -- A row there is known by its order.
  if tg_table_name = 'order_delivery_codes' then
    v_row_id := coalesce(v_row ->> 'order_id', '');
  end if;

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

-- ---------- 3. Wrong tries are counted on the code row ------------------------
alter table public.order_delivery_codes
  add column if not exists wrong_tries integer not null default 0,
  add column if not exists locked_at   timestamptz;

comment on table public.order_delivery_codes is
  'The 6-digit code a customer gives the driver on delivery, with the count of wrong tries. Written by ensure_delivery_code() and dispatch_trip(), checked by finish_delivery(), which locks it after five wrong codes. Never readable by delivery staff.';

-- ---------- 4. One generator ----------------------------------------------------
-- Six digits from gen_random_uuid(), which draws on the server's strong random source. Twelve hex digits (48 random
-- bits; the version and variant digits come later in a UUID) leave no measurable lean towards any code.
create or replace function public.new_delivery_code()
returns text
language sql volatile set search_path = ''
as $$
  select lpad(((('x' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 12))::bit(48)::bigint) % 1000000)::text, 6, '0');
$$;
revoke execute on function public.new_delivery_code() from public, anon, authenticated;

-- ---------- 5. Codes already issued ------------------------------------------------
alter table public.order_delivery_codes drop constraint if exists order_delivery_codes_code_check;

do $$
declare
  v_n integer;
begin
  update public.order_delivery_codes set code = public.new_delivery_code(), wrong_tries = 0, locked_at = null
   where code !~ '^[0-9]{6}$';
  get diagnostics v_n = row_count;
  if v_n > 0 then
    perform public.write_audit_event('delivery_code', 'all', 'update',
              jsonb_build_object('event', 'reissued', 'count', v_n, 'reason', 'Delivery codes are 6 digits from migration 044'));
  end if;
end $$;

alter table public.order_delivery_codes
  add constraint order_delivery_codes_code_check check (code ~ '^[0-9]{6}$');

-- ---------- 6. Where a code is made ---------------------------------------------
create or replace function public.ensure_delivery_code()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.status = 'out_for_delivery' and old.status is distinct from new.status then
    insert into public.order_delivery_codes (order_id, code)
    values (new.id, public.new_delivery_code())
    on conflict (order_id) do nothing;
  end if;
  return new;
end;
$$;

create or replace function public.dispatch_trip(p_trip_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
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
    v_otp := public.new_delivery_code();
    -- The code goes into its own table BEFORE the status changes: the notification trigger reads it there,
    -- and the driver, who can read the order row, cannot read that table (029).
    insert into public.order_delivery_codes (order_id, code) values (v_o.id, v_otp)
    on conflict (order_id) do update set code = excluded.code, created_at = now(), wrong_tries = 0, locked_at = null;
    update public.orders set assigned_to = v_trip.driver_id, status = 'out_for_delivery' where id = v_o.id;
    insert into public.order_status_history (order_id, from_status, to_status, changed_by, note)
    values (v_o.id, 'packed', 'out_for_delivery', v_uid, 'Dispatched on ' || v_trip.trip_number);
    v_n := v_n + 1;
  end loop;

  update public.trips set status = 'dispatched', dispatched_at = now() where id = p_trip_id;
  return jsonb_build_object('dispatched', v_n);
end;
$$;

create or replace function public.set_order_status(p_order_id uuid, p_new public.order_status, p_note text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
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
  -- Rule (030, 044): a driver finishes a delivery only through finish_delivery(), which checks the customer's code.
  if v_role = 'delivery' and p_new = 'delivered' and exists (select 1 from public.order_delivery_codes dc where dc.order_id = p_order_id) then
    raise exception 'Use Complete delivery and enter the code the customer gives you';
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
$$;

-- ---------- 7. Finishing a delivery ----------------------------------------------
create or replace function public.finish_delivery(
  p_order_id   uuid,
  p_code       text  default null,
  p_photo_path text  default null,
  p_note       text  default null,
  p_returns    jsonb default '[]'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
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
  v_dc      public.order_delivery_codes;
  v_code    text := nullif(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'), '');
  c_tries   constant integer := 5;     -- wrong codes before a delivery locks; delivery_code_state() says the same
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
  -- Rule: an order with a delivery code is delivered only with that code. It is compared here and never sent to
  -- the driver's app. A wrong code is ANSWERED, not raised: an exception would undo the count of wrong tries along
  -- with everything else in the call, and the code could then be guessed without limit (ADR 0043).
  select * into v_dc from public.order_delivery_codes dc where dc.order_id = v_order.id for update;
  if found then
    if v_dc.locked_at is not null then
      return jsonb_build_object('ok', false, 'reason', 'locked', 'tries_left', 0,
        'message', 'This delivery is locked after ' || c_tries || ' wrong codes. Call the office: they can unlock it.');
    end if;
    if v_dc.code is distinct from v_code then
      update public.order_delivery_codes dc
         set wrong_tries = dc.wrong_tries + 1,
             locked_at   = case when dc.wrong_tries + 1 >= c_tries then now() end
       where dc.order_id = v_order.id
      returning * into v_dc;
      perform public.write_audit_event('delivery_code', v_order.id::text, 'update',
                jsonb_build_object('event', case when v_dc.locked_at is null then 'wrong_try' else 'locked' end,
                                   'order', v_order.order_number, 'tries', v_dc.wrong_tries));
      if v_dc.locked_at is not null then
        return jsonb_build_object('ok', false, 'reason', 'locked', 'tries_left', 0,
          'message', c_tries || ' wrong codes: this delivery is now locked. Call the office. They can unlock it once they have spoken to the customer.');
      end if;
      return jsonb_build_object('ok', false, 'reason', 'wrong_code', 'tries_left', c_tries - v_dc.wrong_tries,
        'message', 'That is not the code for this order. Ask the customer to read it out again. '
                   || case c_tries - v_dc.wrong_tries when 1 then 'One try left.' else (c_tries - v_dc.wrong_tries) || ' tries left.' end);
    end if;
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

  return jsonb_build_object('ok', true, 'id', p_order_id, 'total_amount', v_order.total_amount, 'returned', v_returned,
                            'cash_collected', case when v_order.payment_method = 'cod' and v_order.payment_status <> 'paid' then v_order.total_amount else 0 end);
end;
$$;

-- The old entry point. Same name and arguments, so a page loaded before this update gets a sentence it can act on
-- and not "function not found". It checks nothing and so tells a caller nothing about any code.
create or replace function public.complete_delivery(
  p_order_id uuid, p_otp text default null, p_photo_path text default null,
  p_note text default null, p_returns jsonb default '[]'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  raise exception 'This page is out of date. Close it, open the delivery app again and enter the code once more.';
end;
$$;

-- Office staff clear a lock, after speaking to the customer. The code stays the same: the customer still has it,
-- and five wrong guesses rule out five codes in a million.
create or replace function public.unlock_delivery_code(p_order_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_order public.orders;
  v_dc    public.order_delivery_codes;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  -- Whoever may already finish this order without a code (orders:edit) or with one (fulfilment:edit), in scope.
  if not (((select public.has_permission('orders', 'edit')) or (select public.has_permission('fulfilment', 'edit')))
          and (select public.in_my_scope(v_order.city_id, v_order.warehouse_id))) then
    raise exception 'Only office staff who may edit orders or deliveries can unlock a delivery' using errcode = '42501';
  end if;
  if v_order.status <> 'out_for_delivery' then
    raise exception 'Order % is %: there is nothing to unlock', v_order.order_number, v_order.status;
  end if;
  select * into v_dc from public.order_delivery_codes dc where dc.order_id = p_order_id for update;
  if not found or v_dc.locked_at is null then
    raise exception 'Order % is not locked', v_order.order_number;
  end if;
  update public.order_delivery_codes dc set wrong_tries = 0, locked_at = null where dc.order_id = p_order_id;
  perform public.write_audit_event('delivery_code', p_order_id::text, 'update',
            jsonb_build_object('event', 'unlocked', 'order', v_order.order_number, 'tries', v_dc.wrong_tries));
  return jsonb_build_object('order_number', v_order.order_number, 'tries_cleared', v_dc.wrong_tries);
end;
$$;

-- What the office sees on the order: how many wrong tries, and whether it is locked. Never the code.
create or replace function public.delivery_code_state(p_order_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order public.orders;
  v_dc    public.order_delivery_codes;
  c_tries constant integer := 5;       -- the same five as in finish_delivery()
begin
  select * into v_order from public.orders where id = p_order_id;
  if not found then raise exception 'Order not found'; end if;
  if not ((select public.has_permission('orders', 'view')) and (select public.in_my_scope(v_order.city_id, v_order.warehouse_id))) then
    raise exception 'You do not have permission to see this order' using errcode = '42501';
  end if;
  select * into v_dc from public.order_delivery_codes dc where dc.order_id = p_order_id;
  return jsonb_build_object('has_code', v_dc.order_id is not null,
                            'wrong_tries', coalesce(v_dc.wrong_tries, 0),
                            'tries_left', greatest(c_tries - coalesce(v_dc.wrong_tries, 0), 0),
                            'locked', v_dc.locked_at is not null,
                            'locked_at', v_dc.locked_at);
end;
$$;

revoke execute on function public.finish_delivery(uuid, text, text, text, jsonb),
                           public.unlock_delivery_code(uuid),
                           public.delivery_code_state(uuid) from public, anon;
grant  execute on function public.finish_delivery(uuid, text, text, text, jsonb),
                           public.unlock_delivery_code(uuid),
                           public.delivery_code_state(uuid) to authenticated;

-- ---------- 8. Alerts ---------------------------------------------------------------
-- security_alerts_all() as in migration 043, with three more: a delivery locked after wrong codes, many wrong
-- codes by one person, and sign-ins arriving without a network address.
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
    select al.id, al.table_name, al.row_id, al.action, al.changed_at, al.changes, al.changed_by,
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
    -- 044: the fifth wrong delivery code locks the delivery. One honest muddle looks the same as a driver guessing,
    -- so a person looks before anyone unlocks it.
    select 'podlock:' || id, 'high', 'A delivery was locked after wrong delivery codes',
           coalesce(nullif(changes ->> 'order', ''), 'An order') || ' — the last wrong code was entered by ' || actor
           || '. Speak to the customer before you unlock it (Orders, the order, Unlock).', changed_at
    from a where table_name = 'delivery_code' and changes ->> 'event' = 'locked'
    union all
    -- One order can take four wrong codes without locking. Six in an hour means more than one order.
    select 'podtries:' || min(id), 'medium', 'Many wrong delivery codes by one person',
           count(*) || ' wrong code(s) entered by ' || actor || ' on ' || count(distinct row_id) || ' order(s) within an hour', max(changed_at)
    from a where table_name = 'delivery_code' and changes ->> 'event' in ('wrong_try', 'locked')
    group by changed_by, actor, date_trunc('hour', changed_at) having count(*) >= 6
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
    -- 044: request_ip() trusts one header. If it ever stops arriving, every address is blank and the wait after
    -- wrong passwords quietly stops working. This says so.
    select 'noaddress:' || current_date, 'medium', 'Sign-ins are arriving without a network address',
           count(*) || ' sign-in attempt(s) in the last day carry no address, so the wait after wrong passwords is not working. '
           || 'Tell the developer: the header the database trusts for the address (cf-connecting-ip) is missing.', max(l.created_at)
    from public.login_attempts l
    where l.created_at > now() - interval '1 day'
    having count(*) >= 3 and count(l.ip) = 0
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

-- ---------- 9. The driver's help article ------------------------------------------
update public.help_articles
   set body = replace(body, '4-digit', '6-digit')
              || ' Five wrong codes lock the delivery: if that happens, call the office and they will unlock it.'
 where slug = 'driver-delivery-code' and body like '%4-digit%';
