import { useEffect, useState, type FormEvent } from 'react';
import { Link, useSearchParams } from 'react-router';
import {
  AlertCircle,
  ArrowLeft,
  Calendar,
  Check,
  CheckCircle2,
  Copy,
  ExternalLink,
  Search,
  Truck,
} from 'lucide-react';
import { trackOrder, type PublicTrackingResult } from '../data/orders';
import { buildTrackingUrl, formatDeliveryEstimate, formatShippingStatus } from '../lib/logistics';
import { useProfile } from '../store/profile';
import styles from './TrackOrder.module.css';

interface StepperStage {
  index: number;
  key: string;
  label: string;
  defaultDesc: string;
}

const STEPPER_STAGES: StepperStage[] = [
  { index: 0, key: 'placed', label: 'Order Placed', defaultDesc: 'Order confirmed & registered in atelier.' },
  { index: 1, key: 'confirmed', label: 'Confirmed', defaultDesc: 'Flacon bottled & packaged for dispatch.' },
  { index: 2, key: 'in_transit', label: 'Dispatched', defaultDesc: 'In transit with express logistics partner.' },
  { index: 3, key: 'out_for_delivery', label: 'Out for Delivery', defaultDesc: 'Courier agent out for delivery to your door.' },
  { index: 4, key: 'delivered', label: 'Delivered', defaultDesc: 'Package safely delivered.' },
];

