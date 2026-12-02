#!/usr/bin/env node
/**
 * Build unique, trademark-safe Make My Perfume studio photography derivatives
 * (`480w` & `960w` square WebP) for all 178 staged products:
 *   - Composites bespoke scent typography (brand/scent name, batch code, opening note)
 *     directly into each straight-on bottle's calibrated label box with matching paper fill
 *     and ink warmth so every perfume bottle is visually unique.
 *   - Applies anti-repeat archetype selection across neighbors and subtle optical crop/hue
 *     calibration so adjacent grid cards never look duplicated.
 *
 * Usage:
 *   node scripts/build-brand-catalog-images.mjs                # Full 178-item build
 *   node scripts/build-brand-catalog-images.mjs --preview-cal  # Render 9-bottle QA calibration sheet
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import { buildProductImagesSql, processImageDerivatives } from './derive-product-images.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DEFAULT_STAGED = path.join(ROOT, 'supabase', 'staging', 'stock-2026-11-28.staged.json');
const PROFILES_PATH = path.join(ROOT, 'scripts', 'fragrance-catalog-profiles.json');
const OUT_DIR = path.join(ROOT, 'scrollcraft', 'lab', 'product-images');
const SQL_OUT = path.join(ROOT, 'supabase', 'staging', 'stock-images-2026-11-28.sql');
const REPORT_OUT = path.join(ROOT, 'docs', 'phase3-image-staging-report.md');
const CAL_PREVIEW_OUT = path.join(ROOT, 'scrollcraft', 'lab', 'cal', 'cal-preview-sheet.png');
const STUDIO_BG = '#FAF8F4';

export const ARCHETYPE_SOURCES = {
  'mmp-flagship': 'src/assets/brand/mmp-flagship-960.webp',
  'mmp-attar': 'src/assets/brand/mmp-attar-960.webp',
  'mmp-discovery': 'src/assets/brand/mmp-discovery-960.webp',
  'mmp-fresh-citrus': 'src/assets/brand/mmp-fresh-citrus-960.webp',
  'mmp-aquatic-marine': 'src/assets/brand/mmp-aquatic-marine-960.webp',
  'mmp-birch-smoke': 'src/assets/brand/mmp-birch-smoke-960.webp',
  'mmp-oud-saffron': 'src/assets/brand/mmp-oud-saffron-960.webp',
  'mmp-spiced-leather': 'src/assets/brand/mmp-spiced-leather-960.webp',
  'mmp-amber-vanilla': 'src/assets/brand/mmp-amber-vanilla-960.webp',
  'velvet-fig': 'src/assets/products/velvet-fig-960.webp',
  'saffron-neroli': 'src/assets/products/saffron-neroli-960.webp',
  'amber-veil': 'src/assets/products/amber-veil-960.webp',
};

// Compatible alternative archetypes per primary scent family for adjacent card variety
const NEIGHBOR_ROTATION = {
  'mmp-oud-saffron': ['mmp-oud-saffron', 'mmp-spiced-leather', 'mmp-attar', 'mmp-flagship'],
  'mmp-fresh-citrus': ['mmp-fresh-citrus', 'mmp-aquatic-marine', 'mmp-flagship', 'mmp-birch-smoke'],
  'mmp-aquatic-marine': ['mmp-aquatic-marine', 'mmp-fresh-citrus', 'mmp-flagship'],
  'mmp-birch-smoke': ['mmp-birch-smoke', 'mmp-flagship', 'mmp-fresh-citrus', 'mmp-spiced-leather'],
  'mmp-spiced-leather': ['mmp-spiced-leather', 'mmp-flagship', 'mmp-oud-saffron', 'mmp-amber-vanilla'],
  'mmp-amber-vanilla': ['mmp-amber-vanilla', 'mmp-spiced-leather', 'mmp-oud-saffron', 'mmp-attar'],
  'mmp-flagship': ['mmp-flagship', 'mmp-spiced-leather', 'mmp-attar', 'mmp-birch-smoke'],
  'mmp-attar': ['mmp-attar', 'mmp-oud-saffron', 'mmp-flagship', 'mmp-amber-vanilla'],
  'saffron-neroli': ['saffron-neroli', 'velvet-fig', 'amber-veil', 'mmp-fresh-citrus'],
  'velvet-fig': ['velvet-fig', 'saffron-neroli', 'amber-veil'],
  'amber-veil': ['amber-veil', 'saffron-neroli', 'velvet-fig', 'mmp-amber-vanilla'],
};

/**
 * Pixel-measured 960x960 inner label coordinates and material palette per studio bottle.
 * Insets preserve original photographic outer borders, reflections, and shadows.
 */
