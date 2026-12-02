import { Layers, PenTool, Sparkles } from 'lucide-react';
import { TIERS, type Product as ProductT, type Variant } from '../data/catalog';
import { formatINR } from '../lib/format';
import { NoteGlyph } from './NoteGlyph';
import styles from './ProductGalleryViews.module.css';

const TIER_TIMING: Record<(typeof TIERS)[number], { label: string; timing: string }> = {
  top: { label: 'Top notes', timing: 'First 15 min · Opening' },
  heart: { label: 'Heart notes', timing: '15 min – 4 hrs · Core' },
  base: { label: 'Base notes', timing: '4 – 12+ hrs · Drydown' },
};

function bottleDimensions(sizeMl: number): { capW: number; capH: number; bodyW: number; bodyH: number; isAttar: boolean } {
  if (sizeMl <= 6) return { capW: 12, capH: 10, bodyW: 16, bodyH: 42, isAttar: true };
  if (sizeMl <= 12) return { capW: 14, capH: 11, bodyW: 20, bodyH: 52, isAttar: true };
  if (sizeMl <= 30) return { capW: 18, capH: 13, bodyW: 32, bodyH: 48, isAttar: false };
  if (sizeMl <= 50) return { capW: 22, capH: 15, bodyW: 40, bodyH: 58, isAttar: false };
  return { capW: 26, capH: 17, bodyW: 48, bodyH: 70, isAttar: false };
}

export function ProductLabelStage({
  product,
  activeSize,
  sku,
  customInscription,
}: {
  product: ProductT;
  activeSize: number;
  sku?: string;
  customInscription: string;
}) {
  const inscription = customInscription.trim();
  const topNotes = product.notes.top.slice(0, 2).join(' · ');

  return (
    <div className={`${styles.cardStage} ${styles.labelStage}`} aria-label={`${product.name} bespoke label preview`}>
      <div className={styles.linenBoxBackdrop}>
        <div className={styles.labelPaper}>
          <p className={styles.labelBrand}>Make My Perfume</p>

          <div className={styles.labelCenter}>
            <p className={styles.labelFamily}>{product.collection} Atelier</p>
            <h2 className={styles.labelTitle}>{product.name}</h2>
            {topNotes && <p className={styles.labelNotes}>{topNotes}</p>}

            <div className={styles.labelInscriptionBox}>
              <span className={styles.labelInscriptionLabel}>
                {inscription ? 'Custom Flacon Inscription' : 'Bespoke Label'}
              </span>
              {inscription ? (
                <p className={styles.labelInscriptionValue}>{inscription}</p>
              ) : (
                <p className={styles.labelInscriptionEmpty}>Type in &ldquo;Personalise Flacon&rdquo; to preview</p>
              )}
            </div>
          </div>

          <p className={styles.labelMeta}>
            {activeSize} ml · {activeSize <= 12 ? 'Pure Oil Extrait' : 'Eau de Parfum'}
            {sku ? ` · ${sku}` : ''}
          </p>
        </div>
      </div>
    </div>
  );
}

export function ProductPyramidStage({ product }: { product: ProductT }) {
  return (
    <div className={`${styles.cardStage} ${styles.pyramidStage}`} aria-label={`${product.name} olfactory pyramid`}>
      <div>
        <div className={styles.stageHeader}>
          <span className={styles.stageEyebrow}>
            <NoteGlyph family={product.collection} size={16} />
            Olfactory Architecture
          </span>
          <span className={styles.tierTiming}>{product.collection}</span>
        </div>
        <p className={styles.stageTagline}>&ldquo;{product.tagline}&rdquo;</p>
      </div>

      <div className={styles.pyramidTiers}>
        {TIERS.map((tier) => (
          <div key={tier} className={styles.tierCard}>
            <div className={styles.tierTop}>
              <span className={styles.tierName}>{TIER_TIMING[tier].label}</span>
              <span className={styles.tierTiming}>{TIER_TIMING[tier].timing}</span>
            </div>
            <p className={styles.tierNotes}>{product.notes[tier].join(' · ')}</p>
          </div>
        ))}
      </div>

      <div className={styles.stageFooter}>
        <span>Hand-blended at Chennai Atelier</span>
        <span>{product.collection} · Fine Extract</span>
      </div>
    </div>
  );
}

export function ProductFormatStage({
  product,
  variants,
  activeSize,
  onSelectSize,
}: {
  product: ProductT;
  variants: Variant[];
  activeSize: number;
  onSelectSize: (sizeMl: number) => void;
}) {
  const isAttarSelected = activeSize <= 12;

  return (
    <div className={`${styles.cardStage} ${styles.formatStage}`} aria-label={`${product.name} size and format scale`}>
      <div>
        <div className={styles.stageHeader}>
          <span className={styles.stageEyebrow}>
            <Sparkles size={15} strokeWidth={1.6} aria-hidden="true" />
            Format &amp; Volume Scale
          </span>
          <span className={styles.tierTiming}>
            Selected: {activeSize} ml {isAttarSelected ? 'Attar Oil' : 'EDP Spray'}
          </span>
        </div>
        <p className={styles.stageTagline}>
          {isAttarSelected
            ? 'Concentrated alcohol-free roll-on oil — 10–14 hrs skin longevity.'
            : 'Fine mist atomiser spray — generous projection & sillage.'}
        </p>
      </div>

      <div className={styles.formatGrid} role="group" aria-label="Select size from scale">
        {variants.map((v) => {
          const dims = bottleDimensions(v.sizeMl);
          const isActive = v.sizeMl === activeSize;
          return (
            <button
              key={v.sku}
              type="button"
              aria-pressed={isActive}
              className={`${styles.formatOptionBtn} ${isActive ? styles.formatOptionActive : ''}`}
              onClick={() => onSelectSize(v.sizeMl)}
            >
              <span className={styles.bottleSilhouetteWrap} aria-hidden="true">
                <span className={styles.bottleSilhouette}>
                  <span className={styles.bottleCap} style={{ width: dims.capW, height: dims.capH }} />
                  <span
                    className={`${styles.bottleBody} ${dims.isAttar ? styles.bottleBodyAttar : ''}`}
                    style={{ width: dims.bodyW, height: dims.bodyH }}
                  />
                </span>
              </span>
              <span className={styles.formatSizeText}>{v.sizeMl} ml</span>
              <span className={styles.formatKindText}>{dims.isAttar ? 'Attar Oil' : 'EDP Spray'}</span>
              <span className={styles.formatPriceText}>{formatINR(v.price)}</span>
            </button>
          );
        })}
      </div>

      <div className={styles.stageFooter}>
        <span>Tap any bottle to switch size</span>
        <span>{product.name}</span>
      </div>
    </div>
  );
}

export function GalleryThumbBadge({
  kind,
  family,
}: {
  kind: 'Label' | 'Notes' | 'Format';
  family: ProductT['collection'];
}) {
  if (kind === 'Label') {
    return (
      <span className={styles.thumbMini}>
        <PenTool size={15} strokeWidth={1.6} aria-hidden="true" />
        <span className={styles.thumbMiniLabel}>Label</span>
      </span>
    );
  }
  if (kind === 'Notes') {
    return (
      <span className={styles.thumbMini}>
        <NoteGlyph family={family} size={15} />
        <span className={styles.thumbMiniLabel}>Notes</span>
      </span>
    );
  }
  return (
    <span className={styles.thumbMini}>
      <Layers size={15} strokeWidth={1.6} aria-hidden="true" />
      <span className={styles.thumbMiniLabel}>Format</span>
    </span>
  );
}
