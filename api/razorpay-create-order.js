import { fetchWithTimeout, parseJsonBody, verifySupabaseCaller } from './_utils.js';

/**
 * Serverless Razorpay Order Creation (/api/razorpay-create-order).
 * Requires authenticated caller matching `order.customer_user_id` (or admin),
 * reuses unpaid `gateway_order_id` when present, reads authoritative order total
 * from PostgreSQL, and persists gateway reference fail-closed.
 */
export async function createRazorpayOrderPayload(body, env = process.env, fetchImpl = fetch, authHeader = '') {
  const orderId = typeof body?.orderId === 'string' ? body.orderId.trim() : '';
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(orderId)) {
    return {
      statusCode: 400,
      payload: { ok: false, error: 'Valid orderId UUID is required.' },
    };
  }

  const keyId = (env.RAZORPAY_KEY_ID || env.VITE_RAZORPAY_KEY_ID || '').trim();
  const keySecret = (env.RAZORPAY_KEY_SECRET || '').trim();
  const supabaseUrl = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();

  if (!keyId || !keySecret || !supabaseUrl || !serviceKey) {
    return {
      statusCode: 503,
      payload: {
        ok: false,
        configured: false,
        error: 'Razorpay payment gateway is not configured on the server yet (set RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET, SUPABASE_PROJECT_URL, SUPABASE_SERVICE_ROLE_KEY).',
      },
    };
  }

  const caller = await verifySupabaseCaller(authHeader, env, fetchImpl);
  if (!caller.authenticated) {
    return { statusCode: 401, payload: { ok: false, error: 'Authentication required to initialize online payment.' } };
  }

  const orderRes = await fetchWithTimeout(
    `${supabaseUrl}/rest/v1/orders?id=eq.${encodeURIComponent(orderId)}&select=id,order_number,total_inr,payment_status,customer_user_id,gateway_order_id,customer_name,customer_email,customer_phone`,
    {
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
      },
    },
    6000,
    fetchImpl,
  );
  if (!orderRes.ok) {
    return {
      statusCode: 502,
      payload: { ok: false, error: `Failed to verify order from database (HTTP ${orderRes.status}).` },
    };
  }
  const rows = await orderRes.json();
  const order = Array.isArray(rows) ? rows[0] : null;
  if (!order) {
    return { statusCode: 404, payload: { ok: false, error: 'Order not found.' } };
  }
  if (!caller.isAdmin && !caller.isServiceRole && order.customer_user_id !== caller.userId) {
    return { statusCode: 403, payload: { ok: false, error: 'Forbidden: you do not own this order.' } };
  }
  if (order.payment_status === 'paid') {
    return { statusCode: 409, payload: { ok: false, error: 'Order is already paid.' } };
  }

  const amountPaise = Math.round(Number(order.total_inr) * 100);
  if (!Number.isFinite(amountPaise) || amountPaise <= 0) {
    return { statusCode: 400, payload: { ok: false, error: 'Invalid authoritative order amount.' } };
  }

  if (order.gateway_order_id && typeof order.gateway_order_id === 'string') {
    return {
      statusCode: 200,
      payload: {
        ok: true,
        configured: true,
        keyId,
        razorpayOrderId: order.gateway_order_id,
        amountPaise,
        currency: 'INR',
        orderId: order.id,
        orderNumber: order.order_number,
        customer: {
          name: order.customer_name,
          email: order.customer_email,
          phone: order.customer_phone,
        },
      },
    };
  }

  const basicAuth = Buffer.from(`${keyId}:${keySecret}`, 'utf8').toString('base64');
  const rpRes = await fetchWithTimeout(
    'https://api.razorpay.com/v1/orders',
    {
      method: 'POST',
      headers: {
        Authorization: `Basic ${basicAuth}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        amount: amountPaise,
        currency: 'INR',
        receipt: order.order_number,
        notes: {
          mmp_order_id: order.id,
          order_number: order.order_number,
        },
      }),
    },
    6000,
    fetchImpl,
  );

  const rpJson = await rpRes.json().catch(() => ({}));
  if (!rpRes.ok || !rpJson.id) {
    return {
      statusCode: 502,
      payload: {
        ok: false,
        error: rpJson?.error?.description || `Razorpay order creation failed (HTTP ${rpRes.status}).`,
      },
    };
  }

  const refRes = await fetchWithTimeout(
    `${supabaseUrl}/rest/v1/rpc/set_order_gateway_reference`,
    {
      method: 'POST',
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        p_order_id: order.id,
        p_gateway_order_id: rpJson.id,
      }),
    },
    6000,
    fetchImpl,
  );
  if (!refRes.ok) {
    return {
      statusCode: 502,
      payload: { ok: false, error: 'Failed binding Razorpay order reference in database.' },
    };
  }

  return {
    statusCode: 200,
    payload: {
      ok: true,
      configured: true,
      keyId,
      razorpayOrderId: rpJson.id,
      amountPaise,
      currency: 'INR',
      orderId: order.id,
      orderNumber: order.order_number,
      customer: {
        name: order.customer_name,
        email: order.customer_email,
        phone: order.customer_phone,
      },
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
    const result = await createRazorpayOrderPayload(body, process.env, fetch, req.headers.authorization || '');
    res.setHeader('Content-Type', 'application/json');
    res.status(result.statusCode).send(JSON.stringify(result.payload));
  } catch (err) {
    res.status(400).json({ ok: false, error: err instanceof Error ? err.message : 'Invalid request payload.' });
  }
}
