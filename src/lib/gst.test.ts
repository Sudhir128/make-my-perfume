import { describe, expect, it } from 'vitest';
import { computeGstBreakdown, gstConfigFromRuntime, resolveGstStateCode } from './gst';

describe('GST tax computation engine', () => {
  it('returns null when seller GSTIN is not configured', () => {
    expect(computeGstBreakdown(1890, 'Tamil Nadu', undefined)).toBeNull();
    expect(computeGstBreakdown(1890, 'Tamil Nadu', { sellerGstin: '' })).toBeNull();
    expect(gstConfigFromRuntime({ projectUrl: 'https://x.supabase.co', anonKey: 'k' })).toBeUndefined();
  });

  it('resolves Indian state names and numeric codes accurately', () => {
    expect(resolveGstStateCode('Tamil Nadu')).toBe('33');
    expect(resolveGstStateCode('  maharashtra ')).toBe('27');
    expect(resolveGstStateCode('New Delhi')).toBe('07');
    expect(resolveGstStateCode('TN')).toBe('33');
    expect(resolveGstStateCode('mh')).toBe('27');
    expect(resolveGstStateCode('29')).toBe('29');
    expect(resolveGstStateCode('Unknown')).toBeNull();
  });

  it('computes reverse intra-state CGST + SGST split accurately', () => {
    const res = computeGstBreakdown(1180, 'Tamil Nadu', {
      sellerLegalName: 'Make My Perfume LLP',
      sellerGstin: '33AAAAA0000A1Z5',
      gstRatePct: 18,
    });
    expect(res).not.toBeNull();
    expect(res!.isIntraState).toBe(true);
    expect(res!.taxableValue).toBe(1000);
    expect(res!.totalTax).toBe(180);
    expect(res!.cgstAmount).toBe(90);
    expect(res!.sgstAmount).toBe(90);
    expect(res!.igstAmount).toBe(0);
  });

  it('computes reverse inter-state IGST split accurately', () => {
    const res = computeGstBreakdown(1180, 'Maharashtra', {
      sellerLegalName: 'Make My Perfume LLP',
      sellerGstin: '33AAAAA0000A1Z5',
      gstRatePct: 18,
    });
    expect(res).not.toBeNull();
    expect(res!.isIntraState).toBe(false);
    expect(res!.taxableValue).toBe(1000);
    expect(res!.cgstAmount).toBe(0);
    expect(res!.sgstAmount).toBe(0);
    expect(res!.igstAmount).toBe(180);
  });

  it('handles odd rupee rounding without taxable + tax drift', () => {
    const res = computeGstBreakdown(1890, 'Tamil Nadu', {
      sellerGstin: '33AAAAA0000A1Z5',
      gstRatePct: 18,
    });
    expect(res).not.toBeNull();
    expect(Math.round((res!.taxableValue + res!.cgstAmount + res!.sgstAmount) * 100) / 100).toBe(1890);
  });
});
