-- =============================================================================
-- Migration 026: security hardening (audit of 14 Dec 2026, ADR 0027)
--
-- Closes what the audit found. Nothing here adds a feature.
--   1. Sign-up no longer trusts "customer_user_of" in the user's own metadata:
--      anyone could send it and join any customer account. The customer-users
--      Edge Function now writes the member row itself.
--   2. admin_set_user_role() (the older role setter) has no super-admin guard:
--      nobody may call it any more. admin_set_team_member() is the one way.
--   3. anon may not call reset_test_data().
--   4. Leftover grants: anon writes on content_pages, anon / public EXECUTE on
--      functions that are not public, TRUNCATE for API roles.
--   5. Visitors who are not signed in read only the catalogue columns the public
--      site shows: no stock counts, no credit terms.
--   6. Photos: a driver reads only the photos they uploaded; staff need the
--      matching permission, not just the admin role.
-- =============================================================================

-- ---------- 1. Sign-up: membership comes from the server, never from metadata ---
-- raw_user_meta_data is whatever the person signing up sends. v5 = v4 (020)
-- without the member branch; a login invited by customer-users gets its
-- customer_users row from that function (service role).
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rest_name text := nullif(trim(coalesce(new.raw_user_meta_data ->> 'restaurant_name', '')), '');
  v_pincode   text := nullif(trim(coalesce(new.raw_user_meta_data ->> 'pincode', '')), '');
  v_city_raw  text := coalesce(new.raw_user_meta_data ->> 'city_id', '');
  v_city      uuid := case when v_city_raw ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_city_raw::uuid end;
  v_sector    text := coalesce(new.raw_user_meta_data ->> 'sector_code', 'restaurant');
  v_lat       numeric := case when (new.raw_user_meta_data ->> 'lat') ~ '^-?[0-9]+(\.[0-9]+)?$' then (new.raw_user_meta_data ->> 'lat')::numeric end;
  v_lng       numeric := case when (new.raw_user_meta_data ->> 'lng') ~ '^-?[0-9]+(\.[0-9]+)?$' then (new.raw_user_meta_data ->> 'lng')::numeric end;
begin
  insert into public.profiles (id, role, full_name, phone)
  values (new.id, 'restaurant', left(coalesce(new.raw_user_meta_data ->> 'full_name', ''), 120), left(new.raw_user_meta_data ->> 'phone', 20));

  if v_rest_name is not null then
    if not exists (select 1 from public.sectors where code = v_sector and can_self_register and is_active) then v_sector := 'restaurant'; end if;
    if v_city is null or not exists (select 1 from public.cities where id = v_city and is_active) then
      select id into v_city from public.cities where is_active order by sort_order, name limit 1;
    end if;
    if v_pincode is not null and v_pincode !~ '^[1-9][0-9]{5}$' then v_pincode := null; end if;
    if v_lat is null or v_lng is null or v_lat not between -90 and 90 or v_lng not between -180 and 180 then v_lat := null; v_lng := null; end if;

    insert into public.restaurants (owner_id, name, address, phone, gstin, fssai, sector_code, city_id, pincode, warehouse_id, lat, lng)
    values (new.id, left(v_rest_name, 120), left(coalesce(new.raw_user_meta_data ->> 'address', ''), 400), left(new.raw_user_meta_data ->> 'phone', 20),
            left(new.raw_user_meta_data ->> 'gstin', 20), left(new.raw_user_meta_data ->> 'fssai', 20), v_sector, v_city, v_pincode,
            public.warehouse_for_pincode(v_pincode), v_lat, v_lng);
    -- The owner's member row (the primary outlet is created by the restaurants trigger).
    insert into public.customer_users (user_id, restaurant_id, role) values (new.id, (select id from public.restaurants where owner_id = new.id), 'owner')
    on conflict (user_id) do nothing;
  end if;
  return new;
end;
$$;

