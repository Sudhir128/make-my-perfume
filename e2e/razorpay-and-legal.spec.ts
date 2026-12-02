import { expect, test } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';
import { disablePointerLock, measureTextContrast, settle, watchErrors } from './helpers';

test.beforeEach(async ({ page }) => {
  await disablePointerLock(page);
});

test.describe('Store & Legal Info Pages + Razorpay Checkout Verification Saga', () => {
  test('renders store locator, about, FAQs & legal policy pages cleanly with WCAG AA compliance', async ({ page }) => {
    const errors = watchErrors(page);
    for (const [path, heading] of [
      ['/about', /About\s*Make My Perfume\./],
      ['/store-locator', /Store\s*Locator\./],
      ['/faqs', /Frequently\s*Asked\./],
      ['/privacy-policy', /Privacy\s*Policy\./],
      ['/terms', /Terms &\s*Conditions\./],
      ['/shipping-policy', /Shipping\s*Policy\./],
      ['/refund-policy', /Refund &\s*Cancellation\./],
    ] as const) {
      await page.goto(path);
      await settle(page);
      await expect(page.getByRole('heading', { level: 1, name: heading })).toBeVisible();
      expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBeLessThanOrEqual(0);
    }

    await page.goto('/store-locator');
    await settle(page);
    await expect(page.getByText(/200\/1, Dr\. Radhakrishnan Salai/i)).toBeVisible();
    await expect(page.getByText(/Old No\. 96, New 74/i)).toBeVisible();

    const axe = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
    expect(axe.violations).toEqual([]);
    const contrast = await measureTextContrast(page);
    expect(contrast.filter((c) => c.ratio < c.min)).toEqual([]);
    expect(errors).toEqual([]);
  });

  test('Razorpay checkout holds invoice email until /api/razorpay-verify succeeds and reuses pending order on retry', async ({ page }) => {
    const errors = watchErrors(page);
    let placeOrderCalls = 0;
    let createOrderCalls = 0;
    let verifyCalls = 0;
    let sendInvoiceCalls = 0;

    await page.addInitScript(() => {
      window.localStorage.setItem(
        'mmp.customer.auth.v1',
        JSON.stringify({
          access_token: 'mock-jwt-customer',
          token_type: 'bearer',
          expires_in: 36000,
          expires_at: 2524608000,
          refresh_token: 'mock-refresh-customer',
          user: { id: 'c1', email: 'meera@example.com', user_metadata: { full_name: 'Meera Krishnan' } },
        }),
      );
      window.localStorage.setItem(
        'mmp.bag.v1',
        JSON.stringify({
          state: {
            lines: [
              {
                id: 'amber-veil-50',
                kind: 'product',
                slug: 'amber-veil',
                name: 'Amber Veil',
                collection: 'Warm',
                sizeMl: 50,
                sku: 'MMP-AMB-50',
                unitPrice: 1290,
                qty: 1,
              },
            ],
          },
          version: 1,
        }),
      );
    });

    await page.route('https://checkout.razorpay.com/v1/checkout.js', async (route) => {
      await route.fulfill({
        status: 200,
        contentType: 'application/javascript',
        body: `
          window.Razorpay = function(opts) {
            this.open = function() {
              window.__rzpOpenCount = (window.__rzpOpenCount || 0) + 1;
              if (window.__rzpOpenCount === 1) {
                setTimeout(() => opts.modal.ondismiss(), 20);
              } else {
                setTimeout(() => opts.handler({
                  razorpay_order_id: opts.order_id,
                  razorpay_payment_id: 'pay_test_777',
                  razorpay_signature: 'sig_test_777'
                }), 20);
              }
            };
          };
        `,
      });
    });

    await page.route('**/api/config', async (route) => {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
          projectUrl: 'https://mock-supabase.local',
          anonKey: 'mock-anon-key',
          merchantUpiId: 'makemyperfume@upi',
          merchantName: 'Make My Perfume',
          razorpayKeyId: 'rzp_test_mock',
        }),
      });
    });

    await page.route('https://mock-supabase.local/auth/v1/user', async (route) => {
      await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ id: 'c1', email: 'meera@example.com' }) });
    });
    await page.route('https://mock-supabase.local/rest/v1/rpc/list_my_orders', async (route) => {
      await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' });
    });
    await page.route('https://mock-supabase.local/rest/v1/rpc/place_order', async (route) => {
      placeOrderCalls += 1;
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
          order_id: '00000000-0000-4000-8000-000000000099',
          outbox_id: '00000000-0000-4000-8000-000000000199',
          order_number: 'MMP-20261128-RZP99',
          invoice_number: 'INV-20261128-RZP99',
          payment_method: 'razorpay',
          payment_status: 'pending',
          order_status: 'placed',
          subtotal_inr: 1290,
          shipping_inr: 0,
          total_inr: 1290,
          created_at: '2026-11-28T12:00:00Z',
          invoice_html: '<html><body><strong>Order Number:</strong> MMP-20261128-RZP99<br/><strong>Invoice:</strong> INV-20261128-RZP99<br/><strong>Payment:</strong> Online Payment (Razorpay)</body></html>',
          items: [{ product_slug: 'amber-veil', product_name: 'Amber Veil', size_ml: 50, unit_price_inr: 1290, quantity: 1, line_total_inr: 1290 }],
        }),
      });
    });

    await page.route('**/api/razorpay-create-order', async (route) => {
      createOrderCalls += 1;
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
          ok: true,
          keyId: 'rzp_test_mock',
          razorpayOrderId: 'order_rzp_mock_99',
          amountPaise: 129000,
          currency: 'INR',
          orderId: '00000000-0000-4000-8000-000000000099',
          orderNumber: 'MMP-20261128-RZP99',
        }),
      });
    });

    await page.route('**/api/razorpay-verify', async (route) => {
      verifyCalls += 1;
      const body = route.request().postDataJSON() as { orderId: string; razorpay_payment_id: string };
      expect(body.orderId).toBe('00000000-0000-4000-8000-000000000099');
      expect(body.razorpay_payment_id).toBe('pay_test_777');
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({ ok: true, paymentStatus: 'paid', orderId: body.orderId }),
      });
    });

    await page.route('**/api/send-invoice', async (route) => {
      sendInvoiceCalls += 1;
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({ dispatched: true, status: 'sent', message: 'Invoice emailed to meera@example.com.' }),
      });
    });

    await page.goto('/bag');
    await settle(page);
    await page.getByRole('button', { name: 'Proceed to checkout' }).click();

    await page.getByLabel(/Full name/i).fill('Meera Krishnan');
    await page.getByLabel(/Email/i).fill('meera@example.com');
    await page.getByLabel(/Mobile number/i).fill('9876543210');
    await page.getByLabel(/Delivery address/i).fill('14 Boat Club Road');
    await page.getByLabel(/City/i).fill('Chennai');
    await page.getByLabel(/State/i).fill('Tamil Nadu');
    await page.getByLabel(/PIN code/i).fill('600028');

    await page.getByText(/Online Payment/i).click();
    await page.getByRole('button', { name: /Place order/i }).click();

    // First attempt dismisses Razorpay -> zero email dispatched, error surfaced cleanly
    await expect(page.getByText(/Payment window closed before completion/i)).toBeVisible();
    expect(placeOrderCalls).toBe(1);
    expect(sendInvoiceCalls).toBe(0);
    expect(verifyCalls).toBe(0);

    // Retry reuses existing pending order without calling place_order twice!
    await page.getByRole('button', { name: /Place order/i }).click();

    await expect(page.getByRole('heading', { level: 2, name: /Order placed\./i })).toBeVisible();
    expect(placeOrderCalls).toBe(1);
    expect(createOrderCalls).toBe(2);
    expect(verifyCalls).toBe(1);
    expect(sendInvoiceCalls).toBe(1);
    expect(errors).toEqual([]);
  });
});
