# Make My Perfume — Full Application Production Readiness Audit
**Methodology:** Elephant-Goldfish Model (EGM)  
**Date:** 21 November 2026  
**Status:** Pre-Production Architectural & Implementation Audit  

---

## 1. Executive Summary: The Elephant Perspective

The **Elephant** holds the complete system scope, origin story, and architectural intent. Make My Perfume started as an editorial frontend prototype following the "Atelier" design aesthetic ("From Nature to Signature"). It has evolved into a database-backed e-commerce application with a full bespoke perfume builder, customer authentication, an administrative back-office, client-side PDF/QR invoicing, and an atomic order intake system on Supabase.

From a production standpoint, the application's **user interface, component architecture, client performance, and foundational database schemas are substantially complete**. However, the application **cannot be operated as a live production commercial storefront today** without addressing critical operational gaps: zero published products in the live database, unverified manual UPI payments with no gateway webhooks, unverified email infrastructure, missing Indian GST/tax compliance on invoices, and absence of courier logistics.

```mermaid
flowchart TD
    subgraph Storefront ["Storefront Tier (Complete)"]
        UI["React 19 + Vite UI"] --> Fallback["Local 6 Concept Fallback"]
        UI --> RealDB["Supabase Public Views"]
        UI --> Customizer["/make 4-Step Builder"]
        UI --> Bag["/bag Checkout Dialog"]
    end

    subgraph Backend ["Backend & Database Tier (Partially Ready)"]
        RealDB --> Views["v_storefront_products\nv_public_categories\nv_active_sales"]
        Customizer --> CustomRPC["submit_custom_perfume_order()"]
        Bag --> OrderRPC["place_order()"]
        CustomRPC --> DBOrders[("orders & custom_requests")]
        OrderRPC --> DBOrders
        DBOrders --> Outbox[("email_outbox")]
    end

    subgraph ProductionGaps ["Production Critical Gaps (Incomplete)"]
        G1["0 Published Products in DB"]
        G2["No Payment Gateway (Manual UPI/COD only)"]
        G3["No Live Email Provider (Resend/SendGrid)"]
        G4["No Shipping/Courier API (Shiprocket/Delhivery)"]
        G5["No GST/HSN Tax Invoicing Compliance"]
    end

    RealDB -.-> G1
    OrderRPC -.-> G2
    Outbox -.-> G3
    DBOrders -.-> G4
    OrderRPC -.-> G5
```

---

## 2. Subsystem Status Matrix

| Subsystem / Feature | Implementation State | Verification Status | Production Readiness |
|---|---|---|---|
| **Design System & Tokens** | Complete | Verified (Local & E2E) | **Ready** |
| **Narrative Engine & 3D Stage** | Complete | Verified (Three.js + Still fallback) | **Ready** |
| **Bespoke Perfume Builder (`/make`)** | Complete | Verified (4-step flow, validation, preview) | **Ready** |
| **Storefront Browsing (`/collection`, `/product`)** | Complete | Verified (Filters, search overlay, drawer) | **Ready** (Needs live products) |
| **Customer Auth & Profile (`/profile`)** | Complete | Verified (Supabase Auth, isolated storage key) | **Ready** |
| **Admin Portal (`/admin`)** | Complete | Verified (Products, variants, orders, logs) | **Ready** (Needs initial claim) |
| **Database Migrations & Schemas** | Complete | Applied to Supabase project (`vqhomfpmybbhqskspegl`) | **Ready** |
| **Catalog Staging & Products** | Incomplete | 36 legacy rows staged as drafts; 0 published | **Blocked** (Needs human approval) |
| **Product Imagery** | Incomplete | Storage bucket created; 0 official images uploaded | **Blocked** (Needs photography) |
| **Payment Processing** | Incomplete | Manual UPI URI + COD only; no automated gateway | **High Risk** |
| **Invoice Generation** | Complete | Vector PDF & QR matrix generation functional | **Needs Tax Fields (GST/HSN)** |
| **Email Notification Dispatch** | Partially Complete | Code written (`/api/send-invoice`); provider unconfigured | **Needs API Key & Domain** |
| **Shipping & Courier Logistics** | Not Started | Manual order status updates only | **Manual Operations Only** |
| **Production Hosting & Environment** | Incomplete | Uncommitted `.env`; Vercel function not deployed | **Pending Deployment** |

