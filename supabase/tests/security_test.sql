-- =============================================================================
-- Security & business-rule regression test
--
-- HOW TO RUN: paste into the Supabase SQL Editor and click Run (or run with
-- psql). It creates throw-away users, impersonates each role, checks 428
-- rules (205 + 34 for launch control and payments & credit + 3 for customer access + 6 for the edit window + 15 for notifications & support + 15 for reports & dashboard + 15 for customer organisation + 15 for ordering + + 6 for security hardening (026) + 5 for operations fixes (027) and T67b + 4 for the delivery hold (028) + 2 for the private delivery code (029) + 2 for a code on every outgoing order (030) + 7 for two-step login (031) + 6 for the change log (032) + 5 for the arithmetic (T78) + 19 for monitoring (033) + 7 for order safeguards (034) + 8 for privacy tools (035) + 3 for the record of views and exports (036) + 7 for alert emails and the scheduler (037) + 3 for photo retention (038) + 4 for delivery-code look-ups and driver calls (039, T85) + 4 for the delete tool (040, T86) + 3 for the app's own addresses (041, T87) + 2 for stored keys (041, T88) + 4 for the daily summary, the new alerts and the page repair (042 and 041, T89) + 4 for one super admin removing another person's authenticator (043, T90) + 9 for the delivery code and 3 for the network address (044, T91 and T92) + 3 for the self-checking safeguards (T81)), then ABORTS ON PURPOSE so nothing is saved. The "error" you get back
-- is the report: every line should start with PASS.
--
-- Run this after ANY change to RLS policies or the functions in migrations.
-- Requires the seed catalogue (seed.sql: categories and products). The sample quotes,
-- benchmarks and stock in seed.sql are NOT needed; the test creates what it checks.
--
-- Roles simulated: admin (super admin), restaurant A (approved), restaurant B
-- (pending), delivery driver, a sign-up attempting to inject role=admin, and
-- from T20 on: a city manager of another city, a picker, and a defence unit;
-- from T30 on (migration 009): a pricing manager; from T40 on (migration 010): price lists and packing; from T44 on (migration 011): a buyer, POs and receipts; from T49 on (012/013): a dispatcher, trips, deliveries, slots, edits and credit notes;
-- from T57 on (014/015): the launch switches, receipts, allocation, credit limits, ageing and the webhook path.
-- =============================================================================

do $$
declare
  v_admin uuid := gen_random_uuid();
  v_ra    uuid := gen_random_uuid();
  v_rb    uuid := gen_random_uuid();
  v_del   uuid := gen_random_uuid();
  v_inj   uuid := gen_random_uuid();
  v_res   jsonb := '[]'::jsonb;
  v_p1 uuid; v_p2 uuid; v_p3 uuid;
  v_o1 jsonb; v_o2 jsonb;
  v_n int; v_num numeric; v_txt text; v_stats jsonb; v_stock1 numeric;
  -- Migration 006 (cities, sectors, roles, audit)
  v_city uuid; v_wh uuid; v_city2 uuid; v_wh2 uuid; v_cm uuid := gen_random_uuid(); v_pick uuid := gen_random_uuid();
  v_o3 jsonb; v_json jsonb;
  -- Migration 009 (pricing engine)
  v_pm uuid := gen_random_uuid(); v_sched bigint; v_src uuid;
  -- Migration 010 (catalogue +)
  v_leafy uuid; v_list uuid; v_o4 jsonb; v_item uuid; v_var uuid;
  -- Migration 011 (procurement)
  v_buyer uuid := gen_random_uuid(); v_sup uuid; v_sup2 uuid; v_po jsonb; v_grn jsonb; v_row jsonb; v_tomorrow date := (now() at time zone 'Asia/Kolkata')::date + 1;
  -- Migration 012 (fulfilment) and 013 (orders +)
  v_rc uuid := gen_random_uuid(); v_drv2 uuid := gen_random_uuid(); v_disp uuid := gen_random_uuid();
  v_trip jsonb; v_veh uuid; v_otp text; v_iss jsonb; v_oc jsonb; v_od jsonb; v_oe jsonb; v_of jsonb; v_ddate date; v_later date := (now() at time zone 'Asia/Kolkata')::date + 3;
  -- Migration 014 (launch control) and 015 (payments & credit)
  v_rcid uuid; v_og jsonb; v_oh jsonb; v_pay jsonb; v_bal jsonb; v_stockc numeric; v_today date := (now() at time zone 'Asia/Kolkata')::date;
  -- Migration 020 (customer organisation)
  v_mgr uuid := gen_random_uuid(); v_appr uuid := gen_random_uuid(); v_out2 uuid; v_oi jsonb; v_oj jsonb;
  -- Migration 021 (ordering +)
  v_coupon uuid; v_so uuid; v_quote jsonb; v_ok jsonb; v_ol jsonb;
  -- Migrations 033-035 (monitoring, order safeguards, privacy tools)
  v_x1 int; v_x2 int; v_x3 int; v_x4 uuid; v_ids uuid[]; v_body text; v_txt2 text; v_b1 boolean; v_req bigint;
  -- Migrations 039-042 (code look-ups and calls, the delete tool, addresses and tripwires, the daily summary)
  v_y1 uuid; v_y2 uuid; v_y3 bigint; v_y4 text; v_y5 uuid;
  v_ts timestamptz; v_key text; v_sess uuid := gen_random_uuid(); v_sess2 uuid := gen_random_uuid(); v_sess3 uuid := gen_random_uuid(); v_hr int; v_om jsonb; v_on jsonb;
