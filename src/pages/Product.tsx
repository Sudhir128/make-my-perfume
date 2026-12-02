import { useEffect, useState } from 'react';
import { Link, useLoaderData, useNavigate, type LoaderFunctionArgs } from 'react-router';
import { Check, ChevronRight, PenTool, ShieldCheck, ShoppingBag, Sparkles, Truck, Zap } from 'lucide-react';
import { trackSiteActivity } from '../data/activity';
import { TIERS, type Product as ProductT, type Variant } from '../data/catalog';
import { productImage } from '../data/productImages';
import { getProduct, listProducts } from '../data/repository';
import { formatINR } from '../lib/format';
import { useBag } from '../store/bag';
import { useToast } from '../store/toast';
import { Button } from '../components/Button';
import { ImageryPending } from '../components/ImageryPending';
import { NoteGlyph } from '../components/NoteGlyph';
import { ProductCard } from '../components/ProductCard';
import {
  GalleryThumbBadge,
  ProductFormatStage,
  ProductLabelStage,
  ProductPyramidStage,
} from '../components/ProductGalleryViews';
import { QuantityStepper } from '../components/QuantityStepper';
import NotFound from './NotFound';
import styles from './Product.module.css';

export async function loader({ params }: LoaderFunctionArgs) {
  const product = await getProduct(params.slug ?? '');
  const related = product ? (await listProducts()).filter((p) => p.slug !== product.slug).slice(0, 3) : [];
  return { product, related };
}

function evaluatePincode(pin: string) {
  const clean = pin.trim();
  if (!/^[1-9]\d{5}$/.test(clean)) {
    return {
      checked: true,
      valid: false,
      badge: 'Invalid PIN Code',
      message: 'Please enter a valid 6-digit Indian postal code.',
    };
  }
  try {
    localStorage.setItem('mmp.pincode', clean);
  } catch {}

  const prefix3 = parseInt(clean.slice(0, 3), 10);
  const prefix2 = parseInt(clean.slice(0, 2), 10);

  // Tamil Nadu / Chennai (600xxx to 643xxx)
  if (prefix2 >= 60 && prefix2 <= 64) {
    return {
      checked: true,
      valid: true,
      badge: 'Chennai Atelier Priority Dispatch',
      message: 'Dispatches today from Chennai Atelier. Estimated delivery in 1–2 business days via Blue Dart / Delhivery.',
    };
  }
  // Major Southern metros (Bengaluru 560, Hyderabad 500, Kerala 682/695, etc.)
  if ([560, 500, 682, 695, 570, 530, 520].includes(prefix3)) {
    return {
      checked: true,
      valid: true,
      badge: 'South Metro Air Express',
      message: 'Estimated delivery in 2–3 business days via Express Air Network.',
    };
  }
  // Other Tier 1 metros (Mumbai 400/401, Delhi-NCR 110/121/122/201, Pune 411, Kolkata 700, Ahmedabad 380)
  if ([400, 401, 110, 121, 122, 201, 411, 700, 380].includes(prefix3)) {
    return {
      checked: true,
      valid: true,
      badge: 'Metro Priority Air',
      message: 'Estimated delivery in 2–4 business days via Express Cargo.',
    };
  }
  // Rest of India
  return {
    checked: true,
    valid: true,
    badge: 'All-India Insured Dispatch',
    message: 'Estimated delivery in 3–5 business days across India via DTDC / Speed Post.',
  };
}

const TIER_LABEL = { top: 'Top notes', heart: 'Heart notes', base: 'Base notes' } as const;
const ART_VIEWS = ['Label', 'Notes', 'Format'] as const;
type View = 'Photo' | (typeof ART_VIEWS)[number];

