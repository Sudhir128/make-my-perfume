import { expect, test } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';
import fs from 'node:fs';
import { disablePointerLock, measureTextContrast, scrollThrough, settle, watchErrors } from './helpers';

const LAB = process.env.PHASE4_LAB ?? 'scrollcraft/lab/phase4';
fs.mkdirSync(LAB, { recursive: true });

test.beforeEach(async ({ page }) => {
  await disablePointerLock(page);
});

async function setupStagedCatalogRoutes(page: import('@playwright/test').Page) {
  const res = await page.request.get('/api/staged-catalog');
  expect(res.ok()).toBe(true);
  const rows = await res.json();
  expect(Array.isArray(rows) && rows.length).toBe(178);

  await page.route('**/api/config', async (route) => {
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        projectUrl: 'https://mock-supabase.local',
        anonKey: 'mock-anon-key',
        merchantUpiId: 'makemyperfume@upi',
        merchantName: 'Make My Perfume',
      }),
    });
  });
  await page.route('https://mock-supabase.local/rest/v1/products**', async (route) => {
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify(rows),
    });
  });
  await page.route('https://mock-supabase.local/rest/v1/categories**', async (route) => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' });
  });
  await page.route('https://mock-supabase.local/rest/v1/fragrance_types**', async (route) => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' });
  });
  await page.route('https://mock-supabase.local/rest/v1/v_active_sales**', async (route) => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' });
  });
  return rows;
}

