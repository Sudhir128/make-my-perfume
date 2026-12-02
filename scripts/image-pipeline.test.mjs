import { describe, expect, it } from 'vitest';
import sharp from 'sharp';
import {
  ATELIER_GROUND,
  buildProductImagesSql,
  processImageDerivatives,
  toSlug,
} from './derive-product-images.mjs';
import {
  buildHouseBottleSvg,
  buildHouseBundleSvg,
  detectImageExt,
  indexCandidatePool,
  matchCatalogProduct,
  normalizeFragranceQuery,
  planImageJobs,
} from './scrape-catalog-images.mjs';

describe('Phase 3 product image pipeline', () => {
  it('normalizes filenames, brand typos, and MIME extensions cleanly', () => {
    expect(toSlug('Citrus Noir (960).JPG')).toBe('citrus-noir-960');
    expect(detectImageExt('image/png; charset=utf-8', 'https://x/foo')).toBe('.png');
    expect(detectImageExt('image/webp', 'https://x/foo')).toBe('.webp');
    expect(detectImageExt('', 'https://cdn.test/img.jpg?v=2')).toBe('.jpg');
    expect(normalizeFragranceQuery('LOUISE VUITTON IMAGINATION')).toBe('louis vuitton imagination');
    expect(normalizeFragranceQuery('MONTBLAC EXPLOPER')).toBe('montblanc explorer');
    expect(normalizeFragranceQuery('THEIRY MUGLER AMEN PURE HAVANE')).toBe('thierry mugler a men pure havane');
  });

  it('rejects clones/vials and picks high-res gender-matched full-bottle candidates', () => {
    const pool = indexCandidatePool([
      {
        store: 'fridaycharm',
        title: 'Chanel Bleu De Chanel Vial 2ml Sample',
        vendor: 'Chanel',
        images: [{ src: 'https://cdn.test/vial.jpg', width: 1000, height: 1000 }],
      },
      {
        store: 'momperfume',
        title: 'Maison Alhambra Blue De Chance Eau De Parfum (Chanel Bleu De Chanel)',
        vendor: 'Maison Alhambra',
        images: [{ src: 'https://cdn.test/clone.jpg', width: 1000, height: 1000 }],
      },
      {
        store: 'scentira',
        title: 'Men Luxe Discovery Set - Bleu De Chanel EDP',
        vendor: 'Scentira',
        images: [{ src: 'https://cdn.test/discovery.jpg', width: 1000, height: 1000 }],
      },
      {
        store: 'belvish',
        title: 'Chanel Bleu De Chanel Eau De Parfum For Men',
        vendor: 'Chanel',
        images: [{ src: 'https://cdn.test/bleu.jpg', width: 1080, height: 1080 }],
      },
    ]);

    const matched = matchCatalogProduct(
      { brand: 'CHANEL', fragrance: 'BLEU DE CHANEL', audience: 'men', source_title: 'CHANEL BLEU DE CHANEL' },
      pool,
    );
    expect(matched?.imageUrl).toBe('https://cdn.test/bleu.jpg');
    expect(matched?.sourceLabel).toBe('belvish');

    const directOverride = matchCatalogProduct(
      { brand: 'CHRISTIAN DIOR', fragrance: 'SAUVAGE', audience: 'men', source_title: 'CHRISTIAN DIOR SAUVAGE' },
      pool,
    );
    expect(directOverride?.sourceLabel).toBe('dior.com');
  });

  it('partitions fragrances, bundles, and unmatched items', () => {
    const pool = indexCandidatePool([
      {
        store: 'belvish',
        title: 'Azzaro Wanted EDP For Men',
        vendor: 'Azzaro',
        images: [{ src: 'https://cdn.test/wanted.jpg', width: 900, height: 900 }],
      },
    ]);
    const plan = planImageJobs(
      [
        {
          product_key: 'stock-mh0190',
          barcode: 'MH0190',
          audience: 'men',
          brand: 'AZZARO',
          fragrance: 'WANTED',
          source_title: 'AZZARO WANTED',
          product_type: 'fragrance',
        },
        {
          product_key: 'stock-mh0197',
          barcode: 'MH0197',
          audience: 'men',
          brand: 'OFFER STOCK',
          fragrance: '6 VERAITY',
          source_title: 'OFFER STOCK 6 VERAITY',
          product_type: 'bundle',
        },
        {
          product_key: 'stock-mh9999',
          barcode: 'MH9999',
          audience: 'women',
          brand: 'UNKNOWN HOUSE',
          fragrance: 'NONEXISTENT',
          source_title: 'UNKNOWN HOUSE NONEXISTENT',
          product_type: 'fragrance',
        },
      ],
      pool,
    );
    expect(plan.matched).toHaveLength(1);
    expect(plan.bundles).toHaveLength(1);
    expect(plan.unmatched).toHaveLength(1);
  });

  it('trims studio margins and centers rectangular bottles onto 480x480 and 960x960 WebPs', async () => {
    const paddedPng = await sharp({
      create: { width: 400, height: 400, channels: 4, background: { r: 255, g: 255, b: 255, alpha: 1 } },
    })
      .composite([
        {
          input: await sharp({
            create: { width: 120, height: 240, channels: 3, background: { r: 160, g: 110, b: 60 } },
          })
            .png()
            .toBuffer(),
          gravity: 'centre',
        },
      ])
      .png()
      .toBuffer();

    const out = await processImageDerivatives(paddedPng, {
      square: true,
      trim: true,
      fillRatio: 0.86,
      background: '#FFFFFF',
    });
    expect(out.derivatives.map((d) => `${d.actualWidth}x${d.actualHeight}`)).toEqual(['480x480', '960x960']);
    const meta480 = await sharp(out.derivatives[0].webpBuffer).metadata();
    expect(meta480.format).toBe('webp');
    expect(meta480.hasAlpha).toBe(false);
  });

  it('renders XML-escaped bottle and discovery bundle SVGs cleanly', async () => {
    const svg = buildHouseBottleSvg({
      productKey: 'stock-mh0332',
      barcode: 'MH0332',
      audience: 'women',
      sourceTitle: 'VIKTOR & ROLF FLOWER BOMB',
    });
    expect(svg).toContain('VIKTOR &amp; ROLF FLOWER BOMB');
    const bundleSvg = buildHouseBundleSvg({ productKey: 'stock-mh0197', barcode: 'MH0197' });
    expect(bundleSvg).toContain('6 DISCOVERY VARIETY');
    const out = await processImageDerivatives(Buffer.from(bundleSvg), { square: true, background: ATELIER_GROUND });
    expect(out.derivatives[0].actualWidth).toBe(480);
  });

  it('generates idempotent unverified product_images staging SQL with quote escaping', () => {
    const sql = buildProductImagesSql(
      [
        {
          productKey: 'stock-mh0243',
          sourceTitle: "TERRE D'HERMES",
          altText: "Terre d'Hermes perfume bottle",
          sourceLabel: 'belvish',
          derivatives: [
            { storagePath: 'perfumes/stock-mh0243-480.webp' },
            { storagePath: 'perfumes/stock-mh0243-960.webp' },
          ],
        },
      ],
      { publicBaseUrl: 'https://demo.supabase.co/' },
    );
    expect(sql).toContain('verification_status, source');
    expect(sql).toContain("'unverified'");
    expect(sql).toContain("'Terre d''Hermes perfume bottle'");
    expect(sql).toContain('https://demo.supabase.co/storage/v1/object/public/product-images/perfumes/stock-mh0243-960.webp');
    expect(sql).toContain('on conflict (product_id, sort_order) do nothing;');
  });
});
