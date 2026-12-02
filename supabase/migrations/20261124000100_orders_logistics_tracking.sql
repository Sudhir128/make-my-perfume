-- ==============================================================================
-- Make My Perfume: Logistics & Order Tracking Schema Extension
-- Migration: 20261124000100_orders_logistics_tracking.sql
-- Additive & Idempotent. Extends orders and custom perfume requests with
-- complete logistics, courier tracking metadata, admin fulfillment RPCs,
-- and public order tracking capabilities.
-- ==============================================================================

-- ── 1. Add logistics tracking columns to public.orders ───────────────────────
alter table public.orders
  add column if not exists courier_name text,
  add column if not exists tracking_number text,
  add column if not exists tracking_url text,
  add column if not exists shipped_at timestamptz,
  add column if not exists estimated_delivery_at timestamptz,
  add column if not exists shipping_status text default 'unfulfilled';

alter table public.orders
  drop constraint if exists orders_shipping_status_check;

alter table public.orders
  add constraint orders_shipping_status_check
  check (shipping_status in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto'));

update public.orders
set shipping_status = 'unfulfilled'
where shipping_status is null;

create index if not exists orders_shipping_status_idx
  on public.orders (shipping_status);

create index if not exists orders_tracking_number_idx
  on public.orders (tracking_number)
  where tracking_number is not null;

-- ── 2. Add logistics tracking columns to public.perfume_custom_requests ───────
alter table public.perfume_custom_requests
  add column if not exists courier_name text,
  add column if not exists tracking_number text,
  add column if not exists tracking_url text,
  add column if not exists shipped_at timestamptz,
  add column if not exists estimated_delivery_at timestamptz,
  add column if not exists shipping_status text default 'unfulfilled';

alter table public.perfume_custom_requests
  drop constraint if exists perfume_custom_requests_shipping_status_check;

alter table public.perfume_custom_requests
  add constraint perfume_custom_requests_shipping_status_check
  check (shipping_status in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto'));

update public.perfume_custom_requests
set shipping_status = 'unfulfilled'
where shipping_status is null;

create index if not exists perfume_custom_requests_shipping_status_idx
  on public.perfume_custom_requests (shipping_status);

create index if not exists perfume_custom_requests_tracking_number_idx
  on public.perfume_custom_requests (tracking_number)
  where tracking_number is not null;

-- ── 3. Admin Order Fulfillment & Logistics RPC ───────────────────────────────
create or replace function public.admin_update_order_shipping(
  p_order_id uuid,
  p_courier text default null,
  p_tracking_number text default null,
  p_tracking_url text default null,
  p_shipping_status text default null,
  p_estimated_delivery timestamptz default null,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_order public.orders%rowtype;
  v_new_shipping_status text;
  v_new_order_status text;
  v_shipped_at timestamptz;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found';
  end if;

  v_new_shipping_status := coalesce(nullif(btrim(p_shipping_status), ''), v_order.shipping_status, 'unfulfilled');

  if v_new_shipping_status not in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto') then
    raise exception 'Invalid shipping status: %', v_new_shipping_status;
  end if;

  v_new_order_status := case
    when v_new_shipping_status in ('in_transit', 'out_for_delivery') then 'shipped'
    when v_new_shipping_status = 'delivered' then 'delivered'
    else v_order.order_status
  end;

  v_shipped_at := case
    when v_new_shipping_status in ('in_transit', 'out_for_delivery', 'delivered') and v_order.shipped_at is null then now()
    else v_order.shipped_at
  end;

  update public.orders
  set
    courier_name = coalesce(p_courier, courier_name),
    tracking_number = coalesce(p_tracking_number, tracking_number),
    tracking_url = coalesce(p_tracking_url, tracking_url),
    shipping_status = v_new_shipping_status,
    order_status = v_new_order_status,
    shipped_at = v_shipped_at,
    estimated_delivery_at = coalesce(p_estimated_delivery, estimated_delivery_at),
    notes = case
      when p_notes is not null and length(btrim(p_notes)) > 0 then
        case
          when notes is null or length(btrim(notes)) = 0 then btrim(p_notes)
          else notes || E'\n' || btrim(p_notes)
        end
      else notes
    end
  where id = p_order_id
  returning * into v_order;

  -- Synchronize linked custom perfume request if present
  update public.perfume_custom_requests
  set
    courier_name = v_order.courier_name,
    tracking_number = v_order.tracking_number,
    tracking_url = v_order.tracking_url,
    shipping_status = v_order.shipping_status,
    shipped_at = v_order.shipped_at,
    estimated_delivery_at = v_order.estimated_delivery_at,
    staff_notes = case
      when p_notes is not null and length(btrim(p_notes)) > 0 then
        case
          when staff_notes is null or length(btrim(staff_notes)) = 0 then btrim(p_notes)
          else staff_notes || E'\n' || btrim(p_notes)
        end
      else staff_notes
    end
  where order_id = p_order_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'order.shipping_updated',
    'order',
    p_order_id::text,
    'Order ' || v_order.order_number || ' fulfillment updated -> shipping: ' || v_order.shipping_status || ', courier: ' || coalesce(v_order.courier_name, 'N/A') || ', tracking: ' || coalesce(v_order.tracking_number, 'N/A'),
    jsonb_build_object(
      'order_id', p_order_id,
      'order_number', v_order.order_number,
      'courier_name', v_order.courier_name,
      'tracking_number', v_order.tracking_number,
      'tracking_url', v_order.tracking_url,
      'shipping_status', v_order.shipping_status,
      'order_status', v_order.order_status,
      'shipped_at', v_order.shipped_at,
      'estimated_delivery_at', v_order.estimated_delivery_at,
      'notes', p_notes
    )
  );

  return jsonb_build_object(
    'ok', true,
    'order_id', v_order.id,
    'order_number', v_order.order_number,
    'shipping_status', v_order.shipping_status,
    'order_status', v_order.order_status
  );
end;
$$;

revoke all on function public.admin_update_order_shipping(uuid, text, text, text, text, timestamptz, text) from public;
grant execute on function public.admin_update_order_shipping(uuid, text, text, text, text, timestamptz, text) to authenticated;

-- ── 4. Admin Bespoke Custom Perfume Fulfillment & Logistics RPC ──────────────
create or replace function public.admin_update_custom_order_shipping(
  p_order_id uuid,
  p_courier text default null,
  p_tracking_number text default null,
  p_tracking_url text default null,
  p_shipping_status text default null,
  p_estimated_delivery timestamptz default null,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_req public.perfume_custom_requests%rowtype;
  v_ord public.orders%rowtype;
  v_new_shipping_status text;
  v_new_order_status text;
  v_shipped_at timestamptz;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  select * into v_req
  from public.perfume_custom_requests
  where id = p_order_id or order_id = p_order_id
  limit 1
  for update;

  if not found then
    raise exception 'Custom perfume request not found';
  end if;

  v_new_shipping_status := coalesce(nullif(btrim(p_shipping_status), ''), v_req.shipping_status, 'unfulfilled');

  if v_new_shipping_status not in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto') then
    raise exception 'Invalid shipping status: %', v_new_shipping_status;
  end if;

  v_shipped_at := case
    when v_new_shipping_status in ('in_transit', 'out_for_delivery', 'delivered') and v_req.shipped_at is null then now()
    else v_req.shipped_at
  end;

  update public.perfume_custom_requests
  set
    courier_name = coalesce(p_courier, courier_name),
    tracking_number = coalesce(p_tracking_number, tracking_number),
    tracking_url = coalesce(p_tracking_url, tracking_url),
    shipping_status = v_new_shipping_status,
    shipped_at = v_shipped_at,
    estimated_delivery_at = coalesce(p_estimated_delivery, estimated_delivery_at),
    staff_notes = case
      when p_notes is not null and length(btrim(p_notes)) > 0 then
        case
          when staff_notes is null or length(btrim(staff_notes)) = 0 then btrim(p_notes)
          else staff_notes || E'\n' || btrim(p_notes)
        end
      else staff_notes
    end
  where id = v_req.id
  returning * into v_req;

  -- Synchronize linked order if exists
  if v_req.order_id is not null then
    select * into v_ord from public.orders where id = v_req.order_id for update;
    if found then
      v_new_order_status := case
        when v_new_shipping_status in ('in_transit', 'out_for_delivery') then 'shipped'
        when v_new_shipping_status = 'delivered' then 'delivered'
        else v_ord.order_status
      end;

      update public.orders
      set
        courier_name = v_req.courier_name,
        tracking_number = v_req.tracking_number,
        tracking_url = v_req.tracking_url,
        shipping_status = v_new_shipping_status,
        order_status = v_new_order_status,
        shipped_at = v_shipped_at,
        estimated_delivery_at = coalesce(p_estimated_delivery, estimated_delivery_at),
        notes = case
          when p_notes is not null and length(btrim(p_notes)) > 0 then
            case
              when notes is null or length(btrim(notes)) = 0 then btrim(p_notes)
              else notes || E'\n' || btrim(p_notes)
            end
          else notes
        end
      where id = v_ord.id;
    end if;
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'custom_perfume.shipping_updated',
    'perfume_custom_requests',
    v_req.id::text,
    'Bespoke perfume ' || v_req.request_ref || ' fulfillment updated -> shipping: ' || v_req.shipping_status || ', courier: ' || coalesce(v_req.courier_name, 'N/A') || ', tracking: ' || coalesce(v_req.tracking_number, 'N/A'),
    jsonb_build_object(
      'request_id', v_req.id,
      'request_ref', v_req.request_ref,
      'order_id', v_req.order_id,
      'courier_name', v_req.courier_name,
      'tracking_number', v_req.tracking_number,
      'tracking_url', v_req.tracking_url,
      'shipping_status', v_req.shipping_status,
      'shipped_at', v_req.shipped_at,
      'estimated_delivery_at', v_req.estimated_delivery_at,
      'notes', p_notes
    )
  );

  return jsonb_build_object(
    'ok', true,
    'request_id', v_req.id,
    'request_ref', v_req.request_ref,
    'shipping_status', v_req.shipping_status
  );
end;
$$;

revoke all on function public.admin_update_custom_order_shipping(uuid, text, text, text, text, timestamptz, text) from public;
grant execute on function public.admin_update_custom_order_shipping(uuid, text, text, text, text, timestamptz, text) to authenticated;

-- ── 5. Public Order Tracking RPC (Sanitized, No Auth Required) ───────────────
create or replace function public.track_order_public(
  p_order_number text,
  p_contact text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_num text := upper(btrim(coalesce(p_order_number, '')));
  v_contact text := btrim(coalesce(p_contact, ''));
  v_email text := lower(v_contact);
  v_digits text := regexp_replace(v_contact, '[^0-9]', '', 'g');
  v_res jsonb;
begin
  if v_num = '' or v_contact = '' then
    return null;
  end if;

  -- 1. Try matching against public.orders (and linked custom perfume request)
  select jsonb_build_object(
    'order_number', o.order_number,
    'orderNumber', o.order_number,
    'created_at', o.created_at,
    'createdAt', o.created_at,
    'order_status', o.order_status,
    'orderStatus', o.order_status,
    'shipping_status', coalesce(o.shipping_status, 'unfulfilled'),
    'shippingStatus', coalesce(o.shipping_status, 'unfulfilled'),
    'courier_name', o.courier_name,
    'courierName', o.courier_name,
    'tracking_number', o.tracking_number,
    'trackingNumber', o.tracking_number,
    'tracking_url', o.tracking_url,
    'trackingUrl', o.tracking_url,
    'shipped_at', o.shipped_at,
    'shippedAt', o.shipped_at,
    'estimated_delivery_at', o.estimated_delivery_at,
    'estimatedDeliveryAt', o.estimated_delivery_at,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'product_name', oi.product_name,
        'productName', oi.product_name,
        'product_slug', oi.product_slug,
        'productSlug', oi.product_slug,
        'size_ml', oi.size_ml,
        'sizeMl', oi.size_ml,
        'quantity', oi.quantity,
        'collection', oi.collection
      ))
      from public.order_items oi
      where oi.order_id = o.id
    ), '[]'::jsonb)
  )
  into v_res
  from public.orders o
  left join public.perfume_custom_requests r on r.order_id = o.id
  where (
    upper(o.order_number) = v_num
    or upper(coalesce(r.request_ref, '')) = v_num
  )
  and (
    -- Email match on order or bespoke request
    (v_email like '%@%' and (lower(o.customer_email) = v_email or lower(coalesce(r.email, '')) = v_email))
    or
    -- Phone digit match (exact or last 10 digits match)
    (
      length(v_digits) >= 7 and (
        regexp_replace(o.customer_phone, '[^0-9]', '', 'g') = v_digits
        or (length(v_digits) >= 10 and length(regexp_replace(o.customer_phone, '[^0-9]', '', 'g')) >= 10
            and right(regexp_replace(o.customer_phone, '[^0-9]', '', 'g'), 10) = right(v_digits, 10))
        or (r.mobile_number is not null and regexp_replace(r.mobile_number, '[^0-9]', '', 'g') = v_digits)
        or (r.mobile_number is not null and length(v_digits) >= 10 and length(regexp_replace(r.mobile_number, '[^0-9]', '', 'g')) >= 10
            and right(regexp_replace(r.mobile_number, '[^0-9]', '', 'g'), 10) = right(v_digits, 10))
      )
    )
  )
  limit 1;

  if v_res is not null then
    return v_res;
  end if;

  -- 2. Fallback check for unlinked bespoke custom requests (pre-order consultation stage)
  select jsonb_build_object(
    'order_number', r.request_ref,
    'orderNumber', r.request_ref,
    'created_at', r.created_at,
    'createdAt', r.created_at,
    'order_status', r.request_status,
    'orderStatus', r.request_status,
    'shipping_status', coalesce(r.shipping_status, 'unfulfilled'),
    'shippingStatus', coalesce(r.shipping_status, 'unfulfilled'),
    'courier_name', r.courier_name,
    'courierName', r.courier_name,
    'tracking_number', r.tracking_number,
    'trackingNumber', r.tracking_number,
    'tracking_url', r.tracking_url,
    'trackingUrl', r.tracking_url,
    'shipped_at', r.shipped_at,
    'shippedAt', r.shipped_at,
    'estimated_delivery_at', r.estimated_delivery_at,
    'estimatedDeliveryAt', r.estimated_delivery_at,
    'items', jsonb_build_array(jsonb_build_object(
      'product_name', 'Bespoke Custom Perfume (' || array_to_string(r.families, ', ') || ')',
      'productName', 'Bespoke Custom Perfume (' || array_to_string(r.families, ', ') || ')',
      'size_ml', r.bottle_size_ml,
      'sizeMl', r.bottle_size_ml,
      'quantity', 1,
      'collection', 'Bespoke'
    ))
  )
  into v_res
  from public.perfume_custom_requests r
  where upper(r.request_ref) = v_num
  and (
    (v_email like '%@%' and lower(coalesce(r.email, '')) = v_email)
    or
    (
      length(v_digits) >= 7 and (
        regexp_replace(r.mobile_number, '[^0-9]', '', 'g') = v_digits
        or (length(v_digits) >= 10 and length(regexp_replace(r.mobile_number, '[^0-9]', '', 'g')) >= 10
            and right(regexp_replace(r.mobile_number, '[^0-9]', '', 'g'), 10) = right(v_digits, 10))
      )
    )
  )
  limit 1;

  return v_res;
