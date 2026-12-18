-- =============================================================================
-- 031 · two_step_login — the authenticator-code step, and the gates that need it
--
-- Supabase Auth already does the authenticator app itself (free on every plan):
-- it issues the QR code, checks the 6-digit code, and stamps the session's token
-- with aal2 once the code is accepted. This migration adds the half Supabase does
-- not: refusing the dangerous actions unless the token carries that stamp, so a
-- stolen password alone cannot use them even by calling the database directly.
--
-- No lock-out by design. The gate passes for anyone who has NOT set up an
-- authenticator, so the day this ships nothing changes and nobody is stranded;
-- it starts biting for an account the moment that account enrols. Once the super
-- admin has enrolled, Settings -> Company -> "Require two-step" makes it strict,
-- so a super admin without an authenticator is refused outright.
--
-- Calls that carry no end-user token - migrations, and Edge Functions holding the
-- service key - pass the gate. The Edge Functions check the caller's own token
-- themselves (user-login, invite-staff); the database cannot see that caller.
-- =============================================================================

alter table public.company_settings
  add column if not exists require_two_step boolean not null default false,
  add column if not exists test_mode        boolean not null default true;

comment on column public.company_settings.require_two_step is
  'When true, a super admin with no authenticator set up is refused the guarded actions outright. Turn on only after enrolling.';
comment on column public.company_settings.test_mode is
  'While true, reset_test_data() may run. Switch off before real customers (go-live checklist).';

-- ---------- The four questions the gate asks ---------------------------------

-- Did this session pass the authenticator-code step? Supabase writes aal2 into
-- the token only after mfa.verify() succeeds.
create or replace function public.two_step_verified()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select auth.jwt() ->> 'aal'), 'aal1') = 'aal2';
$$;

-- Has this account finished setting up an authenticator?
create or replace function public.has_two_step_factor()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from auth.mfa_factors f
    where f.user_id = (select auth.uid()) and f.status = 'verified');
$$;

-- Is two-step compulsory for this caller? Super admins only, and only once the
-- company switch is on.
create or replace function public.two_step_required()
returns boolean language sql stable security definer set search_path = '' as $$
  select (select public.is_super_admin())
     and coalesce((select require_two_step from public.company_settings where id), false);
$$;

-- The gate itself.
create or replace function public.two_step_ok()
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := coalesce((select auth.jwt() ->> 'role'), 'none');
begin
  -- A migration ('none') or an Edge Function holding the service key: the caller
  -- is not an end user, and the function that let them in did its own checking.
  if v_role in ('none', 'service_role') then return true; end if;
  if (select public.two_step_verified()) then return true; end if;
  -- Not set up yet: allowed, unless the company switch makes it compulsory.
  return not (select public.has_two_step_factor()) and not (select public.two_step_required());
end;
$$;

-- Raise a message a person can act on. p_action names the thing being refused.
create or replace function public.require_two_step(p_action text default 'this action')
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if (select public.two_step_ok()) then return; end if;
  if (select public.has_two_step_factor()) then
    raise exception 'Sign in again and enter the 6-digit code from your authenticator app before you %.', p_action
      using errcode = '42501';
  else
    raise exception 'Set up two-step login first (Settings -> Two-step login), then sign in again, before you %.', p_action
      using errcode = '42501';
  end if;
end;
$$;

-- What the Two-step login panel shows, in one call.
create or replace function public.two_step_status()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'enrolled',         (select public.has_two_step_factor()),
    'session_verified', (select public.two_step_verified()),
    'required',         (select public.two_step_required()),
    'is_super_admin',   (select public.is_super_admin()));
$$;

-- Enrolling and removing happen inside Supabase Auth, where no trigger of ours
-- fires, so the app reports them here. table_name 'two_step' keeps them beside
-- every other change in the audit log.
create or replace function public.record_two_step_event(p_event text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then return; end if;
  if p_event not in ('enrolled', 'removed', 'code_rejected') then
    raise exception 'Unknown two-step event %', p_event;
  end if;
  insert into public.audit_log (table_name, row_id, action, changed_by, changes)
  values ('two_step', (select auth.uid())::text, 'insert', (select auth.uid()),
          jsonb_build_object('event', p_event));
end;
$$;

revoke execute on function public.two_step_verified(), public.has_two_step_factor(),
  public.two_step_required(), public.two_step_ok(), public.two_step_status(),
  public.record_two_step_event(text) from public, anon;
revoke execute on function public.require_two_step(text) from public, anon;
grant execute on function public.two_step_status(), public.record_two_step_event(text) to authenticated;
-- The Edge Functions (user-login, invite-staff) act with the service key, so the
-- database cannot see who asked. They open a second connection carrying the
-- caller's own token and call this, which keeps one rule and one wording for
-- everybody. Callable by a signed-in user; it only ever reports on themselves.
grant execute on function public.require_two_step(text) to authenticated;

-- ---------- Gates on the tables ----------------------------------------------
-- A trigger, not a policy, because a trigger also covers writes made with the
-- service key, and because it can say why it refused.

create or replace function public.enforce_two_step_write()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.require_two_step('change ' || tg_argv[0]);
  return coalesce(new, old);
end;
$$;
revoke execute on function public.enforce_two_step_write() from public, anon, authenticated;

drop trigger if exists two_step_role_permissions on public.role_permissions;
create trigger two_step_role_permissions
  before insert or update or delete on public.role_permissions
  for each row execute function public.enforce_two_step_write('what a role may do');

-- The two switches themselves: turning test mode back on re-enables the wipe, so
-- it needs the code too. Ordinary settings edits (address, GSTIN) are untouched.
create or replace function public.enforce_two_step_settings()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.require_two_step is distinct from old.require_two_step
     or new.test_mode is distinct from old.test_mode then
    perform public.require_two_step('change the two-step or test-mode switch');
  end if;
  return new;
end;
$$;
revoke execute on function public.enforce_two_step_settings() from public, anon, authenticated;

drop trigger if exists two_step_company_settings on public.company_settings;
create trigger two_step_company_settings
  before update on public.company_settings
  for each row execute function public.enforce_two_step_settings();

drop trigger if exists two_step_team_roles on public.team_roles;
create trigger two_step_team_roles
  before insert or update or delete on public.team_roles
  for each row execute function public.enforce_two_step_write('the list of roles');

-- ---------- Gates inside the two super-admin functions ------------------------
-- Both bodies below are the existing ones, unchanged except for the guard.

create or replace function public.set_outlet_hold(p_outlet_id uuid, p_hold_orders boolean, p_hold_dispatch boolean, p_reason text default null)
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
  perform public.require_two_step('hold or release deliveries');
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
  perform public.require_two_step('reset test data');
  if not (select test_mode from public.company_settings where id) then
    raise exception 'Test mode is off: this system now holds real data, so the reset is disabled. Switch test mode on under Settings -> Company only if you are certain.'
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

revoke execute on function public.set_outlet_hold(uuid, boolean, boolean, text) from public, anon;
grant  execute on function public.set_outlet_hold(uuid, boolean, boolean, text) to authenticated;
revoke execute on function public.reset_test_data() from public, anon;
grant  execute on function public.reset_test_data() to authenticated;
