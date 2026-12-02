import { Link, useLocation } from 'react-router';
import { Clock, Mail, MapPin, Phone } from 'lucide-react';
import { ButtonLink } from '../components/Button';
import { HOUSE_PACKAGING_IMAGES } from '../data/productImages';
import atelier800 from '../assets/editorial/chennai-atelier-800.webp';
import atelier1400 from '../assets/editorial/chennai-atelier-1400.webp';
import styles from './InfoPage.module.css';

export interface InfoSection {
  heading: string;
  body: string[];
}

export interface InfoPageData {
  eyebrow: string;
  title: string;
  accentWord: string;
  lede: string;
  sections: InfoSection[];
  showStores?: boolean;
}

const INFO_PAGES: Record<string, InfoPageData> = {
  '/about': {
    eyebrow: 'Chennai Atelier',
    title: 'About',
    accentWord: 'Make My Perfume.',
    lede: 'Fine fragrance blended to order in Chennai — balancing concentrated perfume oils, aged extraits, and personal custom compositions.',
    sections: [
      {
        heading: 'Our craft',
        body: [
          'Every composition is bottled cleanly at our Chennai perfumery across Concentrated Perfume Oils (6 ml and 12 ml attars) and Eau de Parfum Sprays (30 ml, 50 ml, and 100 ml).',
          'Whether you choose from our inspired curation or formulate a bespoke bottle on our Custom Perfume studio, every batch is mixed fresh with full concentration clarity and transparent pricing.',
        ],
      },
      {
        heading: 'In-person & online consultations',
        body: [
          'Visit our Mylapore flagship or T. Nagar counter inside Mizaj to sample accords in person, or place an online custom blend request with your preferred scent families, notes, and gift packaging.',
        ],
      },
    ],
    showStores: true,
  },
  '/store-locator': {
    eyebrow: 'Visit Us in Chennai',
    title: 'Store',
    accentWord: 'Locator.',
    lede: 'Sample fragrances in person, refill bottles, or consult our fragrance specialists at either Chennai location.',
    sections: [
      {
        heading: 'Appointments & Bulk Gifting',
        body: [
          'Planning wedding favours, corporate gifting, or bespoke event bottles? Call 08048034543 or email hello@makemyperfume.in prior to your visit for dedicated blending time.',
        ],
      },
    ],
    showStores: true,
  },
  '/faqs': {
    eyebrow: 'Questions & Care',
    title: 'Frequently',
    accentWord: 'Asked.',
    lede: 'Everything you need to know about concentrations, longevity, bespoke blending, and delivery across India.',
    sections: [
      {
        heading: 'Why does a 12 ml bottle cost more than 30 ml?',
        body: [
          'Our 6 ml and 12 ml bottles are Pure Concentrated Perfume Oils (Attars) crafted without added alcohol, offering longer skin wear per drop. Our 30 ml, 50 ml, and 100 ml bottles are Eau de Parfum (EDP) sprays formulated for full projection.',
        ],
      },
      {
        heading: 'How long does custom perfume creation take?',
        body: [
          'Custom blends created on our Create Your Perfume studio are reviewed by a perfumer within 24 hours, hand-compounded to your chosen intensity and label name, and dispatched within 2–3 business days.',
        ],
      },
      {
        heading: 'How can I track my order?',
        body: [
          'Use the Track Order page with your Order Number (e.g., MMP-YYYYMMDD-...) and checkout email or mobile number, or click Track Shipment inside your Customer Profile.',
        ],
      },
    ],
  },
  '/privacy-policy': {
    eyebrow: 'Legal & Data Care',
    title: 'Privacy',
    accentWord: 'Policy.',
    lede: 'How Make My Perfume collects, uses, and protects your order, address, and contact information.',
    sections: [
      {
        heading: 'Information we collect',
        body: [
          'When you sign in or place an order, we collect your name, email address, phone number, delivery address, and optional bespoke fragrance preferences solely to compound your order, generate invoices, arrange shipping, and send order notifications.',
        ],
      },
      {
        heading: 'Payment & account security',
        body: [
          'Online card/UPI payments are processed via Razorpay over encrypted connections; Make My Perfume never stores raw card numbers or UPI PINs. Order history is protected under authenticated row-level security.',
        ],
      },
      {
        heading: 'Contact & Grievance Officer',
        body: [
          'To update or delete your customer profile data, write to hello@makemyperfume.in or call 08048034543 (200/1, Dr. Radhakrishnan Salai, Mylapore, Chennai – 600004).',
        ],
      },
    ],
  },
  '/terms': {
    eyebrow: 'Legal',
    title: 'Terms &',
    accentWord: 'Conditions.',
    lede: 'Terms governing purchases, bespoke fragrance orders, pricing, and delivery from Make My Perfume.',
    sections: [
      {
        heading: 'Products & inspired descriptions',
        body: [
          'Inspired fragrances are Make My Perfume studio interpretations crafted independently. Original designer brand names are referenced strictly to help customers identify olfactory profile inspiration and are not affiliated with third-party fashion houses.',
        ],
      },
      {
        heading: 'Pricing, orders & jurisdiction',
        body: [
          'All listed prices are in Indian Rupees (INR). Orders are confirmed subject to payment verification (for Razorpay/UPI) or order confirmation (for COD). Disputes are subject to courts in Chennai, Tamil Nadu.',
        ],
      },
    ],
  },
  '/shipping-policy': {
    eyebrow: 'Dispatch & Logistics',
    title: 'Shipping',
    accentWord: 'Policy.',
    lede: 'Packaging standards, dispatch timelines, and pan-India courier tracking for fine glass fragrance bottles.',
    sections: [
      {
        heading: 'Dispatch schedule',
        body: [
          'Standard catalog fragrances dispatch within 1–2 business days from our Chennai atelier; bespoke personalized bottles dispatch within 2–3 business days after compounding and maceration checks.',
        ],
      },
      {
        heading: 'Packaging & courier partners',
        body: [
          'Every glass flacon ships in cushioned shock-resistant sleeves via partnered domestic surface/air couriers (Delhivery, Blue Dart, DTDC, Shiprocket, or India Post Speed Post) with a live Air Waybill tracking link sent once shipped.',
        ],
      },
    ],
  },
  '/refund-policy': {
    eyebrow: 'Returns & Replacements',
    title: 'Refund &',
    accentWord: 'Cancellation.',
    lede: 'Transparent resolution for transit breakage, wrong deliveries, and custom order cancellations.',
    sections: [
      {
        heading: 'Damaged or incorrect deliveries',
        body: [
          'Due to hygiene and fragrance stability, opened bottles are non-returnable. However, if a bottle arrives broken, leaking, or mismatched, share an unboxing photograph within 48 hours of delivery at hello@makemyperfume.in or 08048034543 for a complimentary replacement or full refund.',
        ],
      },
      {
        heading: 'Order cancellations & refunds',
        body: [
          'Standard orders can be cancelled prior to courier dispatch; custom bespoke bottles can be cancelled before blending starts. Approved refunds are credited back to the original payment method within 5–7 business days.',
        ],
      },
    ],
  },
};

