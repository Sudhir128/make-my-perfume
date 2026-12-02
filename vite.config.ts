import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';
import { loadEnv, type Plugin } from 'vite';
import { dispatchInvoiceEmailPayload } from './api/send-invoice.js';
import { createRazorpayOrderPayload } from './api/razorpay-create-order.js';
import { verifyRazorpayCheckoutPayload } from './api/razorpay-verify.js';
import { processRazorpayWebhook } from './api/razorpay-webhook.js';
import { createShiprocketShipmentPayload } from './api/shiprocket-create-shipment.js';
import { retryPendingOutbox } from './api/retry-outbox.js';

type RawBodyBuffer = Uint8Array & { toString(encoding?: string): string };

declare const process: {
  env: Record<string, string | undefined>;
  cwd: () => string;
  getBuiltinModule: (id: string) => any;
};

declare const Buffer: {
  concat(list: Uint8Array[]): RawBodyBuffer;
};

const fs = process.getBuiltinModule('node:fs');
const path = process.getBuiltinModule('node:path');

function buildStagedCatalogRows() {
  const stagedPath = path.join(process.cwd(), 'supabase', 'staging', 'stock-2026-11-28.staged.json');
  const manifestPath = path.join(process.cwd(), 'scrollcraft', 'lab', 'product-images', 'manifest.json');
  if (!fs.existsSync(stagedPath)) return [];

  const profilesPath = path.join(process.cwd(), 'scripts', 'fragrance-catalog-profiles.json');
  const staged = JSON.parse(fs.readFileSync(stagedPath, 'utf8'));
  const profilesByKey = fs.existsSync(profilesPath) ? JSON.parse(fs.readFileSync(profilesPath, 'utf8')) : {};
  const manifestList = fs.existsSync(manifestPath) ? JSON.parse(fs.readFileSync(manifestPath, 'utf8')) : [];
  const manifestByKey = new Map<string, any>();
  for (const m of manifestList) {
    if (m.productKey) manifestByKey.set(m.productKey, m);
  }

  const families = ['Woody', 'Fresh', 'Warm', 'Aquatic', 'Sweet', 'Floral'];
  const items = Array.isArray(staged.items) ? staged.items : [];
  return items.map((item: any, idx: number) => {
    const title = item.title || item.proposed_inspired_title || item.proposed_raw_title || item.source_title || item.product_key;
    const slug = item.slug || item.product_key.replace(/^stock-/, '');
    const m = manifestByKey.get(item.product_key);
    const prof = profilesByKey[item.product_key];
    const img960Path = m ? path.join(process.cwd(), 'scrollcraft', 'lab', 'product-images', `${m.slug}-960.webp`) : '';
    const hasStudioImg = Boolean(img960Path && fs.existsSync(img960Path));
    const imgVer = hasStudioImg ? Math.trunc(fs.statSync(img960Path).mtimeMs) : 0;
    const notes = item.notes && (item.notes.top?.length || item.notes.heart?.length || item.notes.base?.length)
      ? item.notes
      : prof
        ? { top: prof.top || [], heart: prof.heart || [], base: prof.base || [] }
        : { top: ['Bergamot', 'Cardamom'], heart: ['Jasmine', 'Cedarwood'], base: ['Sandalwood', 'Musk'] };
    const fam = (Array.isArray(prof?.families) && prof.families[0]) || (Array.isArray(item.scent_families) && item.scent_families[0]) || families[idx % families.length]!;
    const audienceCat = item.audience === 'women'
      ? { slug: 'womens-perfumes', name: "Women's Perfumes", kind: 'audience', filter_value: 'women' }
      : { slug: 'mens-perfumes', name: "Men's Perfumes", kind: 'audience', filter_value: 'men' };
    const isBundle = item.product_type === 'bundle';
    const typeCat = isBundle
      ? { slug: 'gift-sets-combos', name: 'Gifting & Combos', kind: 'type', filter_value: 'bundle' }
      : { slug: 'inspired-fragrances', name: 'Inspired Fragrances', kind: 'type', filter_value: 'inspired' };

    return {
      id: `00000000-0000-4000-8000-${String(idx + 1).padStart(12, '0')}`,
      slug,
      title,
      tagline: isBundle ? 'Curated 6-fragrance atelier discovery box.' : 'Inspired fragrance · Make My Perfume flacon.',
      description: item.description || `${title} — staged from operational master inventory for boutique presentation.`,
      notes,
      product_type: item.product_type || 'fragrance',
      fragrance_type_id: 'ft-inspired',
      is_featured: idx < 12,
      is_trending: idx % 7 === 0,
      is_signature: idx < 6,
      is_best_seller: idx % 5 === 0,
      popularity_score: Math.max(10, 200 - idx),
      availability: 'in_stock',
      published_at: new Date(Date.UTC(2026, 10, 28, 12, 0, 0) - idx * 60_000).toISOString(),
      fragrance_types: { slug: isBundle ? 'gift-set-combo' : 'inspired-fragrance', name: isBundle ? 'Gift Set & Combo' : 'Inspired Fragrance' },
      product_variants: (item.variants || []).map((v: any, vi: number) => ({
        id: `00000000-0000-4100-8000-${String(idx * 10 + vi + 1).padStart(12, '0')}`,
        sku: v.sku,
        size_ml: v.size_ml,
        label: v.label || (Number(v.size_ml) <= 12 ? 'Perfume Oil (Attar)' : 'EDP Spray'),
        price_inr: v.price_inr,
        compare_at_inr: null,
        is_active: true,
        inventory: { availability: 'in_stock' },
      })),
      product_categories: [
        { categories: { slug: 'shop-all', name: 'Shop All Perfumes', kind: 'all', filter_value: null } },
        { categories: audienceCat },
        { categories: typeCat },
      ],
      product_scent_families: [{ scent_families: { name: fam } }],
      product_images: hasStudioImg
        ? [
            { url: `/staged-product-images/${m.slug}-480.webp?v=${imgVer}`, alt_text: `${title} bottle`, sort_order: 1 },
            { url: `/staged-product-images/${m.slug}-960.webp?v=${imgVer}`, alt_text: `${title} bottle`, sort_order: 2 },
          ]
        : [],
    };
  });
}

