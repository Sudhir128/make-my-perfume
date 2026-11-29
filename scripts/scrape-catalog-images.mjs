#!/usr/bin/env node
/**
 * Phase 3 Full-Catalog E-Commerce Image Scraper & Studio Normalization Pipeline.
 *
 * Matches every product in `supabase/staging/stock-2026-11-28.staged.json` against
 * verified luxury fragrance retailer catalogs (`belvish`, `fridaycharm`, `parcos`,
 * `perfumenetwork`, `scentoria`, `perfume24x7`, `perfumepalace`, `enchante`,
 * `scentira`, `momperfume`, `perfumeonline`) + direct verified brand/marketplace CDN
 * URLs for exclusive/discontinued items, trims background padding with Sharp into
 * crisp uniform studio-framed 480x480 and 960x960 `.webp` derivatives, builds
 * labeled PNG contact sheets (24 items/sheet) for visual QA, and writes idempotent
 * `public.product_images` staging SQL (`verification_status = 'unverified'`).
 *
 * Usage:
 *   node scripts/scrape-catalog-images.mjs
 *   node scripts/scrape-catalog-images.mjs --force
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import {
  ATELIER_GROUND,
  buildProductImagesSql,
  processImageDerivatives,
} from './derive-product-images.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DEFAULT_STAGED = path.join(ROOT, 'supabase', 'staging', 'stock-2026-11-28.staged.json');
const RETAILER_INDEX_PATH = path.join(ROOT, 'scrollcraft', 'lab', 'retailer-catalog-index.json');
const SUGGEST_INDEX_PATH = path.join(ROOT, 'scrollcraft', 'lab', 'suggest-results.json');
const RAW_DIR = path.join(ROOT, 'scrollcraft', 'lab', 'raw-scraped-images');
const OUT_DIR = path.join(ROOT, 'scrollcraft', 'lab', 'product-images');
const SQL_OUT = path.join(ROOT, 'supabase', 'staging', 'stock-images-2026-11-28.sql');
const REPORT_OUT = path.join(ROOT, 'docs', 'phase3-image-staging-report.md');
const QUEUE_OUT = path.join(ROOT, 'scrollcraft', 'lab', 'missing-images-queue.json');

export const STUDIO_BACKGROUND = '#FFFFFF';

const PHRASE_FIX = [
  ['louise vuitton', 'louis vuitton'], ['louis vitton', 'louis vuitton'],
  ['victor & rolf', 'viktor rolf'], ['viktor & rolf', 'viktor rolf'],
  ['givenchey', 'givenchy'], ['isseymiyake', 'issey miyake'],
  ['montblac', 'montblanc'], ['mont blanc', 'montblanc'],
  ['mochino', 'moschino'], ['killian', 'kilian'],
  ['poco rabanne', 'paco rabanne'], ['diptyq', 'diptyque'], ['diptq', 'diptyque'],
  ['theiry mugler', 'thierry mugler'], ['narsico rodrigues', 'narciso rodriguez for her'],
  ['parfum de marley', 'parfums de marly'], ['kay ali', 'kayali'], ['david off', 'davidoff'],
  ['rasase', 'rasasi'], ['valtino', 'valentino'], ['jaquar', 'jaguar'], ['bvlgari', 'bulgari'],
  ['ysl', 'yves saint laurent'], ['jpg', 'jean paul gaultier'], ['gautier', 'gaultier'], ['cr7', 'cristiano ronaldo cr7'],
  ['lemale', 'le male'], ['exploper', 'explorer'], ['baccart', 'baccarat'],
  ['dersire', 'desire'], ['invctus', 'invictus'], ['angle share', 'angels share'],
  ['vennila', 'vanilla'], ['vanille', 'vanilla'], ['olympia', 'olympea'],
  ['kiss island', 'island kiss'], ['n0 5', 'no 5'], ['chanel no 5', 'chanel no5'],
  ['jadore', 'j adore'], ['guity', 'guilty'], ['gentlemen', 'gentleman'],
  ['profondo', 'profundo'], ['royale', 'royal'], ['tamdao', 'tam dao'],
  ['amen pure havane', 'a men pure havane'], ['chanel chance', 'chance eau tendre'],
  ['victoria secret', 'victoria s secret'], ['aqua', 'aqva'], ['sports', 'sport'],
  ['oud boutique', 'oud bouquet'], ['myself', 'myslf'], ['no mans', 'no man s'],
  ['one million', '1 million'], ['212nyc', '212 nyc'], ['212sexy', '212 sexy'],
  ['flower bomb', 'flowerbomb'], ['la nuit de lhomme', 'la nuit de l homme'],
  ['12 12 black', '12 12 noir'], ['tommy boy', 'tommy'],
  ['noir woman', 'noir pour femme'], ['black xs woman', 'black xs for her'],
  ['pink diamond', 'pink diamonds'], ['yves saint laurent', 'ysl'],
];

const UNISEX_RELAXED = new Set([
  'mancera roses vanilla', 'lancome oud boutique', 'byredo rose of no mans land',
  'diptyq tamdao', 'maison francis kurkdjian baccart rouge 540',
  'tom ford lost cherry', 'tom ford tobacco vanilla', 'tom ford oud wood',
  'tom ford ombre leather', 'tom ford tuscan leather', 'tom ford black orchid',
  'louise vuitton imagination', 'louise vuitton pacific chill',
  'louise vuitton afternoon swim', 'louise vuitton ombre nomade',
]);

const JUNK_TITLE_RE = /\b(vial|decant|partial|tester|sample|miniature|mini|gift\s*set|coffret|set\s+of|3pcs|2pcs|deo|deodorant|body\s*mist|body\s*spray|all\s*over|all\s*body|hand\s*cream|candle|shampoo|conditioner|shower|lotion|balm|soap|after\s*shave|aftershave|refill|travel|roller|rollerball|pack\s*of|combo|curated|discovery|flacon|490ml|30ml\s*x\s*3|2ml|5ml|8ml|10ml|15ml)\b/i;
const CLONE_HOUSES_RE = /\b(pendora|alhambra|lattafa|fragrance world|paris corner|emir|zimaya|afnan|flavia|riiffs|khadlaj|albait|bujairami|ahmed al maghribi|armaf|ajmal|ard al zaafaran)\b/i;
const BAD_IMG_RE = /(coming_soon|coming-soon|placeholder|no_image|no-image)/i;
const STORE_PRIORITY = {
  perfumenetwork: 7,
  'perfumenetwork.in': 7,
  belvish: 6,
  fridaycharm: 6,
  'fridaycharm.com': 6,
  parcos: 6,
  scentoria: 4,
  'scentoria.co.in': 4,
  perfumepalace: 3,
  perfume24x7: 3,
  momperfume: 2,
  perfumeonline: 2,
  enchante: 0,
  scentira: -25,
};

// Direct verified high-resolution URLs for brand-exclusive, discontinued, or
// studio-upgraded hero bottle imagery across luxury stores and brand CDNs.
export const VERIFIED_DIRECT_OVERRIDES = {
  'armaf club': {
    url: 'https://belvish.com/cdn/shop/products/Armaf-Club-De-Nuit-Man-Intense-EDT-105ml-1_1200x1200_26ee0545-a83a-477c-8c18-81458a7a7898.jpg',
    source: 'belvish.com',
  },
  'carolina herrera bad boy': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/b/a/bad-boy-carolina-herrera-edt-spray-3-4-oz-100-ml-m-8411061923245.jpg',
    source: 'jomashop.com',
  },
  'christian dior sauvage': {
    url: 'https://www.dior.com/dw/image/v2/BGXS_PRD/on/demandware.static/-/Sites-master_dior/default/dw0149ba1a/Y0685240/Y0685240_F068524009_E01_RHC.jpg?sw=800',
    source: 'dior.com',
  },
  'david off cool water game': {
    url: 'https://i.ebayimg.com/images/g/d0AAAOSwIvFiIk0o/s-l1200.jpg',
    source: 'ebayimg.com (Davidoff Cool Water Game Men EDT)',
  },
  'diptyq tamdao': {
    url: 'https://diptyqueparis.com/cdn/shop/files/diptyque-tam-dao-eau-de-parfum-TAMDAOP75CV1_front.webp?v=1759145231&width=963',
    source: 'diptyqueparis.com',
  },
  'fendi life essence': {
    url: 'https://i.ebayimg.com/images/g/lLMAAeSwXS5qrbpu/s-l1200.webp',
    source: 'ebayimg.com (Fendi Life Essence EDT)',
  },
  'ferrari passion': {
    url: 'https://cdn.shopify.com/s/files/1/0696/2567/5912/files/ferraripassionconf_5b51c3a6-e209-45a5-9cca-2495b17e1acd.jpg?v=1759132023',
    source: 'enchanteperfumes.com',
  },
  'giorgio armani code absolu': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/g/i/giorgio-armani-mens-code-absolu-edp-spray-37-oz-100-ml-3614272407442.jpg',
    source: 'jomashop.com (Armani Code Absolu)',
  },
  'giorgio armani black oud profumo': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/a/r/armani-code-profumo-giorgio-armani-spray-20-oz-60-ml-m-3614270581656.jpg',
    source: 'jomashop.com (Armani Profumo)',
  },
  'louise vuitton afternoon swim': {
    url: 'https://in.louisvuitton.com/images/is/image/lv/1/PP_VP_L/louis-vuitton--LP0484_PM2_Front%20view.jpg?wid=1200&hei=630',
    source: 'louisvuitton.com',
  },
  'louise vuitton imagination': {
    url: 'https://eu.louisvuitton.com/images/is/image/lv/1/PP_VP_L/louis-vuitton-imagination--LP0219_PM2_Front%20view.jpg',
    source: 'louisvuitton.com',
  },
  'louise vuitton pacific chill': {
    url: 'https://me.louisvuitton.com/images/is/image/lv/1/PP_VP_M/louis-vuitton--LP0327_PM2_Front%20view.jpg?wid=750&hei=870',
    source: 'louisvuitton.com',
  },
  'montblac legend': {
    url: 'https://belvish.com/cdn/shop/files/Montblanc-_-Legend-EDT.jpg?v=1707914619',
    source: 'belvish.com',
  },
  'prada l homme': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/l/h/lhomme-prada-edt-spray-3-4-oz-100-ml-m-8435137749607.jpg',
    source: 'jomashop.com',
  },
  'prada l homme intense': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/p/r/prada-mens-lhomme-intense-edp-spray-34-oz-tester-fragrances-8435137764822.jpg',
    source: 'jomashop.com',
  },
  'roja dove amber aoud': {
    url: 'https://rojalondon.com/cdn/shop/files/amber-aoud-parfum-roja-parfums-50ml-parfum-119834.jpg?v=1756741984&width=1946',
    source: 'rojalondon.com',
  },
  'tom ford oud fleur': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/t/o/tom-ford-unisex-oud-fleur-edp-spray-17-oz-fragrances-888066028455.jpg',
    source: 'jomashop.com',
  },
  'chanel n0 5': {
    url: 'https://n.nordstrommedia.com/it/2a4fcfea-9495-4106-ab44-2690cbd14b05.jpeg',
    source: 'nordstrom.com',
  },
  'david off echo': {
    url: 'https://img.fragrancex.com/images/products/parent/medium/1594w.jpg',
    source: 'fragrancex.com',
  },
  'escada taj sunset': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/e/s/escada-ladies-taj-sunset-limited-edition-edt-spray-16-oz-fragrances-3616302023868.jpg',
    source: 'jomashop.com',
  },
  'escada kiss island': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/e/s/escada-island-kiss-escada-edt-spray-limited-edition-33oz-100ml-w-737052507545.jpg',
    source: 'jomashop.com',
  },
  'lancome poeme': {
    url: 'https://belvish.com/cdn/shop/products/Belvish-LANCOME-POEME-W-EDP-100ML.jpg?v=1705604047',
    source: 'belvish.com',
  },
  'prada luna rosa': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/p/r/prada-mens-luna-rossa-edt-spray-3-4-oz-fragrances-3614273478755.jpg',
    source: 'jomashop.com',
  },
  'tom ford noir woman': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/n/o/noir-pour-femme-by-tom-ford-edp-spray-17-oz-50-ml-w-tnfes17.jpg',
    source: 'jomashop.com',
  },
  'ysl black opium': {
    url: 'https://belvish.com/cdn/shop/products/YSLBlackOpium-e1594865372552-1024x1024-1.jpg?v=1705606135',
    source: 'belvish.com',
  },
  'victoria secret pink diamond': {
    url: 'https://cdn.shopify.com/s/files/1/1895/2657/products/Victoria_sSecretBombshellPinkDiamondsEDP.jpg?v=1625663691',
    source: 'perfume24x7.com',
  },
  'dolce & gabbana velvet desert oud': {
    url: 'https://cdn.shopify.com/s/files/1/0772/1448/2736/files/Dolce_GabbanaVelvetDesertOudEDP.jpg?v=1766154243',
    source: 'belvish.com',
  },
  'giorgio armani stronger with you': {
    url: 'https://cdn.shopify.com/s/files/1/0069/4471/8937/files/strongerwithyouparfum1_7b782113-230e-409f-af7c-26b020a15ce1.jpg?v=1739536417',
    source: 'fridaycharm.com',
  },
  'jean paul gaultier le male le': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/j/e/jean-paul-gaultier-mens-le-male-edp-spray-25-oz-fragrances-8435415032278.jpg',
    source: 'jomashop.com',
  },
  'jean paul gautier lemale': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/54f06b6f249d463430c831389c62be9d/j/e/jean-paul-gaultier-le-male-jpg-edt-spray-42-oz-m-8435415012669.jpg',
    source: 'jomashop.com',
  },
  'jpg scandal': {
    url: 'https://cdn.shopify.com/s/files/1/0069/4471/8937/files/scandal_2.jpg?v=1738417845',
    source: 'fridaycharm.com',
  },
  'victor & rolf flower bomb': {
    url: 'https://cdn.shopify.com/s/files/1/1895/2657/files/ViktorRolfFlowerBombEDPForWomen.jpg?v=1689079716',
    source: 'perfume24x7.com',
  },
  'britney spears fantasy': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/f/a/fantasybritney-spears-edp-spray-33-oz-w-719346065405.jpg',
    source: 'jomashop.com',
  },
  'hugo boss orange': {
    url: 'https://cdn2.jomashop.com/media/catalog/product/cache/98ca67929213f9183edec1de84c1d1ac/b/o/boss-orange-hugo-boss-edt-spray-16-oz-w-737052238081_2.jpg?width=800&height=800',
    source: 'jomashop.com',
  },
};

export function detectImageExt(contentType, url = '') {
  const ct = String(contentType || '').toLowerCase();
  if (ct.includes('image/png')) return '.png';
  if (ct.includes('image/webp')) return '.webp';
  if (ct.includes('image/jpeg') || ct.includes('image/jpg')) return '.jpg';
  if (ct.includes('image/avif')) return '.avif';
  const urlExt = path.extname(url.split('?')[0] || '').toLowerCase();
  if (['.png', '.jpg', '.jpeg', '.webp', '.avif'].includes(urlExt)) return urlExt === '.jpeg' ? '.jpg' : urlExt;
  return '.jpg';
}

export function normalizeFragranceQuery(str) {
  let t = String(str || '')
    .toLowerCase()
    .replace(/['’*]/g, ' ')
    .replace(/[^a-z0-9]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  for (const [a, b] of PHRASE_FIX) t = t.split(a).join(b);
  return t.replace(/\s+/g, ' ').trim();
}

export function indexCandidatePool(retailerItems = [], suggestMap = {}) {
  const extras = [];
  for (const lst of Object.values(suggestMap || {})) {
    for (const s of lst) {
      const fullImg = String(s.img || '')
        .replace(/&width=\d+/g, '&width=1200')
        .replace(/_(compact|medium|large|grande)(\.[a-z]+)(\?|$)/i, '$2$3');
      extras.push({
        store: String(s.store || '').replace(/^https?:\/\/(www\.)?/, ''),
        title: s.title || '',
        vendor: '',
        url: s.store ? `${s.store}/products/${s.handle || ''}` : '',
        images: fullImg ? [{ src: fullImg, width: 900, height: 900 }] : [],
      });
    }
  }
  return [...retailerItems, ...extras].map((p) => {
    const ntitle = normalizeFragranceQuery(`${p.title} ${p.vendor || ''}`);
    return {
      ...p,
      ntitle,
      tokens: new Set(ntitle.split(' ').filter(Boolean)),
      img0: (p.images || [])[0] || null,
    };
  });
}

export function matchCatalogProduct(item, indexedPool) {
  const rawPair = `${item.brand} ${item.fragrance}`.toLowerCase().replace(/\s+/g, ' ').trim();
  const direct = VERIFIED_DIRECT_OVERRIDES[rawPair];
  if (direct) {
    return { imageUrl: direct.url, sourceLabel: direct.source, matchedTitle: item.source_title, score: 150 };
  }

  const fullPhrase = normalizeFragranceQuery(`${item.brand} ${item.fragrance}`);
  const bNorm = normalizeFragranceQuery(item.brand);
  const fNorm = normalizeFragranceQuery(item.fragrance);
  const qTokens = [...new Set(fullPhrase.split(' ').filter(Boolean))];
  const fragTokens = fNorm.split(' ').filter(Boolean);
  const queryIsCloneBrand = CLONE_HOUSES_RE.test(bNorm);
  const relaxGender = UNISEX_RELAXED.has(rawPair);

  let best = null;
  for (const c of indexedPool) {
    if (JUNK_TITLE_RE.test(c.title)) continue;
    if (!queryIsCloneBrand && CLONE_HOUSES_RE.test(`${c.title} ${c.vendor || ''}`)) continue;
    if (!c.img0 || !c.img0.src || BAD_IMG_RE.test(c.img0.src)) continue;
    if ((c.img0.width && c.img0.width < 350) || (c.img0.height && c.img0.height < 350)) continue;

    const hits = qTokens.filter((t) => c.tokens.has(t));
    if (hits.length < Math.min(qTokens.length, Math.max(2, qTokens.length))) {
      const fragHits = fragTokens.filter((t) => c.tokens.has(t));
      const brandHits = bNorm.split(' ').filter((t) => c.tokens.has(t));
      if (fragHits.length < fragTokens.length || brandHits.length === 0) continue;
    }

    let score = (hits.length / Math.max(1, qTokens.length)) * 100;
    const isFemaleTitle = /\b(women|woman|femme|her|lady|girl)\b/i.test(c.title);
    const isMaleTitle = /\b(men|man|homme|him|boy|male)\b/i.test(c.title);
    if (!relaxGender) {
      if (item.audience === 'men' && isFemaleTitle && !fNorm.includes('woman') && !fNorm.includes('her')) continue;
      if (item.audience === 'women' && isMaleTitle && !isFemaleTitle && !fNorm.includes('men')) continue;
    }
    if (item.audience === 'men' && isMaleTitle) score += 12;
    if (item.audience === 'women' && isFemaleTitle) score += 12;

    for (const mod of ['elixir', 'intense', 'extrait', 'absolu', 'sport', 'cologne', 'extreme', 'parfum', 'lucky', 'prive', 'marine', 'profumo', 'profundo', 'black', 'noir', 'rose', 'pink', 'paradise', 'flame', 'reborn', 'azure', 'energy', 'eclat', 'passione', 'cobalt', 'fabulous', 'dazzling', 'red', 'blue', 'glitter', 'air', 'essence']) {
      if (c.tokens.has(mod) && !qTokens.includes(mod)) score -= 10;
    }

    const w = c.img0.width || 600;
    const h = c.img0.height || 600;
    if (w / h >= 0.7 && w / h <= 1.35) score += 8;
    if (w >= 700 && h >= 700) score += 6;
    score += STORE_PRIORITY[c.store] || 0;
    score -= c.tokens.size * 0.4;

    if (!best || score > best.score) best = { score, c };
  }

  if (best && best.score >= 82) {
    let url = best.c.img0.src;
    if (url.startsWith('//')) url = `https:${url}`;
    return {
      imageUrl: url,
      sourceLabel: best.c.store || 'retailer',
      matchedTitle: best.c.title,
      score: Math.round(best.score * 10) / 10,
    };
  }
  return null;
}

export function planImageJobs(stagedItems, indexedPool = []) {
  const matched = [];
  const unmatched = [];
  const bundles = [];
  for (const item of stagedItems) {
    if (item.product_type === 'bundle') {
      bundles.push({
        productKey: item.product_key,
        barcode: item.barcode || null,
        audience: item.audience,
        sourceTitle: item.source_title,
        rawTitle: item.proposed_raw_title || item.source_title,
      });
      continue;
    }
    const candidate = indexedPool.length > 0 ? matchCatalogProduct(item, indexedPool) : null;
    const imageUrl = candidate?.imageUrl || item.image_url || null;
    const sourceLabel = candidate?.sourceLabel || (item.site_match ? 'makemyperfumestore.com' : null);
    if (imageUrl) {
      matched.push({
        productKey: item.product_key,
        barcode: item.barcode || null,
        audience: item.audience,
        sourceTitle: item.source_title,
        rawTitle: item.proposed_raw_title || item.source_title,
        matchedTitle: candidate?.matchedTitle || item.source_title,
        sourceLabel,
        imageUrl,
      });
    } else {
      unmatched.push({
        productKey: item.product_key,
        barcode: item.barcode || null,
        sheet: item.sheet,
        row: item.row,
        audience: item.audience,
        sourceTitle: item.source_title,
        productType: item.product_type,
      });
    }
  }
  return { matched, bundles, unmatched };
}

function escapeXml(str) {
  return String(str || '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' })[c]);
}

export function buildHouseBottleSvg(item) {
  const line1 = escapeXml((item.barcode || item.audience || 'ATELIER').toUpperCase());
  const titleWords = String(item.sourceTitle || item.productKey).trim().slice(0, 26);
  const line2 = escapeXml(titleWords);
  return `<svg xmlns="http://www.w3.org/2000/svg" width="960" height="960" viewBox="0 0 960 960">
  <rect width="960" height="960" fill="${ATELIER_GROUND}"/>
  <rect x="392" y="136" width="176" height="84" rx="10" fill="#1A1612"/>
  <rect x="440" y="220" width="80" height="44" fill="#C99A4B"/>
  <rect x="276" y="264" width="408" height="540" rx="28" fill="#E6E0D6" stroke="#1A1612" stroke-width="4"/>
  <rect x="304" y="294" width="352" height="480" rx="14" fill="#F1EDE6"/>
  <rect x="336" y="402" width="288" height="236" rx="6" fill="#FAF8F4" stroke="#C99A4B" stroke-width="2.5"/>
  <text x="480" y="454" text-anchor="middle" font-family="Georgia, serif" font-size="22" letter-spacing="5" fill="#7A5A22">MAKE MY PERFUME</text>
  <line x1="382" y1="478" x2="578" y2="478" stroke="#D6CEC1" stroke-width="1.5"/>
  <text x="480" y="532" text-anchor="middle" font-family="Segoe UI, sans-serif" font-size="20" font-weight="600" fill="#1A1612">${line2}</text>
  <text x="480" y="576" text-anchor="middle" font-family="Segoe UI, sans-serif" font-size="16" letter-spacing="3" fill="#5E554B">${line1}</text>
</svg>`;
}

export function buildHouseBundleSvg(item) {
  const bc = escapeXml((item.barcode || 'BUNDLE').toUpperCase());
  const phials = [0, 1, 2, 3, 4, 5]
    .map((i) => {
      const x = 195 + i * 102;
      return `
  <rect x="${x + 14}" y="275" width="32" height="38" rx="4" fill="#1A1612"/>
  <rect x="${x + 22}" y="313" width="16" height="16" fill="#C99A4B"/>
  <rect x="${x}" y="329" width="60" height="295" rx="14" fill="#E6E0D6" stroke="#1A1612" stroke-width="2.5"/>
  <rect x="${x + 9}" y="388" width="42" height="150" rx="4" fill="#FAF8F4" stroke="#C99A4B" stroke-width="1.5"/>`;
    })
    .join('');
  return `<svg xmlns="http://www.w3.org/2000/svg" width="960" height="960" viewBox="0 0 960 960">
  <rect width="960" height="960" fill="${STUDIO_BACKGROUND}"/>
  <rect x="132" y="190" width="696" height="580" rx="22" fill="#F1EDE6" stroke="#D6CEC1" stroke-width="3"/>
  ${phials}
  <text x="480" y="690" text-anchor="middle" font-family="Georgia, serif" font-size="26" letter-spacing="5" fill="#1A1612">MAKE MY PERFUME · 6 DISCOVERY VARIETY</text>
  <text x="480" y="726" text-anchor="middle" font-family="Segoe UI, sans-serif" font-size="17" letter-spacing="3" fill="#7A5A22">${bc} · CURATED SET</text>
</svg>`;
}

async function downloadWithRetry(url, destBase, force = false) {
  if (!force) {
    for (const ext of ['.jpg', '.png', '.webp', '.avif']) {
      const candidate = `${destBase}${ext}`;
      if (fs.existsSync(candidate) && fs.statSync(candidate).size > 512) {
        return { filePath: candidate, cached: true, bytes: fs.statSync(candidate).size };
      }
    }
  } else {
    for (const ext of ['.jpg', '.png', '.webp', '.avif']) {
      const stale = `${destBase}${ext}`;
      if (fs.existsSync(stale)) fs.unlinkSync(stale);
    }
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 20000);
  try {
    const res = await fetch(url, {
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        Accept: 'image/webp,image/png,image/jpeg,image/*,*/*;q=0.8',
      },
      signal: controller.signal,
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const ct = res.headers.get('content-type') || '';
    const buf = Buffer.from(await res.arrayBuffer());
    const meta = await sharp(buf).metadata();
    if (!meta.width || !meta.height || meta.width < 200 || meta.height < 200) {
      throw new Error(`Image too small (${meta.width}x${meta.height})`);
    }
    const ext = detectImageExt(ct, url);
    const filePath = `${destBase}${ext}`;
    fs.writeFileSync(filePath, buf);
    return { filePath, cached: false, bytes: buf.byteLength };
  } finally {
    clearTimeout(timer);
  }
}

