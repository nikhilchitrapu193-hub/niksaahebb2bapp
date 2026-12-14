-- =============================================================================
-- Migration 027: operations fixes (14 Dec 2026)
--
--   1. "Assign drivers" becomes its own tick on Settings -> Roles (fulfilment:assign),
--      so a picker can assign drivers until a dispatcher is hired and the owner
--      unticks it. Every role that could assign before (orders:edit) keeps it.
--   2. list_drivers(): the driver dropdown no longer needs team:view. Pickers and
--      dispatchers saw an empty dropdown because the list came from the Team screen.
--   3. support_channels() returns the SEO title / description again (lost in 022).
--   4. reset_test_data() works: it named warehouse_stock columns that do not exist,
--      so every call rolled back. It now also keeps the audit log.
-- =============================================================================

-- ---------- 1. fulfilment:assign ------------------------------------------------
alter table public.role_permissions drop constraint role_permissions_action_check;
alter table public.role_permissions add constraint role_permissions_action_check
  check (action in ('view', 'edit', 'approve', 'export', 'assign'));

insert into public.role_permissions (team_role, module, action)
select distinct team_role, 'fulfilment', 'assign' from public.role_permissions where module = 'orders' and action = 'edit'
on conflict do nothing;

-- Rule: assigning a driver to an order needs fulfilment:assign (was orders:edit) and the order in scope.
create or replace function public.assign_delivery(p_order_id uuid, p_delivery_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders;
begin
  if not (select public.has_permission('fulfilment', 'assign')) then
    raise exception 'You do not have permission to assign drivers (Settings -> Roles: Fulfilment, Assign drivers)' using errcode = '42501';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  if not (select public.in_my_scope(v_order.city_id, v_order.warehouse_id)) then
    raise exception 'This order is outside your scope' using errcode = '42501';
  end if;
  if v_order.status in ('delivered', 'cancelled') then
    raise exception 'This order is already %', v_order.status;
  end if;

  if p_delivery_user is not null and not exists (
    select 1 from public.profiles
    where id = p_delivery_user and role = 'delivery' and is_active
  ) then
    raise exception 'That user is not an active delivery account';
  end if;

  update public.orders set assigned_to = p_delivery_user where id = p_order_id;
end;
$$;

-- ---------- 2. The driver list for people who assign or dispatch -----------------
-- Name and phone only: the Team screen (team:view) stays the place for emails and roles.
create function public.list_drivers()
returns table (id uuid, full_name text, phone text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ((select public.has_permission('fulfilment', 'assign'))
          or (select public.has_permission('fulfilment', 'edit'))
          or (select public.has_permission('team', 'view'))) then
    raise exception 'You do not have permission to see the drivers' using errcode = '42501';
  end if;
  return query
  select p.id, p.full_name, p.phone from public.profiles p
  where p.role = 'delivery' and p.is_active
  order by p.full_name;
end;
$$;
revoke execute on function public.list_drivers() from public, anon;
grant  execute on function public.list_drivers() to authenticated;

-- ---------- 3. support_channels(): the home page title again ----------------------
create or replace function public.support_channels()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'name',     name,
    'phone',    support_phone,
    'whatsapp', support_whatsapp,
    'email',    support_email,
    'address',  address,
    'fssai',    fssai,
    'gstin',    gstin,
    'seo_title', seo_title,
    'seo_description', seo_description
  )
  from public.company_settings where id = true;
$$;

-- ---------- 4. Test reset that can finish ------------------------------------------
-- shortcut: for the test phase only. Drop it (and the Settings button) before the
-- first real customer order.
create or replace function public.reset_test_data()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_deleted jsonb;
  v_orders  int; v_trips    int; v_payments int; v_tickets  int;
  v_po      int; v_stock    int; v_notes    int; v_notifs   int;
  v_quotes  int; v_standing int; v_coupons  int;
begin
  -- ── Guard ────────────────────────────────────────────────────────────────
  if not public.is_super_admin() then
    raise exception 'Only super admins can reset test data'
      using errcode = 'P0401';
  end if;

  -- ── Notifications & audit (no outbound FKs to transactional tables) ─────
  delete from public.notifications;
  get diagnostics v_notifs = row_count;


  -- ── Support tickets ───────────────────────────────────────────────────────
  delete from public.ticket_messages;
  delete from public.support_tickets;
  get diagnostics v_tickets = row_count;

  -- ── Payments ──────────────────────────────────────────────────────────────
  delete from public.payment_allocations;
  delete from public.payments;
  get diagnostics v_payments = row_count;

  delete from public.credit_notes;
  delete from public.debit_notes;
  get diagnostics v_notes = row_count;

  -- ── Coupons & redemptions ─────────────────────────────────────────────────
  delete from public.coupon_redemptions;
  delete from public.coupons;
  get diagnostics v_coupons = row_count;

  -- ── Quotes & standing orders ──────────────────────────────────────────────
  delete from public.quotes;
  get diagnostics v_quotes = row_count;

  delete from public.standing_orders;
  get diagnostics v_standing = row_count;

  -- ── Order sub-tables (before orders / trips) ──────────────────────────────
  delete from public.order_issues;
  delete from public.order_status_history;
  delete from public.order_line_costs;
  delete from public.delivery_returns;
  delete from public.trip_orders;
  delete from public.driver_cash;
  delete from public.cash_settlements;

  -- ── Orders & trips ────────────────────────────────────────────────────────
  delete from public.order_items;
  delete from public.orders;
  get diagnostics v_orders = row_count;

  delete from public.trips;
  get diagnostics v_trips = row_count;

  -- ── Procurement ───────────────────────────────────────────────────────────
  delete from public.goods_receipt_items;
  delete from public.goods_receipts;
  delete from public.purchase_order_items;
  delete from public.purchase_orders;
  get diagnostics v_po = row_count;

  -- ── Stock ledger (delete movements; zero running totals) ─────────────────
  delete from public.stock_batches;
  delete from public.stock_movements;
  get diagnostics v_stock = row_count;

  -- The ledger is empty now, so both counts go to zero (the one place besides the stock functions that may set them).
  update public.warehouse_stock set qty = 0 where qty <> 0;
  update public.products set stock_qty = 0 where stock_qty <> 0;

  -- ── Return a summary ──────────────────────────────────────────────────────
  return jsonb_build_object(
    'status',      'reset',
    'reset_at',    now(),
    'reset_by',    (select auth.uid()),
    'deleted', jsonb_build_object(
      'orders',          v_orders,
      'trips',           v_trips,
      'payments',        v_payments,
      'support_tickets', v_tickets,
      'purchase_orders', v_po,
      'stock_movements', v_stock,
      'credit_debit',    v_notes,
      'notifications',   v_notifs,
      'quotes',          v_quotes,
      'standing_orders', v_standing,
      'coupons',         v_coupons
    )
  );
end;
$$;
revoke execute on function public.reset_test_data() from public, anon;
grant  execute on function public.reset_test_data() to authenticated;
