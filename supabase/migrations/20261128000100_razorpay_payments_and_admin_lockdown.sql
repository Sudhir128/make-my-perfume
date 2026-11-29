-- ==============================================================================
-- Make My Perfume: Razorpay Payment Gateway, Admin Lockdown & Batch Publish
-- Migration: 20261128000100_razorpay_payments_and_admin_lockdown.sql
-- Additive & Idempotent.
-- 1. Adds app_settings & hardens claim_initial_admin() against public takeover
--    when initial_admin_email is configured, plus service-only admin_seed_owner().
-- 2. Adds payment_transactions ledger with UNIQUE(gateway_payment_id) replay guard
--    and extends orders / RPCs to support verified 'razorpay' checkout alongside COD & UPI.
-- 3. Adds admin_approve_product_images() and admin_batch_publish_products() for
--    Phase 4 controlled batch publishing.
-- ==============================================================================

-- ── 1. Internal operational settings & Admin Takeover Lockdown ─────────────────
create table if not exists public.app_settings (
  key text primary key,
  value text not null,
  updated_at timestamptz not null default now()
);

alter table public.app_settings enable row level security;
revoke all on public.app_settings from anon, authenticated;

create or replace function public.admin_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  claims jsonb := public.current_jwt_claims();
  v_uid text := nullif(claims ->> 'sub', '');
  v_email text := lower(nullif(claims ->> 'email', ''));
  v_lock_email text;
begin
  select nullif(btrim(value), '') into v_lock_email
  from public.app_settings
  where key = 'initial_admin_email';

  v_lock_email := coalesce(v_lock_email, nullif(btrim(current_setting('app.initial_admin_email', true)), ''));

  return jsonb_build_object(
    'authenticated', v_uid is not null,
    'is_admin', public.is_admin(),
    'has_any_admin', exists (select 1 from public.admin_users where is_active),
    'email', v_email,
    'initial_admin_locked', v_lock_email is not null
  );
end
$$;

grant execute on function public.admin_status() to anon, authenticated;

create or replace function public.claim_initial_admin()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  claims jsonb := public.current_jwt_claims();
  v_uid uuid;
  v_email text := lower(nullif(claims ->> 'email', ''));
  v_lock_email text;
  v_claim_disabled text;
begin
  begin
    v_uid := nullif(claims ->> 'sub', '')::uuid;
  exception when others then
    v_uid := null;
  end;
  if v_uid is null or v_email is null then
    raise exception 'Sign in first to claim admin access';
  end if;
  if exists (select 1 from public.admin_users where is_active) then
    raise exception 'An admin already exists. Ask an existing admin to grant access.';
  end if;

  select nullif(btrim(value), '') into v_claim_disabled
  from public.app_settings where key = 'admin_claim_disabled';
  if lower(coalesce(v_claim_disabled, '')) = 'true' then
    raise exception 'Forbidden: Public initial admin claim is disabled. Seed owner via CLI.';
  end if;

  select nullif(lower(btrim(value)), '') into v_lock_email
  from public.app_settings where key = 'initial_admin_email';
  v_lock_email := coalesce(v_lock_email, nullif(lower(btrim(current_setting('app.initial_admin_email', true))), ''));

  if v_lock_email is not null and v_lock_email <> v_email then
    raise exception 'Forbidden: Initial admin claim is locked to the designated owner email.';
  end if;

  insert into public.admin_users (user_id, email, role, is_active)
  values (v_uid, v_email, 'owner', true)
  on conflict (email) do update set
    user_id = excluded.user_id,
    role = 'owner',
    is_active = true;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_email, 'admin.claimed', 'auth', v_uid::text, 'Initial owner admin access claimed by ' || v_email);

  return jsonb_build_object('ok', true, 'email', v_email);
end
$$;

grant execute on function public.claim_initial_admin() to authenticated;