end;
$$;

revoke all on function public.track_order_public(text, text) from public;
grant execute on function public.track_order_public(text, text) to anon, authenticated;

-- ── 6. Update admin_list_orders to include tracking metadata ─────────────────
create or replace function public.admin_list_orders()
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
        o.id,
        o.order_number,
        o.invoice_number,
        o.customer_name,
        o.customer_email,
        o.customer_phone,
        o.shipping_address,
        o.city,
        o.state,
        o.pincode,
        o.payment_method,
        o.payment_status,
        o.upi_reference,
        o.order_status,
        o.subtotal_inr,
        o.shipping_inr,
        o.total_inr,
        o.invoice_html,
        o.email_status,
        o.email_error,
        o.notes,
        o.created_at,
        o.updated_at,
        o.courier_name,
        o.tracking_number,
        o.tracking_url,
        o.shipped_at,
        o.estimated_delivery_at,
        coalesce(o.shipping_status, 'unfulfilled') as shipping_status,
        (select eo.id from public.email_outbox eo where eo.order_id = o.id order by eo.created_at desc limit 1) as outbox_id,
        coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', oi.id,
            'product_slug', oi.product_slug,
            'product_name', oi.product_name,
            'collection', oi.collection,
            'size_ml', oi.size_ml,
            'unit_price_inr', oi.unit_price_inr,
            'quantity', oi.quantity,
            'line_total_inr', oi.line_total_inr
          ))
          from public.order_items oi
          where oi.order_id = o.id
        ), '[]'::jsonb) as items
      from public.orders o
      order by o.created_at desc
    ) q
  ), '[]'::jsonb);
