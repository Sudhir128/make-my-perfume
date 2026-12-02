-- ==============================================================================
-- Make My Perfume: Security Hardening, Variant Labels, Payment Outbox Lock &
-- Batch Catalog Service RPC
-- Migration: 20261128000200_production_hardening_and_variant_labels.sql
-- Additive & Idempotent.
-- ==============================================================================

-- ── 1. Tighten Storage RLS on `product-images` bucket (Admin-only mutations) ─
drop policy if exists "Allow upload to product-images" on storage.objects;
create policy "Allow admin upload to product-images"
  on storage.objects for insert
  to authenticated
  with check (bucket_id = 'product-images' and public.is_admin());

drop policy if exists "Allow update to product-images" on storage.objects;
create policy "Allow admin update to product-images"
  on storage.objects for update
  to authenticated
  using (bucket_id = 'product-images' and public.is_admin());

drop policy if exists "Allow delete from product-images" on storage.objects;
create policy "Allow admin delete from product-images"
  on storage.objects for delete
  to authenticated
  using (bucket_id = 'product-images' and public.is_admin());

revoke insert, update, delete on table storage.objects from anon;
revoke insert, update, delete on table storage.buckets from anon, authenticated;

-- ── 2. Lock down `mark_order_email_status` to service_role only ───────────────
revoke all on function public.mark_order_email_status(uuid, uuid, text, text, text, text) from public, anon, authenticated;

-- Allow email_outbox status `'awaiting_payment'` and `'cancelled'` cleanly
alter table public.email_outbox
  drop constraint if exists email_outbox_status_check;

alter table public.email_outbox
  add constraint email_outbox_status_check
  check (status in ('pending', 'awaiting_payment', 'sent', 'failed', 'queued_no_provider', 'cancelled'));

-- ── 3. Add optional concentration/format label onto `product_variants` (D4) ───
alter table public.product_variants
  add column if not exists label text;

