import { describe, expect, it } from 'vitest';
import {
  COURIER_CATALOG,
  COURIER_LIST,
  COURIERS,
  buildTrackingUrl,
  detectCourier,
  formatDeliveryEstimate,
  formatShippingStatus,
  getCourierInfo,
  type CourierCode,
  type ShippingStatus,
} from './logistics';

describe('logistics directory and catalog', () => {
  it('exposes all required couriers with codes, templates, and ETAs', () => {
    const expectedCouriers: CourierCode[] = [
      'shiprocket',
      'delhivery',
      'bluedart',
      'dtdc',
      'speedpost',
      'ekart',
      'xpressbees',
      'custom',
    ];

    expect(COURIER_LIST).toHaveLength(expectedCouriers.length);

    expectedCouriers.forEach((code) => {
      const courier = COURIER_CATALOG[code];
      expect(courier).toBeDefined();
      expect(courier.code).toBe(code);
      expect(typeof courier.name).toBe('string');
      expect(typeof courier.trackingUrlTemplate).toBe('string');
      expect(courier.defaultEtaDays).toBeGreaterThan(0);
    });
  });

  it('allows COURIERS to be accessed both as an array and by courier code', () => {
    // Array iteration and length
    expect(Array.isArray(COURIERS)).toBe(true);
    expect(COURIERS.length).toBe(8);
    const codes = COURIERS.map((c) => c.code);
    expect(codes).toContain('shiprocket');
    expect(codes).toContain('delhivery');
    expect(codes).toContain('speedpost');

    // Key lookup
    expect(COURIERS.shiprocket.name).toBe('Shiprocket');
    expect(COURIERS.delhivery.name).toBe('Delhivery');
    expect(COURIERS.bluedart.name).toBe('Blue Dart');
  });

  it('getCourierInfo normalizes aliases and casing', () => {
    expect(getCourierInfo('shiprocket')?.code).toBe('shiprocket');
    expect(getCourierInfo('SHIPROCKET')?.code).toBe('shiprocket');
    expect(getCourierInfo('Delhivery')?.code).toBe('delhivery');
    expect(getCourierInfo('Blue Dart')?.code).toBe('bluedart');
    expect(getCourierInfo('bluedart')?.code).toBe('bluedart');
    expect(getCourierInfo('India Post')?.code).toBe('speedpost');
    expect(getCourierInfo('Speed Post')?.code).toBe('speedpost');
    expect(getCourierInfo('speedpost')?.code).toBe('speedpost');
    expect(getCourierInfo('Ekart Logistics')?.code).toBe('ekart');
    expect(getCourierInfo('xpressbees')?.code).toBe('xpressbees');
    expect(getCourierInfo('custom')?.code).toBe('custom');
    expect(getCourierInfo('unknown_courier')).toBeUndefined();
    expect(getCourierInfo('')).toBeUndefined();
    expect(getCourierInfo(null)).toBeUndefined();
  });
});

