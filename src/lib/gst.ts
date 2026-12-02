/*
 * Configurable Indian GST tax computation utilities for Make My Perfume invoices.
 * Keeps receipts clean when GSTIN is unconfigured, and renders exact HSN +
 * CGST/SGST (intra-state) or IGST (inter-state) reverse-GST breakdowns once
 * statutory registration metadata is configured via environment variables.
 */
import type { SupabaseRuntimeConfig } from './supabaseConfig';

export interface GstTaxConfig {
  sellerLegalName?: string;
  sellerGstin?: string;
  sellerAddress?: string;
  sellerStateCode?: string;
  hsnCode?: string;
  gstRatePct?: number;
}

export interface GstBreakdown {
  sellerLegalName: string;
  sellerGstin: string;
  sellerAddress?: string;
  sellerStateCode: string;
  customerStateCode: string | null;
  hsnCode: string;
  gstRatePct: number;
  isIntraState: boolean;
  taxableValue: number;
  cgstAmount: number;
  sgstAmount: number;
  igstAmount: number;
  totalTax: number;
}

const STATE_CODE_MAP: Record<string, string> = {
  'jammu and kashmir': '01',
  'jammu & kashmir': '01',
  'himachal pradesh': '02',
  'punjab': '03',
  'chandigarh': '04',
  'uttarakhand': '05',
  'uttaranchal': '05',
  'haryana': '06',
  'delhi': '07',
  'new delhi': '07',
  'nct of delhi': '07',
  'rajasthan': '08',
  'uttar pradesh': '09',
  'bihar': '10',
  'sikkim': '11',
  'arunachal pradesh': '12',
  'nagaland': '13',
  'manipur': '14',
  'mizoram': '15',
  'tripura': '16',
  'meghalaya': '17',
  'assam': '18',
  'west bengal': '19',
  'jharkhand': '20',
  'odisha': '21',
  'orissa': '21',
  'chhattisgarh': '22',
  'madhya pradesh': '23',
  'gujarat': '24',
  'dadra and nagar haveli': '26',
  'daman and diu': '26',
  'maharashtra': '27',
  'karnataka': '29',
  'goa': '30',
  'lakshadweep': '31',
  'kerala': '32',
  'tamil nadu': '33',
  'tamilnadu': '33',
  'puducherry': '34',
  'pondicherry': '34',
  'andaman and nicobar islands': '35',
  'telangana': '36',
  'andhra pradesh': '37',
  'ladakh': '38',
  'jk': '01', 'hp': '02', 'pb': '03', 'ch': '04', 'uk': '05', 'hr': '06',
  'dl': '07', 'rj': '08', 'up': '09', 'br': '10', 'sk': '11', 'ar': '12',
  'nl': '13', 'mn': '14', 'mz': '15', 'tr': '16', 'ml': '17', 'as': '18',
  'wb': '19', 'jh': '20', 'od': '21', 'or': '21', 'cg': '22', 'ct': '22',
  'mp': '23', 'gj': '24', 'dd': '26', 'dn': '26', 'mh': '27', 'ka': '29',
  'ga': '30', 'ld': '31', 'kl': '32', 'tn': '33', 'py': '34', 'an': '35',
  'ts': '36', 'tg': '36', 'ap': '37', 'la': '38',
};

function round2(n: number): number {
  return Math.round((n + Number.EPSILON) * 100) / 100;
}

/**
 * Extracts GstTaxConfig from runtime config if `sellerGstin` is present.
 */
export function gstConfigFromRuntime(runtime: SupabaseRuntimeConfig | null | undefined): GstTaxConfig | undefined {
  if (!runtime?.sellerGstin?.trim()) return undefined;
  return {
    sellerLegalName: runtime.sellerLegalName || runtime.merchantName || 'Make My Perfume',
    sellerGstin: runtime.sellerGstin.trim(),
    sellerAddress: runtime.sellerAddress?.trim(),
    sellerStateCode: runtime.sellerStateCode?.trim() || runtime.sellerGstin.trim().slice(0, 2),
    hsnCode: runtime.hsnCode?.trim() || '33030010',
    gstRatePct: runtime.gstRatePct && runtime.gstRatePct > 0 ? runtime.gstRatePct : 18,
  };
}

/**
 * Resolves a 2-digit Indian GST state code from state name or numeric prefix.
 */
export function resolveGstStateCode(state?: string | null): string | null {
  if (!state) return null;
  const cleaned = state.trim().toLowerCase().replace(/\s+/g, ' ');
  if (/^\d{2}$/.test(cleaned)) return cleaned;
  return STATE_CODE_MAP[cleaned] ?? null;
}

/**
 * Computes reverse-GST tax split (Taxable Value + CGST/SGST or IGST) from
 * GST-inclusive gross total. Returns null when no seller GSTIN is configured.
 */
export function computeGstBreakdown(
  grossTotal: number,
  customerState?: string | null,
  config?: GstTaxConfig | null,
): GstBreakdown | null {
  const gstin = config?.sellerGstin?.trim();
  if (!gstin) return null;

  const rate = config?.gstRatePct && config.gstRatePct > 0 ? config.gstRatePct : 18;
  const sellerStateCode = (config?.sellerStateCode?.trim() || gstin.slice(0, 2)).padStart(2, '0');
  const customerStateCode = resolveGstStateCode(customerState);
  const isIntraState = customerStateCode !== null && customerStateCode === sellerStateCode;

  const safeTotal = Math.max(0, grossTotal);
  const taxableValue = round2(safeTotal / (1 + rate / 100));
  const totalTax = round2(safeTotal - taxableValue);

  let cgstAmount = 0;
  let sgstAmount = 0;
  let igstAmount = 0;

  if (isIntraState) {
    cgstAmount = round2(totalTax / 2);
    sgstAmount = round2(totalTax - cgstAmount);
  } else {
    igstAmount = totalTax;
  }

  return {
    sellerLegalName: config?.sellerLegalName?.trim() || 'Make My Perfume',
    sellerGstin: gstin,
    sellerAddress: config?.sellerAddress?.trim(),
    sellerStateCode,
    customerStateCode,
    hsnCode: config?.hsnCode?.trim() || '33030010',
    gstRatePct: rate,
    isIntraState,
    taxableValue,
    cgstAmount,
    sgstAmount,
    igstAmount,
    totalTax,
  };
}
