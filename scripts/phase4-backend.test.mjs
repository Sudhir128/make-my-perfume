import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { describe, expect, it, vi } from 'vitest';
import { buildRuntimeConfig } from '../api/config.js';
import { getSupabaseAnonKey, getSupabaseServiceKey, getSupabaseUrl } from '../api/_utils.js';
import { createRazorpayOrderPayload } from '../api/razorpay-create-order.js';
import { verifyRazorpayCheckoutPayload, verifyRazorpayCheckoutSignature } from '../api/razorpay-verify.js';
import { processRazorpayWebhook, verifyRazorpayWebhookSignature } from '../api/razorpay-webhook.js';
import { createShiprocketShipmentPayload } from '../api/shiprocket-create-shipment.js';
import { retryPendingOutbox } from '../api/retry-outbox.js';
import { dispatchInvoiceEmailPayload, dispatchWhatsappOrderAlert } from '../api/send-invoice.js';
import { buildControlledPublishPlan, buildPublishBatchSql } from './publish-catalog.mjs';
import { validateBootstrapConfig } from './bootstrap-admin.mjs';
import { buildHouseBottleSvg } from './render-house-bottles.mjs';

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Z]:)/, '$1')), '..');

const SUPA_ENV = {
  RAZORPAY_KEY_ID: 'rzp_test_1',
  RAZORPAY_KEY_SECRET: 'sec_1',
  RAZORPAY_WEBHOOK_SECRET: 'webhook_secret_xyz',
  SUPABASE_PROJECT_URL: 'https://proj.supabase.co',
  SUPABASE_ANON_KEY: 'anon_1',
  SUPABASE_SERVICE_ROLE_KEY: 'srv_key',
};

