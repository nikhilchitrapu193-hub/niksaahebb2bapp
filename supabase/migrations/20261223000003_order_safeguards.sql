-- =============================================================================
-- 034 · order_safeguards — one tap, one order; no silent overwrite; an invoice
--       that stays as it was issued
--
-- Three small things, none of which changes what an order is:
--   1. place_order accepts a submission key. The same key from the same person
--      returns the order already placed instead of placing a second one.
--   2. edit_order accepts "the version I was looking at". If the order has been
--      changed since, the edit is refused instead of overwriting that change.
--   3. When an order is delivered, the seller's details and the buyer's GSTIN
--      are copied onto it, so a later change in Settings does not rewrite an
--      invoice that has already gone out.
-- Both new parameters are optional, so the screens already deployed keep working.
-- =============================================================================

-- ---------- 1. Pressing "Place order" twice ------------------------------------
create table if not exists public.order_submissions (
  placed_by       uuid        not null,
  idempotency_key text        not null check (length(idempotency_key) between 8 and 80),
  order_id        uuid        not null references public.orders (id) on delete cascade,
  created_at      timestamptz not null default now(),
  primary key (placed_by, idempotency_key)
);
comment on table public.order_submissions is
  'Which order a "Place order" tap produced. Read and written only by place_order(); rows are removed after 7 days (035).';
alter table public.order_submissions enable row level security;   -- no policies: place_order() only
revoke all on public.order_submissions from anon, authenticated;

alter function public.place_order(jsonb, text, date, public.delivery_slot, public.payment_method, text, uuid, text)
  rename to place_order_v8_legacy;
revoke execute on function public.place_order_v8_legacy(jsonb, text, date, public.delivery_slot, public.payment_method, text, uuid, text)
  from public, anon, authenticated;

create function public.place_order(
  p_items           jsonb,
  p_notes           text default null,
  p_delivery_date   date default null,
  p_delivery_slot   public.delivery_slot default 'morning',
  p_payment_method  public.payment_method default 'cod',
  p_po_reference    text default null,
  p_outlet_id       uuid default null,
  p_coupon_code     text default null,
  p_idempotency_key text default null
)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid    uuid := (select auth.uid());
  v_key    text := nullif(trim(coalesce(p_idempotency_key, '')), '');
  v_result jsonb;
begin
  if v_key is null or v_uid is null then
    return public.place_order_v8_legacy(p_items, p_notes, p_delivery_date, p_delivery_slot, p_payment_method,
                                        p_po_reference, p_outlet_id, p_coupon_code);
  end if;
  if length(v_key) not between 8 and 80 then
    raise exception 'That order could not be sent. Close the basket, open it again and retry.';
  end if;

  -- One submission per key at a time. A second tap waits here until the first
  -- has finished, then finds its order just below.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || ':' || v_key, 0));

  select jsonb_build_object('id', o.id, 'order_number', o.order_number, 'total_amount', o.total_amount,
                            'delivery_fee', o.delivery_fee, 'discount_amount', o.discount_amount,
                            'outlet_id', o.outlet_id, 'approval_status', o.approval_status, 'duplicate', true)
    into v_result
  from public.order_submissions s
  join public.orders o on o.id = s.order_id
  where s.placed_by = v_uid and s.idempotency_key = v_key;
  if found then return v_result; end if;

  v_result := public.place_order_v8_legacy(p_items, p_notes, p_delivery_date, p_delivery_slot, p_payment_method,
                                           p_po_reference, p_outlet_id, p_coupon_code);
  insert into public.order_submissions (placed_by, idempotency_key, order_id)
  values (v_uid, v_key, (v_result ->> 'id')::uuid);
  return v_result;
end;
$$;

revoke execute on function public.place_order(jsonb, text, date, public.delivery_slot, public.payment_method, text, uuid, text, text) from public, anon;
grant  execute on function public.place_order(jsonb, text, date, public.delivery_slot, public.payment_method, text, uuid, text, text) to authenticated;

-- ---------- 2. Two people editing one order -------------------------------------
alter function public.edit_order(uuid, jsonb, text, date, public.delivery_slot, text)
  rename to edit_order_v1_legacy;
revoke execute on function public.edit_order_v1_legacy(uuid, jsonb, text, date, public.delivery_slot, text)
  from public, anon, authenticated;

create function public.edit_order(
  p_order_id            uuid,
  p_items               jsonb,
  p_notes               text default null,
  p_delivery_date       date default null,
  p_delivery_slot       public.delivery_slot default null,
  p_po_reference        text default null,
  p_expected_updated_at timestamptz default null
)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_seen timestamptz;
begin
  if p_expected_updated_at is not null then
    -- Lock first, so the comparison and the edit are one step. Only the caller's
    -- own orders (or, for staff, any order) are compared; anything else falls
    -- through to the checks inside the edit itself.
    select o.updated_at into v_seen
    from public.orders o
    where o.id = p_order_id
      and ((select public.app_role()) <> 'restaurant' or o.restaurant_id = (select public.my_restaurant_id()))
    for update;
    if found and v_seen is distinct from p_expected_updated_at then
      raise exception 'This order was changed after you opened it. Close this, open the order again and make your change on the latest version.';
    end if;
  end if;
  return public.edit_order_v1_legacy(p_order_id, p_items, p_notes, p_delivery_date, p_delivery_slot, p_po_reference);
end;
$$;

revoke execute on function public.edit_order(uuid, jsonb, text, date, public.delivery_slot, text, timestamptz) from public, anon;
grant  execute on function public.edit_order(uuid, jsonb, text, date, public.delivery_slot, text, timestamptz) to authenticated;

-- ---------- 3. The invoice as it was issued ---------------------------------------
alter table public.orders add column if not exists invoice_snapshot jsonb;
comment on column public.orders.invoice_snapshot is
  'Seller details and buyer GSTIN as they stood when the order was delivered. The invoice prints these; a field left blank here falls back to today''s setting.';

create or replace function public.orders_snapshot_invoice()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' and new.invoice_snapshot is null then
    select jsonb_build_object(
             'taken_at', now(),
             'seller', jsonb_build_object('name', s.name, 'address', s.address, 'phone', s.phone, 'email', s.email,
                                          'gstin', s.gstin, 'fssai', s.fssai, 'invoice_note', s.invoice_note),
             'buyer',  jsonb_build_object('gstin', coalesce(r.gstin, ''), 'fssai', coalesce(r.fssai, '')))
      into new.invoice_snapshot
    from public.company_settings s
    left join public.restaurants r on r.id = new.restaurant_id
    where s.id;
  end if;
  return new;
end;
$$;
revoke execute on function public.orders_snapshot_invoice() from public, anon, authenticated;

drop trigger if exists orders_invoice_snapshot on public.orders;
create trigger orders_invoice_snapshot before update on public.orders
  for each row execute function public.orders_snapshot_invoice();