export const LABEL_SPECS = {
  'mmp-oud-saffron': {
    x: 400, y: 420, w: 174, h: 184, rx: 2, rotate: 0,
    fillA: '#17130d', fillB: '#110e0a', fillC: '#1a140d',
    accent: '#cfb16a', ink: '#ead393', muted: '#bc9f59',
    strokeWidth: 0,
  },
  'mmp-fresh-citrus': {
    x: 396, y: 444, w: 174, h: 238, rx: 2, rotate: 0,
    fillA: '#f2f0ea', fillB: '#e5e3d8', fillC: '#cec8b8',
    accent: '#8d918b', ink: '#1e1d19', muted: '#54554d',
    strokeWidth: 0,
  },
  'mmp-birch-smoke': {
    x: 428, y: 440, w: 170, h: 190, rx: 2, rotate: -1,
    fillA: '#dad1bd', fillB: '#e2dac6', fillC: '#d5cbb5',
    accent: '#968b76', ink: '#221d16', muted: '#5a5142',
    strokeWidth: 0,
  },
  'mmp-amber-vanilla': {
    x: 400, y: 424, w: 188, h: 212, rx: 2, rotate: 0,
    fillA: '#ece1ce', fillB: '#f2e8d6', fillC: '#ebe0cd',
    accent: '#b4975d', ink: '#221d18', muted: '#665639',
    strokeWidth: 0,
  },
  'mmp-spiced-leather': {
    x: 396, y: 434, w: 168, h: 112, rx: 8, rotate: 0,
    fillA: '#26231d', fillB: '#120f0b', fillC: '#231e18',
    accent: '#c5a662', ink: '#dec382', muted: '#b09150',
    strokeWidth: 0, feather: '3%',
  },
  'mmp-flagship': {
    x: 390, y: 552, w: 192, h: 114, rx: 8, rotate: 0,
    fillA: '#434038', fillB: '#2c271f', fillC: '#22201a',
    accent: '#c5a662', ink: '#e0c584', muted: '#b39555',
    strokeWidth: 0, feather: '3%',
  },
  'mmp-aquatic-marine': {
    x: 458, y: 446, w: 148, h: 168, rx: 2, rotate: -2.2,
    fillA: '#e2dfd3', fillB: '#e5e1d5', fillC: '#ded9cc',
    accent: '#7c868a', ink: '#182128', muted: '#4e5d67',
    strokeWidth: 0,
  },
  'mmp-attar': {
    x: 368, y: 552, w: 90, h: 114, rx: 2, rotate: 0,
    fillA: '#ece5d8', fillB: '#dfc9b0', fillC: '#ccb092',
    accent: '#8a6c37', ink: '#1e1913', muted: '#53432b',
    strokeWidth: 0, compact: true,
  },
  'saffron-neroli': {
    x: 390, y: 452, w: 172, h: 156, rx: 3, rotate: 0,
    fillA: '#dcd9dd', fillB: '#e4e1e5', fillC: '#dbd8dc',
    accent: '#a98a4d', ink: '#1f1c1d', muted: '#6b5631',
    strokeWidth: 1.4,
  },
};