describe('Payment Gateway & Security Endpoints', () => {
  it('razorpay-create-order enforces auth, checks ownership, and uses authoritative DB amount', async () => {
    const bad = await createRazorpayOrderPayload({ orderId: 'not-a-uuid' }, {});
    expect(bad.statusCode).toBe(400);

    const unconf = await createRazorpayOrderPayload({ orderId: '00000000-0000-4000-8000-000000000001' }, {});
    expect(unconf.statusCode).toBe(503);

    const noAuth = await createRazorpayOrderPayload({ orderId: '00000000-0000-4000-8000-000000000001' }, SUPA_ENV, vi.fn(), '');
    expect(noAuth.statusCode).toBe(401);

    const fetchMock = vi.fn(async (url, init) => {
      const s = String(url);
      if (s.endsWith('/auth/v1/user')) {
        return { ok: true, status: 200, json: async () => ({ id: 'cust-1', email: 'meera@example.com' }) };
      }
      if (s.includes('/rest/v1/admin_users')) {
        return { ok: true, status: 200, json: async () => [] };
      }
      if (s.includes('/rest/v1/orders')) {
        return {
          ok: true,
          status: 200,
          json: async () => [{
            id: '00000000-0000-4000-8000-000000000001',
            customer_user_id: 'cust-1',
            order_number: 'MMP-20261128-TEST01',
            total_inr: 1890,
            payment_status: 'pending',
            gateway_order_id: null,
            customer_name: 'Meera',
            customer_email: 'meera@example.com',
            customer_phone: '9876543210',
          }],
        };
      }
      if (s === 'https://api.razorpay.com/v1/orders') {
        const parsed = JSON.parse(init.body);
        expect(parsed.amount).toBe(189000);
        expect(parsed.currency).toBe('INR');
        return { ok: true, status: 200, json: async () => ({ id: 'order_rzp_123' }) };
      }
      return { ok: true, status: 200, json: async () => ({ ok: true }) };
    });

    const res = await createRazorpayOrderPayload(
      { orderId: '00000000-0000-4000-8000-000000000001', amount: 1 },
      SUPA_ENV,
      fetchMock,
      'Bearer customer-jwt',
    );
    expect(res.statusCode).toBe(200);
    expect(res.payload.razorpayOrderId).toBe('order_rzp_123');
    expect(res.payload.amountPaise).toBe(189000);
  });

  it('razorpay-verify validates HMAC signature, checks ownership, and settles confirm_order_payment', async () => {
    const validSig = crypto.createHmac('sha256', 'sec_1').update('order_rzp_123|pay_999').digest('hex');
    expect(verifyRazorpayCheckoutSignature('order_rzp_123', 'pay_999', validSig, 'sec_1')).toBe(true);
    expect(verifyRazorpayCheckoutSignature('order_rzp_123', 'pay_999', '0'.repeat(64), 'sec_1')).toBe(false);

    const fetchMock = vi.fn(async (url) => {
      const s = String(url);
      if (s.endsWith('/auth/v1/user')) return { ok: true, status: 200, json: async () => ({ id: 'cust-1', email: 'meera@example.com' }) };
      if (s.includes('/rest/v1/admin_users')) return { ok: true, status: 200, json: async () => [] };
      if (s.includes('/rest/v1/orders')) {
        return { ok: true, status: 200, json: async () => [{ id: '00000000-0000-4000-8000-000000000001', customer_user_id: 'cust-1', total_inr: 1890, gateway_order_id: 'order_rzp_123' }] };
      }
      return { ok: true, status: 200, json: async () => ({ ok: true, payment_status: 'paid', order_number: 'MMP-20261128-TEST01' }) };
    });

    const badSig = await verifyRazorpayCheckoutPayload(
      {
        orderId: '00000000-0000-4000-8000-000000000001',
        razorpay_order_id: 'order_rzp_123',
        razorpay_payment_id: 'pay_999',
        razorpay_signature: 'bad',
      },
      SUPA_ENV,
      fetchMock,
      'Bearer customer-jwt',
    );
    expect(badSig.statusCode).toBe(401);

    const ok = await verifyRazorpayCheckoutPayload(
      {
        orderId: '00000000-0000-4000-8000-000000000001',
        razorpay_order_id: 'order_rzp_123',
        razorpay_payment_id: 'pay_999',
        razorpay_signature: validSig,
      },
      SUPA_ENV,
      fetchMock,
      'Bearer customer-jwt',
    );
    expect(ok.statusCode).toBe(200);
    expect(ok.payload.paymentStatus).toBe('paid');
  });

  it('razorpay-webhook enforces timing-safe HMAC-SHA256 verification and confirms order payment', async () => {
    const rawBody = JSON.stringify({
      event: 'payment.captured',
      payload: {
        payment: {
          entity: {
            id: 'pay_999',
            order_id: 'order_rzp_123',
            amount: 189000,
            notes: { mmp_order_id: '00000000-0000-4000-8000-000000000001' },
          },
        },
      },
    });
    const validSig = crypto.createHmac('sha256', SUPA_ENV.RAZORPAY_WEBHOOK_SECRET).update(rawBody).digest('hex');

    expect(verifyRazorpayWebhookSignature(rawBody, validSig, SUPA_ENV.RAZORPAY_WEBHOOK_SECRET)).toBe(true);
    expect(verifyRazorpayWebhookSignature(rawBody, '0'.repeat(64), SUPA_ENV.RAZORPAY_WEBHOOK_SECRET)).toBe(false);

    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      status: 200,
      json: async () => ({ ok: true, duplicate: false, payment_status: 'paid' }),
    });

    const rejected = await processRazorpayWebhook(rawBody, 'deadbeef', SUPA_ENV, fetchMock);
    expect(rejected.statusCode).toBe(401);
    expect(fetchMock).not.toHaveBeenCalled();

    const accepted = await processRazorpayWebhook(rawBody, validSig, SUPA_ENV, fetchMock);
    expect(accepted.statusCode).toBe(200);
    expect(accepted.payload.ok).toBe(true);
  });

  it('send-invoice blocks unauthenticated callers and unpaid Razorpay orders when DB auth is active', async () => {
    const unauth = await dispatchInvoiceEmailPayload({ orderId: 'ord-1' }, SUPA_ENV, vi.fn(), '');
    expect(unauth.statusCode).toBe(401);

    const unpaidFetch = vi.fn(async (url) => {
      const s = String(url);
      if (s.endsWith('/auth/v1/user')) return { ok: true, status: 200, json: async () => ({ id: 'cust-1', email: 'meera@example.com' }) };
      if (s.includes('/rest/v1/admin_users')) return { ok: true, status: 200, json: async () => [] };
      return {
        ok: true,
        status: 200,
        json: async () => [{ id: 'ord-1', customer_user_id: 'cust-1', payment_method: 'razorpay', payment_status: 'pending' }],
      };
    });
    const held = await dispatchInvoiceEmailPayload({ orderId: 'ord-1' }, SUPA_ENV, unpaidFetch, 'Bearer cust-jwt');
    expect(held.statusCode).toBe(409);
  });
});

