# Make My Perfume — Production Implementation Plan & Technical Architecture
**Methodology:** Elephant-Goldfish Model (EGM)  
**Date:** 21 November 2026  
**Status:** Architectural Plan & Execution Blueprint  

---

## 1. System Context & Architectural Invariants (The Elephant)

The **Elephant** maintains the unbroken historical context, design constraints, and technological invariants of Make My Perfume:

1. **Atelier Brand & Motion Invariants**:
   * Design tokens in `src/styles/tokens.css` remain the sole source of colors, fonts, and spacing.
   * Cormorant Garamond (display) and Jost (body/UI) typography must not be overridden.
   * Motion is strictly restricted to `transform`, `opacity`, and `clip-path` (with existing approved exceptions in `CLAUDE.md`).
   * No video anywhere.
2. **Minimal Dependency Principle**:
   * Do not install bloated third-party SDKs when standard Web APIs (`fetch`, Web Crypto, pure JS utilities) suffice.
   * Zero-dependency client-side vector PDF generation ([pdf.ts](file:///e:/makemyperfume/make-my-perfume/src/lib/pdf.ts)) and QR matrix generation ([qr.ts](file:///e:/makemyperfume/make-my-perfume/src/lib/qr.ts)) are already established precedents.
3. **Database Sovereignty & Row Level Security (RLS)**:
   * Supabase PostgreSQL remains the authoritative data store.
   * Direct writes from client browsers are prohibited; state mutations must pass through `SECURITY DEFINER` stored procedures (`place_order`, `submit_custom_perfume_order`, `admin_save_product`) with strict parameter validation and role checks.
4. **Current Incomplete Systems**:
   * Subsystem A: **Automated Payment Processing & Webhook Verification**
   * Subsystem B: **Catalog Activation, Data Normalization & Image Pipeline**
   * Subsystem C: **Transactional Messaging (Email & WhatsApp/SMS)**
   * Subsystem D: **Indian GST & Statutory Invoicing Compliance**
   * Subsystem E: **Fulfillment & 3PL Logistics Integration**
   * Subsystem F: **Production Hosting, Secrets & Security Lockdown**

---

## 2. Subsystem Technical Specifications & Stress-Testing

```mermaid
flowchart TD
    subgraph Client ["Client Layer (React 19)"]
        BagUI["/bag & /make Checkout"]
        RPZ_Script["Razorpay Standard JS"]
        BagUI --> RPZ_Script
    end

    subgraph Serverless ["Edge / Serverless Layer (Vercel / Supabase Edge)"]
        CreateOrderAPI["/api/razorpay-create-order"]
        WebhookAPI["/api/razorpay-webhook"]
        EmailWorker["/api/send-invoice"]
        LogisticsWorker["/api/shiprocket-create-shipment"]
    end

    subgraph Database ["Authoritative Database (Supabase PostgreSQL)"]
        OrdersTable[("orders")]
        ItemsTable[("order_items")]
        PaymentsTable[("payment_transactions")]
        OutboxTable[("email_outbox")]
    end

    subgraph External ["External Third-Party APIs"]
        RPZ["Razorpay Payments API"]
        ResendAPI["Resend Email API"]
        ShiprocketAPI["Shiprocket Logistics API"]
    end

    BagUI -->|1. Request Order ID| CreateOrderAPI
    CreateOrderAPI -->|2. Create PG Order| RPZ
    RPZ_Script -->|3. Collect Payment| RPZ
    RPZ -->|4. Cryptographic Webhook| WebhookAPI
    WebhookAPI -->|5. Verify Signature & Update Status| OrdersTable
    OrdersTable -->|6. Trigger Notifications| OutboxTable
    OutboxTable -->|7. Send Receipt| EmailWorker
    EmailWorker --> ResendAPI
    OrdersTable -->|8. Generate AWB| LogisticsWorker
    LogisticsWorker --> ShiprocketAPI
```

---

### Subsystem A: Automated Payment Processing & Webhook Verification

#### 1. Tech Stack Selection
* **Client**: Standard Razorpay Checkout script (`https://checkout.razorpay.com/v1/checkout.js`) loaded dynamically on demand. No wrapper NPM packages.
* **Serverless Backend**: Native Node.js `crypto` module (built into Vercel Serverless Functions) for HMAC-SHA256 signature verification.
* **Database Extensions**: A dedicated `payment_transactions` audit table and atomic payment state transitions in PostgreSQL.

#### 2. Architecture & Workflow
1. **Order Initiation**:
   * Customer clicks *Pay via UPI / Card / Netbanking*.
   * Client calls `/api/razorpay-create-order` passing `order_id` (created via `place_order` in status `pending_payment`).
   * Server validates order amount from database records (never trusting client-supplied pricing) and calls `https://api.razorpay.com/v1/orders`.
   * Server returns Razorpay `order_id` to the browser.
2. **Client Checkout**:
   * Razorpay modal opens with UPI, Netbanking, Cards, and Wallets.
   * Upon completion, client receives `razorpay_payment_id`, `razorpay_order_id`, and `razorpay_signature`.
3. **Authoritative Webhook Verification (Critical Security Boundary)**:
   * Client success callbacks are treated as UI indicators only; orders are **never marked as paid based on client responses**.
   * Razorpay dispatches `payment.captured` or `order.paid` webhooks directly to `/api/razorpay-webhook`.
   * Webhook endpoint verifies `X-Razorpay-Signature` using `crypto.createHmac('sha256', process.env.RAZORPAY_WEBHOOK_SECRET)`.
   * Webhook calls an atomic Supabase RPC `confirm_order_payment(p_order_id, p_payment_id, p_raw_payload)` which updates `payment_status = 'paid'`, `order_status = 'confirmed'`, decrements inventory, and marks `email_outbox` for dispatch.

#### 3. Hostile Critique & Failure Recovery (`egm-design`)
* **Risk 1: Client Abort / Modal Drop**: Customer closes the browser tab after paying but before the return redirect executes.
  * *Mitigation*: Webhook operates asynchronously. When the webhook arrives, the order is marked paid and confirmation emails trigger regardless of whether the user stayed on the site.
* **Risk 2: Replay Attacks**: Malicious actors replay previously captured webhook payloads.
  * *Mitigation*: The `payment_transactions` table enforces a `UNIQUE(gateway_payment_id)` constraint. Duplicate events return HTTP 200 immediately without executing state changes.
* **Risk 3: Underpayment / Price Tampering**: A client alters product prices in local storage before submission.
  * *Mitigation*: `/api/razorpay-create-order` calculates order subtotal directly by re-querying `order_items` and variant unit prices from PostgreSQL. Client-supplied amounts are ignored.

---

### Subsystem B: Catalog Activation & Image Optimization Pipeline

#### 1. Tech Stack Selection
* **Data Processing**: Python 3 standard library + existing script ([stage-catalogue.py](file:///e:/makemyperfume/make-my-perfume/scripts/stage-catalogue.py)).
* **Image Processing**: `sharp` (already present in `devDependencies`).
* **Storage**: Supabase Storage bucket `product-images` with public read access and authenticated admin upload RLS policies.

#### 2. Architecture & Workflow
1. **Data Normalization & Resolution of Flagged Rows**:
   * In `supabase/staging/workbook-2026-11-10.sql`, 11 rows were flagged because products were extracted from generic category pages rather than individual SKU identifiers (e.g., *Azzaro Chrome*, *1 Million Lucky*).
   * Resolve brand taxonomy:
     * Standardize parent titles and allocate clean slugs (`shop/acqua-di-gio`, `shop/1-million-lucky`).
     * Assign correct audience taxonomy (`men`, `women`, `unisex`) and fragrance types (`eau-de-parfum`, `extrait-de-parfum`).
     * Resolve the rejected row (Row 36, *Azzaro Wanted* with price ₹0) by assigning verified retail prices or excluding it.
2. **High-Resolution Imagery Pipeline**:
   * Source images are saved to `assets/raw-products/<slug>.png`.
   * An automated derivation script (`scripts/derive-product-images.mjs` using `sharp`) generates responsive WebP images:
     * 480w (`<slug>-480.webp`) for mobile cards.
     * 960w (`<slug>-960.webp`) for desktop cards and PDP zoom.
     * Generates dominant background color hex for smooth loading skeletons.
   * Script uploads variants directly to Supabase Storage and records metadata into `public.product_images`.
3. **Publication Transition**:
   * Execute an idempotent publishing migration:
     ```sql
     UPDATE public.products
     SET status = 'published',
         approved_at = NOW(),
         published_at = NOW()
     WHERE id IN (...approved_ids...);
     ```
   * As soon as published records exist, `src/data/repository.ts` switches from the local 6-product fallback to the live database catalog.

#### 3. Hostile Critique & Failure Recovery (`egm-codebase-details`)
* **Risk: Partial / Broken Catalog Render**: If a product is published without an active variant or without an assigned category, it appears as an unpriced or unfilterable phantom listing.
  * *Mitigation*: The database view `v_storefront_products` explicitly enforces `WHERE p.status = 'published' AND EXISTS (SELECT 1 FROM product_variants pv WHERE pv.product_id = p.id AND pv.is_active = true)`. Unpriced products are physically omitted by the view.

---

### Subsystem C: Transactional Messaging (Email & WhatsApp)

#### 1. Tech Stack Selection
* **Email Delivery**: Resend via direct REST API calls (`https://api.resend.com/emails`). Zero third-party SDK dependencies.
* **WhatsApp / SMS Delivery**: Interakt / Gupshup REST API via HTTPS `fetch`.
* **Outbox Infrastructure**: PostgreSQL `email_outbox` table with status tracking (`pending`, `sent`, `failed`).

#### 2. Architecture & Workflow
1. **DNS Authentication Invariants**:
   * Domain `makemyperfume.in` must configure DNS records:
     * `TXT` record for SPF: `v=spf1 include:resend.com ~all`.
     * `CNAME` records for DKIM public key exchange.
     * `TXT` record for DMARC: `v=DMARC1; p=reject; rua=mailto:dmarc@makemyperfume.in`.
2. **Dispatch Mechanics**:
   * When an order is confirmed, the atomic procedure writes to `email_outbox`.
   * Edge Function `send-order-invoice` or `/api/send-invoice` receives the event, attaches the vector PDF generated by `src/lib/pdf.ts`, and executes HTTP POST to Resend.
   * If WhatsApp API is configured (`INTERAKT_API_KEY`), a parallel payload is posted to send a template message: *"Hi {{1}}, your Make My Perfume order #{{2}} is confirmed. Track your order here: {{3}}"*.

#### 3. Hostile Critique & Failure Recovery (`egm-design`)
* **Risk: SMTP Outage / Provider Rate Limiting**: If Resend experiences a momentary outage, emails could be dropped permanently.
  * *Mitigation*: Outbox pattern. Failed attempts record `status = 'failed'` and `error_detail` in `email_outbox`. A lightweight cron schedule (`*/10 * * * *`) retries un-dispatched rows up to 3 times with exponential backoff before alerting admins in `/admin`.

---

### Subsystem D: Statutory Indian GST & Tax Invoicing Compliance

#### 1. Tech Stack Selection
* **Implementation Target**: [pdf.ts](file:///e:/makemyperfume/make-my-perfume/src/lib/pdf.ts) and [invoice.ts](file:///e:/makemyperfume/make-my-perfume/src/lib/invoice.ts).
* **Zero Dependency Invariant**: Retain existing pure vector/canvas PDF generator without pulling in bulky server-side engines like Puppeteer or Chromium.

#### 2. Statutory Data Requirements
Under Section 31 of the Central Goods and Services Tax (CGST) Act, 2017:
1. **Header**:
   * Legal Entity Name & Trade Name: `Make My Perfume LLP` (or registered entity).
   * Registered Address: Full physical address including State and PIN code.
   * **GSTIN**: 15-character statutory alphanumeric code (e.g. `27AAAAA0000A1Z5`).
   * State Code: 2-digit numerical prefix (e.g. `27` for Maharashtra, `07` for Delhi).
2. **Itemization**:
   * Description of Goods: e.g. *Eau de Parfum - 100 ml*.
   * **HSN Code**: Chapter 33 classification (**3303 00 10** for perfumes containing alcohol / **3303 00 90** for other perfumery).
   * Taxable Value: Base price excluding GST.
   * Tax Split:
     * **Intra-state (same state as seller)**: CGST @ 9% + SGST @ 9%.
     * **Inter-state (different state)**: IGST @ 18%.
3. **Statutory Declaration**:
   * *"This is a computer-generated tax invoice. Goods once sold are covered under atelier warranty."*

#### 3. Hostile Critique & Failure Recovery (`egm-implementation-readiness`)
* **Risk: Tax Rounding Discrepancies**: Rounding per-item taxes can cause a ±₹1 mismatch against the aggregate total.
  * *Mitigation*: All invoices calculate tax backwards from the gross MRP using standard reverse tax formula:
    $$\text{Taxable Value} = \frac{\text{Gross Amount}}{1 + \text{GST Rate}}$$
    $$\text{Total GST} = \text{Gross Amount} - \text{Taxable Value}$$
    Taxes are rounded at the line-item level using banker's rounding (`Math.round`), ensuring subtotal + tax = total.

---

### Subsystem E: Fulfillment & 3PL Logistics Integration

#### 1. Tech Stack Selection
* **Provider**: Shiprocket REST API v2 (standard aggregator supporting Delhivery, Bluedart, DTDC, Xpressbees in India).
* **Backend Endpoint**: `/api/shiprocket-create-shipment` (Node.js fetch with Bearer token authentication).

#### 2. Architecture & Workflow
1. **Automated Order Sync**:
   * In `/admin`, when an admin reviews an order and clicks *Approve & Create Shipment*:
   * Backend dispatches an authenticated POST to `https://apiv2.shiprocket.in/v1/external/orders/create/adhoc`.
   * Shiprocket returns:
     * `shipment_id`
     * `order_id`
     * Available couriers with rate estimates.
2. **AWB Generation & Label Printing**:
   * Admin generates Air Waybill (AWB) directly from `/admin`.
   * Shipping label URL and Tracking Number (`awb_code`) are stored on `public.orders`.
   * An automated status email/WhatsApp is triggered to the customer with the live tracking URL (`https://shiprocket.co/tracking/<awb_code>`).

#### 3. Hostile Critique & Failure Recovery (`egm-zoom-out`)
* **Risk of Over-Engineering**: Attempting full automated carrier auto-dispatch on Day 1 introduces unnecessary operational complexity if initial order volume is modest (10–30 orders/week).
  * *Pragmatic Phasing*:
    * **Stage 1 (Launch Day)**: Manual tracking number entry in `/admin` with direct links to courier tracking pages.
    * **Stage 2 (Post-Launch Scale)**: Shiprocket API automated AWB generation.

---

## 3. Step-by-Step Implementation Roadmap

```mermaid
flowchart TD
    subgraph Phase1 ["Phase 1: Security & Catalog Foundation"]
        P1_1["1.1 Run npm install & verify test suite"]
        P1_2["1.2 Claim root admin in remote Supabase"]
        P1_3["1.3 Review & publish core product catalog"]
        P1_4["1.4 Generate WebP crops & upload to storage"]
    end

    subgraph Phase2 ["Phase 2: Payment Gateway & Webhooks"]
        P2_1["2.1 Create Razorpay merchant account"]
        P2_2["2.2 Build /api/razorpay-create-order"]
        P2_3["2.3 Build /api/razorpay-webhook with HMAC check"]
        P2_4["2.4 Update Bag.tsx & Make.tsx checkout dialogs"]
    end

    subgraph Phase3 ["Phase 3: Tax Invoicing & Email Dispatch"]
        P3_1["3.1 Configure Resend DNS (SPF/DKIM/DMARC)"]
        P3_2["3.2 Update pdf.ts with GSTIN, HSN 3303 & Tax Split"]
        P3_3["3.3 Wire send-invoice API to verified domain"]
    end

    subgraph Phase4 ["Phase 4: Production Deployment & Go-Live"]
        P4_1["4.1 Set environment variables in Vercel"]
        P4_2["4.2 Run full E2E Playwright test suite"]
        P4_3["4.3 Execute live test transaction (₹1)"]
        P4_4["4.4 Switch DNS to production domain"]
    end

    Phase1 --> Phase2 --> Phase3 --> Phase4
```

---

## 4. Required Production Secrets & Configuration Matrix

Before deployment, configure the following secrets in Vercel and Supabase:

| Variable Name | Target Service | Purpose | Source |
|---|---|---|---|
| `SUPABASE_PROJECT_URL` | Vercel & Node | Remote database URL | Supabase Dashboard |
| `SUPABASE_ANON_KEY` | Vercel (Public) | Storefront public access | Supabase Dashboard |
| `SUPABASE_SERVICE_ROLE_KEY` | Vercel (Server only) | Administrative server-side mutations | Supabase Dashboard |
| `RAZORPAY_KEY_ID` | Vercel & Client | Client-side Razorpay initialization | Razorpay Dashboard |
| `RAZORPAY_KEY_SECRET` | Vercel (Server only) | Server-side order creation | Razorpay Dashboard |
| `RAZORPAY_WEBHOOK_SECRET` | Vercel (Server only) | HMAC-SHA256 signature validation | Razorpay Webhook Settings |
| `RESEND_API_KEY` | Vercel & Supabase Edge | Transactional email delivery | Resend Console |
| `ORDER_FROM_EMAIL` | Vercel & Supabase Edge | Sender address (`orders@makemyperfume.in`) | Verified DNS Domain |
| `SELLER_GSTIN` | Client / PDF | Tax invoice legal compliance | Business Tax Registration |
| `SELLER_LEGAL_ADDRESS` | Client / PDF | Tax invoice legal compliance | Business Registration |
| `MERCHANT_UPI_ID` | Vercel | Fallback manual UPI address | Bank Account VPA |
| `MERCHANT_NAME` | Vercel | Display entity name | Business Name |
| `INITIAL_ADMIN_EMAIL` | Node CLI | Root admin email for `bootstrap-admin.mjs` | Owner Account |
| `SHIPROCKET_EMAIL` / `SHIPROCKET_PASSWORD` | Vercel (Optional) | Bearer auth for `/api/shiprocket-create-shipment` | Shiprocket API User |
| `SHIPROCKET_PICKUP_LOCATION` | Vercel (Optional) | Warehouse pickup alias in Shiprocket | Shiprocket Settings |
| `INTERAKT_API_KEY` | Vercel (Optional) | WhatsApp order alert dispatch in `/api/send-invoice` | Interakt Dashboard |
| `CRON_SECRET` | Vercel (Optional) | Bearer guard for `/api/retry-outbox` | Generated Secret |

---

## 5. Implementation Progress Note (2026-11-28)

* **Implemented & Hardened Offline**: SQL migrations (`20261128000100` & `20261128000200_production_hardening_and_variant_labels.sql`), hardened serverless handlers (`/api/razorpay-create-order.js`, `/api/razorpay-verify.js`, `/api/razorpay-webhook.js`, `/api/shiprocket-create-shipment.js`, `/api/retry-outbox.js`, `/api/send-invoice.js`, `vercel.json`), frontend checkout/PDF/QR/GST/storage/legal fixes (`src/lib/razorpay.ts`, `pdf.ts`, `qr.ts`, `gst.ts`, `invoice.ts`, `storage.ts`, `Bag.tsx`, `Make.tsx`, `Admin.tsx`, `InfoPage.tsx`), `D1`–`D5` locked catalog pipeline + `178/178` real scent note profiles & trademark-safe Make My Perfume studio WebPs (`build-brand-catalog-images.mjs` across `8` batches), and `vite.config.ts` local parity.
* **Pending Live Cutover**: Populating `.env.local` & Vercel secrets (Supabase, Razorpay, Resend, `CRON_SECRET`, and optional client `SELLER_GSTIN`), pushing `supabase/migrations/` to remote Supabase, running `bootstrap-admin.mjs` and `publish-catalog.mjs --apply --upload-images --naming=inspired --batch-size=25`, and verifying a ₹1 live Razorpay payment flow.