export default function InfoPage() {
  const { pathname } = useLocation();
  const data = INFO_PAGES[pathname] ?? INFO_PAGES['/about']!;

  return (
    <article className={`${styles.page} page-width`}>
      <header className={styles.header}>
        <p className="eyebrow eyebrow--lead">{data.eyebrow}</p>
        <h1 className={styles.title}>
          {data.title} <em>{data.accentWord}</em>
        </h1>
        <p className={styles.lede}>{data.lede}</p>
      </header>

      <div className={styles.sections}>
        {data.showStores && (
          <section className={styles.showcase} aria-label="Make My Perfume Chennai Studio and Packaging">
            <figure className={styles.heroFrame}>
              <img
                src={atelier1400}
                srcSet={`${atelier800} 800w, ${atelier1400} 1400w`}
                sizes="(min-width: 960px) 72rem, 94vw"
                width={1400}
                height={788}
                alt="Make My Perfume Chennai studio blending bar and illuminated bottle shelves"
                className={styles.heroPhoto}
                decoding="async"
              />
            </figure>
            <div className={styles.bottleStrip}>
              {(
                [
                  ['Flagship 100 ml Flacon', HOUSE_PACKAGING_IMAGES.Bottle],
                  ['30 / 50 / 100 ml EDP Lineup', HOUSE_PACKAGING_IMAGES.Lineup],
                  ['6 / 12 ml Attar Oil & Flask', HOUSE_PACKAGING_IMAGES.Flask],
                  ['6-Bottle Discovery Box', HOUSE_PACKAGING_IMAGES.Discovery],
                ] as const
              ).map(([caption, photo]) => (
                <figure key={caption} className={styles.stripItem}>
                  <img
                    src={photo.src}
                    srcSet={photo.srcSet}
                    sizes="(min-width: 960px) 17rem, 45vw"
                    width={480}
                    height={480}
                    alt={photo.alt}
                    className={styles.stripPhoto}
                    decoding="async"
                  />
                  <figcaption className={styles.stripCaption}>{caption}</figcaption>
                </figure>
              ))}
            </div>
          </section>
        )}

        {data.sections.map((sec) => (
          <section key={sec.heading} className={styles.card}>
            <h2>{sec.heading}</h2>
            {sec.body.map((p, i) => (
              <p key={i}>{p}</p>
            ))}
          </section>
        ))}

        {data.showStores && (
          <section className={styles.storeGrid} aria-label="Chennai Store Locations">
            <div className={styles.card}>
              <p className={styles.badge}>Flagship Boutique</p>
              <h2>Mylapore Store</h2>
              <p className={styles.metaLine}>
                <MapPin size={15} aria-hidden="true" />
                <span>200/1, Dr. Radhakrishnan Salai, 6th Street, Krishnapuram, Mylapore, Chennai, Tamil Nadu – 600004</span>
              </p>
              <p className={styles.metaLine}>
                <Clock size={15} aria-hidden="true" />
                <span>Monday – Sunday · 11:00 AM – 09:00 PM</span>
              </p>
              <p className={styles.metaLine}>
                <Phone size={15} aria-hidden="true" />
                <a href="tel:+918048034543">08048034543</a>
              </p>
            </div>

            <div className={styles.card}>
              <p className={styles.badge}>Retail Counter</p>
              <h2>T. Nagar Branch (Inside Mizaj)</h2>
              <p className={styles.metaLine}>
                <MapPin size={15} aria-hidden="true" />
                <span>Old No. 96, New 74, 17, Gopathy Narayana Rd, Thirumurthy Nagar, T. Nagar, Chennai, Tamil Nadu – 600017</span>
              </p>
              <p className={styles.metaLine}>
                <Mail size={15} aria-hidden="true" />
                <a href="mailto:makemyperfumestore@gmail.com">makemyperfumestore@gmail.com</a>
              </p>
              <p className={styles.metaLine}>
                <Phone size={15} aria-hidden="true" />
                <a href="tel:+918048034543">08048034543</a>
              </p>
            </div>
          </section>
        )}
      </div>

      <footer className={styles.actions}>
        <ButtonLink to="/collection">Shop the collection</ButtonLink>
        <ButtonLink to="/make" variant="ghost">
          Create your perfume
        </ButtonLink>
        <Link to="/track-order" className={styles.textLink}>
          Track an order &rarr;
        </Link>
      </footer>
    </article>
  );
}