describe('3PL Shiprocket, WhatsApp & Outbox Recovery', () => {
  it('shiprocket endpoint requires admin auth, rejects manual fallback fakes, and handles delayed AWB', async () => {
    const offline = await createShiprocketShipmentPayload({ orderNumber: 'MMP-1' }, {});
    expect(offline.statusCode).toBe(503);
    expect(offline.payload.mode).toBe('manual');

    const unauth = await createShiprocketShipmentPayload(
      { orderNumber: 'MMP-1' },
      { ...SUPA_ENV, SHIPROCKET_EMAIL: 'ops@makemyperfume.in', SHIPROCKET_PASSWORD: 'pw' },
      vi.fn(),
      '',
    );
    expect(unauth.statusCode).toBe(401);

    const fetchMock = vi.fn(async (url) => {
      const s = String(url);
      if (s.endsWith('/auth/v1/user')) return { ok: true, status: 200, json: async () => ({ id: 'adm-1', email: 'admin@makemyperfume.in' }) };
      if (s.includes('/rest/v1/admin_users')) return { ok: true, status: 200, json: async () => [{ id: 'adm-row' }] };
      if (s.includes('/auth/login')) return { ok: true, status: 200, json: async () => ({ token: 'sr-tok' }) };
      return { ok: true, status: 200, json: async () => ({ order_id: 555, shipment_id: 777, awb_code: '', courier_name: 'Delhivery' }) };
    });

    const online = await createShiprocketShipmentPayload(
      {
        orderNumber: 'MMP-20261128-001',
        customerName: 'Meera Krishnan',
        customerPhone: '+91 9876543210',
        shippingAddress: '14 Boat Club Rd',
        city: 'Chennai',
        state: 'Tamil Nadu',
        pincode: '600028',
        paymentMethod: 'razorpay',
        subtotalInr: 1890,
      },
      { ...SUPA_ENV, SHIPROCKET_EMAIL: 'ops@makemyperfume.in', SHIPROCKET_PASSWORD: 'pw' },
      fetchMock,
      'Bearer admin-jwt',
    );
    expect(online.statusCode).toBe(200);
    expect(online.payload.awbCode).toBeNull();
    expect(online.payload.awaitingCourierAssignment).toBe(true);
    expect(online.payload.trackingUrl).toBeNull();
  });

  it('retry-outbox fails closed without CRON_SECRET and batch processes failed rows', async () => {
    const noSecret = await retryPendingOutbox('', { SUPABASE_PROJECT_URL: 'https://proj.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'srv' });
    expect(noSecret.statusCode).toBe(503);

    const denied = await retryPendingOutbox(
      'Bearer wrong',
      { ...SUPA_ENV, CRON_SECRET: 'top-secret' },
      vi.fn(async () => ({ ok: false, status: 401 })),
    );
    expect(denied.statusCode).toBe(401);

    const fetchMock = vi.fn(async (url) => {
      const s = String(url);
      if (s.includes('/rest/v1/email_outbox')) {
        return {
          ok: true,
          status: 200,
          json: async () => [{
            id: 'out-1',
            order_id: '00000000-0000-4000-8000-000000000001',
            recipient_email: 'meera@example.com',
            invoice_html: '<html>Invoice</html>',
            orders: { order_number: 'MMP-1', invoice_number: 'INV-1', customer_name: 'Meera', customer_phone: '9876543210', tracking_url: 'https://track.test/1' },
          }],
        };
      }
      if (s.includes('/rest/v1/orders')) {
        return {
          ok: true,
          status: 200,
          json: async () => [{
            id: '00000000-0000-4000-8000-000000000001',
            order_number: 'MMP-1',
            invoice_number: 'INV-1',
            customer_email: 'meera@example.com',
            customer_name: 'Meera',
            customer_phone: '9876543210',
            tracking_url: 'https://track.test/1',
            invoice_html: '<html>Invoice</html>',
            payment_method: 'cod',
            payment_status: 'pending',
          }],
        };
      }
      return { ok: true, status: 200, json: async () => ({}) };
    });

    const res = await retryPendingOutbox(
      'Bearer top-secret',
      { CRON_SECRET: 'top-secret', SUPABASE_PROJECT_URL: 'https://proj.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'srv' },
      fetchMock,
    );
    expect(res.statusCode).toBe(200);
    expect(res.payload.processed).toBe(1);
    expect(res.payload.queued_no_provider).toBe(1);
  });

  it('WhatsApp Interakt adapter degrades gracefully without INTERAKT_API_KEY', async () => {
    const noKey = await dispatchWhatsappOrderAlert({ recipientPhone: '9876543210', orderNumber: 'MMP-1' }, {});
    expect(noKey.sent).toBe(false);
    expect(noKey.configured).toBe(false);
  });
});

describe('Phase 4 Publish Planner, D2 Hybrid Bottles & SQL Hardening Invariants', () => {
  it('builds XML-safe D2 Option A house-bottle SVGs cleanly', () => {
    const svg = buildHouseBottleSvg('Inspired by Dolce & Gabbana The One', 'Warm', 'men');
    expect(svg).toContain('MAKE MY PERFUME');
    expect(svg).toContain('Dolce &amp; Gabbana');
    expect(svg).toContain('HOMME · EXTRAIT');
  });

  it('validates bootstrap-admin arguments and builds 178-item complete publish plan & SQL batches', () => {
    expect(() => validateBootstrapConfig('bad-email', {})).toThrow();
    const boot = validateBootstrapConfig('owner@makemyperfume.in', {
      SUPABASE_PROJECT_URL: 'https://proj.supabase.co',
      SUPABASE_SERVICE_ROLE_KEY: 'srv',
    });
    expect(boot.email).toBe('owner@makemyperfume.in');

    const staged = JSON.parse(fs.readFileSync(path.join(ROOT, 'supabase/staging/stock-2026-11-28.staged.json'), 'utf8'));
    const manifest = JSON.parse(fs.readFileSync(path.join(ROOT, 'scrollcraft/lab/product-images/manifest.json'), 'utf8'));
    const plan = buildControlledPublishPlan(staged.items, manifest, {
      naming: 'inspired',
      batchSize: 25,
      projectUrl: 'https://proj.supabase.co',
    });
    expect(plan.totalEvaluated).toBe(178);
    expect(plan.eligibleCount).toBe(178);
    expect(plan.batches.length).toBe(8);

    const sql = buildPublishBatchSql(plan.batches[0]);
    expect(sql).toContain('begin;');
    expect(sql).toContain("status = 'published'");
    expect(sql).toContain('product_categories');
    expect(sql).toContain('product_scent_families');
    expect(sql).toContain('https://proj.supabase.co/storage/v1/object/public/product-images/');
    expect(sql).toContain('Inspired by Amouage Interlude');
    expect(sql).toContain('commit;');
  });

  it('audits all SQL staging files & security hardening migrations', () => {
    const stockSql = fs.readFileSync(path.join(ROOT, 'supabase/staging/stock-2026-11-28.sql'), 'utf8');
    expect(stockSql.trim().startsWith('-- GENERATED')).toBe(true);
    expect(stockSql).toContain('\nbegin;\n');
    expect(stockSql.trim().endsWith('commit;')).toBe(true);
    expect(stockSql).not.toContain("'published'");

    const imgSql = fs.readFileSync(path.join(ROOT, 'supabase/staging/stock-images-2026-11-28.sql'), 'utf8');
    expect(imgSql).toContain("'unverified'");
    const imgRows = imgSql.match(/\('stock-[^']+',\s*'perfumes\/stock-[^']+\.webp'/g) || [];
    expect(imgRows.length).toBe(356);

    const hardenMig = fs.readFileSync(
      path.join(ROOT, 'supabase/migrations/20261128000200_production_hardening_and_variant_labels.sql'),
      'utf8',
    );
    expect(hardenMig).toContain('Allow admin upload to product-images');
    expect(hardenMig).toContain('revoke all on function public.mark_order_email_status');
    expect(hardenMig).toContain('create or replace function public.escape_html');
    expect(hardenMig).toContain('service_publish_catalog_batch');
    expect(hardenMig).toContain('release_unpaid_razorpay_order');
  });

  it('resolves modern Supabase publishable/secret keys and URL aliases in api/config and handlers', () => {
    const modernEnv = {
      SUPABASE_URL: 'https://modern.supabase.co/',
      SUPABASE_PUBLISHABLE_KEY: 'sb_publishable_demo_123',
      SUPABASE_SECRET_KEY: 'sb_secret_demo_456',
      RAZORPAY_KEY_ID: 'rzp_test_1',
      INITIAL_ADMIN_EMAIL: 'owner@example.com',
    };
    expect(getSupabaseUrl(modernEnv)).toBe('https://modern.supabase.co');
    expect(getSupabaseAnonKey(modernEnv)).toBe('sb_publishable_demo_123');
    expect(getSupabaseServiceKey(modernEnv)).toBe('sb_secret_demo_456');

    const cfg = buildRuntimeConfig(modernEnv);
    expect(cfg.projectUrl).toBe('https://modern.supabase.co');
    expect(cfg.anonKey).toBe('sb_publishable_demo_123');
    expect(cfg.razorpayKeyId).toBe('rzp_test_1');
    expect(cfg.initialAdminLocked).toBe(true);
  });
});