begin
  select id into v_city from public.cities where name = 'Visakhapatnam';
  select id into v_wh from public.warehouses where city_id = v_city and is_default;
  -- Pin code 530001 is served by the Vizag warehouse (seed.sql adds it too); sign-ups below use it.
  insert into public.service_zones (warehouse_id, pincode, area_name) values (v_wh, '530001', 'Test area')
  on conflict (pincode) do nothing;
  -- Clear any seeded slot cut-offs / delivery-charge rules so the order totals below are
  -- deterministic regardless of the wall clock (the slot tests, T53, add their own).
  delete from public.slot_config;
  delete from public.delivery_charge_rules;

  select id into v_p1 from public.products where sku = 'VEG-001';  -- Tomato, 32, min 5
  select id into v_p2 from public.products where sku = 'DAI-002';  -- Paneer, 340, min 2
  select id into v_p3 from public.products where sku = 'VEG-005';  -- Coriander (made out of stock)

  insert into auth.users (id, aud, role, email, email_confirmed_at, raw_user_meta_data, created_at, updated_at) values
    (v_admin, 'authenticated', 'authenticated', 'admin@test.local', now(), '{}'::jsonb, now(), now()),
    (v_ra,    'authenticated', 'authenticated', 'ra@test.local',    now(), '{"restaurant_name":"Test Kitchen A","address":"12 Road, Hyderabad","phone":"9000000001","full_name":"Owner A","pincode":"530001"}'::jsonb, now(), now()),
    (v_rb,    'authenticated', 'authenticated', 'rb@test.local',    now(), '{"restaurant_name":"Test Kitchen B","address":"34 Lane, Hyderabad","pincode":"530001"}'::jsonb, now(), now()),
    (v_del,   'authenticated', 'authenticated', 'del@test.local',   now(), '{}'::jsonb, now(), now()),
    (v_inj,   'authenticated', 'authenticated', 'inj@test.local',   now(), '{"role":"admin","restaurant_name":"Evil"}'::jsonb, now(), now());

  update public.profiles    set role = 'admin'    where id = v_admin;
  update public.profiles    set role = 'delivery' where id = v_del;
  update public.restaurants set status = 'approved' where owner_id = v_ra;
  update public.products    set in_stock = false  where id = v_p3;
  select stock_qty into v_stock1 from public.products where id = v_p1;

  -- T1 role injection via sign-up metadata
  select role::text into v_txt from public.profiles where id = v_inj;
  v_res := v_res || jsonb_build_array(case when v_txt = 'restaurant' then 'PASS T1 sign-up cannot self-assign admin role' else 'FAIL T1 injected role = ' || v_txt end);

  -- T2 anonymous visitor: public catalogue only, nothing else
  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  select count(*) into v_n from public.products;
  v_res := v_res || jsonb_build_array(case when v_n = 26 then 'PASS T2a anonymous visitors can browse the public catalogue (25 products + the 25 kg rice variant)' else 'FAIL T2a anon sees ' || v_n end);
  begin
    perform 1 from public.orders limit 1;
    v_res := v_res || jsonb_build_array('FAIL T2b anon can read orders');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T2b anonymous visitors blocked from orders');
  end;
  begin
    perform 1 from public.restaurants limit 1;
    v_res := v_res || jsonb_build_array('FAIL T2c anon can read restaurants');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T2c anonymous visitors blocked from restaurants');
  end;
  begin
    perform 1 from public.suppliers limit 1;
    v_res := v_res || jsonb_build_array('FAIL T2d anon can read suppliers');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T2d anonymous visitors blocked from suppliers (migration 007)');
  end;
  begin
    perform 1 from public.pricing_rules limit 1;
    v_res := v_res || jsonb_build_array('FAIL T2e anon can read pricing rules');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T2e anonymous visitors blocked from pricing rules (migration 009)');
  end;
  reset role;

  -- T3 pending restaurant B: can browse, cannot order
  perform set_config('request.jwt.claims', json_build_object('sub', v_rb, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.products;
  v_res := v_res || jsonb_build_array(case when v_n = 26 then 'PASS T3a pending restaurant can browse 26 products' else 'FAIL T3a sees ' || v_n end);
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)));
    v_res := v_res || jsonb_build_array('FAIL T3b pending restaurant placed an order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T3b pending restaurant blocked: ' || sqlerrm);
  end;
  reset role;

  -- T4 approved restaurant A: server-side pricing + duplicate merge
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_o1 := public.place_order(jsonb_build_array(
            jsonb_build_object('product_id', v_p1, 'quantity', 10, 'price', 1),
            jsonb_build_object('product_id', v_p2, 'quantity', 2),
            jsonb_build_object('product_id', v_p1, 'quantity', 5)), 'test note');
  v_res := v_res || jsonb_build_array(case when (v_o1 ->> 'total_amount')::numeric = 1293 then 'PASS T4a total 1293 = 15x32 + 2x340 + 5% GST on paneer + 99 delivery fee below MOV (client price ignored, duplicates merged)' else 'FAIL T4a total ' || (v_o1 ->> 'total_amount') end);
  select stock_qty into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stock1 - 15 then 'PASS T4c stock reserved: tomato ' || v_stock1 || ' -> ' || v_num else 'FAIL T4c tomato stock ' || v_num end);
  select count(*) into v_n from public.order_items where order_id = (v_o1 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_n = 2 then 'PASS T4b 2 merged line items stored' else 'FAIL T4b lines ' || v_n end);

  -- T5 minimum quantity
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 1)));
    v_res := v_res || jsonb_build_array('FAIL T5 below-minimum quantity accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T5 below minimum rejected: ' || sqlerrm);
  end;

  -- T6 out of stock
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p3, 'quantity', 5)));
    v_res := v_res || jsonb_build_array('FAIL T6 out-of-stock item accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T6 out of stock rejected: ' || sqlerrm);
  end;

  -- T6b more than warehouse stock
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p2, 'quantity', 9999)));
    v_res := v_res || jsonb_build_array('FAIL T6b oversold beyond stock');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T6b cannot order more than stock: ' || sqlerrm);
  end;

  -- T6c delivery date rules
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)), null, current_date - 1, 'morning', 'cod');
    v_res := v_res || jsonb_build_array('FAIL T6c past delivery date accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T6c past delivery date rejected');
  end;

  -- T6d stock functions are admin-only
  begin
    perform public.receive_stock(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 100)));
    v_res := v_res || jsonb_build_array('FAIL T6d restaurant received stock');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T6d restaurant cannot receive stock');
  end;
  begin
    perform 1 from public.stock_movements limit 1;
    select count(*) into v_n from public.stock_movements;
    v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T6e restaurant sees no stock ledger' else 'FAIL T6e sees ' || v_n end);
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T6e restaurant blocked from stock ledger');
  end;

  -- T8 direct writes blocked
  begin
    insert into public.orders (restaurant_id, placed_by, restaurant_name, delivery_address) values (gen_random_uuid(), v_ra, 'x', 'y');
    v_res := v_res || jsonb_build_array('FAIL T8a direct insert into orders allowed');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T8a direct insert into orders blocked');
  end;
  update public.products set price = 1 where id = v_p1;
  get diagnostics v_n = row_count;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T8b restaurant cannot edit product prices' else 'FAIL T8b updated ' || v_n || ' product rows' end);

  -- T9 / T11 admin-only functions
  begin
    perform public.admin_dashboard_stats();
    v_res := v_res || jsonb_build_array('FAIL T9 restaurant read admin stats');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T9 restaurant blocked from admin stats');
  end;
  begin
    perform public.admin_set_user_role(v_rb, 'admin', true);
    v_res := v_res || jsonb_build_array('FAIL T11 restaurant changed a role');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T11 restaurant blocked from changing roles');
  end;

  -- T10 restaurant status rules
  begin
    perform public.set_order_status((v_o1 ->> 'id')::uuid, 'confirmed');
    v_res := v_res || jsonb_build_array('FAIL T10a restaurant confirmed its own order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T10a restaurant cannot confirm orders');
  end;
  v_o2 := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)));
  perform public.set_order_status((v_o2 ->> 'id')::uuid, 'cancelled', 'changed my mind');
  select status::text into v_txt from public.orders where id = (v_o2 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'cancelled' then 'PASS T10b restaurant can cancel its own placed order' else 'FAIL T10b status ' || v_txt end);
  select stock_qty into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stock1 - 15 then 'PASS T10c cancelled order returned its 5 units to stock' else 'FAIL T10c tomato stock ' || v_num end);
  reset role;

  -- T7 isolation: B sees none of A's orders
  perform set_config('request.jwt.claims', json_build_object('sub', v_rb, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.orders;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T7 restaurant B sees 0 of restaurant A orders' else 'FAIL T7 B sees ' || v_n end);
  reset role;

  -- T12 admin workflow
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.orders;
  v_res := v_res || jsonb_build_array(case when v_n = 2 then 'PASS T12a admin sees all 2 orders' else 'FAIL T12a admin sees ' || v_n end);
  select count(*) into v_n from public.admin_list_users();
  v_res := v_res || jsonb_build_array(case when v_n >= 5 then 'PASS T12b admin can list users with emails (' || v_n || ')' else 'FAIL T12b users ' || v_n end);
  perform public.set_order_status((v_o1 ->> 'id')::uuid, 'confirmed');
  begin
    perform public.set_order_status((v_o1 ->> 'id')::uuid, 'delivered');
    v_res := v_res || jsonb_build_array('FAIL T12c admin skipped steps');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T12c cannot skip from confirmed to delivered');
  end;
  perform public.set_order_status((v_o1 ->> 'id')::uuid, 'packed');
  begin
    perform public.set_order_status((v_o1 ->> 'id')::uuid, 'out_for_delivery');
    v_res := v_res || jsonb_build_array('FAIL T12d dispatched with no driver');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T12d dispatch blocked until driver assigned');
  end;
  begin
    perform public.assign_delivery((v_o1 ->> 'id')::uuid, v_ra);
    v_res := v_res || jsonb_build_array('FAIL T12e assigned a restaurant as driver');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T12e only delivery accounts can be assigned');
  end;
  perform public.assign_delivery((v_o1 ->> 'id')::uuid, v_del);
  perform public.set_order_status((v_o1 ->> 'id')::uuid, 'out_for_delivery');
  begin
    perform public.admin_set_team_member(v_admin, 'delivery', true, 'driver');
    v_res := v_res || jsonb_build_array('FAIL T12f admin demoted self');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T12f admin cannot demote themselves');
  end;
  perform public.set_customer_status((select id from public.restaurants where owner_id = v_rb), 'approved');
  select status::text into v_txt from public.restaurants where owner_id = v_rb;
  v_res := v_res || jsonb_build_array(case when v_txt = 'approved' then 'PASS T12g admin can approve restaurants' else 'FAIL T12g status ' || v_txt end);
  perform public.receive_stock(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 50, 'unit_cost', 20)), null, 'GRN test');
  select stock_qty into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stock1 + 35 then 'PASS T12h receive_stock added 50 (now ' || v_num || ')' else 'FAIL T12h stock ' || v_num end);
  perform public.adjust_stock(v_p1, v_stock1, 'wastage', '5 kg spoiled');
  select stock_qty into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stock1 then 'PASS T12i adjust_stock set exact count' else 'FAIL T12i stock ' || v_num end);
  select count(*) into v_n from public.stock_movements where product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_n = 5 then 'PASS T12j ledger has 5 movements (order, order, cancel, receive, wastage)' else 'FAIL T12j ledger rows ' || v_n end);
  begin
    perform public.adjust_stock(v_p1, -1);
    v_res := v_res || jsonb_build_array('FAIL T12k negative stock accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T12k negative stock rejected');
  end;
  -- Migration 015: "mark paid" became a receipt. The order is still out for delivery, so the
  -- cash stays unapplied (an advance) until an open item exists; the order itself is not paid yet.
  v_json := public.record_payment((select id from public.restaurants where owner_id = v_ra), 1293, 'cash', null, null, 'advance for ' || (v_o1 ->> 'order_number'));
  select payment_status::text into v_txt from public.orders where id = (v_o1 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'receipt_number') like 'RCT-%' and (v_json ->> 'unallocated')::numeric = 1293 and v_txt = 'unpaid'
    then 'PASS T12l admin records a cash receipt ' || (v_json ->> 'receipt_number') || '; an undelivered order is not an open item, so it stays unapplied' else 'FAIL T12l ' || v_json::text || ' ' || v_txt end);
  update public.company_settings set gstin = '36TEST0000A1Z5';
  get diagnostics v_n = row_count;
  v_res := v_res || jsonb_build_array(case when v_n = 1 then 'PASS T12m admin can edit company settings' else 'FAIL T12m rows ' || v_n end);
  reset role;

  -- T13 delivery person
  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.orders;
  v_res := v_res || jsonb_build_array(case when v_n = 1 then 'PASS T13a driver sees only the 1 assigned order' else 'FAIL T13a driver sees ' || v_n end);
  begin
    perform public.set_order_status((v_o1 ->> 'id')::uuid, 'cancelled');
    v_res := v_res || jsonb_build_array('FAIL T13b driver cancelled an order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T13b driver cannot cancel');
  end;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)));
    v_res := v_res || jsonb_build_array('FAIL T13c driver placed an order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T13c driver cannot place orders');
  end;
  -- 030: the order went out with the status button (no trip), so it has a code all the same; the driver
  -- cannot read it and cannot finish with set_order_status, only with finish_delivery and the right code (044).
  select count(*) into v_n from public.order_delivery_codes;
  begin
    perform public.set_order_status((v_o1 ->> 'id')::uuid, 'delivered', 'handed to chef');
    v_txt := 'delivered without the code';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  select code into v_otp from public.order_delivery_codes where order_id = (v_o1 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_otp ~ '^[0-9]{6}$' and v_n = 0 and v_txt like 'Use Complete delivery%'
    then 'PASS T72a an order sent out without a trip has a delivery code; the driver cannot read it or skip it' else 'FAIL T72a ' || coalesce(v_txt, '') || ' code ' || coalesce(v_otp, 'none') end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.finish_delivery((v_o1 ->> 'id')::uuid, null, null, 'no code');
  v_res := v_res || jsonb_build_array(case when v_json ->> 'ok' = 'false' and v_json ->> 'reason' = 'wrong_code'
      and (select status from public.orders where id = (v_o1 ->> 'id')::uuid) = 'out_for_delivery'
    then 'PASS T72b a delivery without the customer''s code is refused' else 'FAIL T72b delivered with no code: ' || v_json::text end);
  v_json := public.finish_delivery((v_o1 ->> 'id')::uuid, v_otp, null, 'handed to chef');
  v_res := v_res || jsonb_build_array(case when v_json ->> 'ok' = 'true'
      and (select status from public.orders where id = (v_o1 ->> 'id')::uuid) = 'delivered'
    then 'PASS T13d driver marked delivered' else 'FAIL T13d ' || v_json::text end);
  reset role;

  -- T14 restaurant cannot cancel after dispatch
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.set_order_status((v_o1 ->> 'id')::uuid, 'cancelled');
    v_res := v_res || jsonb_build_array('FAIL T14 cancelled a delivered order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T14 cannot cancel after delivery');
  end;
  reset role;

  -- T15 / T16 audit trail and dashboard
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.order_status_history where order_id = (v_o1 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_n = 5 then 'PASS T15 audit trail has 5 entries' else 'FAIL T15 history rows ' || v_n end);
  v_stats := public.admin_dashboard_stats();
  v_res := v_res || jsonb_build_array(case when (v_stats ->> 'revenue_today')::numeric = 1293 and (v_stats ->> 'orders_today')::int = 2
                                           then 'PASS T16 dashboard: 2 orders today, revenue 1293 (cancelled excluded)'
                                           else 'FAIL T16 stats ' || v_stats::text end);
  reset role;

  -- T17 deactivated account is locked out
  update public.profiles set is_active = false where id = v_ra;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.products;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T17 deactivated user sees nothing' else 'FAIL T17 sees ' || v_n end);
  reset role;

  -- T19 first-admin bootstrap is one-shot
  perform set_config('request.jwt.claims', json_build_object('sub', v_rb, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := v_res || jsonb_build_array(case when public.claim_first_admin() = false then 'PASS T19 claim_first_admin refused: an admin already exists' else 'FAIL T19 second admin claimed' end);
  reset role;

  -- T18 price integrity
  select price into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = 32 then 'PASS T18 product price unchanged at 32' else 'FAIL T18 price ' || v_num end);


  -- ===========================================================================
  -- Migration 006: cities, warehouses, sectors, permission matrix, scope, audit
  -- ===========================================================================

  -- T20 customers and drivers cannot see internal tables
  perform set_config('request.jwt.claims', json_build_object('sub', v_rb, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.audit_log;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T20a customer sees no audit log' else 'FAIL T20a sees ' || v_n end);
  select count(*) into v_n from public.role_permissions;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T20b customer sees no permission matrix' else 'FAIL T20b sees ' || v_n end);
  select count(*) into v_n from public.warehouse_stock;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T20c customer sees no warehouse stock' else 'FAIL T20c sees ' || v_n end);
  select count(*) into v_n from public.service_zones;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T20d customer sees no service zones' else 'FAIL T20d sees ' || v_n end);
  v_json := public.my_order_terms();
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'min_order_value')::numeric = 2000 and (v_json ->> 'delivers')::boolean then 'PASS T20e my_order_terms gives sector MOV 2000 and delivers=true' else 'FAIL T20e ' || v_json::text end);
  reset role;

  -- T21 logged-out website: cities, sectors and the pin-code check only
  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  select count(*) into v_n from public.cities;
  v_res := v_res || jsonb_build_array(case when v_n >= 1 then 'PASS T21a anonymous can read cities' else 'FAIL T21a cities ' || v_n end);
  select count(*) into v_n from public.sectors where can_self_register;
  v_res := v_res || jsonb_build_array(case when v_n = (select count(*) from public.sectors where is_active) and v_n >= 5 then 'PASS T21b anonymous sees all ' || v_n || ' sectors on the sign-up form (migration 008)' else 'FAIL T21b ' || v_n end);
  v_json := public.check_pincode('530001');
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'delivers')::boolean and v_json ->> 'city' = 'Visakhapatnam' then 'PASS T21c check_pincode(530001) = Visakhapatnam' else 'FAIL T21c ' || v_json::text end);
  v_json := public.check_pincode('999999');
  v_res := v_res || jsonb_build_array(case when not (v_json ->> 'delivers')::boolean then 'PASS T21d check_pincode(999999) = not served' else 'FAIL T21d ' || v_json::text end);
  begin
    perform 1 from public.audit_log limit 1;
    v_res := v_res || jsonb_build_array('FAIL T21e anon can read audit log');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T21e anonymous blocked from audit log');
  end;
  begin
    perform 1 from public.warehouses limit 1;
    v_res := v_res || jsonb_build_array('FAIL T21f anon can read warehouses');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T21f anonymous blocked from warehouses');
  end;
  reset role;

  -- T22 defence sector: purchase-order number required
  update public.restaurants set sector_code = 'defence' where owner_id = v_rb;   -- B is approved (T12g)
  perform set_config('request.jwt.claims', json_build_object('sub', v_rb, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)));
    v_res := v_res || jsonb_build_array('FAIL T22a defence order accepted without PO');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T22a defence order needs a PO: ' || sqlerrm);
  end;
  v_o3 := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'credit', 'PO/2026/0042');
  select po_reference || ' / ' || sector_code into v_txt from public.orders where id = (v_o3 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'PO/2026/0042 / defence' then 'PASS T22b PO number and sector snapshotted on the order' else 'FAIL T22b ' || coalesce(v_txt, 'null') end);
  v_res := v_res || jsonb_build_array(case when (v_o3 ->> 'delivery_fee')::numeric = 0 then 'PASS T22c defence sector has no MOV, so no delivery fee' else 'FAIL T22c fee ' || (v_o3 ->> 'delivery_fee') end);
  reset role;

  -- T23 minimum order value with no fee = order refused (per-customer override)
  update public.restaurants set min_order_value = 100000, delivery_fee_below_mov = 0 where owner_id = v_rb;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rb, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod', 'PO/1');
    v_res := v_res || jsonb_build_array('FAIL T23 order below MOV accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T23 below MOV with no fee refused: ' || sqlerrm);
  end;
  reset role;
  update public.restaurants set min_order_value = null, delivery_fee_below_mov = null where owner_id = v_rb;

  -- T24 a city manager of ANOTHER city sees nothing of Vizag
  insert into public.cities (name) values ('Hyderabad') returning id into v_city2;
  insert into public.warehouses (city_id, name, is_default) values (v_city2, 'Hyd warehouse', true) returning id into v_wh2;
  insert into auth.users (id, aud, role, email, email_confirmed_at, raw_user_meta_data, created_at, updated_at) values
    (v_cm,   'authenticated', 'authenticated', 'cm@test.local',   now(), '{}'::jsonb, now(), now()),
    (v_pick, 'authenticated', 'authenticated', 'pick@test.local', now(), '{}'::jsonb, now(), now());
  update public.profiles set role = 'admin', team_role = 'city_manager', city_id = v_city2 where id = v_cm;
  update public.profiles set role = 'admin', team_role = 'picker' where id = v_pick;
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.orders;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T24a Hyderabad city manager sees 0 Vizag orders' else 'FAIL T24a sees ' || v_n end);
  select count(*) into v_n from public.restaurants;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T24b Hyderabad city manager sees 0 Vizag customers' else 'FAIL T24b sees ' || v_n end);
  begin
    perform public.receive_stock(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, v_wh);
    v_res := v_res || jsonb_build_array('FAIL T24c received stock into a warehouse outside scope');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T24c cannot receive stock outside own city: ' || sqlerrm);
  end;
  perform public.receive_stock(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, 'Hyd GRN');
  select qty into v_num from public.warehouse_stock where warehouse_id = v_wh2 and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = 10 then 'PASS T24d city manager received 10 into own default warehouse' else 'FAIL T24d qty ' || coalesce(v_num::text, 'null') end);
  begin
    perform public.set_order_status((v_o3 ->> 'id')::uuid, 'confirmed');
    v_res := v_res || jsonb_build_array('FAIL T24e confirmed an order in another city');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T24e cannot move orders of another city');
  end;
  begin
    perform public.admin_set_team_member(v_pick, 'admin', true, 'super_admin');
    v_res := v_res || jsonb_build_array('FAIL T24f city manager granted super admin');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T24f only a super admin can grant super admin');
  end;
  begin
    insert into public.role_permissions values ('city_manager', 'team', 'edit');
    v_res := v_res || jsonb_build_array('FAIL T24g city manager edited the permission matrix');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T24g only a super admin can change the permission matrix');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.admin_set_team_member(v_pick, 'admin', true, null);
    v_res := v_res || jsonb_build_array('FAIL T24i staff saved without a team role');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T24i staff must have a team role: ' || sqlerrm);
  end;
  perform public.admin_set_team_member(v_pick, 'admin', true, 'picker', v_city, v_wh);
  v_res := v_res || jsonb_build_array(case when (select city_id from public.profiles where id = v_pick) = v_city then 'PASS T24j super admin set picker scope to Vizag' else 'FAIL T24j scope not saved' end);
  reset role;
  select stock_qty into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stock1 - 10 + 10 then 'PASS T24h product total = Vizag stock + Hyderabad stock' else 'FAIL T24h total ' || v_num end);

  -- T25 a picker (orders view/edit only)
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_order_status((v_o3 ->> 'id')::uuid, 'confirmed');
  select status::text into v_txt from public.orders where id = (v_o3 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'confirmed' then 'PASS T25a picker can move an order (orders:edit)' else 'FAIL T25a status ' || v_txt end);
  begin
    perform public.record_payment((select restaurant_id from public.orders where id = (v_o3 ->> 'id')::uuid), 100, 'cash');
    v_res := v_res || jsonb_build_array('FAIL T25b picker recorded a payment');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T25b picker cannot record payments (payments:edit)');
  end;
  begin
    perform public.admin_list_users();
    v_res := v_res || jsonb_build_array('FAIL T25c picker listed the team');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T25c picker cannot list the team (team:view)');
  end;
  select count(*) into v_n from public.audit_log;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T25d picker sees no audit log (audit:view)' else 'FAIL T25d sees ' || v_n end);
  update public.products set price = 1 where id = v_p1;
  get diagnostics v_n = row_count;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T25e picker cannot edit prices (products:edit)' else 'FAIL T25e updated ' || v_n end);
  begin
    perform public.set_customer_status((select id from public.restaurants where owner_id = v_rb), 'suspended');
    v_res := v_res || jsonb_build_array('FAIL T25f picker suspended a customer');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T25f picker cannot approve/suspend customers (customers:approve)');
  end;
  reset role;

  -- T26 audit log: the super admin's price change is recorded with old and new
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.products set price = 33 where id = v_p1;
  select changes into v_json from public.audit_log
  where table_name = 'products' and row_id = v_p1::text and action = 'update' order by id desc limit 1;
  v_res := v_res || jsonb_build_array(case when (v_json -> 'price' ->> 'old')::numeric = 32 and (v_json -> 'price' ->> 'new')::numeric = 33
    then 'PASS T26a audit log shows price 32 -> 33 by admin' else 'FAIL T26a ' || coalesce(v_json::text, 'no row') end);
  update public.products set price = 32 where id = v_p1;
  select count(*) into v_n from public.audit_log where table_name = 'orders' and row_id = (v_o1 ->> 'id') and changes ? 'status';
  v_res := v_res || jsonb_build_array(case when v_n >= 4 then 'PASS T26b audit log recorded ' || v_n || ' status changes of order 1' else 'FAIL T26b rows ' || v_n end);
  select count(*) into v_n from public.audit_log where changed_by is null;
  v_res := v_res || jsonb_build_array(case when v_n < (select count(*) from public.audit_log) then 'PASS T26c audit rows carry the user who made the change' else 'FAIL T26c all rows anonymous' end);
  begin
    insert into public.audit_log (table_name, row_id, action, changes) values ('x', '1', 'insert', '{}');
    v_res := v_res || jsonb_build_array('FAIL T26d admin wrote to the audit log by hand');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T26d nobody can write audit rows by hand');
  end;

  -- T27 a product hidden in a city is invisible and unorderable there
  insert into public.product_city_availability (product_id, city_id, is_available) values (v_p2, v_city, false);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rb, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.products where id = v_p2;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T27a product hidden in Vizag is not in the customer catalogue' else 'FAIL T27a visible' end);
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p2, 'quantity', 2)), null, null, 'morning', 'cod', 'PO/2');
    v_res := v_res || jsonb_build_array('FAIL T27b ordered a product hidden in this city');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T27b cannot order a product hidden in this city');
  end;
  reset role;

  -- T28 customers without a served pin code cannot be approved
  update public.restaurants set warehouse_id = null, pincode = null where owner_id = v_rb;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.set_customer_status((select id from public.restaurants where owner_id = v_rb), 'approved');
    v_res := v_res || jsonb_build_array('FAIL T28 approved a customer with no warehouse');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T28 cannot approve a customer with no warehouse: ' || sqlerrm);
  end;
  reset role;

  -- T29 new admin logins get a team role automatically (invite-staff path)
  update public.profiles set role = 'admin' where id = v_inj;
  select team_role into v_txt from public.profiles where id = v_inj;
  v_res := v_res || jsonb_build_array(case when v_txt = 'super_admin' then 'PASS T29 promoted login defaults to super_admin team role' else 'FAIL T29 team_role ' || coalesce(v_txt, 'null') end);


  -- ===========================================================================
  -- Migration 009: pricing engine
  -- ===========================================================================

  -- T30 the formula itself, on fixed inputs. The same four cases live in
  -- tests/unit.test.js for web/js/core/pricing.js: both must give these numbers.
  v_json := public.compute_price_from('{"pricing_mode":"rule","cost_method":"quote","supplier_quote":24,"weight_kg":1,"transport_per_kg":1.5,"handling_per_kg":0.5,"packing_per_unit":0,"market_fee_pct":2,"other_cost_pct":0,"yield_pct":100,"wastage_pct":8,"markup_pct":15,"min_markup_pct":8,"rounding_step":0.5,"round_mode":"nearest","benchmark_price":32,"benchmark_cap_pct":10,"benchmark_age_days":1}'::jsonb);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'landed_cost')::numeric = 28.83 and (v_json ->> 'suggested_price')::numeric = 33 and (v_json ->> 'margin_amount')::numeric = 4.17 and v_json -> 'flags' = '[]'::jsonb
    then 'PASS T30a landed 28.83, price 33.00 (quote 24 + 2/kg, 2% fee, 8% wastage, 15% markup, step 0.5)' else 'FAIL T30a ' || v_json::text end);
  v_json := public.compute_price_from('{"pricing_mode":"rule","cost_method":"weighted_avg_30d","avg_cost_30d":100,"latest_cost":120,"weight_kg":1,"yield_pct":70,"wastage_pct":3,"markup_pct":10,"min_markup_pct":5,"rounding_step":5,"round_mode":"up","benchmark_price":150,"benchmark_age_days":9}'::jsonb);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'landed_cost')::numeric = 147.28 and (v_json ->> 'suggested_price')::numeric = 165 and v_json -> 'flags' = '["stale_benchmark","cost_moved"]'::jsonb
    then 'PASS T30b yield 70% and wastage 3% give landed 147.28, rounded up to 165; stale benchmark and cost move flagged' else 'FAIL T30b ' || v_json::text end);
  v_json := public.compute_price_from('{"pricing_mode":"manual","manual_price":20,"latest_cost":25,"cost_method":"latest","rounding_step":1,"round_mode":"nearest"}'::jsonb);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'suggested_price')::numeric = 20 and v_json -> 'flags' = '["manual","below_cost"]'::jsonb
    then 'PASS T30c manual price below cost is flagged below_cost' else 'FAIL T30c ' || v_json::text end);
  v_json := public.compute_price_from('{"pricing_mode":"rule","cost_method":"quote","supplier_quote":100,"markup_pct":50,"benchmark_price":120,"benchmark_cap_pct":10,"rounding_step":1,"round_mode":"nearest","min_markup_pct":40}'::jsonb);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'suggested_price')::numeric = 132 and (v_json ->> 'capped')::boolean and v_json -> 'flags' = '["capped","below_min_markup"]'::jsonb
    then 'PASS T30d benchmark cap 10% holds 150 down to 132 and flags the markup below the minimum' else 'FAIL T30d ' || v_json::text end);
  v_json := public.compute_price_from('{"pricing_mode":"rule","cost_method":"latest","markup_pct":10}'::jsonb);
  v_res := v_res || jsonb_build_array(case when v_json ->> 'suggested_price' is null and v_json -> 'flags' = '["no_cost"]'::jsonb
    then 'PASS T30e no cost on file gives no price and the no_cost flag' else 'FAIL T30e ' || v_json::text end);

  -- T31 customers see nothing of costs, rules or benchmarks (restaurant A is re-activated after T17 so the check is real)
  update public.profiles set is_active = true where id = v_ra;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.pricing_rules;
  select count(*) + v_n into v_n from public.product_pricing;
  select count(*) + v_n into v_n from public.benchmark_prices;
  select count(*) + v_n into v_n from public.price_history;
  select count(*) + v_n into v_n from public.order_line_costs;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T31a customer sees 0 rows of rules, overrides, benchmarks, history and line costs' else 'FAIL T31a sees ' || v_n end);
  begin
    perform public.compute_price(v_p1);
    v_res := v_res || jsonb_build_array('FAIL T31b customer computed a price');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T31b customer cannot call compute_price');
  end;
  begin
    perform public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'price', 1)));
    v_res := v_res || jsonb_build_array('FAIL T31c customer published a price');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T31c customer cannot publish prices');
  end;
  select count(*) into v_n from public.hsn_codes;
  v_res := v_res || jsonb_build_array(case when v_n > 20 then 'PASS T31d signed-in users can read the HSN list (' || v_n || ' codes)' else 'FAIL T31d hsn ' || v_n end);
  reset role;

  -- T32 the board: tomato = weighted-average cost 20 (T12h receipt) → landed 21.74 → ×1.15 → 25.00
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.price_board();
  v_res := v_res || jsonb_build_array(case when v_n = 26 then 'PASS T32a price board lists all 26 active products' else 'FAIL T32a rows ' || v_n end);
  v_json := public.compute_price(v_p1);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'cost_basis')::numeric = 20 and (v_json ->> 'landed_cost')::numeric = 21.74 and (v_json ->> 'suggested_price')::numeric = 25 and v_json ->> 'rule_source' = 'category'
    then 'PASS T32b tomato: ledger cost 20, 8% wastage, 15% markup, step 0.5 → suggested 25.00 from the Vegetables rule' else 'FAIL T32b ' || v_json::text end);
  v_res := v_res || jsonb_build_array(case when v_json ->> 'benchmark_price' is null and v_json ->> 'hsn_code' is null then 'PASS T32c no benchmark on file yet' else 'FAIL T32c ' || coalesce(v_json ->> 'benchmark_price', 'null') end);

  -- T33 a benchmark caps the price: Rythu Bazaar 22 today, cap 10% → 24.2 → rounded 24.00; publishing writes product + history
  select id into v_src from public.benchmark_sources where code = 'rythu_bazaar';
  insert into public.benchmark_prices (source_id, product_id, price_date, price, market)
  values (v_src, v_p1, (now() at time zone 'Asia/Kolkata')::date, 22, 'MVP Colony');
  v_json := public.compute_price(v_p1);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'suggested_price')::numeric = 24 and (v_json ->> 'capped')::boolean and (v_json ->> 'benchmark_source') = 'rythu_bazaar'
    then 'PASS T33a benchmark 22 with 10% cap brings tomato from 25.00 to 24.00 (capped)' else 'FAIL T33a ' || v_json::text end);
  v_json := public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', v_p1)), 'morning board');
  select price || '/' || market_price || '/' || price_source || '/' || benchmark_label into v_txt from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'applied')::int = 1 and v_txt like '24.00/22.00/rule/Rythu Bazaar board (Visakhapatnam) · %'
    then 'PASS T33b publish set price 24, market price 22, source rule and the benchmark label' else 'FAIL T33b ' || v_txt end);
  select count(*) into v_n from public.price_history where product_id = v_p1 and old_price = 32 and new_price = 24 and reason = 'morning board' and changed_by = v_admin and cost_used = 21.74;
  v_res := v_res || jsonb_build_array(case when v_n = 1 then 'PASS T33c price history records old 32 → new 24, cost used and who' else 'FAIL T33c rows ' || v_n end);
  select count(*) into v_n from public.audit_log where table_name = 'products' and row_id = v_p1::text and changes -> 'price' ->> 'new' = '24.00';
  v_res := v_res || jsonb_build_array(case when v_n = 1 then 'PASS T33d audit log also saw the price change' else 'FAIL T33d rows ' || v_n end);

  -- T34 margin guard: below landed cost needs "publish anyway"; blocked outright when the rule says block
  begin
    perform public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'price', 20)));
    v_res := v_res || jsonb_build_array('FAIL T34a published below cost without confirmation');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T34a below cost refused: ' || sqlerrm);
  end;
  v_json := public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'price', 20)), 'clearance', null, true);
  select price into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = 20 then 'PASS T34b "publish anyway" allows it under guard_mode = warn' else 'FAIL T34b price ' || v_num end);
  begin
    perform public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'price', 22)));
    v_res := v_res || jsonb_build_array('FAIL T34c published under the minimum markup without confirmation');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T34c under minimum markup refused: ' || sqlerrm);
  end;
  reset role;
  update public.pricing_rules set guard_mode = 'block' where category_id = (select category_id from public.products where id = v_p1);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'price', 20)), null, null, true);
    v_res := v_res || jsonb_build_array('FAIL T34d guard_mode = block let a below-cost price through');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T34d guard_mode = block refuses even with "publish anyway"');
  end;
  reset role;
  update public.pricing_rules set guard_mode = 'warn' where category_id = (select category_id from public.products where id = v_p1);

  -- T35 a picker has no pricing permission
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.price_board();
    v_res := v_res || jsonb_build_array('FAIL T35a picker opened the price board');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T35a picker cannot open the price board (pricing:view)');
  end;
  begin
    insert into public.benchmark_prices (source_id, product_id, price_date, price) values (v_src, v_p2, (now() at time zone 'Asia/Kolkata')::date, 1);
    v_res := v_res || jsonb_build_array('FAIL T35b picker entered a benchmark');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T35b picker cannot enter benchmarks (pricing:edit)');
  end;
  reset role;

  -- T36 a pricing manager (matrix row) can publish but cannot approve customers
  -- The test gives paneer its own supplier quote (300) rather than relying on the sample
  -- quotes in seed.sql, which a live project need not have loaded. Rolled back with the rest.
  insert into public.product_pricing (product_id, supplier_quote, quote_date)
  values (v_p2, 300, (now() at time zone 'Asia/Kolkata')::date)
  on conflict (product_id) do update set supplier_quote = 300, quote_date = excluded.quote_date;
  insert into auth.users (id, aud, role, email, email_confirmed_at, raw_user_meta_data, created_at, updated_at) values
    (v_pm, 'authenticated', 'authenticated', 'pm@test.local', now(), '{}'::jsonb, now(), now());
  update public.profiles set role = 'admin', team_role = 'pricing_manager' where id = v_pm;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select (public.compute_price(v_p2) ->> 'suggested_price')::numeric into v_num;
  v_res := v_res || jsonb_build_array(case when v_num = 318 then 'PASS T36a pricing manager sees paneer suggested at 318 (quote 300 ÷ 0.98 wastage × 1.04 markup, step 1)' else 'FAIL T36a ' || coalesce(v_num::text, 'null') end);
  v_json := public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', v_p2)), 'pm publish');
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'applied')::int = 1 then 'PASS T36b pricing manager published paneer (pricing:approve from the matrix)' else 'FAIL T36b ' || v_json::text end);
  begin
    perform public.set_customer_status((select id from public.restaurants where owner_id = v_ra), 'suspended');
    v_res := v_res || jsonb_build_array('FAIL T36c pricing manager changed a customer status');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T36c pricing manager cannot approve or suspend customers');
  end;
  reset role;

  -- T37 scheduled prices go live only when due; cancelling needs pricing:approve
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select price into v_num from public.products where sku = 'VEG-002';
  v_json := public.apply_prices(jsonb_build_array(jsonb_build_object('product_id', (select id from public.products where sku = 'VEG-002'), 'price', 30)), 'tomorrow', now() + interval '1 day');
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'scheduled')::int = 1 and (select price from public.products where sku = 'VEG-002') = v_num
    then 'PASS T37a price for tomorrow is scheduled, today''s price unchanged (' || v_num || ')' else 'FAIL T37a ' || v_json::text end);
  select public.publish_due_prices() into v_n;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T37b nothing due yet: publish_due_prices applied 0' else 'FAIL T37b applied ' || v_n end);
  reset role;
  update public.scheduled_prices set effective_at = now() - interval '1 minute' where status = 'pending' returning id into v_sched;
  select public.publish_due_prices() into v_n;   -- as the cron job would (no session user)
  select price into v_num from public.products where sku = 'VEG-002';
  v_res := v_res || jsonb_build_array(case when v_n = 1 and v_num = 30 then 'PASS T37c once due, publish_due_prices applied it: onion now 30' else 'FAIL T37c applied ' || v_n || ' price ' || v_num end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.cancel_scheduled_price(v_sched);
    v_res := v_res || jsonb_build_array('FAIL T37d cancelled an already applied price');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T37d an applied price cannot be cancelled: ' || sqlerrm);
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.publish_due_prices();
    v_res := v_res || jsonb_build_array('FAIL T37e customer ran publish_due_prices');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T37e customers cannot run publish_due_prices');
  end;
  reset role;

  -- T38 orders snapshot HSN and landed cost (order 1 was placed when tomato cost was the 24 quote → landed 26.09)
  select hsn_code into v_txt from public.order_items where order_id = (v_o1 ->> 'id')::uuid and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_txt = '0702' then 'PASS T38a order line carries HSN 0702 for the invoice' else 'FAIL T38a hsn ' || coalesce(v_txt, 'null') end);
  select c.unit_cost into v_num from public.order_line_costs c join public.order_items i on i.id = c.order_item_id
  where c.order_id = (v_o1 ->> 'id')::uuid and i.product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = 26.09 then 'PASS T38b order line cost snapshot 26.09 kept apart from the customer-visible line' else 'FAIL T38b cost ' || coalesce(v_num::text, 'null') end);
  select count(*) into v_n from public.order_line_costs where order_id = (v_o1 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_n = 2 then 'PASS T38c both lines of order 1 have a cost row' else 'FAIL T38c rows ' || v_n end);

  -- T39 a 30-day weighted average: receipts of 50 @ 20 (T12h) and 50 @ 30 → 25
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.receive_stock(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 50, 'unit_cost', 30)), null, 'second lot', v_wh);
  v_json := public.compute_price(v_p1);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'avg_cost_30d')::numeric = 25 and (v_json ->> 'latest_cost')::numeric = 30 and v_json -> 'flags' ? 'cost_moved'
    then 'PASS T39 weighted average 25 (50@20 + 50@30), latest 30, cost_moved flagged' else 'FAIL T39 ' || v_json::text end);
  reset role;


  -- ===========================================================================
  -- Migration 010: catalogue + (category tree, variants, loose weight, price lists)
  -- ===========================================================================

  -- T40 category tree: two levels, no cycles; pricing rules inherit from the parent
  select id into v_leafy from public.categories where name = 'Leafy greens';
  v_res := v_res || jsonb_build_array(case when v_leafy is not null and (select parent_id from public.categories where id = v_leafy) = (select category_id from public.products where id = v_p1)
    then 'PASS T40a migration seeded the tree: Leafy greens is under Vegetables' else 'FAIL T40a tree not seeded' end);
  begin
    update public.categories set parent_id = v_leafy where name = 'Vegetables';
    v_res := v_res || jsonb_build_array('FAIL T40b a parent became a child of its own child');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T40b cycle / depth refused: ' || sqlerrm);
  end;
  begin
    insert into public.categories (name, parent_id) values ('Test third level', v_leafy);
    v_res := v_res || jsonb_build_array('FAIL T40c a third level was allowed');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T40c third level refused: ' || sqlerrm);
  end;
  update public.products set category_id = v_leafy where id = v_p3;   -- coriander moves into Leafy greens
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.compute_price(v_p3);
  v_res := v_res || jsonb_build_array(case when v_json ->> 'rule_source' = 'parent' and (v_json ->> 'markup_pct')::numeric = 15 and v_json ->> 'category_name' = 'Vegetables › Leafy greens'
    then 'PASS T40d coriander in Leafy greens inherits the Vegetables rule (15 %), path shown' else 'FAIL T40d ' || v_json::text end);
  select count(*) into v_n from public.price_board((select category_id from public.products where id = v_p1));
  v_res := v_res || jsonb_build_array(case when v_n = 5 then 'PASS T40e board filtered on Vegetables includes its sub-categories (5 products)' else 'FAIL T40e rows ' || v_n end);
  reset role;

  -- T41 variants: one level only
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.products (sku, name, category_id, price, unit, min_order_qty, parent_product_id, variant_label, pack_size, pack_unit)
  values ('VEG-001-5', 'Tomato (Hybrid) 5 kg crate', (select category_id from public.products where id = v_p1), 150, 'crate', 1, v_p1, '5 kg crate', 5, 'kg')
  returning id into v_var;
  begin
    insert into public.products (sku, name, category_id, price, unit, parent_product_id)
    values ('VEG-001-5-X', 'Variant of a variant', (select category_id from public.products where id = v_p1), 1, 'x', v_var);
    v_res := v_res || jsonb_build_array('FAIL T41a a variant of a variant was allowed');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T41a variant of a variant refused: ' || sqlerrm);
  end;
  begin
    update public.products set parent_product_id = v_var where id = v_p1;
    v_res := v_res || jsonb_build_array('FAIL T41b a product with variants became a variant');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T41b a product with variants cannot become one: ' || sqlerrm);
  end;
  reset role;

  -- T42 price lists: a layer over the published price (paneer was hidden in Vizag by T27: show it again)
  update public.product_city_availability set is_available = true where product_id = v_p2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.price_lists;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T42a customer sees no price lists' else 'FAIL T42a sees ' || v_n end);
  v_res := v_res || jsonb_build_array(case when public.my_price_list() = '[]'::jsonb then 'PASS T42b no list yet: my_price_list is empty' else 'FAIL T42b ' || public.my_price_list()::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.price_lists (name, sector_code, adjustment_pct) values ('Restaurants −5 %', 'restaurant', -5) returning id into v_list;
  insert into public.price_lists (name, city_id, adjustment_pct) values ('Vizag +2 %', v_city, 2);
  insert into public.price_list_items (price_list_id, product_id, price) values (v_list, v_p2, 300);   -- paneer fixed at 300
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.my_price_list();
  select price into v_num from public.products where id = v_p1;
  v_res := v_res || jsonb_build_array(case when jsonb_array_length(v_json) >= 26
      and (select (e ->> 'price')::numeric from jsonb_array_elements(v_json) e where (e ->> 'product_id')::uuid = v_p1) = round(v_num * 0.95, 2)
    then 'PASS T42c sector list beats the city list: tomato ' || v_num || ' → ' || round(v_num * 0.95, 2) || ' for a restaurant' else 'FAIL T42c ' || v_json::text end);
  v_res := v_res || jsonb_build_array(case when (select (e ->> 'price')::numeric from jsonb_array_elements(v_json) e where (e ->> 'product_id')::uuid = v_p2) = 300
    then 'PASS T42d a fixed item price (paneer 300) beats the % adjustment' else 'FAIL T42d' end);
  v_o4 := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10), jsonb_build_object('product_id', v_p2, 'quantity', 2)), 'price list order');
  select unit_price into v_num from public.order_items where order_id = (v_o4 ->> 'id')::uuid and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = round((select price from public.products where id = v_p1) * 0.95, 2)
      and (select unit_price from public.order_items where order_id = (v_o4 ->> 'id')::uuid and product_id = v_p2) = 300
    then 'PASS T42e place_order charges the price-list prices (tomato ' || v_num || ', paneer 300)' else 'FAIL T42e unit_price ' || v_num end);
  select ordered_quantity into v_num from public.order_items where order_id = (v_o4 ->> 'id')::uuid and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = 10 then 'PASS T42f order line keeps ordered_quantity 10' else 'FAIL T42f ' || v_num end);
  reset role;

  -- T43 billing on actual weight after packing
  update public.products set sold_by_weight = true, weight_tolerance_pct = 10 where id = v_p1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.set_packed_quantities((v_o4 ->> 'id')::uuid, '[]'::jsonb);
    v_res := v_res || jsonb_build_array('FAIL T43a customer could pack');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T43a customers cannot record packed quantities');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select id into v_item from public.order_items where order_id = (v_o4 ->> 'id')::uuid and product_id = v_p1;
  begin
    perform public.set_packed_quantities((v_o4 ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_item_id', v_item, 'packed_quantity', 10.8)));
    v_res := v_res || jsonb_build_array('FAIL T43b packed a placed order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T43b only confirmed / packed orders: ' || sqlerrm);
  end;
  perform public.set_order_status((v_o4 ->> 'id')::uuid, 'confirmed');
  begin
    perform public.set_packed_quantities((v_o4 ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_item_id', v_item, 'packed_quantity', 11.5)));
    v_res := v_res || jsonb_build_array('FAIL T43c 15 % over was accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T43c outside tolerance refused: ' || sqlerrm);
  end;
  select qty into v_stock1 from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  v_json := public.set_packed_quantities((v_o4 ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_item_id', v_item, 'packed_quantity', 10.8)));
  select quantity || '/' || ordered_quantity || '/' || line_total into v_txt from public.order_items where id = v_item;
  v_res := v_res || jsonb_build_array(case when v_txt = '10.80/10.00/' || round(10.8 * round((select price from public.products where id = v_p1) * 0.95, 2), 2)
    then 'PASS T43d billed 10.8 kg (ordered 10): line re-totalled at the list price' else 'FAIL T43d ' || v_txt end);
  select subtotal || '/' || total_amount into v_txt from public.orders where id = (v_o4 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when (select subtotal from public.orders where id = (v_o4 ->> 'id')::uuid) = (select sum(line_total) from public.order_items where order_id = (v_o4 ->> 'id')::uuid)
    then 'PASS T43e order subtotal / total re-totalled (' || v_txt || ')' else 'FAIL T43e ' || v_txt end);
  select qty into v_num from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stock1 - 0.8 then 'PASS T43f stock reservation corrected by the extra 0.8 kg' else 'FAIL T43f stock ' || v_stock1 || ' → ' || v_num end);
  select id into v_item from public.order_items where order_id = (v_o4 ->> 'id')::uuid and product_id = v_p2;
  begin
    perform public.set_packed_quantities((v_o4 ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_item_id', v_item, 'packed_quantity', 3)));
    v_res := v_res || jsonb_build_array('FAIL T43g packed more paneer than ordered');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T43g a non-weight line cannot exceed the order: ' || sqlerrm);
  end;
  v_json := public.set_packed_quantities((v_o4 ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_item_id', v_item, 'packed_quantity', 1)));
  v_res := v_res || jsonb_build_array(case when (select quantity from public.order_items where id = v_item) = 1 and (v_json ->> 'lines')::int = 1
    then 'PASS T43h short supply: paneer billed 1 of 2' else 'FAIL T43h ' || v_json::text end);
  select count(*) into v_n from public.audit_log where table_name = 'orders' and row_id = (v_o4 ->> 'id') and changes ? 'subtotal';
  v_res := v_res || jsonb_build_array(case when v_n >= 1 then 'PASS T43i the re-total is in the audit log' else 'FAIL T43i rows ' || v_n end);
  reset role;
  -- picker (orders:edit) may pack; a warehouse manager of another city may not
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.set_packed_quantities((v_o4 ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_item_id', v_item, 'packed_quantity', 2)));
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'lines')::int = 1 then 'PASS T43j a picker (orders:edit) can record packed quantities' else 'FAIL T43j' end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.set_packed_quantities((v_o4 ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_item_id', v_item, 'packed_quantity', 2)));
    v_res := v_res || jsonb_build_array('FAIL T43k Hyderabad manager packed a Vizag order');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T43k a manager of another city cannot pack it (scope)');
  end;
  reset role;


  -- ===========================================================================
  -- Migration 011: procurement
  -- ===========================================================================

  -- T44 customers and pickers see nothing of procurement
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.purchase_orders;
  select count(*) + v_n into v_n from public.supplier_products;
  select count(*) + v_n into v_n from public.goods_receipts;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T44a customer sees 0 purchase orders, rate cards and receipts' else 'FAIL T44a sees ' || v_n end);
  begin
    perform public.create_purchase_order(null, v_wh, null, null, '[]'::jsonb);
    v_res := v_res || jsonb_build_array('FAIL T44b customer created a PO');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T44b customer cannot create purchase orders');
  end;
  begin
    perform public.buying_list(v_wh, v_tomorrow);
    v_res := v_res || jsonb_build_array('FAIL T44c customer read the buying list');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T44c customer cannot read the buying list');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.create_purchase_order(null, v_wh, null, null, '[]'::jsonb);
    v_res := v_res || jsonb_build_array('FAIL T44d picker created a PO');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T44d picker cannot create purchase orders (procurement:edit)');
  end;
  reset role;

  -- T45 rate cards and the buying list (as a procurement buyer)
  insert into auth.users (id, aud, role, email, email_confirmed_at, raw_user_meta_data, created_at, updated_at) values
    (v_buyer, 'authenticated', 'authenticated', 'buyer@test.local', now(), '{}'::jsonb, now(), now());
  update public.profiles set role = 'admin', team_role = 'procurement_buyer', city_id = v_city where id = v_buyer;
  select id into v_sup from public.suppliers order by created_at limit 1;
  insert into public.suppliers (name, phone) values ('Second Farms', '9000000002') returning id into v_sup2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_buyer, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.supplier_products (supplier_id, product_id, price, moq, lead_days, is_preferred) values (v_sup, v_p1, 21, 10, 1, true);
  insert into public.supplier_products (supplier_id, product_id, price, moq, lead_days) values (v_sup2, v_p1, 19.5, 50, 2);
  begin
    insert into public.supplier_products (supplier_id, product_id, price, is_preferred) values (v_sup2, v_p2, 290, true);
    insert into public.supplier_products (supplier_id, product_id, price, is_preferred) values (v_sup, v_p2, 295, true);
    v_res := v_res || jsonb_build_array('FAIL T45a two preferred suppliers for one product');
  exception when unique_violation then
    v_res := v_res || jsonb_build_array('PASS T45a only one preferred supplier per product');
  end;
  select coalesce(sum(i.quantity), 0) into v_num from public.orders o join public.order_items i on i.order_id = o.id
  where o.warehouse_id = v_wh and o.delivery_date = v_tomorrow and o.status in ('placed', 'confirmed', 'packed') and i.product_id = v_p1;
  select e into v_row from public.buying_list(v_wh, v_tomorrow, 1) e where (e ->> 'product_id')::uuid = v_p1;
  v_res := v_res || jsonb_build_array(case when v_row ->> 'supplier_name' = 'Sample Farms Co-op' and (v_row ->> 'rate')::numeric = 21 and (v_row ->> 'demand_qty')::numeric = v_num and v_num >= 10.8
    then 'PASS T45b buying list: tomato demand ' || v_num || ' for tomorrow (open orders), preferred supplier at 21 (cheaper non-preferred ignored)' else 'FAIL T45b ' || coalesce(v_row::text, 'no row') end);
  v_res := v_res || jsonb_build_array(case when (v_row ->> 'suggested_qty')::numeric = greatest(0, (v_row ->> 'demand_qty')::numeric * 1 + (v_row ->> 'low_stock_threshold')::numeric - (v_row ->> 'free_stock')::numeric - (v_row ->> 'open_po_qty')::numeric)
    then 'PASS T45c suggested = max(0, demand × cover + alert level − free stock − open POs)' else 'FAIL T45c ' || v_row::text end);
  select e into v_row from public.buying_list(v_wh, v_tomorrow, 30) e where (e ->> 'product_id')::uuid = v_p1;
  v_res := v_res || jsonb_build_array(case when (v_row ->> 'suggested_qty')::numeric = greatest(0, v_num * 30 + (v_row ->> 'low_stock_threshold')::numeric - (v_row ->> 'free_stock')::numeric) and (v_row ->> 'suggested_qty')::numeric > 0
    then 'PASS T45d 30 days of cover raises the suggestion accordingly' else 'FAIL T45d ' || v_row::text end);
  begin
    perform public.buying_list(v_wh2, v_tomorrow);
    v_res := v_res || jsonb_build_array('FAIL T45e Vizag buyer read the Hyderabad buying list');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T45e buying list is limited to the buyer''s scope');
  end;

  -- T46 purchase order: draft by the buyer, approved by a manager
  v_po := public.create_purchase_order(v_sup, v_wh, v_tomorrow, 'morning run',
            jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 50), jsonb_build_object('product_id', v_p2, 'quantity', 5, 'unit_cost', 290)));
  select string_agg(qty_ordered || '@' || coalesce(unit_cost::text, 'null'), ',' order by qty_ordered desc) into v_txt
  from public.purchase_order_items where po_id = (v_po ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_po ->> 'po_number' like 'PO-%' and v_txt = '50.00@21.00,5.00@290.00'
    then 'PASS T46a ' || (v_po ->> 'po_number') || ' drafted: tomato cost from the rate card (21), paneer as typed (290)' else 'FAIL T46a ' || v_txt end);
  perform public.update_purchase_order((v_po ->> 'id')::uuid, v_tomorrow, 'morning run, 60 kg',
            jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 60, 'unit_cost', 21), jsonb_build_object('product_id', v_p2, 'quantity', 5, 'unit_cost', 290)));
  select qty_ordered into v_num from public.purchase_order_items where po_id = (v_po ->> 'id')::uuid and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = 60 then 'PASS T46b a draft can be edited (tomato now 60)' else 'FAIL T46b ' || v_num end);
  begin
    perform public.set_purchase_order_status((v_po ->> 'id')::uuid, 'sent');
    v_res := v_res || jsonb_build_array('FAIL T46c buyer approved a PO');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T46c a buyer cannot approve (procurement:approve)');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_purchase_order_status((v_po ->> 'id')::uuid, 'sent');
  select status || '/' || coalesce(approved_by::text, 'null') into v_txt from public.purchase_orders where id = (v_po ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'sent/' || v_admin::text then 'PASS T46d approved and sent, approver recorded' else 'FAIL T46d ' || v_txt end);
  begin
    perform public.update_purchase_order((v_po ->> 'id')::uuid, v_tomorrow, 'x', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 1)));
    v_res := v_res || jsonb_build_array('FAIL T46e edited a sent PO');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T46e a sent PO cannot be edited: ' || sqlerrm);
  end;
  select e into v_row from public.buying_list(v_wh, v_tomorrow, 1) e where (e ->> 'product_id')::uuid = v_p1;
  v_res := v_res || jsonb_build_array(case when (v_row ->> 'open_po_qty')::numeric = 60 then 'PASS T46f the buying list counts the 60 on order' else 'FAIL T46f open ' || (v_row ->> 'open_po_qty') end);

  -- T47 receiving against the PO with a quality check
  begin
    perform public.receive_goods(v_wh, null, (v_po ->> 'id')::uuid, 'po', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'qty_accepted', 55, 'qty_rejected', 5)));
    v_res := v_res || jsonb_build_array('FAIL T47a rejected goods without a reason');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T47a rejected quantity needs a reason: ' || sqlerrm);
  end;
  begin
    perform public.receive_goods(v_wh, null, (v_po ->> 'id')::uuid, 'po', jsonb_build_array(jsonb_build_object('product_id', v_p3, 'qty_accepted', 1)));
    v_res := v_res || jsonb_build_array('FAIL T47b received a product that is not on the PO');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T47b a product not on the PO is refused: ' || sqlerrm);
  end;
  select qty into v_stock1 from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  v_grn := public.receive_goods(v_wh, null, (v_po ->> 'id')::uuid, 'po',
             jsonb_build_array(jsonb_build_object('product_id', v_p1, 'qty_accepted', 55, 'qty_rejected', 5, 'reject_reason', 'bruised', 'grade', 'A')), 'first lot');
  select qty into v_num from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_grn ->> 'grn_number' like 'GRN-%' and v_num = v_stock1 + 55 and v_grn ->> 'po_status' = 'part_received'
    then 'PASS T47c ' || (v_grn ->> 'grn_number') || ': 55 accepted into stock, 5 rejected kept out, PO part-received' else 'FAIL T47c ' || v_grn::text || ' stock ' || v_num end);
  select unit_cost || '/' || note || '/' || coalesce(supplier_id::text, 'null') into v_txt from public.stock_movements
  where product_id = v_p1 and reason = 'received' order by created_at desc, seq desc limit 1;
  v_res := v_res || jsonb_build_array(case when v_txt = '21.00/' || (v_grn ->> 'grn_number') || '/' || v_sup::text
    then 'PASS T47d the ledger row carries the PO cost (21), the GRN number and the supplier' else 'FAIL T47d ' || v_txt end);
  select qty_received || '/' || qty_rejected into v_txt from public.purchase_order_items where po_id = (v_po ->> 'id')::uuid and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_txt = '55.00/5.00' then 'PASS T47e PO line shows 55 received, 5 rejected' else 'FAIL T47e ' || v_txt end);
  begin
    perform public.set_purchase_order_status((v_po ->> 'id')::uuid, 'cancelled');
    v_res := v_res || jsonb_build_array('FAIL T47f cancelled a PO with receipts');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T47f a PO with receipts cannot be cancelled: ' || sqlerrm);
  end;
  v_grn := public.receive_goods(v_wh, null, (v_po ->> 'id')::uuid, 'po', jsonb_build_array(jsonb_build_object('product_id', v_p2, 'qty_accepted', 5, 'unit_cost', 285)), 'paneer');
  v_res := v_res || jsonb_build_array(case when v_grn ->> 'po_status' = 'closed' then 'PASS T47g every line received: PO closed by itself' else 'FAIL T47g ' || v_grn::text end);
  select e into v_row from public.buying_list(v_wh, v_tomorrow, 1) e where (e ->> 'product_id')::uuid = v_p1;
  v_res := v_res || jsonb_build_array(case when (v_row ->> 'open_po_qty')::numeric = 0 then 'PASS T47h nothing left on order for tomato' else 'FAIL T47h open ' || (v_row ->> 'open_po_qty') end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.receive_goods(v_wh, v_sup, null, 'direct', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'qty_accepted', 1)));
    v_res := v_res || jsonb_build_array('FAIL T47i Hyderabad manager received into Vizag');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T47i receiving is limited to the warehouse scope');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.receive_goods(v_wh, v_sup, null, 'direct', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'qty_accepted', 1)));
    v_res := v_res || jsonb_build_array('FAIL T47j customer received goods');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T47j customers cannot receive goods');
  end;
  reset role;

  -- T48 mandi cash purchase (no PO): bill amount required, bill photo and cash flag kept
  perform set_config('request.jwt.claims', json_build_object('sub', v_buyer, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.receive_goods(v_wh, null, null, 'mandi', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'qty_accepted', 20, 'unit_cost', 18)), 'mandi run');
    v_res := v_res || jsonb_build_array('FAIL T48a mandi purchase without a bill amount');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T48a mandi purchase needs the bill amount: ' || sqlerrm);
  end;
  v_grn := public.receive_goods(v_wh, null, null, 'mandi', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'qty_accepted', 20, 'unit_cost', 18)), 'mandi run', 'bills/test.jpg', 360, true);
  select source || '/' || bill_amount || '/' || paid_cash || '/' || bill_photo_path || '/' || coalesce(supplier_id::text, 'none') into v_txt from public.goods_receipts where id = (v_grn ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'mandi/360.00/true/bills/test.jpg/none' then 'PASS T48b mandi receipt kept with bill photo, amount and cash flag' else 'FAIL T48b ' || v_txt end);
  select count(*) into v_n from public.goods_receipts;
  v_res := v_res || jsonb_build_array(case when v_n = 3 then 'PASS T48c buyer sees the 3 receipts of the city' else 'FAIL T48c sees ' || v_n end);
  begin
    insert into public.goods_receipts (warehouse_id, city_id, source) values (v_wh, v_city, 'direct');
    v_res := v_res || jsonb_build_array('FAIL T48d receipt written by hand');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T48d receipts cannot be written by hand');
  end;
  reset role;

  -- ===========================================================================
  -- Migration 012: fulfilment & delivery
  -- ===========================================================================

  -- A fresh approved customer and a fresh driver in Vizag, and ample stock, so
  -- the fulfilment / orders+ checks do not depend on earlier state.
  insert into auth.users (id, aud, role, email, email_confirmed_at, raw_user_meta_data, created_at, updated_at) values
    (v_rc,   'authenticated', 'authenticated', 'rc@test.local',   now(), '{"restaurant_name":"Trip Kitchen","address":"9 Dock Rd","phone":"9000000009","pincode":"530001"}'::jsonb, now(), now()),
    (v_drv2, 'authenticated', 'authenticated', 'drv2@test.local', now(), '{}'::jsonb, now(), now()),
    (v_disp, 'authenticated', 'authenticated', 'disp@test.local', now(), '{}'::jsonb, now(), now());
  update public.profiles set role = 'admin', team_role = 'dispatcher', city_id = v_city where id = v_disp;
  update public.profiles set role = 'delivery' where id = v_drv2;
  -- Pin the customer to Vizag (city + warehouse). The metadata sign-up only set the
  -- warehouse from the pin code; the real sign-up form also sends the city.
  update public.restaurants set status = 'approved', city_id = v_city, warehouse_id = v_wh where owner_id = v_rc;

  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.receive_stock(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 1000, 'unit_cost', 20), jsonb_build_object('product_id', v_p2, 'quantity', 200, 'unit_cost', 280)), null, 'bulk for batch 5/6', v_wh);
  reset role;

  -- T49 fulfilment permissions
  perform set_config('request.jwt.claims', json_build_object('sub', v_disp, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.pick_list(v_wh, v_tomorrow, null);
  v_res := v_res || jsonb_build_array('PASS T49a dispatcher can read the pick list (fulfilment:view)');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.pick_list(v_wh, v_tomorrow, null);
    v_res := v_res || jsonb_build_array('FAIL T49b picker read the pick list');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T49b picker has no fulfilment, cannot read the pick list');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.create_trip(v_drv2, null, v_tomorrow, 'morning', array[gen_random_uuid()]);
    v_res := v_res || jsonb_build_array('FAIL T49c customer built a trip');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T49c customers cannot build trips');
  end;
  reset role;

  -- T50 batches & expiry
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.receive_goods(v_wh, null, null, 'direct',
    jsonb_build_array(jsonb_build_object('product_id', v_p1, 'qty_accepted', 50, 'unit_cost', 20, 'batch_no', 'FRESH', 'expiry_date', (v_tomorrow + 1)::text),
                      jsonb_build_object('product_id', v_p1, 'qty_accepted', 30, 'unit_cost', 19, 'batch_no', 'OLD',   'expiry_date', ((now() at time zone 'Asia/Kolkata')::date - 1)::text)), 'batches');
  select count(*) into v_n from public.expiring_batches(v_wh, 3) e where e ->> 'batch_no' in ('FRESH', 'OLD');
  v_res := v_res || jsonb_build_array(case when v_n = 2 then 'PASS T50a expiring_batches lists the fresh and the already-expired batch' else 'FAIL T50a sees ' || v_n end);
  v_json := public.write_off_expired(v_wh);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'batches')::int >= 1 and (v_json ->> 'qty')::numeric >= 30
    then 'PASS T50b write_off_expired wrote off the expired batch (' || (v_json ->> 'qty') || ')' else 'FAIL T50b ' || v_json::text end);
  select remaining_qty into v_num from public.stock_batches where batch_no = 'OLD' and warehouse_id = v_wh;
  v_res := v_res || jsonb_build_array(case when v_num = 0 then 'PASS T50c the expired batch is now zero' else 'FAIL T50c remaining ' || v_num end);
  select remaining_qty into v_num from public.stock_batches where batch_no = 'FRESH' and warehouse_id = v_wh;
  v_res := v_res || jsonb_build_array(case when v_num = 50 then 'PASS T50d the in-date batch is untouched' else 'FAIL T50d remaining ' || v_num end);
  select count(*) into v_n from public.stock_movements where product_id = v_p1 and reason = 'wastage' and note like 'expired batch OLD%';
  v_res := v_res || jsonb_build_array(case when v_n = 1 then 'PASS T50e the write-off posted a wastage movement' else 'FAIL T50e wastage rows ' || v_n end);
  reset role;

  -- T51 trip sheet, dispatch, proof of delivery, doorstep return, COD cash
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_oc := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  select delivery_date into v_ddate from public.orders where id = (v_oc ->> 'id')::uuid;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_order_status((v_oc ->> 'id')::uuid, 'confirmed');
  perform public.set_order_status((v_oc ->> 'id')::uuid, 'packed');
  insert into public.vehicles (city_id, registration, label) values (v_city, 'AP39-TRIP', 'Tempo') returning id into v_veh;
  v_trip := public.create_trip(v_drv2, v_veh, v_ddate, 'morning', array[(v_oc ->> 'id')::uuid], 'morning run');
  v_json := public.dispatch_trip((v_trip ->> 'id')::uuid);
  select status into v_txt from public.orders where id = (v_oc ->> 'id')::uuid;
  v_otp := public.reveal_delivery_code((v_oc ->> 'id')::uuid);          -- staff look a code up through the recorded door (039), not the table
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'dispatched')::int = 1 and v_txt = 'out_for_delivery' and v_otp is not null
    then 'PASS T51a ' || (v_trip ->> 'trip_number') || ' dispatched: order out for delivery with a POD OTP' else 'FAIL T51a ' || v_txt || '/' || coalesce(v_otp, 'no otp') end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_drv2, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.order_delivery_codes where order_id = (v_oc ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_n = 0 and (select count(*) from public.orders where id = (v_oc ->> 'id')::uuid) = 1
    then 'PASS T71a the driver sees the assigned order but cannot read its delivery code (029)' else 'FAIL T71a the driver read the code' end);
  v_json := public.finish_delivery((v_oc ->> 'id')::uuid, case when v_otp = '000000' then '000001' else '000000' end, null, 'x');
  v_res := v_res || jsonb_build_array(case when v_json ->> 'ok' = 'false' and v_json ->> 'tries_left' = '4'
    then 'PASS T51b a wrong POD OTP is refused' else 'FAIL T51b wrong OTP accepted: ' || v_json::text end);
  v_json := public.finish_delivery((v_oc ->> 'id')::uuid, v_otp, 'delivery-pod/x.jpg', 'left at desk',
    jsonb_build_array(jsonb_build_object('order_item_id', (select id from public.order_items where order_id = (v_oc ->> 'id')::uuid and product_id = v_p1), 'qty', 2, 'reason', 'bruised')));
  -- v_rc is a restaurant-sector customer, so the T42 price list applies: tomato 19.00 (published 20 − 5%).
  v_res := v_res || jsonb_build_array(case when v_json ->> 'ok' = 'true' and (v_json ->> 'total_amount')::numeric = 251 and (v_json ->> 'returned')::numeric = 38 and (v_json ->> 'cash_collected')::numeric = 251
    then 'PASS T51c delivered with a 2-unit doorstep return at the list price 19: 289 → 251, cash 251' else 'FAIL T51c ' || v_json::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select status || '/' || payment_status into v_txt from public.orders where id = (v_oc ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'delivered/paid' then 'PASS T51d the order is delivered and the COD order is paid' else 'FAIL T51d ' || v_txt end);
  select amount into v_num from public.driver_cash where order_id = (v_oc ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_num = 251 then 'PASS T51e the driver''s cash for the order is recorded (251)' else 'FAIL T51e cash ' || coalesce(v_num::text, 'none') end);
  select count(*) into v_n from public.order_delivery_codes where order_id = (v_oc ->> 'id')::uuid and code = v_otp;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := v_res || jsonb_build_array(case when v_n = 0 and (select count(*) from public.order_delivery_codes where order_id = (v_oc ->> 'id')::uuid and code = v_otp) = 1
      and (select count(*) from public.order_delivery_codes) = 1
    then 'PASS T71b the customer''s own account reads its code and only its own; order staff can no longer read the table of codes directly (039)' else 'FAIL T71b staff read ' || v_n || ' code(s) straight from the table' end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.delivery_returns where order_id = (v_oc ->> 'id')::uuid and qty = 2;
  v_res := v_res || jsonb_build_array(case when v_n = 1 then 'PASS T51f the doorstep return is on record' else 'FAIL T51f return rows ' || v_n end);
  reset role;

  -- T52 cash settlement and scope
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.settle_driver_cash(v_drv2, 100, 'cash drop');
  select (e ->> 'in_hand')::numeric into v_num from public.driver_cash_summary() e where (e ->> 'driver_id')::uuid = v_drv2;
  v_res := v_res || jsonb_build_array(case when v_num = 151 then 'PASS T52a settle_driver_cash: 251 collected − 100 settled = 151 in hand' else 'FAIL T52a in hand ' || coalesce(v_num::text, 'none') end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);   -- Hyderabad manager
  set local role authenticated;
  begin
    perform public.create_trip(v_drv2, null, v_ddate, 'morning', array[(v_oc ->> 'id')::uuid]);
    v_res := v_res || jsonb_build_array('FAIL T52b a Hyderabad manager built a Vizag trip');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T52b trips are limited to the builder''s scope');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.settle_driver_cash(v_drv2, 50, 'x');
    v_res := v_res || jsonb_build_array('FAIL T52c a picker settled driver cash');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T52c settling cash needs fulfilment:approve or payments:edit');
  end;
  reset role;


  -- ===========================================================================
  -- Migration 013: orders +
  -- ===========================================================================

  -- T53 slot cut-off and capacity
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.slot_config (city_id, slot, cutoff_hour) values (null, 'express', 0);                         -- express shut
  insert into public.slot_config (city_id, slot, cutoff_hour, capacity_orders) values (v_city, 'afternoon', 23, 1); -- cap 1, cutoff late
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'express', 'cod');
    v_res := v_res || jsonb_build_array('FAIL T53a ordered express past the cut-off');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T53a express past its cut-off is refused: ' || sqlerrm);
  end;
  -- capacity: the afternoon slot for a far date (cut-off does not apply) takes one, refuses the second.
  perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, v_later, 'afternoon', 'cod');
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, v_later, 'afternoon', 'cod');
    v_res := v_res || jsonb_build_array('FAIL T53b second order fit a full slot');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T53b a full slot (capacity 1) refuses the second order: ' || sqlerrm);
  end;
  reset role;
  -- staff place a late express order on behalf of the customer (cut-off bypassed)
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.place_order_for((select id from public.restaurants where owner_id = v_rc), jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), 'on behalf', null, 'express', 'cod');
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'order_number') like 'ORD-%' then 'PASS T53c staff place_order_for bypasses the cut-off' else 'FAIL T53c ' || v_json::text end);
  delete from public.slot_config where city_id is null and slot = 'express';   -- reopen for the edit tests below
  reset role;

  -- T54 edit an order
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_od := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  v_json := public.edit_order((v_od ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 15)));
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'total_amount')::numeric = 15 * 19 + 99 then 'PASS T54a customer edits a placed order (10 → 15 tomato at the list price 19), re-totalled' else 'FAIL T54a ' || v_json::text end);
  select quantity into v_num from public.order_items where order_id = (v_od ->> 'id')::uuid and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = 15 then 'PASS T54b the line and its stock reservation are rebuilt' else 'FAIL T54b qty ' || v_num end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_order_status((v_od ->> 'id')::uuid, 'confirmed');
  v_json := public.edit_order((v_od ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 15), jsonb_build_object('product_id', v_p2, 'quantity', 2)));
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'total_amount')::numeric = 15*19 + 2*300 + round(2*300*0.05,2) + 99 then 'PASS T54c staff edit a confirmed order (adds 2 paneer at the fixed list price 300)' else 'FAIL T54c ' || v_json::text end);
  perform public.set_order_status((v_od ->> 'id')::uuid, 'packed');
  begin
    perform public.edit_order((v_od ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)));
    v_res := v_res || jsonb_build_array('FAIL T54d edited a packed order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T54d a packed order can no longer be edited: ' || sqlerrm);
  end;
  reset role;

  -- T55 cancellation with the cut-off rule
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_oe := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  perform public.cancel_order((v_oe ->> 'id')::uuid, 'changed my mind');
  v_res := v_res || jsonb_build_array(case when (select status from public.orders where id = (v_oe ->> 'id')::uuid) = 'cancelled'
    then 'PASS T55a a customer cancels a placed order before the cut-off' else 'FAIL T55a status ' || (select status::text from public.orders where id = (v_oe ->> 'id')::uuid) end);
  v_of := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.slot_config (city_id, slot, cutoff_hour) values (v_city, 'morning', 0);   -- morning now shut for v_city
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.cancel_order((v_of ->> 'id')::uuid, 'too late');
    v_res := v_res || jsonb_build_array('FAIL T55b customer cancelled past the cut-off');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T55b a customer cannot cancel past the cut-off: ' || sqlerrm);
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.cancel_order((v_of ->> 'id')::uuid, 'customer rang');
  v_res := v_res || jsonb_build_array(case when (select status from public.orders where id = (v_of ->> 'id')::uuid) = 'cancelled'
    then 'PASS T55c staff can cancel past the cut-off' else 'FAIL T55c status ' || (select status::text from public.orders where id = (v_of ->> 'id')::uuid) end);
  delete from public.slot_config where city_id = v_city and slot = 'morning';
  reset role;

  -- T56 report an issue → credit note
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_iss := public.report_issue((v_oc ->> 'id')::uuid, 'quality', 'two pieces were bruised');   -- v_oc was delivered in T51
  v_res := v_res || jsonb_build_array(case when (v_iss ->> 'id') is not null then 'PASS T56a a customer reports an issue on a delivered order' else 'FAIL T56a ' || v_iss::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.resolve_issue((v_iss ->> 'id')::uuid, 'goodwill credit', 50, false);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'credit_note') like 'CN-%' and (v_json ->> 'amount')::numeric = 50
    then 'PASS T56b support resolves it and raises credit note ' || (v_json ->> 'credit_note') else 'FAIL T56b ' || v_json::text end);
  begin
    v_iss := public.report_issue((v_oc ->> 'id')::uuid, 'other', 'test');
    perform public.resolve_issue((v_iss ->> 'id')::uuid, 'too much', 999999, false);
    v_res := v_res || jsonb_build_array('FAIL T56c a credit note larger than the order was allowed');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T56c a credit note cannot exceed the order total');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);   -- a different customer
  set local role authenticated;
  select count(*) into v_n from public.credit_notes;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T56d another customer sees none of these credit notes' else 'FAIL T56d sees ' || v_n end);
  reset role;

  -- ===========================================================================
  -- Migration 014: launch control (lite mode)
  -- ===========================================================================
  v_rcid := (select id from public.restaurants where owner_id = v_rc);

  -- T57 the three switches
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.sectors set is_active = false where code = 'restaurant';   -- settings:edit
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
    v_res := v_res || jsonb_build_array('FAIL T57a a customer of a switched-off sector placed an order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T57a a sector that is off takes no orders: ' || sqlerrm);
  end;
  v_json := public.my_order_terms();
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'sector_active')::boolean = false and v_json ->> 'sector_code' = 'restaurant'
    then 'PASS T57b my_order_terms tells the customer app the sector is off' else 'FAIL T57b ' || v_json::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.sectors set is_active = true where code = 'restaurant';
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.company_settings set pricing_mode = 'simple' where id = true;
  get diagnostics v_n = row_count;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T57c a picker cannot flip the pricing mode (settings:edit)' else 'FAIL T57c rows ' || v_n end);
  begin
    perform public.launch_status();
    v_res := v_res || jsonb_build_array('FAIL T57d picker read launch_status');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T57d launch_status needs settings:view');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.launch_status();
  v_res := v_res || jsonb_build_array(case when v_json ->> 'pricing_mode' = 'advanced' and v_json ->> 'stock_mode' = 'counted'
      and jsonb_array_length(v_json -> 'sectors') = (select count(*) from public.sectors)
      and (select (x ->> 'customers')::int from jsonb_array_elements(v_json -> 'sectors') x where x ->> 'code' = 'restaurant') >= 3
    then 'PASS T57e launch_status lists every sector with customer counts and the two modes' else 'FAIL T57e ' || v_json::text end);
  -- Simple stock mode: quantities are ignored and the ledger is never touched.
  update public.company_settings set stock_mode = 'simple' where id = true;
  select qty into v_stockc from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_og := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', v_stockc + 1000)), null, null, 'morning', 'cod');
  reset role;   -- warehouse_stock is staff-only: read the count as the database owner
  select qty into v_num from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when (v_og ->> 'id') is not null and v_num = v_stockc
      and not exists (select 1 from public.stock_movements where order_id = (v_og ->> 'id')::uuid)
      and not (select stock_reserved from public.orders where id = (v_og ->> 'id')::uuid)
    then 'PASS T57f simple stock mode: an order beyond the count is accepted and reserves nothing (stock_reserved = false)' else 'FAIL T57f stock ' || coalesce(v_num::text, 'null') || ' vs ' || coalesce(v_stockc::text, 'null') end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.cancel_order((v_og ->> 'id')::uuid, 'test');
  reset role;
  select qty into v_num from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stockc and not exists (select 1 from public.stock_movements where order_id = (v_og ->> 'id')::uuid)
    then 'PASS T57g cancelling it returns nothing: an order only returns what it took' else 'FAIL T57g stock ' || coalesce(v_num::text, 'null') end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  -- v_oe (T55a) was placed and cancelled in counted mode; v_of likewise. Place one more in counted mode
  -- later (T57j) — here: an order placed in COUNTED mode and cancelled in SIMPLE mode still returns its stock.
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p3, 'quantity', 5)), null, null, 'morning', 'cod');
    v_res := v_res || jsonb_build_array('FAIL T57h an out-of-stock product was ordered in simple mode');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T57h the in-stock flag still rules in simple mode: ' || sqlerrm);
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.company_settings set stock_mode = 'counted' where id = true;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', v_stockc + 1000)), null, null, 'morning', 'cod');
    v_res := v_res || jsonb_build_array('FAIL T57i counted mode accepted an order beyond stock');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T57i back in counted mode the stock check is on again: ' || sqlerrm);
  end;
  -- Flip mid-order: reserve 10 in counted mode, switch to simple, cancel → the 10 come back (the order keeps its mode).
  v_og := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.company_settings set stock_mode = 'simple' where id = true;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.cancel_order((v_og ->> 'id')::uuid, 'flip test');
  reset role;
  select qty into v_num from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  v_res := v_res || jsonb_build_array(case when v_num = v_stockc and (select stock_reserved from public.orders where id = (v_og ->> 'id')::uuid)
      and (select count(*) from public.stock_movements where order_id = (v_og ->> 'id')::uuid) = 2
    then 'PASS T57j an order placed in counted mode and cancelled in simple mode returns its stock (orders.stock_reserved)' else 'FAIL T57j stock ' || coalesce(v_num::text, 'null') || ' vs ' || coalesce(v_stockc::text, 'null') end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.company_settings set stock_mode = 'counted' where id = true;
  reset role;

  -- ===========================================================================
  -- Migration 015: payments & credit
  -- ===========================================================================

  -- T58 receipts and allocation
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*), coalesce(sum(a.amount), 0) into v_n, v_num
  from public.payments p join public.payment_allocations a on a.payment_id = p.id
  where p.restaurant_id = v_rcid and a.order_id = (v_oc ->> 'id')::uuid and p.method = 'cash';
  v_res := v_res || jsonb_build_array(case when v_n = 1 and v_num = 251
    then 'PASS T58a the COD order delivered in T51 got its cash receipt automatically (251)' else 'FAIL T58a ' || v_n || ' receipts, ' || v_num end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_og := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'credit');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_order_status((v_og ->> 'id')::uuid, 'confirmed');
  perform public.set_order_status((v_og ->> 'id')::uuid, 'packed');
  perform public.assign_delivery((v_og ->> 'id')::uuid, v_drv2);
  perform public.set_order_status((v_og ->> 'id')::uuid, 'out_for_delivery');
  perform public.set_order_status((v_og ->> 'id')::uuid, 'delivered');
  select due_date::text || '/' || payment_status::text || '/' || coalesce(delivered_at::text, 'none') into v_txt from public.orders where id = (v_og ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when (select due_date from public.orders where id = (v_og ->> 'id')::uuid) = v_today + 7
      and (select payment_status from public.orders where id = (v_og ->> 'id')::uuid) = 'unpaid'
      and (select delivered_at from public.orders where id = (v_og ->> 'id')::uuid) is not null
    then 'PASS T58b a delivered pay-later order gets a due date (today + 7 credit days) and stays unpaid' else 'FAIL T58b ' || v_txt end);
  v_json := public.customer_receivables(v_rcid);
  select (i ->> 'balance')::numeric into v_num from jsonb_array_elements(v_json -> 'open_items') i where i ->> 'id' = v_og ->> 'id';
  v_res := v_res || jsonb_build_array(case when v_num = 239 and (v_json ->> 'outstanding')::numeric = 239
    then 'PASS T58c the T56 credit note (50) applied itself to the first pay-later invoice: 289 → 239 open' else 'FAIL T58c ' || v_json::text end);
  v_pay := public.record_payment(v_rcid, 239, 'upi', 'UTR0001', v_today, 'GPay');
  select payment_status::text into v_txt from public.orders where id = (v_og ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when (v_pay ->> 'receipt_number') like 'RCT-%' and (v_pay ->> 'unallocated')::numeric = 0 and v_txt = 'paid'
    then 'PASS T58d a UPI receipt of 239 settles the invoice oldest-due-first: order paid, ' || (v_pay ->> 'receipt_number') else 'FAIL T58d ' || v_pay::text || ' ' || v_txt end);
  begin
    perform public.record_payment(v_rcid, 10, 'upi', null);
    v_res := v_res || jsonb_build_array('FAIL T58e a UPI receipt without a reference was accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T58e UPI / bank / cheque receipts need a reference');
  end;
  perform public.void_payment((v_pay ->> 'id')::uuid, 'typed the wrong customer');
  select payment_status::text into v_txt from public.orders where id = (v_og ->> 'id')::uuid;
  v_json := public.customer_receivables(v_rcid);
  v_res := v_res || jsonb_build_array(case when v_txt = 'unpaid' and (v_json ->> 'outstanding')::numeric = 239
    then 'PASS T58f voiding the receipt reopens the invoice (nothing deleted)' else 'FAIL T58f ' || v_txt || ' ' || v_json::text end);
  v_pay := public.record_payment(v_rcid, 300, 'cash', null, v_today, null,
                                 jsonb_build_array(jsonb_build_object('order_id', v_og ->> 'id', 'amount', 239)));
  select payment_status::text into v_txt from public.orders where id = (v_og ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'paid' and (v_pay ->> 'unallocated')::numeric = 61
    then 'PASS T58g a receipt allocated by hand: 239 to the invoice, 61 left on account' else 'FAIL T58g ' || v_txt || ' ' || v_pay::text end);
  begin
    perform public.allocate_payment((v_pay ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('order_id', v_og ->> 'id', 'amount', 1)));
    v_res := v_res || jsonb_build_array('FAIL T58h allocated more than the invoice balance');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T58h cannot allocate past an invoice balance: ' || sqlerrm);
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.void_payment((v_pay ->> 'id')::uuid, 'x');
    v_res := v_res || jsonb_build_array('FAIL T58i picker voided a receipt');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T58i voiding needs payments:approve');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.customer_statement(v_rcid, v_today - 30, v_today);
  select count(*) into v_n from public.payments;   -- RLS: only own receipts
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'closing_balance')::numeric = -61 and jsonb_array_length(v_json -> 'lines') >= 5
      and v_n = (select count(*) from public.payments where restaurant_id = v_rcid)
    then 'PASS T58j the customer reads their own statement (closing −61 = 61 on account) and sees only their own receipts' else 'FAIL T58j ' || v_json::text || ' receipts ' || v_n end);
  begin
    perform public.customer_receivables((select id from public.restaurants where owner_id = v_ra));
    v_res := v_res || jsonb_build_array('FAIL T58k a customer read another customer''s receivables');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T58k a customer cannot read another customer''s receivables');
  end;
  begin
    perform public.receivables_summary();
    v_res := v_res || jsonb_build_array('FAIL T58l a customer read the receivables report');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T58l receivables_summary needs payments:view');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  -- Restaurant A's COD order v_o1 was delivered from the Orders screen (set_order_status, T14): at delivery it
  -- became cash in the driver's hand and paid, with its own receipt; the 1293 advance from T12l is still on account.
  select count(*) into v_n from public.receivables_summary() r where r ->> 'restaurant_id' = (select id::text from public.restaurants where owner_id = v_ra) and (r ->> 'unapplied_credit')::numeric = 1293;
  select payment_status::text into v_txt from public.orders where id = (v_o1 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_n = 1 and v_txt = 'paid'
      and exists (select 1 from public.driver_cash where order_id = (v_o1 ->> 'id')::uuid and driver_id = v_del)
      and exists (select 1 from public.payments p join public.payment_allocations a on a.payment_id = p.id where a.order_id = (v_o1 ->> 'id')::uuid and p.method = 'cash' and p.received_by = v_del)
    then 'PASS T58m a COD order delivered from the Orders screen is cash in the driver''s hand: paid, driver cash, receipt; the advance stays on account' else 'FAIL T58m rows ' || v_n || ' ' || v_txt end);
  -- No cash was in fact collected: void the cash receipt, then apply the advance by hand.
  perform public.void_payment((select p.id from public.payments p join public.payment_allocations a on a.payment_id = p.id where a.order_id = (v_o1 ->> 'id')::uuid and p.method = 'cash'), 'driver collected nothing: prepaid');
  v_json := public.allocate_payment((select id from public.payments where restaurant_id = (select id from public.restaurants where owner_id = v_ra) and method = 'cash' and voided_at is null and note like 'advance%' limit 1),
                                    jsonb_build_array(jsonb_build_object('order_id', v_o1 ->> 'id', 'amount', 1293)));
  select payment_status::text into v_txt from public.orders where id = (v_o1 ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'paid' and (v_json ->> 'unallocated')::numeric = 0
    then 'PASS T58n void the uncollected cash receipt, apply the advance by hand: order paid, nothing on account' else 'FAIL T58n ' || v_txt || ' ' || v_json::text end);
  v_stats := public.admin_dashboard_stats();
  v_res := v_res || jsonb_build_array(case when (v_stats ? 'receivables_open') and (v_stats ? 'receivables_overdue')
    then 'PASS T58o the dashboard carries open and overdue receivables' else 'FAIL T58o ' || v_stats::text end);
  reset role;

  -- T59 credit limit and overdue block
  update public.restaurants set credit_limit = 100 where id = v_rcid;   -- as postgres: the Customers screen does this with customers:edit
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'credit');
    v_res := v_res || jsonb_build_array('FAIL T59a a pay-later order above the credit limit was accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T59a a pay-later order above the credit limit is refused: ' || sqlerrm);
  end;
  v_json := public.my_order_terms();
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'credit_limit')::numeric = 100 and (v_json ->> 'credit_available')::numeric = 161 and v_json ->> 'credit_blocked_reason' is null
    then 'PASS T59b my_order_terms shows the limit (100) and what is available (161: the 61 on account counts)' else 'FAIL T59b ' || v_json::text end);
  v_oh := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  v_res := v_res || jsonb_build_array(case when (v_oh ->> 'id') is not null then 'PASS T59c cash on delivery is still open to them' else 'FAIL T59c' end);
  perform public.cancel_order((v_oh ->> 'id')::uuid, 'test');
  reset role;
  update public.restaurants set credit_limit = null where id = v_rcid;
  -- Make the paid-by-hand invoice overdue and open again: void its receipt, back-date the due date.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.void_payment((v_pay ->> 'id')::uuid, 'bounced');
  reset role;
  update public.orders set due_date = v_today - 1 where id = (v_og ->> 'id')::uuid;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.my_order_terms();
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'credit');
    v_res := v_res || jsonb_build_array('FAIL T59d a customer with an overdue invoice ordered on credit');
  exception when others then
    v_res := v_res || jsonb_build_array(case when (v_json ->> 'overdue')::numeric = 239 and v_json ->> 'credit_blocked_reason' like 'You have overdue invoices%'
      then 'PASS T59d an overdue invoice (239) blocks pay-later orders and the cart is told why' else 'FAIL T59d ' || v_json::text end);
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.sectors set block_credit_when_overdue = false where code = 'restaurant';
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_oh := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'credit');
  v_res := v_res || jsonb_build_array(case when (v_oh ->> 'id') is not null then 'PASS T59e with the sector''s overdue block off, the order goes through' else 'FAIL T59e' end);
  perform public.cancel_order((v_oh ->> 'id')::uuid, 'test');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.sectors set block_credit_when_overdue = true where code = 'restaurant';
  select count(*) into v_n from public.receivables_summary() r where r ->> 'restaurant_id' = v_rcid::text and (r ->> 'd1_30')::numeric = 239 and (r ->> 'overdue')::numeric = 239;
  v_res := v_res || jsonb_build_array(case when v_n = 1 then 'PASS T59f the ageing report puts the 239 in the 1–30 days bucket' else 'FAIL T59f rows ' || v_n end);
  reset role;

  -- T60 debit notes and online receipts (webhook path)
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.raise_debit_note(v_rcid, 40, 'crate not returned', (v_og ->> 'id')::uuid, null);
  v_bal := public.customer_receivables(v_rcid);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'debit_note_number') like 'DN-%' and (v_bal ->> 'outstanding')::numeric = 279
    then 'PASS T60a a debit note of 40 is an open item: outstanding 239 + 40 = 279' else 'FAIL T60a ' || v_bal::text end);
  reset role;
  set local role service_role;
  v_json := public.record_online_payment(v_rcid, 279, 'razorpay', 'pay_TEST001', v_today, 'webhook');
  v_pay  := public.record_online_payment(v_rcid, 279, 'razorpay', 'pay_TEST001', v_today, 'webhook retry');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_bal := public.customer_receivables(v_rcid);
  select count(*) into v_n from public.payments where gateway_ref = 'pay_TEST001';
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'duplicate')::boolean = false and (v_pay ->> 'duplicate')::boolean = true and v_n = 1
      and (v_bal ->> 'outstanding')::numeric = 0 and (select payment_status from public.orders where id = (v_og ->> 'id')::uuid) = 'paid'
    then 'PASS T60b an online receipt settles the invoice and the debit note; a webhook retry is ignored' else 'FAIL T60b ' || v_json::text || ' ' || v_pay::text || ' ' || v_bal::text end);
  begin
    perform public.record_online_payment(v_rcid, 1, 'razorpay', 'pay_TEST002');
    v_res := v_res || jsonb_build_array('FAIL T60c a signed-in admin called the webhook-only function');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T60c record_online_payment is service-role only');
  end;
  reset role;

  -- T61 customer logins (migration 016): staff see confirmation state in scope; customers / pickers do not
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*), count(*) filter (where not email_confirmed) into v_n, v_num from public.admin_customer_logins();
  v_res := v_res || jsonb_build_array(case when v_n >= 4 and v_num >= 0
    then 'PASS T61a admin_customer_logins lists every customer with email + confirmed flag (' || v_n || ' rows)' else 'FAIL T61a ' || v_n end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.admin_customer_logins();
    v_res := v_res || jsonb_build_array('FAIL T61b picker read customer logins');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T61b admin_customer_logins needs customers:view');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.admin_customer_logins();
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T61c a manager of another city sees no customer logins (scope)' else 'FAIL T61c sees ' || v_n end);
  reset role;

  -- T62 customer edit / cancel window (migration 017)
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.sectors set customer_edit_window_minutes = 15 where code = 'restaurant';
  update public.sectors set customer_edit_window_minutes = 0  where code = 'defence';
  reset role;
  -- v_rc is a restaurant-sector customer. Place a fresh order; backdate it to simulate the window passing.
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_og := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  perform public.edit_order((v_og ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 12)));
  v_res := v_res || jsonb_build_array(case when (select quantity from public.order_items where order_id = (v_og ->> 'id')::uuid) = 12
    then 'PASS T62a a customer edits their own placed order inside the 15-minute window' else 'FAIL T62a' end);
  reset role;
  update public.orders set created_at = created_at - interval '20 minutes' where id = (v_og ->> 'id')::uuid;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.edit_order((v_og ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 8)));
    v_res := v_res || jsonb_build_array('FAIL T62b edited past the window');
  exception when others then
    v_res := v_res || jsonb_build_array(case when sqlerrm like '%15-minute window%passed%' then 'PASS T62b past the window the customer cannot edit: ' || sqlerrm else 'FAIL T62b ' || sqlerrm end);
  end;
  begin
    perform public.cancel_order((v_og ->> 'id')::uuid, 'too late');
    v_res := v_res || jsonb_build_array('FAIL T62c cancelled past the window');
  exception when others then
    v_res := v_res || jsonb_build_array(case when sqlerrm like '%15-minute window%passed%' then 'PASS T62c past the window the customer cannot cancel' else 'FAIL T62c ' || sqlerrm end);
  end;
  reset role;
  -- Staff still can:
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.edit_order((v_og ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 7)));
  v_res := v_res || jsonb_build_array(case when (select quantity from public.order_items where order_id = (v_og ->> 'id')::uuid) = 7
    then 'PASS T62d staff can still edit the order past the window' else 'FAIL T62d' end);
  -- window 0 = no self-edit. Give v_rc a defence sector-code via a fresh order on a defence customer? Simpler:
  -- flip the restaurant sector to 0 for one assertion.
  update public.sectors set customer_edit_window_minutes = 0 where code = 'restaurant';
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_oh := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  begin
    perform public.edit_order((v_oh ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 11)));
    v_res := v_res || jsonb_build_array('FAIL T62e window 0 allowed self-edit');
  exception when others then
    v_res := v_res || jsonb_build_array(case when sqlerrm like '%through our team%' then 'PASS T62e window 0: self-edit refused with "call us"' else 'FAIL T62e ' || sqlerrm end);
  end;
  v_json := public.my_order_terms();
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'customer_edit_window_minutes')::int = 0
    then 'PASS T62f my_order_terms carries the window to the customer app' else 'FAIL T62f ' || v_json::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.sectors set customer_edit_window_minutes = 15 where code = 'restaurant';
  reset role;

  -- T63 notifications & support (migration 018)
  -- v_rc placed orders above; the sector-default settings queue an SMS per status change (phone 9000000009).
  select count(*) into v_n from public.notifications where restaurant_id = v_rcid and event = 'order_placed' and channel = 'sms' and to_address = '919000000009';
  v_res := v_res || jsonb_build_array(case when v_n >= 1 then 'PASS T63a placing an order queues an SMS to the customer (' || v_n || ' queued)' else 'FAIL T63a ' || v_n end);
  select count(*) into v_n from public.notifications where restaurant_id = v_rcid and event = 'order_delivered';
  v_res := v_res || jsonb_build_array(case when v_n >= 1 then 'PASS T63b delivery queues an order_delivered message' else 'FAIL T63b ' || v_n end);
  select count(*) into v_n from public.notifications where restaurant_id = v_rcid and event = 'receipt_recorded';
  v_res := v_res || jsonb_build_array(case when v_n >= 1 then 'PASS T63c a receipt queues a receipt_recorded message' else 'FAIL T63c ' || v_n end);
  -- Payment reminders: v_og (credit, delivered) is paid by now; make a fresh overdue one.
  reset role;
  update public.sectors set customer_edit_window_minutes = 15 where code = 'restaurant';
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_oh := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'credit');
  reset role;
  update public.orders set status = 'delivered', delivered_at = now() - interval '10 days', due_date = v_today - 3 where id = (v_oh ->> 'id')::uuid;
  set local role service_role;
  v_n := public.queue_payment_reminders();
  v_num := public.queue_payment_reminders();   -- second run the same day: deduped
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n >= 1 and v_num = 0
      and exists (select 1 from public.notifications where order_id = (v_oh ->> 'id')::uuid and event = 'payment_overdue' and dedupe_key = 'payment_overdue:' || (v_oh ->> 'id'))
    then 'PASS T63d queue_payment_reminders queues an overdue reminder once (second run deduped)' else 'FAIL T63d ' || v_n || '/' || v_num end);
  set local role service_role;
  select count(*) into v_n from public.claim_notifications(5);
  v_json := (select to_jsonb(x) from (select status, attempts from public.notifications where status = 'sending' limit 1) x);
  perform public.mark_notification((select id from public.notifications where status = 'sending' limit 1), 'sent', 'httpsms', 'msg_1');
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n = 5 and (v_json ->> 'attempts')::int = 1
      and (select count(*) from public.notifications where status = 'sent' and provider = 'httpsms') = 1
    then 'PASS T63e the sender claims a batch (status sending, attempts 1) and marks one sent' else 'FAIL T63e ' || v_n || ' ' || coalesce(v_json::text, 'null') end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.claim_notifications(1);
    v_res := v_res || jsonb_build_array('FAIL T63f picker claimed notifications');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T63f claim_notifications is service-role only');
  end;
  reset role;
  -- Tickets
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.open_ticket('Wrong grade of tomato', 'The tomatoes were grade B, we ordered A', (v_oh ->> 'id')::uuid);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'ticket_number') like 'TKT-%' then 'PASS T63g a customer opens a ticket ' || (v_json ->> 'ticket_number') else 'FAIL T63g ' || v_json::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.reply_ticket((v_json ->> 'id')::uuid, 'Sorry about that — a credit note is on its way.');
  select status || '/' || coalesce(assigned_to::text, 'none') into v_txt from public.support_tickets where id = (v_json ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'waiting_customer/' || v_admin::text
      and exists (select 1 from public.notifications where ticket_id = (v_json ->> 'id')::uuid and event = 'ticket_reply')
    then 'PASS T63h a staff reply sets waiting_customer, assigns the replier and notifies the customer' else 'FAIL T63h ' || v_txt end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);   -- another customer
  set local role authenticated;
  select count(*) into v_n from public.support_tickets where id = (v_json ->> 'id')::uuid;
  begin
    perform public.reply_ticket((v_json ->> 'id')::uuid, 'me too');
    v_res := v_res || jsonb_build_array('FAIL T63i another customer replied on the ticket');
  exception when others then
    v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T63i another customer neither sees nor can reply on the ticket' else 'FAIL T63i sees ' || v_n end);
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_ticket((v_json ->> 'id')::uuid, 'closed');
  begin
    perform public.set_ticket((v_json ->> 'id')::uuid, 'open', v_admin);
    v_res := v_res || jsonb_build_array('FAIL T63j customer reassigned a ticket');
  exception when others then
    v_res := v_res || jsonb_build_array(case when (select status from public.support_tickets where id = (v_json ->> 'id')::uuid) = 'closed'
      then 'PASS T63j the customer may close their own ticket but not reopen or assign it' else 'FAIL T63j' end);
  end;
  reset role;
  -- Help centre: the public reads 'public' articles only; settings:edit writes.
  set local role anon;
  select count(*), count(*) filter (where audience <> 'public') into v_n, v_num from public.help_articles;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n >= 5 and v_num = 0 then 'PASS T63k the website reads the public help articles only (' || v_n || ')' else 'FAIL T63k ' || v_n || '/' || v_num end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.help_articles set title = 'x' where slug = 'who-can-order';
  get diagnostics v_n = row_count;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T63l a picker cannot edit help articles (settings:edit)' else 'FAIL T63l rows ' || v_n end);
  reset role;
  -- Map pin
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.update_my_location(17.6868, 83.2185);
  v_res := v_res || jsonb_build_array(case when (select lat::text || ',' || lng::text from public.restaurants where id = v_rcid) = '17.686800,83.218500'
    then 'PASS T63m the customer drops their own map pin' else 'FAIL T63m' end);
  begin
    perform public.update_my_location(95, 83);
    v_res := v_res || jsonb_build_array('FAIL T63n an impossible latitude was accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T63n an impossible location is refused');
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when public.render_template('Hi {customer}, {order} {nope}', '{"customer":"A","order":"ORD-1"}'::jsonb) = 'Hi A, ORD-1 {nope}'
    then 'PASS T63o render_template fills known placeholders and leaves unknown ones visible' else 'FAIL T63o' end);

  -- T64 reports & dashboard (migration 019)
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.sales_report(v_today - 30, v_today + 7, 'day');
  v_res := v_res || jsonb_build_array(case when jsonb_array_length(v_json) >= 1 and (v_json -> 0) ? 'total' and (v_json -> 0) ? 'cancelled'
    then 'PASS T64a sales_report by day returns rows with totals and a cancelled count' else 'FAIL T64a ' || v_json::text end);
  v_json := public.sales_report(v_today - 30, v_today + 7, 'product');
  v_res := v_res || jsonb_build_array(case when jsonb_array_length(v_json) >= 1 and (v_json -> 0 ->> 'quantity') is not null
    then 'PASS T64b sales_report by product carries quantities' else 'FAIL T64b ' || v_json::text end);
  v_json := public.sales_report(v_today - 30, v_today + 7, 'sector');
  select sum((x ->> 'total')::numeric) into v_num from jsonb_array_elements(v_json) x;
  select coalesce(sum(total_amount), 0) into v_stockc from public.orders where status <> 'cancelled' and created_at >= (v_today - 30)::timestamp at time zone 'Asia/Kolkata';
  v_res := v_res || jsonb_build_array(case when v_num = v_stockc then 'PASS T64c sector totals add up to the non-cancelled order total (' || v_num || ')' else 'FAIL T64c ' || v_num || ' vs ' || v_stockc end);
  begin
    perform public.sales_report(v_today, v_today - 1, 'day');
    v_res := v_res || jsonb_build_array('FAIL T64d reversed dates accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T64d sales_report refuses a reversed range');
  end;
  v_json := public.receivables_trend(4);
  v_res := v_res || jsonb_build_array(case when jsonb_array_length(v_json) = 4 and (v_json -> 3) ? 'open' and (v_json -> 3) ? 'overdue' and (v_json -> 3 ->> 'open')::numeric >= (v_json -> 3 ->> 'overdue')::numeric
    then 'PASS T64e receivables_trend returns one row per week, open ≥ overdue' else 'FAIL T64e ' || v_json::text end);
  v_stats := public.admin_dashboard_stats(v_city2);
  v_json := public.admin_dashboard_stats(null);
  v_res := v_res || jsonb_build_array(case when (v_stats ->> 'orders_today')::int <= (v_json ->> 'orders_today')::int and jsonb_array_length(v_json -> 'daily_14d') = 14 and (v_json ->> 'open_tickets') is not null
    then 'PASS T64f the dashboard narrows to a city and carries 14 days + open tickets' else 'FAIL T64f ' || v_stats::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);   -- city manager of city2
  set local role authenticated;
  v_json := public.sales_report(v_today - 30, v_today + 7, 'city');
  v_res := v_res || jsonb_build_array(case when not exists (select 1 from jsonb_array_elements(v_json) x where x ->> 'key' = v_city::text)
    then 'PASS T64g a city manager''s report never shows the other city' else 'FAIL T64g ' || v_json::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.sales_report(v_today - 7, v_today, 'day');
    v_res := v_res || jsonb_build_array('FAIL T64h picker read the sales report');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T64h a picker (no reports:view) cannot run reports');
  end;
  reset role;
  -- Customer documents
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_customer_document(null, 'fssai', v_rcid::text || '/fssai.pdf');
  v_res := v_res || jsonb_build_array(case when (select fssai_doc_path from public.restaurants where id = v_rcid) = v_rcid::text || '/fssai.pdf'
    then 'PASS T64i the customer records their own FSSAI document' else 'FAIL T64i' end);
  begin
    perform public.set_customer_document(null, 'gst', 'somewhere-else/gst.pdf');
    v_res := v_res || jsonb_build_array('FAIL T64j a path outside the customer folder was accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T64j a document path outside the customer''s folder is refused');
  end;
  insert into storage.objects (bucket_id, name, owner) values ('customer-documents', v_rcid::text || '/fssai.pdf', v_rc);
  begin
    insert into storage.objects (bucket_id, name, owner) values ('customer-documents', gen_random_uuid()::text || '/fssai.pdf', v_rc);
    v_res := v_res || jsonb_build_array('FAIL T64k customer uploaded into another folder');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T64k the customer can upload into their own folder only');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);   -- another customer
  set local role authenticated;
  select count(*) into v_n from storage.objects where bucket_id = 'customer-documents' and name like v_rcid::text || '/%';
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_num from storage.objects where bucket_id = 'customer-documents' and name like v_rcid::text || '/%';
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n = 0 and v_num = 1 then 'PASS T64l another customer cannot see the document; staff with customers:view can' else 'FAIL T64l ' || v_n || '/' || v_num end);
  -- Content pages
  set local role anon;
  select count(*), count(*) filter (where not is_published) into v_n, v_num from public.content_pages;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n >= 4 and v_num = 0 then 'PASS T64m the website reads the published content pages only (' || v_n || ')' else 'FAIL T64m ' || v_n end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  update public.content_pages set title = 'x' where slug = 'about';
  get diagnostics v_n = row_count;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T64n a picker cannot edit content pages (settings:edit)' else 'FAIL T64n rows ' || v_n end);
  set local role anon;
  v_json := public.support_channels();
  reset role;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'seo_title') is not null and (v_json ->> 'name') is not null then 'PASS T64o support_channels() carries the SEO title for the home page' else 'FAIL T64o ' || v_json::text end);

  -- T65 customer organisation (migration 020)
  -- Every account got a primary outlet mirroring its address; editing the account moves the outlet and back.
  select count(*) into v_n from public.outlets p join public.restaurants r on r.id = p.restaurant_id and p.is_primary
   where p.address = r.address and p.pincode is not distinct from r.pincode and p.warehouse_id is not distinct from r.warehouse_id;
  select count(*) into v_num from public.restaurants;
  v_res := v_res || jsonb_build_array(case when v_n = v_num and v_n > 0 then 'PASS T65a every account has one primary outlet mirroring its address (' || v_n || ')' else 'FAIL T65a ' || v_n || '/' || v_num end);
  update public.restaurants set address = '9 Dock Rd, Gate 2' where id = v_rcid;
  update public.outlets set phone = '9000000010' where restaurant_id = v_rcid and is_primary;
  v_res := v_res || jsonb_build_array(case when (select address || '|' || phone from public.outlets where restaurant_id = v_rcid and is_primary) = '9 Dock Rd, Gate 2|9000000010'
      and (select phone from public.restaurants where id = v_rcid) = '9000000010'
    then 'PASS T65b account ↔ primary outlet stay in sync both ways' else 'FAIL T65b' end);
  -- Members: a sign-up that names an account in its own metadata is NOT attached (026: anyone can send that);
  -- the customer-users Edge Function writes the member rows with the service role.
  insert into auth.users (id, aud, role, email, email_confirmed_at, raw_user_meta_data, created_at, updated_at) values
    (v_mgr,  'authenticated', 'authenticated', 'mgr@test.local',  now(), jsonb_build_object('full_name', 'Mess Manager', 'customer_user_of', v_rcid, 'customer_role', 'outlet_manager'), now(), now()),
    (v_appr, 'authenticated', 'authenticated', 'appr@test.local', now(), jsonb_build_object('full_name', 'Approving Officer', 'customer_user_of', v_rcid, 'customer_role', 'approver'), now(), now());
  v_res := v_res || jsonb_build_array(case when (select count(*) from public.customer_users where restaurant_id = v_rcid) = 1
      and not exists (select 1 from public.customer_users where user_id in (v_mgr, v_appr))
    then 'PASS T68a a sign-up cannot join a customer account by naming it in its metadata' else 'FAIL T68a metadata attached a member' end);
  insert into public.customer_users (user_id, restaurant_id, role) values (v_mgr, v_rcid, 'outlet_manager'), (v_appr, v_rcid, 'approver');
  v_res := v_res || jsonb_build_array(case when (select count(*) from public.customer_users where restaurant_id = v_rcid) = 3
      and (select count(*) from public.restaurants where owner_id in (v_mgr, v_appr)) = 0
    then 'PASS T65c invited members join the account (owner + manager + approver), no new account is created' else 'FAIL T65c' end);
  -- The owner adds a second outlet in another pin code; a manager scoped to it sees only its orders.
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_out2 := public.save_outlet(null, null, 'Officers Mess', 'Mess Road, Cantonment', '9000000011', v_city, '530001', 17.7, 83.3, 'evening');
  v_res := v_res || jsonb_build_array(case when (select warehouse_id from public.outlets where id = v_out2) = v_wh
      and (select jsonb_array_length(public.my_order_terms() -> 'outlets')) = 2 and (public.my_order_terms() ->> 'customer_role') = 'owner'
    then 'PASS T65d the owner adds an outlet; the warehouse follows its pin code; my_order_terms lists both' else 'FAIL T65d' end);
  perform public.set_customer_user(v_mgr, 'outlet_manager', v_out2);
  reset role;
  -- The manager (outlet 2) orders for their outlet: the order carries the outlet, its address and is held for approval (defence sector).
  update public.restaurants set sector_code = 'defence', needs_order_approval = null where id = v_rcid;
  update public.sectors set needs_order_approval = true, needs_po_reference = false, is_active = true where code = 'defence';
  perform set_config('request.jwt.claims', json_build_object('sub', v_mgr, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := v_res || jsonb_build_array(case when (select public.my_restaurant_id()) = v_rcid and (select public.my_customer_role()) = 'outlet_manager' and (select public.my_outlet_id()) = v_out2
      and (public.my_order_terms() ->> 'orders_held_for_me')::boolean and jsonb_array_length(public.my_order_terms() -> 'outlets') = 1
    then 'PASS T65e a member resolves to the account with their role and outlet scope' else 'FAIL T65e ' || coalesce((select public.my_customer_role()), 'null') end);
  v_oi := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), 'for the mess', null, 'evening', 'cod');
  v_res := v_res || jsonb_build_array(case when (v_oi ->> 'approval_status') = 'pending' and (v_oi ->> 'outlet_id')::uuid = v_out2
      and (select delivery_address || '|' || approval_status from public.orders where id = (v_oi ->> 'id')::uuid) = 'Mess Road, Cantonment|pending'
    then 'PASS T65f an outlet manager''s order carries the outlet address and is held for approval' else 'FAIL T65f ' || v_oi::text end);
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod', null,
                               (select id from public.outlets where restaurant_id = v_rcid and is_primary));
    v_res := v_res || jsonb_build_array('FAIL T65g manager ordered for another outlet');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T65g an outlet manager cannot order for another outlet');
  end;
  select count(*) into v_n from public.orders where restaurant_id = v_rcid;
  select count(*) into v_num from public.orders where restaurant_id = v_rcid and outlet_id = v_out2;
  v_res := v_res || jsonb_build_array(case when v_n = v_num and v_n >= 1 then 'PASS T65h the manager sees only their outlet''s orders (' || v_n || ')' else 'FAIL T65h ' || v_n || '/' || v_num end);
  begin
    perform public.approve_order((v_oi ->> 'id')::uuid, true);
    v_res := v_res || jsonb_build_array('FAIL T65i the manager approved their own order');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T65i an outlet manager cannot approve');
  end;
  reset role;
  -- The kitchen cannot confirm a held order.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.set_order_status((v_oi ->> 'id')::uuid, 'confirmed');
    v_res := v_res || jsonb_build_array('FAIL T65j staff confirmed a held order');
  exception when others then
    v_res := v_res || jsonb_build_array(case when sqlerrm like '%waiting for the customer%' then 'PASS T65j staff cannot confirm an order still awaiting approval' else 'FAIL T65j ' || sqlerrm end);
  end;
  reset role;
  -- The approver sees every outlet, approves one order and rejects another (stock returns).
  perform set_config('request.jwt.claims', json_build_object('sub', v_appr, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_oj := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod', null, v_out2);
  v_res := v_res || jsonb_build_array(case when (v_oj ->> 'approval_status') = 'not_required' and (select count(*) from public.orders where restaurant_id = v_rcid) > v_num
    then 'PASS T65k an approver''s own order is not held and they see every outlet' else 'FAIL T65k ' || v_oj::text end);
  perform public.approve_order((v_oi ->> 'id')::uuid, true, 'ok');
  v_res := v_res || jsonb_build_array(case when (select approval_status || '/' || status from public.orders where id = (v_oi ->> 'id')::uuid) = 'approved/placed'
      and (select approved_by from public.orders where id = (v_oi ->> 'id')::uuid) = v_appr
    then 'PASS T65l the approver approves; the order stays placed for the kitchen' else 'FAIL T65l' end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_order_status((v_oi ->> 'id')::uuid, 'confirmed');
  v_res := v_res || jsonb_build_array(case when (select status from public.orders where id = (v_oi ->> 'id')::uuid) = 'confirmed' then 'PASS T65m once approved, staff confirm it' else 'FAIL T65m' end);
  reset role;
  -- A rejected order: place as the manager, reject as the owner → cancelled, stock back.
  perform set_config('request.jwt.claims', json_build_object('sub', v_mgr, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_oj := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  reset role;
  select qty into v_stockc from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.approve_order((v_oj ->> 'id')::uuid, false, 'wrong quantity');
  reset role;
  v_res := v_res || jsonb_build_array(case when (select approval_status || '/' || status from public.orders where id = (v_oj ->> 'id')::uuid) = 'rejected/cancelled'
      and (select qty from public.warehouse_stock where warehouse_id = v_wh and product_id = v_p1) = v_stockc + 10
    then 'PASS T65n the owner rejects: the order is cancelled and its stock returns' else 'FAIL T65n' end);
  -- Another customer cannot see this account's outlets or members; staff in scope can.
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.outlets where restaurant_id = v_rcid;
  select count(*) into v_num from public.customer_users where restaurant_id = v_rcid;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := v_res || jsonb_build_array(case when v_n = 0 and v_num = 0 and (select count(*) from public.customer_users_of(v_rcid)) = 3
    then 'PASS T65o another customer sees no outlets or members of the account; staff list its members' else 'FAIL T65o ' || v_n || '/' || v_num end);
  reset role;
  update public.sectors set needs_po_reference = true where code = 'defence';   -- restore for anything after

  -- T66 ordering + (migration 021)
  reset role;
  update public.sectors set needs_order_approval = false where code = 'defence';
  update public.restaurants set sector_code = 'restaurant' where id = v_rcid;
  -- Coupons: settings:edit creates; a picker cannot; the customer previews and the order applies it once.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.coupons (code, kind, value, min_order_value, max_discount, once_per_customer) values ('WELCOME10', 'percent', 10, 100, 50, true) returning id into v_coupon;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    insert into public.coupons (code, kind, value) values ('HACK', 'amount', 500);
    v_res := v_res || jsonb_build_array('FAIL T66a picker created a coupon');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T66a a picker cannot create coupons (settings:edit)');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.validate_coupon('welcome10', 320);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'valid')::boolean and (v_json ->> 'discount')::numeric = 32 and (v_json ->> 'code') = 'WELCOME10'
    then 'PASS T66b validate_coupon previews 10 % of the subtotal (case-insensitive code)' else 'FAIL T66b ' || v_json::text end);
  v_json := public.validate_coupon('WELCOME10', 50);
  v_res := v_res || jsonb_build_array(case when not (v_json ->> 'valid')::boolean and (v_json ->> 'reason') like 'This code needs an order%' then 'PASS T66c below the coupon''s minimum the preview says why' else 'FAIL T66c ' || v_json::text end);
  v_ok := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod', null, null, 'WELCOME10');
  v_res := v_res || jsonb_build_array(case when (v_ok ->> 'discount_amount')::numeric > 0
      and (select total_amount = subtotal + tax_amount + delivery_fee - discount_amount and coupon_code = 'WELCOME10' from public.orders where id = (v_ok ->> 'id')::uuid)
      and (select count(*) from public.coupon_redemptions where order_id = (v_ok ->> 'id')::uuid) = 1
    then 'PASS T66d place_order applies the coupon: total = subtotal + GST + fee − discount, redemption recorded' else 'FAIL T66d ' || v_ok::text end);
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod', null, null, 'WELCOME10');
    v_res := v_res || jsonb_build_array('FAIL T66e once-per-customer coupon used twice');
  exception when others then
    v_res := v_res || jsonb_build_array(case when sqlerrm like '%already used%' then 'PASS T66e a once-per-customer coupon is refused the second time (and the order rolls back)' else 'FAIL T66e ' || sqlerrm end);
  end;
  -- Editing keeps the discount (re-checked on the new subtotal).
  v_json := public.edit_order((v_ok ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 20)));
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'discount_amount')::numeric = (select discount_amount from public.orders where id = (v_ok ->> 'id')::uuid)
      and (v_json ->> 'discount_amount')::numeric > 0 and (select coupon_code from public.orders where id = (v_ok ->> 'id')::uuid) = 'WELCOME10'
    then 'PASS T66f editing an order keeps its coupon (discount recomputed, capped)' else 'FAIL T66f ' || v_json::text end);
  -- Standing orders: saved by the customer, placed by the daily run for tomorrow's weekday, idempotent.
  v_so := public.save_standing_order(null, 'Daily veg', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), array[0,1,2,3,4,5,6], 'morning', 'cod');
  v_res := v_res || jsonb_build_array(case when v_so is not null and (select is_active and outlet_id is not null from public.standing_orders where id = v_so) then 'PASS T66g the customer saves a standing order for every weekday' else 'FAIL T66g' end);
  begin
    perform public.save_standing_order(null, 'Bad', jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), array[1], 'express');
    v_res := v_res || jsonb_build_array('FAIL T66h express standing order accepted');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T66h a standing order cannot use the express slot');
  end;
  reset role;
  set local role service_role;
  v_json := public.run_standing_orders();
  v_stats := public.run_standing_orders();
  reset role;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'placed')::int >= 1 and (v_stats ->> 'placed')::int = 0
      and (select status = 'placed' and delivery_date = v_today + 1 and placed_by = v_rc from public.orders where id = (select last_order_id from public.standing_orders where id = v_so))
    then 'PASS T66i run_standing_orders places tomorrow''s order once as the creator (second run does nothing)' else 'FAIL T66i ' || v_json::text || ' ' || v_stats::text end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.run_standing_orders();
    v_res := v_res || jsonb_build_array('FAIL T66j picker ran standing orders');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T66j run_standing_orders is service-role only');
  end;
  reset role;
  -- Quotes: staff price a basket; the customer sees it only once sent, accepts at the quoted price.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_quote := public.save_quote(null, v_rcid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10, 'unit_price', 1)), v_today + 7, 'special rate');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.quotes where id = (v_quote ->> 'id')::uuid;
  begin
    perform public.accept_quote((v_quote ->> 'id')::uuid);
    v_res := v_res || jsonb_build_array('FAIL T66k draft quote accepted');
  exception when others then
    v_res := v_res || jsonb_build_array(case when v_n = 0 then 'PASS T66k a draft quote is invisible to the customer and cannot be accepted' else 'FAIL T66k sees ' || v_n end);
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_quote_status((v_quote ->> 'id')::uuid, 'sent');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_ol := public.accept_quote((v_quote ->> 'id')::uuid, null, 'morning', 'cod');
  v_res := v_res || jsonb_build_array(case when (select unit_price from public.order_items where order_id = (v_ol ->> 'id')::uuid and product_id = v_p1) = 1
      and (select subtotal from public.orders where id = (v_ol ->> 'id')::uuid) = 10
      and (select status || '/' || accepted_order_id::text from public.quotes where id = (v_quote ->> 'id')::uuid) = 'accepted/' || (v_ol ->> 'id')
    then 'PASS T66l accepting a sent quote places the order at the quoted price (₹1 instead of the list price)' else 'FAIL T66l ' || v_ol::text end);
  begin
    perform public.accept_quote((v_quote ->> 'id')::uuid);
    v_res := v_res || jsonb_build_array('FAIL T66m quote accepted twice');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T66m a quote can be accepted only once');
  end;
  -- Spend report: my own account only, by month and by product.
  v_json := public.my_spend_report(v_today - 30, v_today + 7, 'month');
  v_stats := public.my_spend_report(v_today - 30, v_today + 7, 'product');
  select coalesce(sum(total_amount), 0) into v_num from public.orders where restaurant_id = v_rcid and status <> 'cancelled' and created_at >= (v_today - 30)::timestamp at time zone 'Asia/Kolkata';
  v_res := v_res || jsonb_build_array(case when (select sum((x ->> 'total')::numeric) from jsonb_array_elements(v_json) x) = v_num
      and exists (select 1 from jsonb_array_elements(v_stats) x where x ->> 'key' = v_p1::text and (x ->> 'quantity') is not null)
    then 'PASS T66n my_spend_report by month adds up to the account''s non-cancelled orders; by product carries quantity' else 'FAIL T66n ' || v_json::text end);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.my_spend_report(v_today - 7, v_today, 'month');
    v_res := v_res || jsonb_build_array('FAIL T66o staff ran the customer spend report');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T66o my_spend_report is for customer accounts only');
  end;
  reset role;

  -- T67 knowledge_base / atlas access (migration 025)
  -- super_admin role has knowledge_base:view by default; other roles do not.
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := v_res || jsonb_build_array(case when not public.has_permission('knowledge_base', 'view')
    then 'PASS T67a a non-super-admin admin role cannot view knowledge_base by default'
    else 'FAIL T67a non-super-admin should not see knowledge_base by default' end);
  reset role;

  -- T68 security hardening (migration 026). T68a sits with the members above.
  v_res := v_res || jsonb_build_array(case when not has_function_privilege('authenticated', 'public.admin_set_user_role(uuid, public.user_role, boolean)', 'execute')
      and not has_function_privilege('anon', 'public.admin_set_user_role(uuid, public.user_role, boolean)', 'execute')
    then 'PASS T68b nobody can call the old role setter (it had no super-admin guard)' else 'FAIL T68b admin_set_user_role is callable' end);
  v_res := v_res || jsonb_build_array(case when not has_function_privilege('anon', 'public.reset_test_data()', 'execute')
      and not has_function_privilege('anon', 'public.record_trip_departure(uuid, text)', 'execute')
      and not has_function_privilege('anon', 'public.support_channels_legacy()', 'execute')
      and not has_table_privilege('anon', 'public.content_pages', 'insert, update, delete, truncate')
      and not has_table_privilege('authenticated', 'public.orders', 'truncate')
    then 'PASS T68c no leftover grants: anon cannot call staff functions or write pages; nobody can TRUNCATE through the API' else 'FAIL T68c a leftover grant remains' end);
  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  select count(*) into v_n from (select name, price, in_stock from public.products) x;
  select count(*) into v_num from (select code, name, min_order_value from public.sectors) x;
  begin
    perform stock_qty from public.products limit 1;
    v_txt := 'read stock_qty';
  exception when insufficient_privilege then
    begin
      perform credit_limit from public.sectors limit 1;
      v_txt := 'read credit_limit';
    exception when insufficient_privilege then v_txt := 'ok';
    end;
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = 'ok' and v_n > 0 and v_num > 0
    then 'PASS T68d a visitor reads the public catalogue and sector names, not stock counts or credit terms' else 'FAIL T68d ' || v_txt || ' ' || v_n || ' ' || v_num end);
  -- Photos: the uploader and fulfilment staff read a delivery photo; another driver does not.
  declare
    v_del2 uuid := gen_random_uuid();
  begin
    insert into auth.users (id, aud, role, email, email_confirmed_at, raw_user_meta_data, created_at, updated_at)
    values (v_del2, 'authenticated', 'authenticated', 'del2@test.local', now(), '{}'::jsonb, now(), now());
    update public.profiles set role = 'delivery', team_role = 'driver' where id = v_del2;
    perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
    set local role authenticated;
    insert into storage.objects (bucket_id, name, owner, owner_id) values ('delivery-pod', '2026-12-14/t68.jpg', v_del, v_del::text);
    insert into storage.objects (bucket_id, name, owner, owner_id) values ('trip-photos', '2026-12-14/t68.jpg', v_del, v_del::text);
    select count(*) into v_n from storage.objects where name = '2026-12-14/t68.jpg';
    reset role;
    perform set_config('request.jwt.claims', json_build_object('sub', v_del2, 'role', 'authenticated')::text, true);
    set local role authenticated;
    select count(*) into v_num from storage.objects where name = '2026-12-14/t68.jpg';
    reset role;
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    set local role authenticated;
    v_res := v_res || jsonb_build_array(case when v_n = 2 and v_num = 0 and (select count(*) from storage.objects where name = '2026-12-14/t68.jpg') = 2
      then 'PASS T68e a driver reads only the delivery and loading photos they uploaded; fulfilment staff read all' else 'FAIL T68e own ' || v_n || ' other driver ' || v_num end);
    reset role;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    insert into storage.objects (bucket_id, name, owner, owner_id) values ('product-photos', 't68.jpg', v_pick, v_pick::text);
    v_res := v_res || jsonb_build_array('FAIL T68f a picker uploaded a catalogue photo');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T68f catalogue photos need products:edit, not just the admin role');
  end;
  reset role;

  -- T69 operations fixes (migration 027) and the Knowledge Base permission (025).
  declare
    v_oid uuid;
  begin
    select id into v_oid from public.orders where status not in ('delivered', 'cancelled') limit 1;
    perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform public.assign_delivery(v_oid, v_del);
    select count(*) into v_n from public.list_drivers() where id = v_del;
    reset role;
    v_res := v_res || jsonb_build_array(case when v_oid is not null and v_n = 1 and (select assigned_to from public.orders where id = v_oid) = v_del
      then 'PASS T69a a picker with fulfilment:assign lists the drivers and assigns one (no team:view needed)' else 'FAIL T69a' end);
    delete from public.role_permissions where team_role = 'picker' and module = 'fulfilment' and action = 'assign';
    perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
      perform public.assign_delivery(v_oid, null);
      v_res := v_res || jsonb_build_array('FAIL T69b a picker without the tick assigned a driver');
    exception when insufficient_privilege then
      v_res := v_res || jsonb_build_array('PASS T69b unticking Fulfilment: Assign drivers stops the picker assigning');
    end;
    reset role;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.list_drivers();
    v_res := v_res || jsonb_build_array('FAIL T69c a customer listed the drivers');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T69c customers cannot list the drivers');
  end;
  reset role;
  insert into public.role_permissions (team_role, module, action) values ('picker', 'knowledge_base', 'view');
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := v_res || jsonb_build_array(case when public.has_permission('knowledge_base', 'view')
    then 'PASS T67b a super admin can grant Knowledge Base: View to a team role' else 'FAIL T67b' end);
  reset role;
  -- T70 delivery hold per location (migration 028). v_rc's second outlet (v_out2, Officers Mess).
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.set_outlet_hold(v_out2, true, false, 'unpaid');
    v_res := v_res || jsonb_build_array('FAIL T70a a city manager held a location');
  exception when insufficient_privilege then
    v_res := v_res || jsonb_build_array('PASS T70a only a super admin can hold deliveries to a location');
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.set_outlet_hold(v_out2, true, true, '  ');
    v_res := v_res || jsonb_build_array('FAIL T70b a hold was saved without a reason');
  exception when others then
    v_res := v_res || jsonb_build_array('PASS T70b a hold needs a reason');
  end;
  perform public.set_outlet_hold(v_out2, true, false, 'Invoice unpaid');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod', null, v_out2);
    v_txt := 'placed';
  exception when others then v_txt := sqlerrm;
  end;
  begin
    v_oj := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 10)), null, null, 'morning', 'cod');
  exception when others then v_oj := jsonb_build_object('error', sqlerrm);
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt like 'Orders for Officers Mess are on hold: Invoice unpaid%' and (v_oj ->> 'id') is not null
    then 'PASS T70c a location on hold takes no new order; the account''s other outlet still orders' else 'FAIL T70c ' || v_txt || ' / ' || v_oj::text end);
  -- Dispatch hold: an order already placed for the outlet cannot go out for delivery; released, it can.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_outlet_hold(v_out2, false, true, 'Invoice unpaid');
  reset role;
  declare
    v_held uuid;
  begin
    select id into v_held from public.orders where outlet_id = v_out2 and status not in ('delivered', 'cancelled', 'out_for_delivery') limit 1;
    begin
      update public.orders set status = 'out_for_delivery' where id = v_held;
      v_txt := 'went out';
    exception when others then v_txt := sqlerrm;
    end;
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform public.set_outlet_hold(v_out2, false, false, null);
    reset role;
    update public.orders set status = 'out_for_delivery' where id = v_held;
    v_res := v_res || jsonb_build_array(case when v_held is not null and v_txt like '%deliveries to Officers Mess are on hold%'
        and (select status from public.orders where id = v_held) = 'out_for_delivery'
        and (select hold_reason is null and hold_set_by is null from public.outlets where id = v_out2)
      then 'PASS T70d a dispatch hold keeps the order in the warehouse; releasing it lets the order go' else 'FAIL T70d ' || coalesce(v_txt, 'no order') end);
  end;
  -- ── T73 · the authenticator-code step (031) ───────────────────────────────
  -- The gate is deliberately quiet for an account that has not set one up, so
  -- shipping it locks nobody out; it starts refusing the moment that account enrols.
  v_res := v_res || jsonb_build_array(case when
      (select public.two_step_ok() from (select set_config('request.jwt.claims',
        json_build_object('sub', v_admin, 'role', 'authenticated')::text, true)) _)
    then 'PASS T73a no authenticator set up: nothing is refused, so nobody is locked out'
    else 'FAIL T73a a super admin with no authenticator was refused' end);

  insert into auth.mfa_factors (user_id, status) values (v_admin, 'verified');

  -- Enrolled but the code not entered this session: every guarded action refuses.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  begin
    perform public.set_outlet_hold(v_out2, true, false, 'test');
    v_txt := 'allowed';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt like '%6-digit code%hold or release deliveries%'
    then 'PASS T73b enrolled but no code this session: the hold is refused, and the message says what to do'
    else 'FAIL T73b ' || v_txt end);

  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  begin
    update public.role_permissions set action = action;
    v_txt := 'allowed';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt like '%6-digit code%what a role may do%'
    then 'PASS T73c permissions cannot be changed without the code' else 'FAIL T73c ' || v_txt end);

  -- With the code entered (aal2) the same two go through.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  begin
    perform public.set_outlet_hold(v_out2, false, false, null);
    update public.role_permissions set action = action;
    v_txt := 'allowed';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = 'allowed'
    then 'PASS T73d with the code entered, the same actions go through' else 'FAIL T73d ' || v_txt end);

  -- An Edge Function holding the service key passes: it checks the caller itself.
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  v_res := v_res || jsonb_build_array(case when public.two_step_ok()
    then 'PASS T73e the service key passes the gate, so the Edge Functions still work'
    else 'FAIL T73e the service key was refused' end);

  -- Switch on + no authenticator = refused outright, which is what makes it compulsory.
  delete from auth.mfa_factors where user_id = v_admin;
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set require_two_step = true where id;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  begin
    perform public.set_outlet_hold(v_out2, true, false, 'test');
    v_txt := 'allowed';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  -- Clear the claims first: with the switch on and this user holding no
  -- authenticator, the settings gate would (correctly) refuse the reset.
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set require_two_step = false where id;
  v_res := v_res || jsonb_build_array(case when v_txt like '%Set up two-step login first%'
    then 'PASS T73f with the switch on, a super admin without an authenticator is refused outright'
    else 'FAIL T73f ' || v_txt end);

  -- Test mode off: the reset is disabled whatever else is true.
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set test_mode = false where id;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  begin
    perform public.reset_test_data();
    v_txt := 'allowed';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set test_mode = true where id;
  v_res := v_res || jsonb_build_array(case when v_txt like '%Test mode is off%'
    then 'PASS T73g with test mode off the reset is disabled, so it cannot wipe real data'
    else 'FAIL T73g ' || v_txt end);

  -- ── T78 · the arithmetic (F1) ─────────────────────────────────────────────
  -- Money that does not add up is a fault a customer finds before you do. Checked
  -- here, before T74 deliberately edits a line behind the functions' backs.
  reset role;
  perform set_config('request.jwt.claims', '', true);
  select count(*), count(*) filter (where
           abs(o.total_amount - (o.subtotal + o.tax_amount + o.delivery_fee - o.discount_amount)) > 0.005
        or abs(o.subtotal   - (select coalesce(sum(i.line_total), 0) from public.order_items i where i.order_id = o.id)) > 0.005
        or abs(o.tax_amount - (select coalesce(sum(i.tax_amount), 0) from public.order_items i where i.order_id = o.id)) > 0.005)
    into v_n, v_num from public.orders o;
  v_res := v_res || jsonb_build_array(case when v_n >= 20 and v_num = 0
    then 'PASS T78a all ' || v_n || ' orders placed in this run add up: lines = subtotal, line tax = tax, subtotal + tax + delivery - discount = total'
    else 'FAIL T78a ' || v_num || ' of ' || v_n || ' orders do not add up' end);

  -- A worked example with awkward numbers, checked against a hand calculation.
  -- Test Kitchen A is on a 5% price list by this point and a Rs 99 delivery
  -- charge is in force (both set up by earlier tests), so:
  --   7.5 kg x 31.66 (33.33 less 5% = 31.6635)  = 237.45   GST  5% = 11.8725 -> 11.87
  --   3      x 189.99 (199.99 less 5%)          = 569.97   GST 18% = 102.5946 -> 102.59
  --   11     x 43.18 (45.45 less 5% = 43.1775)  = 474.98   GST 12% = 56.9976 -> 57.00
  --   subtotal 1282.40 · tax 171.46 · delivery 99.00 · total 1552.86
  insert into public.products (sku, name, category_id, price, unit, min_order_qty, in_stock, is_active, gst_rate)
  select x.sku, x.name, (select category_id from public.products where id = v_p1), x.price, 'kg', 0.5, true, true, x.gst
  from (values ('T78-A', 'Worked example A', 33.33, 5), ('T78-B', 'Worked example B', 199.99, 18), ('T78-C', 'Worked example C', 45.45, 12)) x(sku, name, price, gst);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  perform public.receive_stock((select jsonb_agg(jsonb_build_object('product_id', id, 'quantity', 50, 'unit_cost', 10)) from public.products where sku like 'T78-%'), null, 'T78 worked example', v_wh);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    v_json := public.place_order(jsonb_build_array(
      jsonb_build_object('product_id', (select id from public.products where sku = 'T78-A'), 'quantity', 7.5),
      jsonb_build_object('product_id', (select id from public.products where sku = 'T78-B'), 'quantity', 3),
      jsonb_build_object('product_id', (select id from public.products where sku = 'T78-C'), 'quantity', 11)));
    v_txt := null;
  exception when others then v_json := null; v_txt := sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  select o.subtotal || ' / ' || o.tax_amount || ' / ' || o.delivery_fee || ' / ' || o.total_amount || ' / '
         || (select string_agg(i.line_total || ':' || i.tax_amount, ',' order by i.product_name) from public.order_items i where i.order_id = o.id)
    into v_txt from public.orders o where o.id = (v_json ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = '1282.40 / 171.46 / 99.00 / 1552.86 / 237.45:11.87,569.97:102.59,474.98:57.00'
    then 'PASS T78b a worked GST example comes out to the paisa: 1282.40 + 171.46 tax + 99.00 delivery = 1552.86'
    else 'FAIL T78b worked example gave ' || coalesce(v_txt, 'no order') end);

  -- And the rule behind it, on every line of every order: amount = price x quantity
  -- rounded to the paisa, tax = that amount x the GST rate rounded to the paisa.
  select count(*), count(*) filter (where abs(i.line_total - round(i.unit_price * i.quantity, 2)) > 0.005
                                       or abs(i.tax_amount - round(i.line_total * i.gst_rate / 100, 2)) > 0.005)
    into v_n, v_num from public.order_items i;
  v_res := v_res || jsonb_build_array(case when v_n >= 25 and v_num = 0
    then 'PASS T78e all ' || v_n || ' order lines follow the rounding rule: amount = price x quantity, tax = amount x rate, each to the paisa'
    else 'FAIL T78e ' || v_num || ' of ' || v_n || ' order lines break the rounding rule' end);

  -- Stock can never be negative, whoever writes it (F2). T12k covers the function; this is the table itself.
  begin
    update public.products set stock_qty = -1 where id = v_p1;
    v_txt := 'accepted';
  exception when check_violation then v_txt := 'refused';
  end;
  v_res := v_res || jsonb_build_array(case when v_txt = 'refused'
    then 'PASS T78c the products table itself refuses a negative stock figure' else 'FAIL T78c negative stock was written to products' end);
  begin
    update public.warehouse_stock set qty = -1 where product_id = v_p1;
    v_txt := 'accepted';
  exception when check_violation then v_txt := 'refused';
  end;
  v_res := v_res || jsonb_build_array(case when v_txt = 'refused'
    then 'PASS T78d the warehouse stock table itself refuses a negative figure' else 'FAIL T78d negative stock was written to warehouse_stock' end);

  -- ── T74 · the change log (032) ────────────────────────────────────────────
  -- The log is the only account of what happened, so it must cover the lines
  -- inside an order, keep who did it, never carry a delivery code, and never be
  -- rewritable — by anyone, service key included.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  update public.order_items set unit_price = unit_price + 1
   where order_id = (select order_id from public.order_items limit 1);
  -- The newest order_items entry may be a packing update from an earlier test,
  -- so look for the price change specifically.
  select changes::text into v_txt from public.audit_log
   where table_name = 'order_items' and action = 'update' and changes ? 'unit_price'
   order by changed_at desc limit 1;
  v_res := v_res || jsonb_build_array(case when v_txt like '%unit_price%' and v_txt like '%old%'
    then 'PASS T74a a price changed inside an order is recorded, with its old and new value'
    else 'FAIL T74a order_items change not recorded: ' || coalesce(v_txt, 'nothing') end);

  select changed_by_name into v_txt from public.audit_log
   where table_name = 'order_items' order by changed_at desc limit 1;
  v_res := v_res || jsonb_build_array(case when v_txt is not null
    then 'PASS T74b the log keeps the person''s name, so history survives their account being removed'
    else 'FAIL T74b no name recorded' end);

  -- Until migration 044 this passed without checking anything: it matched log lines to codes by the order id,
  -- and the log named a code row by the code itself, so no line ever matched. It now asks three things outright.
  select count(*) into v_n from public.audit_log a where a.table_name = 'order_delivery_codes';
  v_res := v_res || jsonb_build_array(case when v_n > 0
      and not exists (select 1 from public.audit_log a where a.table_name = 'order_delivery_codes'
                       and (a.row_id ~ '^[0-9]{4,6}$' or a.changes ? 'code'
                            or exists (select 1 from public.order_delivery_codes c where a.row_id = c.code or a.changes::text like '%"' || c.code || '"%')))
      and not exists (select 1 from public.audit_log a where a.table_name = 'order_delivery_codes'
                       and a.row_id is distinct from (a.changes ->> 'order_id'))
    then 'PASS T74c a delivery code is never copied into the log: a code row is named there by its order (' || v_n || ' lines checked)'
    else 'FAIL T74c a delivery code reached the log, or its lines are not named by the order (' || v_n || ' lines)' end);

  begin
    update public.audit_log set changes = '{}'::jsonb where id = (select id from public.audit_log limit 1);
    v_txt := 'allowed';
  exception when others then v_txt := sqlerrm;
  end;
  v_res := v_res || jsonb_build_array(case when v_txt like '%cannot be changed or deleted%'
    then 'PASS T74d the log cannot be edited, even here' else 'FAIL T74d ' || v_txt end);

  begin
    delete from public.audit_log where id = (select id from public.audit_log limit 1);
    v_txt := 'allowed';
  exception when others then v_txt := sqlerrm;
  end;
  v_res := v_res || jsonb_build_array(case when v_txt like '%cannot be changed or deleted%'
    then 'PASS T74e the log cannot be deleted from' else 'FAIL T74e ' || v_txt end);

  v_res := v_res || jsonb_build_array(case when (
      select count(*) from (values ('order_items'),('team_roles'),('driver_cash'),('delivery_returns'),
                                   ('order_delivery_codes'),('goods_receipt_items'),('trip_orders'),
                                   ('coupon_redemptions'),('scheduled_prices'),('product_city_availability')) t(name)
      where not exists (select 1 from pg_trigger g
                        where g.tgrelid = ('public.' || t.name)::regclass and not g.tgisinternal
                          and g.tgname like 'audit_%')) = 0
    then 'PASS T74f every table that was missing a change log now has one'
    else 'FAIL T74f a table is still without its log trigger' end);

  -- ── T75 · sign-in history, lockout, app errors, alerts, sessions (033) ─────
  -- What is checked: a stranger cannot lock the owner out, cannot fake a
  -- success, cannot read the history; alerts appear for the things worth a
  -- look; a session can be ended by its owner or a super admin and nobody else.
  reset role;
  perform set_config('request.jwt.claims', '{}', true);
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.7","x-forwarded-for":"198.51.100.1, 203.0.113.7"}', true);
  set local role anon;
  v_json := public.login_gate('admin@test.local');
  for v_n in 1..5 loop perform public.record_login_attempt('Admin@Test.local ', false, 'admin'); end loop;
  v_om := public.login_gate('admin@test.local');
  perform public.record_login_attempt('admin@test.local', true, 'admin');   -- a visitor claiming a success
  v_on := public.login_gate('admin@test.local');
  reset role;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'allowed')::boolean and not (v_om ->> 'allowed')::boolean and (v_om ->> 'wait_seconds')::int between 1 and 60
    then 'PASS T75a five wrong passwords from one address make that address wait (' || (v_om ->> 'wait_seconds') || 's)'
    else 'FAIL T75a gate before ' || v_json::text || ' after ' || v_om::text end);
  v_res := v_res || jsonb_build_array(case when not (v_on ->> 'allowed')::boolean
      and not exists (select 1 from public.login_attempts where succeeded)
    then 'PASS T75b a visitor cannot record a "successful" sign-in to clear the wait'
    else 'FAIL T75b a faked success was accepted' end);
  v_res := v_res || jsonb_build_array(case when (select count(*) from public.login_attempts where ip = '203.0.113.7' and email = 'admin@test.local' and not succeeded) = 5
    then 'PASS T75c the address comes from the header Cloudflare sets, not the one a caller can forge'
    else 'FAIL T75c attempts were not recorded against the Cloudflare address' end);

  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.99"}', true);
  set local role anon;
  v_json := public.login_gate('admin@test.local');
  reset role;
  perform set_config('request.headers', '', true);
  set local role anon;
  v_om := public.login_gate('admin@test.local');
  reset role;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'allowed')::boolean and (v_om ->> 'allowed')::boolean
    then 'PASS T75d the owner, on another address (or none known), is not locked out by the stranger''s failures'
    else 'FAIL T75d the lock spread beyond the address that failed' end);

  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.7"}', true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.record_login_attempt('ra@test.local', true, 'admin');      -- signed in as admin, claiming someone else's success
  perform public.record_login_attempt('admin@test.local', true, 'admin');   -- the real one
  reset role;
  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  v_json := public.login_gate('admin@test.local');
  perform public.record_login_attempt('nobody-here@test.local', false, 'restaurant');
  reset role;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'allowed')::boolean
      and (select count(*) from public.login_attempts where succeeded) = 1
      and (select count(*) from public.login_attempts where succeeded and user_id = v_admin) = 1
    then 'PASS T75e a real sign-in is recorded only for the account that made it, and clears the wait'
    else 'FAIL T75e success recording is wrong' end);
  v_res := v_res || jsonb_build_array(case when exists (select 1 from public.login_attempts where email is null and user_id is null and length(email_hash) = 64 and app = 'restaurant')
      and not exists (select 1 from public.login_attempts where email = 'nobody-here@test.local')
    then 'PASS T75f a mistyped address is counted but not stored'
    else 'FAIL T75f an address with no account was stored' end);

  set local role anon;
  begin
    perform 1 from public.login_attempts limit 1;
    v_txt := 'readable';
  exception when insufficient_privilege then v_txt := 'blocked';
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.login_attempts;
  select count(*) into v_num from public.client_errors;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := v_res || jsonb_build_array(case when v_txt = 'blocked' and v_n = 0 and (select count(*) from public.login_attempts) >= 7
    then 'PASS T75g sign-in history is closed to visitors and customers, open to staff who may see the audit log'
    else 'FAIL T75g login_attempts visibility: anon ' || v_txt || ', customer sees ' || v_n end);
  reset role;

  -- App errors: stored, trimmed, capped.
  perform set_config('request.jwt.claims', '{}', true);
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.30","user-agent":"TestBrowser/1.0"}', true);
  set local role anon;
  perform public.log_client_error('weird', repeat('x', 900), 'https://example.test/app.js:1:1', '/login.html');
  perform public.log_client_error('csp', '   ', null, null);
  for v_n in 1..30 loop perform public.log_client_error('error', 'boom ' || v_n, null, '/'); end loop;
  reset role;
  select count(*), max(length(message)), min(kind) into v_n, v_num, v_txt from public.client_errors where ip = '203.0.113.30';
  v_res := v_res || jsonb_build_array(case when v_n = 20 and v_num = 500 and v_txt = 'error'
      and exists (select 1 from public.client_errors where user_agent = 'TestBrowser/1.0')
    then 'PASS T75h browser errors are recorded, trimmed to 500 characters and capped at 20 an hour per address'
    else 'FAIL T75h client_errors: ' || v_n || ' rows, longest ' || v_num || ', kind ' || v_txt end);
  set local role anon;
  begin
    insert into public.client_errors (message) values ('direct');
    v_txt := 'written';
  exception when insufficient_privilege then v_txt := 'blocked';
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = 'blocked'
    then 'PASS T75i nobody can write to the error table except through the capped function' else 'FAIL T75i direct insert into client_errors was allowed' end);

  -- Alerts.
  perform set_config('request.headers', '', true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.security_alerts();
    v_txt := 'allowed';
  exception when insufficient_privilege then v_txt := 'blocked';
  end;
  begin
    perform public.dismiss_alert('anything');
    v_txt := v_txt || '/dismissed';
  exception when insufficient_privilege then v_txt := v_txt || '/blocked';
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = 'blocked/blocked'
    then 'PASS T75j a customer can neither read nor dismiss security alerts' else 'FAIL T75j customer and alerts: ' || v_txt end);

  -- Things that should each raise one: a deep price cut, a permission change, a
  -- sensitive change outside working hours, and a password accepted with no code.
  v_hr := extract(hour from now() at time zone 'Asia/Kolkata')::int;
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set work_start_hour = case when v_hr >= 12 then 0 else 13 end,
                                     work_end_hour   = case when v_hr >= 12 then 12 else 24 end where id;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  select price into v_num from public.products where id = v_p2;
  update public.products set price = round(v_num * 0.5, 2) where id = v_p2;
  update public.products set price = v_num where id = v_p2;
  update public.company_settings set invoice_note = invoice_note || ' ' where id;
  insert into public.role_permissions (team_role, module, action) values ('picker', 'audit', 'export') on conflict do nothing;
  delete from public.role_permissions where team_role = 'picker' and module = 'audit' and action = 'export';
  insert into auth.mfa_factors (user_id, status) values (v_admin, 'verified');
  insert into auth.sessions (id, user_id, aal, created_at, user_agent, ip) values
    (v_sess,  v_admin, 'aal1', now() - interval '25 minutes', 'Test/1 (stranger)', '203.0.113.7'),
    (v_sess2, v_ra,    'aal1', now() - interval '3 hours',   'Test/1 (phone)',    '203.0.113.50'),
    (v_sess3, v_ra,    'aal1', now() - interval '1 hour',    'Test/1 (laptop)',   '203.0.113.51');
  set local role authenticated;
  v_json := public.security_alerts();
  reset role;
  select string_agg(distinct split_part(e ->> 'key', ':', 1), ',' order by split_part(e ->> 'key', ':', 1)) into v_txt from jsonb_array_elements(v_json) e;
  v_res := v_res || jsonb_build_array(case when v_txt like '%halfsignin%' and v_txt like '%hours%' and v_txt like '%perm%' and v_txt like '%price%' and v_txt like '%signin%' and v_txt like '%errors%'
    then 'PASS T75k alerts raised for: repeated failed sign-ins, a password accepted without its code, a permission change, a deep price cut, out-of-hours changes, app errors'
    else 'FAIL T75k alert kinds raised: ' || coalesce(v_txt, 'none') end);
  v_res := v_res || jsonb_build_array(case when v_txt not like '%guard%'
    then 'PASS T75l no safeguard is reported missing'
    else 'FAIL T75l a safeguard alert fired: ' || (select string_agg(e ->> 'key', ', ') from jsonb_array_elements(v_json) e where e ->> 'key' like 'guard:%') end);
  v_res := v_res || jsonb_build_array(case when not exists (select 1 from jsonb_array_elements(v_json) e where e ->> 'key' = 'no2fa:' || v_admin)
    then 'PASS T75m a super admin with an authenticator is not flagged as password-only' else 'FAIL T75m no2fa alert despite a verified factor' end);

  delete from auth.mfa_factors where user_id = v_admin;
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set work_start_hour = 6, work_end_hour = 23 where id;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.security_alerts();
  select e ->> 'key' into v_key from jsonb_array_elements(v_json) e where e ->> 'key' like 'signin:%' limit 1;
  perform public.dismiss_alert(v_key);
  v_om := public.security_alerts();
  reset role;
  v_res := v_res || jsonb_build_array(case when exists (select 1 from jsonb_array_elements(v_json) e where e ->> 'key' = 'no2fa:' || v_admin)
      and v_key is not null and not exists (select 1 from jsonb_array_elements(v_om) e where e ->> 'key' = v_key)
      and exists (select 1 from public.audit_log where table_name = 'alerts' and row_id = v_key and changed_by = v_admin and changed_by_name is not null)
    then 'PASS T75n a super admin can dismiss an alert; it stays dismissed and the dismissal is logged with their name'
    else 'FAIL T75n dismissing ' || coalesce(v_key, 'no key') end);

  -- Sessions.
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated', 'session_id', v_sess3)::text, true);
  set local role authenticated;
  select count(*), count(*) filter (where is_current), count(*) filter (where user_id <> v_ra) into v_n, v_num, v_hr from public.active_sessions();
  begin
    perform public.end_session(v_sess);
    v_txt := 'ended';
  exception when insufficient_privilege then v_txt := 'blocked';
  end;
  perform public.end_session(v_sess2);
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n = 2 and v_num = 1 and v_hr = 0
    then 'PASS T75o a person sees their own signed-in devices, with this one marked, and nobody else''s'
    else 'FAIL T75o active_sessions for a customer: ' || v_n || ' rows, ' || v_num || ' current, ' || v_hr || ' foreign' end);
  v_res := v_res || jsonb_build_array(case when v_txt = 'blocked' and exists (select 1 from auth.sessions where id = v_sess)
      and not exists (select 1 from auth.sessions where id = v_sess2)
      and exists (select 1 from public.audit_log where table_name = 'sessions' and changes ->> 'session' = v_sess2::text)
    then 'PASS T75p a person can end their own other session but not somebody else''s; ending is logged'
    else 'FAIL T75p end_session by a customer: ' || v_txt end);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.active_sessions();
  perform public.end_session(v_sess3);
  reset role;
  v_res := v_res || jsonb_build_array(case when v_n = 2 and not exists (select 1 from auth.sessions where id = v_sess3)
    then 'PASS T75q a super admin sees every session and can end any of them'
    else 'FAIL T75q super admin sessions: saw ' || v_n end);
  delete from auth.sessions where id = v_sess;

  -- One odd entry in the log must never take the whole alert list down with it.
  perform set_config('request.jwt.claims', '', true);
  insert into public.audit_log (table_name, row_id, action, changes) values
    ('order_items', 'not-a-uuid', 'delete', '{"order_id": "also-not-a-uuid", "quantity": 1}'::jsonb),
    ('support_tickets', 'x', 'update', '{"order_id": {"old": null, "new": "abc"}, "price": {"old": "n/a", "new": "x"}}'::jsonb),
    ('products', 'y', 'update', '{"hold_orders": {"new": "maybe"}}'::jsonb);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    v_json := public.security_alerts();
    v_txt := 'ok';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = 'ok' and jsonb_array_length(v_json) > 0
    then 'PASS T75r malformed log entries do not break the alert list'
    else 'FAIL T75r security_alerts() failed on odd log rows: ' || v_txt end);

  -- ── T76 · one tap one order, no silent overwrite, the invoice as issued (034) ─
  reset role;
  perform set_config('request.headers', '', true);
  select count(*) into v_n from public.orders;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_om := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)), p_idempotency_key => 'tap-0001-aaaa-bbbb');
  v_on := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)), p_idempotency_key => 'tap-0001-aaaa-bbbb');
  reset role;
  v_res := v_res || jsonb_build_array(case when v_om ->> 'id' = v_on ->> 'id' and (v_on ->> 'duplicate')::boolean and v_om -> 'duplicate' is null
      and v_on ->> 'order_number' = v_om ->> 'order_number' and (v_on ->> 'total_amount')::numeric = (v_om ->> 'total_amount')::numeric
      and (select count(*) from public.orders) = v_n + 1
    then 'PASS T76a the same "Place order" tap sent twice makes one order; the second reply is the first order'
    else 'FAIL T76a duplicate submission: ' || coalesce(v_om ->> 'id', '?') || ' vs ' || coalesce(v_on ->> 'id', '?') end);

  -- Another account using the same key must never be handed this order.
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    v_json := public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)), p_idempotency_key => 'tap-0001-aaaa-bbbb');
    v_txt := v_json ->> 'id';
  exception when others then v_txt := 'refused';
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt is distinct from (v_om ->> 'id')
    then 'PASS T76b a submission key belongs to the person who used it: another account never receives that order'
    else 'FAIL T76b another account was handed the order by reusing its key' end);

  select count(*) into v_n from public.orders;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)));
  perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)));
  begin
    perform public.place_order(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)), p_idempotency_key => 'short');
    v_txt := 'accepted';
  exception when others then v_txt := 'refused';
  end;
  begin
    perform public.place_order_v8_legacy(jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 5)));
    v_txt := v_txt || '/legacy callable';
  exception when insufficient_privilege then v_txt := v_txt || '/legacy closed';
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when (select count(*) from public.orders) = v_n + 2 and v_txt = 'refused/legacy closed'
    then 'PASS T76c without a key nothing changes (two calls, two orders); a malformed key is refused; the superseded function is closed'
    else 'FAIL T76c ' || ((select count(*) from public.orders) - v_n) || ' orders, ' || v_txt end);

  -- Editing: the version I was looking at must still be the latest.
  select updated_at into v_ts from public.orders where id = (v_om ->> 'id')::uuid;
  set local role authenticated;
  begin
    perform public.edit_order((v_om ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 7)), p_expected_updated_at => v_ts - interval '1 second');
    v_txt := 'overwrote';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  select quantity into v_num from public.order_items where order_id = (v_om ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt like '%changed after you opened it%' and v_num = 5
    then 'PASS T76d an edit based on an out-of-date copy of the order is refused, and nothing is overwritten'
    else 'FAIL T76d stale edit: ' || v_txt || ' (qty now ' || v_num || ')' end);
  set local role authenticated;
  begin
    perform public.edit_order((v_om ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 6)), p_expected_updated_at => v_ts);
    perform public.edit_order((v_om ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 8)));
    v_txt := 'ok';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  select quantity into v_num from public.order_items where order_id = (v_om ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'ok' and v_num = 8
    then 'PASS T76e an edit on the latest version goes through; screens that send no version behave as before'
    else 'FAIL T76e edit_order: ' || v_txt || ' (qty now ' || v_num || ')' end);
  -- Someone else's order: the version check must not answer for it.
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.edit_order((v_om ->> 'id')::uuid, jsonb_build_array(jsonb_build_object('product_id', v_p1, 'quantity', 9)), p_expected_updated_at => v_ts - interval '1 day');
    v_txt := 'edited';
  exception when others then v_txt := sqlerrm;
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt <> 'edited' and v_txt not like '%changed after you opened it%'
    then 'PASS T76f another customer gets the ordinary refusal, not a hint that the order exists'
    else 'FAIL T76f foreign edit: ' || v_txt end);

  -- The invoice as issued.
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set gstin = '36AAAAA0000A1Z5', address = '1 Old Road' where id;
  update public.restaurants set gstin = '36BBBBB1111B1Z6' where owner_id = v_ra;
  select invoice_snapshot is null into v_txt from public.orders where id = (v_om ->> 'id')::uuid;
  update public.orders set status = 'delivered', assigned_to = v_del where id = (v_om ->> 'id')::uuid;   -- a driver, because cash on delivery is booked to one
  update public.company_settings set gstin = '36ZZZZZ9999Z1Z9', address = '2 New Road' where id;
  select invoice_snapshot into v_json from public.orders where id = (v_om ->> 'id')::uuid;
  v_res := v_res || jsonb_build_array(case when v_txt = 'true'
      and v_json -> 'seller' ->> 'gstin' = '36AAAAA0000A1Z5' and v_json -> 'seller' ->> 'address' = '1 Old Road'
      and v_json -> 'buyer' ->> 'gstin' = '36BBBBB1111B1Z6' and v_json ? 'taken_at'
    then 'PASS T76g on delivery the order keeps the seller''s details and the buyer''s GSTIN as they stood; changing Settings later does not rewrite it'
    else 'FAIL T76g invoice snapshot: ' || coalesce(v_json::text, 'none') end);
  update public.company_settings set gstin = '', address = '' where id;

  -- ── T77 · privacy tools (035) ─────────────────────────────────────────────
  reset role;
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.77"}', true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.consent_status();
  reset role;
  v_res := v_res || jsonb_build_array(case when not (v_json ->> 'enabled')::boolean and not (v_json ->> 'required')::boolean and not (v_json ->> 'marketing')::boolean
    then 'PASS T77a the notice is off until it is switched on: nobody is asked anything, and offers are off by default'
    else 'FAIL T77a consent_status by default: ' || v_json::text end);

  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set consent_notice_enabled = true where id;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.consent_status();
  begin
    perform public.record_consent('an-older-version');
    v_txt := 'accepted';
  exception when others then v_txt := 'refused';
  end;
  perform public.record_consent(v_json ->> 'version');
  perform public.record_consent(v_json ->> 'version');     -- agreeing twice is one record
  v_om := public.consent_status();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set consent_version = '2' where id;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_on := public.consent_status();
  reset role;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'required')::boolean and v_txt = 'refused'
      and not (v_om ->> 'required')::boolean and (v_om ->> 'accepted')::boolean
      and (select count(*) from public.consents where user_id = v_ra and kind = 'notice' and granted and version = '1' and ip = '203.0.113.77') = 1
      and (v_on ->> 'required')::boolean
    then 'PASS T77b once on, each account is asked once; agreement is recorded with its version, time and address; a new version asks again'
    else 'FAIL T77b consent flow: before ' || v_json::text || ' stale ' || v_txt || ' after ' || v_om::text || ' new version ' || v_on::text end);
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set consent_notice_enabled = false, consent_version = '1' where id;

  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.set_marketing_consent(true);
  v_json := public.consent_status();
  perform public.set_marketing_consent(false);
  v_om := public.consent_status();
  begin
    insert into public.consents (user_id, kind, granted) values (v_ra, 'marketing', true);
    v_txt := 'written';
  exception when insufficient_privilege then v_txt := 'blocked';
  end;
  select count(*) into v_n from public.consents;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_rc, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_num from public.consents;
  reset role;
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'marketing')::boolean and not (v_om ->> 'marketing')::boolean
      and (select count(*) from public.consents where user_id = v_ra and kind = 'marketing') = 2
      and v_txt = 'blocked' and v_n = 3 and v_num = 0
    then 'PASS T77c offers are a separate yes that can be withdrawn; every change is kept; a person sees only their own record and cannot write it directly'
    else 'FAIL T77c marketing consent: on ' || v_json::text || ' off ' || v_om::text || ' direct ' || v_txt || ' own ' || v_n || ' other ' || v_num end);

  -- My data.
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.my_data_export();
  reset role;
  v_res := v_res || jsonb_build_array(case when v_json -> 'account' ->> 'email' = 'ra@test.local' and v_json -> 'business' ->> 'name' = 'Test Kitchen A'
      and jsonb_array_length(v_json -> 'orders') >= 3 and jsonb_array_length(v_json -> 'consents') = 3
      and jsonb_array_length(v_json -> 'orders' -> 0 -> 'items') >= 1
      and not exists (select 1 from jsonb_array_elements(v_json -> 'orders') e
                      where e ->> 'order_number' not in (select o.order_number from public.orders o join public.restaurants r on r.id = o.restaurant_id where r.owner_id = v_ra))
      and v_json::text not like '%Test Kitchen B%' and v_json::text not like '%Trip Kitchen%' and v_json::text not like '%rb@test.local%'
      and exists (select 1 from public.audit_log where table_name = 'privacy' and changed_by = v_ra and changes ->> 'event' = 'exported')
    then 'PASS T77d "my data" holds the person''s own account, business, orders and consents - and nothing of anyone else''s; the download is logged'
    else 'FAIL T77d my_data_export: ' || left(coalesce(v_json::text, 'null'), 300) end);

  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.my_data_export();
  reset role;
  v_res := v_res || jsonb_build_array(case when v_json -> 'account' ->> 'email' = 'del@test.local' and not v_json ? 'orders' and not v_json ? 'business'
    then 'PASS T77e a driver''s copy is their own account only, not the orders they carried'
    else 'FAIL T77e driver export: ' || left(v_json::text, 200) end);

  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.request_data_action('correction', '  ');
    v_txt := 'accepted';
  exception when others then v_txt := 'refused';
  end;
  begin
    perform public.request_data_action('everything', 'x');
    v_txt := v_txt || '/accepted';
  exception when others then v_txt := v_txt || '/refused';
  end;
  v_json := public.request_data_action('deletion');
  v_om := public.request_data_action('correction', 'My phone number is wrong');
  perform public.request_data_action('deletion', 'third');
  begin
    perform public.request_data_action('deletion', 'fourth');
    v_txt := v_txt || '/fourth accepted';
  exception when others then v_txt := v_txt || '/fourth refused';
  end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_on := public.security_alerts();
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = 'refused/refused/fourth refused' and v_json ->> 'ticket_number' is not null
      and exists (select 1 from public.support_tickets t where t.ticket_number = v_json ->> 'ticket_number' and t.subject = 'Privacy request: delete my data' and t.priority = 'high')
      and exists (select 1 from public.support_tickets t where t.ticket_number = v_om ->> 'ticket_number' and t.subject = 'Privacy request: correct my data')
      and (select count(*) from public.audit_log where table_name = 'privacy' and changed_by = v_ra and changes ->> 'event' in ('deletion_requested', 'correction_requested')) = 3
      and (select count(*) from jsonb_array_elements(v_on) e where e ->> 'key' like 'privacy:%') = 3
    then 'PASS T77f a deletion or correction request opens a ticket, is logged, and shows as an alert; nothing is deleted by it; more than three a day are refused'
    else 'FAIL T77f request_data_action: ' || v_txt || ' ' || coalesce(v_json::text, '') end);

  -- The grievance contact travels with the public footer details, blank until filled in.
  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  v_json := public.support_channels();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set grievance_name = 'A. Officer', grievance_email = 'grievance@test.local' where id;
  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  v_om := public.support_channels();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  update public.company_settings set grievance_name = '', grievance_email = '' where id;
  v_res := v_res || jsonb_build_array(case when v_json ->> 'grievance_email' = '' and v_json ? 'phone' and v_om ->> 'grievance_email' = 'grievance@test.local' and v_om ->> 'grievance_name' = 'A. Officer'
    then 'PASS T77g the grievance contact is published with the support details once it is filled in, and is blank (so hidden) until then'
    else 'FAIL T77g support_channels: ' || v_om::text end);

  -- Housekeeping deletes only what has no reason to be kept.
  insert into public.rate_limit_hits (bucket, who, hit_at) values ('old', 'x', now() - interval '2 days'), ('new', 'x', now());
  insert into public.login_attempts (email_hash, succeeded, created_at) values
    (repeat('a', 64), false, now() - interval '410 days'), (repeat('b', 64), false, now() - interval '200 days');
  insert into public.client_errors (message, created_at) values ('old fault', now() - interval '410 days'), ('last summer''s fault', now() - interval '200 days');
  insert into public.order_submissions (placed_by, idempotency_key, order_id, created_at)
  select v_ra, 'old-key-0001', id, now() - interval '8 days' from public.orders limit 1;
  select count(*) into v_n from public.consents;
  select count(*) into v_num from public.audit_log;
  perform public.tidy_housekeeping();
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.tidy_housekeeping();
    v_txt := 'callable';
  exception when insufficient_privilege then v_txt := 'closed';
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when not exists (select 1 from public.rate_limit_hits where bucket = 'old')
      and exists (select 1 from public.rate_limit_hits where bucket = 'new')
      and not exists (select 1 from public.login_attempts where email_hash = repeat('a', 64))
      and exists (select 1 from public.login_attempts where email_hash = repeat('b', 64))
      and exists (select 1 from public.login_attempts where email = 'admin@test.local')
      and not exists (select 1 from public.client_errors where message = 'old fault')
      and exists (select 1 from public.client_errors where message = 'last summer''s fault')
      and not exists (select 1 from public.order_submissions where idempotency_key = 'old-key-0001')
      and exists (select 1 from public.order_submissions where idempotency_key = 'tap-0001-aaaa-bbbb')
      and (select count(*) from public.consents) = v_n and (select count(*) from public.audit_log) = v_num
      and v_txt = 'closed'
    then 'PASS T77h housekeeping removes expired counters and keys, and sign-in history and error reports only once they are over a year old; consents and the change log are never touched'
    else 'FAIL T77h tidy_housekeeping (' || v_txt || ')' end);

  -- ── T82 · who looked at, exported or printed (036) ────────────────────────
  perform set_config('request.jwt.claims', '', true);
  delete from public.rate_limit_hits where bucket = 'access_log';
  delete from public.access_log;                                         -- the line T51a's code look-up left; look-ups are checked in T85
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.log_access('view', 'customers');
  perform public.log_access('view', 'customers');                        -- the same screen again within ten minutes: one visit
  perform public.log_access('view', 'customer', v_rcid::text);
  perform public.log_access('export', 'customers', null, 132);
  perform public.log_access('print', 'invoice', 'ORD-1');
  perform public.log_access('steal', 'customers');                       -- not a kind
  perform public.log_access('view', 'Robert''); drop table x;--');       -- not a subject
  perform public.log_access(null, null);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.log_access('view', 'customers');                        -- a customer: nothing is recorded…
  select count(*) into v_n from public.access_log;                       -- …and nothing can be read
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.log_access('export', 'orders', null, 5);                -- a driver: the same
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when (select count(*) from public.access_log where user_id = v_cm) = 4
      and (select count(*) from public.access_log where user_id = v_cm and kind = 'view' and subject = 'customers' and subject_id is null) = 1
      and exists (select 1 from public.access_log where user_id = v_cm and kind = 'export' and row_count = 132 and user_role = 'city_manager' and user_name is not null)
      and exists (select 1 from public.access_log where user_id = v_cm and kind = 'view' and subject = 'customer' and subject_id = v_rcid::text)
      and not exists (select 1 from public.access_log where user_id in (v_ra, v_del)) and v_n = 0
    then 'PASS T82a a staff member''s screen, record, export and print-out are each recorded once with who and how many rows; nonsense is ignored; customers and drivers leave no line and read none'
    else 'FAIL T82a access_log holds ' || (select count(*) from public.access_log) || ' rows, customer could read ' || v_n end);

  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_txt := '';
  begin insert into public.access_log (user_id, kind, subject) values (v_admin, 'view', 'forged'); v_txt := v_txt || 'insert ';
  exception when insufficient_privilege then null; end;
  begin update public.access_log set subject = 'rewritten'; v_txt := v_txt || 'update ';
  exception when insufficient_privilege then null; end;
  begin delete from public.access_log; v_txt := v_txt || 'delete ';
  exception when insufficient_privilege then null; end;
  select count(*) into v_n from public.access_log;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_hr from public.access_log;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_txt = '' and v_n = 4 and v_hr = 0
    then 'PASS T82b the record of views and exports cannot be forged, rewritten or emptied by anyone signed in, a super admin included; only people who may see the audit log can read it'
    else 'FAIL T82b access_log allowed: ' || v_txt || '(super admin sees ' || v_n || ', picker sees ' || v_hr || ')' end);

  update public.company_settings set work_start_hour = 6, work_end_hour = 23 where id;
  insert into public.access_log (user_id, user_name, user_role, kind, subject, row_count, created_at)
  select v_cm, 'City Manager', 'city_manager', 'export', 'orders', 50, date_trunc('hour', now()) + interval '1 minute' from generate_series(1, 8);
  insert into public.access_log (user_id, user_name, user_role, kind, subject, row_count, created_at)
  values (v_pick, 'Night Owl', 'picker', 'export', 'customers', 900,
          (((now() at time zone 'Asia/Kolkata')::date)::timestamp + interval '3 hours') at time zone 'Asia/Kolkata');
  insert into public.access_log (user_id, user_name, user_role, kind, subject, subject_id, created_at)
  select v_buyer, 'Curious Buyer', 'buyer', 'view', 'customer', 'rec-' || g, date_trunc('hour', now()) + interval '2 minutes' from generate_series(1, 40) g;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_on := public.security_alerts();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when
          exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'exports:%' and e ->> 'severity' = 'high' and e ->> 'detail' like '%City Manager%')
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'exporthours:%' and e ->> 'detail' like '%Night Owl%customers%')
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'views:%' and e ->> 'detail' like '40 %Curious Buyer%')
    then 'PASS T82c a burst of exports, an export outside working hours and forty records opened in an hour each raise an alert naming the person'
    else 'FAIL T82c alerts: ' || (select coalesce(string_agg(e ->> 'key', ', '), 'none') from jsonb_array_elements(v_on) e where e ->> 'key' ~ '^(exports|exporthours|views):') end);

  -- ── T83 · alert emails and the scheduler (037) ────────────────────────────
  delete from public.alert_emails;
  delete from public.notifications where event = 'security_alert';
  update public.company_settings set alert_emails_enabled = false, alert_email_level = 'high', auto_send_messages = false where id;
  v_n := public.queue_alert_emails();                                    -- switched off: nothing
  select count(*) into v_num from public.notifications where event = 'security_alert';
  update public.company_settings set alert_emails_enabled = true where id;
  select count(*) into v_hr from jsonb_array_elements(public.security_alerts_all(2)) a where a ->> 'severity' = 'high';
  v_x1 := public.queue_alert_emails();                                   -- switched on: the serious ones
  select count(*), min(n.body), bool_and(n.channel = 'email' and n.status = 'queued' and n.to_address = u.email and n.subject like '%security alert%')
    into v_x2, v_body, v_b1
  from public.notifications n join auth.users u on u.id = n.user_id where n.event = 'security_alert';
  v_x3 := public.queue_alert_emails();                                   -- again: each alert is emailed once
  v_res := v_res || jsonb_build_array(case when v_n = 0 and v_num = 0 and v_hr > 0 and v_x1 = least(v_hr, 30) and v_x3 = 0 and v_b1
      and v_x2 = (select count(*) from public.profiles p join auth.users u on u.id = p.id where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active and u.email is not null)
      and (select count(*) from public.notifications where event = 'security_alert') = v_x2
      and (select count(*) from public.alert_emails) = v_x1
      and not exists (select 1 from public.alert_emails where severity <> 'high')
    then 'PASS T83a alert emails: nothing while switched off; switched on, the ' || v_x1 || ' serious alerts go as one email to each active super admin, and are never sent twice'
    else 'FAIL T83a queued ' || coalesce(v_x1, -1) || ' of ' || v_hr || ' serious alerts in ' || coalesce(v_x2, -1) || ' emails, then ' || coalesce(v_x3, -1) || ' (off: ' || v_n || '/' || v_num || ')' end);

  v_res := v_res || jsonb_build_array(case when v_body like '%Many exports in a short time%' and v_body like '%Serious: %'
      and v_body !~ '@' and v_body !~ '₹' and v_body not like '%City Manager%' and v_body !~* 'https?://'
    then 'PASS T83b the alert email carries the titles and times only: no names, addresses or amounts, and no link to click'
    else 'FAIL T83b alert email body: ' || left(coalesce(v_body, 'none'), 400) end);

  update public.company_settings set alert_email_level = 'medium' where id;
  v_x1 := public.queue_alert_emails();                                   -- now the medium ones too
  insert into public.alert_emails (alert_key, severity, title, emailed_at)
  select 'filler:' || g, 'high', 'filler', now() - make_interval(mins => g) from generate_series(1, 11) g;
  -- The whole day counts as working hours for this step. Otherwise, run between 11 pm and 6 am India time, these
  -- exports also raise "exported outside working hours" and two alerts are held back instead of the one counted here.
  update public.company_settings set work_start_hour = 0, work_end_hour = 24 where id;
  insert into public.access_log (user_id, user_name, user_role, kind, subject, row_count, created_at)
  select v_buyer, 'Curious Buyer', 'buyer', 'export', 'payments', 10, date_trunc('hour', now()) + interval '3 minutes' from generate_series(1, 8);
  v_x2 := public.queue_alert_emails();                                   -- a thirteenth email in a day: held back
  delete from public.alert_emails where alert_key like 'filler:%';
  v_x3 := public.queue_alert_emails();                                   -- …and sent once the day has room
  update public.company_settings set work_start_hour = 6, work_end_hour = 23 where id;
  v_res := v_res || jsonb_build_array(case when v_x1 > 0 and exists (select 1 from public.alert_emails where severity = 'medium')
      and v_x2 = 0 and v_x3 = 1 and exists (select 1 from public.alert_emails where alert_key like 'exports:%' and title = 'Many exports in a short time')
    then 'PASS T83c "serious and medium" adds the medium alerts; a noisy day stops at twelve emails and what was held back goes in the next one'
    else 'FAIL T83c medium run queued ' || v_x1 || ', over the cap queued ' || v_x2 || ', after the cap ' || v_x3 end);

  insert into public.notifications (event, channel, to_address, body) values ('order_placed', 'sms', '919000000001', 'a customer message that must not be swept up');
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.send_test_alert_email(); v_txt := 'sent';
  exception when insufficient_privilege then v_txt := 'refused'; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_key := public.send_test_alert_email()::text;
  v_json := public.alert_email_status();
  begin perform public.claim_alert_emails(1); v_txt := v_txt || '/claimable';
  exception when insufficient_privilege then v_txt := v_txt || '/closed'; end;
  reset role;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  set local role service_role;
  select count(*) into v_n from public.claim_alert_emails(200);
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_txt = 'refused/closed'
      and exists (select 1 from public.notifications where id = v_key::uuid and to_address = 'admin@test.local' and subject like '%test of security alert emails')
      and v_json ->> 'enabled' = 'true' and v_json ->> 'level' = 'medium' and (v_json ->> 'waiting')::int > 0 and jsonb_array_length(v_json -> 'recipients') >= 1
      and v_n > 0 and not exists (select 1 from public.notifications where event = 'security_alert' and status = 'queued')
      and exists (select 1 from public.notifications where event = 'order_placed' and to_address = '919000000001' and status = 'queued')
    then 'PASS T83d a test email goes only to the super admin who asks; the sender''s claim for alert emails takes those and leaves customer messages alone, and is closed to signed-in users'
    else 'FAIL T83d test email / claim: ' || v_txt || ' claimed ' || v_n || ' status ' || coalesce(v_json::text, '') end);

  delete from vault.secrets;
  delete from net.http_request_queue;
  delete from public.scheduled_jobs;
  v_req := public.run_scheduled_job('alerts');                           -- not configured: nothing leaves the database
  select count(*) into v_n from net.http_request_queue;
  v_txt := '';
  begin perform public.configure_scheduler('https://x.supabase.co/functions/v1', 'sb_publishable_abcdefghijklmnopqrstuvwx'); v_txt := v_txt || 'path ';
  exception when others then null; end;
  begin perform public.configure_scheduler('https://x.supabase.co', 'sb_secret_abcdefghijklmnopqrstuvwx'); v_txt := v_txt || 'secret-key ';
  exception when others then null; end;
  perform public.configure_scheduler('https://test-project.supabase.co/', 'sb_publishable_abcdefghijklmnopqrstuvwx');
  perform public.configure_scheduler('https://test-project.supabase.co', 'sb_publishable_abcdefghijklmnopqrstuvwx');
  select decrypted_secret into v_key from vault.decrypted_secrets where name = 'cron_secret';
  update public.notifications set status = 'queued' where event = 'security_alert';
  perform public.notifications_tick();                                   -- alert emails waiting, automatic sending off: the alerts job
  select url || ' ' || (body ->> 'job') || ' ' || (headers ->> 'apikey') || ' ' || (headers ->> 'x-cron-secret') into v_body
    from net.http_request_queue order by id desc limit 1;
  update public.company_settings set auto_send_messages = true where id;
  perform public.notifications_tick();                                   -- automatic sending on: the full job
  select body ->> 'job' into v_txt2 from net.http_request_queue order by id desc limit 1;
  update public.company_settings set auto_send_messages = false where id;
  update public.notifications set status = 'sent' where event = 'security_alert';
  select count(*) into v_hr from net.http_request_queue;
  perform public.notifications_tick();                                   -- nothing waiting: no call at all
  v_res := v_res || jsonb_build_array(case when v_req is null and v_n = 0 and v_txt = '' and length(v_key) = 64
      and (select count(*) from vault.secrets) = 3
      and v_body = 'https://test-project.supabase.co/functions/v1/send-notifications alerts sb_publishable_abcdefghijklmnopqrstuvwx ' || v_key
      and v_txt2 = 'send' and (select count(*) from net.http_request_queue) = v_hr
      and exists (select 1 from public.scheduled_jobs where job = 'send' and last_request_id is not null and last_status is null)
    then 'PASS T83e the scheduler calls nothing until it is configured, refuses a secret key or a wrong address, makes its own 64-character secret once, and calls the sender only when there is something to send'
    else 'FAIL T83e scheduler: ' || coalesce(v_body, 'no call') || ' / ' || coalesce(v_txt2, '-') || ' / refused badly: ' || v_txt end);

  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  set local role service_role;
  v_txt := public.check_cron_secret(v_key)::text || '/' || public.check_cron_secret(repeat('x', 64))::text || '/' || public.check_cron_secret(null)::text;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.check_cron_secret(v_key); v_txt := v_txt || '/askable';
  exception when insufficient_privilege then v_txt := v_txt || '/closed'; end;
  begin select count(*) into v_n from vault.decrypted_secrets; v_txt := v_txt || '/readable';
  exception when insufficient_privilege then v_txt := v_txt || '/sealed'; end;
  begin perform public.run_scheduled_job('send'); v_txt := v_txt || '/runnable';
  exception when insufficient_privilege then v_txt := v_txt || '/closed'; end;
  begin perform public.configure_scheduler('https://evil.example', 'sb_publishable_abcdefghijklmnopqrstuvwx'); v_txt := v_txt || '/configurable';
  exception when insufficient_privilege then v_txt := v_txt || '/closed'; end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_txt = 'true/false/false/closed/sealed/closed/closed'
    then 'PASS T83f only the server function can ask whether a scheduler secret is right; no signed-in user, a super admin included, can read the secret, run a job or point the scheduler elsewhere'
    else 'FAIL T83f scheduler secret: ' || v_txt end);

  select last_request_id into v_req from public.scheduled_jobs where job = 'send';
  insert into net._http_response (id, status_code, content) values (v_req, 500, '{"error":"queue_payment_reminders: boom"}');
  perform public.resolve_job_answers();
  update public.notifications set status = 'skipped', error = 'EMAIL_PROVIDER is not set (none): message skipped' where event = 'security_alert';
  insert into auth.mfa_factors (user_id, status) values (v_admin, 'verified');
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  v_on := public.security_alerts();
  begin update public.company_settings set alert_emails_enabled = false where id; v_txt := 'switched off without the code';
  exception when insufficient_privilege then v_txt := 'refused'; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  update public.company_settings set alert_emails_enabled = false where id;
  v_om := public.security_alerts();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  delete from auth.mfa_factors where user_id = v_admin;
  v_res := v_res || jsonb_build_array(case when
          exists (select 1 from public.scheduled_jobs where job = 'send' and last_status = 500 and last_error like '%boom%')
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'job:send:%' and e ->> 'detail' like 'Sending messages: %boom%')
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'alertmail:%' and e ->> 'detail' like 'No email service is set up yet%EMAIL_PROVIDER%')
      and not exists (select 1 from public.alert_emails where alert_key like 'alertmail:%')
      and v_txt = 'refused' and not (select alert_emails_enabled from public.company_settings where id)
      and exists (select 1 from jsonb_array_elements(v_om) e where e ->> 'key' like 'alertsoff:%' and e ->> 'severity' = 'high')
      and not exists (select 1 from jsonb_array_elements(v_om) e where e ->> 'key' like 'alertmail:%')
    then 'PASS T83g the alarm watches itself: a failing job and an unsent alert email each raise an alert; switching alert emails off needs the authenticator code and is itself an alert'
    else 'FAIL T83g self-monitoring: switch-off ' || v_txt || ', alerts ' || (select coalesce(string_agg(e ->> 'key', ', '), 'none') from jsonb_array_elements(v_on || v_om) e where e ->> 'key' ~ '^(job|alertmail|alertsoff):') end);

  -- ── T84 · delivery photos go when their job is done (038) ─────────────────
  select array_agg(id) into v_ids from (select id from public.orders order by created_at limit 5) o;
  select id into v_x4 from public.trips order by created_at limit 1;
  set local session_replication_role = replica;      -- arrange five finished orders directly; the rule is what is under test
  update public.orders set status = 'delivered', payment_status = 'paid',   delivered_at = now() - interval '200 days',  pod_photo_path = 'pod/a.jpg' where id = v_ids[1];
  update public.orders set status = 'delivered', payment_status = 'unpaid', delivered_at = now() - interval '200 days',  pod_photo_path = 'pod/b.jpg' where id = v_ids[2];
  update public.orders set status = 'delivered', payment_status = 'paid',   delivered_at = now() - interval '100 days',  pod_photo_path = 'pod/c.jpg' where id = v_ids[3];
  update public.orders set status = 'delivered', payment_status = 'unpaid', delivered_at = now() - interval '1200 days', pod_photo_path = 'pod/d.jpg' where id = v_ids[4];
  update public.orders set status = 'delivered', payment_status = 'paid',   delivered_at = now() - interval '200 days',  pod_photo_path = 'pod/e.jpg' where id = v_ids[5];
  update public.orders set pod_photo_path = null where id <> all (v_ids);
  insert into public.support_tickets (restaurant_id, order_id, subject, status, opened_by)
  select restaurant_id, id, 'Was this delivered?', 'open', v_ra from public.orders where id = v_ids[5];
  update public.trips set pre_departure_photo_path = null;
  update public.trips set status = 'closed', closed_at = now() - interval '200 days', pre_departure_photo_path = 'trip/t.jpg' where id = v_x4;
  set local session_replication_role = origin;
  select string_agg(bucket || ':' || path, ',' order by path) into v_txt from public.delivery_photos_due();
  v_res := v_res || jsonb_build_array(case when cardinality(v_ids) = 5 and v_x4 is not null and v_txt = 'delivery-pod:pod/a.jpg,delivery-pod:pod/d.jpg,trip-photos:trip/t.jpg'
    then 'PASS T84a a delivery photo is due for removal only when the order is old enough, paid and undisputed (or three years old whatever its state); a loading photo when its trip closed long enough ago'
    else 'FAIL T84a due for removal: ' || coalesce(v_txt, 'nothing') end);

  -- Counted before and after: one of these five orders may already have a photo change on record from an earlier
  -- test (orders made in one transaction share a created_at, so which five come first varies from run to run).
  select count(*) into v_num from public.audit_log where table_name = 'orders' and action = 'update' and changes ? 'pod_photo_path'
     and row_id in (v_ids[1]::text, v_ids[4]::text);
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  set local role service_role;
  v_n := public.delivery_photos_removed('delivery-pod', array['pod/a.jpg', 'pod/b.jpg', 'pod/c.jpg', 'pod/d.jpg', 'pod/e.jpg', 'pod/never-existed.jpg']);
  v_txt := '';
  begin perform public.delivery_photos_removed('product-photos', array['x.jpg']); v_txt := v_txt || 'other bucket accepted ';
  exception when others then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.delivery_photos_due(); v_txt := v_txt || 'list open ';
  exception when insufficient_privilege then null; end;
  begin perform public.delivery_photos_removed('delivery-pod', array['pod/b.jpg']); v_txt := v_txt || 'removal open ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_n = 2 and v_txt = ''
      and (select count(*) from public.orders where id in (v_ids[1], v_ids[4]) and pod_photo_path is null and pod_photo_removed_at is not null) = 2
      and (select count(*) from public.orders where id in (v_ids[2], v_ids[3], v_ids[5]) and pod_photo_path is not null and pod_photo_removed_at is null) = 3
      and (select count(*) from public.audit_log where table_name = 'orders' and action = 'update' and changes ? 'pod_photo_path' and row_id in (v_ids[1]::text, v_ids[4]::text)) = v_num + 2
    then 'PASS T84b told that six photos were deleted, the database clears only the two the rule allows, dates them and logs it; signed-in users can neither list nor clear'
    else 'FAIL T84b cleared ' || v_n || ' ' || v_txt end);

  delete from net.http_request_queue;
  perform public.files_tick();                                           -- the loading photo is still due: wake the job
  select count(*), max(body ->> 'job') into v_n, v_txt from net.http_request_queue;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  set local role service_role;
  v_hr := public.delivery_photos_removed('trip-photos', array['trip/t.jpg']);
  reset role;
  perform set_config('request.jwt.claims', '', true);
  perform public.files_tick();                                           -- nothing due: the job is left asleep
  v_res := v_res || jsonb_build_array(case when v_n = 1 and v_txt = 'tidy_files' and v_hr = 1
      and (select count(*) from net.http_request_queue) = 1
      and exists (select 1 from public.trips where id = v_x4 and pre_departure_photo_path is null and pre_departure_photo_removed_at is not null)
    then 'PASS T84c the nightly check wakes the tidy job only when a photo is due, and not again once it is gone'
    else 'FAIL T84c files_tick made ' || v_n || ' call(s) for ' || coalesce(v_txt, '-') end);

  -- ── T85 · delivery-code look-ups and driver calls leave a line (039) ───────
  perform set_config('request.jwt.claims', '', true);
  delete from public.access_log;
  delete from public.rate_limit_hits where bucket = 'delivery_contact';
  set local session_replication_role = replica;      -- arrange three orders of one driver directly; the rules are what is under test
  update public.orders set status = 'out_for_delivery', assigned_to = v_del, contact_phone = '9000000009', delivered_at = null where id = v_ids[3];
  update public.orders set status = 'delivered', assigned_to = v_del, delivered_at = now() - interval '2 hours' where id = v_ids[1];
  update public.orders set status = 'delivered', assigned_to = v_del, delivered_at = now() - interval '2 days'  where id = v_ids[2];
  insert into public.order_delivery_codes (order_id, code) values (v_ids[3], '432100')
  on conflict (order_id) do update set code = excluded.code;
  set local session_replication_role = origin;
  select r.owner_id, o.order_number into v_y1, v_y4 from public.orders o join public.restaurants r on r.id = o.restaurant_id where o.id = v_ids[3];

  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.order_delivery_codes where order_id = v_ids[3];        -- straight from the table: nothing now
  v_txt := public.reveal_delivery_code(v_ids[3]);
  v_txt := v_txt || '/' || public.reveal_delivery_code(v_ids[3]);                             -- looked up twice: two lines, not one
  begin perform public.reveal_delivery_code(v_ids[1]); v_txt := v_txt || '/after delivery';   -- delivered: there is no code to read out
  exception when others then v_txt := v_txt || '/refused after delivery'; end;
  reset role;
  v_txt2 := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.reveal_delivery_code(v_ids[3]); v_txt2 := v_txt2 || 'other-city ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.reveal_delivery_code(v_ids[3]); v_txt2 := v_txt2 || 'driver ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_y1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.reveal_delivery_code(v_ids[3]); v_txt2 := v_txt2 || 'customer ';
  exception when insufficient_privilege then null; end;
  select count(*) into v_hr from public.order_delivery_codes where order_id = v_ids[3] and code = '432100';   -- the customer still reads their own
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_n = 0 and v_txt = '432100/432100/refused after delivery' and v_txt2 = '' and v_hr = 1
      and (select count(*) from public.access_log where kind = 'view' and subject = 'delivery-code' and subject_id = v_y4 and user_id = v_admin and user_name is not null) = 2
      and (select count(*) from public.access_log) = 2
    then 'PASS T85a office staff read a delivery code only through the recorded look-up, every look-up leaves a line with who and which order, and it works only while the order is out; another city''s staff, the driver and customers are refused (the customer reads their own as before)'
    else 'FAIL T85a look-up gave ' || coalesce(v_txt, 'nothing') || '; wrongly allowed: ' || coalesce(v_txt2, '') || '; table read ' || v_n || '; lines ' || (select count(*) from public.access_log) end);

  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_json := public.delivery_contact(v_ids[3]);
  v_om   := public.delivery_contact(v_ids[3], 'whatsapp');
  begin perform public.delivery_contact(v_ids[1]); v_txt := 'given after delivery';
  exception when others then v_txt := 'refused after delivery'; end;
  select count(*) filter (where id = v_ids[3]) || '/' || count(*) filter (where id = v_ids[1]) || '/' || count(*) filter (where id = v_ids[2]) into v_body
    from public.orders where id in (v_ids[1], v_ids[2], v_ids[3]);
  reset role;
  v_txt2 := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_drv2, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.delivery_contact(v_ids[3]); v_txt2 := v_txt2 || 'another-driver ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_y1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.delivery_contact(v_ids[3]); v_txt2 := v_txt2 || 'customer ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.orders where id in (v_ids[1], v_ids[2], v_ids[3]);
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_json ->> 'phone' = '9000000009' and v_om ->> 'phone' = '9000000009' and v_txt = 'refused after delivery' and v_txt2 = ''
      and (select count(*) from public.access_log where user_id = v_del and user_role = 'driver' and subject = 'contact-call' and subject_id = v_y4) = 1
      and (select count(*) from public.access_log where user_id = v_del and subject = 'contact-whatsapp' and subject_id = v_y4) = 1
    then 'PASS T85b the assigned driver gets the customer''s number only while the order is out for delivery, each Call or WhatsApp tap leaves a line, and nobody else can ask'
    else 'FAIL T85b contact: ' || coalesce(v_json::text, '') || ' ' || v_txt || '; wrongly allowed: ' || v_txt2 end);
  v_res := v_res || jsonb_build_array(case when v_body = '1/1/0' and v_n = 3
    then 'PASS T85c a driver sees an assigned order until 24 hours after delivery and not after; office staff still see all of them'
    else 'FAIL T85c driver sees out/2h/2d = ' || coalesce(v_body, '') || ', staff see ' || v_n end);

  insert into public.access_log (user_id, user_name, user_role, kind, subject, subject_id, created_at)
  select v_pick, 'Helpful Picker', 'picker', 'view', 'delivery-code', 'ORD-' || g, date_trunc('hour', now()) + interval '4 minutes' from generate_series(1, 5) g;
  insert into public.access_log (user_id, user_name, user_role, kind, subject, subject_id, created_at)
  select v_drv2, 'Busy Driver', 'driver', 'view', 'contact-call', 'ORD-' || g, date_trunc('hour', now()) + interval '5 minutes' from generate_series(1, 15) g;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_on := public.security_alerts();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when
          exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'codeviews:%' and e ->> 'severity' = 'high' and e ->> 'detail' like '5 %Helpful Picker%')
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'calls:%' and e ->> 'severity' = 'medium' and e ->> 'detail' like '15 %Busy Driver%')
    then 'PASS T85d five delivery codes looked up by one person in an hour, or fifteen customer numbers opened by one driver, each raise an alert naming them'
    else 'FAIL T85d alerts: ' || (select coalesce(string_agg(e ->> 'key', ', '), 'none') from jsonb_array_elements(v_on) e where e ->> 'key' ~ '^(codeviews|calls):') end);

  -- ── T86 · deleting old records, on purpose and on record (040) ────────────
  delete from public.rate_limit_hits where bucket = 'retention';
  delete from net.http_request_queue;
  select id into v_y2 from public.restaurants where owner_id = v_ra;
  select id into v_y5 from public.restaurants where owner_id = v_rb;
  set local session_replication_role = replica;      -- dates are what is under test, so write them directly
  insert into public.support_tickets (restaurant_id, subject, status, opened_by, created_at, updated_at, last_message_at) values
    (v_y2, 'Old and closed: my number is 9000000001', 'closed', v_ra, now() - interval '500 days', now() - interval '500 days', now() - interval '500 days'),
    (v_y2, 'Closed last week',                        'closed', v_ra, now() - interval '7 days',   now() - interval '7 days',   now() - interval '7 days'),
    (v_y2, 'Old but still open',                      'open',   v_ra, now() - interval '500 days', now() - interval '500 days', now() - interval '500 days');
  insert into public.ticket_messages (ticket_id, author_id, body, created_at)
  select t.id, v_ra, 'message ' || g, now() - interval '500 days' from public.support_tickets t, generate_series(1, 2) g where t.subject like 'Old and closed%';
  insert into public.notifications (event, channel, to_address, body, status, created_at) values
    ('order_placed', 'sms', '919000000002', 'old and sent',       'sent',   now() - interval '500 days'),
    ('order_placed', 'sms', '919000000003', 'old but never sent', 'queued', now() - interval '500 days');
  update public.restaurants set created_at = now() - interval '800 days', fssai_doc_path = id::text || '/fssai.pdf', gst_doc_path = id::text || '/gst.pdf' where id = v_y5;
  update public.orders set created_at = now() - interval '500 days' where restaurant_id = v_y5;                                                                          -- last ordered sixteen months ago
  update public.restaurants set created_at = now() - interval '800 days', fssai_doc_path = id::text || '/fssai.jpg' where id = v_y2;                                      -- ordered today
  insert into public.login_attempts (email_hash, succeeded, created_at) values ('old', false, now() - interval '500 days');
  insert into public.client_errors (message, created_at) values ('an old fault', now() - interval '500 days');
  insert into public.access_log (user_id, kind, subject, created_at) values (v_admin, 'view', 'customers', now() - interval '500 days');
  set local session_replication_role = origin;
  insert into public.support_tickets (restaurant_id, subject, status, opened_by) values (v_y2, 'A subject the change log must not keep 4242', 'open', v_ra);

  v_txt := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  begin perform public.retention_preview('tickets', v_today - 365); v_txt := v_txt || 'city-manager-counted ';
  exception when insufficient_privilege then null; end;
  begin perform public.retention_delete('tickets', v_today - 365, 1); v_txt := v_txt || 'city-manager-deleted ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  begin perform public.retention_preview('tickets', v_today - 200); v_txt := v_txt || 'too-recent ';
  exception when others then if sqlerrm not like '%kept for at least 365 days%' then v_txt := v_txt || 'odd-message '; end if; end;
  begin perform public.retention_preview('documents', v_today - 364); v_txt := v_txt || 'a-day-short ';
  exception when others then if sqlerrm not like '%kept for at least 365 days%' then v_txt := v_txt || 'odd-message '; end if; end;
  begin perform public.retention_preview('logs', v_today - 300); v_txt := v_txt || 'logs-too-recent ';
  exception when others then if sqlerrm not like '%kept for at least 365 days%' then v_txt := v_txt || 'odd-message '; end if; end;
  begin perform public.retention_preview('orders', v_today - 3650); v_txt := v_txt || 'orders-offered ';
  exception when others then null; end;
  begin perform public.retention_preview('audit_log', v_today - 3650); v_txt := v_txt || 'change-log-offered ';
  exception when others then null; end;
  v_json := public.retention_preview('tickets', v_today - 365);
  v_om   := public.retention_preview('messages', v_today - 365);
  v_on   := public.retention_preview('documents', v_today - 365);
  v_stats := public.retention_preview('logs', v_today - 365);
  begin perform public.retention_delete('tickets', v_today - 365, 1); v_txt := v_txt || 'deleted-with-password-alone ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_txt = ''
      and (v_json ->> 'records')::int = 1 and (v_json ->> 'ticket_messages')::int = 2 and (v_om ->> 'records')::int = 1
      and (v_on ->> 'records')::int = 2 and (v_on ->> 'customers')::int = 1
      and (v_stats ->> 'records')::int = 3 and (v_stats ->> 'sign_ins')::int = 1 and (v_stats ->> 'app_errors')::int = 1 and (v_stats ->> 'views_and_exports')::int = 1
      and (select count(*) from public.support_tickets where subject like 'Old and closed%') = 1
    then 'PASS T86a the delete tool counts first, for a super admin only, and takes nothing younger than a year: closed tickets, sent messages, documents of customers idle since the date, log lines; never orders or the change log; and it deletes nothing without the authenticator code'
    else 'FAIL T86a ' || v_txt || coalesce(v_json::text, '') || coalesce(v_om::text, '') || coalesce(v_on::text, '') || coalesce(v_stats::text, '') end);

  select count(*) into v_num from public.audit_log where table_name = 'support_tickets' and action = 'delete';
  v_txt := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  begin perform public.retention_delete('tickets', v_today - 365, 7); v_txt := v_txt || 'wrong-count-accepted ';
  exception when others then if sqlerrm not like '%changed since you counted%' then v_txt := v_txt || 'odd-message '; end if; end;
  v_json := public.retention_delete('tickets', v_today - 365, 1);
  v_om   := public.retention_delete('messages', v_today - 365, 1);
  v_on   := public.security_alerts();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_txt = '' and (v_json ->> 'deleted')::int = 1 and (v_om ->> 'deleted')::int = 1
      and not exists (select 1 from public.support_tickets where subject like 'Old and closed%')
      and not exists (select 1 from public.ticket_messages where body like 'message %')
      and (select count(*) from public.support_tickets where subject in ('Closed last week', 'Old but still open')) = 2
      and not exists (select 1 from public.notifications where body = 'old and sent')
      and exists (select 1 from public.notifications where body = 'old but never sent' and status = 'queued')
      and (select count(*) from public.audit_log where table_name = 'support_tickets' and action = 'delete') = v_num
      and not exists (select 1 from public.audit_log where changes::text like '%Old and closed: my number%')
      and not exists (select 1 from public.audit_log where changes::text like '%must not keep 4242%')
      and exists (select 1 from public.audit_log where table_name = 'support_tickets' and action = 'insert' and changes ? 'status' and not changes ? 'subject')
      and (select count(*) from public.audit_log where table_name = 'retention' and action = 'delete' and changed_by = v_admin
                                                   and changes ->> 'event' = 'purged' and (changes ->> 'count')::int = 1) = 2
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'purge:%' and e ->> 'severity' = 'high'
                                                                and e ->> 'detail' like '1 closed support ticket(s) from before %')
    then 'PASS T86b with the code and the matching count, exactly the old closed ticket and the old sent message go; open, recent and unsent ones stay; the change log gets one line saying who and how many, no copy of what was deleted (a ticket''s subject is never written into it), and an alert is raised'
    else 'FAIL T86b ' || v_txt || coalesce(v_json::text, '') || coalesce(v_om::text, '') end);

  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  v_json := public.retention_delete('documents', v_today - 365, 2);
  reset role;
  perform set_config('request.jwt.claims', '', true);
  select string_agg(bucket || ':' || path, ',' order by path) into v_txt from public.delivery_photos_due() where bucket = 'customer-documents';
  select count(*) into v_x1 from net.http_request_queue where body ->> 'job' = 'tidy_files';
  update public.restaurants set fssai_doc_path = id::text || '/fssai.pdf' where id = v_y5;      -- the customer uploads a licence again, same file name
  select string_agg(path, ',' order by path) into v_txt2 from public.delivery_photos_due() where bucket = 'customer-documents';
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  set local role service_role;
  v_x2 := public.delivery_photos_removed('customer-documents', array[v_y5::text || '/gst.pdf', v_y2::text || '/fssai.jpg']);   -- the second was never on a waiting list
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'deleted')::int = 2
      and v_txt = 'customer-documents:' || v_y5 || '/fssai.pdf,customer-documents:' || v_y5 || '/gst.pdf' and v_x1 = 1
      and v_txt2 = v_y5 || '/gst.pdf' and v_x2 = 1
      and exists (select 1 from public.restaurants where id = v_y5 and fssai_doc_path = v_y5 || '/fssai.pdf' and gst_doc_path is null and docs_removal_paths is null)
      and exists (select 1 from public.restaurants where id = v_y2 and fssai_doc_path = v_y2 || '/fssai.jpg' and docs_removal_paths is null)
    then 'PASS T86c documents of an idle customer are taken off the account at once and handed to the file worker, which is woken; a customer who ordered recently keeps theirs; a file uploaded again in the meantime is never removed; the worker can strike off only what was on a waiting list'
    else 'FAIL T86c due: ' || coalesce(v_txt, 'none') || ' then ' || coalesce(v_txt2, 'none') || ', calls ' || v_x1 || ', struck off ' || coalesce(v_x2, -1) end);

  update public.restaurants set docs_removal_paths = array[fssai_doc_path] where id = v_y5;      -- a waiting entry that is now the customer's new file
  delete from net.http_request_queue;
  perform public.files_tick();
  select count(*) into v_num from public.audit_log;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  v_json := public.retention_delete('logs', v_today - 365, 3);
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'deleted')::int = 3
      and exists (select 1 from public.restaurants where id = v_y5 and docs_removal_paths is null and fssai_doc_path is not null)
      and (select count(*) from net.http_request_queue) = 0
      and not exists (select 1 from public.login_attempts where email_hash = 'old')
      and not exists (select 1 from public.client_errors where message = 'an old fault')
      and not exists (select 1 from public.access_log where created_at < now() - interval '365 days')
      and exists (select 1 from public.access_log where subject = 'delivery-code')
      and (select count(*) from public.audit_log) = v_num + 1
    then 'PASS T86d log lines over a year old can be deleted and younger ones cannot; the change log only ever grows; the nightly run forgets a waiting file the customer has replaced, without waking the worker'
    else 'FAIL T86d deleted ' || coalesce(v_json::text, '') || ', change log grew by ' || ((select count(*) from public.audit_log) - v_num) end);

  -- ── T87 · which addresses the app is opened from (041) ────────────────────
  delete from public.rate_limit_hits where bucket = 'site_address';
  delete from public.site_addresses;
  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  perform set_config('request.headers', '{"origin":"https://www.freshsupply.dpdns.org","cf-connecting-ip":"203.0.113.40"}', true);
  perform public.note_site_address();
  perform public.note_site_address();
  perform set_config('request.headers', '{"origin":"https://abc123.fresh-supply.pages.dev","cf-connecting-ip":"203.0.113.40"}', true);
  perform public.note_site_address();
  perform set_config('request.headers', '{"origin":"http://localhost:8080","cf-connecting-ip":"203.0.113.40"}', true);
  perform public.note_site_address();
  perform set_config('request.headers', '{"origin":"https://Fresh-Supply.Evil.example","cf-connecting-ip":"203.0.113.66"}', true);
  perform public.note_site_address();                                                -- a copy of the site on somebody else's address
  perform public.record_login_attempt('someone@example.com', false, 'restaurant');   -- …and a sign-in on it, with the first call stripped out
  perform set_config('request.headers', '{"origin":"null","cf-connecting-ip":"203.0.113.66"}', true);
  perform public.note_site_address();
  perform set_config('request.headers', '{"origin":"javascript:alert(1)","cf-connecting-ip":"203.0.113.66"}', true);
  perform public.note_site_address();
  perform set_config('request.headers', json_build_object('origin', 'https://' || repeat('a', 300) || '.example', 'cf-connecting-ip', '203.0.113.66')::text, true);
  perform public.note_site_address();
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.66"}', true);
  perform public.note_site_address();                                                -- no address at all: a script, not a browser
  begin select count(*) into v_n from public.site_addresses; v_txt := 'readable by a visitor';
  exception when insufficient_privilege then v_txt := 'closed'; end;
  reset role;
  perform set_config('request.headers', '', true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_on := public.security_alerts();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_txt = 'closed' and (select count(*) from public.site_addresses) = 4
      and (select count(*) from public.site_addresses where public.host_is_ours(host) and last_ip is null and hits = 1) = 3
      and exists (select 1 from public.site_addresses where origin = 'https://fresh-supply.evil.example' and host = 'fresh-supply.evil.example'
                                                         and hits = 2 and last_ip = '203.0.113.66')
      and (select count(*) from jsonb_array_elements(v_on) e where e ->> 'key' like 'foreign:%') = 1
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' = 'foreign:https://fresh-supply.evil.example' and e ->> 'severity' = 'high'
                                                                and e ->> 'detail' like 'https://fresh-supply.evil.example, 2 time(s)%')
    then 'PASS T87a the app writes down every address it is opened from: its own (and preview and local ones) quietly, a stranger''s with an alert - also when only a sign-in on the copy gives it away; nonsense is ignored and visitors cannot read the list'
    else 'FAIL T87a addresses: ' || (select coalesce(string_agg(origin || ' x' || hits, ', '), 'none') from public.site_addresses) || ' (' || v_txt || ')' end);

  perform set_config('request.jwt.claims', '{}', true);
  set local role anon;
  for v_n in 1..25 loop
    perform set_config('request.headers', json_build_object('origin', 'https://copy' || v_n || '.example', 'cf-connecting-ip', '198.51.100.' || v_n)::text, true);
    perform public.note_site_address();
  end loop;
  for v_n in 1..30 loop                                                             -- one address hammering from one network
    perform set_config('request.headers', '{"origin":"https://loud.example","cf-connecting-ip":"198.51.100.200"}', true);
    perform public.note_site_address();
  end loop;
  reset role;
  perform set_config('request.headers', '', true);
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when (select count(*) from public.site_addresses where not public.host_is_ours(host)) = 20
      and not exists (select 1 from public.site_addresses where origin = 'https://loud.example')
    then 'PASS T87b the list cannot be flooded: no more than twenty new strangers a day are written down'
    else 'FAIL T87b strangers written down: ' || (select count(*) from public.site_addresses where not public.host_is_ours(host)) end);

  insert into auth.mfa_factors (user_id, status) values (v_admin, 'verified');
  v_txt := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  begin update public.company_settings set site_hosts = site_hosts || array['fresh-supply.evil.example'] where id; v_txt := v_txt || 'changed-without-the-code ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  begin update public.company_settings set site_hosts = array['https://www.example.com/'] where id; v_txt := v_txt || 'malformed-accepted ';
  exception when check_violation then null; end;
  begin update public.company_settings set site_hosts = '{}'::text[] where id; v_txt := v_txt || 'empty-accepted ';
  exception when check_violation then null; end;
  update public.company_settings set site_hosts = site_hosts || array['fresh-supply.evil.example'] where id;
  v_on := public.security_alerts();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  delete from auth.mfa_factors where user_id = v_admin;
  v_res := v_res || jsonb_build_array(case when v_txt = ''
      and not exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' = 'foreign:https://fresh-supply.evil.example')
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'foreign:https://copy%')
    then 'PASS T87c the list of your own addresses takes well-formed names only, changing it needs the authenticator code, and an address added to it stops being reported'
    else 'FAIL T87c ' || v_txt end);
  update public.company_settings set site_hosts = array_remove(site_hosts, 'fresh-supply.evil.example') where id;

  -- ── T88 · tripwires (041) ─────────────────────────────────────────────────
  delete from public.rate_limit_hits where bucket = 'service_credential';
  select count(*) into v_num from public.audit_log where table_name = 'service_credentials';
  v_txt := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  begin perform public.save_service_credential('x', 'AKIAEXAMPLEDECOY0000'); v_txt := v_txt || 'city-manager-saved ';
  exception when insufficient_privilege then null; end;
  begin perform public.service_credential_list(); v_txt := v_txt || 'city-manager-listed ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  v_y3 := public.save_service_credential('  Backup key  ', 'AKIAEXAMPLEDECOY0001 wJalrEXAMPLEnotARealKey0000000000000000000');
  begin perform public.save_service_credential('Too short', 'abc'); v_txt := v_txt || 'short-accepted ';
  exception when others then null; end;
  v_json := public.service_credential_list();
  begin select count(*) into v_n from public.service_credentials; v_txt := v_txt || 'table-readable ';
  exception when insufficient_privilege then null; end;
  begin perform public.remove_service_credential(v_y3); v_txt := v_txt || 'removed-with-password-alone ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when v_txt = '' and jsonb_array_length(v_json) = 1
      and v_json -> 0 ->> 'name' = 'Backup key' and v_json::text not like '%AKIA%' and not (v_json -> 0 ? 'credential')
      and (select count(*) from public.service_credentials where credential like 'AKIAEXAMPLEDECOY0001%') = 1
      and (select count(*) from public.audit_log where table_name = 'service_credentials') = v_num + 1
      and not exists (select 1 from public.audit_log where changes::text like '%AKIAEXAMPLE%')
    then 'PASS T88a a tripwire is stored by a super admin only, is never shown again or copied into the change log, and cannot be read or removed with a password alone'
    else 'FAIL T88a ' || v_txt || coalesce(v_json::text, '') end);

  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  perform public.remove_service_credential(v_y3);
  v_on := public.security_alerts();
  reset role;
  perform set_config('request.jwt.claims', '', true);
  v_res := v_res || jsonb_build_array(case when not exists (select 1 from public.service_credentials)
      and exists (select 1 from jsonb_array_elements(v_on) e where e ->> 'key' like 'storedkey:%' and e ->> 'severity' = 'high'
                                                                and e ->> 'title' = 'A stored key was removed' and e ->> 'detail' like 'Backup key%')
      and not exists (select 1 from pg_catalog.pg_proc p where p.pronamespace = 'public'::regnamespace and p.prosrc ~* '(decoy|canary|tripwire|honeypot)')
      and coalesce(obj_description('public.service_credentials'::regclass), '') = ''
    then 'PASS T88b removing a tripwire needs the authenticator code and raises an alert naming it; nothing stored in the database says what the table is for'
    else 'FAIL T88b ' || coalesce((select string_agg(p.proname, ', ') from pg_catalog.pg_proc p where p.pronamespace = 'public'::regnamespace and p.prosrc ~* '(decoy|canary|tripwire|honeypot)'), '') end);

  -- ── T89 · the daily summary, and the website pages (041-042) ──────────────
  delete from public.alert_emails where alert_key like 'summary:%';
  delete from public.notifications where event = 'security_alert';
  delete from public.rate_limit_hits where bucket = 'summary_now';
  update public.company_settings set daily_summary_enabled = false, daily_summary_hour = 0 where id;
  v_n := public.queue_daily_summary();                                                -- switched off: nothing
  v_hr := extract(hour from now() at time zone 'Asia/Kolkata')::int;
  update public.company_settings set daily_summary_enabled = true, daily_summary_hour = least(v_hr + 1, 23) where id;
  v_x1 := case when v_hr < 23 then public.queue_daily_summary() else 0 end;           -- on, but the hour has not come yet
  update public.company_settings set daily_summary_hour = v_hr where id;
  v_x2 := public.queue_daily_summary();                                               -- the hour has come: one email each
  v_x3 := public.queue_daily_summary();                                               -- and only once a day
  select count(*), min(n.subject), min(n.body), bool_and(n.channel = 'email' and n.status = 'queued' and n.to_address = u.email)
    into v_num, v_txt, v_body, v_b1
  from public.notifications n join auth.users u on u.id = n.user_id where n.event = 'security_alert';
  v_res := v_res || jsonb_build_array(case when v_n = 0 and v_x1 = 0 and v_x2 = 1 and v_x3 = 0 and v_b1
      and v_num = (select count(*) from public.profiles p join auth.users u on u.id = p.id where p.role = 'admin' and p.team_role = 'super_admin' and p.is_active and u.email is not null)
      and v_txt like '%: daily summary for %' and v_body like 'Daily summary for %' and v_body like '%Activity%' and v_body like '%- Uses of the delete tool: 4%'
      and v_body like '%- Sign-ins: %' and v_body like '%Behind the scenes%' and v_body ~ '\n- Serious: [A-Z][^\n]* \([0-9]{1,2} [A-Z][a-z]{2}, [0-9]{2}:[0-9]{2}\)\n' and v_body ~ '\.\.\.and [0-9]+ more'
      and v_body !~ '@' and v_body !~ '₹' and v_body !~* 'https?://' and v_body not like '%evil.example%' and v_body not like '%Helpful Picker%'
      and exists (select 1 from public.alert_emails where alert_key = 'summary:' || to_char(now() at time zone 'Asia/Kolkata', 'YYYY-MM-DD') and severity = 'summary')
    then 'PASS T89a the daily summary goes once a day, from the chosen hour, as one email to each active super admin; it carries counts and alert titles only: no names, addresses, amounts or links'
    else 'FAIL T89a queued ' || v_n || '/' || v_x1 || '/' || v_x2 || '/' || v_x3 || ' emails ' || v_num || ': ' || left(coalesce(v_body, 'none'), 600) end);

  insert into public.alert_dismissals (alert_key, dismissed_by)
  select a ->> 'key', v_admin from jsonb_array_elements(public.security_alerts_all(2)) a on conflict (alert_key) do nothing;
  update public.scheduled_jobs set last_status = 200, last_error = null;
  v_json := public.daily_summary_text();
  update public.scheduled_jobs set last_status = 500, last_error = 'boom', last_run_at = now() where job = 'send';
  insert into public.alert_dismissals (alert_key, dismissed_by)
  select a ->> 'key', v_admin from jsonb_array_elements(public.security_alerts_all(2)) a on conflict (alert_key) do nothing;
  v_om := public.daily_summary_text();
  v_res := v_res || jsonb_build_array(case when (v_json ->> 'quiet')::boolean and v_json ->> 'subject' like '%, all quiet'
      and v_json ->> 'body' like '%All quiet: no new security alerts.%' and v_json ->> 'body' like '%Sending messages: last ran %, fine%'
      and not (v_om ->> 'quiet')::boolean and v_om ->> 'subject' like '%, a background job is failing' and v_om ->> 'body' like '%FAILED%' and v_om ->> 'body' not like '%boom%'
    then 'PASS T89b a day with nothing to report says "All quiet" in so many words; a failing background job is not a quiet day'
    else 'FAIL T89b ' || coalesce(v_json ->> 'subject', '') || ' / ' || coalesce(v_om ->> 'subject', '') end);

  delete from public.notifications where event = 'security_alert';
  delete from net.http_request_queue;
  delete from public.alert_emails where alert_key like 'summary:%';
  update public.company_settings set auto_send_messages = false, alert_emails_enabled = false where id;
  perform public.notifications_tick();                                                -- the tick queues today's summary and wakes the sender for it
  select count(*) into v_x1 from public.notifications where event = 'security_alert' and status = 'queued' and subject like '%daily summary%';
  select count(*), max(body ->> 'job') into v_x2, v_txt2 from net.http_request_queue;
  v_txt := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.daily_summary_preview(); v_txt := v_txt || 'city-manager-read ';
  exception when insufficient_privilege then null; end;
  begin perform public.send_daily_summary_now(); v_txt := v_txt || 'city-manager-sent ';
  exception when insufficient_privilege then null; end;
  reset role;
  insert into auth.mfa_factors (user_id, status) values (v_admin, 'verified');
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  set local role authenticated;
  v_json := public.daily_summary_preview();
  v_key := public.send_daily_summary_now()::text;
  v_om := public.alert_email_status();
  begin update public.company_settings set daily_summary_enabled = false where id; v_txt := v_txt || 'switched-off-without-the-code ';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  delete from auth.mfa_factors where user_id = v_admin;
  v_res := v_res || jsonb_build_array(case when v_txt = '' and v_x1 >= 1 and v_x2 = 1 and v_txt2 = 'alerts'
      and v_json ->> 'body' like 'Daily summary for %'
      and exists (select 1 from public.notifications where id = v_key::uuid and to_address = 'admin@test.local' and subject like '%daily summary%')
      and (v_om ->> 'summary_enabled')::boolean and (v_om ->> 'summary_hour')::int = v_hr and v_om ->> 'summary_last' is not null
      and (select daily_summary_enabled from public.company_settings where id)
    then 'PASS T89c the five-minute run queues the summary and wakes the sender; only a super admin can read it or send it to themselves; switching it off needs the authenticator code'
    else 'FAIL T89c ' || v_txt || 'queued ' || v_x1 || ', calls ' || v_x2 || ' ' || coalesce(v_txt2, '-') || ' ' || coalesce(v_om::text, '') end);
  update public.company_settings set daily_summary_enabled = false where id;

  select count(*) into v_n from public.content_pages where position('\n' in body) > 0;
  select (length(body) - length(replace(body, '## Ownership and copying', ''))) / length('## Ownership and copying') into v_x1 from public.content_pages where slug = 'terms';
  select count(*) into v_x2 from public.content_pages where slug in ('about', 'terms', 'privacy', 'refund-policy') and position(E'\n\n' in body) > 0;
  v_res := v_res || jsonb_build_array(case when v_n = 0 and v_x1 = 1 and v_x2 = 4
      and exists (select 1 from public.content_pages where slug = 'terms' and body like '%All rights reserved.%' and body like '%artificial-intelligence%')
    then 'PASS T89d the website pages hold real line breaks (no stray "\n"), and the Terms page has its ownership section exactly once'
    else 'FAIL T89d pages with a stray \n: ' || v_n || ', ownership sections: ' || coalesce(v_x1, 0) || ', pages with paragraphs: ' || v_x2 end);

  -- ── T90 · one super admin removes another person's authenticator (043) ────
  -- The way back in for someone who lost their phone, without the Supabase dashboard. The helper needs their own
  -- code: if a password alone could do this, one stolen password would undo two-step login for every account.
  delete from auth.mfa_factors where user_id in (v_cm, v_admin);
  update public.profiles set full_name = 'Meera Rao' where id = v_cm and coalesce(trim(full_name), '') = '';
  insert into auth.mfa_factors (user_id, status) values (v_admin, 'verified'), (v_cm, 'verified'), (v_cm, 'unverified');
  delete from auth.sessions where user_id = v_cm;
  insert into auth.sessions (user_id, aal) values (v_cm, 'aal2'), (v_cm, 'aal1');
  insert into auth.sessions (user_id, aal) values (v_admin, 'aal2') returning id::text into v_txt2;   -- the helper's own session
  select count(*) into v_x1 from auth.sessions where user_id = v_admin;
  delete from public.rate_limit_hits where bucket = 'two_step_recovery';
  v_txt := '';
  perform set_config('request.headers', '', true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_cm, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  set local role authenticated;
  begin perform public.remove_two_step_for(v_admin); v_txt := v_txt || 'a-city-manager-removed-one ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'other-error '; end;
  begin perform public.two_step_users(); v_txt := v_txt || 'a-city-manager-saw-who-has-it ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'other-error '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal1', 'session_id', v_txt2)::text, true);
  set local role authenticated;
  begin perform public.remove_two_step_for(v_cm); v_txt := v_txt || 'a-password-alone-was-enough ';
  exception when insufficient_privilege then if sqlerrm not like '%needs your own%' then v_txt := v_txt || 'odd-message '; end if; when others then v_txt := v_txt || 'other-error '; end;
  reset role;
  -- A super admin with no authenticator at all passes the ordinary gate (two_step_ok). Not this one: neither with a
  -- password alone, nor with a token that still says "code entered" from before their own authenticator was removed.
  delete from auth.mfa_factors where user_id = v_admin;
  set local role authenticated;
  if not public.two_step_ok() then v_txt := v_txt || 'the-ordinary-gate-changed '; end if;
  begin perform public.remove_two_step_for(v_cm); v_txt := v_txt || 'an-account-without-two-step-could ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'other-error '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2', 'session_id', v_txt2)::text, true);
  set local role authenticated;
  begin perform public.remove_two_step_for(v_cm); v_txt := v_txt || 'a-leftover-token-could ';
  exception when insufficient_privilege then if sqlerrm not like '%needs your own%' then v_txt := v_txt || 'odd-leftover-message '; end if; when others then v_txt := v_txt || 'other-error '; end;
  reset role;
  insert into auth.mfa_factors (user_id, status) values (v_admin, 'verified');
  -- A token outlives its session by up to an hour. An ended session, or somebody else's, is refused here at once.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2', 'session_id', gen_random_uuid())::text, true);
  set local role authenticated;
  begin perform public.remove_two_step_for(v_cm); v_txt := v_txt || 'an-ended-session-could ';
  exception when insufficient_privilege then if sqlerrm not like '%has been ended%' then v_txt := v_txt || 'odd-ended-message '; end if; when others then v_txt := v_txt || 'other-error '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2',
            'session_id', (select id from auth.sessions where user_id = v_cm limit 1))::text, true);
  set local role authenticated;
  begin perform public.remove_two_step_for(v_cm); v_txt := v_txt || 'another-persons-session-could ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'other-error '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated', 'aal', 'aal2', 'session_id', v_txt2)::text, true);
  set local role authenticated;
  begin perform public.remove_two_step_for(v_admin); v_txt := v_txt || 'on-yourself ';
  exception when others then if sqlerrm not like '%someone else%' then v_txt := v_txt || 'odd-self-message '; end if; end;
  begin perform public.remove_two_step_for(gen_random_uuid()); v_txt := v_txt || 'for-nobody ';
  exception when others then if sqlerrm not like '%not found%' then v_txt := v_txt || 'odd-unknown-message '; end if; end;
  begin perform public.remove_two_step_for(v_pick); v_txt := v_txt || 'with-nothing-to-remove ';
  exception when others then if sqlerrm not like '%has no two-step login set up%' then v_txt := v_txt || 'odd-none-message '; end if; end;
  reset role;
  select count(*) into v_n from auth.mfa_factors where user_id = v_cm;
  v_res := v_res || jsonb_build_array(case when v_txt = '' and v_n = 2
      and (select count(*) from auth.sessions where user_id = v_cm) = 2
      and not exists (select 1 from public.audit_log where table_name = 'two_step' and changes ->> 'by_other' = 'true')
      and not exists (select 1 from public.rate_limit_hits where bucket = 'two_step_recovery')
    then 'PASS T90a removing someone else''s authenticator is refused for anyone but a super admin; for a super admin with a password alone, with no authenticator of their own (even on a token from before it went) or on an ended session; on yourself; and when there is nothing to remove. A refusal changes nothing'
    else 'FAIL T90a ' || v_txt || '(factors left ' || v_n || ')' end);

  set local role authenticated;
  select public.two_step_users() into v_json;
  begin select public.remove_two_step_for(v_cm) into v_row;
  exception when others then v_row := jsonb_build_object('refused', sqlerrm); end;
  select public.two_step_users() into v_stats;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_json @> to_jsonb(array[v_cm, v_admin]) and not v_stats @> to_jsonb(array[v_cm]) and v_stats @> to_jsonb(array[v_admin])
      and not exists (select 1 from auth.mfa_factors where user_id = v_cm)
      and not exists (select 1 from auth.sessions where user_id = v_cm)
      and (select count(*) from auth.sessions where user_id = v_admin) = v_x1
      and exists (select 1 from auth.mfa_factors where user_id = v_admin and status = 'verified')
      and (v_row ->> 'sessions_ended')::int = 2 and v_row ->> 'name' = (select full_name from public.profiles where id = v_cm)
      and (select count(*) from public.audit_log where table_name = 'two_step' and row_id = v_cm::text and action = 'delete' and changed_by = v_admin
              and changed_by_name is not null and changes ->> 'event' = 'removed' and changes ->> 'by_other' = 'true'
              and changes ->> 'for' = (select full_name from public.profiles where id = v_cm) and changes ->> 'sessions_ended' = '2') = 1
    then 'PASS T90b a super admin who entered their own code removes another person''s authenticator: every factor of theirs goes, they are signed out everywhere, nobody else is touched, and one line in the change log names both people'
    else 'FAIL T90b result ' || coalesce(v_row::text, 'null') || ', factors ' || (select count(*) from auth.mfa_factors where user_id = v_cm) || ', sessions ' || (select count(*) from auth.sessions where user_id = v_cm) end);

  -- The alert names both people; removing your own (asked for with your own code) keeps its old wording.
  set local role authenticated;
  perform public.record_two_step_event('removed');
  reset role;
  v_json := public.security_alerts_all(1);
  select count(*) into v_n from jsonb_array_elements(v_json) a
   where a ->> 'key' like 'twostep:%' and a ->> 'severity' = 'high'
     and a ->> 'title' = 'A super admin removed someone else''s two-step login'
     and a ->> 'detail' like (select full_name from public.profiles where id = v_cm) || ' — by ' || (select full_name from public.profiles where id = v_admin) || '.%'
     and a ->> 'detail' like '%password alone%';
  select count(*) into v_x2 from jsonb_array_elements(v_json) a
   where a ->> 'key' like 'twostep:%' and a ->> 'title' = 'Two-step login was removed from an account'
     and a ->> 'detail' = (select full_name from public.profiles where id = v_admin);
  v_res := v_res || jsonb_build_array(case when v_n = 1 and v_x2 = 1
    then 'PASS T90c the alert for it is serious and names whose two-step login was removed and by whom; removing your own keeps its own alert'
    else 'FAIL T90c alerts naming both: ' || v_n || ', own-removal alerts: ' || v_x2 end);

  -- Five an hour. The sixth is refused and removes nothing.
  v_txt := '';
  for v_i in 1..4 loop
    insert into auth.mfa_factors (user_id, status) values (v_cm, 'verified');
    set local role authenticated;
    begin perform public.remove_two_step_for(v_cm);
    exception when others then v_txt := v_txt || 'removal ' || v_i + 1 || ' refused: ' || sqlerrm || ' '; end;
    reset role;
  end loop;
  insert into auth.mfa_factors (user_id, status) values (v_cm, 'verified');
  set local role authenticated;
  begin perform public.remove_two_step_for(v_cm); v_txt := v_txt || 'a-sixth-went-through ';
  exception when others then if sqlerrm not like '%Wait a while%' then v_txt := v_txt || 'odd-message: ' || sqlerrm; end if; end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = '' and (select count(*) from auth.mfa_factors where user_id = v_cm) = 1
      and (select count(*) from public.audit_log where table_name = 'two_step' and changes ->> 'by_other' = 'true') = 5
      and not has_function_privilege('anon', 'public.remove_two_step_for(uuid)', 'execute')
      and not has_function_privilege('anon', 'public.two_step_users()', 'execute')
    then 'PASS T90d five removals an hour and no more; a visitor with no login can call neither function'
    else 'FAIL T90d ' || v_txt || ' left: ' || (select count(*) from auth.mfa_factors where user_id = v_cm) end);
  delete from auth.mfa_factors where user_id in (v_cm, v_admin);
  delete from auth.sessions where user_id = v_cm or id::text = v_txt2;
  delete from public.rate_limit_hits where bucket = 'two_step_recovery';
  perform set_config('request.jwt.claims', '', true);

  -- ── T91 · a delivery code that cannot be guessed (044) ────────────────────
  -- Two orders are put out for delivery by hand, with known codes, so the tests can say exactly what is wrong
  -- and what is right. The stage is set with the app's rules and the change log switched off.
  select array_agg(id) into v_ids from (select id from public.orders where city_id = v_city order by created_at, id limit 2) o;
  set local session_replication_role = replica;
  update public.orders set status = 'out_for_delivery', assigned_to = v_del, payment_method = 'credit', payment_status = 'unpaid',
         delivered_at = null where id = any(v_ids);
  delete from public.order_delivery_codes where order_id = any(v_ids);
  insert into public.order_delivery_codes (order_id, code) values (v_ids[1], '135790'), (v_ids[2], '246801');
  set local session_replication_role = origin;
  update public.profiles set full_name = 'Dev Driver' where id = v_del   and coalesce(trim(full_name), '') = '';
  update public.profiles set full_name = 'Asha Admin' where id = v_admin and coalesce(trim(full_name), '') = '';
  update public.profiles set full_name = 'Pooja Picker' where id = v_pick and coalesce(trim(full_name), '') = '';
  select count(*) into v_x1 from public.audit_log where table_name = 'delivery_code';
  perform set_config('request.headers', '', true);

  -- The generator: six digits every time, and not the same six.
  select count(*), count(distinct c), count(*) filter (where c ~ '^[0-9]{6}$') into v_n, v_x2, v_x3
    from (select public.new_delivery_code() as c from generate_series(1, 400)) g;
  v_res := v_res || jsonb_build_array(case when v_n = 400 and v_x3 = 400 and v_x2 >= 395
      and not has_function_privilege('authenticated', 'public.new_delivery_code()', 'execute')
      and not has_function_privilege('anon', 'public.new_delivery_code()', 'execute')
      and (select prosrc from pg_proc where oid = 'public.new_delivery_code()'::regprocedure) not like '%random()%'
      and (select prosrc from pg_proc where oid = 'public.ensure_delivery_code()'::regprocedure) like '%new_delivery_code()%'
      and (select prosrc from pg_proc where proname = 'dispatch_trip' and pronamespace = 'public'::regnamespace) like '%new_delivery_code()%'
      and not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and prosrc like '%random() * 10000%')
    then 'PASS T91a a delivery code is six digits from the strong random source, made in one place that no signed-in person can call'
    else 'FAIL T91a ' || v_x3 || ' of ' || v_n || ' well-formed, ' || v_x2 || ' different' end);

  -- Wrong codes: answered, counted, and the order stays where it is. The driver cannot read the count's table.
  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_txt := '';
  v_json := public.finish_delivery(v_ids[1], '000000', 'delivery-pod/t91.jpg', 'first try');
  if not (v_json ->> 'ok' = 'false' and v_json ->> 'reason' = 'wrong_code' and v_json ->> 'tries_left' = '4' and v_json ->> 'message' like '%4 tries left%') then v_txt := v_txt || 'try1:' || v_json::text || ' '; end if;
  v_json := public.finish_delivery(v_ids[1], null);
  if not (v_json ->> 'tries_left' = '3') then v_txt := v_txt || 'try2-no-code:' || v_json::text || ' '; end if;
  v_json := public.finish_delivery(v_ids[1], '13579');                    -- one digit short
  if not (v_json ->> 'tries_left' = '2') then v_txt := v_txt || 'try3:' || v_json::text || ' '; end if;
  v_json := public.finish_delivery(v_ids[1], '1357900');                  -- one digit long
  if not (v_json ->> 'tries_left' = '1' and v_json ->> 'message' like '%One try left%') then v_txt := v_txt || 'try4:' || v_json::text || ' '; end if;
  if v_json::text like '%135790"%' or v_json ? 'code' then v_txt := v_txt || 'the-answer-gives-the-code-away '; end if;
  select count(*) into v_n from public.order_delivery_codes;                -- a driver reads none of it
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = '' and v_n = 0
      and (select wrong_tries from public.order_delivery_codes where order_id = v_ids[1]) = 4
      and (select locked_at from public.order_delivery_codes where order_id = v_ids[1]) is null
      and (select status from public.orders where id = v_ids[1]) = 'out_for_delivery'
      and (select count(*) from public.audit_log where table_name = 'delivery_code' and row_id = v_ids[1]::text
              and changes ->> 'event' = 'wrong_try' and changed_by = v_del) = 4
    then 'PASS T91b a wrong delivery code is answered and counted, not raised: four wrong tries leave four lines, one try left and the order still out for delivery'
    else 'FAIL T91b ' || v_txt || 'tries on record ' || coalesce((select wrong_tries from public.order_delivery_codes where order_id = v_ids[1])::text, 'none') end);

  -- The fifth locks it. After that the right code is refused too, and nothing more is counted or given away.
  set local role authenticated;
  v_txt := '';
  v_json := public.finish_delivery(v_ids[1], '999999');
  if not (v_json ->> 'ok' = 'false' and v_json ->> 'reason' = 'locked' and v_json ->> 'tries_left' = '0') then v_txt := v_txt || 'try5:' || v_json::text || ' '; end if;
  v_json := public.finish_delivery(v_ids[1], '135790', 'delivery-pod/t91.jpg');            -- the RIGHT code, now locked
  begin v_row := public.finish_delivery(v_ids[1], '000001');
  exception when others then v_row := jsonb_build_object('raised', sqlerrm); end;
  if not (v_json ->> 'ok' = 'false' and v_json ->> 'reason' = 'locked') then v_txt := v_txt || 'the-right-code-opened-a-locked-delivery:' || v_json::text || ' '; end if;
  if v_json is distinct from v_row then v_txt := v_txt || 'a-locked-delivery-answers-right-and-wrong-differently '; end if;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = ''
      and (select wrong_tries from public.order_delivery_codes where order_id = v_ids[1]) = 5
      and (select locked_at from public.order_delivery_codes where order_id = v_ids[1]) is not null
      and (select status from public.orders where id = v_ids[1]) = 'out_for_delivery'
      and (select count(*) from public.audit_log where table_name = 'delivery_code' and row_id = v_ids[1]::text and changes ->> 'event' = 'locked') = 1
      and (select count(*) from public.audit_log where table_name = 'delivery_code') = v_x1 + 5
      and (select wrong_tries from public.order_delivery_codes where order_id = v_ids[2]) = 0
    then 'PASS T91c the fifth wrong code locks the delivery: after that the right code is refused like any other, nothing more is counted, and other orders are untouched'
    else 'FAIL T91c ' || v_txt || 'tries ' || coalesce((select wrong_tries from public.order_delivery_codes where order_id = v_ids[1])::text, 'none') end);

  -- The old door tells nobody anything: the same refusal for the right code, a wrong one and none.
  set local role authenticated;
  v_txt := '';
  begin perform public.complete_delivery(v_ids[2], '246801'); v_txt := v_txt || 'the-old-function-delivered ';
  exception when others then v_txt2 := sqlerrm; end;
  begin perform public.complete_delivery(v_ids[2], '000000'); v_txt := v_txt || 'the-old-function-delivered-on-a-wrong-code ';
  exception when others then if sqlerrm is distinct from v_txt2 then v_txt := v_txt || 'different-refusals '; end if; end;
  begin perform public.complete_delivery(v_ids[2]); v_txt := v_txt || 'the-old-function-delivered-with-no-code ';
  exception when others then if sqlerrm is distinct from v_txt2 then v_txt := v_txt || 'different-refusals '; end if; end;
  reset role;
  -- Nor can anyone else's guesses count or land: another driver and a customer are turned away before the code is looked at.
  perform set_config('request.jwt.claims', json_build_object('sub', v_drv2, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.finish_delivery(v_ids[2], '246801'); v_txt := v_txt || 'another-driver-finished-it ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'other-driver:' || sqlerrm || ' '; end;
  begin perform public.finish_delivery(v_ids[2], '000000'); v_txt := v_txt || 'another-driver-could-guess ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'other-driver:' || sqlerrm || ' '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.finish_delivery(v_ids[2], '246801'); v_txt := v_txt || 'a-customer-finished-it ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'customer:' || sqlerrm || ' '; end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = '' and v_txt2 like 'This page is out of date%'
      and (select status from public.orders where id = v_ids[2]) = 'out_for_delivery'
      and (select wrong_tries from public.order_delivery_codes where order_id = v_ids[2]) = 0
    then 'PASS T91d the old way to finish a delivery finishes nothing and answers the same for a right code, a wrong one and none; and only the assigned driver or office staff reach the new one at all'
    else 'FAIL T91d ' || v_txt || coalesce(v_txt2, '') end);

  -- Unlocking: office staff who may edit orders or deliveries, in scope. Not the driver, the customer or other staff.
  v_txt := '';
  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.unlock_delivery_code(v_ids[1]); v_txt := v_txt || 'the-driver-unlocked-it ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'driver:' || sqlerrm || ' '; end;
  begin perform public.delivery_code_state(v_ids[1]); v_txt := v_txt || 'the-driver-read-the-state ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'driver-state:' || sqlerrm || ' '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_ra, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.unlock_delivery_code(v_ids[1]); v_txt := v_txt || 'a-customer-unlocked-it ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'customer:' || sqlerrm || ' '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_buyer, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.unlock_delivery_code(v_ids[1]); v_txt := v_txt || 'a-buyer-unlocked-it ';
  exception when insufficient_privilege then null; when others then v_txt := v_txt || 'buyer:' || sqlerrm || ' '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_pick, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_stats := public.delivery_code_state(v_ids[1]);
  begin perform public.unlock_delivery_code(v_ids[2]); v_txt := v_txt || 'unlocked-one-that-was-not-locked ';
  exception when others then if sqlerrm not like '%is not locked' then v_txt := v_txt || 'odd:' || sqlerrm || ' '; end if; end;
  begin v_row := public.unlock_delivery_code(v_ids[1]);
  exception when others then v_row := jsonb_build_object('raised', sqlerrm); v_txt := v_txt || 'the-unlock-was-refused:' || sqlerrm || ' '; end;
  v_json := public.delivery_code_state(v_ids[1]);
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = ''
      and v_stats = jsonb_build_object('has_code', true, 'wrong_tries', 5, 'tries_left', 0, 'locked', true, 'locked_at', v_stats -> 'locked_at') and v_stats ->> 'locked_at' is not null
      and v_json  = jsonb_build_object('has_code', true, 'wrong_tries', 0, 'tries_left', 5, 'locked', false, 'locked_at', null)
      and v_row ->> 'tries_cleared' = '5' and v_row ->> 'order_number' = (select order_number from public.orders where id = v_ids[1])
      and (select code from public.order_delivery_codes where order_id = v_ids[1]) = '135790'
      and (select count(*) from public.audit_log where table_name = 'delivery_code' and row_id = v_ids[1]::text
              and changes ->> 'event' = 'unlocked' and changed_by = v_pick and changed_by_name is not null) = 1
    then 'PASS T91e only office staff who may edit orders or deliveries can unlock a delivery, and see how many wrong tries it has had; the code stays the same and the unlock is on record with their name'
    else 'FAIL T91e ' || v_txt || 'locked state ' || coalesce(v_stats::text, 'null') || ' after ' || coalesce(v_json::text, 'null') end);

  -- After the unlock the right code finishes the delivery, spaces and all.
  perform set_config('request.jwt.claims', json_build_object('sub', v_del, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin v_json := public.finish_delivery(v_ids[1], ' 135 790 ', 'delivery-pod/t91.jpg', 'handed over');
  exception when others then v_json := jsonb_build_object('raised', sqlerrm); end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_json ->> 'ok' = 'true' and v_json ? 'total_amount'
      and (select status from public.orders where id = v_ids[1]) = 'delivered'
      and (select pod_photo_path from public.orders where id = v_ids[1]) = 'delivery-pod/t91.jpg'
    then 'PASS T91f once unlocked, the right code finishes the delivery'
    else 'FAIL T91f ' || coalesce(v_json::text, 'null') end);

  -- Nothing about any code in the log's own lines for all of the above.
  v_res := v_res || jsonb_build_array(case when not exists (
        select 1 from public.audit_log a where a.table_name in ('delivery_code', 'order_delivery_codes')
           and (a.row_id in ('135790', '246801') or a.changes::text like '%135790%' or a.changes::text like '%246801%' or a.changes ? 'code'))
      and (select count(*) from public.audit_log where table_name = 'delivery_code' and row_id = v_ids[1]::text) = 6
    then 'PASS T91g the lines the log keeps for wrong tries, the lock and the unlock name the order and the person, never a code'
    else 'FAIL T91g a code is in the log' end);

  -- Alerts: one for the lock, naming the order and the person; one more when one person piles up wrong codes.
  -- The pile is built by the super admin, who has entered no code so far: five on one order lock it and are
  -- not yet "many"; the sixth, after an unlock, is.
  v_json := public.security_alerts_all(1);
  select count(*) into v_n from jsonb_array_elements(v_json) a
   where a ->> 'key' like 'podlock:%' and a ->> 'severity' = 'high' and a ->> 'title' = 'A delivery was locked after wrong delivery codes'
     and a ->> 'detail' like (select order_number from public.orders where id = v_ids[1]) || ' — the last wrong code was entered by ' || (select full_name from public.profiles where id = v_del) || '.%';
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_txt := '';
  begin
    for v_i in 1..5 loop perform public.finish_delivery(v_ids[2], '00000' || v_i); end loop;
  exception when others then v_txt := v_txt || 'raised:' || sqlerrm || ' '; end;
  reset role;
  select count(*) into v_x2 from jsonb_array_elements(public.security_alerts_all(1)) a
   where a ->> 'key' like 'podtries:%' and a ->> 'detail' like '% entered by ' || (select full_name from public.profiles where id = v_admin) || ' on %';
  set local role authenticated;
  begin
    perform public.unlock_delivery_code(v_ids[2]);
    perform public.finish_delivery(v_ids[2], '000006');
  exception when others then v_txt := v_txt || 'raised:' || sqlerrm || ' '; end;
  reset role;
  select count(*) into v_x3 from jsonb_array_elements(public.security_alerts_all(1)) a
   where a ->> 'key' like 'podtries:%' and a ->> 'severity' = 'medium' and a ->> 'title' = 'Many wrong delivery codes by one person'
     and a ->> 'detail' like '6 wrong code(s) entered by ' || (select full_name from public.profiles where id = v_admin) || ' on 1 order(s)%';
  v_res := v_res || jsonb_build_array(case when v_txt = '' and v_n = 1 and v_x2 = 0 and v_x3 = 1
      and (select count(*) from jsonb_array_elements(public.security_alerts_all(1)) a where a ->> 'key' like 'podlock:%') = 2
    then 'PASS T91h a locked delivery raises a serious alert naming the order and the person; six wrong codes by one person in an hour raise another'
    else 'FAIL T91h ' || v_txt || 'lock alerts ' || v_n || ', many-tries alerts at five ' || v_x2 || ' and at six ' || v_x3 end);

  -- A new dispatch gives a new code and a clean count; the table accepts nothing but six digits.
  v_txt := '';
  begin insert into public.order_delivery_codes (order_id, code) values (gen_random_uuid(), '1234'); v_txt := v_txt || 'four-digits-accepted ';
  exception when check_violation then null; when others then null; end;
  begin update public.order_delivery_codes set code = '12345a' where order_id = v_ids[2]; v_txt := v_txt || 'a-letter-accepted ';
  exception when check_violation then null; end;
  v_res := v_res || jsonb_build_array(case when v_txt = ''
      and (select wrong_tries from public.order_delivery_codes where order_id = v_ids[2]) = 1
      and (select obj_description('public.order_delivery_codes'::regclass)) like 'The 6-digit code%'
      and has_function_privilege('authenticated', 'public.finish_delivery(uuid, text, text, text, jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.finish_delivery(uuid, text, text, text, jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.unlock_delivery_code(uuid)', 'execute')
      and not has_function_privilege('anon', 'public.delivery_code_state(uuid)', 'execute')
    then 'PASS T91i the table of codes takes six digits and nothing else; a visitor with no login can call none of the new functions'
    else 'FAIL T91i ' || v_txt end);
  set local session_replication_role = replica;
  delete from public.order_delivery_codes where order_id = any(v_ids);
  set local session_replication_role = origin;
  perform set_config('request.jwt.claims', '', true);

  -- ── T92 · one trusted source for the network address (044) ────────────────
  v_txt := '';
  perform set_config('request.headers', '{"x-forwarded-for":"198.51.100.9, 203.0.113.7","x-real-ip":"198.51.100.9"}', true);
  if public.request_ip() is not null then v_txt := v_txt || 'a-forwarded-header-was-believed:' || public.request_ip() || ' '; end if;
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.7","x-forwarded-for":"198.51.100.9, 203.0.113.7","x-real-ip":"198.51.100.9"}', true);
  if public.request_ip() is distinct from '203.0.113.7' then v_txt := v_txt || 'the-trusted-header-was-not-used:' || coalesce(public.request_ip(), 'null') || ' '; end if;
  perform set_config('request.headers', '{"cf-connecting-ip":"  2001:db8::17  "}', true);
  if public.request_ip() is distinct from '2001:db8::17' then v_txt := v_txt || 'ipv6:' || coalesce(public.request_ip(), 'null') || ' '; end if;
  perform set_config('request.headers', '{"cf-connecting-ip":""}', true);
  if public.request_ip() is not null then v_txt := v_txt || 'empty-header-not-null '; end if;
  perform set_config('request.headers', '', true);
  if public.request_ip() is not null then v_txt := v_txt || 'no-headers-not-null '; end if;
  v_res := v_res || jsonb_build_array(case when v_txt = ''
      and (select prosrc from pg_proc where oid = 'public.request_ip()'::regprocedure) not like '%x-forwarded-for%'
      and (select prosrc from pg_proc where oid = 'public.request_ip()'::regprocedure) not like '%x-real-ip%'
      and not has_function_privilege('authenticated', 'public.request_ip()', 'execute')
    then 'PASS T92a a caller''s network address comes from the one header a caller cannot forge; forwarded headers they can send are ignored'
    else 'FAIL T92a ' || v_txt end);

  -- The wait after wrong passwords cannot be stepped around by sending a different forwarded address.
  delete from public.login_attempts where email_hash = encode(sha256(convert_to('t92@example.test', 'UTF8')), 'hex');
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  for v_i in 1..5 loop
    perform set_config('request.headers', json_build_object('cf-connecting-ip', '203.0.113.92', 'x-forwarded-for', '198.51.100.' || v_i)::text, true);
    set local role anon;
    perform public.record_login_attempt('t92@example.test', false, 'admin');
    reset role;
  end loop;
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.92","x-forwarded-for":"192.0.2.250","x-real-ip":"192.0.2.250"}', true);
  set local role anon;
  v_json := public.login_gate('t92@example.test');
  reset role;
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.93"}', true);
  set local role anon;
  v_row := public.login_gate('t92@example.test');
  reset role;
  v_res := v_res || jsonb_build_array(case when v_json ->> 'allowed' = 'false' and (v_json ->> 'wait_seconds')::int > 0
      and v_row ->> 'allowed' = 'true'
      and (select count(distinct ip) from public.login_attempts where email_hash = encode(sha256(convert_to('t92@example.test', 'UTF8')), 'hex')) = 1
    then 'PASS T92b five wrong passwords from one address still bring the wait, whatever forwarded address is sent along; another address is not held up'
    else 'FAIL T92b same address ' || v_json::text || ', other address ' || v_row::text end);

  -- If the trusted header ever stops arriving, an alert says so.
  select count(*) into v_x1 from jsonb_array_elements(public.security_alerts_all(1)) a where a ->> 'key' like 'noaddress:%';
  delete from public.login_attempts where created_at > now() - interval '1 day';
  perform set_config('request.headers', '{"x-forwarded-for":"198.51.100.9"}', true);
  for v_i in 1..3 loop
    set local role anon;
    perform public.record_login_attempt('t92@example.test', false, 'admin');
    reset role;
  end loop;
  select count(*) into v_x2 from jsonb_array_elements(public.security_alerts_all(1)) a
   where a ->> 'key' like 'noaddress:%' and a ->> 'severity' = 'medium' and a ->> 'title' = 'Sign-ins are arriving without a network address';
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.94"}', true);
  set local role anon;
  perform public.record_login_attempt('t92@example.test', false, 'admin');
  reset role;
  select count(*) into v_x3 from jsonb_array_elements(public.security_alerts_all(1)) a where a ->> 'key' like 'noaddress:%';
  v_res := v_res || jsonb_build_array(case when v_x1 = 0 and v_x2 = 1 and v_x3 = 0
    then 'PASS T92c when sign-ins arrive with no network address an alert says the wait after wrong passwords is not working; one sign-in with an address clears it'
    else 'FAIL T92c alerts before ' || v_x1 || ', with no address ' || v_x2 || ', with one address ' || v_x3 end);
  delete from public.login_attempts where email_hash = encode(sha256(convert_to('t92@example.test', 'UTF8')), 'hex');
  perform set_config('request.headers', '', true);
  perform set_config('request.jwt.claims', '', true);

  -- ── T81 · the safeguards check themselves (F5) ────────────────────────────
  -- The rule that keeps the rest true: a table added without row security, a
  -- policy and a change log - or a function a visitor can call - is reported.
  select count(*), string_agg(g.check_name || ':' || g.object, ', ') into v_n, v_txt from public.security_guard() g;
  v_res := v_res || jsonb_build_array(case when v_n = 0
    then 'PASS T81a every table has row security, a policy and a change log (or a written exception); no function is open that should not be'
    else 'FAIL T81a safeguards missing: ' || v_txt end);
  create table public.zz_guard_probe (id int primary key, note text);
  create function public.zz_guard_probe_fn() returns int language sql security definer as 'select 1';
  grant select on public.zz_guard_probe to anon;
  select string_agg(g.check_name, ',' order by g.check_name) into v_txt from public.security_guard() g where g.object like 'zz_guard_probe%';
  drop function public.zz_guard_probe_fn();
  drop table public.zz_guard_probe;
  v_res := v_res || jsonb_build_array(case when v_txt = 'function_search_path,no_change_log,row_security_off,stray_privilege,visitor_can_call,visitor_can_read,visitor_can_write'
    then 'PASS T81b a careless new table and function are caught seven ways: no row security, no change log, readable and writable by visitors, stray privileges, callable by visitors, unsafe search path'
    else 'FAIL T81b the guard reported only: ' || coalesce(v_txt, 'nothing') end);
  set local role authenticated;
  begin
    perform public.security_guard();
    v_txt := 'callable';
  exception when insufficient_privilege then v_txt := 'closed';
  end;
  reset role;
  v_res := v_res || jsonb_build_array(case when v_txt = 'closed'
    then 'PASS T81c the list of safeguards is not itself readable by signed-in users' else 'FAIL T81c security_guard is callable by any signed-in user' end);

  -- Last, because it empties the transactional tables.
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.reset_test_data();
  reset role;
  v_res := v_res || jsonb_build_array(case when (select count(*) from public.orders) = 0 and (select count(*) from public.stock_movements) = 0
      and (select coalesce(sum(qty), 0) from public.warehouse_stock) = 0 and (select coalesce(sum(stock_qty), 0) from public.products) = 0
      and (select count(*) from public.audit_log) > 0
    then 'PASS T69d reset_test_data finishes: orders and stock cleared, audit log kept' else 'FAIL T69d' end);

  -- Abort on purpose so no test data is ever saved. The message IS the report.
  raise exception E'SECURITY TEST REPORT (rolled back, no data kept)\n%', jsonb_pretty(v_res);
end;
$$;
