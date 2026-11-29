/**
 * Logistics and Courier Directory Engine
 * Handles tracking URL generation, carrier auto-detection, status formatting,
 * and delivery estimations for Make My Perfume shipments.
 */

export type ShippingStatus =
  | 'unfulfilled'
  | 'label_created'
  | 'in_transit'
  | 'out_for_delivery'
  | 'delivered'
  | 'failed_attempt'
  | 'rto';

export type CourierCode =
  | 'shiprocket'
  | 'delhivery'
  | 'bluedart'
  | 'dtdc'
  | 'speedpost'
  | 'ekart'
  | 'xpressbees'
  | 'custom';

export interface CourierInfo {
  code: CourierCode;
  name: string;
  trackingUrlTemplate: string;
  defaultEtaDays: number;
}

export interface ShippingStatusDetails {
  label: string;
  description: string;
  stepIndex: number;
}

/**
 * Standard Indian logistics directory & courier catalog.
 */
export const COURIER_CATALOG: Record<CourierCode, CourierInfo> = {
  shiprocket: {
    code: 'shiprocket',
    name: 'Shiprocket',
    trackingUrlTemplate: 'https://shiprocket.co/tracking/{awb}',
    defaultEtaDays: 4,
  },
  delhivery: {
    code: 'delhivery',
    name: 'Delhivery',
    trackingUrlTemplate: 'https://www.delhivery.com/track/package/{awb}',
    defaultEtaDays: 3,
  },
  bluedart: {
    code: 'bluedart',
    name: 'Blue Dart',
    trackingUrlTemplate: 'https://www.bluedart.com/tracking?trackNumber={awb}',
    defaultEtaDays: 3,
  },
  dtdc: {
    code: 'dtdc',
    name: 'DTDC',
    trackingUrlTemplate: 'https://www.dtdc.in/tracking/shipment-tracking.asp?trackingNo={awb}',
    defaultEtaDays: 4,
  },
  speedpost: {
    code: 'speedpost',
    name: 'India Post Speed Post',
    trackingUrlTemplate: 'https://www.indiapost.gov.in/_layouts/15/dpt.cptc.tracktrace/tracktrace.aspx?trackingNo={awb}',
    defaultEtaDays: 5,
  },
  ekart: {
    code: 'ekart',
    name: 'Ekart Logistics',
    trackingUrlTemplate: 'https://ekartlogistics.com/shipmenttrack/{awb}',
    defaultEtaDays: 4,
  },
  xpressbees: {
    code: 'xpressbees',
    name: 'Xpressbees',
    trackingUrlTemplate: 'https://www.xpressbees.com/track?awb={awb}',
    defaultEtaDays: 4,
  },
  custom: {
    code: 'custom',
    name: 'Custom / Other',
    trackingUrlTemplate: '{awb}',
    defaultEtaDays: 5,
  },
};

export const COURIER_LIST: CourierInfo[] = Object.values(COURIER_CATALOG);

/**
 * Catalog accessible as both an array of CourierInfo (for dropdowns/mapping)
 * and by CourierCode key (for direct lookup).
 */
export type CourierCatalogType = readonly CourierInfo[] & Record<CourierCode, CourierInfo>;

export const COURIERS: CourierCatalogType = Object.assign(
  [...COURIER_LIST],
  COURIER_CATALOG,
) as unknown as CourierCatalogType;

/**
 * Canonical shipping status mappings with UI metadata.
 */
export const SHIPPING_STATUS_DETAILS: Record<ShippingStatus, ShippingStatusDetails> = {
  unfulfilled: {
    label: 'Order Placed',
    description: 'Order confirmed and awaiting fulfillment in our atelier.',
    stepIndex: 0,
  },
  label_created: {
    label: 'Label Created',
    description: 'Shipping label created; awaiting courier pickup.',
    stepIndex: 1,
  },
  in_transit: {
    label: 'In Transit',
    description: 'Shipment dispatched and moving through the transit network.',
    stepIndex: 2,
  },
  out_for_delivery: {
    label: 'Out for Delivery',
    description: 'Courier agent is out for delivery today to your address.',
    stepIndex: 3,
  },
  delivered: {
    label: 'Delivered',
    description: 'Shipment has been successfully delivered.',
    stepIndex: 4,
  },
  failed_attempt: {
    label: 'Delivery Attempted',
    description: 'Delivery attempt unsuccessful. The courier will re-attempt delivery.',
    stepIndex: 3,
  },
  rto: {
    label: 'Returned to Origin',
    description: 'Package could not be delivered and is being returned to our atelier.',
    stepIndex: -1,
  },
};

