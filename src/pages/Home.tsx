import { useMemo, useRef, useState } from 'react';
import { NarrativeStage } from '../narrative/NarrativeStage';
import { Link, useLoaderData } from 'react-router';
import { Moon, Sun } from 'lucide-react';
import type { Product } from '../data/catalog';
import {
  curatedMoodGroups,
  dualSpotlight,
  drydownShowcase,
  narrativeShowcase,
  type CarouselItem,
  type ScentMoodKey,
} from '../data/selections';
import { listFamilies, listHomepageCarousels, listProducts } from '../data/repository';
import { useNarrativeTier } from '../narrative/useNarrativeTier';
import { Botanical } from '../components/Botanical';
import { BottlePreview } from '../components/BottlePreview';
import { Button, ButtonAnchor, ButtonLink } from '../components/Button';
import { CollectionBottle } from '../components/CollectionBottle';
import { Drydown } from '../components/Drydown';
import { Interactive3DGifting } from '../components/Interactive3DGifting';
import { NoteGlyph } from '../components/NoteGlyph';
import { FamilyRing } from '../components/FamilyRing';
import { ImageryPending } from '../components/ImageryPending';
import { IngredientField } from '../components/IngredientField';
import { MistField } from '../components/MistField';
import { ProductCard } from '../components/ProductCard';
import { ProductCarousel } from '../components/ProductCarousel';
import { Reveal } from '../components/Reveal';
import { useBag } from '../store/bag';
import { useToast } from '../store/toast';
import { useMedia, useScrollProgress } from '../scroll/useScrollProgress';
import sunflowers800 from '../assets/editorial/sunflowers-800.webp';
import sunflowers1400 from '../assets/editorial/sunflowers-1400.webp';
import spray800 from '../assets/editorial/spray-still-life-800.webp';
import spray1400 from '../assets/editorial/spray-still-life-1400.webp';
import styles from './Home.module.css';

export async function loader() {
  const [products, families, carousels] = await Promise.all([listProducts(), listFamilies(), listHomepageCarousels()]);
  return { products, families, carousels };
}

/** Mood lines from the previous site's scent tiles (only these three had them). */
const FAMILY_MOOD: Record<string, string> = {
  Fresh: 'Energize. Vitalize. Awaken.',
  Floral: 'Fruity. Bloom. Candylicious.',
  Woody: 'Exotic. Sensual. Subtle.',
};

/**
 * "From Nature to Signature": one continuous vertical sequence
 * (Ingredients → Composition and families → Bottle and collection → Ritual →
 * Signature), then the Drydown, then Make yours. Every stage carries real
 * content in normal flow. Full tier: one sticky Three.js stage behind the
 * stages follows them as they scroll past. Still tier: each
 * `[data-scene-slot]` holds the static composition instead.
 */
