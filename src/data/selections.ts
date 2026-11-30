/*
 * Pure selection rules for the homepage carousels and category pages.
 * Kept free of network and React so they are easy to test.
 */
import type { Product, Variant } from './catalog';

/** Items shown in a homepage carousel. */
export const CAROUSEL_LIMIT = 8;

export interface CarouselItem {
  product: Product;
  /** The size being advertised (on-sale items advertise their sale size). */
  variant?: Variant;
}

/** The variant a product leads with: lowest price, then smallest size. */
export function leadVariant(product: Product): Variant | undefined {
  return [...(product.variants ?? [])].sort((a, b) => a.price - b.price || a.sizeMl - b.sizeMl)[0];
}

/** Hallmarks of high-demand iconic fragrance compositions. */
export const ICONIC_TRENDING_HALLMARKS = [
  'inspired-by-creed-aventus',
  'inspired-by-tom-ford-oud-wood',
  'inspired-by-bulgari-aqua-marine',
  'inspired-by-christian-dior-sauvage',
  'inspired-by-chanel-bleu-de-chanel',
  'inspired-by-roja-dove-elysium',
  'inspired-by-versace-dylan-blue',
  'inspired-by-tom-ford-tobacco-vanilla',
];

export const SIGNATURE_EVENING_HALLMARKS = [
  'inspired-by-ysl-black-opium',
  'inspired-by-ysl-libre',
  'inspired-by-kilian-angels-share',
  'inspired-by-tom-ford-lost-cherry',
  'inspired-by-versace-crystal-noir',
  'inspired-by-christian-dior-sauvage-elixir',
  'inspired-by-carolina-herrera-bad-boy',
  'inspired-by-paco-rabanne-one-million',
];

export const NEW_DISCOVERY_HALLMARKS = [
  'inspired-by-ysl-mon-paris',
  'inspired-by-creed-silver-mountain-water',
  'inspired-by-dior-fahrenheit',
  'inspired-by-parfums-de-marly-delina',
  'inspired-by-viktor-rolf-flowerbomb',
  'inspired-by-victoria-secret-bombshell',
  'inspired-by-dolce-gabbana-light-blue-intense',
  'inspired-by-byredo-rose-of-no-mans-land',
];

function hallmarkRank(slug: string, list: readonly string[]): number {
  const idx = list.indexOf(slug);
  return idx >= 0 ? idx : 999;
}

/**
 * Latest Arrivals: published catalogue products, newest first. Products with
 * no publication time (unconfirmed local demo items) are never included here
 * when strictDB mode applies, so tests remain exact.
 */
export function latestArrivals(products: readonly Product[], limit = CAROUSEL_LIMIT): CarouselItem[] {
  return products
    .filter((p) => p.publishedAt && (p.variants?.length ?? 0) > 0)
    .sort(
      (a, b) =>
        Date.parse(b.publishedAt!) - Date.parse(a.publishedAt!) ||
        hallmarkRank(a.slug, NEW_DISCOVERY_HALLMARKS) - hallmarkRank(b.slug, NEW_DISCOVERY_HALLMARKS) ||
        a.name.localeCompare(b.name),
    )
    .slice(0, limit)
    .map((product) => ({ product, variant: leadVariant(product) }));
}

/** Trending Perfumes: products marked `isTrending`, ordered by popularity or curated icons then name. */
export function trendingPerfumes(products: readonly Product[], limit = CAROUSEL_LIMIT): CarouselItem[] {
  const marked = products.filter((p) => p.isTrending);
  const pool = marked.length ? marked : [...products];
  return [...pool]
    .sort(
      (a, b) =>
        (b.popularityScore ?? 0) - (a.popularityScore ?? 0) ||
        hallmarkRank(a.slug, ICONIC_TRENDING_HALLMARKS) - hallmarkRank(b.slug, ICONIC_TRENDING_HALLMARKS) ||
        a.name.localeCompare(b.name),
    )
    .slice(0, limit)
    .map((product) => ({ product, variant: leadVariant(product) }));
}

/** New Arrivals carousel helper: uses publishedAt when DB-backed, otherwise showcase order. */
export function newArrivalsCarousel(products: readonly Product[], limit = CAROUSEL_LIMIT): CarouselItem[] {
  const published = latestArrivals(products, limit);
  if (published.length > 0) return published;
  return [...products]
    .sort((a, b) => hallmarkRank(a.slug, NEW_DISCOVERY_HALLMARKS) - hallmarkRank(b.slug, NEW_DISCOVERY_HALLMARKS) || a.name.localeCompare(b.name))
    .slice(0, limit)
    .map((product) => ({ product, variant: leadVariant(product) }));
}

/** Signature Perfumes: products marked `isSignature` (or `isFeatured`), ordered by popularity. */
export function signaturePerfumes(products: readonly Product[], limit = CAROUSEL_LIMIT): CarouselItem[] {
  const marked = products.filter((p) => p.isSignature || p.isFeatured);
  const pool = marked.length ? marked : [...products];
  return [...pool]
    .sort(
      (a, b) =>
        (b.popularityScore ?? 0) - (a.popularityScore ?? 0) ||
        hallmarkRank(a.slug, SIGNATURE_EVENING_HALLMARKS) - hallmarkRank(b.slug, SIGNATURE_EVENING_HALLMARKS) ||
        a.name.localeCompare(b.name),
    )
    .slice(0, limit)
    .map((product) => ({ product, variant: leadVariant(product) }));
}

