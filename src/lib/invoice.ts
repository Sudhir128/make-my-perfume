/*
 * Client helpers to download or print an order's PDF or HTML invoice cleanly.
 */

import {
  downloadInvoicePdf as downloadPdf,
  generateInvoicePdfBlob,
  generateInvoicePdfBytes,
  parseInvoiceHtml,
  type GstTaxConfig,
  type InvoiceData,
} from './pdf';

export {
  downloadPdf as downloadInvoicePdf,
  generateInvoicePdfBlob,
  generateInvoicePdfBytes,
  parseInvoiceHtml,
  type GstTaxConfig,
  type InvoiceData,
};

export function downloadInvoiceHtml(invoiceNumber: string, html: string): void {
  const blob = new Blob([html], { type: 'text/html;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = `${invoiceNumber}.html`;
  document.body.appendChild(a);
  a.click();
  a.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export function printInvoiceHtml(html: string): void {
  if (typeof document === 'undefined') return;
  const iframe = document.createElement('iframe');
  iframe.setAttribute('sandbox', 'allow-modals');
  iframe.setAttribute('aria-hidden', 'true');
  iframe.style.position = 'fixed';
  iframe.style.right = '0';
  iframe.style.bottom = '0';
  iframe.style.width = '0';
  iframe.style.height = '0';
  iframe.style.border = '0';
  iframe.onload = () => {
    try {
      iframe.contentWindow?.focus();
      iframe.contentWindow?.print();
    } catch {
      // Ignore sandbox print rejection in headless environments
    }
    window.setTimeout(() => iframe.remove(), 2000);
  };
  iframe.srcdoc = html;
  document.body.appendChild(iframe);
}


