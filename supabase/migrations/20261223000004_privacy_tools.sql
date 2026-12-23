-- =============================================================================
-- 035 · privacy_tools — the parts of India's data-protection rules (DPDP) that
--       are software: a notice people agree to, a copy of their own data, a way
--       to ask for deletion or a correction, a published grievance contact, and
--       housekeeping that deletes what there is no reason to keep.
--
-- The notice is OFF until it is switched on in Settings. Switching it on is a
-- business and legal decision (the wording has to be right first), not a
-- technical one, so nothing here turns it on.
-- What this is not: legal advice, or the policy text itself.
-- =============================================================================

alter table public.company_settings
  add column if not exists consent_notice_enabled boolean not null default false,
  add column if not exists consent_version        text    not null default '1',
  add column if not exists grievance_name         text    not null default '',
  add column if not exists grievance_email        text    not null default '',
  add column if not exists grievance_phone        text    not null default '';

comment on column public.company_settings.consent_version is
  'Change this when the privacy notice changes in a way people must see again: everyone is asked once more.';

-- ---------- Consent, as a history ------------------------------------------------
-- One row each time someone agrees to a notice version, or switches offers on or
-- off. Nothing is ever updated, so what was agreed to and when stays provable.
create table if not exists public.consents (
  id         bigint generated always as identity primary key,
  user_id    uuid        not null references public.profiles (id) on delete cascade,
  kind       text        not null check (kind in ('notice', 'marketing')),
  version    text,
  granted    boolean     not null,
  ip         text,
  created_at timestamptz not null default now()
);
create index if not exists consents_user on public.consents (user_id, kind, created_at desc);
alter table public.consents enable row level security;

drop policy if exists consents_select on public.consents;
create policy consents_select on public.consents for select to authenticated
  using (user_id = (select auth.uid()) or (select public.has_permission('audit', 'view')));
revoke all on public.consents from anon, authenticated;
grant select on public.consents to authenticated;

create or replace function public.consent_status()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'enabled',   s.consent_notice_enabled,
    'version',   s.consent_version,
    'accepted',  exists (select 1 from public.consents c
                          where c.user_id = (select auth.uid()) and c.kind = 'notice' and c.granted and c.version = s.consent_version),
    'required',  s.consent_notice_enabled and not exists (select 1 from public.consents c
                          where c.user_id = (select auth.uid()) and c.kind = 'notice' and c.granted and c.version = s.consent_version),
    'marketing', coalesce((select c.granted from public.consents c
                            where c.user_id = (select auth.uid()) and c.kind = 'marketing' order by c.created_at desc, c.id desc limit 1), false))
  from public.company_settings s where s.id;
$$;

