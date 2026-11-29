import crypto from 'node:crypto';
import { dispatchInvoiceEmailPayload } from './send-invoice.js';
import { fetchWithTimeout, readRawBodyWithLimit, timingSafeEqualText } from './_utils.js';

export const config = {
  api: {
    bodyParser: false,
  },
};

/**
 * Timing-safe HMAC-SHA256 verification of Razorpay webhook payloads.
 */
export function verifyRazorpayWebhookSignature(rawBody, signatureHeader, secret) {
  if (!rawBody || typeof signatureHeader !== 'string' || !signatureHeader.trim() || !secret) return false;
  const expectedHex = crypto
    .createHmac('sha256', String(secret))
    .update(rawBody)
    .digest('hex');
  return timingSafeEqualText(expectedHex, signatureHeader.trim());
}

/**
 * Processes a signed Razorpay webhook (`payment.captured` / `order.paid`),
 * enforcing cryptographic signature verification and idempotent database settlement.
 */
export async function processRazorpayWebhook(rawBody, signatureHeader, env = process.env, fetchImpl = fetch) {
  const webhookSecret = (env.RAZORPAY_WEBHOOK_SECRET || '').trim();
  const supabaseUrl = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();

  if (!webhookSecret || !supabaseUrl || !serviceKey) {
    return {
      statusCode: 503,
      payload: { ok: false, configured: false, error: 'Webhook secret or Supabase service role not configured.' },
    };
  }

  if (!verifyRazorpayWebhookSignature(rawBody, signatureHeader, webhookSecret)) {
    return { statusCode: 401, payload: { ok: false, error: 'Invalid webhook signature' } };
  }

  let event;
  try {
    event = JSON.parse(typeof rawBody === 'string' ? rawBody : rawBody.toString('utf8'));
  } catch {
    return { statusCode: 400, payload: { ok: false, error: 'Malformed JSON webhook body' } };
  }

  const eventName = event?.event;
  if (eventName !== 'payment.captured' && eventName !== 'order.paid') {
    return { statusCode: 200, payload: { ok: true, ignored: true, event: eventName } };
  }

  const payment = event?.payload?.payment?.entity;
  const orderEntity = event?.payload?.order?.entity;
  const mmpOrderId = payment?.notes?.mmp_order_id || orderEntity?.notes?.mmp_order_id;
  const gatewayOrderId = payment?.order_id || orderEntity?.id;
  const gatewayPaymentId = payment?.id;
  const amountPaise = Number(payment?.amount ?? orderEntity?.amount ?? 0);

  if (!mmpOrderId || !gatewayPaymentId || amountPaise <= 0) {
    return { statusCode: 400, payload: { ok: false, error: 'Missing required payment/order metadata in webhook payload' } };
  }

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
        p_order_id: mmpOrderId,
        p_gateway: 'razorpay',
        p_gateway_order_id: gatewayOrderId || '',
        p_gateway_payment_id: gatewayPaymentId,
        p_gateway_signature: String(signatureHeader || ''),
        p_amount_paise: Math.round(amountPaise),
        p_raw_payload: event,
      }),
    },
    6000,
    fetchImpl,
  );

  const rpcJson = await rpcRes.json().catch(() => ({}));
  if (!rpcRes.ok) {
    return {
      statusCode: 500,
      payload: { ok: false, error: rpcJson?.message || `Failed settling payment (${rpcRes.status})` },
    };
  }

  if (!rpcJson?.duplicate && rpcJson?.outbox_id && rpcJson?.recipient_email && rpcJson?.invoice_html) {
    await dispatchInvoiceEmailPayload(
      {
        orderId: rpcJson.order_id,
        outboxId: rpcJson.outbox_id,
        orderNumber: rpcJson.order_number,
        invoiceNumber: rpcJson.invoice_number,
        recipientEmail: rpcJson.recipient_email,
        recipientName: rpcJson.recipient_name || rpcJson.recipient_email,
        recipientPhone: rpcJson.recipient_phone || '',
        invoiceHtml: rpcJson.invoice_html,
      },
      env,
      fetchImpl,
      `Bearer ${serviceKey}`,
    ).catch(() => {});
  }

  return { statusCode: 200, payload: { ok: true, result: rpcJson } };
}

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, error: 'Method not allowed' });
    return;
  }
  try {
    const raw = await readRawBodyWithLimit(req);
    const sig = req.headers['x-razorpay-signature'];
    const result = await processRazorpayWebhook(raw, sig, process.env, fetch);
    res.setHeader('Content-Type', 'application/json');
    res.status(result.statusCode).send(JSON.stringify(result.payload));
  } catch (err) {
    const msg = err instanceof Error ? err.message : 'Unable to read webhook payload.';
    const code = /pre-parsed/i.test(msg) ? 500 : 400;
    res.status(code).json({ ok: false, error: msg });
  }
}