describe('buildTrackingUrl', () => {
  it('generates correct tracking URLs for catalog couriers', () => {
    expect(buildTrackingUrl('shiprocket', 'SR123456789')).toBe(
      'https://shiprocket.co/tracking/SR123456789',
    );
    expect(buildTrackingUrl('delhivery', '123456789012')).toBe(
      'https://www.delhivery.com/track/package/123456789012',
    );
    expect(buildTrackingUrl('bluedart', '123456789')).toBe(
      'https://www.bluedart.com/tracking?trackNumber=123456789',
    );
    expect(buildTrackingUrl('dtdc', 'D12345678')).toBe(
      'https://www.dtdc.in/tracking/shipment-tracking.asp?trackingNo=D12345678',
    );
    expect(buildTrackingUrl('speedpost', 'EM123456789IN')).toBe(
      'https://www.indiapost.gov.in/_layouts/15/dpt.cptc.tracktrace/tracktrace.aspx?trackingNo=EM123456789IN',
    );
    expect(buildTrackingUrl('ekart', 'FMPC123456789')).toBe(
      'https://ekartlogistics.com/shipmenttrack/FMPC123456789',
    );
    expect(buildTrackingUrl('xpressbees', 'XB123456789')).toBe(
      'https://www.xpressbees.com/track?awb=XB123456789',
    );
  });

  it('handles spaces and trims inputs', () => {
    expect(buildTrackingUrl('delhivery', '  123456789012  ')).toBe(
      'https://www.delhivery.com/track/package/123456789012',
    );
    expect(buildTrackingUrl('Blue Dart', '123456789')).toBe(
      'https://www.bluedart.com/tracking?trackNumber=123456789',
    );
  });

  it('handles custom URLs with {awb} and other placeholders', () => {
    expect(
      buildTrackingUrl('custom', 'PKG123', 'https://track.customcourier.com/status?awb={awb}'),
    ).toBe('https://track.customcourier.com/status?awb=PKG123');

    expect(
      buildTrackingUrl('custom', 'PKG123', 'https://track.customcourier.com/status?trackingNumber={trackingNumber}'),
    ).toBe('https://track.customcourier.com/status?trackingNumber=PKG123');

    expect(
      buildTrackingUrl('custom', 'PKG123', 'https://track.customcourier.com/track/'),
    ).toBe('https://track.customcourier.com/track/PKG123');

    expect(
      buildTrackingUrl('custom', 'PKG123', 'https://track.customcourier.com/track?awb='),
    ).toBe('https://track.customcourier.com/track?awb=PKG123');
  });

  it('returns direct URL if tracking number is already a full URL', () => {
    expect(buildTrackingUrl('custom', 'https://example.com/live-tracking/999')).toBe(
      'https://example.com/live-tracking/999',
    );
    expect(buildTrackingUrl('delhivery', 'https://custom.delhivery.com/tracking/999')).toBe(
      'https://custom.delhivery.com/tracking/999',
    );
  });

  it('falls back to search query for unknown couriers without customUrl', () => {
    expect(buildTrackingUrl('custom', 'AWB123456')).toContain('google.com/search?q=');
    expect(buildTrackingUrl('fedex', '9988776655')).toContain('google.com/search?q=');
  });

  it('returns empty string if tracking number and customUrl are empty', () => {
    expect(buildTrackingUrl('delhivery', '')).toBe('');
    expect(buildTrackingUrl('custom', '')).toBe('');
  });
});

describe('detectCourier', () => {
  it('detects Speed Post / India Post patterns', () => {
    expect(detectCourier('EM123456789IN')).toBe('speedpost');
    expect(detectCourier('CP987654321IN')).toBe('speedpost');
    expect(detectCourier('RM112233445IN')).toBe('speedpost');
    expect(detectCourier('em123456789in')).toBe('speedpost');
    expect(detectCourier('EM 123 456 789 IN')).toBe('speedpost');
  });

  it('detects Delhivery 12-14 digit numeric AWBs', () => {
    expect(detectCourier('123456789012')).toBe('delhivery'); // 12 digits
    expect(detectCourier('1234567890123')).toBe('delhivery'); // 13 digits
    expect(detectCourier('12345678901234')).toBe('delhivery'); // 14 digits
    expect(detectCourier('1234-5678-9012')).toBe('delhivery'); // with hyphens
  });

  it('detects Blue Dart 9-11 digit numeric AWBs', () => {
    expect(detectCourier('123456789')).toBe('bluedart'); // 9 digits
    expect(detectCourier('1234567890')).toBe('bluedart'); // 10 digits
    expect(detectCourier('12345678901')).toBe('bluedart'); // 11 digits
  });

  it('detects DTDC consignments', () => {
    expect(detectCourier('D12345678')).toBe('dtdc');
    expect(detectCourier('B12345678')).toBe('dtdc');
    expect(detectCourier('Z12345678')).toBe('dtdc');
    expect(detectCourier('DTD123456789')).toBe('dtdc');
  });

  it('detects Ekart shipments', () => {
    expect(detectCourier('FMPC1234567890')).toBe('ekart');
    expect(detectCourier('FMPP9876543210')).toBe('ekart');
    expect(detectCourier('EKART12345678')).toBe('ekart');
    expect(detectCourier('EKT998877')).toBe('ekart');
  });

  it('detects Xpressbees shipments', () => {
    expect(detectCourier('XB123456789')).toBe('xpressbees');
    expect(detectCourier('XPB987654321')).toBe('xpressbees');
    expect(detectCourier('XPRESSBEES12345')).toBe('xpressbees');
  });

  it('detects Shiprocket shipments', () => {
    expect(detectCourier('SR123456789')).toBe('shiprocket');
    expect(detectCourier('SHIPROCKET98765')).toBe('shiprocket');
  });

  it('returns null for unrecognized or empty inputs', () => {
    expect(detectCourier('')).toBeNull();
    expect(detectCourier('   ')).toBeNull();
    expect(detectCourier('12345')).toBeNull(); // too short for bluedart
    expect(detectCourier('1234567890123456')).toBeNull(); // too long for delhivery
    expect(detectCourier('XYZUNKNOWN99')).toBeNull();
  });
});