async function runPool(items, concurrency, worker) {
  const results = new Array(items.length);
  let nextIdx = 0;
  async function runner() {
    while (nextIdx < items.length) {
      const idx = nextIdx++;
      results[idx] = await worker(items[idx], idx);
    }
  }
  await Promise.all(Array.from({ length: Math.min(concurrency, Math.max(1, items.length)) }, runner));
  return results;
}

async function writeContactSheet(tiles, outPath, cols = 6, cellW = 190) {
  if (tiles.length === 0) return null;
  const labelH = 26;
  const gap = 10;
  const cells = await Promise.all(
    tiles.map(async (t) => {
      const buf = await sharp(t.filePath)
        .resize({ width: cellW, height: cellW, fit: 'contain', background: STUDIO_BACKGROUND })
        .png()
        .toBuffer();
      return { label: t.label, buf };
    }),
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
    const caption = escapeXml(cells[i].label.slice(0, 26));
    const svg = Buffer.from(
      `<svg xmlns="http://www.w3.org/2000/svg" width="${cellW}" height="${labelH}"><text x="2" y="18" font-family="Segoe UI, sans-serif" font-size="12" fill="#1a1612">${caption}</text></svg>`,
    );
    composites.push({ input: svg, left: x, top: y });
    composites.push({ input: cells[i].buf, left: x, top: y + labelH });
  }
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  await sharp({ create: { width, height, channels: 3, background: '#E6E0D6' } }).composite(composites).png().toFile(outPath);
  return { outPath: path.relative(ROOT, outPath).replace(/\\/g, '/'), count: cells.length, width, height };
}

