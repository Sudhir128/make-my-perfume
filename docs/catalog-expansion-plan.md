# Make My Perfume — Catalog Expansion, Scraping & Rendering Plan

**Date:** 28 November 2026  
**Scope:** Scaling Make My Perfume from the 6-product showcase prototype to the full commercial stock catalog (~180–200+ fragrances across Men, Women, and New/Upcoming lines), including website image scraping, normalization, and frontend rendering stability.

---

## 1. Workbook & Website Reconnaissance (Verified Facts)

### A. Excel Files Added
1. **`STOCK.xlsx`** — Readable, 3 sheets (**198 total rows**):
   * **`MAN` (129 rows)**: `BARCODE` (`MH0188`–`MH0301`), `BRAND`, `FRAGRANCE`, prices for `6ML`, `12ML`, `30ML`, `50ML`, `100ML`, plus `T.NAGAR` and `MYPLORE` stock balances.
     * Data anomalies detected: 15 rows missing barcodes, 1 duplicate `(GIORGIO ARMANI, PROFUMO)`, 1 bundle row (`OFFER STOCK / 6 VERAITY` at `30ML = ₹399`), and 1 negative branch balance (`Azzaro Wanted` `-10` in Mylapore).
   * **`WOMAN` (50 rows)**: `BARCODE` (`MH0302`–`MH0346` + 5 missing barcodes), `BRAND`, `FRAGRANCE`, all 50 priced across `6ML`, `12ML`, `30ML`, `50ML`, `100ML`.
   * **`BARCODE NEED ` (19 rows)**: 4 Women + 15 Men (`MISS DIOR`, `CRYSTAL NOIR`, `FLOWER BOMB`, `TOM FORD BLACK ORCHID`, `LV IMAGINATION`, `HAWAS`, etc.) awaiting barcodes & prices (Row 9 `CR7` has no fragrance name).
   * **Concentration Pricing Signal**: Across sheets, `6ML` & `12ML` cost more per ml than `30ML` (e.g., *Amouage Interlude*: `6ML ₹809`, `12ML ₹1,509` vs. `30ML ₹919`, `50ML ₹1,459`, `100ML ₹2,779`), indicating `6ML`/`12ML` are **Concentrated Perfume Oils / Attars**, while `30ML`/`50ML`/`100ML` are **EDP Sprays**.
2. **`STOCK NEW.xlsx`** — **Encrypted / Password-Protected**:
   * Contains Microsoft Office encryption streams (`EncryptedPackage`, `StrongEncryptionDataSpace`, `EncryptionInfo`). Cannot be parsed until unlocked or saved as an unencrypted `.xlsx` / `.csv`.

### B. Existing Storefront Website Coverage (`makemyperfumestore.com`)
* `https://www.makemyperfumestore.com/sitemap/products.xml` exposes **136 product URLs** (`-50ml`, `-100ml`, `-150ml`), representing **~45 unique Men's/Unisex fragrances** with JSON-LD metadata and `productimages.withfloats.com` image URLs.
* **Coverage Gap**: Roughly **135+ fragrances in `STOCK.xlsx` (including all 50 `WOMAN` items)** do **not** exist on `makemyperfumestore.com`.

---

## 2. Resolved Owner Decisions (`2026-11-28`)

| # | Decision Gate | Approved Choice | Implementation |
|---|---|---|---|
| **D1** | **`STOCK NEW.xlsx`** | **Skipped for launch** | `STOCK.xlsx` (`178` unique items, `880` variants) acts as master catalog. |
| **D2** | **Product Imagery** | **Make My Perfume Studio Photography** | `178` trademark-safe Make My Perfume real-life studio & botanical glass bottle `480w`/`960w` WebPs across `13` scent-world archetypes (`build-brand-catalog-images.mjs` + `fragrance-catalog-profiles.json`), zero third-party retail boxes. |
| **D3** | **Public Naming** | **Option A (`"Inspired by"`)** | Display `"Inspired by <Brand> <Fragrance>"` publicly; Excel typos normalized; barcodes/brand keywords retained for search & admin. |
| **D4** | **Variant Concentration Labels** | **Explicit Oil vs EDP** | `6 ml` & `12 ml` -> **Perfume Oil (Attar)**; `30 ml` / `50 ml` / `100 ml` -> **EDP Spray** (`product_variants.label`). |
| **D5** | **Branch Stock Rules** | **Option A (`preorder`)** | Zero / negative branch balances map to `stock_status = 'preorder'` (Made to Order / Bottled Fresh). |