test.describe('Phase 4 Full 178-Product Catalog & Studio Imagery Scale', () => {
  test.describe('desktop 1440x900', () => {
    test.use({ viewport: { width: 1440, height: 900 } });

    test('renders all 178 staged products with 24/page pagination, square studio WebP images, capped search & home, and passes axe WCAG AA', async ({ page }) => {
      const errors = watchErrors(page);
      await setupStagedCatalogRoutes(page);

      // 1. Homepage preserves 6-card narrative showcase & 6-card Drydown despite 178 products
      await page.goto('/?tier=still');
      await settle(page);
      await expect(page.locator('#collection article')).toHaveCount(6);
      await expect(page.locator('section[data-mode] input[type="radio"]')).toHaveCount(6);

      // 2. SearchOverlay caps live matches at 12 and offers View all N matching fragrances
      await page.getByRole('button', { name: 'Search fragrances' }).first().click();
      const overlay = page.getByRole('dialog', { name: 'Search fragrances and explore' });
      await overlay.getByPlaceholder('Search for products & more').fill('a');
      await expect(overlay.getByRole('list', { name: 'Search results' }).locator('li')).toHaveCount(12);
      await expect(overlay.getByRole('link', { name: /View all \d+ matching fragrances/ })).toBeVisible();
      await page.keyboard.press('Escape');

      // 3. Collection renders 24 initially, loads 24 more via Show more, renders square WebP images cleanly
      await page.goto('/collection');
      await settle(page);
      await scrollThrough(page);

      await expect(page.getByRole('status').filter({ hasText: /Showing 24 of 178 fragrances/ })).toBeVisible();
      await expect(page.getByRole('article')).toHaveCount(24);

      const loadedSquareCount = await page.evaluate(() => {
        const imgs = [...document.querySelectorAll('article img')] as HTMLImageElement[];
        return imgs.filter(
          (img) =>
            img.complete &&
            img.naturalWidth >= 320 &&
            img.naturalWidth === img.naturalHeight &&
            (img.currentSrc || img.src).includes('/staged-product-images/'),
        ).length;
      });
      expect(loadedSquareCount).toBeGreaterThanOrEqual(20);

      await page.screenshot({ path: `${LAB}/collection-178-desktop.png`, fullPage: false });

      await page.getByRole('button', { name: /Show more \(24 more of 154 remaining\)/ }).click();
      await expect(page.getByRole('article')).toHaveCount(48);

      // Women category filter resets pagination cleanly to 24 of 50 (scroll back to top header first)
      await page.evaluate(() => window.scrollTo(0, 0));
      await page.getByRole('navigation', { name: 'Categories' }).getByRole('link', { name: 'Women', exact: true }).click();
      await expect(page.getByRole('status').filter({ hasText: /Showing 24 of 50 fragrances/ })).toBeVisible();
      await expect(page.getByRole('article')).toHaveCount(24);

      // Axe WCAG 2.1 AA + text contrast + zero overflow
      await page.goto('/collection');
      await settle(page);
      await scrollThrough(page);
      expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBeLessThanOrEqual(0);
      const axe = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
      expect(axe.violations.map((v) => `${v.id}: ${v.help}`)).toEqual([]);
      const contrast = await measureTextContrast(page);
      expect(contrast.filter((c) => c.ratio < c.min)).toEqual([]);

      expect(errors).toEqual([]);
    });

    test('admin portal paginates 178 staged products at 25/page and runs batch verify/publish RPC', async ({ page }) => {
      const errors = watchErrors(page);
      const rows = await setupStagedCatalogRoutes(page);
      const adminProducts = rows.map((r: any) => ({
        id: r.id,
        product_key: `stock-${r.slug}`,
        slug: null,
        title: null,
        source_title: r.title,
        tagline: r.tagline,
        description: r.description,
        notes: r.notes,
        product_type: r.product_type,
        fragrance_type_id: null,
        fragrance_type_slug: 'inspired-fragrance',
        fragrance_type_name: 'Inspired Fragrance',
        status: 'draft',
        is_featured: false,
        is_trending: false,
        is_signature: false,
        is_best_seller: false,
        popularity_score: 0,
        availability: 'in_stock',
        approved_at: null,
        published_at: null,
        created_at: r.published_at,
        updated_at: r.published_at,
        variants: r.product_variants.map((v: any) => ({ ...v, quantity: 0, availability: 'unknown' })),
        category_slugs: ['shop-all'],
        scent_families: ['Woody'],
        primary_image: r.product_images?.[0] ? { id: 'img-1', url: r.product_images[0].url, alt_text: r.product_images[0].alt_text, verification_status: 'unverified' } : null,
      }));

      let batchPublishCalledWith: string[] = [];
      await page.route('https://mock-supabase.local/rest/v1/rpc/admin_status', async (route) => {
        await route.fulfill({
          status: 200,
          contentType: 'application/json',
          body: JSON.stringify({ authenticated: true, is_admin: true, has_any_admin: true, email: 'admin@makemyperfume.in', initial_admin_locked: true }),
        });
      });
      await page.route('https://mock-supabase.local/rest/v1/rpc/admin_list_products', async (route) => {
        await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(adminProducts) });
      });
      for (const rpc of ['admin_list_orders', 'admin_list_personalised_orders', 'admin_list_activity_logs', 'admin_list_admins']) {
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
      await page.route('**/rest/v1/rpc/admin_batch_publish_products', async (route) => {
        const body = route.request().postDataJSON() as { p_product_ids: string[] };
        batchPublishCalledWith = body.p_product_ids || [];
        await route.fulfill({
          status: 200,
          contentType: 'application/json',
          body: JSON.stringify({ ok: true, published_count: batchPublishCalledWith.length, skipped_count: 0 }),
        });
      });

      await page.goto('/admin');
      await settle(page);

      await expect(page.getByText('Showing 1–25 of 178 products')).toBeVisible();
      await expect(page.getByText('Page 1 of 8')).toBeVisible();

      await page.getByRole('button', { name: 'Next', exact: true }).click();
      await expect(page.getByText('Showing 26–50 of 178 products')).toBeVisible();

      await page.getByRole('button', { name: /Select Page \(25\)/ }).click();
      await page.getByRole('button', { name: /Publish Selected \(25\)/ }).click();
      expect(batchPublishCalledWith).toHaveLength(25);
      expect(errors).toEqual([]);
    });
  });

  test.describe('phone 390x844', () => {
    test.use({ viewport: { width: 390, height: 844 } });

    test('renders 178 staged catalog on phone with zero overflow and passes axe WCAG AA', async ({ page }) => {
      const errors = watchErrors(page);
      await setupStagedCatalogRoutes(page);

      await page.goto('/collection');
      await settle(page);
      await scrollThrough(page);

      await expect(page.getByRole('status').filter({ hasText: /Showing 24 of 178 fragrances/ })).toBeVisible();
      expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBeLessThanOrEqual(0);
      const axe = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
      expect(axe.violations.map((v) => `${v.id}: ${v.help}`)).toEqual([]);
      const contrast = await measureTextContrast(page);
      expect(contrast.filter((c) => c.ratio < c.min)).toEqual([]);
      await page.screenshot({ path: `${LAB}/collection-178-phone.png`, fullPage: false });
      expect(errors).toEqual([]);
    });
  });
});