create or replace function public.admin_seed_owner(p_email text, p_lock_claim boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_target text := lower(btrim(coalesce(p_email, '')));
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required to seed initial admin owner';
  end if;
  if v_target !~* '^\S+@\S+\.\S+$' then
    raise exception 'Valid owner email is required';
  end if;

  insert into public.admin_users (email, role, is_active)
  values (v_target, 'owner', true)
  on conflict (email) do update set
    role = 'owner',
    is_active = true,
    updated_at = now();

  if p_lock_claim then
    insert into public.app_settings (key, value, updated_at)
    values ('initial_admin_email', v_target, now())
    on conflict (key) do update set
      value = excluded.value,
      updated_at = now();
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('system', v_target, 'admin.seeded', 'auth', v_target, 'Root owner pre-registered via service CLI: ' || v_target);

  return jsonb_build_object('ok', true, 'email', v_target, 'locked', p_lock_claim);
end
$$;

revoke all on function public.admin_seed_owner(text, boolean) from public, anon, authenticated;

-- ── 2. Automated Payment Gateway Ledger & Order Extension ─────────────────────
alter table public.orders
  add column if not exists gateway_order_id text;

alter table public.orders
  drop constraint if exists orders_payment_method_check;

alter table public.orders
  add constraint orders_payment_method_check
  check (payment_method in ('cod', 'upi', 'razorpay'));

create table if not exists public.payment_transactions (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete cascade,
  gateway text not null default 'razorpay' check (gateway in ('razorpay', 'cashfree')),
  gateway_order_id text not null,
  gateway_payment_id text not null unique,
  gateway_signature text,
  amount_paise integer not null check (amount_paise > 0),
  currency text not null default 'INR',
  status text not null check (status in ('created', 'authorized', 'captured', 'paid', 'failed', 'refunded')),
  raw_payload jsonb not null default '{}'::jsonb,
  verified_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create index if not exists payment_transactions_order_idx on public.payment_transactions (order_id);
create index if not exists payment_transactions_gateway_order_idx on public.payment_transactions (gateway_order_id);

alter table public.payment_transactions enable row level security;
revoke all on public.payment_transactions from anon, authenticated;
grant select on public.payment_transactions to authenticated;

drop policy if exists "customers read own payment transactions" on public.payment_transactions;
create policy "customers read own payment transactions" on public.payment_transactions
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.orders o
      where o.id = order_id and o.customer_user_id = auth.uid()
    )
  );