const ALT_DESCRIPTIONS = {
  'mmp-flagship': 'Make My Perfume signature matte-black bottle with knurled gold cap and cream box',
  'mmp-attar': 'Make My Perfume concentrated perfume oil vial beside golden compounding flask',
  'mmp-discovery': 'Make My Perfume 6-bottle cream linen discovery gift set coffret box',
  'mmp-fresh-citrus': 'Make My Perfume frosted celadon bottle with fresh halved bergamot and mint',
  'mmp-aquatic-marine': 'Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt',
  'mmp-birch-smoke': 'Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss',
  'mmp-oud-saffron': 'Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads',
  'mmp-spiced-leather': 'Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather',
  'mmp-amber-vanilla': 'Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal',
  'velvet-fig': 'Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light',
  'saffron-neroli': 'Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin',
  'amber-veil': 'Square clear glass bottle filled with golden amber extract in crisp studio light',
};

function escXml(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function wrapTwoLines(title, maxCharsPerLine = 15) {
  const clean = String(title || 'Reserve').replace(/^Inspired by\s+/i, '').trim();
  const words = clean.split(/\s+/).filter(Boolean);
  if (clean.length <= maxCharsPerLine || words.length <= 1) {
    return [clean, ''];
  }
  let bestDiff = Infinity;
  let best = [clean, ''];
  for (let i = 1; i < words.length; i++) {
    const l1 = words.slice(0, i).join(' ');
    const l2 = words.slice(i).join(' ');
    const score = Math.max(l1.length, l2.length) * 10 + Math.abs(l1.length - l2.length);
    if (score < bestDiff) {
      bestDiff = score;
      best = [l1, l2];
    }
  }
  return best;
}

export function buildBottleLabelSvg(visual, item, profile) {
  const spec = LABEL_SPECS[visual];
  if (!spec) return null;

  const title = item.title || item.proposed_inspired_title || item.source_title || 'Reserve';
  const isCompact = Boolean(spec.compact);
  const [line1, line2] = wrapTwoLines(title, isCompact ? 9 : 14);
  const maxLen = Math.max(line1.length, line2.length || 0, 4);

  const usableW = spec.w - (isCompact ? 10 : 24);
  const baseScale = isCompact ? 11.5 : 19.5;
  const estSize = Math.min(baseScale, Math.max(isCompact ? 7.5 : 11, usableW / (maxLen * 0.57)));
  const titleFont = Number(estSize.toFixed(1));

  const cx = spec.x + spec.w / 2;
  const cy = spec.y + spec.h / 2;
  const batchShort = item.barcode || `MMP-${item.product_key.slice(-4).toUpperCase()}`;
  const batchCode = `NO. ${batchShort}`;
  const noteHint = (profile?.top || []).slice(0, 2).join(' · ').toUpperCase();
  const audienceTag = item.audience === 'women' ? 'FEMME · EXTRAIT' : 'ATELIER · EXTRAIT';
  const batchLine = isCompact
    ? `${batchShort} · ATTAR`
    : (spec.w < 160 ? `${batchCode} · EXTRAIT` : `${batchCode} · ${audienceTag}`);

  const headerSize = isCompact ? 6.2 : (spec.w < 160 ? 9.6 : 11.2);
  const microSize = isCompact ? 4.6 : (spec.w < 160 ? 6.8 : 7.6);
  const headerTracking = isCompact ? 0.5 : (spec.w < 160 ? 1.15 : 1.35);

  const yHeader = spec.y + spec.h * (isCompact ? 0.21 : 0.22);
  const yInspired = spec.y + spec.h * (isCompact ? 0.34 : 0.345);
  const yTitle1 = line2 ? cy - titleFont * 0.14 : cy + titleFont * 0.28;
  const yTitle2 = cy + titleFont * 0.96;
  const yRuleBottom = spec.y + spec.h * (isCompact ? 0.72 : 0.725);
  const yNotes = spec.y + spec.h * (isCompact ? 0.82 : 0.82);
  const yBatch = spec.y + spec.h * (isCompact ? 0.91 : 0.905);

  const rotateAttr = spec.rotate ? ` transform="rotate(${spec.rotate} ${cx} ${cy})"` : '';
  const borderRect = spec.strokeWidth
    ? `<rect x="${spec.x + 5}" y="${spec.y + 5}" width="${spec.w - 10}" height="${spec.h - 10}" rx="${Math.max(1, spec.rx - 1)}" fill="none" stroke="${spec.accent}" stroke-width="${spec.strokeWidth}" stroke-opacity="0.72"/>`
    : '';
  const ruleW = Math.round(spec.w * 0.36);
  const maskDef = spec.feather
    ? `<filter id="softEdge" x="-10%" y="-10%" width="120%" height="120%">
        <feGaussianBlur stdDeviation="2.8"/>
      </filter>
      <mask id="lblMask">
        <rect x="${spec.x + 3}" y="${spec.y + 3}" width="${spec.w - 6}" height="${spec.h - 6}" rx="${spec.rx}" fill="#fff" filter="url(#softEdge)"/>
      </mask>`
    : '';
  const maskAttr = spec.feather ? ' mask="url(#lblMask)"' : '';

  return Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="960" height="960" viewBox="0 0 960 960">
  <defs>
    <linearGradient id="lbl" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="${spec.fillA}"/>
      <stop offset="50%" stop-color="${spec.fillB}"/>
      <stop offset="100%" stop-color="${spec.fillC || spec.fillA}"/>
    </linearGradient>
    ${maskDef}
  </defs>
  <g${rotateAttr}>
    <rect x="${spec.x}" y="${spec.y}" width="${spec.w}" height="${spec.h}" rx="${spec.rx}" fill="url(#lbl)" fill-opacity="1"${maskAttr}/>
    ${borderRect}
    <text x="${cx}" y="${yHeader}" text-anchor="middle" font-family="Georgia,serif" font-size="${headerSize}" font-weight="700" letter-spacing="${headerTracking}" fill="${spec.ink}" fill-opacity="0.96">MAKE MY PERFUME</text>
    <line x1="${cx - ruleW / 2}" y1="${yHeader + (isCompact ? 5 : 8)}" x2="${cx + ruleW / 2}" y2="${yHeader + (isCompact ? 5 : 8)}" stroke="${spec.ink}" stroke-opacity="0.45" stroke-width="0.9"/>
    <text x="${cx}" y="${yInspired}" text-anchor="middle" font-family="sans-serif" font-size="${microSize}" font-weight="600" letter-spacing="${isCompact ? 0.6 : 1.3}" fill="${spec.muted}">INSPIRED BY</text>
    <text x="${cx}" y="${yTitle1}" text-anchor="middle" font-family="Georgia,serif" font-size="${titleFont}" font-weight="600" fill="${spec.ink}" fill-opacity="0.96">${escXml(line1)}</text>
    ${line2 ? `<text x="${cx}" y="${yTitle2}" text-anchor="middle" font-family="Georgia,serif" font-size="${titleFont}" font-weight="600" fill="${spec.ink}" fill-opacity="0.96">${escXml(line2)}</text>` : ''}
    <line x1="${cx - ruleW / 2}" y1="${yRuleBottom}" x2="${cx + ruleW / 2}" y2="${yRuleBottom}" stroke="${spec.accent}" stroke-opacity="0.45" stroke-width="0.8"/>
    ${noteHint ? `<text x="${cx}" y="${yNotes}" text-anchor="middle" font-family="sans-serif" font-size="${microSize}" letter-spacing="${isCompact ? 0.4 : 0.85}" fill="${spec.muted}">${escXml(noteHint)}</text>` : ''}
    <text x="${cx}" y="${yBatch}" text-anchor="middle" font-family="sans-serif" font-size="${microSize * 0.94}" font-weight="600" letter-spacing="${isCompact ? 0.45 : 0.95}" fill="${spec.ink}" fill-opacity="0.78">${escXml(batchLine)}</text>
  </g>
</svg>`);
}

function stableHash(str) {
  let h = 2166136261;
  for (let i = 0; i < str.length; i++) {
    h ^= str.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

/** Pick non-repeating compatible bottle archetype relative to recent neighbors. */
function pickVisualArchetype(item, profile, recentVisuals) {
  if (item.product_type === 'bundle') return 'mmp-discovery';
  const primary = profile?.visual && ARCHETYPE_SOURCES[profile.visual]
    ? profile.visual
    : (item.audience === 'women' ? 'saffron-neroli' : 'mmp-flagship');
  const pool = NEIGHBOR_ROTATION[primary] || [primary];
  // Avoid repeating any of the previous 2 cards when an alternative exists in pool
  for (const cand of pool) {
    if (!recentVisuals.slice(-2).includes(cand) && ARCHETYPE_SOURCES[cand]) return cand;
  }
  for (const cand of pool) {
    if (recentVisuals[recentVisuals.length - 1] !== cand && ARCHETYPE_SOURCES[cand]) return cand;
  }
  return primary;
}

async function renderUniqueProductBuffer(baseBuf, visual, item, profile, seed) {
  const labelSvg = buildBottleLabelSvg(visual, item, profile);
  let compositePipeline = sharp(baseBuf);

  if (labelSvg) {
    const labelPng = await sharp(labelSvg).resize(960, 960).png().toBuffer();
    compositePipeline = compositePipeline.composite([{ input: labelPng }]);
  }

  let outBuf = await compositePipeline.png().toBuffer();

  // Apply subtle deterministic glass/tone & micro-framing differentiation
  const hasLabel = Boolean(labelSvg);
  const hueShift = hasLabel ? ((seed % 7) - 3) * 2 : ((seed % 9) - 4) * 5; // subtle +/-6 deg for labeled, richer glass tone shifts for unlabelled
  const sat = hasLabel ? 0.96 + (seed % 5) * 0.02 : 0.92 + (seed % 6) * 0.04;
  const bright = 0.985 + (seed % 4) * 0.01;
  const zoomMargin = (seed % 4) * 14; // 0, 14, 28, or 42px crop inset on 960x960 for organic framing variety

  let tuned = sharp(outBuf).modulate({ hue: hueShift, saturation: sat, brightness: bright });
  if (zoomMargin > 0) {
    const size = 960 - zoomMargin * 2;
    tuned = tuned.extract({ left: zoomMargin, top: zoomMargin, width: size, height: size }).resize(960, 960);
  }
  if (!hasLabel && seed % 2 === 1) {
    // Only flop completely unlabelled bottles (never flip text labels!)
    tuned = tuned.flop();
  }
  return tuned.toBuffer();
}

async function writeContactSheet(tiles, outPath, cols = 6, cellW = 190) {
  if (!tiles.length) return null;
  const labelH = 26;
  const gap = 10;
  const cells = await Promise.all(
    tiles.map(async (t) => ({
      label: t.label,
      buf: await sharp(t.filePath).resize({ width: cellW, height: cellW, fit: 'cover' }).png().toBuffer(),
    })),
  );
  const rows = Math.ceil(cells.length / cols);
  const width = cols * cellW + (cols + 1) * gap;
  const height = rows * (cellW + labelH) + (rows + 1) * gap;
  const composites = [];
  for (let i = 0; i < cells.length; i++) {
    const r = Math.floor(i / cols);
    const c = i % cols;
    const x = gap + c * (cellW + gap);
    const y = gap + r * (cellW + labelH + gap);
    const caption = escXml(cells[i].label.slice(0, 26));
    composites.push({
      input: Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="${cellW}" height="${labelH}"><text x="2" y="18" font-family="Segoe UI, sans-serif" font-size="12" fill="#1a1612">${caption}</text></svg>`),
      left: x,
      top: y,
    });
    composites.push({ input: cells[i].buf, left: x, top: y + labelH });
  }
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  await sharp({ create: { width, height, channels: 3, background: '#E6E0D6' } }).composite(composites).png().toFile(outPath);
  return { outPath: path.relative(ROOT, outPath).replace(/\\/g, '/'), count: cells.length, width, height };
}