create or replace function public.record_consent(p_version text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid     uuid := (select auth.uid());
  v_current text;
begin
  if v_uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select consent_version into v_current from public.company_settings where id;
  if p_version is distinct from v_current then
    raise exception 'The notice has been updated since this page was opened. Reload the page and read the current version.';
  end if;
  if exists (select 1 from public.consents where user_id = v_uid and kind = 'notice' and granted and version = v_current) then return; end if;
  insert into public.consents (user_id, kind, version, granted, ip) values (v_uid, 'notice', v_current, true, public.request_ip());
end;
$$;

-- Offers and price updates are a separate yes, off unless the person says so,
-- and as easy to withdraw as to give.
create or replace function public.set_marketing_consent(p_on boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if not public.rate_limit_ok('marketing_consent', 20, 3600) then
    raise exception 'Too many changes just now. Try again in a while.';
  end if;
  insert into public.consents (user_id, kind, granted, ip) values (v_uid, 'marketing', coalesce(p_on, false), public.request_ip());
end;
$$;

revoke execute on function public.consent_status(), public.record_consent(text), public.set_marketing_consent(boolean) from public, anon;
grant  execute on function public.consent_status(), public.record_consent(text), public.set_marketing_consent(boolean) to authenticated;

-- ---------- A copy of my own data --------------------------------------------------
-- Exactly what the person can already see in the app about themselves and their
-- business, gathered into one file. Staff and drivers get their account details
-- only: the business records they work with are not their personal data.
create or replace function public.my_data_export()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid    uuid := (select auth.uid());
  v_role   public.user_role := (select public.app_role());
  v_rid    uuid;
  v_outlet uuid;
  v_out    jsonb;
begin
  if v_uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if not public.rate_limit_ok('data_export', 5, 3600) then
    raise exception 'You have downloaded your data several times in the last hour. Try again later.';
  end if;

  v_out := jsonb_build_object(
    'generated_at', now(),
    'account', (select jsonb_build_object('name', p.full_name, 'phone', p.phone, 'email', u.email, 'role', coalesce(p.team_role, p.role::text),
                                          'active', p.is_active, 'created_at', p.created_at, 'last_sign_in_at', u.last_sign_in_at)
                  from public.profiles p left join auth.users u on u.id = p.id where p.id = v_uid),
    'consents', coalesce((select jsonb_agg(jsonb_build_object('kind', c.kind, 'version', c.version, 'granted', c.granted, 'at', c.created_at) order by c.created_at)
                            from public.consents c where c.user_id = v_uid), '[]'::jsonb),
    'sign_ins', coalesce((select jsonb_agg(jsonb_build_object('at', l.created_at, 'succeeded', l.succeeded, 'app', l.app, 'address', l.ip) order by l.created_at desc)
                            from (select * from public.login_attempts where user_id = v_uid order by created_at desc limit 200) l), '[]'::jsonb));

  if v_role = 'restaurant' then
    v_rid    := (select public.my_restaurant_id());
    v_outlet := (select public.my_outlet_id());
    v_out := v_out || jsonb_build_object(
      'business', (select jsonb_build_object('name', r.name, 'address', r.address, 'phone', r.phone, 'pincode', r.pincode, 'gstin', r.gstin,
                                             'fssai', r.fssai, 'status', r.status, 'created_at', r.created_at)
                     from public.restaurants r where r.id = v_rid),
      'outlets', coalesce((select jsonb_agg(jsonb_build_object('name', o.name, 'address', o.address, 'phone', o.phone, 'pincode', o.pincode) order by o.created_at)
                             from public.outlets o where o.restaurant_id = v_rid and (v_outlet is null or o.id = v_outlet)), '[]'::jsonb),
      'orders', coalesce((select jsonb_agg(jsonb_build_object(
                                   'order_number', o.order_number, 'placed_at', o.created_at, 'status', o.status, 'delivery_date', o.delivery_date,
                                   'delivery_address', o.delivery_address, 'contact_phone', o.contact_phone, 'notes', o.notes,
                                   'subtotal', o.subtotal, 'tax', o.tax_amount, 'delivery_fee', o.delivery_fee, 'discount', o.discount_amount,
                                   'total', o.total_amount, 'payment_method', o.payment_method, 'payment_status', o.payment_status,
                                   'items', (select coalesce(jsonb_agg(jsonb_build_object('name', i.product_name, 'quantity', i.quantity, 'unit', i.unit,
                                                                                           'unit_price', i.unit_price, 'line_total', i.line_total) order by i.product_name), '[]'::jsonb)
                                               from public.order_items i where i.order_id = o.id)) order by o.created_at desc)
                            from (select * from public.orders
                                   where restaurant_id = v_rid and (v_outlet is null or outlet_id = v_outlet)
                                   order by created_at desc limit 1000) o), '[]'::jsonb),
      'orders_limit', 1000,
      'payments', coalesce((select jsonb_agg(jsonb_build_object('receipt', p.receipt_number, 'received_on', p.received_on, 'amount', p.amount, 'method', p.method, 'reference', p.reference, 'voided', p.voided_at is not null) order by p.created_at desc)
                              from public.payments p where p.restaurant_id = v_rid), '[]'::jsonb),
      'support_tickets', coalesce((select jsonb_agg(jsonb_build_object('number', t.ticket_number, 'subject', t.subject, 'status', t.status, 'opened_at', t.created_at,
                                     'messages', (select coalesce(jsonb_agg(jsonb_build_object('at', m.created_at, 'body', m.body) order by m.created_at), '[]'::jsonb)
                                                    from public.ticket_messages m where m.ticket_id = t.id and m.author_id = v_uid)) order by t.created_at desc)
                                     from public.support_tickets t where t.restaurant_id = v_rid), '[]'::jsonb));
  end if;

  perform public.write_audit_event('privacy', v_uid::text, 'insert', jsonb_build_object('event', 'exported'));
  return v_out;
end;
$$;

-- Asking for deletion or a correction. Nothing is deleted by this: a person
-- looks at each request, because invoices and tax records have to be kept for
-- the period the law sets, and that is a decision, not a button.
create or replace function public.request_data_action(p_kind text, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid    uuid := (select auth.uid());
  v_note   text := left(trim(coalesce(p_note, '')), 1000);
  v_ticket jsonb;
  v_number text;
begin
  if v_uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if p_kind not in ('deletion', 'correction') then raise exception 'Choose deletion or correction'; end if;
  if p_kind = 'correction' and v_note = '' then raise exception 'Say what needs correcting'; end if;
  if not public.rate_limit_ok('data_request', 3, 86400) then
    raise exception 'You have already sent several requests today. We will reply to those first.';
  end if;

  -- Customers also get a support ticket, so the reply reaches them where they
  -- already look. Staff and drivers have no ticket screen; the alert is enough.
  if (select public.app_role()) = 'restaurant' and (select public.my_restaurant_id()) is not null then
    v_ticket := public.open_ticket(
      case p_kind when 'deletion' then 'Privacy request: delete my data' else 'Privacy request: correct my data' end,
      case when v_note = '' then 'Please delete the personal data you hold about me.' else v_note end,
      null, null, 'high');
    v_number := v_ticket ->> 'ticket_number';
  end if;

  perform public.write_audit_event('privacy', v_uid::text, 'insert',
            jsonb_build_object('event', p_kind || '_requested', 'note', v_note, 'ticket', v_number));
  return jsonb_build_object('ok', true, 'ticket_number', v_number);
end;
$$;

revoke execute on function public.my_data_export(), public.request_data_action(text, text) from public, anon;
grant  execute on function public.my_data_export(), public.request_data_action(text, text) to authenticated;

-- ---------- The grievance contact, published -----------------------------------------
-- The public footer already reads support_channels(); the grievance contact
-- travels with it and is shown only once it has been filled in.
create or replace function public.support_channels()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'name',     name,
    'phone',    support_phone,
    'whatsapp', support_whatsapp,
    'email',    support_email,
    'address',  address,
    'fssai',    fssai,
    'gstin',    gstin,
    'seo_title', seo_title,
    'seo_description', seo_description,
    'grievance_name',  grievance_name,
    'grievance_email', grievance_email,
    'grievance_phone', grievance_phone
  )
  from public.company_settings where id = true;
$$;

-- ---------- Housekeeping: delete what there is no reason to keep ---------------------
--   rate-limit counters      1 day      they only ever look one hour back, and hold nothing the
--                                       tables below do not
--   order submission keys    7 days     a retry does not come later than that; the order stays
--   sign-in history          400 days   \ these are access logs. India's data-protection rules
--   browser error reports    400 days   / (DPDP Rules 2025, rule 8(3) and the security safeguards)
--                                         ask for logs to be kept at least ONE YEAR, so they are
--                                         kept a year and a month, then deleted.
-- Orders, invoices, payments, the change log and consent records are NOT touched:
-- how long those must be kept is a legal question (see docs/data-protection.md).
create or replace function public.tidy_housekeeping()
returns void language sql security definer set search_path = '' as $$
  delete from public.rate_limit_hits   where hit_at     < now() - interval '1 day';
  delete from public.order_submissions where created_at < now() - interval '7 days';
  delete from public.login_attempts    where created_at < now() - interval '400 days';
  delete from public.client_errors     where created_at < now() - interval '400 days';
$$;
revoke execute on function public.tidy_housekeeping() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('tidy-housekeeping', '23 21 * * *', 'select public.tidy_housekeeping()');
    raise notice 'pg_cron job tidy-housekeeping scheduled (02:53 India time)';
  else
    raise notice 'pg_cron is not installed: run select public.tidy_housekeeping() by hand now and then';
  end if;
end $$;
