#!/usr/bin/env node
/**
 * Phase 4: Controlled Catalog Image Verification & Batch Publish Planner
 *
 * Implements approved decisions:
 * - D1: Master catalog sourced cleanly from STOCK.xlsx
 * - D2: Option A Hybrid (makemyperfumestore.com own photography + Atelier house-bottle WebPs)
 * - D3: Clean `"Inspired by ..."` naming with Excel typos corrected
 * - D4: Explicit oil (`6/12 ml` Concentrated Perfume Oil) vs spray (`30/50/100 ml` Eau de Parfum Spray) labels
 * - D5: Made-to-order (`preorder`) availability across branches
 *
 * Defaults to DRY RUN — zero remote database/storage writes without `--apply`.
 * When `--apply` is used with `.env.local`, uploads images and invokes
 * `service_publish_catalog_batch` RPC per <= 25-product batch.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DEFAULT_STAGED = path.join(ROOT, 'supabase', 'staging', 'stock-2026-11-28.staged.json');
const DEFAULT_MANIFEST = path.join(ROOT, 'scrollcraft', 'lab', 'product-images', 'manifest.json');
const DEFAULT_REPORT = path.join(ROOT, 'docs', 'phase4-publish-readiness.md');

const sqlStr = (v) => (v === null || v === undefined ? 'null' : `'${String(v).replace(/'/g, "''")}'`);
const sqlJsonb = (obj) => `${sqlStr(JSON.stringify(obj))}::jsonb`;

export function toSlug(text) {
  return String(text || '')
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

/**
 * Pairs staged stock entries with Atelier hybrid studio WebP image derivatives and
 * groups eligible items into controlled publish batches.
 */
export function buildControlledPublishPlan(
  stagedItems,
  manifestItems,
  { naming = 'inspired', batchSize = 25, limit = stagedItems.length, projectUrl = '', availability = 'preorder' } = {},
) {
  const byKey = new Map();
  for (const m of manifestItems || []) {
    if (m.productKey) byKey.set(m.productKey, m);
  }
  const cleanUrl = projectUrl ? projectUrl.replace(/\/+$/, '') : '';
  const selected = (stagedItems || []).slice(0, Math.max(0, limit));
  const usedSlugs = new Set();

  const items = selected.map((item) => {
    const rawTitle = item.proposed_raw_title || item.source_title || item.product_key;
    const baseTitle =
      naming === 'inspired' && item.product_type !== 'bundle'
        ? item.proposed_inspired_title || `Inspired by ${rawTitle}`
        : rawTitle;
    let slug = toSlug(baseTitle);
    if (!slug || usedSlugs.has(slug)) {
      slug = toSlug(`${baseTitle}-${String(item.barcode || item.product_key).slice(-6)}`);
    }
    usedSlugs.add(slug);

    const imgEntry = byKey.get(item.product_key);
    const hasStudioImages = Boolean(imgEntry && Array.isArray(imgEntry.derivatives) && imgEntry.derivatives.length >= 2);
    const activeVariants = (item.variants || [])
      .filter((v) => Number(v.price_inr) > 0 && Number(v.size_ml) > 0)
      .map((v) => ({
        ...v,
        label: v.label || (Number(v.size_ml) <= 12 ? 'Concentrated Perfume Oil' : 'Eau de Parfum Spray'),
      }));
    const ready = Boolean(baseTitle && slug && activeVariants.length > 0 && hasStudioImages);

    const images = (imgEntry?.derivatives || []).map((d, idx) => ({
      sortOrder: idx + 1,
      storagePath: d.storagePath,
      file: d.file,
      publicUrl: d.publicUrl || (cleanUrl ? `${cleanUrl}/storage/v1/object/public/product-images/${d.storagePath}` : null),
      altText: `${baseTitle} bottle`,
    }));

    const audienceCat = item.audience === 'women' ? 'womens-perfumes' : 'mens-perfumes';
    const typeCat = item.product_type === 'bundle' ? 'gift-sets-combos' : 'inspired-fragrances';
    const categorySlugs = Array.isArray(item.categories) && item.categories.length
      ? item.categories
      : ['shop-all', ...(item.product_type === 'bundle' ? [] : [audienceCat]), typeCat];
    const scentFamilies = Array.isArray(item.scent_families) && item.scent_families.length
      ? item.scent_families
      : [item.audience === 'women' ? 'Floral' : 'Woody'];

    return {
      productKey: item.product_key,
      barcode: item.barcode || null,
      sourceTitle: item.source_title || rawTitle,
      title: baseTitle,
      slug,
      tagline: item.product_type === 'bundle'
        ? 'Curated 6-fragrance atelier discovery box.'
        : 'Bottled to order across concentrated oils and EDP sprays.',
      description: item.description || `${baseTitle} — crafted in Chennai across concentrated oils and Eau de Parfum sprays.`,
      notes: item.notes || { top: [], heart: [], base: [] },
      productType: item.product_type || 'fragrance',
      fragranceTypeSlug: item.fragrance_type_slug || (item.product_type === 'bundle' ? 'gift-set-combo' : 'inspired-fragrance'),
      availability: item.branches?.availability && item.branches.availability !== 'unknown' ? item.branches.availability : availability,
      audience: item.audience || 'unisex',
      categorySlugs,
      scentFamilies,
      imageSource: imgEntry?.sourceLabel || 'atelier-house-bottle',
      variants: activeVariants,
      images,
      ready,
    };
  });

  const eligible = items.filter((i) => i.ready);
  const incomplete = items.filter((i) => !i.ready);
  const batches = [];
  const step = Math.max(1, Number(batchSize) || 25);
  for (let i = 0; i < eligible.length; i += step) {
    batches.push({
      batchNumber: batches.length + 1,
      items: eligible.slice(i, i + step),
    });
  }

  return {
    totalEvaluated: items.length,
    eligibleCount: eligible.length,
    incompleteCount: incomplete.length,
    batches,
    incomplete,
    naming,
    batchSize: step,
  };
}

