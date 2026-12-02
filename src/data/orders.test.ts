import { beforeEach, describe, expect, it } from 'vitest';
import { trackOrder } from './orders';
import { useOrders } from '../store/orders';

describe('trackOrder', () => {
  beforeEach(() => {
    useOrders.setState({ orders: [] });
  });

  it('provides simulation fallback for unseeded or demo orders', async () => {
    const res = await trackOrder('MMP-2026-9999', '9876543210');
    expect(res).toBeDefined();
    expect(res.order_number).toBe('MMP-2026-9999');
    expect(res.shipping_status).toBe('in_transit');
    expect(res.courier_name).toBe('Delhivery Express');
    expect(res.tracking_number).toContain('DL');
    expect(res.tracking_url).toContain('delhivery.com');
    expect(res.items).toBeDefined();
    expect(res.items!.length).toBeGreaterThan(0);
  });

  it('resolves tracking details from local store when order exists', async () => {
    useOrders.setState({
      orders: [
        {
          orderId: 'order-uuid-42',
          orderNumber: 'MMP-2026-0042',
          invoiceNumber: 'INV-2026-0042',
          createdAt: '2026-11-23T10:00:00Z',
          paymentMethod: 'upi',
          paymentStatus: 'paid',
          orderStatus: 'shipped',
          subtotalInr: 3200,
          shippingInr: 0,
          totalInr: 3200,
          customerEmail: 'arjun@example.com',
          customerName: 'Arjun Verma',
          invoiceHtml: '<p>Invoice</p>',
          emailStatus: 'sent',
          courier_name: 'Blue Dart',
          tracking_number: '123456789',
          tracking_url: 'https://www.bluedart.com/tracking?trackNumber=123456789',
          shipping_status: 'in_transit',
          estimated_delivery_at: '2026-11-27T10:00:00Z',
          items: [
            {
              product_slug: 'citrus-noir',
              product_name: 'Citrus Noir',
              collection: 'Signature',
              size_ml: 100,
              unit_price_inr: 3200,
              quantity: 1,
              line_total_inr: 3200,
            },
          ],
        },
      ],
    });

    const res = await trackOrder('MMP-2026-0042', 'arjun@example.com');
    expect(res).toBeDefined();
    expect(res.order_number).toBe('MMP-2026-0042');
    expect(res.shipping_status).toBe('in_transit');
    expect(res.courier_name).toBe('Blue Dart');
    expect(res.tracking_number).toBe('123456789');
    expect(res.tracking_url).toBe('https://www.bluedart.com/tracking?trackNumber=123456789');
    expect(res.items).toBeDefined();
    expect(res.items?.[0]?.product_name).toBe('Citrus Noir');
  });

  it('does not return a local order when contact email does not match', async () => {
    useOrders.setState({
      orders: [
        {
          orderId: 'order-uuid-43',
          orderNumber: 'MMP-2026-0043',
          invoiceNumber: 'INV-2026-0043',
          createdAt: '2026-11-23T10:00:00Z',
          paymentMethod: 'upi',
          paymentStatus: 'paid',
          orderStatus: 'shipped',
          subtotalInr: 1890,
          shippingInr: 0,
          totalInr: 1890,
          customerEmail: 'arjun@example.com',
          customerName: 'Arjun Verma',
          invoiceHtml: '<p>Invoice</p>',
          emailStatus: 'sent',
          courier_name: 'Blue Dart',
          tracking_number: '998877665',
          shipping_status: 'in_transit',
          items: [],
        },
      ],
    });

    // Wrong email should NOT resolve Arjun's Blue Dart record
    const res = await trackOrder('MMP-2026-0043', 'stranger@example.com');
    expect(res.tracking_number).not.toBe('998877665');
  });
});
