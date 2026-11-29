import { dispatchInvoiceEmailPayload } from './send-invoice.js';
import { fetchWithTimeout, timingSafeEqualText, verifySupabaseCaller } from './_utils.js';

/**
 * Cron / Admin Email Outbox Batch Retry Worker (/api/retry-outbox).
 * Fails closed unless authorized by `CRON_SECRET` Bearer token or active Admin JWT.
 * Processes up to 15 pending/failed rows per invocation in bounded concurrent chunks.
 */
export async function retryPendingOutbox(authHeader, env = process.env, fetchImpl = fetch) {
  const cronSecret = (env.CRON_SECRET || '').trim();
  const supabaseUrl = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();

  if (!supabaseUrl || !serviceKey) {
    return { statusCode: 503, payload: { ok: false, configured: false, error: 'Supabase service credentials required.' } };
  }

  let authorized = false;
  if (cronSecret && typeof authHeader === 'string' && timingSafeEqualText(authHeader, `Bearer ${cronSecret}`)) {
    authorized = true;
  } else if (typeof authHeader === 'string' && authHeader.startsWith('Bearer ')) {
    const caller = await verifySupabaseCaller(authHeader, env, fetchImpl);
    authorized = Boolean(caller.authenticated && (caller.isAdmin || caller.isServiceRole));
  } else if (!cronSecret) {
    return { statusCode: 503, payload: { ok: false, error: 'CRON_SECRET is not configured and no admin bearer token was provided.' } };
  }

  if (!authorized) {
    return { statusCode: 401, payload: { ok: false, error: 'Unauthorized outbox retry call.' } };
  }

  const listRes = await fetchWithTimeout(
    `${supabaseUrl}/rest/v1/email_outbox?status=in.(pending,failed)&select=id,order_id,recipient_email,invoice_html,orders(order_number,invoice_number,customer_name,customer_phone,tracking_url)&order=created_at.asc&limit=15`,
    {
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
      },
    },
    6000,
    fetchImpl,
  );
  if (!listRes.ok) {
    return { statusCode: 502, payload: { ok: false, error: `Failed fetching outbox (HTTP ${listRes.status}).` } };
  }

  const rows = await listRes.json();
  const list = Array.isArray(rows) ? rows : [];
  let sent = 0;
  let failed = 0;
  let queued = 0;

  const internalAuth = `Bearer ${serviceKey}`;
  for (let i = 0; i < list.length; i += 5) {
    const chunk = list.slice(i, i + 5);
    await Promise.all(
      chunk.map(async (row) => {
        const orderMeta = Array.isArray(row.orders) ? row.orders[0] : row.orders;
        const res = await dispatchInvoiceEmailPayload(
          {
            orderId: row.order_id,
            outboxId: row.id,
            orderNumber: orderMeta?.order_number || row.order_id,
            invoiceNumber: orderMeta?.invoice_number || '',
            recipientEmail: row.recipient_email,
            recipientName: orderMeta?.customer_name || row.recipient_email,
            recipientPhone: orderMeta?.customer_phone || '',
            trackingUrl: orderMeta?.tracking_url || '',
            invoiceHtml: row.invoice_html,
          },
          env,
          fetchImpl,
          internalAuth,
        );
        const status = res.payload?.status || 'failed';
        if (res.payload?.dispatched) sent += 1;
        else if (status === 'queued_no_provider') queued += 1;
        else failed += 1;
      }),
    );
  }

  return {
    statusCode: 200,
    payload: {
      ok: true,
      processed: list.length,
      sent,
      failed,
      queued_no_provider: queued,
    },
  };
}

export default async function handler(req, res) {
  if (req.method !== 'POST' && req.method !== 'GET') {
    res.status(405).json({ ok: false, error: 'Method not allowed' });
    return;
  }
  const result = await retryPendingOutbox(req.headers.authorization || '', process.env, fetch);
  res.setHeader('Content-Type', 'application/json');
  res.status(result.statusCode).send(JSON.stringify(result.payload));
}
