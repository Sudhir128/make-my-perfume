import { fetchWithTimeout, parseJsonBody, verifySupabaseCaller } from './_utils.js';

/**
 * Server-side email & invoice dispatcher (/api/send-invoice).
 * Security:
 * - When Supabase service credentials are present, verifies caller JWT/service role,
 *   checks order ownership/admin permissions, and reads authoritative email/HTML from Postgres.
 * - Rejects unauthenticated relay abuse whenever provider keys exist without DB auth.
 * - Degrades honestly to `queued_no_provider` when no email keys are set (local preview/mocked E2E).
 */
export async function dispatchWhatsappOrderAlert(body, env = process.env, fetchImpl = fetch) {
  const apiKey = (env.INTERAKT_API_KEY || '').trim();
  const phoneDigits = String(body?.recipientPhone || '').replace(/[^0-9]/g, '');
  if (!apiKey || phoneDigits.length < 10) {
    return { sent: false, configured: Boolean(apiKey) };
  }
  const phoneNumber = phoneDigits.slice(-10);
  const countryCode = phoneDigits.length > 10 ? `+${phoneDigits.slice(0, phoneDigits.length - 10)}` : '+91';
  try {
    const res = await fetchWithTimeout(
      'https://api.interakt.ai/v1/public/message/',
      {
        method: 'POST',
        headers: {
          Authorization: `Basic ${apiKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          countryCode,
          phoneNumber,
          type: 'Template',
          template: {
            name: env.INTERAKT_TEMPLATE_NAME || 'order_confirmation',
            languageCode: 'en',
            bodyValues: [body.recipientName || 'Customer', body.orderNumber, body.trackingUrl || 'https://makemyperfume.in/track'],
          },
        }),
      },
      5000,
      fetchImpl,
    );
    return { sent: res.ok, configured: true, status: res.status };
  } catch (err) {
    return { sent: false, configured: true, error: err instanceof Error ? err.message : String(err) };
  }
}

async function markEmailStatus(supabaseUrl, serviceKey, fetchImpl, { orderId, outboxId, status, provider, messageId, error }) {
  if (!supabaseUrl || !serviceKey || !orderId || !outboxId) return;
  await fetchWithTimeout(
    `${supabaseUrl}/rest/v1/rpc/mark_order_email_status`,
    {
      method: 'POST',
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        p_order_id: orderId,
        p_outbox_id: outboxId,
        p_status: status,
        p_provider: provider,
        p_message_id: messageId,
        p_error: error,
      }),
    },
    5000,
    fetchImpl,
  ).catch(() => {});
}

export async function dispatchInvoiceEmailPayload(body, env = process.env, fetchImpl = fetch, authHeader = '') {
  const supabaseUrl = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();
  const resendKey = (env.RESEND_API_KEY || '').trim();
  const sendgridKey = (env.SENDGRID_API_KEY || '').trim();
  const interaktKey = (env.INTERAKT_API_KEY || '').trim();
  const hasAnyProviderKey = Boolean(resendKey || sendgridKey || interaktKey);

  let orderId = typeof body?.orderId === 'string' ? body.orderId.trim() : '';
  let outboxId = typeof body?.outboxId === 'string' ? body.outboxId.trim() : '';
  let orderNumber = body?.orderNumber;
  let invoiceNumber = body?.invoiceNumber;
  let recipientEmail = body?.recipientEmail;
  let recipientName = body?.recipientName;
  let recipientPhone = body?.recipientPhone;
  let trackingUrl = body?.trackingUrl;
  let invoiceHtml = body?.invoiceHtml;

  const caller = await verifySupabaseCaller(authHeader, env, fetchImpl);
  if (caller.configured) {
    if (!caller.authenticated) {
      return { statusCode: 401, payload: { dispatched: false, status: 'failed', message: 'Authentication required to dispatch invoices.' } };
    }
    if (!orderId) {
      return { statusCode: 400, payload: { dispatched: false, status: 'failed', message: 'Valid orderId is required.' } };
    }
    const orderRes = await fetchWithTimeout(
      `${supabaseUrl}/rest/v1/orders?id=eq.${encodeURIComponent(orderId)}&select=id,customer_user_id,order_number,invoice_number,customer_email,customer_name,customer_phone,tracking_url,invoice_html,payment_method,payment_status`,
      { headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` } },
      5000,
      fetchImpl,
    );
    if (!orderRes.ok) {
      return { statusCode: 502, payload: { dispatched: false, status: 'failed', message: 'Failed verifying order record.' } };
    }
    const rows = await orderRes.json().catch(() => []);
    const order = Array.isArray(rows) ? rows[0] : null;
    if (!order) {
      return { statusCode: 404, payload: { dispatched: false, status: 'failed', message: 'Order not found.' } };
    }
    if (!caller.isAdmin && !caller.isServiceRole && order.customer_user_id !== caller.userId) {
      return { statusCode: 403, payload: { dispatched: false, status: 'failed', message: 'Forbidden: cannot send invoice for another customer order.' } };
    }
    if (order.payment_method === 'razorpay' && order.payment_status !== 'paid') {
      return {
        statusCode: 409,
        payload: { dispatched: false, status: 'queued_no_provider', message: 'Invoice dispatch held until online payment completes.' },
      };
    }

    // Override client fields with authoritative DB values so callers cannot forge spam/phishing emails
    orderNumber = order.order_number;
    invoiceNumber = order.invoice_number;
    recipientEmail = order.customer_email;
    recipientName = order.customer_name;
    recipientPhone = order.customer_phone || recipientPhone;
    trackingUrl = order.tracking_url || trackingUrl;
    invoiceHtml = order.invoice_html;
  } else if (hasAnyProviderKey) {
    return {
      statusCode: 503,
      payload: { dispatched: false, status: 'failed', message: 'Supabase authentication config is required when email provider keys are enabled.' },
    };
  }

  if (!orderNumber || !recipientEmail || !invoiceHtml) {
    return { statusCode: 400, payload: { dispatched: false, status: 'failed', message: 'Missing order invoice fields' } };
  }

  const fromEmail = env.ORDER_FROM_EMAIL || 'Make My Perfume <orders@makemyperfume.in>';
  const subject = `Make My Perfume — Order Confirmed (${orderNumber}) & Invoice ${invoiceNumber || ''}`.trim();
  const pdfFilename = `${invoiceNumber || orderNumber}.pdf`;
  const pdfAttachments = body?.pdfBase64 ? [{ filename: pdfFilename, content: body.pdfBase64 }] : [];
  const enrichedBody = { orderNumber, invoiceNumber, recipientEmail, recipientName, recipientPhone, trackingUrl, invoiceHtml };

  if (resendKey) {
    try {
      const res = await fetchWithTimeout(
        'https://api.resend.com/emails',
        {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${resendKey}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            from: fromEmail,
            to: [recipientEmail],
            subject,
            html: invoiceHtml,
            ...(pdfAttachments.length > 0 ? { attachments: pdfAttachments } : {}),
          }),
        },
        6000,
        fetchImpl,
      );
      const json = await res.json().catch(() => ({}));
      if (res.ok) {
        await dispatchWhatsappOrderAlert(enrichedBody, env, fetchImpl);
        await markEmailStatus(supabaseUrl, serviceKey, fetchImpl, {
          orderId,
          outboxId,
          status: 'sent',
          provider: 'resend',
          messageId: json.id || null,
          error: null,
        });
        return {
          statusCode: 200,
          payload: {
            dispatched: true,
            status: 'sent',
            provider: 'resend',
            messageId: json.id || null,
            message: `Order invoice emailed to ${recipientEmail}.`,
          },
        };
      }
      const errMsg = json.message || `Resend returned HTTP ${res.status}`;
      await markEmailStatus(supabaseUrl, serviceKey, fetchImpl, {
        orderId,
        outboxId,
        status: 'failed',
        provider: 'resend',
        messageId: null,
        error: errMsg,
      });
      return { statusCode: 200, payload: { dispatched: false, status: 'failed', provider: 'resend', message: errMsg } };
    } catch (err) {
      const errMsg = err instanceof Error ? err.message : String(err);
      await markEmailStatus(supabaseUrl, serviceKey, fetchImpl, {
        orderId,
        outboxId,
        status: 'failed',
        provider: 'resend',
        messageId: null,
        error: errMsg,
      });
      return { statusCode: 200, payload: { dispatched: false, status: 'failed', provider: 'resend', message: errMsg } };
    }
  }

  if (sendgridKey) {
    try {
      const rawAddr = fromEmail.includes('<') ? fromEmail.match(/<([^>]+)>/)?.[1] || 'orders@makemyperfume.in' : fromEmail;
      const res = await fetchWithTimeout(
        'https://api.sendgrid.com/v3/mail/send',
        {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${sendgridKey}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            personalizations: [{ to: [{ email: recipientEmail, name: recipientName || recipientEmail }], subject }],
            from: { email: rawAddr, name: 'Make My Perfume' },
            content: [{ type: 'text/html', value: invoiceHtml }],
            ...(pdfAttachments.length > 0
              ? {
                  attachments: pdfAttachments.map((a) => ({
                    content: a.content,
                    filename: a.filename,
                    type: 'application/pdf',
                    disposition: 'attachment',
                  })),
                }
              : {}),
          }),
        },
        6000,
        fetchImpl,
      );
      if (res.ok) {
        const msgId = res.headers.get('x-message-id');
        await dispatchWhatsappOrderAlert(enrichedBody, env, fetchImpl);
        await markEmailStatus(supabaseUrl, serviceKey, fetchImpl, {
          orderId,
          outboxId,
          status: 'sent',
          provider: 'sendgrid',
          messageId: msgId,
          error: null,
        });
        return {
          statusCode: 200,
          payload: {
            dispatched: true,
            status: 'sent',
            provider: 'sendgrid',
            messageId: msgId,
            message: `Order invoice emailed to ${recipientEmail}.`,
          },
        };
      }
      const errMsg = `SendGrid returned HTTP ${res.status}`;
      await markEmailStatus(supabaseUrl, serviceKey, fetchImpl, {
        orderId,
        outboxId,
        status: 'failed',
        provider: 'sendgrid',
        messageId: null,
        error: errMsg,
      });
      return { statusCode: 200, payload: { dispatched: false, status: 'failed', provider: 'sendgrid', message: errMsg } };
    } catch (err) {
      const errMsg = err instanceof Error ? err.message : String(err);
      await markEmailStatus(supabaseUrl, serviceKey, fetchImpl, {
        orderId,
        outboxId,
        status: 'failed',
        provider: 'sendgrid',
        messageId: null,
        error: errMsg,
      });
      return { statusCode: 200, payload: { dispatched: false, status: 'failed', provider: 'sendgrid', message: errMsg } };
    }
  }

  await markEmailStatus(supabaseUrl, serviceKey, fetchImpl, {
    orderId,
    outboxId,
    status: 'queued_no_provider',
    provider: 'outbox',
    messageId: null,
    error: 'Email provider secret not configured yet.',
  });
  return {
    statusCode: 200,
    payload: {
      dispatched: false,
      status: 'queued_no_provider',
      provider: 'outbox',
      message: 'Invoice queued in outbox. Set RESEND_API_KEY or SENDGRID_API_KEY in server secrets for automated inbox delivery.',
    },
  };
}

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    res.status(405).json({ error: 'Method not allowed' });
    return;
  }
  try {
    const body = await parseJsonBody(req);
    const result = await dispatchInvoiceEmailPayload(body, process.env, fetch, req.headers.authorization || '');
    res.setHeader('Content-Type', 'application/json');
    res.status(result.statusCode).send(JSON.stringify(result.payload));
  } catch (err) {
    res.status(400).json({ dispatched: false, status: 'failed', message: err instanceof Error ? err.message : 'Invalid request payload.' });
  }
}
