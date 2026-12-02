import { expect, test, type Page } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';
import { disablePointerLock, measureTextContrast, scrollThrough, settle, watchErrors } from './helpers';

test.beforeEach(async ({ page }) => {
  await disablePointerLock(page);
});

const TEST_VIEWPORTS = [
  { name: 'desktop', width: 1440, height: 900 },
  { name: 'phone', width: 390, height: 844 },
  { name: 'compact', width: 360, height: 640 },
] as const;

const MOCK_CONFIG = {
  projectUrl: 'https://mock-supabase.local',
  anonKey: 'mock-anon-key',
  merchantUpiId: 'makemyperfume@upi',
  merchantName: 'Make My Perfume',
  sellerLegalName: 'Make My Perfume LLP',
  sellerGstin: '33AAAAA0000A1Z5',
  hsnCode: '33030010',
  gstRatePct: 18,
};

async function mockSupabaseDefaults(page: Page) {
  await page.route('**/api/config', async (route) => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(MOCK_CONFIG) });
  });
  await page.route('https://mock-supabase.local/rest/v1/**', async (route) => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' });
  });
}

test.describe('Public Order Tracking (/track & /track-order)', () => {
  test.use({ viewport: { width: 1440, height: 900 } });

  test('looks up shipment via RPC, displays progress stepper, courier link, and handles unknown order', async ({ page }) => {
    const errors = watchErrors(page);

    await mockSupabaseDefaults(page);

    await page.route('**/rest/v1/rpc/track_order_public', async (route) => {
      const body = route.request().postDataJSON() as { p_order_number?: string; p_contact?: string };
      if (body.p_order_number === 'MMP-20261127-TEST01') {
        await route.fulfill({
          status: 200,
          contentType: 'application/json',
          body: JSON.stringify({
            order_number: 'MMP-20261127-TEST01',
            created_at: '2026-11-26T10:00:00Z',
            order_status: 'shipped',
            shipping_status: 'in_transit',
            courier_name: 'Delhivery',
            tracking_number: '1234567890123',
            tracking_url: 'https://www.delhivery.com/track/package/1234567890123',
            estimated_delivery_at: '2026-11-30T18:00:00Z',
            items: [
              { product_name: 'Velvet Fig', collection: 'Sweet', size_ml: 50, quantity: 1 },
            ],
          }),
        });
        return;
      }
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: 'null',
      });
    });

    await page.goto('/track');
    await settle(page);
    await expect(page.getByRole('heading', { level: 1, name: 'Track Your Shipment' })).toBeVisible();

    await page.getByLabel('Order Number').fill('MMP-20261127-TEST01');
    await page.getByLabel('Mobile or Email').fill('meera@example.com');
    await page.getByRole('button', { name: 'Track Order' }).click();

    await expect(page.getByRole('heading', { level: 2, name: 'MMP-20261127-TEST01' })).toBeVisible();
    await expect(page.getByText('In Transit', { exact: true })).toBeVisible();
    await expect(page.getByRole('heading', { level: 3, name: 'Delhivery' })).toBeVisible();
    await expect(page.getByText('1234567890123')).toBeVisible();
    await expect(page.getByText('Velvet Fig')).toBeVisible();
    await expect(page.getByRole('link', { name: /Track on Carrier Website/ })).toHaveAttribute(
      'href',
      'https://www.delhivery.com/track/package/1234567890123',
    );

    // Unknown order shows error alert cleanly
    await page.getByLabel('Order Number').fill('MMP-UNKNOWN-999');
    await page.getByRole('button', { name: 'Track Order' }).click();
    await expect(page.getByRole('alert')).toBeVisible();

    expect(errors).toEqual([]);
  });

  test('/track-order?order=... auto-loads shipment status and links from /profile', async ({ page }) => {
    const errors = watchErrors(page);

    await mockSupabaseDefaults(page);

    await page.route('**/rest/v1/rpc/track_order_public', async (route) => {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
          order_number: 'MMP-20261127-TEST01',
          created_at: '2026-11-26T10:00:00Z',
          order_status: 'shipped',
          shipping_status: 'in_transit',
          courier_name: 'Delhivery',
          tracking_number: '1234567890123',
          tracking_url: 'https://www.delhivery.com/track/package/1234567890123',
          estimated_delivery_at: '2026-11-30T18:00:00Z',
          items: [{ product_name: 'Amber Veil', collection: 'Warm', size_ml: 100, quantity: 1 }],
        }),
      });
    });

    await page.goto('/track-order?order=MMP-20261127-TEST01');
    await settle(page);
    await expect(page.getByRole('heading', { level: 2, name: 'MMP-20261127-TEST01' })).toBeVisible();
    await expect(page.getByText('Amber Veil')).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('/profile renders shipment tracking badge and routes to /track?order=...', async ({ page }) => {
    const errors = watchErrors(page);

    await mockSupabaseDefaults(page);

    await page.route('**/rest/v1/rpc/track_order_public', async (route) => {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
          order_number: 'MMP-20261127-PROF01',
          created_at: '2026-11-26T10:00:00Z',
          order_status: 'shipped',
          shipping_status: 'in_transit',
          courier_name: 'Delhivery',
          tracking_number: '1234567890123',
          tracking_url: 'https://www.delhivery.com/track/package/1234567890123',
          estimated_delivery_at: '2026-11-30T18:00:00Z',
          items: [{ product_name: 'Velvet Fig', collection: 'Sweet', size_ml: 50, quantity: 1 }],
        }),
      });
    });

    await page.addInitScript(() => {
      window.localStorage.setItem(
        'mmp.orders.v1',
        JSON.stringify({
          state: {
            orders: [
              {
                orderId: 'ord-p1',
                orderNumber: 'MMP-20261127-PROF01',
                invoiceNumber: 'INV-20261127-PROF01',
                customerName: 'Meera Krishnan',
                customerEmail: 'meera@example.com',
                paymentMethod: 'upi',
                paymentStatus: 'paid',
                orderStatus: 'shipped',
                subtotalInr: 1290,
                shippingInr: 0,
                totalInr: 1290,
                createdAt: '2026-11-26T10:00:00Z',
                invoiceHtml: '<html><body>Invoice</body></html>',
                emailStatus: 'sent',
                items: [{ product_slug: 'velvet-fig', product_name: 'Velvet Fig', size_ml: 50, unit_price_inr: 1290, quantity: 1, line_total_inr: 1290 }],
                courier_name: 'Delhivery',
                tracking_number: '1234567890123',
                tracking_url: 'https://www.delhivery.com/track/package/1234567890123',
                shipping_status: 'in_transit',
              },
            ],
          },
          version: 1,
        }),
      );
    });

    await page.goto('/profile');
    await settle(page);
    await expect(page.getByText('MMP-20261127-PROF01')).toBeVisible();
    await expect(page.getByText('In Transit')).toBeVisible();
    await expect(page.getByText('Delhivery')).toBeVisible();

    const trackLink = page.getByRole('link', { name: /Track Shipment/ });
    await expect(trackLink).toHaveAttribute('href', '/track?order=MMP-20261127-PROF01');
    await trackLink.click();

    await expect(page).toHaveURL(/\/track\?order=MMP-20261127-PROF01/);
    await expect(page.getByRole('heading', { level: 2, name: 'MMP-20261127-PROF01' })).toBeVisible();
    expect(errors).toEqual([]);
  });
});