---

## 3. Phased Implementation Plan

### Phase 1 — Frontend Rendering & Scalability Hardening *(Implemented & Verified 2026-11-28)*
Prepare the React storefront and Admin portal to render 200+ products cleanly, fast, and within Atelier design rules:
1. **Homepage Narrative & Drydown Curation**: Cap [Home.tsx](file:///e:/makemyperfume/make-my-perfume/src/pages/Home.tsx) Stage 3 (`#collection`) and [Drydown.tsx](file:///e:/makemyperfume/make-my-perfume/src/components/Drydown.tsx) to **6 curated/signature scents** via `narrativeShowcase()` and `drydownShowcase()` in [selections.ts](file:///e:/makemyperfume/make-my-perfume/src/data/selections.ts), preserving the `"Six scents, as they stand."` editorial layout regardless of total catalog size.
2. **Collection Progressive Pagination**: Paginate [Collection.tsx](file:///e:/makemyperfume/make-my-perfume/src/pages/Collection.tsx) at **24 products per page** with a `"Show more"` control and automatic page reset on filter, search, or sort changes.
3. **Search Overlay Capping**: Cap live dropdown results in [SearchOverlay.tsx](file:///e:/makemyperfume/make-my-perfume/src/components/SearchOverlay.tsx) to **12 matches** with a `"View all N matching fragrances ->"` link to `/collection?q=...`.
4. **Direct Product Images & Variant Labels**: Attach structured responsive `image` (`src`, `srcSet`, `alt`) directly onto [Product](file:///e:/makemyperfume/make-my-perfume/src/data/catalog.ts) in [catalogue.ts](file:///e:/makemyperfume/make-my-perfume/src/data/catalogue.ts) (auto-pairing `480w` and `960w` entries when available), update [ProductCard.tsx](file:///e:/makemyperfume/make-my-perfume/src/components/ProductCard.tsx) & [Product.tsx](file:///e:/makemyperfume/make-my-perfume/src/pages/Product.tsx), and add optional `Variant.label` formatting.
5. **Admin Portal Pagination**: Add **25-per-page** pagination on the Products table in [Admin.tsx](file:///e:/makemyperfume/make-my-perfume/src/pages/Admin.tsx).

### Phase 2 — Workbook Unification & Database Staging *(Pipeline Built & Staged for `STOCK.xlsx`; `STOCK NEW.xlsx` & `D1`–`D5` Remaining)*
1. Built [stage-stock-catalog.py](file:///e:/makemyperfume/make-my-perfume/scripts/stage-stock-catalog.py) with encrypted-workbook detection (`STOCK NEW.xlsx` cleanly flagged as `encrypted_blocked`), secondary workbook merger (`merge_stock_sheets`), bundle isolation (`OFFER STOCK / 6 VERAITY`), same-sheet deduplication (`MAN r55 duplicate_unbarcoded_skipped`), branch negative-balance guarding, deterministic neutral SKUs (`MMP-<BARCODE>-<SIZE>ML`), decision flags (`--naming`, `--label-oil`, `--stock-mode`), and built-in `--selftest`.
2. Indexed all **46** live `makemyperfumestore.com/sitemap/products.xml` JSON-LD product pages into [makemyperfume-site-index.json](file:///e:/makemyperfume/make-my-perfume/supabase/staging/makemyperfume-site-index.json) (**46/46** image URLs extracted; **1/46** has note pyramid `azzaro-wanted`).
3. Generated draft-only [stock-2026-11-28.staged.json](file:///e:/makemyperfume/make-my-perfume/supabase/staging/stock-2026-11-28.staged.json), [stock-2026-11-28.sql](file:///e:/makemyperfume/make-my-perfume/supabase/staging/stock-2026-11-28.sql), and [stock-reconciliation-report.md](file:///e:/makemyperfume/make-my-perfume/docs/stock-reconciliation-report.md): **179** rows read -> **178** unique draft parents (**128** Men, **50** Women, **1** duplicate skipped, **1** bundle isolated) and **880** inactive variants; **41** matched on `makemyperfumestore.com`, **137** unmatched (**87** Men, **50** Women).
4. **Pending Decision Gates before DB Apply / Phase 3**: Unlock `STOCK NEW.xlsx` (`D1`) and re-run with `--new-stock="STOCK NEW.xlsx" --naming=... --stock-mode=...` once `D2`–`D5` are confirmed.

### Phase 3 — Website Image Scraping, Normalization & Storage *(Approved Option B Full Studio Scraping Complete & Visually Verified 2026-11-28; Upload Pending `.env.local` & `D1`)*
1. Upgraded [scrape-catalog-images.mjs](file:///e:/makemyperfume/make-my-perfume/scripts/scrape-catalog-images.mjs) and [derive-product-images.mjs](file:///e:/makemyperfume/make-my-perfume/scripts/derive-product-images.mjs) with multi-retailer catalog indexing (`21,719` live perfume records across `11` verified luxury fragrance storefronts + direct brand/retailer CDN lookups for exclusive/discontinued editions), clone/tester/candle/spray exclusion, studio border `.trim()`, and centered `86%` framing onto `#FFFFFF` `480x480` & `960x960` `.webp` derivatives.
2. Scraped, normalized, and rendered all **178/178** staged items (`177` fragrances + `1` Atelier 6-variety discovery bundle SVG render = **356** `.webp` files in `scrollcraft/lab/product-images/`, `0` download errors, `0` unmatched items), generated **8** visual QA contact sheets (`scrollcraft/lab/phase3-full-sheet-1.png` .. `-8.png`) and inspected all 8 sheets visually to replace low-res ads/boxes/discovery-sets/body-sprays with standalone bottles.
3. Generated [stock-images-2026-11-28.sql](file:///e:/makemyperfume/make-my-perfume/supabase/staging/stock-images-2026-11-28.sql) (`178` products x `2` sizes = `356` `'unverified'` rows ready for Supabase Storage upload via `derive-product-images.mjs --upload` once `.env.local` is configured and `D1`/`D3`–`D5` are confirmed for Phase 4 publish).

### Phase 4 — Verification & Controlled Publish *(Tooling, Scale Verification & Batch Staging Complete 2026-11-28; Live Cutover Pending `D1`, `D3`–`D5`, & `.env.local`)*
1. Built SQL RPCs (`admin_approve_product_images`, `admin_batch_publish_products`) in [20261128000100_razorpay_payments_and_admin_lockdown.sql](file:///e:/makemyperfume/make-my-perfume/supabase/migrations/20261128000100_razorpay_payments_and_admin_lockdown.sql) alongside Admin batch selection (`Select Page`, `Verify Images`, `Publish Selected`) in [Admin.tsx](file:///e:/makemyperfume/make-my-perfume/src/pages/Admin.tsx).
2. Built [publish-catalog.mjs](file:///e:/makemyperfume/make-my-perfume/scripts/publish-catalog.mjs) supporting dry-run readiness audits, `<= 25`-product SQL batch generation (`supabase/staging/publish-batches/batch-01..08.sql` — `178` eligible, `0` incomplete), and controlled remote publish (`--apply --upload-images`); see [phase4-publish-readiness.md](file:///e:/makemyperfume/make-my-perfume/docs/phase4-publish-readiness.md).
3. Added local staged preview endpoints (`/api/staged-catalog`, `/staged-product-images/*.webp`) in [vite.config.ts](file:///e:/makemyperfume/make-my-perfume/vite.config.ts) and [phase4-catalog-scale.spec.ts](file:///e:/makemyperfume/make-my-perfume/e2e/phase4-catalog-scale.spec.ts) verifying the 178-item catalog and square 480w/960w WebPs across Home, SearchOverlay, Collection (`24/page`), and Admin (`25/page`) with WCAG 2.1 AA compliance.
4. **Pending Remote Cutover Gate**: Create `.env.local` (Supabase URL/keys, `INITIAL_ADMIN_EMAIL`), push migrations in `supabase/migrations/` (including `20261128000200_production_hardening_and_variant_labels.sql`), seed root admin via [bootstrap-admin.mjs](file:///e:/makemyperfume/make-my-perfume/scripts/bootstrap-admin.mjs), and run `node scripts/publish-catalog.mjs --apply --upload-images --naming=inspired --batch-size=25`.