end;
$$;

grant execute on function public.admin_list_orders() to authenticated;

-- ── 7. Update admin_list_personalised_orders to include tracking metadata ───
create or replace function public.admin_list_personalised_orders()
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
        r.id,
        r.request_ref,
        r.order_id,
        r.full_name,
        r.mobile_number,
        r.email,
        r.families,
        r.fragrance_character,
        r.preferred_notes,
        r.notes_to_avoid,
        r.intensity,
        r.occasion,
        r.bottle_size_ml,
        r.bottle_label,
        r.packaging,
        r.additional_instructions,
        r.consent_accepted,
        r.consent_at,
        r.request_status,
        r.quoted_price_inr,
        r.staff_notes,
        r.created_at,
        coalesce(r.courier_name, o.courier_name) as courier_name,
        coalesce(r.tracking_number, o.tracking_number) as tracking_number,
        coalesce(r.tracking_url, o.tracking_url) as tracking_url,
        coalesce(r.shipped_at, o.shipped_at) as shipped_at,
        coalesce(r.estimated_delivery_at, o.estimated_delivery_at) as estimated_delivery_at,
        coalesce(r.shipping_status, o.shipping_status, 'unfulfilled') as shipping_status,
        o.order_number,
        o.invoice_number,
        o.shipping_address,
        o.city,
        o.state,
        o.pincode,
        o.payment_method,
        o.payment_status,
        o.upi_reference,
        o.order_status,
        o.total_inr,
        o.invoice_html,
        o.email_status,
        (select eo.id from public.email_outbox eo where eo.order_id = o.id order by eo.created_at desc limit 1) as outbox_id
      from public.perfume_custom_requests r
      left join public.orders o on o.id = r.order_id
      order by r.created_at desc
    ) q
  ), '[]'::jsonb);
