#!/usr/bin/env node
/**
 * Prepare responsive product photography derivatives (480w and 960w WebP)
 * from raw source photos, emit a manifest JSON + optional idempotent
 * `public.product_images` staging SQL, and optionally upload derivatives to
 * Supabase Storage bucket `product-images`.
 *
 * Usage:
 *   node scripts/derive-product-images.mjs
 *   node scripts/derive-product-images.mjs --in=scrollcraft/lab/raw-site-images --out=scrollcraft/lab/product-images --square
 *   node scripts/derive-product-images.mjs --in=... --out=... --square --sql-out=supabase/staging/stock-images-2026-11-28.sql
 *   node scripts/derive-product-images.mjs --upload
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const SUPPORTED_EXT = new Set(['.png', '.jpg', '.jpeg', '.webp', '.avif', '.tiff']);
export const WIDTHS = [480, 960];
export const ATELIER_GROUND = '#FAF8F4';

export function toSlug(filename) {
  return path
    .basename(filename, path.extname(filename))
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

function rgbToHex(r, g, b) {
  const toHex = (n) => Math.max(0, Math.min(255, Math.round(n))).toString(16).padStart(2, '0');
  return `#${toHex(r)}${toHex(g)}${toHex(b)}`;
}

function loadEnv() {
  const env = { ...process.env };
  for (const file of ['.env', '.env.local']) {
    const p = path.join(ROOT, file);
    if (!fs.existsSync(p)) continue;
    for (const line of fs.readFileSync(p, 'utf8').split(/\r?\n/)) {
      const m = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
      if (m && !line.trim().startsWith('#') && !(m[1] in env)) {
        env[m[1]] = m[2].replace(/^["']|["']$/g, '');
      }
    }
  }
  return env;
}

/**
 * Derive 480w and 960w WebP buffers from an image file path or raw Buffer.
 * When `square` is true, images are trimmed (when `trim` is set) and centered
 * with breathing room onto a uniform square canvas without cropping.
 */
export async function processImageDerivatives(
  input,
  { square = false, background = ATELIER_GROUND, trim = false, fillRatio = 0.86, widths = WIDTHS } = {},
) {
  const image = sharp(input);
  const meta = await image.metadata();
  if (!meta.width || !meta.height) {
    throw new Error('Invalid image: missing pixel dimensions');
  }
  const stats = await image.clone().resize(32, 32, { fit: 'inside' }).stats();
  const dominantHex = rgbToHex(stats.channels[0].mean, stats.channels[1].mean, stats.channels[2].mean);

  let prepared = image.clone().rotate();
  if (square && trim) {
    try {
      const flattenedBuf = await prepared.clone().flatten({ background }).png().toBuffer();
      const trimmedBuf = await sharp(flattenedBuf).trim({ threshold: 12 }).toBuffer();
      const tMeta = await sharp(trimmedBuf).metadata();
      if (tMeta.width && tMeta.height && tMeta.width >= 48 && tMeta.height >= 48) {
        prepared = sharp(trimmedBuf);
      }
    } catch {
      // Fall back to untrimmed flattened image if uniform background trim fails
    }
  }

  const derivatives = [];
  for (const targetWidth of widths) {
    const outWidth = !square && meta.width < targetWidth ? meta.width : targetWidth;
    let pipeline = prepared.clone();
    if (square) {
      const innerSize = trim ? Math.max(32, Math.round(outWidth * fillRatio)) : outWidth;
      const resizedInner = await pipeline
        .flatten({ background })
        .resize({ width: innerSize, height: innerSize, fit: 'inside', withoutEnlargement: false })
        .toBuffer();
      pipeline = sharp({
        create: { width: outWidth, height: outWidth, channels: 3, background },
      }).composite([{ input: resizedInner, gravity: 'centre' }]);
    } else {
      pipeline = pipeline.resize({ width: outWidth, withoutEnlargement: true });
    }
    const webpBuffer = await pipeline.webp({ quality: 84, effort: 5 }).toBuffer();
    const outMeta = await sharp(webpBuffer).metadata();
    derivatives.push({
      width: targetWidth,
      actualWidth: outMeta.width ?? outWidth,
      actualHeight: outMeta.height ?? outWidth,
      bytes: webpBuffer.byteLength,
      webpBuffer,
    });
  }

  return {
    sourceDimensions: `${meta.width}x${meta.height}`,
    format: meta.format ?? 'unknown',
    dominantHex,
    derivatives,
  };
}