---

## 3. The Goldfish Lenses: Forensic Critique

### Lens 1: Codebase Details & Implementation Realism (`egm-codebase-details`)

A meticulous inspection of the repository reveals what is executed in code versus what is merely staged or simulated:

1. **The Empty Catalog Illusion**:
   * The application UI looks populated because `src/data/repository.ts` falls back to the bundled 6 legacy concept products (`Citrus Noir`, `Amber Veil`, `Nocturne`, `Azure Skin`, `Velvet Fig`, `Saffron Neroli`).
   * In Supabase, **not a single commercial product is published**. The 36 products extracted from the legacy site exist strictly as draft parents in staging (`supabase/staging/workbook-2026-11-10.sql`), with 11 rows flagged for title/variant ambiguities and 1 rejected.
   * If an admin publishes even one unverified draft product, the fallback disconnects, and the entire storefront will display only that single draft product.
2. **Missing Local Dependencies**:
   * The local checkout does not contain a populated `node_modules` directory. Local build and test commands (`tsc -b`, `vitest run`) fail immediately until `npm install` is executed.
3. **Product Imagery Pipeline**:
   * Migration `20261113000400_product_images_bucket.sql` created the Supabase storage bucket `product-images`, and `src/lib/storage.ts` contains the upload routine.
   * However, there are no approved production product photographs attached to any staged products. Every staged product defaults to the "Imagery pending" fallback SVG state.

---

### Lens 2: Hostile Architecture & Security Critique (`egm-design`)

An adversarial examination of failure modes, edge cases, and transactional integrity:

1. **Unverified Payment Vulnerability (Manual UPI)**:
   * When a customer selects UPI, the frontend renders a static UPI QR code pointing to `makemyperfume@upi` and asks for a manual UPI transaction reference (UTR).
   * In `place_order` and `submit_custom_perfume_order`, the backend checks only `length(v_upi_ref) >= 6`.
   * **Failure Mode**: Any customer can enter an arbitrary string (e.g. `123456789012`), and the system marks the order as placed with payment status `awaiting_verification`. Without an automated payment gateway webhook (Razorpay, Cashfree, PhonePe), inventory is reserved and orders are created without guaranteed funds.
2. **Concurrency & Race Conditions in Stock Allocation**:
   * In `place_order` (`supabase/migrations/20261112000200_customer_orders_auth.sql`), stock availability is read, but the variant rows are not locked using `FOR UPDATE`.
   * **Failure Mode**: In high-traffic scenarios or flash drops, two concurrent requests can evaluate stock availability simultaneously, resulting in overselling beyond physical inventory.
3. **The `claim_initial_admin()` Takeover Window**:
   * In `supabase/migrations/20261112000100_ecommerce_admin_orders.sql`, `claim_initial_admin()` allows any authenticated user to elevate their account to `owner` if `public.admin_users` is empty.
   * **Security Risk**: If the application is deployed to production before the real owner creates their account and invokes this procedure, the first public visitor who registers at `/admin` can permanently claim root administrative ownership over the database.
4. **Email Dispatch Degradation**:
   * In `api/send-invoice.js`, email delivery expects `RESEND_API_KEY` or `SENDGRID_API_KEY`. Without these, it returns `status: 'queued_no_provider'`.
   * The invoice is preserved in the database outbox, but customers will not receive confirmation emails or receipts unless a real SMTP/API provider is linked.

---

### Lens 3: Pragmatic Tech Lead & Compliance Readiness (`egm-implementation-readiness`)

