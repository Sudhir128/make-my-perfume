#!/usr/bin/env node
/**
 * Decision D2 (Option A Hybrid) Studio House-Bottle Renderer
 *
 * Replaces external designer/competitor scraped bottle cutouts with Make My Perfume
 * house-bottle studio WebPs (480w and 960w) for unmatched SKUs, while preserving
 * authentic `makemyperfumestore.com` photography and the discovery bundle render.
 * Re-writes `scrollcraft/lab/product-images/manifest.json` and
 * `supabase/staging/stock-images-2026-11-28.sql`.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import { buildProductImagesSql } from './derive-product-images.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DEFAULT_STAGED = path.join(ROOT, 'supabase', 'staging', 'stock-2026-11-28.staged.json');
const DEFAULT_MANIFEST = path.join(ROOT, 'scrollcraft', 'lab', 'product-images', 'manifest.json');
const DEFAULT_OUT_DIR = path.join(ROOT, 'scrollcraft', 'lab', 'product-images');
const DEFAULT_SQL_OUT = path.join(ROOT, 'supabase', 'staging', 'stock-images-2026-11-28.sql');

const FAMILY_PALETTE = {
  Aquatic: { tint: '#2B5B73', juice: '#98C4D8', accent: '#C99A4B' },
  Woody: { tint: '#4E3622', juice: '#C49A6C', accent: '#D5A35D' },
  Warm: { tint: '#6E3B1E', juice: '#D9A05B', accent: '#D5A35D' },
  Floral: { tint: '#7B3F4C', juice: '#E5B9C0', accent: '#C99A4B' },
  Sweet: { tint: '#6E322C', juice: '#DFB09A', accent: '#D5A35D' },
  Fresh: { tint: '#385B45', juice: '#C5D8B9', accent: '#C99A4B' },
};

function escXml(v) {
  return String(v || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

/**
 * Generates an SVG composition of a luxury Make My Perfume house bottle with
 * bespoke cream apothecary label stamped with the fragrance profile title.
 */
export function buildHouseBottleSvg(title, family = 'Woody', audience = 'unisex') {
  const pal = FAMILY_PALETTE[family] || FAMILY_PALETTE.Woody;
  const cleanTitle = String(title || 'Signature Reserve').replace(/^Inspired by\s+/i, '').trim();
  const words = cleanTitle.split(/\s+/);
  let line1 = cleanTitle;
  let line2 = '';
  if (cleanTitle.length > 13 && words.length > 1) {
    const mid = Math.ceil(words.length / 2);
    line1 = words.slice(0, mid).join(' ');
    line2 = words.slice(mid).join(' ');
  }
  const maxLineLen = Math.max(line1.length, line2.length);
  const titleSize = maxLineLen > 19 ? 19 : maxLineLen > 15 ? 22 : maxLineLen > 12 ? 26 : (line2 ? 29 : 31);
  const audText = audience === 'women' ? 'FEMME · EXTRAIT' : audience === 'men' ? 'HOMME · EXTRAIT' : 'ATELIER · EXTRAIT';

  return `<svg xmlns="http://www.w3.org/2000/svg" width="960" height="960" viewBox="0 0 960 960">
  <defs>
    <radialGradient id="studioBg" cx="50%" cy="42%" r="60%">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="70%" stop-color="#FAF8F4"/>
      <stop offset="100%" stop-color="#EFEAE0"/>
    </radialGradient>
    <linearGradient id="capGold" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#8C672A"/>
      <stop offset="32%" stop-color="#E6C37E"/>
      <stop offset="52%" stop-color="#F6E2B3"/>
      <stop offset="75%" stop-color="#B98B3E"/>
      <stop offset="100%" stop-color="#6E4E1B"/>
    </linearGradient>
    <linearGradient id="glassBody" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.92"/>
      <stop offset="20%" stop-color="${pal.juice}" stop-opacity="0.72"/>
      <stop offset="82%" stop-color="${pal.tint}" stop-opacity="0.88"/>
      <stop offset="100%" stop-color="#14110E" stop-opacity="0.94"/>
    </linearGradient>
    <filter id="drop" x="-20%" y="-10%" width="140%" height="140%">
      <feDropShadow dx="0" dy="26" stdDeviation="20" flood-color="#14110E" flood-opacity="0.20"/>
    </filter>
  </defs>
  <rect width="960" height="960" fill="url(#studioBg)"/>
  <ellipse cx="480" cy="834" rx="210" ry="26" fill="#14110E" opacity="0.16"/>
  <g filter="url(#drop)">
    <rect x="412" y="136" width="136" height="122" rx="14" fill="url(#capGold)"/>
    <rect x="412" y="238" width="136" height="16" fill="#6E4E1B" opacity="0.45"/>
    <rect x="444" y="256" width="72" height="44" rx="6" fill="url(#capGold)"/>
    <path d="M312 316 Q480 288 648 316 L668 356 L668 784 Q668 824 624 824 L336 824 Q292 824 292 784 L292 356 Z" fill="url(#glassBody)" stroke="#14110E" stroke-opacity="0.28" stroke-width="3"/>
    <rect x="314" y="348" width="22" height="442" rx="10" fill="#FFFFFF" opacity="0.28"/>
    <rect x="628" y="352" width="14" height="432" rx="7" fill="#FFFFFF" opacity="0.16"/>
    <rect x="306" y="772" width="348" height="38" rx="10" fill="#FFFFFF" opacity="0.24"/>
  </g>
  <rect x="334" y="422" width="292" height="300" rx="8" fill="#FAF8F4" stroke="${pal.accent}" stroke-width="2.5"/>
  <rect x="344" y="432" width="272" height="280" rx="5" fill="none" stroke="#14110E" stroke-opacity="0.18" stroke-width="1"/>
  <text x="480" y="472" text-anchor="middle" font-family="Georgia,serif" font-size="18" letter-spacing="5" fill="#7A5A22">MAKE MY PERFUME</text>
  <line x1="406" y1="488" x2="554" y2="488" stroke="${pal.accent}" stroke-width="1.2"/>
  <text x="480" y="514" text-anchor="middle" font-family="Arial,sans-serif" font-size="13" letter-spacing="3.5" fill="#5E554B">INSPIRED BY</text>
  <text x="480" y="${line2 ? '556' : '572'}" text-anchor="middle" font-family="Georgia,serif" font-size="${titleSize}" font-weight="600" fill="#14110E">${escXml(line1)}</text>
  ${line2 ? `<text x="480" y="594" text-anchor="middle" font-family="Georgia,serif" font-size="${titleSize}" font-weight="600" fill="#14110E">${escXml(line2)}</text>` : ''}
  <line x1="418" y1="636" x2="542" y2="636" stroke="#14110E" stroke-opacity="0.2" stroke-width="1"/>
  <text x="480" y="666" text-anchor="middle" font-family="Arial,sans-serif" font-size="13" letter-spacing="2.8" fill="#7A5A22">${escXml(audText)}</text>
  <text x="480" y="694" text-anchor="middle" font-family="Georgia,serif" font-style="italic" font-size="15" fill="#5E554B">Mylapore · T. Nagar · Chennai</text>
</svg>`;
}