-- ── 4. Full HTML escaping helper & hardened Invoice HTML builders ─────────────
create or replace function public.escape_html(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select replace(
    replace(
      replace(
        replace(
          replace(coalesce(p_text, ''), '&', '&amp;'),
          '<', '&lt;'
        ),
        '>', '&gt;'
      ),
      '"', '&quot;'
    ),
    '''', '&#39;'
  );
$$;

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
      public.escape_html(v_item ->> 'product_name'),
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
    || '<div style="margin-top:6px;font-size:18px;color:#7A5A22;">Grand Total (incl. applicable taxes): <strong>&#8377;%s</strong></div>'
    || '</div>'
    || '<p style="margin:18px 0 0;font-size:11px;color:#5E554B;">HSN 33030010 &middot; Prices inclusive of applicable GST &middot; Download the PDF invoice in your Profile for full statutory tax split.</p>'
    || '<p style="margin:10px 0 0;font-size:12px;color:#5E554B;">Questions? Reply to hello@makemyperfume.in &middot; Make My Perfume, Chennai</p>'
    || '</div></div></body></html>',
    public.escape_html(p_customer_name),
    public.escape_html(p_order_number),
    public.escape_html(p_invoice_number),
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    public.escape_html(v_pay_label),
    public.escape_html(replace(p_payment_status, '_', ' ')),
    public.escape_html(p_address),
    public.escape_html(p_city),
    public.escape_html(p_state),
    public.escape_html(p_pincode),
    public.escape_html(p_customer_phone),
    public.escape_html(p_customer_email),
    v_rows,
    to_char(p_subtotal, 'FM9,99,990'),
    case when p_shipping = 0 then 'Complimentary' else '&#8377;' || to_char(p_shipping, 'FM9,99,990') end,
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

create or replace function public.build_custom_perfume_invoice_html(
  p_request_ref text,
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
  p_upi_ref text,
  p_families text[],
  p_character text,
  p_notes text[],
  p_avoid text,
  p_intensity text,
  p_occasion text,
  p_size_ml integer,
  p_bottle_label text,
  p_packaging text,
  p_instructions text,
  p_total numeric
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_esc_name text := public.escape_html(p_customer_name);
  v_esc_label text := public.escape_html(coalesce(nullif(p_bottle_label, ''), 'House Signature Label'));
  v_esc_families text := public.escape_html(array_to_string(p_families, ', '));
  v_esc_notes text := case when coalesce(array_length(p_notes, 1), 0) > 0
    then public.escape_html(array_to_string(p_notes, ', '))
    else 'No specific note preferences' end;
  v_esc_avoid text := public.escape_html(coalesce(nullif(p_avoid, ''), 'None noted'));
  v_esc_occasion text := public.escape_html(coalesce(nullif(p_occasion, ''), 'Flexible'));
  v_esc_pkg text := public.escape_html(coalesce(p_packaging, 'Standard Packaging'));
  v_esc_instr text := public.escape_html(coalesce(nullif(p_instructions, ''), 'None'));
  v_pay_label text := case
    when p_payment_method = 'upi' then 'UPI (' || public.escape_html(coalesce(p_upi_ref, 'pending verification')) || ')'
    when p_payment_method = 'razorpay' then 'Online Payment (Razorpay)'
    else 'Cash on Delivery (COD)'
  end;
begin
  return format(
    '<!doctype html><html><body style="margin:0;padding:24px;background:#F1EDE6;color:#1A1612;font-family:Georgia,serif;">'
    || '<div style="max-width:680px;margin:0 auto;background:#FAF8F4;border:1px solid #D6CEC1;border-radius:12px;padding:32px;">'
    || '<div style="border-bottom:1px solid #D6CEC1;padding-bottom:16px;margin-bottom:20px;">'
    || '<p style="margin:0;font-size:11px;letter-spacing:0.2em;text-transform:uppercase;color:#7A5A22;font-family:sans-serif;">Make My Perfume &middot; Bespoke Atelier</p>'
    || '<h1 style="margin:6px 0 0;font-size:26px;font-weight:500;">Personalised Perfume Invoice &amp; Order</h1>'
    || '</div>'
    || '<table style="width:100%%;font-family:sans-serif;font-size:13px;margin-bottom:18px;">'
    || '<tr><td><strong>Request Ref:</strong> %s<br/><strong>Order No:</strong> %s<br/><strong>Invoice:</strong> %s</td>'
    || '<td style="text-align:right;"><strong>Date:</strong> %s<br/><strong>Payment:</strong> %s<br/><strong>Status:</strong> %s</td></tr>'
    || '</table>'
    || '<div style="background:#F1EDE6;border-radius:8px;padding:12px 16px;margin-bottom:18px;font-family:sans-serif;font-size:13px;">'
    || '<strong>Billed &amp; Shipped To:</strong><br/>%s<br/>%s, %s, %s %s<br/>Phone: %s &middot; Email: %s'
    || '</div>'
    || '<div style="border:1px solid #D6CEC1;border-radius:8px;padding:14px 16px;margin-bottom:18px;font-family:sans-serif;font-size:13px;line-height:1.55;">'
    || '<p style="margin:0 0 8px;font-weight:600;color:#7A5A22;text-transform:uppercase;letter-spacing:0.12em;font-size:11px;">Personalised Blend Brief</p>'
    || '<strong>Families:</strong> %s<br/>'
    || '<strong>Character:</strong> %s &middot; <strong>Intensity:</strong> %s<br/>'
    || '<strong>Preferred Notes:</strong> %s<br/>'
    || '<strong>Notes to Avoid:</strong> %s<br/>'
    || '<strong>Occasion:</strong> %s<br/>'
    || '<strong>Bottle:</strong> %s ml &middot; <strong>Label Name:</strong> %s &middot; <strong>Packaging:</strong> %s<br/>'
    || '<strong>Notes / Instructions:</strong> %s'
    || '</div>'
    || '<table style="width:100%%;border-collapse:collapse;font-family:sans-serif;font-size:13px;margin-bottom:18px;">'
    || '<tr style="border-bottom:2px solid #1A1612;"><th style="text-align:left;padding:8px 0;">Description</th><th style="text-align:right;padding:8px 0;">Total</th></tr>'
    || '<tr><td style="padding:10px 0;">Personalised Bespoke Perfume (%s ml EDP) &mdash; 1 bottle</td><td style="text-align:right;font-weight:600;">&#8377;%s</td></tr>'
    || '<tr><td style="padding:6px 0;color:#5E554B;">Shipping &amp; Packaging</td><td style="text-align:right;color:#5E554B;">Complimentary</td></tr>'
    || '<tr style="border-top:2px solid #1A1612;"><td style="padding:10px 0;font-weight:700;">Total Payable (incl. applicable taxes)</td><td style="text-align:right;font-weight:700;font-size:15px;">&#8377;%s</td></tr>'
    || '</table>'
    || '<p style="margin:0;font-size:11px;color:#5E554B;font-family:sans-serif;">HSN 33030010 &middot; Prices inclusive of applicable GST &middot; Crafted at Make My Perfume, Chennai.</p>'
    || '</div></body></html>',
    public.escape_html(p_request_ref),
    public.escape_html(p_order_number),
    public.escape_html(p_invoice_number),
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    v_pay_label,
    public.escape_html(replace(p_payment_status, '_', ' ')),
    v_esc_name,
    public.escape_html(p_address),
    public.escape_html(p_city),
    public.escape_html(p_state),
    public.escape_html(p_pincode),
    public.escape_html(p_customer_phone),
    public.escape_html(p_customer_email),
    v_esc_families,
    public.escape_html(p_character),
    public.escape_html(p_intensity),
    v_esc_notes,
    v_esc_avoid,
    v_esc_occasion,
    p_size_ml::text,
    v_esc_label,
    v_esc_pkg,
    v_esc_instr,
    p_size_ml::text,
    to_char(p_total, 'FM9,99,990'),
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

-- ── 5. Hold outbox emails until payment settles for Razorpay + allow clean cancel ─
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
  v_outbox_id uuid;
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;
  if p_gateway_payment_id is null or length(btrim(p_gateway_payment_id)) = 0 then
    raise exception 'gateway_payment_id is required';
  end if;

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
      order_status = case when order_status in ('placed', 'cancelled') then 'confirmed' else order_status end,
      gateway_order_id = coalesce(p_gateway_order_id, gateway_order_id),
      updated_at = now()
  where id = v_order.id;

  update public.perfume_custom_requests
  set request_status = case when request_status = 'pending_review' then 'in_review' else request_status end,
      updated_at = now()
  where order_id = v_order.id;

  update public.email_outbox
  set status = 'pending'
  where order_id = v_order.id
    and status = 'awaiting_payment'
  returning id into v_outbox_id;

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
    'outbox_id', v_outbox_id,
    'order_number', v_order.order_number,
    'invoice_number', v_order.invoice_number,
    'recipient_email', v_order.customer_email,
    'recipient_name', v_order.customer_name,
    'recipient_phone', v_order.customer_phone,
    'invoice_html', v_order.invoice_html,
    'payment_status', 'paid'
  );
end
$$;

revoke all on function public.confirm_order_payment(uuid, text, text, text, text, integer, jsonb) from public, anon, authenticated;

create or replace function public.release_unpaid_razorpay_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_order public.orders%rowtype;
  v_item record;
  v_var_id uuid;
  v_cur_qty integer;
  v_next_qty integer;
begin
  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    return jsonb_build_object('ok', false, 'reason', 'not_found');
  end if;

  if current_user <> 'service_role' and not public.is_admin() then
    if v_uid is null or v_order.customer_user_id <> v_uid then
      raise exception 'Forbidden: cannot release another customer order';
    end if;
  end if;

  if v_order.payment_method <> 'razorpay' or v_order.payment_status <> 'pending' or v_order.order_status <> 'placed' then
    return jsonb_build_object('ok', false, 'reason', 'not_releasable');
  end if;

  for v_item in
    select oi.product_id, oi.variant_sku, oi.size_ml, oi.quantity
    from public.order_items oi
    where oi.order_id = v_order.id
  loop
    if v_item.product_id is not null then
      select pv.id into v_var_id
      from public.product_variants pv
      where pv.product_id = v_item.product_id
        and ((v_item.variant_sku is not null and pv.sku = v_item.variant_sku) or pv.size_ml = v_item.size_ml)
      limit 1;

      if v_var_id is not null then
        select i.quantity into v_cur_qty
        from public.inventory i
        where i.variant_id = v_var_id
        for update;

        if v_cur_qty is not null then
          v_next_qty := v_cur_qty + coalesce(v_item.quantity, 0);
          update public.inventory
          set quantity = v_next_qty,
              availability = case
                when v_next_qty <= 0 then 'out_of_stock'
                when v_next_qty <= 5 then 'low_stock'
                else 'in_stock'
              end,
              updated_at = now()
          where variant_id = v_var_id;
        end if;
      end if;
    end if;
  end loop;

  update public.orders
  set order_status = 'cancelled',
      payment_status = 'failed',
      updated_at = now()
  where id = v_order.id;

  update public.email_outbox
  set status = 'cancelled'
  where order_id = v_order.id and status in ('pending', 'awaiting_payment');

  return jsonb_build_object('ok', true, 'released', true, 'order_id', v_order.id);
end
$$;

grant execute on function public.release_unpaid_razorpay_order(uuid) to authenticated;

-- ── 6. Trigger to mark new Razorpay email_outbox rows as awaiting_payment ─────
create or replace function public.trg_hold_razorpay_outbox()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pm text;
  v_ps text;
begin
  select payment_method, payment_status into v_pm, v_ps
  from public.orders
  where id = new.order_id;

  if v_pm = 'razorpay' and v_ps <> 'paid' and new.status = 'pending' then
    new.status := 'awaiting_payment';
  end if;
  return new;
end
$$;

drop trigger if exists hold_razorpay_outbox_before_insert on public.email_outbox;
create trigger hold_razorpay_outbox_before_insert
  before insert on public.email_outbox
  for each row execute function public.trg_hold_razorpay_outbox();

-- ── 7. Service-role Phase 4 Batch Catalog Upsert & Publish RPC ────────────────
create or replace function public.service_publish_catalog_batch(p_items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item jsonb;
  v_prod_id uuid;
  v_ft_id uuid;
  v_var jsonb;
  v_var_id uuid;
  v_img jsonb;
  v_cat text;
  v_cat_id uuid;
  v_fam text;
  v_fam_id uuid;
  v_now timestamptz := now();
  v_published integer := 0;
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;

  for v_item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    select id into v_ft_id
    from public.fragrance_types
    where slug = coalesce(nullif(v_item ->> 'fragranceTypeSlug', ''), 'inspired-fragrance')
    limit 1;

    insert into public.products (
      product_key, slug, title, source_title, tagline, description, notes,
      product_type, fragrance_type_id, availability, status,
      approved_at, published_at
    ) values (
      v_item ->> 'productKey',
      v_item ->> 'slug',
      v_item ->> 'title',
      coalesce(v_item ->> 'sourceTitle', v_item ->> 'title'),
      v_item ->> 'tagline',
      coalesce(v_item ->> 'description', ''),
      coalesce(v_item -> 'notes', '{"top":[],"heart":[],"base":[]}'::jsonb),
      coalesce(nullif(v_item ->> 'productType', ''), 'fragrance'),
      v_ft_id,
      coalesce(nullif(v_item ->> 'availability', ''), 'preorder'),
      'published',
      v_now,
      v_now
    )
    on conflict (product_key) do update set
      slug = excluded.slug,
      title = excluded.title,
      tagline = coalesce(nullif(excluded.tagline, ''), public.products.tagline),
      description = case when length(btrim(coalesce(public.products.description, ''))) > 0 then public.products.description else excluded.description end,
      notes = case when jsonb_array_length(coalesce(public.products.notes -> 'top', '[]'::jsonb)) > 0 then public.products.notes else excluded.notes end,
      product_type = excluded.product_type,
      fragrance_type_id = coalesce(excluded.fragrance_type_id, public.products.fragrance_type_id),
      availability = excluded.availability,
      status = 'published',
      approved_at = coalesce(public.products.approved_at, v_now),
      published_at = coalesce(public.products.published_at, v_now)
    returning id into v_prod_id;

    for v_var in select * from jsonb_array_elements(coalesce(v_item -> 'variants', '[]'::jsonb))
    loop
      insert into public.product_variants (product_id, sku, size_ml, label, price_inr, is_active)
      values (
        v_prod_id,
        v_var ->> 'sku',
        (v_var ->> 'size_ml')::integer,
        nullif(btrim(coalesce(v_var ->> 'label', '')), ''),
        (v_var ->> 'price_inr')::numeric,
        true
      )
      on conflict (sku) do update set
        product_id = v_prod_id,
        size_ml = excluded.size_ml,
        label = coalesce(excluded.label, public.product_variants.label),
        price_inr = excluded.price_inr,
        is_active = true
      returning id into v_var_id;

      insert into public.inventory (variant_id, availability, quantity)
      values (v_var_id, coalesce(nullif(v_item ->> 'availability', ''), 'preorder'), null)
      on conflict (variant_id) do update set
        availability = excluded.availability;
    end loop;

    for v_cat in select * from jsonb_array_elements_text(coalesce(v_item -> 'categorySlugs', '[]'::jsonb))
    loop
      select id into v_cat_id from public.categories where slug = v_cat limit 1;
      if v_cat_id is not null then
        insert into public.product_categories (product_id, category_id)
        values (v_prod_id, v_cat_id)
        on conflict do nothing;
      end if;
    end loop;

    for v_fam in select * from jsonb_array_elements_text(coalesce(v_item -> 'scentFamilies', '[]'::jsonb))
    loop
      select id into v_fam_id from public.scent_families where name = v_fam limit 1;
      if v_fam_id is not null then
        insert into public.product_scent_families (product_id, family_id)
        values (v_prod_id, v_fam_id)
        on conflict do nothing;
      end if;
    end loop;

    for v_img in select * from jsonb_array_elements(coalesce(v_item -> 'images', '[]'::jsonb))
    loop
      if nullif(btrim(coalesce(v_img ->> 'publicUrl', '')), '') is not null then
        insert into public.product_images (
          product_id, storage_path, url, alt_text, sort_order, verification_status, source
        ) values (
          v_prod_id,
          v_img ->> 'storagePath',
          v_img ->> 'publicUrl',
          coalesce(v_img ->> 'altText', v_item ->> 'title'),
          coalesce((v_img ->> 'sortOrder')::integer, 1),
          'verified',
          coalesce(v_item ->> 'imageSource', 'atelier-hybrid')
        )
        on conflict (product_id, sort_order) do update set
          storage_path = excluded.storage_path,
          url = excluded.url,
          alt_text = excluded.alt_text,
          verification_status = 'verified',
          source = excluded.source;
      end if;
    end loop;

    v_published := v_published + 1;
  end loop;

  return jsonb_build_object('ok', true, 'published_count', v_published);
end
$$;

revoke all on function public.service_publish_catalog_batch(jsonb) from public, anon, authenticated;

-- Ensure storefront anon & authenticated roles have full select on catalog tables (RLS governs rows)
grant select on public.products, public.product_variants, public.inventory to anon, authenticated;