/**
 * Resolves courier metadata by code, alias, or display name.
 */
export function getCourierInfo(courier?: CourierCode | string | null): CourierInfo | undefined {
  if (!courier) return undefined;
  const raw = courier.toLowerCase().trim();
  const normalized = raw.replace(/[\s_()-]+/g, '');

  if (normalized in COURIER_CATALOG) {
    return COURIER_CATALOG[normalized as CourierCode];
  }

  // Common aliases
  if (normalized === 'indiapost' || normalized === 'speedpost' || normalized === 'indiapostspeedpost') {
    return COURIER_CATALOG.speedpost;
  }
  if (normalized === 'bluedart' || normalized === 'blue' || normalized === 'dart') {
    return COURIER_CATALOG.bluedart;
  }
  if (normalized === 'ekart' || normalized === 'ekartlogistics') {
    return COURIER_CATALOG.ekart;
  }
  if (normalized === 'xpressbees' || normalized === 'xpressbee') {
    return COURIER_CATALOG.xpressbees;
  }
  if (normalized === 'shiprocket') {
    return COURIER_CATALOG.shiprocket;
  }
  if (normalized === 'delhivery') {
    return COURIER_CATALOG.delhivery;
  }
  if (normalized === 'dtdc') {
    return COURIER_CATALOG.dtdc;
  }
  if (normalized === 'custom' || normalized === 'other') {
    return COURIER_CATALOG.custom;
  }

  return COURIER_LIST.find(
    (c) => c.name.toLowerCase().replace(/[\s_()-]+/g, '') === normalized,
  );
}

/**
 * Builds the direct carrier tracking URL.
 * Supports template substitution ({awb}), custom provider URLs, and URL fallback.
 */
export function buildTrackingUrl(
  courier: CourierCode | string,
  trackingNumber: string,
  customUrl?: string,
): string {
  const awb = (trackingNumber || '').trim();
  const custom = (customUrl || '').trim();

  // If a custom URL template or link is provided, prioritize it
  if (custom) {
    if (custom.includes('{awb}')) {
      return custom.replace('{awb}', encodeURIComponent(awb));
    }
    if (custom.includes('{trackingNumber}')) {
      return custom.replace('{trackingNumber}', encodeURIComponent(awb));
    }
    if (custom.includes('{trackNumber}')) {
      return custom.replace('{trackNumber}', encodeURIComponent(awb));
    }
    if (!awb) {
      return custom;
    }
    if (custom.endsWith('=') || custom.endsWith('/')) {
      return `${custom}${encodeURIComponent(awb)}`;
    }
    return custom;
  }

  if (!awb) {
    return '';
  }

  // If trackingNumber itself is an HTTP(S) link
  if (/^https?:\/\//i.test(awb)) {
    return awb;
  }

  const info = getCourierInfo(courier);
  if (info && info.code !== 'custom') {
    return info.trackingUrlTemplate.replace('{awb}', encodeURIComponent(awb));
  }

  // Fallback for custom or unknown carrier
  return `https://www.google.com/search?q=${encodeURIComponent(`${courier} tracking ${awb}`.trim())}`;
}

/**
 * Auto-detects the courier from the tracking number / AWB structure.
 * Patterns:
 * - Speed Post / India Post: 13 chars, typically starting with E/C/R and ending with IN (e.g., EM123456789IN)
 * - Ekart: Starts with FMPC, FMPP, EKART, or EKT
 * - Xpressbees: Starts with XB, XPB, or XPRESS
 * - DTDC: Starts with B/D/Z/M/K/V/E/H/P followed by 8 digits, or DTD prefix
 * - Shiprocket: Starts with SR or SHIPROCKET prefix
 * - Blue Dart: Numeric 9 to 11 digits
 * - Delhivery: Numeric 12 to 14 digits
 */