-- ---------- 2. The old role setter -------------------------------------------
-- No screen calls it (the Team screen uses admin_set_team_member, which refuses
-- to touch a super admin unless the caller is one). Kept, uncallable, so the
-- function count matches the earlier migrations.
revoke execute on function public.admin_set_user_role(uuid, public.user_role, boolean) from public, anon, authenticated;

-- ---------- 3. Test reset: not for visitors -----------------------------------
-- The function is left as it is. It cannot finish today (its last statement names
-- warehouse_stock columns that do not exist, so every call rolls back). Decide
-- before launch: repair it for a test project, or drop it and the Settings button.
revoke execute on function public.reset_test_data() from public, anon;
grant  execute on function public.reset_test_data() to authenticated;

-- ---------- 4. Leftover grants -------------------------------------------------
revoke insert, update, delete on public.content_pages from anon;
revoke truncate on all tables in schema public from anon, authenticated;
revoke execute on function public.record_trip_departure(uuid, text) from public, anon;
grant  execute on function public.record_trip_departure(uuid, text) to authenticated;
revoke execute on function public.support_channels_legacy() from public, anon, authenticated;
-- Trigger functions are run by their triggers, never called through the API.
revoke execute on function public.sync_primary_outlet_from_restaurant() from public, anon, authenticated;
revoke execute on function public.sync_restaurant_from_primary_outlet() from public, anon, authenticated;

-- ---------- 5. What a visitor (anon) may read ----------------------------------
-- Column grants: a column added later is hidden from visitors until it is listed
-- here. The lists match PUBLIC_PRODUCT_COLUMNS / PUBLIC_SECTOR_COLUMNS in
-- web/js/core/api.js; signed-in roles are unchanged.
revoke select on public.products from anon;
grant select (id, sku, name, description, brand, category_id, parent_product_id, variant_label,
              unit, pack_size, pack_unit, price, market_price, benchmark_label, gst_rate, hsn_code,
              min_order_qty, in_stock, is_active, photo_path, grade, origin, veg_type,
              sold_by_weight, shelf_life_days, storage_note)
  on public.products to anon;
revoke select on public.sectors from anon;
grant select (code, name, description, sort_order, is_active, can_self_register,
              min_order_value, delivery_fee_below_mov)
  on public.sectors to anon;

-- ---------- 6. Photo buckets ---------------------------------------------------
-- File names are <date>/<random>.jpg, so the uploader (owner_id) is the link to a
-- driver. shortcut: staff access is by permission, not by city; tighten with
-- in_my_scope when a second city has its own team.
drop policy if exists "delivery_pod_select" on storage.objects;
create policy "delivery_pod_select" on storage.objects for select to authenticated
  using (bucket_id = 'delivery-pod'
         and ((select public.has_permission('fulfilment', 'view')) or owner_id = (select auth.uid())::text));
drop policy if exists "delivery_pod_insert" on storage.objects;
create policy "delivery_pod_insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'delivery-pod'
              and ((select public.app_role()) = 'delivery' or (select public.has_permission('fulfilment', 'edit'))));

drop policy if exists "admin and delivery can read trip photos" on storage.objects;
create policy "trip_photos_select" on storage.objects for select to authenticated
  using (bucket_id = 'trip-photos'
         and ((select public.has_permission('fulfilment', 'view')) or owner_id = (select auth.uid())::text));

drop policy if exists "product_photos_admin_insert" on storage.objects;
create policy "product_photos_admin_insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'product-photos' and (select public.has_permission('products', 'edit')));
drop policy if exists "product_photos_admin_update" on storage.objects;
create policy "product_photos_admin_update" on storage.objects for update to authenticated
  using (bucket_id = 'product-photos' and (select public.has_permission('products', 'edit')))
  with check (bucket_id = 'product-photos' and (select public.has_permission('products', 'edit')));
drop policy if exists "product_photos_admin_delete" on storage.objects;
create policy "product_photos_admin_delete" on storage.objects for delete to authenticated
  using (bucket_id = 'product-photos' and (select public.has_permission('products', 'edit')));
