/**
 * Vercel serverless function: serves /api/config in production, the same
 * contract the Vite dev and preview servers provide locally (see
 * runtimeConfigPlugin in vite.config.ts). Credentials come from the host's
 * environment variables, so they are never committed or bundled.
 *
 * Set SUPABASE_PROJECT_URL and SUPABASE_ANON_KEY in the Vercel project
 * settings. The anon key is a public, row-level-security-governed key; never
 * add the service_role key here.
 */
export default function handler(req, res) {
  const projectUrl = process.env.SUPABASE_PROJECT_URL || '';
  const anonKey = process.env.SUPABASE_ANON_KEY || '';
  const merchantUpiId = process.env.MERCHANT_UPI_ID || 'makemyperfume@upi';
  const merchantName = process.env.MERCHANT_NAME || 'Make My Perfume';
  const sellerGstin = (process.env.SELLER_GSTIN || '').trim();
  const sellerLegalName = (process.env.SELLER_LEGAL_NAME || '').trim();
  const sellerAddress = (process.env.SELLER_ADDRESS || '').trim();
  const sellerStateCode = (process.env.SELLER_STATE_CODE || (sellerGstin ? sellerGstin.slice(0, 2) : '')).trim();
  const hsnCode = (process.env.SELLER_HSN_CODE || (sellerGstin ? '33030010' : '')).trim();
  const parsedRate = Number(process.env.SELLER_GST_RATE_PCT || '');
  const gstRatePct = Number.isFinite(parsedRate) && parsedRate > 0 ? parsedRate : (sellerGstin ? 18 : 0);
  const razorpayKeyId = (process.env.RAZORPAY_KEY_ID || process.env.VITE_RAZORPAY_KEY_ID || '').trim();
  const shiprocketEnabled = Boolean((process.env.SHIPROCKET_EMAIL || '').trim() && (process.env.SHIPROCKET_PASSWORD || '').trim());
  const whatsappEnabled = Boolean((process.env.INTERAKT_API_KEY || '').trim());
  const initialAdminLocked = Boolean((process.env.INITIAL_ADMIN_EMAIL || '').trim());

  res.setHeader('Content-Type', 'application/json');
  res.setHeader('Cache-Control', 'public, max-age=30, stale-while-revalidate=60');
  res.status(200).send(
    JSON.stringify({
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
    }),
  );
}