export default function TrackOrder() {
  const [searchParams] = useSearchParams();
  const urlOrder = searchParams.get('order') || '';
  const profile = useProfile((s) => s.details);

  const [orderNumber, setOrderNumber] = useState(urlOrder);
  const [contact, setContact] = useState(profile.phone || profile.email || '');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [result, setResult] = useState<PublicTrackingResult | null>(null);
  const [copied, setCopied] = useState(false);

  // Auto-search if order is provided via URL parameter
  useEffect(() => {
    if (urlOrder) {
      setOrderNumber(urlOrder);
      const contactVal = contact || profile.phone || profile.email || 'guest';
      void executeSearch(urlOrder, contactVal);
    }
  }, [urlOrder]);

  const executeSearch = async (num: string, cnt: string) => {
    if (!num.trim()) {
      setError('Please enter a valid order number.');
      return;
    }
    if (!cnt.trim()) {
      setError('Please enter the mobile number or email associated with this order.');
      return;
    }

    setLoading(true);
    setError(null);

    try {
      const data = await trackOrder(num, cnt);
      setResult(data);
    } catch (err) {
      setResult(null);
      setError(err instanceof Error ? err.message : 'Unable to find tracking details. Please verify your details.');
    } finally {
      setLoading(false);
    }
  };

  const handleFormSubmit = (e: FormEvent) => {
    e.preventDefault();
    void executeSearch(orderNumber, contact);
  };

  const handleCopy = (text: string) => {
    if (typeof navigator !== 'undefined' && navigator.clipboard) {
      void navigator.clipboard.writeText(text);
      setCopied(true);
      setTimeout(() => setCopied(false), 2000);
    }
  };

  // Status computation
  const statusDetails = result ? formatShippingStatus(result.shipping_status) : null;
  const currentStep = statusDetails ? statusDetails.stepIndex : 0;
  const isDelivered = result?.shipping_status === 'delivered' || currentStep === 4;
  const isAlertStatus = result?.shipping_status === 'failed_attempt' || result?.shipping_status === 'rto';

  const progressPercent = Math.max(0, Math.min(100, (currentStep / 4) * 100));

  const carrierUrl = result
    ? result.tracking_url ||
      (result.tracking_number
        ? buildTrackingUrl(result.courier_name || 'custom', result.tracking_number)
        : null)
    : null;

  const etaText = result
    ? formatDeliveryEstimate(result.created_at, result.estimated_delivery_at || undefined)
    : null;

  const formattedPlacedDate = result?.created_at
    ? new Date(result.created_at).toLocaleDateString('en-IN', {
        day: 'numeric',
        month: 'short',
        year: 'numeric',
      })
    : null;

  return (
    <div className={`${styles.page} page-width`}>
      <header className={styles.head}>
        <span className={styles.eyebrow}>
          <Truck size={16} strokeWidth={1.5} aria-hidden="true" />
          Live Logistics &amp; Concierge
        </span>
        <h1 className={styles.title}>Track Your Shipment</h1>
        <p className={styles.subtitle}>
          Monitor the real-time fulfillment, transit milestone, and carrier delivery of your bespoke fragrances.
        </p>
      </header>

      {/* Tracking Search Card */}
      <section className={styles.searchCard} aria-labelledby="track-search-heading">
        <h2 id="track-search-heading" className="sr-only">
          Search Shipment
        </h2>
        <form className={styles.searchForm} onSubmit={handleFormSubmit}>
          <div className={styles.field}>
            <label htmlFor="track-order-number">Order Number</label>
            <input
              id="track-order-number"
              type="text"
              placeholder="e.g. MMP-2026-0042"
              value={orderNumber}
              onChange={(e) => setOrderNumber(e.target.value)}
              required
            />
          </div>

          <div className={styles.field}>
            <label htmlFor="track-contact">Mobile or Email</label>
            <input
              id="track-contact"
              type="text"
              placeholder="e.g. 9876543210 or email"
              value={contact}
              onChange={(e) => setContact(e.target.value)}
              required
            />
          </div>

          <button type="submit" className={styles.submitBtn} disabled={loading}>
            <Search size={16} strokeWidth={2} aria-hidden="true" />
            {loading ? 'Searching...' : 'Track Order'}
          </button>
        </form>

        {error && (
          <div className={styles.errorBanner} role="alert">
            <AlertCircle size={18} strokeWidth={2} aria-hidden="true" />
            <span>{error}</span>
          </div>
        )}
      </section>

      {/* Results View */}
      {result && (
        <div className={styles.resultsContainer}>
          {/* Overview Bar */}
          <section className={styles.overviewBar} aria-label="Order Overview">
            <div className={styles.overviewLeft}>
              <h2 className={styles.orderNumTitle}>{result.order_number}</h2>
              {formattedPlacedDate && (
                <span className={styles.orderDate}>Ordered on {formattedPlacedDate}</span>
              )}
            </div>
            <div>
              <span
                className={`${styles.statusPill} ${
                  isDelivered
                    ? styles.statusPillDelivered
                    : isAlertStatus
                    ? styles.statusPillAlert
                    : styles.statusPillActive
                }`}
              >
                {isDelivered ? (
                  <CheckCircle2 size={16} strokeWidth={2} aria-hidden="true" />
                ) : (
                  <Truck size={16} strokeWidth={2} aria-hidden="true" />
                )}
                {statusDetails?.label || result.shipping_status}
              </span>
            </div>
          </section>

          {/* Stepper Card */}
          <section className={styles.stepperCard} aria-label="Shipment Progress">
            <h3 className={styles.stepperTitle}>Shipment Journey</h3>
            <div className={styles.stepperTrack}>
              <div className={styles.stepperLine} aria-hidden="true">
                <div
                  className={styles.stepperLineProgress}
                  style={{ width: `${progressPercent}%` }}
                />
              </div>

              {STEPPER_STAGES.map((step) => {
                const isCompleted = step.index < currentStep;
                const isCurrent = step.index === currentStep;

                return (
                  <div
                    key={step.key}
                    className={`${styles.stepItem} ${
                      isCompleted ? styles.stepCompleted : isCurrent ? styles.stepCurrent : styles.stepPending
                    }`}
                  >
                    <div className={styles.stepIndicator}>
                      {isCompleted ? (
                        <Check size={16} strokeWidth={2.5} aria-hidden="true" />
                      ) : isCurrent ? (
                        <Truck size={16} strokeWidth={2} aria-hidden="true" />
                      ) : (
                        <span>{step.index + 1}</span>
                      )}
                    </div>
                    <span className={styles.stepLabel}>{step.label}</span>
                    <span className={styles.stepDescription}>
                      {isCurrent && statusDetails?.description
                        ? statusDetails.description
                        : step.defaultDesc}
                    </span>
                  </div>
                );
              })}
            </div>
          </section>

          {/* Active Courier Card */}
          <section className={styles.courierCard} aria-label="Carrier Tracking Details">
            <div className={styles.courierInfo}>
              <div className={styles.courierHeader}>
                <Truck size={16} strokeWidth={1.5} aria-hidden="true" />
                <span>Express Delivery Partner</span>
              </div>
              <h3 className={styles.courierName}>{result.courier_name || 'Standard Courier Express'}</h3>

              {result.tracking_number && (
                <div className={styles.trackingNumberRow}>
                  <div className={styles.trackingNumberBox}>
                    <span>{result.tracking_number}</span>
                    <button
                      type="button"
                      className={styles.copyBtn}
                      onClick={() => handleCopy(result.tracking_number!)}
                      aria-label="Copy tracking number"
                      title="Copy tracking number"
                    >
                      {copied ? (
                        <>
                          <Check size={14} strokeWidth={2} aria-hidden="true" />
                          <span>Copied</span>
                        </>
                      ) : (
                        <>
                          <Copy size={14} strokeWidth={2} aria-hidden="true" />
                          <span>Copy</span>
                        </>
                      )}
                    </button>
                  </div>
                </div>
              )}

              {etaText && (
                <div className={styles.etaBanner}>
                  <Calendar size={15} strokeWidth={2} aria-hidden="true" />
                  <span>{etaText}</span>
                </div>
              )}
            </div>

            {carrierUrl && (
              <div>
                <a
                  href={carrierUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  className={styles.trackExternalBtn}
                >
                  <span>Track on Carrier Website</span>
                  <ExternalLink size={15} strokeWidth={2} aria-hidden="true" />
                </a>
              </div>
            )}
          </section>

          {/* Shipment Details & Concierge Grid */}
          <div className={styles.detailsGrid}>
            <section className={styles.itemsCard} aria-labelledby="shipment-items-title">
              <h3 id="shipment-items-title" className={styles.cardTitle}>
                Items in Shipment
              </h3>
              {result.items && result.items.length > 0 ? (
                <ul className={styles.itemList}>
                  {result.items.map((item, idx) => (
                    <li key={idx} className={styles.itemRow}>
                      <div>
                        <div className={styles.itemName}>{item.product_name || 'Bespoke Perfume'}</div>
                        <div className={styles.itemSub}>
                          {item.collection ? `${item.collection} · ` : ''}
                          {item.size_ml ? `${item.size_ml} ml` : ''}
                        </div>
                      </div>
                      <div className={styles.itemQty}>Qty: {item.quantity || 1}</div>
                    </li>
                  ))}
                </ul>
              ) : (
                <p className={styles.itemSub}>Standard fragrance dispatch.</p>
              )}
            </section>

            <section className={styles.conciergeCard} aria-labelledby="concierge-title">
              <h3 id="concierge-title" className={styles.cardTitle}>
                Atelier Concierge
              </h3>
              <p className={styles.conciergeText}>
                Need to reschedule delivery, update your address, or instruct our courier?
              </p>
              <div className={styles.conciergeContact}>
                <div>
                  Email:{' '}
                  <a href="mailto:concierge@makemyperfume.in" className={styles.conciergeLink}>
                    concierge@makemyperfume.in
                  </a>
                </div>
                <div>Hours: Monday – Saturday, 9:00 AM – 7:00 PM IST</div>
              </div>
            </section>
          </div>

          <div className={styles.backRow}>
            <Link to="/profile" className={styles.backLink}>
              <ArrowLeft size={16} strokeWidth={2} aria-hidden="true" />
              <span>Back to Order History</span>
            </Link>
          </div>
        </div>
      )}
    </div>
  );
}