end;
$$;

grant execute on function public.admin_list_personalised_orders() to authenticated;

-- ── 8. Update list_my_orders to include tracking metadata for customer portal ──
create or replace function public.list_my_orders()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
begin
  if v_uid is null then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'orderId', o.id,
        'orderNumber', o.order_number,
        'invoiceNumber', o.invoice_number,
        'customerName', o.customer_name,
        'customerEmail', o.customer_email,
        'paymentMethod', o.payment_method,
        'paymentStatus', o.payment_status,
        'orderStatus', o.order_status,
        'shippingStatus', coalesce(o.shipping_status, 'unfulfilled'),
        'courierName', o.courier_name,
        'trackingNumber', o.tracking_number,
        'trackingUrl', o.tracking_url,
        'shippedAt', o.shipped_at,
        'estimatedDeliveryAt', o.estimated_delivery_at,
        'courier_name', o.courier_name,
        'tracking_number', o.tracking_number,
        'tracking_url', o.tracking_url,
        'shipped_at', o.shipped_at,
        'estimated_delivery_at', o.estimated_delivery_at,
        'shipping_status', coalesce(o.shipping_status, 'unfulfilled'),
        'upiReference', o.upi_reference,
        'subtotalInr', o.subtotal_inr,
        'shippingInr', o.shipping_inr,
        'totalInr', o.total_inr,
        'createdAt', o.created_at,
        'invoiceHtml', coalesce(o.invoice_html, ''),
        'emailStatus', o.email_status,
        'items', coalesce((
          select jsonb_agg(
            jsonb_build_object(
              'product_slug', oi.product_slug,
              'product_name', oi.product_name,
              'collection', oi.collection,
              'size_ml', oi.size_ml,
              'unit_price_inr', oi.unit_price_inr,
              'quantity', oi.quantity,
              'line_total_inr', oi.line_total_inr
            )
          )
          from public.order_items oi
          where oi.order_id = o.id
        ), '[]'::jsonb)
      )
      order by o.created_at desc
    )
    from public.orders o
    where o.customer_user_id = v_uid
       or (o.customer_user_id is null and v_email is not null and lower(o.customer_email) = v_email)
  ), '[]'::jsonb);
end;
$$;

grant execute on function public.list_my_orders() to authenticated;