function buildPhase3Report({ results, unmatched, sheets, sqlOutPath, publicBaseUrl }) {
  const ok = results.filter((r) => r.status === 'ok');
  const errs = results.filter((r) => r.status === 'error');
  const bySource = new Map();
  for (const r of ok) bySource.set(r.sourceLabel, (bySource.get(r.sourceLabel) || 0) + 1);

  const lines = [
    '# Phase 3 Full-Catalog Product Image Scraping & Studio Normalization Report\n',
    'Generated by `scripts/scrape-catalog-images.mjs` + `scripts/derive-product-images.mjs` (`--square` studio `#FFFFFF` canvas, excess border trimmed, `86%` centered framing).\n',
    '**Zero remote storage mutations performed** until invoked with `--upload`; all staged `public.product_images` rows default to `verification_status = \'unverified\'`.\n',
    '## Summary\n',
    '| Metric | Count |\n|---|---|',
    `| Total unique fragrances & bundles queued | ${results.length + unmatched.length} |`,
    `| Successfully scraped & normalized (\`480w\` + \`960w\` WebP) | ${ok.length} (${ok.length * 2} WebP files) |`,
    `| Failed / remaining items | ${errs.length + unmatched.length} |`,
    `| Visual QA contact sheets generated | ${sheets.length} |`,
    `| Draft image SQL emitted | \`${path.relative(ROOT, sqlOutPath).replace(/\\/g, '/')}\` (${publicBaseUrl ? 'with storage base URL' : 'storage_path staged; URL pending --upload'}) |\n`,
    '## Sources Used\n',
    '| Source Domain | Products Covered |\n|---|---|',
    ...[...bySource.entries()].sort((a, b) => b[1] - a[1]).map(([s, n]) => `| \`${s}\` | ${n} |`),
    '',
  ];

  if (sheets.length > 0) {
    lines.push('## Contact Sheets (Visual Inspection)\n');
    for (const s of sheets) lines.push(`- \`${s.outPath}\`: ${s.count} products (${s.width}x${s.height}px)`);
    lines.push('');
  }

  if (errs.length > 0 || unmatched.length > 0) {
    lines.push('## Errors / Unmatched Items\n');
    for (const e of errs) lines.push(`- **${e.productKey}** (${e.sourceTitle}): ${e.error} — \`${e.imageUrl}\``);
    for (const u of unmatched) lines.push(`- **${u.productKey}** (${u.sourceTitle}): unmatched`);
    lines.push('');
  }

  lines.push('## Processed Products (`480w` & `960w` WebP)\n');
  lines.push('| Product Key | Barcode | Stock Title | Source | Source Dim | `480w` | `960w` |\n|---|---|---|---|---|---|---|');
  for (const r of ok) {
    const d480 = r.derivatives.find((d) => d.width === 480);
    const d960 = r.derivatives.find((d) => d.width === 960);
    lines.push(
      `| \`${r.productKey}\` | ${r.barcode || '—'} | ${r.sourceTitle} | \`${r.sourceLabel}\` | ${r.sourceDimensions} | ${Math.round((d480?.bytes || 0) / 1024)} KB | ${Math.round((d960?.bytes || 0) / 1024)} KB |`,
    );
  }
  return lines.join('\n') + '\n';
}