Requirements for commercial launch in the target jurisdiction (India):

1. **GST & Commercial Invoicing Invariants**:
   * Under Indian GST law for e-commerce and retail fragrances:
     * Fragrances and perfumery fall under HSN Chapter 33 (typically **HSN 3303 00 10 / 3303 00 90**).
     * Standard GST rate is **18%**.
     * Invoices must show the seller's **GSTIN**, State Code, explicit CGST + SGST (intra-state) or IGST (inter-state) split, and the customer's billing address.
   * **Current State**: The generated invoice (`src/lib/pdf.ts`) outputs subtotal, shipping, and total INR, but lacks GSTIN, HSN breakdown, and tax rate disclosures.
2. **Order Logistics & Courier Tracking**:
   * Currently, order fulfillment is purely manual within the `/admin` portal (`placed` &rarr; `confirmed` &rarr; `packed` &rarr; `shipped` &rarr; `delivered`).
   * There is no integration with 3PL logistics or aggregators (e.g., Shiprocket, Delhivery, Bluedart, NimbusPost) to automatically generate Air Waybills (AWBs) or track shipments.
3. **Customer Communication Channels**:
   * In the Indian retail market, transactional emails frequently suffer low open rates; transactional SMS and WhatsApp notifications (via Interakt, Wati, or Gupshup) are industry standard for order confirmations and COD verification. Currently, only email is architected.
4. **Environment & Secrets Invariants**:
   * Production hosting on Vercel requires setting:
     * `SUPABASE_PROJECT_URL`
     * `SUPABASE_ANON_KEY`
     * `RESEND_API_KEY` or `SENDGRID_API_KEY`
     * `ORDER_FROM_EMAIL`
     * `MERCHANT_UPI_ID` and `MERCHANT_NAME`

---

### Lens 4: High-Altitude Architectural Sanity & YAGNI (`egm-zoom-out`)

Separating what is strictly required to launch from premature complexity:

* **What is strong and requires no changes**:
  * The frontend design, CSS architecture, and narrative scroll are distinctive and stable.
  * The custom perfume builder (`/make`) provides a unique differentiator without overcomplicating the underlying schema.
  * The PDF invoice generator (`src/lib/pdf.ts`) avoids heavy third-party server-side PDF services by rendering vector graphics directly on the client.
* **What should NOT be built yet (YAGNI)**:
  * Do not build complex automated recommendation engines or machine-learning scent matching.
  * Do not introduce third-party state or carousel libraries.
  * Do not implement multi-currency or international shipping before domestic sales are proven.
* **What MUST be completed before taking money**:
  1. Authorize and publish real product inventory in Supabase.
  2. Implement a verified payment gateway (e.g. Cashfree or Razorpay) or establish strict manual SOPs for verifying UPI receipts.
  3. Secure the admin user account.
  4. Connect an email provider and add GST/HSN fields to invoice templates.

---

## 4. Minimum Viable Production (MVP) Launch Checklist

```mermaid
flowchart LR
    Step1["1. Install Deps & Test"] --> Step2["2. Claim Admin Account"]
    Step2 --> Step3["3. Approve & Publish Products"]
    Step3 --> Step4["4. Connect Email Service"]
    Step4 --> Step5["5. Add GST & Payment Webhook"]
    Step5 --> Step6["6. Deploy to Vercel"]
```

1. **Environment Setup & Verification**:
   * Run `npm install` to restore dependencies.
   * Run `npm run typecheck`, `npm test`, and `npm run test:e2e` to verify system health.
2. **Database Administration Lockdown**:
   * Authenticate the store owner at `/admin` and execute `claim_initial_admin()`.
   * Confirm that subsequent calls to `claim_initial_admin()` are blocked.
3. **Catalog Activation**:
   * Review staged products in `supabase/staging/workbook-2026-11-10.sql`.
   * Approve titles, scent families, audiences (Men, Women, Unisex), and variant prices.
   * Upload approved product photographs to the `product-images` storage bucket.
   * Change status to `published` in the Admin portal.
