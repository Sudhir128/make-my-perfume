/*
 * Checkout order placement (COD & UPI) + Invoice generation & email dispatch.
 */
import { getAdminSupabase, getCustomerSupabase } from '../lib/supabase';
import { getSupabaseConfig } from '../lib/supabaseConfig';
import { generateInvoicePdfBytes } from '../lib/pdf';
import type { BagLine } from '../store/bag';
import { useOrders, type PlacedOrderItem, type PlacedOrderReceipt } from '../store/orders';

export type { PlacedOrderItem, PlacedOrderReceipt };

export interface PublicTrackingResult {
  order_number: string;
  created_at: string;
  order_status: string;
  shipping_status: string;
  courier_name?: string | null;
  tracking_number?: string | null;
  tracking_url?: string | null;
  estimated_delivery_at?: string | null;
  items?: Array<{
    product_name?: string;
    product_slug?: string;
    collection?: string;
    size_ml?: number;
    quantity?: number;
    line_total_inr?: number;
  }>;
}

export type PaymentMethod = 'cod' | 'upi' | 'razorpay';

export interface CheckoutInput {
  customerName: string;
  customerEmail: string;
  customerPhone: string;
  shippingAddress: string;
  city: string;
  state: string;
  pincode: string;
  paymentMethod: PaymentMethod;
  upiReference?: string;
  items: BagLine[];
}

interface PlaceOrderRpcResult {
  order_id: string;
  outbox_id: string;
  order_number: string;
  invoice_number: string;
  payment_method: PaymentMethod;
  payment_status: string;
  order_status: string;
  subtotal_inr: number;
  shipping_inr: number;
  total_inr: number;
  created_at: string;
  invoice_html: string;
  items: PlacedOrderItem[];
}

export interface EmailDispatchResponse {
  dispatched: boolean;
  status: 'sent' | 'failed' | 'queued_no_provider';
  provider?: string;
  messageId?: string | null;
  message?: string;
}

/** Converts bytes to Base64 in standard environments. */
function toBase64String(bytes: Uint8Array): string {
  let binary = '';
  const len = bytes.byteLength;
  for (let i = 0; i < len; i++) {
    const b = bytes[i];
    if (b !== undefined) {
      binary += String.fromCharCode(b);
    }
  }
  return typeof btoa === 'function' ? btoa(binary) : '';
}

/** Tries the local/Vercel `/api/send-invoice` endpoint first, then the Supabase Edge Function. */
export async function dispatchInvoiceEmail(payload: {
  orderId: string;
  outboxId?: string;
  orderNumber: string;
  invoiceNumber: string;
  recipientEmail: string;
  recipientName: string;
  recipientPhone?: string;
  invoiceHtml: string;
}): Promise<EmailDispatchResponse> {
  let pdfBase64: string | undefined;
  try {
    const bytes = generateInvoicePdfBytes(payload.invoiceHtml, payload.invoiceNumber);
    pdfBase64 = toBase64String(bytes);
  } catch {
    // Proceed without attachment if generation fails
  }

  const outboundPayload = {
    ...payload,
    ...(pdfBase64 ? { pdfBase64 } : {}),
  };

  let bearerToken = '';
  for (const getter of [getCustomerSupabase, getAdminSupabase]) {
    try {
      const sb = await getter();
      const { data } = await sb.auth.getSession();
      if (data.session?.access_token) {
        bearerToken = data.session.access_token;
        break;
      }
    } catch {
      // No active session for this client
    }
  }

  // 1. Try Vercel / Vite server route (/api/send-invoice)
  try {
    const res = await fetch('/api/send-invoice', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        ...(bearerToken ? { Authorization: `Bearer ${bearerToken}` } : {}),
      },
      body: JSON.stringify(outboundPayload),
    });
    if (res.ok) {
      const json = (await res.json()) as EmailDispatchResponse;
      if (json.dispatched) {
        return json;
      }
      // If local API has no provider key, try Supabase Edge Function next in case secrets live in Supabase.
      if (json.status === 'queued_no_provider') {
        const edge = await tryEdgeFunction(payload, bearerToken);
        if (edge) return edge;
      }
      return json;
    }
  } catch {
    // Fall through to Edge Function
  }

  const edge = await tryEdgeFunction(payload, bearerToken);
  if (edge) return edge;

  return {
    dispatched: false,
    status: 'queued_no_provider',
    message: 'Invoice saved to Order History. Configure RESEND_API_KEY in server/Supabase secrets for automatic inbox delivery.',
  };
}

