import { getCustomerSupabase } from './supabase';

/*
 * Dynamic Razorpay Standard Checkout client helper.
 * Loads https://checkout.razorpay.com/v1/checkout.js on demand without npm SDK bloat,
 * attaches customer JWT authorization, and verifies signatures synchronously via /api/razorpay-verify.
 */

export interface RazorpayOrderResponse {
  ok: boolean;
  configured?: boolean;
  keyId: string;
  razorpayOrderId: string;
  amountPaise: number;
  currency: string;
  orderId: string;
  orderNumber: string;
  customer?: {
    name?: string;
    email?: string;
    phone?: string;
  };
  error?: string;
}

export interface RazorpaySuccessResult {
  razorpay_payment_id: string;
  razorpay_order_id: string;
  razorpay_signature: string;
}

export interface RazorpayVerifyResponse {
  ok: boolean;
  paymentStatus?: string;
  orderId?: string;
  orderNumber?: string;
  outboxId?: string | null;
  invoiceHtml?: string | null;
  error?: string;
}

declare global {
  interface Window {
    Razorpay?: new (opts: Record<string, unknown>) => { open: () => void };
  }
}

let scriptLoadPromise: Promise<void> | null = null;

async function customerBearerHeader(): Promise<Record<string, string>> {
  try {
    const sb = await getCustomerSupabase();
    const { data } = await sb.auth.getSession();
    const token = data.session?.access_token;
    return token ? { Authorization: `Bearer ${token}` } : {};
  } catch {
    return {};
  }
}

export function loadRazorpayScript(): Promise<void> {
  if (typeof window === 'undefined') return Promise.reject(new Error('Browser environment required'));
  if (window.Razorpay) return Promise.resolve();
  if (!scriptLoadPromise) {
    scriptLoadPromise = new Promise<void>((resolve, reject) => {
      const script = document.createElement('script');
      script.src = 'https://checkout.razorpay.com/v1/checkout.js';
      script.async = true;
      script.onload = () => resolve();
      script.onerror = () => {
        scriptLoadPromise = null;
        reject(new Error('Failed to load Razorpay Checkout script.'));
      };
      document.head.appendChild(script);
    });
  }
  return scriptLoadPromise;
}

export async function requestRazorpayOrder(orderId: string): Promise<RazorpayOrderResponse> {
  const authHeaders = await customerBearerHeader();
  const res = await fetch('/api/razorpay-create-order', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...authHeaders },
    body: JSON.stringify({ orderId }),
  });
  const json = (await res.json().catch(() => ({}))) as RazorpayOrderResponse;
  if (!res.ok || !json.ok) {
    throw new Error(json.error || `Unable to initialize online payment (HTTP ${res.status}).`);
  }
  return json;
}

export async function verifyRazorpayPayment(
  orderId: string,
  result: RazorpaySuccessResult,
): Promise<RazorpayVerifyResponse> {
  const authHeaders = await customerBearerHeader();
  const res = await fetch('/api/razorpay-verify', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...authHeaders },
    body: JSON.stringify({
      orderId,
      razorpay_order_id: result.razorpay_order_id,
      razorpay_payment_id: result.razorpay_payment_id,
      razorpay_signature: result.razorpay_signature,
    }),
  });
  const json = (await res.json().catch(() => ({}))) as RazorpayVerifyResponse;
  if (!res.ok || !json.ok) {
    throw new Error(json.error || `Unable to verify payment signature (HTTP ${res.status}).`);
  }
  return json;
}

export async function releaseUnpaidRazorpayOrder(orderId: string): Promise<void> {
  try {
    const sb = await getCustomerSupabase();
    await sb.rpc('release_unpaid_razorpay_order', { p_order_id: orderId });
  } catch {
    // Non-fatal cleanup
  }
}

export async function openRazorpayCheckout(order: RazorpayOrderResponse): Promise<RazorpaySuccessResult> {
  await loadRazorpayScript();
  const RazorpayCtor = window.Razorpay;
  if (!RazorpayCtor) {
    throw new Error('Razorpay Checkout unavailable.');
  }

  return new Promise<RazorpaySuccessResult>((resolve, reject) => {
    const instance = new RazorpayCtor({
      key: order.keyId,
      amount: order.amountPaise,
      currency: order.currency || 'INR',
      name: 'Make My Perfume',
      description: `Order ${order.orderNumber}`,
      order_id: order.razorpayOrderId,
      prefill: {
        name: order.customer?.name || '',
        email: order.customer?.email || '',
        contact: order.customer?.phone || '',
      },
      theme: { color: '#14110E' },
      handler: (response: RazorpaySuccessResult) => resolve(response),
      modal: {
        ondismiss: () => reject(new Error('Payment window closed before completion. You can retry or switch payment method.')),
      },
    });
    instance.open();
  });
}
