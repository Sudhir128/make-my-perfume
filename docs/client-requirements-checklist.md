# Make My Perfume — Client Requirements & Production Handover Checklist

**Prepared For:** Make My Perfume (Client / Brand Owner)  
**Purpose:** Information, assets, credentials, and business decisions required from the client before completing remaining integrations and launching to production.

---

## 1. Product Catalog & Inventory Data

### A. How will product data be supplied?
- [x] **Option A — Clean `STOCK.xlsx` Master Approved (`D1`):** Using the verified `178`-product (`880`-variant) master from `STOCK.xlsx`; encrypted `STOCK NEW.xlsx` skipped for launch.

### B. Required details for every product to be published
- **Final Public Product Name (`D3` Locked):** `"Inspired by <Brand> <Fragrance>"` convention with brand/barcode metadata retained in admin & search.
- **Audience & Categories:** `Men`, `Women`, `Unisex`, `Inspired Fragrances`, `Gift Sets & Combos` (`6` variety bundle isolated).
- **Fragrance Concentration (`D4` Locked):** `6 ml` / `12 ml` labeled **Concentrated Perfume Oil / Attar**; `30 ml` / `50 ml` / `100 ml` labeled **Eau de Parfum Spray**.
- **Variants, Pricing & Availability (`D5` Locked):** Pre-populated from `STOCK.xlsx`; `0`/negative branch balances handled as **Made to Order / Preorder** (`preorder`).

### C. Bespoke Perfume Customizer (`/make`) Confirmation
- Confirm final pricing for custom blends (currently provisional: 50 ml @ ₹1,290 | 100 ml @ ₹1,890 | 150 ml @ ₹2,390).
- Confirm whether **Gift Packaging** is active and whether it carries an additional charge.
- Confirm the final list of selectable notes and bottle personalization rules (30-character label limit).

---

## 2. Product & Brand Imagery

### A. How will product images be sourced?
- [x] **Make My Perfume Scent-World Studio Photography (`D2` Locked):** Photorealistic Make My Perfume glass & flacon studio photography paired with authentic botanical props (`480w`/`960w` WebPs across `13` olfactory archetypes + 6-bottle discovery gift box via `build-brand-catalog-images.mjs`), eliminating third-party logo/KYC risk.

### B. Additional Media Assets
- Any updated banners, packaging box photos, or logo variations (two editorial mood photos—*Sunflowers* and *Spray Still Life*—are already approved; video/reels are excluded).

---

## 3. Payments & Checkout Configuration

### A. Payment Method Selection
- [ ] **Option A — Automated Payment Gateway (Recommended):** Connect **Razorpay** or **Cashfree** for instant UPI, Cards, Netbanking, and Wallets with automated payment verification webhooks.
- [ ] **Option B — Manual UPI + COD Only (Soft Launch):** Customers scan your UPI QR code and enter a UTR reference manually; your team verifies receipt in bank statements before dispatching.

### B. Required Payment Credentials & Rules
- **Merchant UPI ID (VPA) & Display Name:** (Currently placeholder `makemyperfume@upi`).
- **Gateway Credentials (if Option A):** Merchant KYC status, `KEY_ID`, `KEY_SECRET`, and Webhook Secret (or dashboard invite for the developer).
- **Cash on Delivery (COD) Policy:** Enabled for all PIN codes or restricted? Any extra COD handling fee?
- **Shipping Charges:** Complimentary shipping on all orders, flat shipping fee (e.g., ₹99), or free shipping above a minimum cart value (e.g., ₹999)?

---

## 4. Business, Legal & GST Tax Invoicing Details

Required for final Tax Invoice compliance (storefront footer, Chennai store locator, and legal/policy pages are already pre-filled and routed):
- **Registered Studio Addresses (Verified Live):**
  - `200/1 Dr. Radhakrishnan Salai, Mylapore, Chennai, Tamil Nadu 600004` (`Mon–Sun 11 AM–9 PM`, Phone: `08048034543`)
  - `Old No. 96, New 74, 17, Gopathy Narayana Rd, T. Nagar, Chennai, Tamil Nadu 600017`
- **Public Contact Email (Pre-filled):** `makemyperfumestore@gmail.com` (`ORDER_FROM_EMAIL` pending Resend DNS verification).
- **Shipping Rule (Temporary Default):** Complimentary `₹0` shipping across India.
- **Pending From Client (Temporary Placeholders in Place):**
  - 15-digit **`SELLER_GSTIN`** (omitted gracefully from receipts until provided; HSN `3303 00 10` ready).
  - Final **`MERCHANT_UPI_ID`** + Razorpay `KEY_ID` / `KEY_SECRET` / `WEBHOOK_SECRET`.
  - Root admin email (`INITIAL_ADMIN_EMAIL`) + Supabase remote project credentials in `.env.local`.

---

## 5. Logistics, Shipping & Customer Alerts

### A. Fulfillment Workflow Preference
- [ ] **Option A — Automated 3PL API (Shiprocket):** Connect Shiprocket API to generate Air Waybills (AWB) and shipping labels directly from `/admin` (requires Shiprocket account & API user credentials).
- [ ] **Option B — Manual Courier Entry (Already Built):** Your team ships orders via Delhivery, Blue Dart, DTDC, India Post, or Shiprocket and enters the AWB number in `/admin`; customers track status directly on `/track`.

### B. Operational Rules & Notifications
- **Pickup Location & SLA:** Dispatch warehouse PIN code and standard delivery estimate (e.g., 3–5 business days).
- **Customer Notifications:**
  - [ ] Email confirmations & PDF invoices only + website tracking (`/track`).
  - [ ] Email + automated WhatsApp/SMS order updates (requires Interakt, Gupshup, Wati, or Twilio account).

---

## 6. Domain, Hosting & Admin Ownership

- **Primary Domain & DNS Access:** Exact production domain (e.g., `makemyperfume.in` or `makemyperfumestore.com`) and registrar access to configure hosting DNS and email authentication records (SPF, DKIM, DMARC).
- **Transactional Email Provider:** Resend (recommended) or SendGrid account / API key.
- **Hosting & Database Access:** Vercel (or Netlify) team access and confirmation of Supabase project ownership.
- **Root Admin Email:** The primary owner email address to register and lock initial root ownership of the `/admin` portal.