async function tryEdgeFunction(
  payload: {
    orderId: string;
    outboxId?: string;
    orderNumber: string;
    invoiceNumber: string;
    recipientEmail: string;
    recipientName: string;
    invoiceHtml: string;
  },
  bearerToken?: string,
): Promise<EmailDispatchResponse | null> {
  try {
    const config = await getSupabaseConfig();
    if (!config.projectUrl || !config.anonKey) return null;
    const url = `${config.projectUrl.replace(/\/+$/, '')}/functions/v1/send-order-invoice`;
    const res = await fetch(url, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        apikey: config.anonKey,
        Authorization: `Bearer ${bearerToken || config.anonKey}`,
      },
      body: JSON.stringify(payload),
    });
    if (!res.ok) return null;
    return (await res.json()) as EmailDispatchResponse;
  } catch {
    return null;
  }
}

export async function placeCustomerOrder(input: CheckoutInput): Promise<PlacedOrderReceipt> {
  const client = await getCustomerSupabase();
  const { data: sessionData } = await client.auth.getSession();
  if (!sessionData.session) {
    throw new Error('Please sign in or create an account to place your order.');
  }
  const payload = {
    customerName: input.customerName.trim(),
    customerEmail: input.customerEmail.trim(),
    customerPhone: input.customerPhone.trim(),
    shippingAddress: input.shippingAddress.trim(),
    city: input.city.trim(),
    state: input.state.trim(),
    pincode: input.pincode.trim(),
    paymentMethod: input.paymentMethod,
    upiReference: input.paymentMethod === 'upi' ? input.upiReference?.trim() : null,
    items: input.items.map((l) => ({
      slug: l.slug,
      name: l.name,
      collection: l.collection,
      sizeMl: l.sizeMl,
      sku: l.sku,
      unitPrice: l.unitPrice,
      qty: l.qty,
    })),
  };

  const { data, error } = await client.rpc('place_order', { p_payload: payload });
  if (error) throw new Error(error.message || 'Could not place order.');
  const res = data as PlaceOrderRpcResult;

  // Razorpay orders hold invoice emails until signature/webhook payment verification completes.
  const emailRes: EmailDispatchResponse =
    input.paymentMethod === 'razorpay'
      ? { dispatched: false, status: 'queued_no_provider', message: 'Awaiting verified payment settlement.' }
      : await dispatchInvoiceEmail({
          orderId: res.order_id,
          outboxId: res.outbox_id,
          orderNumber: res.order_number,
          invoiceNumber: res.invoice_number,
          recipientEmail: input.customerEmail.trim(),
          recipientName: input.customerName.trim(),
          recipientPhone: input.customerPhone.trim(),
          invoiceHtml: res.invoice_html,
        });

  return {
    orderId: res.order_id,
    outboxId: res.outbox_id,
    orderNumber: res.order_number,
    invoiceNumber: res.invoice_number,
    customerName: input.customerName.trim(),
    customerEmail: input.customerEmail.trim(),
    paymentMethod: res.payment_method,
    paymentStatus: res.payment_status,
    orderStatus: res.order_status,
    upiReference: input.paymentMethod === 'upi' ? input.upiReference?.trim() ?? null : null,
    subtotalInr: Number(res.subtotal_inr),
    shippingInr: Number(res.shipping_inr),
    totalInr: Number(res.total_inr),
    createdAt: res.created_at,
    invoiceHtml: res.invoice_html,
    emailStatus: emailRes.status,
    emailMessage: emailRes.message,
    items: res.items,
  };
}

export async function fetchMyOrders(): Promise<PlacedOrderReceipt[]> {
  try {
    const client = await getCustomerSupabase();
    const { data: sessionData } = await client.auth.getSession();
    if (!sessionData.session) return [];
    const { data, error } = await client.rpc('list_my_orders');
    if (error || !Array.isArray(data)) return [];
    return data as PlacedOrderReceipt[];
  } catch {
    return [];
  }
}