export async function renderHouseBottlesHybrid({
  stagedPath = DEFAULT_STAGED,
  manifestPath = DEFAULT_MANIFEST,
  outDir = DEFAULT_OUT_DIR,
  sqlOutPath = DEFAULT_SQL_OUT,
} = {}) {
  const staged = JSON.parse(fs.readFileSync(stagedPath, 'utf8'));
  const manifest = fs.existsSync(manifestPath) ? JSON.parse(fs.readFileSync(manifestPath, 'utf8')) : [];
  const manifestByKey = new Map(manifest.map((m) => [m.productKey, m]));

  let keptOwnBrand = 0;
  let renderedHouse = 0;
  const nextManifest = [];

  for (const item of staged.items || []) {
    const existing = manifestByKey.get(item.product_key);
    const keepOriginal =
      existing &&
      (existing.sourceLabel === 'makemyperfumestore.com' ||
        existing.sourceLabel === 'make-my-perfume-bundle' ||
        item.product_type === 'bundle');

    if (keepOriginal && existing) {
      keptOwnBrand += 1;
      nextManifest.push(existing);
      continue;
    }

    const slug = existing?.slug || item.product_key;
    const title = item.proposed_inspired_title || item.proposed_raw_title || item.source_title || item.product_key;
    const family = (item.scent_families && item.scent_families[0]) || 'Woody';
    const svg = buildHouseBottleSvg(title, family, item.audience || 'unisex');
    const baseBuffer = Buffer.from(svg, 'utf8');

    const derivatives = [];
    for (const width of [480, 960]) {
      const fileName = `${slug}-${width}.webp`;
      const absOut = path.join(outDir, fileName);
      const webpBuffer = await sharp(baseBuffer)
        .resize(width, width)
        .webp({ quality: 88, effort: 5 })
        .toBuffer();
      fs.writeFileSync(absOut, webpBuffer);
      derivatives.push({
        width,
        actualWidth: width,
        actualHeight: width,
        bytes: webpBuffer.byteLength,
        file: path.relative(ROOT, absOut).replace(/\\/g, '/'),
        storagePath: `perfumes/${fileName}`,
      });
    }

    renderedHouse += 1;
    nextManifest.push({
      slug,
      productKey: item.product_key,
      barcode: item.barcode || null,
      sourceTitle: item.source_title,
      altText: `${title} bottle`,
      sourceLabel: 'atelier-house-bottle',
      sourceDimensions: '960x960',
      dominantHex: '#FAF8F4',
      derivatives,
    });
  }

  fs.mkdirSync(outDir, { recursive: true });
  fs.writeFileSync(manifestPath, JSON.stringify(nextManifest, null, 2));

  if (sqlOutPath) {
    fs.writeFileSync(
      sqlOutPath,
      buildProductImagesSql(nextManifest, { sourceLabel: 'atelier-hybrid' }),
    );
  }

  return { total: nextManifest.length, keptOwnBrand, renderedHouse };
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  renderHouseBottlesHybrid()
    .then((summary) => {
      console.log(
        `D2 Hybrid Studio Images Ready: total=${summary.total} own_brand=${summary.keptOwnBrand} atelier_house=${summary.renderedHouse}`,
      );
    })
    .catch((err) => {
      console.error(err instanceof Error ? err.message : String(err));
      process.exit(1);
    });
}
