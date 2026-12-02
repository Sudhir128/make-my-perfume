import { getSupabaseAnonKey, getSupabaseUrl } from './_utils.js';

/**
 * Vercel serverless function: serves /api/config in production, the same
 * contract the Vite dev and preview servers provide locally (see
 * runtimeConfigPlugin in vite.config.ts). Credentials come from the host's
 * environment variables, so they are never committed or bundled.
 *
 * Set SUPABASE_PROJECT_URL (or SUPABASE_URL) and SUPABASE_ANON_KEY
 * (or SUPABASE_PUBLISHABLE_KEY) in the Vercel project settings.
 */
export function buildRuntimeConfig(env = process.env) {
  const projectUrl = getSupabaseUrl(env);
  const anonKey = getSupabaseAnonKey(env);
  const merchantUpiId = env.MERCHANT_UPI_ID || 'makemyperfume@upi';
  const merchantName = env.MERCHANT_NAME || 'Make My Perfume';
  const sellerGstin = (env.SELLER_GSTIN || '').trim();
  const sellerLegalName = (env.SELLER_LEGAL_NAME || '').trim();
  const sellerAddress = (env.SELLER_ADDRESS || '').trim();
  const sellerStateCode = (env.SELLER_STATE_CODE || (sellerGstin ? sellerGstin.slice(0, 2) : '')).trim();
  const hsnCode = (env.SELLER_HSN_CODE || (sellerGstin ? '33030010' : '')).trim();
  const parsedRate = Number(env.SELLER_GST_RATE_PCT || '');
  const gstRatePct = Number.isFinite(parsedRate) && parsedRate > 0 ? parsedRate : (sellerGstin ? 18 : 0);
  const razorpayKeyId = (env.RAZORPAY_KEY_ID || env.VITE_RAZORPAY_KEY_ID || '').trim();
  const shiprocketEnabled = Boolean((env.SHIPROCKET_EMAIL || '').trim() && (env.SHIPROCKET_PASSWORD || '').trim());
  const whatsappEnabled = Boolean((env.INTERAKT_API_KEY || '').trim());
  const initialAdminLocked = Boolean((env.INITIAL_ADMIN_EMAIL || '').trim());

  return {
    projectUrl,
    anonKey,
    merchantUpiId,
    merchantName,
    ...(razorpayKeyId ? { razorpayKeyId } : {}),
    ...(shiprocketEnabled ? { shiprocketEnabled: true } : {}),
    ...(whatsappEnabled ? { whatsappEnabled: true } : {}),
    ...(initialAdminLocked ? { initialAdminLocked: true } : {}),
    ...(sellerGstin
      ? {
          sellerGstin,
          sellerLegalName: sellerLegalName || merchantName,
          sellerAddress,
          sellerStateCode,
          hsnCode,
          gstRatePct,
        }
      : {}),
  };
}

export default function handler(req, res) {
  res.setHeader('Content-Type', 'application/json');
  res.setHeader('Cache-Control', 'public, max-age=30, stale-while-revalidate=60');
  res.status(200).send(JSON.stringify(buildRuntimeConfig(process.env)));
}