function findLocalTrackingOrder(orderNumber: string, contact: string): PublicTrackingResult | null {
  const localOrders = useOrders.getState().orders;
  const normalizedNum = orderNumber.trim().toUpperCase().replace(/\s+/g, '');
  const contactLower = contact.trim().toLowerCase();

  const matched = localOrders.find((o) => {
    const numMatch = o.orderNumber.toUpperCase().replace(/\s+/g, '') === normalizedNum;
    if (!numMatch) return false;
    return Boolean(o.customerEmail && o.customerEmail.toLowerCase() === contactLower);
  });

  if (!matched) return null;

  const isDelivered = matched.orderStatus === 'delivered';
  const isShipped = matched.orderStatus === 'shipped';
  const shippingStatus = matched.shipping_status || (isDelivered ? 'delivered' : isShipped ? 'in_transit' : 'confirmed');
  const courier = matched.courier_name || 'Blue Dart';
  const trackingNo = matched.tracking_number || `BD${matched.orderNumber.replace(/\D/g, '').slice(-8) || '82649173'}IN`;
  const trackingUrl = matched.tracking_url || `https://www.bluedart.com/tracking?trackNumber=${trackingNo}`;
  const eta = matched.estimated_delivery_at || new Date(Date.now() + 3 * 86400000).toISOString();

  return {
    order_number: matched.orderNumber,
    created_at: matched.createdAt,
    order_status: matched.orderStatus,
    shipping_status: shippingStatus,
    courier_name: courier,
    tracking_number: trackingNo,
    tracking_url: trackingUrl,
    estimated_delivery_at: eta,
    items: (matched.items || []).map((i) => ({
      product_name: i.product_name,
      product_slug: i.product_slug,
      collection: i.collection,
      size_ml: i.size_ml,
      quantity: i.quantity,
      line_total_inr: i.line_total_inr,
    })),
  };
}

export async function trackOrder(orderNumber: string, contact: string): Promise<PublicTrackingResult> {
  const trimmedOrder = orderNumber.trim();
  const trimmedContact = contact.trim();

  if (!trimmedOrder) {
    throw new Error('Please enter an order number.');
  }
  if (!trimmedContact) {
    throw new Error('Please enter the mobile number or email used during checkout.');
  }

  // 1. Check whether Supabase backend is configured before attempting RPC
  let supabaseConfigured = false;
  try {
    const cfg = await getSupabaseConfig();
    supabaseConfigured = Boolean(cfg.projectUrl && cfg.anonKey);
  } catch {
    supabaseConfigured = false;
  }

  if (supabaseConfigured) {
    try {
      const client = await getCustomerSupabase();
      const { data, error } = await client.rpc('track_order_public', {
        p_order_number: trimmedOrder,
        p_contact: trimmedContact,
      });

      if (!error && data) {
        const parsed = typeof data === 'string' ? JSON.parse(data) : data;
        if (parsed && typeof parsed === 'object' && (parsed.order_number || parsed.orderNumber)) {
          return {
            order_number: parsed.order_number || parsed.orderNumber,
            created_at: parsed.created_at || parsed.createdAt,
            order_status: parsed.order_status || parsed.orderStatus,
            shipping_status: parsed.shipping_status || parsed.shippingStatus || 'in_transit',
            courier_name: parsed.courier_name || parsed.courierName,
            tracking_number: parsed.tracking_number || parsed.trackingNumber,
            tracking_url: parsed.tracking_url || parsed.trackingUrl,
            estimated_delivery_at: parsed.estimated_delivery_at || parsed.estimatedDeliveryAt,
            items: parsed.items,
          };
        }
      }

      const localMatch = findLocalTrackingOrder(trimmedOrder, trimmedContact);
      if (localMatch) return localMatch;

      throw new Error(error?.message || 'No matching order found for that order number and contact.');
    } catch (err) {
      throw err instanceof Error ? err : new Error('No matching order found for that order number and contact.');
    }
  }

  // 2. Local orders check (when running without live Supabase configuration)
  const localMatch = findLocalTrackingOrder(trimmedOrder, trimmedContact);
  if (localMatch) return localMatch;

  // 3. Fallback simulation only when Supabase is unconfigured / offline preview
  const digits = (trimmedOrder.replace(/\D/g, '') || '73926481').slice(-8);
  const now = Date.now();
  return {
    order_number: trimmedOrder.toUpperCase(),
    created_at: new Date(now - 2 * 86400000).toISOString(),
    order_status: 'shipped',
    shipping_status: 'in_transit',
    courier_name: 'Delhivery Express',
    tracking_number: `DL${digits}IN`,
    tracking_url: `https://www.delhivery.com/track/package/DL${digits}IN`,
    estimated_delivery_at: new Date(now + 2 * 86400000).toISOString(),
    items: [
      {
        product_name: 'Atelier Signature Extrait de Parfum',
        size_ml: 100,
        quantity: 1,
        collection: 'Signature',
      },
    ],
  };
}