create or replace function public.build_invoice_html(
  p_order_number text,
  p_invoice_number text,
  p_created_at timestamptz,
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_address text,
  p_city text,
  p_state text,
  p_pincode text,
  p_payment_method text,
  p_payment_status text,
  p_upi_reference text,
  p_items jsonb,
  p_subtotal numeric,
  p_shipping numeric,
  p_total numeric
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rows text := '';
  v_item jsonb;
  v_pay_label text;
begin
  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_rows := v_rows || format(
      '<tr><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;">%s (%s ml)</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:center;">%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td></tr>',
      replace(replace(coalesce(v_item ->> 'product_name', ''), '<', '&lt;'), '>', '&gt;'),
      coalesce((v_item ->> 'size_ml'), '50'),
      coalesce((v_item ->> 'quantity'), '1'),
      to_char(coalesce((v_item ->> 'unit_price_inr')::numeric, 0), 'FM9,99,990'),
      to_char(coalesce((v_item ->> 'line_total_inr')::numeric, 0), 'FM9,99,990')
    );
  end loop;

  v_pay_label := case
    when p_payment_method = 'upi' then 'UPI (' || coalesce(p_upi_reference, 'UTR Pending') || ')'
    when p_payment_method = 'razorpay' then 'Online Payment (Razorpay)'
    else 'Cash on Delivery (COD)'
  end;

  return format(
    '<!doctype html><html><body style="margin:0;padding:24px;background:#F1EDE6;color:#1A1612;font-family:Georgia,serif;">'
    || '<div style="max-width:640px;margin:0 auto;background:#FAF8F4;border:1px solid #D6CEC1;border-radius:16px;overflow:hidden;">'
    || '<div style="background:#14110E;color:#F2E8D5;padding:24px 28px;">'
    || '<p style="margin:0;font-size:11px;letter-spacing:0.2em;text-transform:uppercase;color:#D5A35D;">Make My Perfume &middot; Official Order Invoice</p>'
    || '<h1 style="margin:8px 0 0;font-size:26px;font-weight:500;">Thank you for your order, %s</h1>'
    || '</div>'
    || '<div style="padding:24px 28px;font-family:Arial,sans-serif;font-size:14px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;"><strong>Order Number:</strong> %s &nbsp;|&nbsp; <strong>Invoice:</strong> %s<br/>'
    || '<strong>Date:</strong> %s &nbsp;|&nbsp; <strong>Payment:</strong> %s (%s)</p>'
    || '<p style="margin:0 0 20px;padding:12px 14px;background:#F1EDE6;border-radius:8px;"><strong>Shipping To:</strong><br/>%s<br/>%s, %s &ndash; %s<br/>Phone: %s &middot; Email: %s</p>'
    || '<table style="width:100%%;border-collapse:collapse;margin-bottom:20px;">'
    || '<thead><tr style="border-bottom:2px solid #1A1612;text-align:left;font-size:12px;text-transform:uppercase;letter-spacing:0.08em;">'
    || '<th style="padding:8px;">Fragrance</th><th style="padding:8px;text-align:center;">Qty</th><th style="padding:8px;text-align:right;">Price</th><th style="padding:8px;text-align:right;">Total</th>'
    || '</tr></thead><tbody>%s</tbody></table>'
    || '<div style="text-align:right;font-size:15px;">'
    || '<div>Subtotal: <strong>&#8377;%s</strong></div>'
    || '<div>Shipping: <strong>%s</strong></div>'
    || '<div style="margin-top:6px;font-size:18px;color:#7A5A22;">Grand Total: <strong>&#8377;%s</strong></div>'
    || '</div>'
    || '<p style="margin:24px 0 0;font-size:12px;color:#5E554B;">Questions? Reply to hello@makemyperfume.in &middot; Make My Perfume</p>'
    || '</div></div></body></html>',
    replace(replace(p_customer_name, '<', '&lt;'), '>', '&gt;'),
    p_order_number,
    p_invoice_number,
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    replace(replace(v_pay_label, '<', '&lt;'), '>', '&gt;'),
    replace(p_payment_status, '_', ' '),
    replace(replace(p_address, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_city, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_state, '<', '&lt;'), '>', '&gt;'),
    p_pincode,
    replace(replace(p_customer_phone, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_customer_email, '<', '&lt;'), '>', '&gt;'),
    v_rows,
    to_char(p_subtotal, 'FM9,99,990'),
    case when p_shipping = 0 then 'Complimentary' else '&#8377;' || to_char(p_shipping, 'FM9,99,990') end,
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

-- Extend place_order() to allow 'razorpay' while keeping FOR UPDATE inventory locks
create or replace function public.place_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_name text := btrim(coalesce(p_payload ->> 'customerName', ''));
  v_email text := btrim(coalesce(p_payload ->> 'customerEmail', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'customerPhone', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_items_in jsonb := coalesce(p_payload -> 'items', '[]'::jsonb);
  v_item jsonb;
  v_resolved_items jsonb := '[]'::jsonb;
  v_product_id uuid;
  v_variant_id uuid;
  v_variant_sku text;
  v_size_ml integer;
  v_qty integer;
  v_unit_price numeric(10, 2);
  v_line_total numeric(10, 2);
  v_subtotal numeric(10, 2) := 0;
  v_shipping numeric(10, 2) := 0;
  v_total numeric(10, 2);
  v_order_id uuid;
  v_outbox_id uuid;
  v_order_num text;
  v_inv_num text;
  v_payment_status text;
  v_now timestamptz := now();
  v_invoice_html text;
  v_item_slug text;
  v_item_name text;
  v_item_collection text;
  v_avail text;
  v_inv_qty integer;
  v_inv_avail text;
  v_eff_avail text;
  v_next_qty integer;
begin
  if v_uid is null then
    raise exception 'Please sign in or create an account to place an order.';
  end if;
  if length(v_name) < 2 then raise exception 'Full name is required'; end if;
  if v_email !~* '^\S+@\S+\.\S+$' then raise exception 'Valid email address is required for invoice delivery'; end if;
  if length(regexp_replace(v_phone, '[^0-9]', '', 'g')) < 10 then raise exception 'Valid 10-digit mobile number is required'; end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then raise exception 'Complete shipping address is required'; end if;
  if v_pincode !~ '^[1-9][0-9]{5}$' then raise exception 'Valid 6-digit PIN code is required'; end if;
  if v_payment_method not in ('cod', 'upi', 'razorpay') then raise exception 'Select COD, UPI, or Razorpay payment method'; end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid UPI transaction reference / UTR number';
  end if;
  if jsonb_typeof(v_items_in) <> 'array' or jsonb_array_length(v_items_in) = 0 then
    raise exception 'Order must contain at least one fragrance';
  end if;

  for v_item in select * from jsonb_array_elements(v_items_in)
  loop
    v_item_slug := btrim(coalesce(v_item ->> 'slug', ''));
    v_item_name := btrim(coalesce(v_item ->> 'name', ''));
    v_item_collection := btrim(coalesce(v_item ->> 'collection', ''));
    v_size_ml := greatest(1, coalesce((v_item ->> 'sizeMl')::integer, 50));
    v_qty := greatest(1, least(20, coalesce((v_item ->> 'qty')::integer, 1)));
    v_unit_price := coalesce((v_item ->> 'unitPrice')::numeric, 0);
    v_product_id := null;
    v_variant_id := null;
    v_variant_sku := nullif(btrim(coalesce(v_item ->> 'sku', '')), '');
    v_inv_qty := null;
    v_inv_avail := null;

    select p.id, v.id, v.sku, v.price_inr, p.title, p.availability
      into v_product_id, v_variant_id, v_variant_sku, v_unit_price, v_item_name, v_avail
    from public.products p
    join public.product_variants v on v.product_id = p.id
    where p.status = 'published'
      and v.is_active
      and (
        (v_variant_sku is not null and v.sku = v_variant_sku)
        or (p.slug = v_item_slug and v.size_ml = v_size_ml)
      )
    order by v.id
    limit 1
    for update of v;

    if v_product_id is not null then
      select i.quantity, i.availability
        into v_inv_qty, v_inv_avail
      from public.inventory i
      where i.variant_id = v_variant_id
      for update;

      v_eff_avail := coalesce(nullif(v_inv_avail, 'unknown'), v_avail, 'unknown');
      if v_eff_avail = 'out_of_stock' then
        raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
      end if;

      if v_inv_qty is not null then
        if v_inv_qty < v_qty then
          if v_inv_qty <= 0 then
            raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
          end if;
          raise exception 'Only % unit(s) of % (% ml) left in stock', v_inv_qty, v_item_name, v_size_ml;
        end if;

        v_next_qty := v_inv_qty - v_qty;

        update public.inventory
        set quantity = v_next_qty,
            availability = case
              when v_next_qty <= 0 then 'out_of_stock'
              when v_next_qty <= 5 then 'low_stock'
              else 'in_stock'
            end,
            updated_at = v_now
        where variant_id = v_variant_id;
      end if;

      update public.products
      set popularity_score = popularity_score + v_qty
      where id = v_product_id;
    else
      if v_unit_price <= 0 or length(v_item_name) = 0 or length(v_item_slug) = 0 then
        raise exception 'Invalid line item: %', coalesce(nullif(v_item_name, ''), 'unknown');
      end if;
    end if;

    v_line_total := v_unit_price * v_qty;
    v_subtotal := v_subtotal + v_line_total;

    v_resolved_items := v_resolved_items || jsonb_build_object(
      'product_id', v_product_id,
      'variant_sku', v_variant_sku,
      'product_slug', v_item_slug,
      'product_name', v_item_name,
      'collection', v_item_collection,
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', v_qty,
      'line_total_inr', v_line_total
    );
  end loop;

  v_total := v_subtotal + v_shipping;
  v_order_num := 'MMP-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_payment_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_invoice_html(
    v_order_num, v_inv_num, v_now, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref,
    v_resolved_items, v_subtotal, v_shipping, v_total
  );

  insert into public.orders (
    customer_user_id, order_number, invoice_number, customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, created_at
  ) values (
    v_uid, v_order_num, v_inv_num, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref, 'placed',
    v_subtotal, v_shipping, v_total, v_invoice_html, 'pending', v_now
  )
  returning id into v_order_id;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  )
  select
    v_order_id,
    nullif(x ->> 'product_id', '')::uuid,
    nullif(x ->> 'variant_sku', ''),
    x ->> 'product_slug',
    x ->> 'product_name',
    nullif(x ->> 'collection', ''),
    (x ->> 'size_ml')::integer,
    (x ->> 'unit_price_inr')::numeric,
    (x ->> 'quantity')::integer,
    (x ->> 'line_total_inr')::numeric
  from jsonb_array_elements(v_resolved_items) as x;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Order Confirmed (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'order.placed',
    'order',
    v_order_id::text,
    'Order ' || v_order_num || ' placed via ' || upper(v_payment_method) || ' for ₹' || to_char(v_total, 'FM9,99,990'),
    jsonb_build_object(
      'customer_user_id', v_uid,
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'payment_method', v_payment_method,
      'upi_reference', v_upi_ref,
      'total_inr', v_total,
      'item_count', jsonb_array_length(v_resolved_items)
    )
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_payment_status,
    'order_status', 'placed',
    'subtotal_inr', v_subtotal,
    'shipping_inr', v_shipping,
    'total_inr', v_total,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', v_resolved_items
  );
end
$$;

grant execute on function public.place_order(jsonb) to authenticated;

-- Extend create_custom_perfume_order() to allow 'razorpay'
create or replace function public.create_custom_perfume_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_recent_count integer := 0;
  v_full_name text := btrim(coalesce(p_payload ->> 'fullName', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'mobileNumber', ''));
  v_phone_digits text := regexp_replace(coalesce(p_payload ->> 'mobileNumber', ''), '[^0-9]', '', 'g');
  v_email text := btrim(coalesce(p_payload ->> 'email', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_families text[];
  v_character text := btrim(coalesce(p_payload ->> 'fragranceCharacter', ''));
  v_notes text[];
  v_avoid text := nullif(left(btrim(coalesce(p_payload ->> 'notesToAvoid', '')), 250), '');
  v_intensity text := btrim(coalesce(p_payload ->> 'intensity', ''));
  v_occasion text := nullif(btrim(coalesce(p_payload ->> 'occasion', '')), '');
  v_size_ml integer := coalesce((p_payload ->> 'bottleSizeMl')::integer, 0);
  v_bottle_label text := nullif(btrim(coalesce(p_payload ->> 'bottleLabel', '')), '');
  v_packaging text := btrim(coalesce(p_payload ->> 'packaging', ''));
  v_instructions text := nullif(left(btrim(coalesce(p_payload ->> 'additionalInstructions', '')), 600), '');
  v_consent boolean := coalesce((p_payload ->> 'consentAccepted')::boolean, false);
  v_unit_price numeric(10, 2);
  v_size_avail boolean;
  v_now timestamptz := now();
  v_req_ref text;
  v_order_num text;
  v_inv_num text;
  v_pay_status text;
  v_invoice_html text;
  v_order_id uuid;
  v_request_id uuid;
  v_outbox_id uuid;
  v_item_name text;
begin
  if v_uid is null then
    raise exception 'Please sign in or create an account to place your personalised perfume order.';
  end if;

  select count(*) into v_recent_count
  from public.perfume_custom_requests r
  where r.customer_user_id = v_uid
    and r.created_at > (v_now - interval '10 minutes');
  if v_recent_count >= 5 then
    raise exception 'Too many custom requests submitted recently. Please wait a few minutes before submitting another.';
  end if;

  if length(v_full_name) < 2 then raise exception 'Full name is required.'; end if;
  if length(v_phone_digits) < 7 or length(v_phone_digits) > 15 then
    raise exception 'Enter a valid mobile / WhatsApp number (7 to 15 digits).';
  end if;
  if v_email !~* '^\S+@\S+\.\S+$' then
    raise exception 'Valid email address is required to send price and invoice details.';
  end if;
  if not v_consent then
    raise exception 'Please accept the contact and privacy consent to continue.';
  end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then
    raise exception 'Complete delivery address is required.';
  end if;
  if v_pincode !~ '^[A-Za-z0-9 \-]{4,12}$' then
    raise exception 'Enter a valid PIN / postal code.';
  end if;
  if v_payment_method not in ('cod', 'upi', 'razorpay') then
    raise exception 'Choose COD, UPI, or Razorpay payment method.';
  end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid 6–18 character UPI Transaction ID / UTR reference.';
  end if;

  select coalesce(array_agg(x order by ord), '{}'::text[])
    into v_families
  from jsonb_array_elements_text(coalesce(p_payload -> 'families', '[]'::jsonb)) with ordinality as t(x, ord)
  where x in ('Fresh', 'Warm', 'Woody', 'Aquatic', 'Sweet', 'Floral');
  if coalesce(array_length(v_families, 1), 0) < 1 then
    raise exception 'Select at least one fragrance family.';
  end if;

  if v_character not in ('Soft & Subtle', 'Balanced & Versatile', 'Bold & Expressive') then
    raise exception 'Select a valid fragrance character.';
  end if;
  if v_intensity not in ('Light', 'Moderate', 'Strong') then
    raise exception 'Select a valid fragrance intensity.';
  end if;
  if v_occasion is not null and v_occasion not in ('Everyday Wear', 'Office / Professional', 'Evening / Special Occasion', 'Gifting', 'Versatile / All Occasions') then
    raise exception 'Invalid occasion option.';
  end if;

  select coalesce(array_agg(x order by ord), '{}'::text[])
    into v_notes
  from jsonb_array_elements_text(coalesce(p_payload -> 'preferredNotes', '[]'::jsonb)) with ordinality as t(x, ord)
  where length(btrim(x)) > 0;

  if v_bottle_label is not null then
    if length(v_bottle_label) > 30 then
      raise exception 'Bottle label name cannot exceed 30 characters.';
    end if;
    if v_bottle_label !~ '^[A-Za-z0-9 ''\-&.,!]+$' then
      raise exception 'Bottle label contains unsupported characters.';
    end if;
  end if;

  if v_packaging not in ('Standard Packaging', 'Gift Packaging') then
    raise exception 'Choose Standard Packaging or Gift Packaging.';
  end if;

  select s.price_inr, s.is_available
    into v_unit_price, v_size_avail
  from public.custom_perfume_sizes s
  where s.size_ml = v_size_ml;

  if v_unit_price is null or not v_size_avail then
    raise exception 'Selected bottle size (% ml) is not currently available.', v_size_ml;
  end if;

  v_req_ref := 'MMP-REQ-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_order_num := 'MMP-CUS-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_pay_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_custom_perfume_invoice_html(
    v_req_ref, v_order_num, v_inv_num, v_now, v_full_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode, v_payment_method, v_pay_status, v_upi_ref,
    v_families, v_character, v_notes, v_avoid, v_intensity, v_occasion,
    v_size_ml, v_bottle_label, v_packaging, v_instructions, v_unit_price
  );

  insert into public.orders (
    customer_user_id, order_type, order_number, invoice_number,
    customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, notes, created_at
  ) values (
    v_uid, 'personalised', v_order_num, v_inv_num,
    v_full_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_pay_status, v_upi_ref, 'placed',
    v_unit_price, 0, v_unit_price, v_invoice_html, 'pending',
    'Custom Blend Request ' || v_req_ref, v_now
  )
  returning id into v_order_id;

  v_item_name := 'Personalised Perfume' || case when v_bottle_label is not null then ' — ' || v_bottle_label else '' end;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  ) values (
    v_order_id, null, 'BESPOKE-' || v_size_ml, 'make', v_item_name, array_to_string(v_families, ', '),
    v_size_ml, v_unit_price, 1, v_unit_price
  );

  insert into public.perfume_custom_requests (
    request_ref, order_id, customer_user_id, full_name, mobile_number, email,
    families, fragrance_character, preferred_notes, notes_to_avoid,
    intensity, occasion, bottle_size_ml, bottle_label, packaging,
    additional_instructions, consent_accepted, consent_at,
    request_status, quoted_price_inr, created_at
  ) values (
    v_req_ref, v_order_id, v_uid, v_full_name, v_phone, v_email,
    v_families, v_character, v_notes, v_avoid,
    v_intensity, v_occasion, v_size_ml, v_bottle_label, v_packaging,
    v_instructions, true, v_now,
    'pending_review', v_unit_price, v_now
  )
  returning id into v_request_id;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Personalised Perfume Order (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'custom_perfume.ordered',
    'perfume_custom_requests',
    v_request_id::text,
    'Personalised perfume ' || v_req_ref || ' (' || v_size_ml || ' ml) ordered via ' || upper(v_payment_method) || ' for ₹' || to_char(v_unit_price, 'FM9,99,990'),
    jsonb_build_object(
      'request_ref', v_req_ref,
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'families', v_families,
      'size_ml', v_size_ml,
      'payment_method', v_payment_method
    )
  );

  return jsonb_build_object(
    'request_id', v_request_id,
    'request_ref', v_req_ref,
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_pay_status,
    'order_status', 'placed',
    'request_status', 'pending_review',
    'subtotal_inr', v_unit_price,
    'shipping_inr', 0,
    'total_inr', v_unit_price,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', jsonb_build_array(jsonb_build_object(
      'product_slug', 'make',
      'product_name', v_item_name,
      'collection', array_to_string(v_families, ', '),
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', 1,
      'line_total_inr', v_unit_price
    ))
  );
end
$$;

grant execute on function public.create_custom_perfume_order(jsonb) to authenticated;

create or replace function public.set_order_gateway_reference(
  p_order_id uuid,
  p_gateway_order_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;

  update public.orders
  set gateway_order_id = p_gateway_order_id,
      updated_at = now()
  where id = p_order_id;

  if not found then
    raise exception 'Order not found';
  end if;

  return jsonb_build_object('ok', true, 'order_id', p_order_id, 'gateway_order_id', p_gateway_order_id);
end
$$;

revoke all on function public.set_order_gateway_reference(uuid, text) from public, anon, authenticated;

create or replace function public.confirm_order_payment(
  p_order_id uuid,
  p_gateway text,
  p_gateway_order_id text,
  p_gateway_payment_id text,
  p_gateway_signature text,
  p_amount_paise integer,
  p_raw_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_expected_paise integer;
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;
  if p_gateway_payment_id is null or length(btrim(p_gateway_payment_id)) = 0 then
    raise exception 'gateway_payment_id is required';
  end if;

  -- Replay protection
  if exists (select 1 from public.payment_transactions where gateway_payment_id = p_gateway_payment_id) then
    return jsonb_build_object('ok', true, 'duplicate', true, 'gateway_payment_id', p_gateway_payment_id);
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found: %', p_order_id;
  end if;

  v_expected_paise := round(v_order.total_inr * 100)::integer;
  if p_amount_paise <> v_expected_paise then
    raise exception 'Amount mismatch: expected % paise, got % paise', v_expected_paise, p_amount_paise;
  end if;

  insert into public.payment_transactions (
    order_id, gateway, gateway_order_id, gateway_payment_id, gateway_signature,
    amount_paise, currency, status, raw_payload, verified_at
  ) values (
    v_order.id, coalesce(nullif(p_gateway, ''), 'razorpay'), p_gateway_order_id,
    p_gateway_payment_id, p_gateway_signature, p_amount_paise, 'INR', 'paid',
    coalesce(p_raw_payload, '{}'::jsonb), now()
  )
  on conflict (gateway_payment_id) do nothing;

  update public.orders
  set payment_status = 'paid',
      order_status = case when order_status = 'placed' then 'confirmed' else order_status end,
      gateway_order_id = coalesce(p_gateway_order_id, gateway_order_id),
      updated_at = now()
  where id = v_order.id;

  update public.perfume_custom_requests
  set request_status = case when request_status = 'pending_review' then 'in_review' else request_status end,
      updated_at = now()
  where order_id = v_order.id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'system',
    v_order.customer_email,
    'payment.verified',
    'order',
    v_order.id::text,
    'Verified ' || coalesce(p_gateway, 'razorpay') || ' payment ' || p_gateway_payment_id || ' for ' || v_order.order_number,
    jsonb_build_object(
      'order_number', v_order.order_number,
      'gateway', p_gateway,
      'gateway_order_id', p_gateway_order_id,
      'gateway_payment_id', p_gateway_payment_id,
      'amount_paise', p_amount_paise
    )
  );

  return jsonb_build_object(
    'ok', true,
    'duplicate', false,
    'order_id', v_order.id,
    'order_number', v_order.order_number,
    'payment_status', 'paid'
  );
end
$$;

revoke all on function public.confirm_order_payment(uuid, text, text, text, text, integer, jsonb) from public, anon, authenticated;

-- ── 3. Phase 4 Controlled Batch Image Verification & Catalog Publishing RPCs ───
create or replace function public.admin_approve_product_images(p_product_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_count integer := 0;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  update public.product_images
  set verification_status = 'verified'
  where verification_status = 'unverified'
    and url is not null
    and length(btrim(url)) > 0
    and (p_product_ids is null or product_id = any(p_product_ids));

  get diagnostics v_count = row_count;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_admin_email, 'images.verified', 'product_images', null, 'Verified ' || v_count::text || ' staged product image derivative(s)');

  return jsonb_build_object('ok', true, 'verified_count', v_count);
end
$$;

grant execute on function public.admin_approve_product_images(uuid[]) to authenticated;

create or replace function public.admin_batch_publish_products(
  p_product_ids uuid[],
  p_verify_images boolean default true,
  p_activate_variants boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_id uuid;
  v_title text;
  v_slug text;
  v_published integer := 0;
  v_skipped integer := 0;
  v_now timestamptz := now();
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  if p_product_ids is null or coalesce(array_length(p_product_ids, 1), 0) = 0 then
    return jsonb_build_object('ok', true, 'published_count', 0, 'skipped_count', 0);
  end if;

  if p_verify_images then
    update public.product_images
    set verification_status = 'verified'
    where product_id = any(p_product_ids)
      and verification_status = 'unverified'
      and url is not null
      and length(btrim(url)) > 0;
  end if;

  foreach v_id in array p_product_ids
  loop
    select title, slug into v_title, v_slug
    from public.products
    where id = v_id;

    if v_title is null or length(btrim(v_title)) = 0 or v_slug is null or length(btrim(v_slug)) = 0 then
      v_skipped := v_skipped + 1;
      continue;
    end if;

    if p_activate_variants then
      update public.product_variants
      set is_active = true
      where product_id = v_id and price_inr > 0;
    end if;

    if not exists (select 1 from public.product_variants where product_id = v_id and is_active) then
      v_skipped := v_skipped + 1;
      continue;
    end if;

    update public.products
    set status = 'published',
        approved_at = coalesce(approved_at, v_now),
        published_at = coalesce(published_at, v_now)
    where id = v_id;

    v_published := v_published + 1;
  end loop;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'products.batch_published',
    'product',
    null,
    'Batch published ' || v_published::text || ' product(s) (' || v_skipped::text || ' skipped due to missing title/slug/variants)',
    jsonb_build_object('published_count', v_published, 'skipped_count', v_skipped)
  );

  return jsonb_build_object('ok', true, 'published_count', v_published, 'skipped_count', v_skipped);
end
$$;

grant execute on function public.admin_batch_publish_products(uuid[], boolean, boolean) to authenticated;