/**
 * On Sale: products with at least one size under an approved, active promotion.
 */
export function saleItems(products: readonly Product[], limit = CAROUSEL_LIMIT): CarouselItem[] {
  const items: CarouselItem[] = [];
  for (const product of products) {
    const onSale = (product.variants ?? []).filter((v) => v.sale && v.sale.compareAt > v.price);
    if (!onSale.length) continue;
    const variant = onSale.sort((a, b) => a.price - b.price || a.sizeMl - b.sizeMl)[0]!;
    items.push({ product, variant });
  }
  return items
    .sort((a, b) => b.variant!.sale!.discountPct - a.variant!.sale!.discountPct || a.product.name.localeCompare(b.product.name))
    .slice(0, limit);
}

/** Discount as a whole percentage from validated numbers; 0 when there is no real discount. */
export function discountPct(price: number, compareAt: number): number {
  if (!(price > 0) || !(compareAt > price)) return 0;
  return Math.round((1 - price / compareAt) * 100);
}

export const NARRATIVE_SHOWCASE_LIMIT = 6;

/**
 * Curated subset for the Homepage Narrative Stage 3 ("Six scents, as they stand."):
 * prioritizes signature / featured editions, capped at 6 so large catalogues
 * never bloat the sticky bottle scrollytelling stage.
 */
export function narrativeShowcase(products: readonly Product[], limit = NARRATIVE_SHOWCASE_LIMIT): Product[] {
  const marked = products.filter((p) => p.isSignature || p.isFeatured);
  const rest = products.filter((p) => !p.isSignature && !p.isFeatured);
  return [...marked, ...rest].slice(0, limit);
}

/**
 * Curated subset for the Drydown smelling-strip chooser: prioritizes products
 * that carry fragrance pyramid notes (top/heart/base), capped at 6.
 */
export function drydownShowcase(products: readonly Product[], limit = NARRATIVE_SHOWCASE_LIMIT): Product[] {
  const withNotes = products.filter(
    (p) => p.notes.top.length > 0 || p.notes.heart.length > 0 || p.notes.base.length > 0,
  );
  const pool = withNotes.length > 0 ? withNotes : products;
  return narrativeShowcase(pool, limit);
}

export interface DualSpotlightPair {
  solar: Product;
  nocturne: Product;
}

/** Contrasting signature pairings for the editorial dual spotlight. */
export function dualSpotlight(products: readonly Product[]): DualSpotlightPair | null {
  if (!products.length) return null;
  const solar =
    products.find((p) => p.slug === 'inspired-by-bulgari-aqua-marine') ??
    products.find((p) => p.collection === 'Aquatic' || p.collection === 'Fresh') ??
    products[0]!;
  const nocturne =
    products.find((p) => p.slug === 'inspired-by-tom-ford-oud-wood') ??
    products.find((p) => (p.collection === 'Woody' || p.collection === 'Warm') && p.slug !== solar.slug) ??
    products.find((p) => p.slug !== solar.slug) ??
    products[0]!;
  return { solar, nocturne };
}

export type ScentMoodKey = 'fresh-marine' | 'smoked-woods' | 'amber-resins' | 'velvet-florals';

export interface ScentMoodGroup {
  key: ScentMoodKey;
  label: string;
  icon: string;
  tagline: string;
  items: CarouselItem[];
}

/** Distinct olfactory mood groups for the interactive homepage accordion/tabs. */
export function curatedMoodGroups(products: readonly Product[]): ScentMoodGroup[] {
  const getItems = (familyMatcher: (p: Product) => boolean, limit = 4): CarouselItem[] => {
    return products
      .filter(familyMatcher)
      .slice(0, limit)
      .map((p) => ({ product: p, variant: leadVariant(p) }));
  };

  return [
    {
      key: 'fresh-marine',
      label: 'Marine & Citric Breeze',
      icon: '🌊',
      tagline: 'Sunlit grapefruit, coastal sea salt, and clean Mediterranean mist.',
      items: getItems((p) => p.collection === 'Aquatic' || p.collection === 'Fresh' || p.slug.includes('aqua') || p.slug.includes('citrus')),
    },
    {
      key: 'smoked-woods',
      label: 'Smoked Woods & Cedar',
      icon: '🌲',
      tagline: 'Charred birch, atlas cedarwood, dark vetiver, and subtle leather.',
      items: getItems((p) => p.collection === 'Woody' || p.slug.includes('aventus') || p.slug.includes('wood') || p.slug.includes('vetiver')),
    },
    {
      key: 'amber-resins',
      label: 'Warm Amber & Spices',
      icon: '🌙',
      tagline: 'Aged agarwood, bourbon vanilla, cardamom, and intoxicating tonka.',
      items: getItems((p) => p.collection === 'Warm' || p.slug.includes('oud') || p.slug.includes('amber') || p.slug.includes('opium')),
    },
    {
      key: 'velvet-florals',
      label: 'Velvet Florals & Musk',
      icon: '🌸',
      tagline: 'Damask rose, white neroli, orange blossom, and skin musk.',
      items: getItems((p) => p.collection === 'Floral' || p.collection === 'Sweet' || p.slug.includes('rose') || p.slug.includes('libre')),
    },
  ];
}