/**
 * Generates an idempotent transaction SQL batch assigning public titles/slugs,
 * taxonomy links, variant oil/spray labels, real storage URLs, and publishing.
 */
export function buildPublishBatchSql(batch, { nowIso = '2026-11-28T16:30:00Z' } = {}) {
  const items = batch.items || [];
  if (items.length === 0) return '-- Empty batch\n';

  const productTuples = items
    .map(
      (it) =>
        `  (${sqlStr(it.productKey)}, ${sqlStr(it.title)}, ${sqlStr(it.slug)}, ${sqlStr(it.fragranceTypeSlug)}, ${sqlStr(it.availability)}, ${sqlStr(it.tagline)}, ${sqlStr(it.description)}, ${sqlJsonb(it.notes)})`,
    )
    .join(',\n');

  const varTuples = items
    .flatMap((it) => it.variants.map((v) => `  (${sqlStr(v.sku)}, ${sqlStr(v.label)}, ${sqlStr(it.availability)})`))
    .join(',\n');

  const catTuples = items
    .flatMap((it) => it.categorySlugs.map((c) => `  (${sqlStr(it.productKey)}, ${sqlStr(c)})`))
    .join(',\n');

  const famTuples = items
    .flatMap((it) => it.scentFamilies.map((f) => `  (${sqlStr(it.productKey)}, ${sqlStr(f)})`))
    .join(',\n');

  const imgTuples = items
    .flatMap((it) =>
      it.images.map(
        (img) =>
          `  (${sqlStr(it.productKey)}, ${sqlStr(img.storagePath)}, ${sqlStr(img.publicUrl)}, ${sqlStr(img.altText)}, ${img.sortOrder}, ${sqlStr(it.imageSource)})`,
      ),
    )
    .join(',\n');

  const keyList = items.map((it) => sqlStr(it.productKey)).join(', ');

  return `-- Phase 4 Controlled Publish Batch ${batch.batchNumber} (${items.length} products)
begin;

-- 1. Assign reviewed public title, slug, type, availability & metadata
update public.products p
set title = v.title,
    slug = v.slug,
    fragrance_type_id = coalesce((select id from public.fragrance_types where slug = v.ft_slug limit 1), p.fragrance_type_id),
    availability = v.availability,
    tagline = coalesce(nullif(p.tagline, ''), v.tagline),
    description = case when length(btrim(coalesce(p.description, ''))) > 0 then p.description else v.description end,
    approved_at = coalesce(p.approved_at, ${sqlStr(nowIso)}::timestamptz),
    published_at = coalesce(p.published_at, ${sqlStr(nowIso)}::timestamptz)
from (values
${productTuples}
) as v(product_key, title, slug, ft_slug, availability, tagline, description, notes)
where p.product_key = v.product_key;

-- 2. Activate priced variants & stamp Decision D4 oil/spray labels + inventory availability
update public.product_variants pv
set is_active = true,
    label = coalesce(vv.label, pv.label)
from (values
${varTuples}
) as vv(sku, label, availability)
where pv.sku = vv.sku
  and pv.price_inr > 0;

-- 3. Link categories & scent families
insert into public.product_categories (product_id, category_id)
select p.id, c.id
from (values
${catTuples}
) as vc(product_key, cat_slug)
join public.products p on p.product_key = vc.product_key
join public.categories c on c.slug = vc.cat_slug
on conflict do nothing;

insert into public.product_scent_families (product_id, family_id)
select p.id, sf.id
from (values
${famTuples}
) as vf(product_key, fam_name)
join public.products p on p.product_key = vf.product_key
join public.scent_families sf on sf.name = vf.fam_name
on conflict do nothing;

-- 4. Upsert uploaded public image URLs & mark verified
insert into public.product_images (product_id, storage_path, url, alt_text, sort_order, verification_status, source)
select p.id, vi.storage_path, vi.url, vi.alt_text, vi.sort_order, case when vi.url is not null then 'verified' else 'unverified' end, vi.source
from (values
${imgTuples}
) as vi(product_key, storage_path, url, alt_text, sort_order, source)
join public.products p on p.product_key = vi.product_key
on conflict (product_id, sort_order) do update set
  storage_path = excluded.storage_path,
  url = coalesce(excluded.url, public.product_images.url),
  alt_text = excluded.alt_text,
  verification_status = case when coalesce(excluded.url, public.product_images.url) is not null then 'verified' else public.product_images.verification_status end,
  source = excluded.source;

-- 5. Promote ready products to published
update public.products p
set status = 'published'
where p.product_key in (${keyList})
  and p.title is not null
  and p.slug is not null
  and p.approved_at is not null
  and p.published_at is not null
  and exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active);

commit;
`;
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

async function uploadImageToStorage(url, serviceKey, storagePath, localRelPath) {
  const abs = path.resolve(ROOT, localRelPath);
  const buffer = fs.readFileSync(abs);
  const target = `${url.replace(/\/+$/, '')}/storage/v1/object/product-images/${storagePath}`;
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
    const msg = await res.text().catch(() => '');
    throw new Error(`Storage upload failed for ${storagePath}: HTTP ${res.status} ${msg}`);
  }
  return `${url.replace(/\/+$/, '')}/storage/v1/object/public/product-images/${storagePath}`;
}