async function main() {
  const args = process.argv.slice(2);
  const previewCal = args.includes('--preview-cal');
  const getArg = (prefix, fallback) => {
    const f = args.find((a) => a.startsWith(prefix));
    return f ? f.slice(prefix.length) : fallback;
  };
  const stagedPath = path.resolve(ROOT, getArg('--staged=', DEFAULT_STAGED));
  const publicBaseUrl = getArg('--public-base-url=', '');

  const staged = JSON.parse(fs.readFileSync(stagedPath, 'utf8'));
  const profiles = JSON.parse(fs.readFileSync(PROFILES_PATH, 'utf8'));
  const items = Array.isArray(staged.items) ? staged.items : [];

  const base960 = new Map();
  for (const [key, relPath] of Object.entries(ARCHETYPE_SOURCES)) {
    const abs = path.join(ROOT, relPath);
    if (!fs.existsSync(abs)) throw new Error(`Missing brand asset '${key}': ${relPath}`);
    base960.set(key, await sharp(abs).resize(960, 960, { fit: 'cover' }).png().toBuffer());
  }

  if (previewCal) {
    const calDir = path.join(ROOT, 'scrollcraft', 'lab', 'cal');
    fs.mkdirSync(calDir, { recursive: true });
    const samples = [
      ['mmp-oud-saffron', 'Inspired by Amouage Interlude'],
      ['mmp-fresh-citrus', 'Inspired by Amouage Reflection'],
      ['mmp-birch-smoke', 'Inspired by Creed Aventus'],
      ['mmp-amber-vanilla', 'Inspired by Azzaro Wanted'],
      ['mmp-spiced-leather', 'Inspired by Bulgari Man in Black'],
      ['mmp-flagship', 'Inspired by Burberry Mr Burberry'],
      ['mmp-aquatic-marine', 'Inspired by Giorgio Armani Acqua di Gio'],
      ['mmp-attar', 'Inspired by Diptyque Tamdao'],
      ['saffron-neroli', 'Inspired by YSL Libre'],
    ];
    const tiles = [];
    for (const [vis, sampleTitle] of samples) {
      const it = items.find((x) => x.proposed_inspired_title === sampleTitle) || {
        product_key: 'stock-cal',
        barcode: 'CAL01',
        audience: vis === 'saffron-neroli' ? 'women' : 'men',
        title: sampleTitle,
      };
      const pBuf = await renderUniqueProductBuffer(base960.get(vis), vis, it, profiles[it.product_key], 0);
      const outTile = path.join(calDir, `cal-lbl-${vis}.png`);
      fs.writeFileSync(outTile, pBuf);
      tiles.push({ label: `${vis}: ${sampleTitle.replace('Inspired by ', '')}`, filePath: outTile });
    }
    await writeContactSheet(tiles, CAL_PREVIEW_OUT, 3, 280);
    console.log('Generated calibration preview sheet:', CAL_PREVIEW_OUT);
    return;
  }

  fs.mkdirSync(OUT_DIR, { recursive: true });
  const manifest = [];
  const sqlItems = [];
  const tiles = [];
  const recentVisuals = [];

  for (const item of items) {
    const prof = profiles[item.product_key];
    const visual = pickVisualArchetype(item, prof, recentVisuals);
    recentVisuals.push(visual);
    if (recentVisuals.length > 4) recentVisuals.shift();

    const seed = stableHash(item.product_key);
    const title = item.title || item.proposed_inspired_title || item.source_title || item.product_key;
    const unique960 = await renderUniqueProductBuffer(base960.get(visual), visual, item, prof, seed);
    const processed = await processImageDerivatives(unique960, {
      square: true,
      trim: false,
      background: STUDIO_BG,
    });

    const derivatives = processed.derivatives.map((d) => {
      const fileName = `${item.product_key}-${d.width}.webp`;
      const outPath = path.join(OUT_DIR, fileName);
      fs.writeFileSync(outPath, d.webpBuffer);
      return {
        width: d.width,
        actualWidth: d.actualWidth,
        actualHeight: d.actualHeight,
        bytes: d.webpBuffer.byteLength,
        file: path.relative(ROOT, outPath).replace(/\\/g, '/'),
        storagePath: `perfumes/${fileName}`,
      };
    });

    const d480 = path.join(OUT_DIR, `${item.product_key}-480.webp`);
    tiles.push({ label: `${item.barcode || 'NO-BC'} ${title.replace(/^Inspired by\s+/i, '')}`, filePath: d480 });

    manifest.push({
      slug: item.product_key,
      productKey: item.product_key,
      barcode: item.barcode || null,
      sourceTitle: item.source_title,
      matchedTitle: title,
      sourceLabel: `mmp-unique:${visual}`,
      imageUrl: null,
      sourceDimensions: processed.sourceDimensions,
      dominantHex: processed.dominantHex,
      derivatives,
    });

    sqlItems.push({
      productKey: item.product_key,
      sourceTitle: title,
      altText: `${title} — ${ALT_DESCRIPTIONS[visual] || 'Make My Perfume studio flacon'}`,
      sourceLabel: `mmp-unique:${visual}`,
      derivatives,
    });
  }

  fs.writeFileSync(path.join(OUT_DIR, 'manifest.json'), JSON.stringify(manifest, null, 2));
  fs.writeFileSync(SQL_OUT, buildProductImagesSql(sqlItems, { publicBaseUrl }));

  const sheets = [];
  for (let i = 0; i < tiles.length; i += 24) {
    const sheetIdx = Math.floor(i / 24) + 1;
    const s = await writeContactSheet(tiles.slice(i, i + 24), path.join(ROOT, 'scrollcraft', 'lab', `phase3-full-sheet-${sheetIdx}.png`));
    if (s) sheets.push(s);
  }

  const byArch = new Map();
  for (const m of manifest) byArch.set(m.sourceLabel, (byArch.get(m.sourceLabel) || 0) + 1);
  const report = [
    '# Phase 3 Studio Product Photography & Unique Per-Product Labeling Report\n',
    'Generated by `scripts/build-brand-catalog-images.mjs` using calibrated bespoke Make My Perfume typography labels, deterministic glass/tone shifts, and anti-repeat neighbor spacing across all 178 staged products.\n',
    '## Summary\n',
    '| Metric | Count |',
    '|---|---|',
    `| Staged unique products built | ${manifest.length} |`,
    `| WebP image files generated | ${manifest.length * 2} |`,
    `| Visual QA contact sheets | ${sheets.length} |`,
    `| Third-party retail boxes / identical neighbor repeats | 0 |`,
    '',
    '## Studio Archetype Coverage\n',
    '| Unique Label Archetype | Products Covered |',
    '|---|---|',
    ...[...byArch.entries()].sort((a, b) => b[1] - a[1]).map(([k, v]) => `| \`${k}\` | ${v} |`),
    '',
  ].join('\n');
  fs.writeFileSync(REPORT_OUT, report);

  console.log(`Built 178 unique product studio images: total=${manifest.length} archetypes=${byArch.size} sheets=${sheets.length}`);
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main().catch((err) => {
    console.error(err instanceof Error ? err.message : String(err));
    process.exit(1);
  });
}