const sqlStr = (v) => (v === null || v === undefined ? 'null' : `'${String(v).replace(/'/g, "''")}'`);

/**
 * Build idempotent staging SQL inserting `unverified` rows into `public.product_images`.
 * Sort order 1 = 480w derivative, 2 = 960w derivative (matches `toProduct()` pairing in src/data/catalogue.ts).
 */
export function buildProductImagesSql(entries, { sourceLabel = 'makemyperfumestore.com', publicBaseUrl = '' } = {}) {
  const cleanBase = publicBaseUrl ? publicBaseUrl.replace(/\/+$/, '') : '';
  const values = [];
  for (const item of entries) {
    const productKey = item.productKey || item.slug;
    const altText = item.altText || item.sourceTitle || productKey;
    item.derivatives.forEach((d, idx) => {
      const urlVal = d.publicUrl || (cleanBase ? `${cleanBase}/storage/v1/object/public/product-images/${d.storagePath}` : null);
      values.push(
        `  (${sqlStr(productKey)}, ${sqlStr(d.storagePath)}, ${sqlStr(urlVal)}, ${sqlStr(altText)}, ${idx + 1}, ${sqlStr(item.sourceLabel || sourceLabel)})`,
      );
    });
  }
  return `-- GENERATED by scripts/derive-product-images.mjs. Do not edit by hand.
-- Inserts unverified product_images rows for staged products (sort_order 1 = 480w, 2 = 960w).
-- Requires uploaded WebP files in Supabase Storage bucket 'product-images'.
begin;

${values.length === 0 ? '-- No derivative entries to stage.\n' : `insert into public.product_images (product_id, storage_path, url, alt_text, sort_order, verification_status, source)
select p.id, v.storage_path, v.url, v.alt_text, v.sort_order, 'unverified', v.source
from (values
${values.join(',\n')}
) as v(product_key, storage_path, url, alt_text, sort_order, source)
join public.products p on p.product_key = v.product_key
on conflict (product_id, sort_order) do nothing;
`}
commit;
`;
}

