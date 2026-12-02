-- ==============================================================================
-- Make My Perfume: Inventory Concurrency Locking & Email Outbox Recovery
-- Migration: 20261127000100_inventory_locking_and_outbox_retry.sql
-- Additive & Idempotent.
-- 1. Hardens public.place_order() with row-level FOR UPDATE locking on
--    product_variants & inventory, plus strict stock quantity enforcement.
-- 2. Adds public.admin_list_email_outbox() for outbox monitoring & retries.
-- ==============================================================================

-- ── 1. Harden place_order() against overselling & concurrent stock races ──────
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
  if v_payment_method not in ('cod', 'upi') then raise exception 'Select COD or UPI payment method'; end if;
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

    -- Lock the active variant row first so concurrent checkouts serialize cleanly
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
      -- Lock corresponding inventory row before checking quantity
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

-- ── 2. Admin Email Outbox Diagnostic & Recovery RPC ───────────────────────────
create or replace function public.admin_list_email_outbox(
  p_status text default null,
  p_limit integer default 100
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select
        eo.id,
        eo.order_id,
        o.order_number,
        o.invoice_number,
        o.customer_name,
        eo.recipient_email,
        eo.subject,
        eo.provider,
        eo.status,
        eo.provider_message_id,
        eo.error_message,
        eo.created_at,
        eo.sent_at
      from public.email_outbox eo
      join public.orders o on o.id = eo.order_id
      where (
        p_status is null
        or p_status = 'all'
        or (p_status = 'attention' and eo.status in ('pending', 'failed', 'queued_no_provider'))
        or eo.status = p_status
      )
      order by eo.created_at desc
      limit greatest(1, least(coalesce(p_limit, 100), 250))
    ) q
  ), '[]'::jsonb);
end
$$;

grant execute on function public.admin_list_email_outbox(text, integer) to authenticated;
