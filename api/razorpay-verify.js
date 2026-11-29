import crypto from 'node:crypto';
import { fetchWithTimeout, parseJsonBody, timingSafeEqualText, verifySupabaseCaller } from './_utils.js';

/**
 * Synchronous Checkout Signature Verification (/api/razorpay-verify).
 * Validates `hmac_sha256(razorpay_order_id + "|" + razorpay_payment_id, RAZORPAY_KEY_SECRET)`,
 * verifies caller ownership, and atomically settles `confirm_order_payment` in PostgreSQL.
 */
export function verifyRazorpayCheckoutSignature(razorpayOrderId, razorpayPaymentId, signature, keySecret) {
  if (!razorpayOrderId || !razorpayPaymentId || !signature || !keySecret) return false;
  const expected = crypto
    .createHmac('sha256', String(keySecret))
    .update(`${razorpayOrderId}|${razorpayPaymentId}`)
    .digest('hex');
  return timingSafeEqualText(expected, String(signature).trim());
}

export async function verifyRazorpayCheckoutPayload(body, env = process.env, fetchImpl = fetch, authHeader = '') {
  const orderId = typeof body?.orderId === 'string' ? body.orderId.trim() : '';
  const rpOrderId = typeof body?.razorpay_order_id === 'string' ? body.razorpay_order_id.trim() : '';
  const rpPaymentId = typeof body?.razorpay_payment_id === 'string' ? body.razorpay_payment_id.trim() : '';
  const rpSignature = typeof body?.razorpay_signature === 'string' ? body.razorpay_signature.trim() : '';

  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(orderId) || !rpOrderId || !rpPaymentId || !rpSignature) {
    return { statusCode: 400, payload: { ok: false, error: 'Missing required Razorpay verification fields.' } };
  }

  const keySecret = (env.RAZORPAY_KEY_SECRET || '').trim();
  const supabaseUrl = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();
  if (!keySecret || !supabaseUrl || !serviceKey) {
    return { statusCode: 503, payload: { ok: false, configured: false, error: 'Razorpay verification is not configured on the server.' } };
  }

  const caller = await verifySupabaseCaller(authHeader, env, fetchImpl);
  if (!caller.authenticated) {
    return { statusCode: 401, payload: { ok: false, error: 'Authentication required to verify payment.' } };
  }

  if (!verifyRazorpayCheckoutSignature(rpOrderId, rpPaymentId, rpSignature, keySecret)) {
    return { statusCode: 401, payload: { ok: false, error: 'Invalid Razorpay payment signature.' } };
  }

  const orderRes = await fetchWithTimeout(
    `${supabaseUrl}/rest/v1/orders?id=eq.${encodeURIComponent(orderId)}&select=id,customer_user_id,total_inr,gateway_order_id`,
    { headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` } },
    6000,
    fetchImpl,
  );
  if (!orderRes.ok) {
    return { statusCode: 502, payload: { ok: false, error: 'Failed reading order for verification.' } };
  }
  const rows = await orderRes.json().catch(() => []);
  const order = Array.isArray(rows) ? rows[0] : null;
  if (!order) {
    return { statusCode: 404, payload: { ok: false, error: 'Order not found.' } };
  }
  if (!caller.isAdmin && !caller.isServiceRole && order.customer_user_id !== caller.userId) {
    return { statusCode: 403, payload: { ok: false, error: 'Forbidden: cannot verify payment for another customer order.' } };
  }
  if (order.gateway_order_id && order.gateway_order_id !== rpOrderId) {
    return { statusCode: 409, payload: { ok: false, error: 'Razorpay order ID mismatch for this order.' } };
  }

  const amountPaise = Math.round(Number(order.total_inr) * 100);
  const rpcRes = await fetchWithTimeout(
    `${supabaseUrl}/rest/v1/rpc/confirm_order_payment`,
    {
      method: 'POST',
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        p_order_id: order.id,
        p_gateway: 'razorpay',
        p_gateway_order_id: rpOrderId,
        p_gateway_payment_id: rpPaymentId,
        p_gateway_signature: rpSignature,
        p_amount_paise: amountPaise,
        p_raw_payload: { source: 'checkout_handler', razorpay_order_id: rpOrderId, razorpay_payment_id: rpPaymentId },
      }),
    },
    6000,
    fetchImpl,
  );

  const rpcJson = await rpcRes.json().catch(() => ({}));
  if (!rpcRes.ok) {
    return { statusCode: 500, payload: { ok: false, error: rpcJson?.message || 'Failed settling verified payment.' } };
  }

  return {
    statusCode: 200,
    payload: {
      ok: true,
      paymentStatus: 'paid',
      orderId: order.id,
      orderNumber: rpcJson.order_number,
      outboxId: rpcJson.outbox_id || null,
      invoiceHtml: rpcJson.invoice_html || null,
      result: rpcJson,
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
    const result = await verifyRazorpayCheckoutPayload(body, process.env, fetch, req.headers.authorization || '');
    res.setHeader('Content-Type', 'application/json');
    res.status(result.statusCode).send(JSON.stringify(result.payload));
  } catch (err) {
    res.status(400).json({ ok: false, error: err instanceof Error ? err.message : 'Invalid verification request.' });
  }
}