async function uploadFile(url, serviceKey, objectPath, buffer) {
  const target = `${url.replace(/\/+$/, '')}/storage/v1/object/product-images/${objectPath}`;
  const res = await fetch(target, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${serviceKey}`,
      apikey: serviceKey,
      'Content-Type': 'image/webp',
      'x-upsert': 'true',
      'Cache-Control': 'public, max-age=31536000, immutable',
    },
    body: buffer,
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    throw new Error(`Upload failed for ${objectPath}: HTTP ${res.status} ${errText}`);
  }
  return `${url.replace(/\/+$/, '')}/storage/v1/object/public/product-images/${objectPath}`;
}

async function main() {
  const args = process.argv.slice(2);
  if (args.includes('--help') || args.includes('-h')) {
    console.log(`Make My Perfume — Product Image Preparation Pipeline

Options:
  --in=<dir>               Input directory of raw images (default: assets/raw-products)
  --out=<dir>              Output directory for WebP derivatives (default: scrollcraft/lab/product-images)
  --square                 Pad/contain images onto uniform 480x480 & 960x960 squares (Atelier #FAF8F4 ground)
  --bg=<hex>               Background color for --square padding (default: #FAF8F4)
  --meta=<json>            Optional JSON map of slug -> { productKey, sourceTitle, altText, sourceLabel }
  --sql-out=<path>         Optional output SQL path staging public.product_images rows (unverified)
  --public-base-url=<url>  Optional Supabase project URL to precompute storage public URLs in SQL
  --upload                 Upload generated files to Supabase Storage bucket 'product-images'
  --help, -h               Show this message
`);
    process.exit(0);
  }

  const getArg = (prefix, fallback) => {
    const found = args.find((a) => a.startsWith(prefix));
    return found ? found.slice(prefix.length) : fallback;
  };

  const INPUT_DIR = path.resolve(ROOT, getArg('--in=', 'assets/raw-products'));
  const OUTPUT_DIR = path.resolve(ROOT, getArg('--out=', 'scrollcraft/lab/product-images'));
  const SHOULD_SQUARE = args.includes('--square');
  const BG_COLOR = getArg('--bg=', ATELIER_GROUND);
  const META_PATH = getArg('--meta=', '');
  const SQL_OUT = getArg('--sql-out=', '');
  const PUBLIC_BASE = getArg('--public-base-url=', '');
  const SHOULD_UPLOAD = args.includes('--upload');

  if (!fs.existsSync(INPUT_DIR)) {
    console.log(`Input directory does not exist yet: ${path.relative(ROOT, INPUT_DIR)}`);
    process.exit(0);
  }

  const files = fs
    .readdirSync(INPUT_DIR, { withFileTypes: true })
    .filter((entry) => entry.isFile() && SUPPORTED_EXT.has(path.extname(entry.name).toLowerCase()))
    .map((entry) => entry.name)
    .sort();

  if (files.length === 0) {
    console.log(`No supported image files found in ${path.relative(ROOT, INPUT_DIR)}.`);
    process.exit(0);
  }

  const metaMap = META_PATH && fs.existsSync(path.resolve(ROOT, META_PATH))
    ? JSON.parse(fs.readFileSync(path.resolve(ROOT, META_PATH), 'utf8'))
    : {};

  let env = null;
  if (SHOULD_UPLOAD) {
    env = loadEnv();
    if (!env.SUPABASE_PROJECT_URL || !env.SUPABASE_SERVICE_ROLE_KEY) {
      throw new Error('Cannot --upload: SUPABASE_PROJECT_URL and SUPABASE_SERVICE_ROLE_KEY must be set in .env or .env.local.');
    }
  }

  fs.mkdirSync(OUTPUT_DIR, { recursive: true });
  const manifest = [];

  for (const file of files) {
    const srcPath = path.join(INPUT_DIR, file);
    const slug = toSlug(file);
    if (!slug) {
      console.warn(`Skipping file with empty slug: ${file}`);
      continue;
    }
    const extra = metaMap[slug] || {};
    const processed = await processImageDerivatives(srcPath, { square: SHOULD_SQUARE, background: BG_COLOR });

    const derivatives = [];
    for (const d of processed.derivatives) {
      const outName = `${slug}-${d.width}.webp`;
      const outPath = path.join(OUTPUT_DIR, outName);
      fs.writeFileSync(outPath, d.webpBuffer);

      let publicUrl = null;
      if (SHOULD_UPLOAD && env) {
        publicUrl = await uploadFile(env.SUPABASE_PROJECT_URL, env.SUPABASE_SERVICE_ROLE_KEY, `perfumes/${outName}`, d.webpBuffer);
      }

      derivatives.push({
        width: d.width,
        actualWidth: d.actualWidth,
        actualHeight: d.actualHeight,
        bytes: d.bytes,
        file: path.relative(ROOT, outPath).replace(/\\/g, '/'),
        storagePath: `perfumes/${outName}`,
        ...(publicUrl ? { publicUrl } : {}),
      });
    }

    manifest.push({
      slug,
      productKey: extra.productKey || slug,
      sourceTitle: extra.sourceTitle || slug,
      altText: extra.altText || extra.sourceTitle || slug,
      sourceLabel: extra.sourceLabel || 'local-upload',
      source: file,
      sourceDimensions: processed.sourceDimensions,
      dominantHex: processed.dominantHex,
      derivatives,
    });
    console.log(`Processed ${file} -> ${slug} (${derivatives.map((d) => `${d.width}w:${Math.round(d.bytes / 1024)}KB`).join(', ')})`);
  }

  const manifestPath = path.join(OUTPUT_DIR, 'manifest.json');
  fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));
  console.log(`Wrote manifest: ${path.relative(ROOT, manifestPath).replace(/\\/g, '/')}`);

  if (SQL_OUT) {
    const sqlAbs = path.resolve(ROOT, SQL_OUT);
    fs.mkdirSync(path.dirname(sqlAbs), { recursive: true });
    fs.writeFileSync(sqlAbs, buildProductImagesSql(manifest, { publicBaseUrl: env?.SUPABASE_PROJECT_URL || PUBLIC_BASE }));
    console.log(`Wrote SQL: ${path.relative(ROOT, sqlAbs).replace(/\\/g, '/')}`);
  }
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main().catch((err) => {
    console.error(err instanceof Error ? err.message : String(err));
    process.exit(1);
  });
}