describe('formatShippingStatus', () => {
  it('formats canonical statuses correctly', () => {
    const unfulfilled = formatShippingStatus('unfulfilled');
    expect(unfulfilled.label).toBe('Order Placed');
    expect(unfulfilled.stepIndex).toBe(0);

    const labelCreated = formatShippingStatus('label_created');
    expect(labelCreated.label).toBe('Label Created');
    expect(labelCreated.stepIndex).toBe(1);

    const inTransit = formatShippingStatus('in_transit');
    expect(inTransit.label).toBe('In Transit');
    expect(inTransit.stepIndex).toBe(2);

    const outForDelivery = formatShippingStatus('out_for_delivery');
    expect(outForDelivery.label).toBe('Out for Delivery');
    expect(outForDelivery.stepIndex).toBe(3);

    const delivered = formatShippingStatus('delivered');
    expect(delivered.label).toBe('Delivered');
    expect(delivered.stepIndex).toBe(4);

    const failed = formatShippingStatus('failed_attempt');
    expect(failed.label).toBe('Delivery Attempted');
    expect(failed.stepIndex).toBe(3);

    const rto = formatShippingStatus('rto');
    expect(rto.label).toBe('Returned to Origin');
    expect(rto.stepIndex).toBe(-1);
  });

  it('handles casing and unknown statuses gracefully', () => {
    expect(formatShippingStatus('IN_TRANSIT' as ShippingStatus).stepIndex).toBe(2);
    expect(formatShippingStatus('Delivered' as ShippingStatus).stepIndex).toBe(4);

    const unknown = formatShippingStatus('custom_pending_review');
    expect(unknown.label).toBe('Custom Pending Review');
    expect(unknown.stepIndex).toBe(0);

    const empty = formatShippingStatus('');
    expect(empty.label).toBe('Order Placed');
  });
});

describe('formatDeliveryEstimate', () => {
  it('formats explicit ETA ISO date string', () => {
    const formatted = formatDeliveryEstimate(undefined, '2026-11-28');
    expect(formatted).toBe('Estimated delivery by Sat, 28 Nov');
  });

  it('formats explicit ETA with timestamp', () => {
    const formatted = formatDeliveryEstimate(undefined, '2026-12-05T14:30:00.000Z');
    expect(formatted).toContain('5 Dec');
    expect(formatted).toContain('Estimated delivery by');
  });

  it('formats descriptive ETA strings', () => {
    expect(formatDeliveryEstimate(undefined, '2-3 business days')).toBe(
      'Estimated delivery: 2-3 business days',
    );
    expect(formatDeliveryEstimate(undefined, 'Estimated delivery by tomorrow')).toBe(
      'Estimated delivery by tomorrow',
    );
  });

  it('formats estimate when only shippedAt date is provided', () => {
    const formatted = formatDeliveryEstimate('2026-11-24');
    expect(formatted).toContain('Shipped on Tue, 24 Nov');
    expect(formatted).toContain('Est. delivery in 3–5 business days');
  });

  it('falls back to default estimate when neither date is provided', () => {
    expect(formatDeliveryEstimate()).toBe('Estimated delivery within 3–5 business days');
    expect(formatDeliveryEstimate('', '')).toBe('Estimated delivery within 3–5 business days');
  });
});