test.describe('Admin Fulfillment & Email Outbox Recovery (/admin)', () => {
  test.use({ viewport: { width: 1440, height: 900 } });

  test('dispatches shipping AWB with courier auto-detection and retries failed invoice emails', async ({ page }) => {
    const errors = watchErrors(page);
    let shippingUpdateCalled = false;
    let resendCalled = false;
    let currentOrders = [
      {
        id: 'ord-1',
        order_number: 'MMP-20261127-ORD01',
        invoice_number: 'INV-20261127-ORD01',
        customer_name: 'Meera Krishnan',
        customer_email: 'meera@example.com',
        customer_phone: '+91 9876543210',
        shipping_address: '14 Boat Club Road',
        city: 'Chennai',
        state: 'Tamil Nadu',
        pincode: '600001',
        payment_method: 'cod',
        payment_status: 'pending',
        upi_reference: null,
        order_status: 'confirmed',
        subtotal_inr: 1290,
        shipping_inr: 0,
        total_inr: 1290,
        invoice_html: '<!doctype html><html><body>Invoice INV-20261127-ORD01</body></html>',
        email_status: 'failed',
        email_error: 'Temporary SMTP timeout',
        notes: null,
        outbox_id: 'out-1',
        created_at: '2026-11-27T08:00:00Z',
        courier_name: null,
        tracking_number: null,
        tracking_url: null,
        shipped_at: null,
        estimated_delivery_at: null,
        shipping_status: 'unfulfilled',
        items: [{ id: 'it-1', product_slug: 'velvet-fig', product_name: 'Velvet Fig', collection: 'Sweet', size_ml: 50, unit_price_inr: 1290, quantity: 1, line_total_inr: 1290 }],
      },
      {
        id: 'ord-2',
        order_number: 'MMP-20261127-ORD02',
        invoice_number: 'INV-20261127-ORD02',
        customer_name: 'Aarav Mehta',
        customer_email: 'aarav@example.com',
        customer_phone: '+91 9811122233',
        shipping_address: '22 Marine Drive',
        city: 'Mumbai',
        state: 'Maharashtra',
        pincode: '400020',
        payment_method: 'upi',
        payment_status: 'paid',
        upi_reference: '412890999888',
        order_status: 'shipped',
        subtotal_inr: 1890,
        shipping_inr: 0,
        total_inr: 1890,
        invoice_html: '<!doctype html><html><body>Invoice INV-20261127-ORD02</body></html>',
        email_status: 'sent',
        email_error: null,
        notes: null,
        outbox_id: 'out-2',
        created_at: '2026-11-26T08:00:00Z',
        courier_name: 'Delhivery',
        tracking_number: '1234567890123',
        tracking_url: 'https://www.delhivery.com/track/package/1234567890123',
        shipped_at: '2026-11-26T14:00:00Z',
        estimated_delivery_at: '2026-11-30T18:00:00Z',
        shipping_status: 'in_transit',
        items: [{ id: 'it-2', product_slug: 'amber-veil', product_name: 'Amber Veil', collection: 'Warm', size_ml: 100, unit_price_inr: 1890, quantity: 1, line_total_inr: 1890 }],
      },
    ];

    await page.route('**/api/config', async (route) => {
      await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(MOCK_CONFIG) });
    });
    await page.route('https://mock-supabase.local/rest/v1/rpc/admin_status', async (route) => {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({ authenticated: true, is_admin: true, has_any_admin: true, email: 'admin@makemyperfume.in' }),
      });
    });
    for (const rpc of ['admin_list_products', 'admin_list_personalised_orders', 'admin_list_activity_logs', 'admin_list_admins']) {
      await page.route(`**/rest/v1/rpc/${rpc}`, async (route) => {
        await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' });
      });
    }
    await page.route('**/rest/v1/rpc/admin_list_taxonomy', async (route) => {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({ categories: [], fragrance_types: [], scent_families: [] }),
      });
    });
    await page.route('https://mock-supabase.local/rest/v1/custom_perfume_sizes**', async (route) => {
      await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' });
    });
    await page.route('**/rest/v1/rpc/admin_list_orders', async (route) => {
      await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(currentOrders) });
    });
    await page.route('**/rest/v1/rpc/admin_update_order_shipping', async (route) => {
      shippingUpdateCalled = true;
      const body = route.request().postDataJSON() as Record<string, string>;
      currentOrders = currentOrders.map((o) =>
        o.id === body.p_order_id
          ? {
              ...o,
              courier_name: body.p_courier,
              tracking_number: body.p_tracking_number,
              tracking_url: body.p_tracking_url,
              shipping_status: body.p_shipping_status,
              order_status: 'shipped',
            }
          : o,
      );
      await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ ok: true }) });
    });
    await page.route('**/api/send-invoice', async (route) => {
      resendCalled = true;
      currentOrders = currentOrders.map((o) =>
        o.id === 'ord-1' ? { ...o, email_status: 'sent', email_error: null } : o,
      );
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({ dispatched: true, status: 'sent', provider: 'resend', message: 'Dispatched.' }),
      });
    });
    await page.route('**/rest/v1/rpc/mark_order_email_status', async (route) => {
      await route.fulfill({ status: 200, contentType: 'application/json', body: 'null' });
    });

    await page.goto('/admin');
    await settle(page);

    await page.getByRole('button', { name: /Orders \(2\)/ }).click();
    await expect(page.getByText('MMP-20261127-ORD01')).toBeVisible();
    await expect(page.getByText('Note: Temporary SMTP timeout')).toBeVisible();

    // Filter by needs attention
    await page.getByLabel('Filter orders by email status').selectOption('attention');
    await expect(page.getByText('MMP-20261127-ORD01')).toBeVisible();
    await expect(page.getByText('MMP-20261127-ORD02')).toHaveCount(0);

    // Open Dispatch & Track modal on ORD01
    await page.getByRole('button', { name: /Dispatch & Track/ }).click();
    const dialog = page.getByRole('dialog', { name: /Fulfillment & Tracking/ });
    await expect(dialog).toBeVisible();

    await dialog.getByLabel('Tracking Number / AWB').fill('EM123456789IN');
    await expect(dialog.getByLabel('Logistics Carrier')).toHaveValue('India Post Speed Post');
    await expect(dialog.getByLabel(/Tracking URL/)).toHaveValue(/indiapost\.gov\.in.*EM123456789IN/);

    await dialog.getByRole('button', { name: /Save & Dispatch/ }).click();
    await expect(dialog).toBeHidden();
    expect(shippingUpdateCalled).toBe(true);
    await expect(page.getByText('EM123456789IN')).toBeVisible();

    // Retry unsent emails batch action
    await page.getByRole('button', { name: /Retry Unsent Emails \(1\)/ }).click();
    await expect.poll(() => resendCalled).toBe(true);
    await expect(page.getByText('No orders match your current search or email filter.')).toBeVisible();

    expect(errors).toEqual([]);
  });
});

for (const vp of TEST_VIEWPORTS) {
  test.describe(`/track responsive + a11y (${vp.name} ${vp.width}x${vp.height})`, () => {
    test.use({ viewport: { width: vp.width, height: vp.height } });

    test('no horizontal overflow, passes axe WCAG AA & text contrast', async ({ page }) => {
      const errors = watchErrors(page);
      await page.goto('/track');
      await settle(page);
      await scrollThrough(page);
      expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBeLessThanOrEqual(0);
      const axe = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
      expect(axe.violations.map((v) => `${v.id}: ${v.help}`)).toEqual([]);
      const contrast = await measureTextContrast(page);
      expect(contrast.filter((c) => c.ratio < c.min)).toEqual([]);
      expect(errors).toEqual([]);
    });
  });
}
