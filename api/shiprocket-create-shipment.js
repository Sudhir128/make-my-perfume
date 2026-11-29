import { fetchWithTimeout, parseJsonBody, verifySupabaseCaller } from './_utils.js';

/**
 * Admin-authenticated Shiprocket 3PL Shipment Creation (/api/shiprocket-create-shipment).
 * Verifies admin JWT via Supabase Auth + `admin_users`, rejects cancelled orders,
 * never invents fake AWBs when carrier assignment is async, and adds network timeouts.
 */
export async function createShiprocketShipmentPayload(body, env = process.env, fetchImpl = fetch, authHeader = '') {
  const email = (env.SHIPROCKET_EMAIL || '').trim();
  const password = (env.SHIPROCKET_PASSWORD || '').trim();
  const pickupLocation = (env.SHIPROCKET_PICKUP_LOCATION || 'Primary').trim();

  if (!email || !password) {
    return {
      statusCode: 503,
      payload: {
        ok: false,
        configured: false,
        mode: 'manual',
        error: 'Shiprocket API credentials are not configured yet; continue using manual AWB entry in /admin.',
      },
    };
  }

  const caller = await verifySupabaseCaller(authHeader, env, fetchImpl);
  if (!caller.configured) {
    return { statusCode: 503, payload: { ok: false, error: 'Supabase authentication must be configured before automated Shiprocket dispatch.' } };
  }
  if (!caller.authenticated) {
    return { statusCode: 401, payload: { ok: false, error: 'Admin authentication required.' } };
  }
  if (!caller.isAdmin && !caller.isServiceRole) {
    return { statusCode: 403, payload: { ok: false, error: 'Forbidden: admin access required for Shiprocket dispatch.' } };
  }

  let { orderNumber, orderDate, customerName, customerEmail, customerPhone, shippingAddress, city, state, pincode, paymentMethod, subtotalInr, items } =
    body || {};
  const supabaseUrl = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();

  if (body?.orderId && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(String(body.orderId))) {
    const oRes = await fetchWithTimeout(
      `${supabaseUrl}/rest/v1/orders?id=eq.${encodeURIComponent(body.orderId)}&select=id,order_number,order_status,payment_method,subtotal_inr,customer_name,customer_email,customer_phone,shipping_address,city,state,pincode,created_at,order_items(product_name,variant_sku,quantity,unit_price_inr)`,
      { headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` } },
      6000,
      fetchImpl,
    );
    if (oRes.ok) {
      const rows = await oRes.json().catch(() => []);
      const ord = Array.isArray(rows) ? rows[0] : null;
      if (ord) {
        if (ord.order_status === 'cancelled') {
          return { statusCode: 409, payload: { ok: false, error: 'Cannot create Shiprocket shipment for a cancelled order.' } };
        }
        orderNumber = ord.order_number;
        orderDate = ord.created_at;
        customerName = ord.customer_name;
        customerEmail = ord.customer_email;
        customerPhone = ord.customer_phone;
        shippingAddress = ord.shipping_address;
        city = ord.city;
        state = ord.state;
        pincode = ord.pincode;
        paymentMethod = ord.payment_method;
        subtotalInr = ord.subtotal_inr;
        if (Array.isArray(ord.order_items) && ord.order_items.length > 0) items = ord.order_items;
      }
    }
  }

  if (!orderNumber || !customerName || !customerPhone || !shippingAddress || !city || !state || !pincode) {
    return { statusCode: 400, payload: { ok: false, error: 'Missing required shipment address/order details.' } };
  }

  const authRes = await fetchWithTimeout(
    'https://apiv2.shiprocket.in/v1/external/auth/login',
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    },
    6000,
    fetchImpl,
  );
  const authJson = await authRes.json().catch(() => ({}));
  if (!authRes.ok || !authJson.token) {
    return { statusCode: 502, payload: { ok: false, error: authJson.message || 'Shiprocket authentication failed.' } };
  }

  const [firstName, ...rest] = String(customerName).trim().split(/\s+/);
  const adhocBody = {
    order_id: orderNumber,
    order_date: (orderDate || new Date().toISOString()).slice(0, 16).replace('T', ' '),
    pickup_location: pickupLocation,
    billing_customer_name: firstName || 'Customer',
    billing_last_name: rest.join(' ') || '-',
    billing_address: shippingAddress,
    billing_city: city,
    billing_pincode: String(pincode).replace(/\s+/g, ''),
    billing_state: state,
    billing_country: 'India',
    billing_email: customerEmail || 'orders@makemyperfume.in',
    billing_phone: String(customerPhone).replace(/[^0-9]/g, '').slice(-10),
    shipping_is_billing: true,
    order_items: (Array.isArray(items) && items.length > 0 ? items : [{ product_name: 'Fragrance', sku: 'MMP-CUSTOM', quantity: 1, unit_price_inr: subtotalInr || 990 }]).map(
      (it, idx) => ({
        name: it.product_name || 'Fragrance',
        sku: it.variant_sku || `MMP-${idx + 1}`,
        units: Number(it.quantity || 1),
        selling_price: Number(it.unit_price_inr || subtotalInr || 990),
      }),
    ),
    payment_method: paymentMethod === 'cod' ? 'COD' : 'Prepaid',
    sub_total: Number(subtotalInr || 990),
    length: 14,
    breadth: 10,
    height: 12,
    weight: 0.35,
  };

  const shipRes = await fetchWithTimeout(
    'https://apiv2.shiprocket.in/v1/external/orders/create/adhoc',
    {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${authJson.token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(adhocBody),
    },
    8000,
    fetchImpl,
  );
  const shipJson = await shipRes.json().catch(() => ({}));
  if (!shipRes.ok || !shipJson.order_id) {
    return {
      statusCode: 502,
      payload: { ok: false, error: shipJson.message || `Shiprocket order creation failed (HTTP ${shipRes.status}).` },
    };
  }

  const realAwb = typeof shipJson.awb_code === 'string' && shipJson.awb_code.trim() ? shipJson.awb_code.trim() : null;
  return {
    statusCode: 200,
    payload: {
      ok: true,
      configured: true,
      shiprocketOrderId: shipJson.order_id,
      shipmentId: shipJson.shipment_id,
      courierName: shipJson.courier_name || 'Shiprocket',
      awbCode: realAwb,
      awaitingCourierAssignment: !realAwb,
      trackingUrl: realAwb ? `https://shiprocket.co/tracking/${encodeURIComponent(realAwb)}` : null,
    },
  };
}

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, error: 'Method not allowed' });
    return;
  }
  try {
    const body = await parseJsonBody(req);
    const result = await createShiprocketShipmentPayload(body, process.env, fetch, req.headers.authorization || '');
    res.setHeader('Content-Type', 'application/json');
    res.status(result.statusCode).send(JSON.stringify(result.payload));
  } catch (err) {
    res.status(400).json({ ok: false, error: err instanceof Error ? err.message : 'Invalid request payload.' });
  }
}