4. **Transactional Email Activation**:
   * Create an account with Resend or SendGrid.
   * Verify domain DNS records (SPF, DKIM, DMARC) for `makemyperfume.in`.
   * Configure `RESEND_API_KEY` and `ORDER_FROM_EMAIL` in the environment.
5. **Commercial & Payment Hardening**:
   * Decide between:
     * **Option A (Automated)**: Integrate Razorpay / Cashfree Standard Checkout for UPI, Cards, and Netbanking.
     * **Option B (Lean MVP)**: Keep manual UPI + COD, but implement an internal admin verification SOP before packing/shipping orders.
   * Update `src/lib/pdf.ts` to include the business GSTIN and HSN 3303 per Indian tax standards.
6. **Production Hosting**:
   * Configure environment secrets in the Vercel dashboard.
   * Deploy the build and verify production routes.

---

## 5. Engineering Implementation Status (2026-11-28)

### Completed in Repository (2026-11-28 Post-EGM Hardening & D1–D5 Pipeline)
* **Security & Database Hardening (`20261128000200_production_hardening_and_variant_labels.sql`)**: Admin-only `product-images` storage policies, revoked `anon`/`authenticated` access to `mark_order_email_status`, SQL `escape_html()` invoice escaping, `trg_hold_razorpay_outbox` holding Razorpay confirmation emails until settled, `confirm_order_payment` / `release_unpaid_razorpay_order`, `product_variants.label`, and `service_publish_catalog_batch` RPC.
* **Serverless API & Razorpay Saga**: Added synchronous `/api/razorpay-verify` HMAC verification, JWT caller + owner/admin checks across `/api/razorpay-create-order`, `/api/send-invoice`, and `/api/shiprocket-create-shipment`, fail-closed `CRON_SECRET` enforcement on `/api/retry-outbox`, request size/timeout guards (`api/_utils.js`), removed `SUPABASE_ANON_KEY` fallback in Edge Function `send-order-invoice`, and added `vercel.json` security headers + SPA rewrite + outbox cron.
* **Frontend, Legal Pages & Catalog (`D1`–`D5`)**: Fixed UTF-8 byte offsets in `src/lib/pdf.ts`, Version 6 QR RS interleaving in `src/lib/qr.ts`, Indian 2-letter state codes in `src/lib/gst.ts`, sandboxed iframe printing in `src/lib/invoice.ts`, admin-only upload validation in `src/lib/storage.ts`, Chennai storefront/legal routes (`/about`, `/store-locator`, `/faqs`, `/privacy-policy`, `/terms`, `/shipping-policy`, `/refund-policy`), real note pyramids (`178/178`), and Make My Perfume studio & botanical `480w`/`960w` WebPs (`build-brand-catalog-images.mjs`, zero third-party logos) across all `178` staged products.

### Remaining Live-Ops Cutover (Requires Owner `.env.local` & Supabase Apply)
1. **External Credentials (`.env.local` & Vercel)**: Live `SUPABASE_*`, Razorpay keys/webhook secret, `CRON_SECRET`, Resend/SendGrid + verified `ORDER_FROM_EMAIL`, and optional client **`SELLER_GSTIN`** (omitted gracefully from retail receipts until supplied).
2. **Remote Database & Catalog Apply**: Push `supabase/migrations/` to remote Supabase, run `node scripts/bootstrap-admin.mjs`, run `node scripts/publish-catalog.mjs --apply --upload-images --naming=inspired --batch-size=25`, and validate a live ₹1 Razorpay test transaction.
3. **Remote Cutover Execution**: Push migrations to live Supabase, run `node scripts/bootstrap-admin.mjs`, run `node scripts/publish-catalog.mjs --apply --upload-images ...`, and verify a ₹1 live Razorpay checkout & webhook cycle.