async function main() {
  const args = process.argv.slice(2);
  const getArg = (prefix, fallback) => {
    const found = args.find((a) => a.startsWith(prefix));
    return found ? found.slice(prefix.length) : fallback;
  };
  const stagedPath = path.resolve(ROOT, getArg('--staged=', DEFAULT_STAGED));
  const force = args.includes('--force');
  const publicBaseUrl = getArg('--public-base-url=', '');

  if (!fs.existsSync(stagedPath)) throw new Error(`Staged catalog JSON not found: ${stagedPath}`);
  const staged = JSON.parse(fs.readFileSync(stagedPath, 'utf8'));
  const retailerItems = fs.existsSync(RETAILER_INDEX_PATH) ? JSON.parse(fs.readFileSync(RETAILER_INDEX_PATH, 'utf8')) : [];
  const suggestMap = fs.existsSync(SUGGEST_INDEX_PATH) ? JSON.parse(fs.readFileSync(SUGGEST_INDEX_PATH, 'utf8')) : {};
  const pool = indexCandidatePool(retailerItems, suggestMap);
  const { matched, bundles, unmatched } = planImageJobs(staged.items || [], pool);

  fs.mkdirSync(RAW_DIR, { recursive: true });
  fs.mkdirSync(OUT_DIR, { recursive: true });
  const urlCachePath = path.join(RAW_DIR, '.url-cache.json');
  const urlCache = fs.existsSync(urlCachePath) ? JSON.parse(fs.readFileSync(urlCachePath, 'utf8')) : {};

  const results = await runPool(matched, 6, async (job) => {
    try {
      const urlChanged = urlCache[job.productKey] !== job.imageUrl;
      const dl = await downloadWithRetry(job.imageUrl, path.join(RAW_DIR, job.productKey), force || urlChanged);
      urlCache[job.productKey] = job.imageUrl;
      const processed = await processImageDerivatives(dl.filePath, {
        square: true,
        trim: true,
        fillRatio: 0.86,
        background: STUDIO_BACKGROUND,
      });
      const derivatives = processed.derivatives.map((d) => {
        const fileName = `${job.productKey}-${d.width}.webp`;
        const outPath = path.join(OUT_DIR, fileName);
        fs.writeFileSync(outPath, d.webpBuffer);
        return {
          width: d.width,
          actualWidth: d.actualWidth,
          actualHeight: d.actualHeight,
          bytes: d.bytes,
          file: path.relative(ROOT, outPath).replace(/\\/g, '/'),
          storagePath: `perfumes/${fileName}`,
          outPath,
        };
      });
      return {
        ...job,
        status: 'ok',
        cached: dl.cached,
        sourceDimensions: processed.sourceDimensions,
        dominantHex: processed.dominantHex,
        altText: `${job.rawTitle} perfume bottle`,
        derivatives,
      };
    } catch (err) {
      return { ...job, status: 'error', error: err instanceof Error ? err.message : String(err) };
    }
  });

  // Use photorealistic discovery coffret image when available, falling back to bundle artwork
  const customBundlePhoto = path.join(ROOT, 'src', 'assets', 'brand', 'mmp-discovery-960.webp');
  for (const b of bundles) {
    const bundleInput = fs.existsSync(customBundlePhoto) ? fs.readFileSync(customBundlePhoto) : Buffer.from(buildHouseBundleSvg(b));
    const processed = await processImageDerivatives(bundleInput, {
      square: true,
      trim: false,
      background: STUDIO_BACKGROUND,
    });
    const derivatives = processed.derivatives.map((d) => {
      const fileName = `${b.productKey}-${d.width}.webp`;
      const outPath = path.join(OUT_DIR, fileName);
      fs.writeFileSync(outPath, d.webpBuffer);
      return {
        width: d.width,
        actualWidth: d.actualWidth,
        actualHeight: d.actualHeight,
        bytes: d.bytes,
        file: path.relative(ROOT, outPath).replace(/\\/g, '/'),
        storagePath: `perfumes/${fileName}`,
        outPath,
      };
    });
    results.push({
      ...b,
      matchedTitle: b.sourceTitle,
      sourceLabel: 'makemyperfume-atelier-bundle',
      imageUrl: null,
      status: 'ok',
      sourceDimensions: processed.sourceDimensions,
      dominantHex: processed.dominantHex,
      altText: 'Make My Perfume 6-Variety Discovery Gift Set',
      derivatives,
    });
  }

  const okResults = results.filter((r) => r.status === 'ok');
  fs.writeFileSync(urlCachePath, JSON.stringify(urlCache, null, 2));

  // Remove stale contact sheets before emitting fresh full-catalog sheets
  for (const f of fs.readdirSync(path.join(ROOT, 'scrollcraft', 'lab'))) {
    if (/^phase3-(full|site)-images-\d+\.png$/.test(f)) {
      fs.unlinkSync(path.join(ROOT, 'scrollcraft', 'lab', f));
    }
  }

  const sheets = [];
  const tiles = okResults.map((r) => ({
    label: `${r.barcode || 'NO-BC'} ${r.sourceTitle}`,
    filePath: r.derivatives.find((d) => d.width === 480).outPath,
  }));
  for (let start = 0; start < tiles.length; start += 24) {
    const sheetIdx = Math.floor(start / 24) + 1;
    const sheet = await writeContactSheet(
      tiles.slice(start, start + 24),
      path.join(ROOT, 'scrollcraft', 'lab', `phase3-full-sheet-${sheetIdx}.png`),
    );
    if (sheet) sheets.push(sheet);
  }

  fs.writeFileSync(QUEUE_OUT, JSON.stringify({ unmatchedCount: unmatched.length, items: unmatched }, null, 2));

  const manifestData = okResults.map((r) => ({
    slug: r.productKey,
    productKey: r.productKey,
    barcode: r.barcode,
    sourceTitle: r.sourceTitle,
    matchedTitle: r.matchedTitle,
    sourceLabel: r.sourceLabel,
    imageUrl: r.imageUrl,
    sourceDimensions: r.sourceDimensions,
    dominantHex: r.dominantHex,
    derivatives: r.derivatives.map(({ outPath: _omit, ...rest }) => rest),
  }));
  fs.writeFileSync(path.join(OUT_DIR, 'manifest.json'), JSON.stringify(manifestData, null, 2));

  fs.mkdirSync(path.dirname(SQL_OUT), { recursive: true });
  fs.writeFileSync(
    SQL_OUT,
    buildProductImagesSql(
      okResults.map((r) => ({
        productKey: r.productKey,
        sourceTitle: r.sourceTitle,
        altText: r.altText,
        sourceLabel: r.sourceLabel,
        derivatives: r.derivatives,
      })),
      { publicBaseUrl },
    ),
  );

  fs.writeFileSync(
    REPORT_OUT,
    buildPhase3Report({ results, unmatched, sheets, sqlOutPath: SQL_OUT, publicBaseUrl }),
  );

  console.log(
    `queued=${results.length} downloaded_ok=${okResults.length} errors=${results.length - okResults.length} unmatched=${unmatched.length} contact_sheets=${sheets.length}`,
  );
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main().catch((err) => {
    console.error(err instanceof Error ? err.message : String(err));
    process.exit(1);
  });
}