export function detectCourier(trackingNumber: string): CourierCode | null {
  if (!trackingNumber) return null;
  const clean = trackingNumber.trim().replace(/[\s-]+/g, '').toUpperCase();
  if (!clean) return null;

  // Speed Post / India Post: 13 alphanumeric chars ending with IN
  if (/^[A-Z]{2}\d{9}IN$/.test(clean)) {
    return 'speedpost';
  }

  // DTDC
  if (/^(?:DTD[A-Z0-9]+|[BDZMKVEHP]\d{8})$/.test(clean)) {
    return 'dtdc';
  }

  // Ekart
  if (/^(?:FMPC|FMPP|EKART|EKT)\w+$/.test(clean)) {
    return 'ekart';
  }

  // Xpressbees
  if (/^(?:XB|XPB|XPRESS)\w+$/.test(clean)) {
    return 'xpressbees';
  }

  // Shiprocket
  if (/^(?:SR|SHIPROCKET)\w+$/.test(clean)) {
    return 'shiprocket';
  }

  // Pure numeric formats
  if (/^\d+$/.test(clean)) {
    // Blue Dart: 9 to 11 digits
    if (clean.length >= 9 && clean.length <= 11) {
      return 'bluedart';
    }
    // Delhivery: 12 to 14 digits
    if (clean.length >= 12 && clean.length <= 14) {
      return 'delhivery';
    }
  }

  return null;
}

/**
 * Returns user-facing label, description, and stepper index for a given shipping status.
 */
export function formatShippingStatus(status: ShippingStatus | string): ShippingStatusDetails {
  const normalized = (status || '').toLowerCase().trim() as ShippingStatus;
  if (normalized in SHIPPING_STATUS_DETAILS) {
    return SHIPPING_STATUS_DETAILS[normalized];
  }

  // Graceful fallback for custom or unmapped statuses
  const label = status
    ? status.replace(/_/g, ' ').replace(/\b\w/g, (c) => c.toUpperCase())
    : 'Order Placed';

  return {
    label,
    description: 'Order status update in progress.',
    stepIndex: 0,
  };
}

const MONTH_NAMES = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const DAY_NAMES = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

function parseDateSafe(input?: string): Date | null {
  if (!input) return null;
  const str = input.trim();
  if (!str) return null;

  // Match YYYY-MM-DD to avoid timezone off-by-one shifts
  const isoDateMatch = /^(\d{4})-(\d{2})-(\d{2})/.exec(str);
  if (isoDateMatch && isoDateMatch[1] && isoDateMatch[2] && isoDateMatch[3]) {
    const year = parseInt(isoDateMatch[1], 10);
    const month = parseInt(isoDateMatch[2], 10) - 1;
    const day = parseInt(isoDateMatch[3], 10);
    const d = new Date(year, month, day);
    if (!isNaN(d.getTime())) return d;
  }

  const d = new Date(str);
  return isNaN(d.getTime()) ? null : d;
}

function formatPrettyDate(d: Date): string {
  return `${DAY_NAMES[d.getDay()]}, ${d.getDate()} ${MONTH_NAMES[d.getMonth()]}`;
}

/**
 * Formats a clean delivery estimate string for customer-facing order cards and tracking headers.
 * Handles explicit ETA dates, dispatched dates, human-readable strings, and defaults.
 */
export function formatDeliveryEstimate(shippedAt?: string, eta?: string): string {
  if (eta && eta.trim()) {
    const etaDate = parseDateSafe(eta);
    if (etaDate) {
      return `Estimated delivery by ${formatPrettyDate(etaDate)}`;
    }
    const cleanEta = eta.trim();
    if (/^estimated/i.test(cleanEta)) {
      return cleanEta;
    }
    return `Estimated delivery: ${cleanEta}`;
  }

  if (shippedAt && shippedAt.trim()) {
    const shipDate = parseDateSafe(shippedAt);
    if (shipDate) {
      return `Shipped on ${formatPrettyDate(shipDate)} • Est. delivery in 3–5 business days`;
    }
  }

  return 'Estimated delivery within 3–5 business days';
}