/**
 * Serves runtime configuration (/api/config), payment/logistics API routes,
 * invoice dispatch (/api/send-invoice), and local Phase 4 staged preview assets.
 */
function runtimeConfigPlugin(): Plugin {
  const readRawBody = (req: any) =>
    new Promise<RawBodyBuffer>((resolve, reject) => {
      const chunks: any[] = [];
      req.on('data', (c: any) => chunks.push(c));
      req.on('end', () => resolve(Buffer.concat(chunks)));
      req.on('error', reject);
    });

  const hydrateEnv = (env: Record<string, string | undefined>, keys: string[]) => {
    for (const k of keys) {
      if (!process.env[k] && env[k]) process.env[k] = env[k];
    }
  };

  const handler = async (req: any, res: any, next: () => void) => {
    const url = req.url?.split('?')[0];
    const mode = process.env.NODE_ENV || 'development';
    const env = loadEnv(mode, process.cwd(), '');

    if (url === '/api/config') {
      const sellerGstin = (process.env.SELLER_GSTIN || env.SELLER_GSTIN || '').trim();
      const sellerLegalName = (process.env.SELLER_LEGAL_NAME || env.SELLER_LEGAL_NAME || '').trim();
      const sellerAddress = (process.env.SELLER_ADDRESS || env.SELLER_ADDRESS || '').trim();
      const sellerStateCode = (
        process.env.SELLER_STATE_CODE ||
        env.SELLER_STATE_CODE ||
        (sellerGstin ? sellerGstin.slice(0, 2) : '')
      ).trim();
      const hsnCode = (process.env.SELLER_HSN_CODE || env.SELLER_HSN_CODE || (sellerGstin ? '33030010' : '')).trim();
      const parsedRate = Number(process.env.SELLER_GST_RATE_PCT || env.SELLER_GST_RATE_PCT || '');
      const gstRatePct = Number.isFinite(parsedRate) && parsedRate > 0 ? parsedRate : (sellerGstin ? 18 : 0);
      const merchantName = process.env.MERCHANT_NAME || env.MERCHANT_NAME || 'Make My Perfume';
      const razorpayKeyId = (
        process.env.RAZORPAY_KEY_ID ||
        env.RAZORPAY_KEY_ID ||
        process.env.VITE_RAZORPAY_KEY_ID ||
        env.VITE_RAZORPAY_KEY_ID ||
        ''
      ).trim();
      const shiprocketEnabled = Boolean((process.env.SHIPROCKET_EMAIL || env.SHIPROCKET_EMAIL || '').trim() && (process.env.SHIPROCKET_PASSWORD || env.SHIPROCKET_PASSWORD || '').trim());
      const whatsappEnabled = Boolean((process.env.INTERAKT_API_KEY || env.INTERAKT_API_KEY || '').trim());
      const initialAdminLocked = Boolean((process.env.INITIAL_ADMIN_EMAIL || env.INITIAL_ADMIN_EMAIL || '').trim());

      const config = {
        projectUrl:
          process.env.SUPABASE_PROJECT_URL ||
          env.SUPABASE_PROJECT_URL ||
          process.env.SUPABASE_URL ||
          env.SUPABASE_URL ||
          env.VITE_SUPABASE_URL ||
          '',
        anonKey:
          process.env.SUPABASE_ANON_KEY ||
          env.SUPABASE_ANON_KEY ||
          process.env.SUPABASE_PUBLISHABLE_KEY ||
          env.SUPABASE_PUBLISHABLE_KEY ||
          env.VITE_SUPABASE_ANON_KEY ||
          env.VITE_SUPABASE_PUBLISHABLE_DEFAULT_KEY ||
          '',
        merchantUpiId: process.env.MERCHANT_UPI_ID || env.MERCHANT_UPI_ID || 'makemyperfume@upi',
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
      res.setHeader('Content-Type', 'application/json');
      res.end(JSON.stringify(config));
      return;
    }

    if (url === '/api/send-invoice' && req.method === 'POST') {
      try {
        hydrateEnv(env, ['RESEND_API_KEY', 'SENDGRID_API_KEY', 'ORDER_FROM_EMAIL', 'INTERAKT_API_KEY', 'INTERAKT_TEMPLATE_NAME', 'SUPABASE_PROJECT_URL', 'SUPABASE_ANON_KEY', 'SUPABASE_SERVICE_ROLE_KEY']);
        const raw = await readRawBody(req);
        const body = raw.length ? JSON.parse(raw.toString('utf8')) : {};
        const result = await dispatchInvoiceEmailPayload(body, process.env, undefined, req.headers.authorization || '');
        res.statusCode = result.statusCode;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify(result.payload));
      } catch (err) {
        res.statusCode = 400;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ dispatched: false, status: 'failed', message: err instanceof Error ? err.message : 'Invalid payload' }));
      }
      return;
    }

    if (url === '/api/razorpay-create-order' && req.method === 'POST') {
      try {
        hydrateEnv(env, ['RAZORPAY_KEY_ID', 'RAZORPAY_KEY_SECRET', 'SUPABASE_PROJECT_URL', 'SUPABASE_ANON_KEY', 'SUPABASE_SERVICE_ROLE_KEY']);
        const raw = await readRawBody(req);
        const body = raw.length ? JSON.parse(raw.toString('utf8')) : {};
        const result = await createRazorpayOrderPayload(body, process.env, undefined, req.headers.authorization || '');
        res.statusCode = result.statusCode;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify(result.payload));
      } catch (err) {
        res.statusCode = 400;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ ok: false, error: err instanceof Error ? err.message : 'Invalid payload' }));
      }
      return;
    }

    if (url === '/api/razorpay-verify' && req.method === 'POST') {
      try {
        hydrateEnv(env, ['RAZORPAY_KEY_SECRET', 'SUPABASE_PROJECT_URL', 'SUPABASE_ANON_KEY', 'SUPABASE_SERVICE_ROLE_KEY']);
        const raw = await readRawBody(req);
        const body = raw.length ? JSON.parse(raw.toString('utf8')) : {};
        const result = await verifyRazorpayCheckoutPayload(body, process.env, undefined, req.headers.authorization || '');
        res.statusCode = result.statusCode;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify(result.payload));
      } catch (err) {
        res.statusCode = 400;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ ok: false, error: err instanceof Error ? err.message : 'Invalid verification payload' }));
      }
      return;
    }

    if (url === '/api/razorpay-webhook' && req.method === 'POST') {
      try {
        hydrateEnv(env, ['RAZORPAY_WEBHOOK_SECRET', 'SUPABASE_PROJECT_URL', 'SUPABASE_SERVICE_ROLE_KEY', 'RESEND_API_KEY', 'SENDGRID_API_KEY', 'ORDER_FROM_EMAIL', 'INTERAKT_API_KEY']);
        const raw = await readRawBody(req);
        const sig = req.headers['x-razorpay-signature'];
        const result = await processRazorpayWebhook(raw, sig, process.env);
        res.statusCode = result.statusCode;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify(result.payload));
      } catch (err) {
        res.statusCode = 400;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ ok: false, error: err instanceof Error ? err.message : 'Invalid webhook payload' }));
      }
      return;
    }

    if (url === '/api/shiprocket-create-shipment' && req.method === 'POST') {
      try {
        hydrateEnv(env, ['SHIPROCKET_EMAIL', 'SHIPROCKET_PASSWORD', 'SHIPROCKET_PICKUP_LOCATION', 'SUPABASE_PROJECT_URL', 'SUPABASE_ANON_KEY', 'SUPABASE_SERVICE_ROLE_KEY']);
        const raw = await readRawBody(req);
        const body = raw.length ? JSON.parse(raw.toString('utf8')) : {};
        const result = await createShiprocketShipmentPayload(body, process.env, undefined, req.headers.authorization || '');
        res.statusCode = result.statusCode;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify(result.payload));
      } catch (err) {
        res.statusCode = 400;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ ok: false, error: err instanceof Error ? err.message : 'Invalid payload' }));
      }
      return;
    }

    if (url === '/api/retry-outbox' && (req.method === 'POST' || req.method === 'GET')) {
      hydrateEnv(env, ['CRON_SECRET', 'SUPABASE_PROJECT_URL', 'SUPABASE_ANON_KEY', 'SUPABASE_SERVICE_ROLE_KEY', 'RESEND_API_KEY', 'SENDGRID_API_KEY', 'ORDER_FROM_EMAIL', 'INTERAKT_API_KEY']);
      const result = await retryPendingOutbox(req.headers.authorization || '', process.env);
      res.statusCode = result.statusCode;
      res.setHeader('Content-Type', 'application/json');
      res.end(JSON.stringify(result.payload));
      return;
    }

    if (url === '/api/staged-catalog' && req.method === 'GET') {
      res.setHeader('Content-Type', 'application/json');
      res.end(JSON.stringify(buildStagedCatalogRows()));
      return;
    }

    if (url && url.startsWith('/staged-product-images/') && req.method === 'GET') {
      const safeName = path.basename(url);
      if (/^[a-z0-9-]+\.webp$/i.test(safeName)) {
        const assetPath = path.join(process.cwd(), 'scrollcraft', 'lab', 'product-images', safeName);
        if (fs.existsSync(assetPath)) {
          res.setHeader('Content-Type', 'image/webp');
          res.setHeader('Cache-Control', 'no-cache, must-revalidate');
          res.end(fs.readFileSync(assetPath));
          return;
        }
      }
    }

    next();
  };

  return {
    name: 'runtime-config-api',
    configureServer(server) {
      server.middlewares.use(handler);
    },
    configurePreviewServer(server) {
      server.middlewares.use(handler);
    },
  };
}

export default defineConfig({
  plugins: [react(), runtimeConfigPlugin()],
  build: {
    chunkSizeWarningLimit: 650,
    rolldownOptions: {
      output: {
        codeSplitting: {
          groups: [
            {
              name: 'three-vendor',
              test: /[\\/]node_modules[\\/]three[\\/]/,
            },
            {
              name: 'supabase-vendor',
              test: /[\\/]node_modules[\\/]@supabase[\\/]/,
            },
          ],
        },
      },
    },
  },
  test: {
    include: ['src/**/*.test.{ts,tsx}', 'scripts/**/*.test.mjs'],
    environment: 'node',
    // Unit tests never reach the network: they read the bundled catalogue.
    env: { VITE_CATALOGUE_SOURCE: 'local' },
    // Vitest blanks CSS by default, even with ?raw. The contrast test reads the
    // real token file, so let it through.
    css: { include: [/tokens\.css/] },
  },
});