export default function Home() {
  const { products, families, carousels } = useLoaderData() as {
    products: Product[];
    families: string[];
    carousels: {
      trending: CarouselItem[];
      newArrivals: CarouselItem[];
      signature: CarouselItem[];
      onSale: CarouselItem[];
    };
  };
  const [carouselTab, setCarouselTab] = useState<'trending' | 'newArrivals' | 'onSale' | 'signature'>('trending');
  const [activeMoodKey, setActiveMoodKey] = useState<ScentMoodKey>('fresh-marine');
  const { tier, fail } = useNarrativeTier();
  const sequence = useRef<HTMLDivElement>(null);

  const addProduct = useBag((s) => s.addProduct);
  const showToast = useToast((s) => s.show);

  const hero = useRef<HTMLElement>(null);
  const desktop = useMedia('(min-width: 900px)');
  const reduced = useMedia('(prefers-reduced-motion: reduce)');
  useScrollProgress(hero, { mode: 'exit', enabled: desktop && !reduced });

  const familyItems = useMemo(
    () => families.map((family) => ({ family, scent: products.find((p) => p.collection === family)?.name ?? '' })),
    [families, products],
  );
  const showcaseSix = useMemo(() => narrativeShowcase(products), [products]);
  const drydownSix = useMemo(() => drydownShowcase(products), [products]);
  const spotlight = useMemo(() => dualSpotlight(products), [products]);
  const moodGroups = useMemo(() => curatedMoodGroups(products), [products]);
  const activeMoodGroup = useMemo(
    () => moodGroups.find((m) => m.key === activeMoodKey) ?? moodGroups[0],
    [moodGroups, activeMoodKey],
  );

  const carouselTabs = useMemo(
    () => [
      { id: 'trending', label: 'Trending', count: carousels.trending.length },
      { id: 'newArrivals', label: 'New Arrivals', count: carousels.newArrivals.length },
      ...(carousels.onSale.length > 0 ? [{ id: 'onSale', label: 'On Sale', count: carousels.onSale.length }] : []),
      { id: 'signature', label: 'Signature', count: carousels.signature.length },
    ],
    [carousels],
  );

  const activeCarousel = useMemo(() => {
    switch (carouselTab) {
      case 'newArrivals':
        return {
          eyebrow: 'Just bottled',
          title: 'New',
          accentWord: 'arrivals.',
          items: carousels.newArrivals,
          viewAllTo: '/collection?sort=newest',
        };
      case 'onSale':
        return {
          eyebrow: 'Special promotions',
          title: 'On',
          accentWord: 'sale.',
          items: carousels.onSale,
          viewAllTo: '/collection?sort=price-asc',
        };
      case 'signature':
        return {
          eyebrow: 'House editions',
          title: 'Signature',
          accentWord: 'perfumes.',
          items: carousels.signature,
          viewAllTo: '/collection?sort=featured',
        };
      case 'trending':
      default:
        return {
          eyebrow: 'Most loved right now',
          title: 'Trending',
          accentWord: 'perfumes.',
          items: carousels.trending,
          viewAllTo: '/collection?sort=popularity',
        };
    }
  }, [carouselTab, carousels]);

  // Stage 3: the bottle takes the light of the card at the centre of the screen.
  const cards = useRef<HTMLUListElement>(null);

  return (
    <div className={styles.narrative} data-tier={tier}>
      <div ref={sequence} className={styles.sequence}>
      {tier === 'full' && <NarrativeStage sequence={sequence} onFailure={fail} />}
      {/* ── 1. Ingredients ───────────────────────────────────────────── */}
      <section ref={hero} className={styles.hero} aria-labelledby="hero-title" data-stage="ingredients">
        <div className={`${styles.heroInner} page-width`}>
          <div className={styles.heroCopy}>
            <p className="eyebrow">Make My Perfume</p>
            <h1 id="hero-title" className={styles.heroTitle}>
              <span className={styles.heroCaps}>Your scent.</span> <em>Your signature.</em>
            </h1>
            <p className={styles.heroLede}>
              Fragrance composed in layers: a bright first thought, a textured middle, and a base that stays close.
            </p>
            <div className={styles.heroActions}>
              {/* Shopping is never behind the story: this jumps straight to stage 3. */}
              <ButtonAnchor href="#collection">Shop the collection</ButtonAnchor>
              <ButtonAnchor href="#make" variant="quiet" arrow>
                Make yours
              </ButtonAnchor>
            </div>
          </div>
          <div className={styles.heroArt} data-scene-slot="vessel">
            <IngredientField />
            <div className={styles.flaskLayer}>
              <div className={styles.flask}>
                <ImageryPending subject="Make My Perfume house fragrance" family="Warm" shape="flask" ratio="100 / 130" fill="load" />
              </div>
            </div>
            <div className={styles.sprigLayer} aria-hidden="true">
              <Botanical className={styles.sprig} />
            </div>
          </div>
        </div>
      </section>

      {/* ── 2. Composition and the six families ──────────────────────── */}
      <section className={`${styles.composition} page-width`} aria-labelledby="story-title" data-stage="composition">
        <Reveal className={styles.compositionHead}>
          <figure className={styles.editorial}>
            <img
              src={sunflowers800}
              srcSet={`${sunflowers800} 800w, ${sunflowers1400} 1400w`}
              sizes="(min-width: 960px) 28rem, 90vw"
              width={800}
              height={533}
              alt="Sunflowers in full bloom, filling the frame"
              loading="lazy"
              decoding="async"
            />
                      </figure>
          <p className="eyebrow">Our point of view</p>
          <h2 id="story-title" className={styles.h2Center}>
            Made for the <em>in-between.</em>
          </h2>
          <p className={styles.lede}>
            Make My Perfume is an independent fragrance studio for people who find meaning in the small rituals.
          </p>
        </Reveal>
        <FamilyRing items={familyItems} />
      </section>

      {/* ── 3. Bottle and the collection ─────────────────────────────── */}
      <section id="collection" className={styles.collection} aria-labelledby="collection-title" data-stage="bottle" tabIndex={-1}>
        <div className={`${styles.collectionInner} page-width`}>
          <div className={styles.collectionContent}>
            <Reveal as="header" className={styles.collectionHead}>
              <p className="eyebrow eyebrow--lead">The collection</p>
              <h2 id="collection-title" className={styles.h2}>
                Six scents, <em>as they stand.</em>
              </h2>
            </Reveal>
            <ul ref={cards} className={styles.cards}>
              {showcaseSix.map((p) => (
                <li key={p.slug} data-active-key={p.slug}>
                  <ProductCard product={p} compact />
                </li>
              ))}
            </ul>
          </div>
          <div className={styles.bottleColumn} data-scene-slot="bottle">
            <div className={styles.bottleSticky}>
              <CollectionBottle cards={cards} products={showcaseSix} />
            </div>
          </div>
        </div>
      </section>

      {/* ── 4. Ritual: the implied gesture ───────────────────────────── */}
      <section className={styles.ritual} aria-labelledby="ritual-title" data-stage="ritual">
        <div className={`${styles.ritualInner} page-width`}>
          <div className={styles.ritualArt} data-scene-slot="spray">
            <div className={styles.ritualBottle}>
              <MistField className={styles.mist} />
              <BottlePreview house capOff />
            </div>
          </div>
          <Reveal className={styles.ritualCopy}>
            <h2 id="ritual-title" className={styles.ritualLine}>
              Built to leave <em>a mark.</em>
            </h2>
            <figure className={`${styles.editorial} ${styles.editorialTall}`}>
              <img
                src={spray800}
                srcSet={`${spray800} 800w, ${spray1400} 1400w`}
                sizes="(min-width: 960px) 20rem, 70vw"
                width={800}
                height={1200}
                alt="Unbranded glass bottles misting in warm light on an ochre ground"
                loading="lazy"
                decoding="async"
              />
                          </figure>
          </Reveal>
        </div>
      </section>

      {/* ── 5. Signature: the bookend, where the mist becomes words ──── */}
      <section className={styles.signatureStage} aria-labelledby="signature-title" data-stage="signature">
        <div className="page-width">
          <h2 id="signature-title" className={styles.signatureTitle} data-scene-slot="type">
            <span className={styles.heroCaps}>Your scent.</span> <em>Your signature.</em>
          </h2>
        </div>
      </section>
      </div>

      {/* ── The Drydown (existing signature section) ─────────────────── */}
      <Drydown products={drydownSix} />

      {/* ── Explore scents: every family, one tile each ──────────────── */}
      <section className={`${styles.explore} page-width`} aria-labelledby="explore-title">
        <Reveal as="header" className={styles.sectionHead}>
          <p className="eyebrow eyebrow--lead">Explore scents</p>
          <h2 id="explore-title" className={styles.h2}>
            Begin with <em>a mood.</em>
          </h2>
        </Reveal>
        <ul className={styles.tiles}>
          {familyItems.map(({ family, scent }) => (
            <li key={family}>
              <Link to={`/collection?family=${encodeURIComponent(family)}`} className={styles.tile}>
                <span className={styles.tileArt} aria-hidden="true">
                  {family === 'Floral' ? (
                    <img src={sunflowers800} srcSet={`${sunflowers800} 800w, ${sunflowers1400} 1400w`} sizes="(min-width: 960px) 26rem, 90vw" width={800} height={533} alt="" loading="lazy" decoding="async" />
                  ) : (
                    <ImageryPending subject="" family={family} shape="frame" ratio="3 / 2" />
                  )}
                </span>
                <span className={styles.tileText}>
                  <span className={styles.tileFamily}>
                    <NoteGlyph family={family} size={18} />
                    {family}
                  </span>
                  <span className={styles.tileMood}>{FAMILY_MOOD[family] ?? scent}</span>
                </span>
              </Link>
            </li>
          ))}
        </ul>
      </section>

      {/* ── Featured Multi-Collection Carousel (Trending, New Arrivals, Sale) ── */}
      <ProductCarousel
        eyebrow="Curated Masterpieces"
        title={activeCarousel.title}
        accentWord={activeCarousel.accentWord}
        items={activeCarousel.items}
        viewAllTo={activeCarousel.viewAllTo}
        tabs={carouselTabs}
        activeTab={carouselTab}
        onTabChange={(id) => setCarouselTab(id as any)}
      />

      {/* ── 1. Editorial Dual Spotlight Spread: Day vs Night Harmonies ── */}
      {spotlight && (
        <section className={`${styles.dualSection} page-width`} aria-labelledby="dual-title">
          <Reveal as="header" className={styles.sectionHeadRow}>
            <div>
              <p className="eyebrow eyebrow--lead">Editorial Contrasts</p>
              <h2 id="dual-title" className={styles.h2}>
                Day & Night <em>harmonies.</em>
              </h2>
            </div>
            <ButtonLink to="/collection" variant="quiet" arrow>
              Explore all 178 compositions
            </ButtonLink>
          </Reveal>
          <div className={styles.dualGrid}>
            {/* Solar Day Card */}
            <article className={styles.dualCard}>
              <div className={styles.dualImageCol}>
                {spotlight.solar.image ? (
                  <img
                    className={styles.dualPhoto}
                    src={spotlight.solar.image.src}
                    srcSet={spotlight.solar.image.srcSet}
                    alt={spotlight.solar.name}
                    loading="lazy"
                  />
                ) : (
                  <ImageryPending subject={spotlight.solar.name} family="Aquatic" shape="shoulder" ratio="1 / 1" />
                )}
              </div>
              <div className={styles.dualContent}>
                <span className={styles.dualTimeBadge}>
                  <Sun size={14} /> Solar Day · Crisp & Electric
                </span>
                <Link to={`/product/${spotlight.solar.slug}`} className={styles.dualTitle}>
                  {spotlight.solar.name}
                </Link>
                <p className={styles.dualQuote}>
                  "A brisk breath of Mediterranean grapefruit, Italian neroli, and sun-warmed white cedar."
                </p>
                <div className={styles.dualNotes}>
                  {(spotlight.solar.notes.top.length ? spotlight.solar.notes.top : ['Grapefruit', 'Neroli', 'White Cedar']).map(
                    (note) => (
                      <span key={note} className={styles.dualNoteTag}>
                        {note}
                      </span>
                    ),
                  )}
                </div>
                <div className={styles.dualFooter}>
                  <span className={styles.dualPrice}>₹{spotlight.solar.price}</span>
                  <Button
                    variant="quiet"
                    onClick={() => {
                      addProduct(spotlight.solar);
                      showToast(`Added ${spotlight.solar.name} to your bag.`, { label: 'View bag', to: '/bag' });
                    }}
                  >
                    Add to bag
                  </Button>
                </div>
              </div>
            </article>

            {/* Nocturne Velvet Card */}
            <article className={styles.dualCard}>
              <div className={styles.dualImageCol}>
                {spotlight.nocturne.image ? (
                  <img
                    className={styles.dualPhoto}
                    src={spotlight.nocturne.image.src}
                    srcSet={spotlight.nocturne.image.srcSet}
                    alt={spotlight.nocturne.name}
                    loading="lazy"
                  />
                ) : (
                  <ImageryPending subject={spotlight.nocturne.name} family="Woody" shape="shoulder" ratio="1 / 1" />
                )}
              </div>
              <div className={styles.dualContent}>
                <span className={styles.dualTimeBadge}>
                  <Moon size={14} /> Nocturne Velvet · Smoky & Opulent
                </span>
                <Link to={`/product/${spotlight.nocturne.slug}`} className={styles.dualTitle}>
                  {spotlight.nocturne.name}
                </Link>
                <p className={styles.dualQuote}>
                  "Smoky agarwood, aromatic cardamom, and an enveloping base of vanilla and amber resin."
                </p>
                <div className={styles.dualNotes}>
                  {(spotlight.nocturne.notes.top.length ? spotlight.nocturne.notes.top : ['Agarwood', 'Cardamom', 'Amber Resin']).map(
                    (note) => (
                      <span key={note} className={styles.dualNoteTag}>
                        {note}
                      </span>
                    ),
                  )}
                </div>
                <div className={styles.dualFooter}>
                  <span className={styles.dualPrice}>₹{spotlight.nocturne.price}</span>
                  <Button
                    variant="quiet"
                    onClick={() => {
                      addProduct(spotlight.nocturne);
                      showToast(`Added ${spotlight.nocturne.name} to your bag.`, { label: 'View bag', to: '/bag' });
                    }}
                  >
                    Add to bag
                  </Button>
                </div>
              </div>
            </article>
          </div>
        </section>
      )}

      {/* ── 2. Interactive Olfactory Mood Navigator ─────────────────── */}
      {activeMoodGroup && (
        <section className={`${styles.moodSection} page-width`} aria-labelledby="mood-title">
          <Reveal as="header" className={styles.sectionHeadRow}>
            <div>
              <p className="eyebrow eyebrow--lead">Sensory Intentions</p>
              <h2 id="mood-title" className={styles.h2}>
                Navigate by <em>olfactory mood.</em>
              </h2>
            </div>
            <ButtonLink to="/collection" variant="quiet" arrow>
              View collection
            </ButtonLink>
          </Reveal>

          {/* Interactive Mood Tabs */}
          <div className={styles.moodNav} role="tablist" aria-label="Fragrance Moods">
            {moodGroups.map((group) => {
              const isActive = group.key === activeMoodKey;
              return (
                <button
                  key={group.key}
                  type="button"
                  role="tab"
                  aria-selected={isActive}
                  className={[styles.moodBtn, isActive ? styles.activeMood : ''].join(' ')}
                  onClick={() => setActiveMoodKey(group.key)}
                >
                  <span>{group.icon}</span>
                  <span>{group.label}</span>
                </button>
              );
            })}
          </div>

          {/* Mood Tagline */}
          <p className={styles.moodTagline}>"{activeMoodGroup.tagline}"</p>

          {/* 4 Tailored, Non-repeating Fragrances for Active Mood */}
          <ul className={styles.bestGrid}>
            {activeMoodGroup.items.map((item) => (
              <li key={`mood-${activeMoodGroup.key}-${item.product.slug}`}>
                <ProductCard product={item.product} variant={item.variant} />
              </li>
            ))}
          </ul>
        </section>
      )}

      {/* ── 3. Interactive 3D Gifting Atelier Studio ─────────────────── */}
      <Interactive3DGifting products={products} />
    </div>
  );
}