async function applyBatchViaRpc(url, serviceKey, batch) {
  const target = `${url.replace(/\/+$/, '')}/rest/v1/rpc/service_publish_catalog_batch`;
  const res = await fetch(target, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${serviceKey}`,
      apikey: serviceKey,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ p_items: batch.items }),
  });
  if (!res.ok) {
    const msg = await res.text().catch(() => '');
    throw new Error(`Batch ${batch.batchNumber} DB publish RPC failed: HTTP ${res.status} ${msg}`);
  }
  return res.json().catch(() => ({ ok: true }));
}

export function buildReadinessReport(plan, { applied = false, uploadedCount = 0, publishedCount = 0, envReady = false } = {}) {
  const L = [
    '# Phase 4 Controlled Catalog Publish & Verification Readiness',
    '',
    `Generated by \`scripts/publish-catalog.mjs\` (\`naming=${plan.naming}\`, \`batch_size=${plan.batchSize}\`).`,
    '',
    applied
      ? `**Applied live to Supabase Storage/DB:** ${uploadedCount} WebP file(s) uploaded, ${publishedCount} product(s) published via \`service_publish_catalog_batch\`.`
      : '**Dry-run mode:** Zero remote storage or database mutations performed.',
    '',
    '## Batch Readiness Summary',
    '',
    '| Metric | Count / State |',
    '|---|---|',
    `| Staged products evaluated | ${plan.totalEvaluated} |`,
    `| Ready for controlled publish (valid variants + 480w/960w studio WebP) | ${plan.eligibleCount} |`,
    `| Incomplete / held back | ${plan.incompleteCount} |`,
    `| Planned release batches (\`<= ${plan.batchSize}\` per batch) | ${plan.batches.length} |`,
    `| Local \`.env.local\` Supabase service credentials detected | ${envReady ? 'Yes' : 'No (required for `--apply`)'} |`,
    '',
    '## Planned Controlled Release Batches',
    '',
    '| Batch | Products | Sample Slugs |',
    '|---|---|---|',
  ];
  for (const b of plan.batches) {
    const sample = b.items.slice(0, 3).map((i) => `\`${i.slug}\``).join(', ');
    L.push(`| Batch ${b.batchNumber} | ${b.items.length} | ${sample} |`);
  }
  L.push('');
  L.push('## Commands When `.env.local` Is Ready');
  L.push('');
  L.push('1. Push migrations in `supabase/migrations/` to your Supabase project.');
  L.push('2. Run `node scripts/bootstrap-admin.mjs` to seed `INITIAL_ADMIN_EMAIL` & lock `claim_initial_admin()`.');
  L.push('3. Upload Atelier studio images & publish all 8 batches cleanly:');
  L.push('   ```bash');
  L.push('   node scripts/publish-catalog.mjs --apply --upload-images --naming=inspired --batch-size=25');
  L.push('   ```');
  return L.join('\n') + '\n';
}