function Viewer({
  product,
  view,
  variants,
  activeSize,
  sku,
  customInscription,
  onSelectSize,
}: {
  product: ProductT;
  view: View;
  variants: Variant[];
  activeSize: number;
  sku?: string;
  customInscription: string;
  onSelectSize: (sizeMl: number) => void;
}) {
  if (view === 'Label') {
    return (
      <ProductLabelStage
        product={product}
        activeSize={activeSize}
        sku={sku}
        customInscription={customInscription}
      />
    );
  }
  if (view === 'Notes') {
    return <ProductPyramidStage product={product} />;
  }
  if (view === 'Format') {
    return (
      <ProductFormatStage
        product={product}
        variants={variants}
        activeSize={activeSize}
        onSelectSize={onSelectSize}
      />
    );
  }
  const photo = product.image ?? productImage(product.slug);
  if (photo) {
    return (
      <img
        className={styles.photo}
        src={photo.src}
        srcSet={photo.srcSet}
        sizes="(min-width: 960px) 46vw, 92vw"
        width={960}
        height={960}
        alt={photo.alt}
        decoding="async"
      />
    );
  }
  return (
    <ImageryPending
      subject={product.name}
      family={product.collection}
      shape="frame"
      ratio="1 / 1"
    />
  );
}

export default function Product() {
  const { product, related } = useLoaderData() as { product: ProductT | null; related: ProductT[] };
  const photo = product ? product.image ?? productImage(product.slug) : null;
  const views: View[] = photo ? ['Photo', ...ART_VIEWS] : [...ART_VIEWS];
  const [view, setView] = useState<View>(photo ? 'Photo' : 'Label');
  const variants: Variant[] = product?.variants?.length
    ? product.variants
    : product
      ? [{ sku: product.sku ?? `${product.slug.toUpperCase()}-${product.sizeMl}`, sizeMl: product.sizeMl, price: product.price, availability: product.availability }]
      : [];
  const defaultVariant = variants.find((v) => v.sizeMl === product?.sizeMl) ?? variants[0];
  const [selectedSize, setSelectedSize] = useState<number>(defaultVariant?.sizeMl ?? product?.sizeMl ?? 50);
  const [qty, setQty] = useState(1);
  const [personaliseOpen, setPersonaliseOpen] = useState(false);
  const [customInscription, setCustomInscription] = useState('');
  const [pincode, setPincode] = useState(() => {
    try {
      return localStorage.getItem('mmp.pincode') || '';
    } catch {
      return '';
    }
  });
  const [deliveryResult, setDeliveryResult] = useState<{ checked: boolean; valid: boolean; message: string; badge?: string } | null>(null);

  const addProduct = useBag((s) => s.addProduct);
  const show = useToast((s) => s.show);
  const navigate = useNavigate();

  useEffect(() => {
    if (product) {
      setView(photo ? 'Photo' : 'Label');
      setSelectedSize(defaultVariant?.sizeMl ?? product.sizeMl);
      trackSiteActivity('product.viewed', 'product', product.slug, `Viewed ${product.name}`);
    }
  }, [product?.slug]);

  useEffect(() => {
    if (pincode && /^[1-9]\d{5}$/.test(pincode.trim())) {
      setDeliveryResult(evaluatePincode(pincode));
    }
  }, []);

  if (!product) return <NotFound />;

  const activeVariant = variants.find((v) => v.sizeMl === selectedSize) ?? defaultVariant ?? variants[0]!;
  const activePrice = activeVariant?.price ?? product.price;
  const activeSize = activeVariant?.sizeMl ?? product.sizeMl;
  const activeSale = activeVariant?.sale;
  const outOfStock = (activeVariant?.availability ?? product.availability) === 'out_of_stock';

  const selectedProduct: ProductT = {
    ...product,
    price: activePrice,
    sizeMl: activeSize,
    sku: activeVariant?.sku ?? product.sku,
  };

  const add = () => {
    const inscription = customInscription.trim() || undefined;
    addProduct(selectedProduct, qty, inscription);
    const suffix = inscription ? ` (inscribed "${inscription}")` : '';
    trackSiteActivity('bag.item_added', 'product', product.slug, `Added ${qty} × ${product.name} (${activeSize} ml)${suffix} to bag`);
    show(`${qty} × ${product.name}${suffix} added to your bag.`, { label: 'View bag', to: '/bag' });
  };

  const buyNow = () => {
    const inscription = customInscription.trim() || undefined;
    addProduct(selectedProduct, qty, inscription);
    const suffix = inscription ? ` (inscribed "${inscription}")` : '';
    trackSiteActivity('bag.item_added', 'product', product.slug, `Buy now ${qty} × ${product.name} (${activeSize} ml)${suffix}`);
    navigate('/bag');
  };

  const handleCheckPincode = (code: string) => {
    setDeliveryResult(evaluatePincode(code));
  };

  return (
    <div className={styles.page}>
      <nav className={`${styles.crumbs} page-width`} aria-label="Breadcrumb">
        <ol>
          <li>
            <Link to="/">Home</Link>
          </li>
          <li>
            <ChevronRight size={14} strokeWidth={1.5} aria-hidden="true" />
            <Link to="/collection">Collection</Link>
          </li>
          <li>
            <ChevronRight size={14} strokeWidth={1.5} aria-hidden="true" />
            <Link to={`/collection?family=${encodeURIComponent(product.collection)}`}>{product.collection}</Link>
          </li>
          <li aria-current="page">
            <ChevronRight size={14} strokeWidth={1.5} aria-hidden="true" />
            <span>{product.name}</span>
          </li>
        </ol>
      </nav>

      <div className={`${styles.layout} page-width`}>
        <section className={styles.gallery} aria-label={`${product.name} images`}>
          <div className={styles.stage}>
            <Viewer
              product={product}
              view={view}
              variants={variants}
              activeSize={activeSize}
              sku={activeVariant?.sku}
              customInscription={customInscription}
              onSelectSize={setSelectedSize}
            />
          </div>
          <div className={styles.thumbs} role="group" aria-label="Choose a view">
            {views.map((v) => (
              <button key={v} type="button" className={styles.thumb} aria-pressed={view === v} aria-label={`${v} view`} onClick={() => setView(v)}>
                <span className={styles.thumbArt} aria-hidden="true">
                  {v === 'Photo' ? (
                    photo ? (
                      <img className={styles.thumbPhoto} src={photo.src} srcSet={photo.srcSet} sizes="80px" width={480} height={480} alt="" decoding="async" />
                    ) : (
                      <ImageryPending subject="" family={product.collection} shape="frame" ratio="1 / 1" />
                    )
                  ) : (
                    <GalleryThumbBadge kind={v} family={product.collection} />
                  )}
                </span>
              </button>
            ))}
          </div>
        </section>

        <section className={styles.info} aria-labelledby="product-title">
          <p className={styles.family}>
            <NoteGlyph family={product.collection} size={18} />
            {product.collection} collection
          </p>
          <h1 id="product-title" className={styles.name}>
            {product.name}
          </h1>
          <p className={styles.tagline}>{product.tagline}</p>
          <p className={styles.description}>{product.description}</p>

          <div className={styles.priceBlock}>
            <p className={styles.price}>
              <span className="visually-hidden">Price </span>
              <span className="tabular">{formatINR(activePrice)}</span>
            </p>
            {activeSale && (
              <s className={`${styles.compareAt} tabular`}>
                <span className="visually-hidden">Was </span>
                {formatINR(activeSale.compareAt)}
              </s>
            )}
            <p className={styles.perSize}>
              for {activeSize} ml{activeVariant?.label ? ` · ${activeVariant.label}` : ''}
            </p>
          </div>

          <div className={styles.option}>
            <div className={styles.optionHeader}>
              <p className={styles.optionLabel} id="size-label">
                Size &amp; Format
              </p>
              {activeSize > 0 && (
                <span className={styles.unitRateBadge}>
                  ₹{(activePrice / activeSize).toFixed(1)}/ml
                </span>
              )}
            </div>
            {variants.length > 1 ? (
              <div className={styles.sizeRow} role="radiogroup" aria-labelledby="size-label">
                {variants.map((v) => {
                  const isLargest = v.sizeMl >= 50 && v.sizeMl === Math.max(...variants.map((m) => m.sizeMl));
                  const perMl = (v.price / v.sizeMl).toFixed(1);
                  return (
                    <button
                      key={v.sku}
                      type="button"
                      role="radio"
                      aria-checked={v.sizeMl === activeSize}
                      className={`${styles.sizeOption} ${isLargest ? styles.bestValueOption : ''}`}
                      onClick={() => setSelectedSize(v.sizeMl)}
                    >
                      <span className={styles.sizeTitle}>{v.sizeMl} ml</span>
                      <span className={styles.sizeFormat}>
                        {v.label ? v.label : v.sizeMl <= 12 ? 'Attar Oil' : 'EDP Spray'}
                      </span>
                      <span className={styles.sizeRate}>₹{perMl}/ml</span>
                      {isLargest && <span className={styles.bestValTag}>Best Value</span>}
                    </button>
                  );
                })}
              </div>
            ) : (
              <p className={styles.sizeChip} aria-labelledby="size-label">
                {activeSize} ml{activeVariant?.label ? ` · ${activeVariant.label}` : ''}
              </p>
            )}
          </div>

          <div className={styles.personaliseCard}>
            <button
              type="button"
              className={styles.personaliseToggle}
              aria-expanded={personaliseOpen}
              onClick={() => setPersonaliseOpen((o) => !o)}
            >
              <div className={styles.personaliseLeft}>
                <PenTool size={16} className={styles.personaliseIcon} aria-hidden="true" />
                <div>
                  <span className={styles.personaliseTitle}>Personalise Flacon Inscription</span>
                  <span className={styles.personaliseSubtitle}>
                    Complimentary Atelier hand-printed name or message on label
                  </span>
                </div>
              </div>
              <span className={styles.personaliseAction}>
                {personaliseOpen ? 'Hide' : customInscription ? 'Edit inscription' : '+ Inscribe'}
              </span>
            </button>
            {personaliseOpen && (
              <div className={styles.personaliseBody}>
                <label htmlFor="custom-inscription" className={styles.inscriptionLabel}>
                  Recipient Name, Monogram or Inscription (up to 24 characters)
                </label>
                <div className={styles.inscriptionInputRow}>
                  <input
                    id="custom-inscription"
                    type="text"
                    maxLength={24}
                    value={customInscription}
                    onChange={(e) => setCustomInscription(e.target.value)}
                    placeholder="e.g. Rahul, For My Love, Reserve 2026"
                    className={styles.inscriptionInput}
                  />
                  {customInscription && (
                    <button
                      type="button"
                      className={styles.clearInscription}
                      onClick={() => setCustomInscription('')}
                      aria-label="Clear inscription"
                    >
                      Clear
                    </button>
                  )}
                </div>
                {customInscription.trim() ? (
                  <div className={styles.inscriptionPreview}>
                    <Sparkles size={14} aria-hidden="true" />
                    <span>
                      Label will be custom printed: <strong>&ldquo;{customInscription.trim()}&rdquo;</strong>
                    </span>
                  </div>
                ) : (
                  <p className={styles.inscriptionHint}>
                    Printed onto the bottle&rsquo;s fine paper label at our Chennai Atelier prior to sealing.
                  </p>
                )}
              </div>
            )}
          </div>

          <div className={styles.buy}>
            <QuantityStepper value={qty} onChange={(n) => setQty(Math.min(10, Math.max(1, n)))} label={product.name} />
            <Button className={styles.addButton} onClick={add} disabled={outOfStock}>
              <ShoppingBag size={17} strokeWidth={1.5} aria-hidden="true" />
              {outOfStock ? 'Out of stock' : 'Add to bag'}
            </Button>
          </div>
          <Button
            variant="ghost"
            className={styles.buyNow}
            disabled={outOfStock}
            onClick={buyNow}
          >
            <Zap size={16} strokeWidth={1.5} aria-hidden="true" />
            Buy now
          </Button>

          <div className={styles.trustStrip}>
            <div className={styles.trustItem}>
              <ShieldCheck size={16} className={styles.trustIcon} aria-hidden="true" />
              <span>100% Fine Oil Extract &middot; No Harsh Fillers</span>
            </div>
            <div className={styles.trustItem}>
              <Sparkles size={16} className={styles.trustIcon} aria-hidden="true" />
              <span>Blended to Order at Chennai Atelier</span>
            </div>
            <div className={styles.trustItem}>
              <Truck size={16} className={styles.trustIcon} aria-hidden="true" />
              <span>Complimentary Insured All-India Shipping</span>
            </div>
          </div>

          <div className={styles.deliveryBox}>
            <div className={styles.deliveryHead}>
              <div className={styles.deliveryTitleRow}>
                <Truck size={17} strokeWidth={1.5} className={styles.deliveryHeadIcon} aria-hidden="true" />
                <span className={styles.deliveryTitle}>Pincode Delivery Check</span>
              </div>
              <span className={styles.dispatchGuarantee}>Dispatches in 24–48 Hours</span>
            </div>
            <form
              className={styles.pincodeForm}
              onSubmit={(e) => {
                e.preventDefault();
                handleCheckPincode(pincode);
              }}
            >
              <input
                type="text"
                inputMode="numeric"
                pattern="[0-9]*"
                maxLength={6}
                placeholder="Enter 6-digit PIN code"
                value={pincode}
                onChange={(e) => {
                  const val = e.target.value.replace(/\D/g, '').slice(0, 6);
                  setPincode(val);
                  if (val.length === 6) handleCheckPincode(val);
                }}
                className={styles.pincodeInput}
                aria-label="Delivery PIN code"
              />
              <button type="submit" className={styles.pincodeButton}>
                Check
              </button>
            </form>
            {deliveryResult && (
              <div
                className={`${styles.deliveryResult} ${deliveryResult.valid ? styles.deliverySuccess : styles.deliveryError}`}
                role="status"
              >
                <div className={styles.deliveryResultHeader}>
                  {deliveryResult.valid ? (
                    <Check size={14} strokeWidth={2.5} aria-hidden="true" />
                  ) : (
                    <span aria-hidden="true">&bull;</span>
                  )}
                  <strong>{deliveryResult.badge}</strong>
                </div>
                <p className={styles.deliveryMessage}>{deliveryResult.message}</p>
              </div>
            )}
          </div>

          <div className={styles.details}>
            <details open>
              <summary>The notes</summary>
              <dl className={styles.notes}>
                {TIERS.map((tier) => (
                  <div key={tier}>
                    <dt>{TIER_LABEL[tier]}</dt>
                    <dd>{product.notes[tier].join(' · ')}</dd>
                  </div>
                ))}
              </dl>
            </details>
            <details>
              <summary>Tropical performance &amp; concentration</summary>
              <div className={styles.climateGuide}>
                <dl className={styles.facts}>
                  <div>
                    <dt>Concentration</dt>
                    <dd>
                      {activeSize <= 12
                        ? '100% Pure Perfume Oil (Attar)'
                        : 'High-Concentration Extrait de Parfum'}
                    </dd>
                  </div>
                  <div>
                    <dt>Longevity</dt>
                    <dd>10–14 Hours on skin &amp; apparel</dd>
                  </div>
                  <div>
                    <dt>Climate Resilience</dt>
                    <dd>Engineered for Indian tropical heat &amp; coastal humidity</dd>
                  </div>
                  <div>
                    <dt>Sillage</dt>
                    <dd>Radiant for 4–6 hrs, intimate drydown 12+ hrs</dd>
                  </div>
                </dl>
                <p className={styles.climateTip}>
                  <strong>Formulation note:</strong> Our high-compound extracts are compounded with zero evaporative water fillers, ensuring the fragrance develops smoothly in high temperatures without synthetic degradation.
                </p>
              </div>
            </details>
            {(product.longevity || product.sillage) && (
              <details>
                <summary>Wear it well</summary>
                <dl className={styles.facts}>
                  {product.longevity && (
                    <div>
                      <dt>Longevity</dt>
                      <dd>{product.longevity}</dd>
                    </div>
                  )}
                  {product.sillage && (
                    <div>
                      <dt>Sillage</dt>
                      <dd>{product.sillage}</dd>
                    </div>
                  )}
                </dl>
              </details>
            )}
            <details>
              <summary>Ingredients &amp; details</summary>
              <dl className={styles.facts}>
                {product.ingredients && product.ingredients.length > 0 && (
                  <div className={styles.wide}>
                    <dt>Ingredients</dt>
                    <dd>{product.ingredients.join(' · ')}</dd>
                  </div>
                )}
                <div>
                  <dt>Collection</dt>
                  <dd>{product.collection}</dd>
                </div>
                <div>
                  <dt>Size</dt>
                  <dd>{product.sizeMl} ml</dd>
                </div>
              </dl>
            </details>
          </div>
        </section>
      </div>

      {related.length > 0 && (
        <section className={`${styles.related} page-width`} aria-labelledby="related-title">
          <p className="eyebrow eyebrow--lead">You may also like</p>
          <h2 id="related-title" className={styles.relatedTitle}>
            More to <em>discover.</em>
          </h2>
          <ul className={styles.relatedGrid}>
            {related.map((p) => (
              <li key={p.slug}>
                <ProductCard product={p} />
              </li>
            ))}
          </ul>
        </section>
      )}
    </div>
  );
}