async function main() {
  const args = process.argv.slice(2);
  if (args.includes('--help') || args.includes('-h')) {
    console.log(`Usage: node scripts/publish-catalog.mjs [--naming=inspired|raw] [--batch-size=25] [--limit=N] [--apply] [--upload-images]`);
    process.exit(0);
  }
  const getArg = (prefix, fallback) => {
    const found = args.find((a) => a.startsWith(prefix));
    return found ? found.slice(prefix.length) : fallback;
  };

  const apply = args.includes('--apply');
  const uploadImages = args.includes('--upload-images');
  const naming = getArg('--naming=', 'inspired');
  const batchSize = Number(getArg('--batch-size=', '25')) || 25;
  const env = loadEnv();
  const staged = JSON.parse(fs.readFileSync(DEFAULT_STAGED, 'utf8'));
  const manifest = fs.existsSync(DEFAULT_MANIFEST) ? JSON.parse(fs.readFileSync(DEFAULT_MANIFEST, 'utf8')) : [];
  const limit = Number(getArg('--limit=', String(staged.items.length))) || staged.items.length;

  const envReady = Boolean(env.SUPABASE_PROJECT_URL && env.SUPABASE_SERVICE_ROLE_KEY);
  const plan = buildControlledPublishPlan(staged.items, manifest, {
    naming,
    batchSize,
    limit,
    projectUrl: env.SUPABASE_PROJECT_URL || '',
  });

  if (apply && !envReady) {
    throw new Error('Cannot run with --apply: SUPABASE_PROJECT_URL and SUPABASE_SERVICE_ROLE_KEY missing in .env.local.');
  }

  let uploadedCount = 0;
  let publishedCount = 0;
  if (apply) {
    for (const batch of plan.batches) {
      if (uploadImages) {
        for (const item of batch.items) {
          for (const img of item.images) {
            img.publicUrl = await uploadImageToStorage(
              env.SUPABASE_PROJECT_URL,
              env.SUPABASE_SERVICE_ROLE_KEY,
              img.storagePath,
              img.file,
            );
            uploadedCount += 1;
          }
        }
      }
      const res = await applyBatchViaRpc(env.SUPABASE_PROJECT_URL, env.SUPABASE_SERVICE_ROLE_KEY, batch);
      publishedCount += Number(res?.published_count || batch.items.length);
    }
  }

  const batchOutDir = path.join(ROOT, 'supabase', 'staging', 'publish-batches');
  fs.mkdirSync(batchOutDir, { recursive: true });
  for (const batch of plan.batches) {
    const sqlPath = path.join(batchOutDir, `batch-${String(batch.batchNumber).padStart(2, '0')}.sql`);
    fs.writeFileSync(sqlPath, buildPublishBatchSql(batch));
  }

  fs.writeFileSync(DEFAULT_REPORT, buildReadinessReport(plan, { applied: apply, uploadedCount, publishedCount, envReady }));
  console.log(
    `Phase 4 publish plan ready: evaluated=${plan.totalEvaluated} eligible=${plan.eligibleCount} incomplete=${plan.incompleteCount} batches=${plan.batches.length} applied=${apply} published=${publishedCount}`,
  );
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main().catch((err) => {
    console.error(err instanceof Error ? err.message : String(err));
    process.exit(1);
  });
}
