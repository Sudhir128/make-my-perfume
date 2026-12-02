-- ==============================================================================
-- MAKE MY PERFUME — COMPLETE DATABASE PROVISIONING SCRIPT
-- Run this entire script in Supabase Dashboard -> SQL Editor -> Run
-- ==============================================================================

-- ── Migration: 20261110061340_catalogue_schema.sql ───────────────────────────────────
-- Make My Perfume: catalogue schema (additive).
--
-- Parent products, size variants, categories, scent families, images,
-- inventory and import tracking. Nothing here modifies or deletes existing
-- data: if any of these tables already exists, the migration stops before
-- changing anything, so an existing catalogue can be reviewed and reused
-- instead of being shadowed (see supabase/preflight.sql).
--
-- Row Level Security and grants are in the next migration; the tables are
-- not exposed until that one has run.

do $$
declare
  existing text;
begin
  select string_agg(table_name, ', ' order by table_name)
    into existing
  from information_schema.tables
  where table_schema = 'public'
    and table_name in (
      'categories', 'scent_families', 'products', 'product_variants',
      'product_categories', 'product_scent_families', 'product_images',
      'inventory', 'product_import_batches', 'product_import_rows'
    );
  if existing is not null then
    raise exception
      'Catalogue tables already exist in schema public: %. Nothing was changed. Review them with supabase/preflight.sql and reuse or rename before applying this migration.',
      existing;
  end if;
end
$$;

create function public.catalogue_set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end
$$;

-- ── Categories (shopping categories and landing pages) ───────────────
-- kind 'all'      : every published product (/collection)
-- kind 'audience' : filter_value men | women | unisex  (?audience=)
-- kind 'type'     : filter_value inspired | bundle      (?type=)
-- kind 'landing'  : a page, not a product list (landing_path, e.g. /make)
create table public.categories (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  name text not null check (length(btrim(name)) > 0),
  description text,
  kind text not null check (kind in ('all', 'audience', 'type', 'landing')),
  filter_value text,
  landing_path text,
  -- Shown in public navigation even with no published products.
  is_landing boolean not null default false,
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint categories_filter_ck check ((kind in ('audience', 'type')) = (filter_value is not null)),
  constraint categories_audience_ck check (kind <> 'audience' or filter_value in ('men', 'women', 'unisex')),
  constraint categories_type_ck check (kind <> 'type' or filter_value in ('inspired', 'bundle')),
  constraint categories_landing_ck check ((kind = 'landing') = (landing_path is not null)),
  constraint categories_landing_path_ck check (landing_path is null or landing_path like '/%')
);

-- ── Scent families: discovery filters, not top-level categories ──────
create table public.scent_families (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  name text not null unique check (length(btrim(name)) > 0),
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

-- ── Products (one row per fragrance) ─────────────────────────────────
-- title and slug stay empty until a human reviews the public name, so an
-- imported draft never carries a public name by accident. source_* keep
-- the original listing for traceability and are never shown publicly.
create table public.products (
  id uuid primary key default gen_random_uuid(),
  product_key text not null unique check (length(btrim(product_key)) > 0),
  slug text unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  title text check (title is null or length(btrim(title)) > 0),
  source_title text,
  source_url text,
  description text,
  product_type text not null default 'fragrance' check (product_type in ('fragrance', 'bundle', 'personalized', 'accessory')),
  status text not null default 'draft' check (status in ('draft', 'in_review', 'published', 'archived')),
  is_featured boolean not null default false,
  approved_at timestamptz,
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint products_published_ck check (
    status <> 'published'
    or (title is not null and slug is not null and approved_at is not null and published_at is not null)
  )
);

create index products_published_idx on public.products (published_at desc) where status = 'published';

-- ── Variants (one row per bottle size, each with its own SKU and price) ──
-- A price of zero or less cannot be stored. A compare-at price can only be
-- stored once it has been approved, so an unverified "was" price can never
-- reach the storefront.
create table public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products (id) on delete restrict,
  sku text not null unique check (sku ~ '^[A-Z0-9]+(-[A-Z0-9]+)*$'),
  size_ml integer not null check (size_ml > 0 and size_ml <= 1000),
  price_inr numeric(10, 2) not null check (price_inr > 0),
  compare_at_inr numeric(10, 2),
  compare_at_approved_at timestamptz,
  sale_starts_at timestamptz,
  sale_ends_at timestamptz,
  is_active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (product_id, size_ml),
  constraint variants_compare_at_ck check (compare_at_inr is null or compare_at_inr > price_inr),
  constraint variants_compare_at_approved_ck check (compare_at_inr is null or compare_at_approved_at is not null),
  constraint variants_sale_window_ck check (sale_starts_at is null or sale_ends_at is null or sale_ends_at > sale_starts_at)
);

create index product_variants_product_idx on public.product_variants (product_id);

-- ── Links ────────────────────────────────────────────────────────────
create table public.product_categories (
  product_id uuid not null references public.products (id) on delete cascade,
  category_id uuid not null references public.categories (id) on delete restrict,
  primary key (product_id, category_id)
);
create index product_categories_category_idx on public.product_categories (category_id);

-- A product may carry several families. A row exists only once the notes
-- have been verified; no row means the family is still pending.
create table public.product_scent_families (
  product_id uuid not null references public.products (id) on delete cascade,
  family_id uuid not null references public.scent_families (id) on delete restrict,
  primary key (product_id, family_id)
);
create index product_scent_families_family_idx on public.product_scent_families (family_id);

-- ── Images ───────────────────────────────────────────────────────────
-- Only verified images are ever shown. Nothing is verified by default.
create table public.product_images (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products (id) on delete cascade,
  storage_path text,
  url text,
  alt_text text,
  sort_order integer not null default 0,
  verification_status text not null default 'unverified' check (verification_status in ('unverified', 'verified', 'rejected')),
  source text,
  created_at timestamptz not null default now(),
  constraint product_images_location_ck check (storage_path is not null or url is not null),
  unique (product_id, sort_order)
);

-- ── Inventory ────────────────────────────────────────────────────────
-- Unknown until the business says otherwise: no invented stock.
create table public.inventory (
  variant_id uuid primary key references public.product_variants (id) on delete cascade,
  quantity integer check (quantity is null or quantity >= 0),
  availability text not null default 'unknown' check (availability in ('unknown', 'in_stock', 'low_stock', 'out_of_stock', 'preorder')),
  updated_at timestamptz not null default now()
);

-- ── Import tracking ──────────────────────────────────────────────────
create table public.product_import_batches (
  id uuid primary key default gen_random_uuid(),
  source_file text not null,
  source_sha256 text unique,
  source_label text,
  status text not null default 'staged' check (status in ('staged', 'reviewed', 'applied', 'failed')),
  row_count integer not null default 0 check (row_count >= 0),
  notes text,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);

create table public.product_import_rows (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references public.product_import_batches (id) on delete cascade,
  source_sheet text not null,
  source_row integer not null check (source_row > 0),
  source_url text,
  original jsonb not null,
  normalized jsonb,
  validation_errors jsonb not null default '[]'::jsonb check (jsonb_typeof(validation_errors) = 'array'),
  review_status text not null default 'pending' check (review_status in ('pending', 'flagged', 'rejected', 'approved')),
  product_id uuid references public.products (id) on delete set null,
  variant_id uuid references public.product_variants (id) on delete set null,
  imported_at timestamptz not null default now(),
  unique (batch_id, source_sheet, source_row)
);
create index product_import_rows_status_idx on public.product_import_rows (batch_id, review_status);

-- ── Triggers ─────────────────────────────────────────────────────────
create trigger categories_updated_at before update on public.categories
  for each row execute function public.catalogue_set_updated_at();
create trigger products_updated_at before update on public.products
  for each row execute function public.catalogue_set_updated_at();
create trigger product_variants_updated_at before update on public.product_variants
  for each row execute function public.catalogue_set_updated_at();
create trigger inventory_updated_at before update on public.inventory
  for each row execute function public.catalogue_set_updated_at();

-- A product cannot be published before it has an active, priced variant.
create function public.catalogue_require_active_variant()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status = 'published' and not exists (
    select 1 from public.product_variants v where v.product_id = new.id and v.is_active
  ) then
    raise exception 'Product % cannot be published without an active variant', new.product_key;
  end if;
  return new;
end
$$;

create trigger products_require_active_variant before insert or update of status on public.products
  for each row execute function public.catalogue_require_active_variant();



-- ── Migration: 20261110061345_catalogue_rls_and_views.sql ───────────────────────────────────
-- Make My Perfume: catalogue security and storefront views.
--
-- Public visitors (anon and signed-in users alike) may only READ approved,
-- published catalogue rows. Nobody can write through the API: there are no
-- insert/update/delete policies or grants. Catalogue management happens with
-- the service role (which bypasses RLS) or the Supabase SQL editor, never
-- from the browser. Draft products, source titles and URLs, import logs and
-- stock quantities are not readable by the public.

alter table public.categories enable row level security;
alter table public.scent_families enable row level security;
alter table public.products enable row level security;
alter table public.product_variants enable row level security;
alter table public.product_categories enable row level security;
alter table public.product_scent_families enable row level security;
alter table public.product_images enable row level security;
alter table public.inventory enable row level security;
alter table public.product_import_batches enable row level security;
alter table public.product_import_rows enable row level security;

-- Supabase grants new public tables to the API roles by default. Start from
-- nothing, then grant only the reads the storefront needs.
revoke all on
  public.categories, public.scent_families, public.products, public.product_variants,
  public.product_categories, public.product_scent_families, public.product_images,
  public.inventory, public.product_import_batches, public.product_import_rows
from anon, authenticated;

grant select on public.categories, public.scent_families, public.product_categories,
  public.product_scent_families, public.product_images to anon, authenticated;

-- Column grants keep source titles/URLs, internal keys and timestamps private.
grant select (id, slug, title, description, product_type, is_featured, status, approved_at, published_at)
  on public.products to anon, authenticated;
grant select (id, product_id, sku, size_ml, price_inr, compare_at_inr, sale_starts_at, sale_ends_at, is_active)
  on public.product_variants to anon, authenticated;
grant select (variant_id, availability) on public.inventory to anon, authenticated;
-- product_import_batches / product_import_rows: no grants, no policies.

-- ── Read policies ────────────────────────────────────────────────────
-- Child tables ask "can the caller see the parent product?", which applies
-- the products policy itself, so one rule defines what "published" means.
create policy "public reads active categories" on public.categories
  for select to anon, authenticated using (is_active);

create policy "public reads scent families" on public.scent_families
  for select to anon, authenticated using (true);

create policy "public reads published products" on public.products
  for select to anon, authenticated
  using (status = 'published' and approved_at is not null and published_at <= now());

create policy "public reads active variants of published products" on public.product_variants
  for select to anon, authenticated
  using (is_active and exists (select 1 from public.products p where p.id = product_id));

create policy "public reads categories of published products" on public.product_categories
  for select to anon, authenticated
  using (exists (select 1 from public.products p where p.id = product_id));

create policy "public reads families of published products" on public.product_scent_families
  for select to anon, authenticated
  using (exists (select 1 from public.products p where p.id = product_id));

create policy "public reads verified images of published products" on public.product_images
  for select to anon, authenticated
  using (verification_status = 'verified' and exists (select 1 from public.products p where p.id = product_id));

create policy "public reads availability of visible variants" on public.inventory
  for select to anon, authenticated
  using (exists (select 1 from public.product_variants v where v.id = variant_id));

-- ── Storefront views ─────────────────────────────────────────────────
-- security_invoker: the views run with the caller's rights, so the policies
-- above always apply and a view can never widen access.

-- Navigation: a category shows once it has published products, or if it is
-- an approved landing page.
create view public.v_public_categories with (security_invoker = true) as
select
  c.id, c.slug, c.name, c.description, c.kind, c.filter_value, c.landing_path, c.sort_order,
  (select count(*) from public.product_categories pc where pc.category_id = c.id) as product_count
from public.categories c
where c.is_active
  and (c.is_landing or exists (select 1 from public.product_categories pc where pc.category_id = c.id));

-- One row per published product that has at least one active variant.
-- "Latest Arrivals" is this view ordered by published_at.
create view public.v_storefront_products with (security_invoker = true) as
select
  p.id, p.slug, p.title, p.description, p.product_type, p.is_featured, p.published_at,
  min(v.price_inr) as from_price_inr,
  array_agg(v.size_ml order by v.size_ml) as sizes_ml
from public.products p
join public.product_variants v on v.product_id = p.id
group by p.id;

-- "On Sale": a variant qualifies only with an approved compare-at price above
-- its selling price, inside its sale window when one is set.
create view public.v_active_sales with (security_invoker = true) as
select
  v.id as variant_id, v.product_id, v.sku, v.size_ml, v.price_inr, v.compare_at_inr,
  round((1 - v.price_inr / v.compare_at_inr) * 100)::integer as discount_pct,
  v.sale_starts_at, v.sale_ends_at
from public.product_variants v
where v.compare_at_inr is not null
  and v.compare_at_inr > v.price_inr
  and (v.sale_starts_at is null or v.sale_starts_at <= now())
  and (v.sale_ends_at is null or v.sale_ends_at > now());

revoke all on public.v_public_categories, public.v_storefront_products, public.v_active_sales from anon, authenticated;
grant select on public.v_public_categories, public.v_storefront_products, public.v_active_sales to anon, authenticated;



-- ── Migration: 20261110061349_catalogue_seed_taxonomy.sql ───────────────────────────────────
-- Make My Perfume: the structural taxonomy only. No products, prices, images
-- or stock are seeded here. Safe to re-run.

insert into public.categories (slug, name, description, kind, filter_value, landing_path, is_landing, sort_order) values
  ('shop-all',              'Shop All Perfumes',     null, 'all',      null,       null,    true,  10),
  ('mens-perfumes',         'Men''s Perfumes',       null, 'audience', 'men',      null,    false, 20),
  ('womens-perfumes',       'Women''s Perfumes',     null, 'audience', 'women',    null,    false, 30),
  ('unisex-perfumes',       'Unisex Perfumes',       null, 'audience', 'unisex',   null,    false, 40),
  ('inspired-fragrances',   'Inspired Fragrances',   null, 'type',     'inspired', null,    false, 50),
  ('personalized-perfumes', 'Personalized Perfumes', null, 'landing',  null,       '/make', true,  60),
  ('gift-sets-combos',      'Gift Sets & Combos',    null, 'type',     'bundle',   null,    false, 70)
on conflict (slug) do nothing;

insert into public.scent_families (slug, name, sort_order) values
  ('fresh',   'Fresh',   10),
  ('warm',    'Warm',    20),
  ('woody',   'Woody',   30),
  ('aquatic', 'Aquatic', 40),
  ('sweet',   'Sweet',   50),
  ('floral',  'Floral',  60)
on conflict (slug) do nothing;



-- ── Migration: 20261110071341_catalogue_import_row_indexes.sql ───────────────────────────────────



-- ── Migration: 20261112000100_ecommerce_admin_orders.sql ───────────────────────────────────
-- Make My Perfume: E-Commerce Full-Stack Schema (Admin Portal, Fragrance Types CRUD,
-- Merchandising Carousels, Orders (COD & UPI), Invoices, Email Outbox & Activity Log)
-- Additive and idempotent. Preserves all Phase A catalogue tables and RLS protections.

create or replace function public.current_jwt_claims()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  raw text;
begin
  raw := nullif(current_setting('request.jwt.claims', true), '');
  if raw is null then
    return '{}'::jsonb;
  end if;
  return raw::jsonb;
exception when others then
  return '{}'::jsonb;
end
$$;

-- ── 1. Extend categories & add fragrance_types CRUD table ─────────────────
alter table public.categories drop constraint if exists categories_type_ck;
alter table public.categories
  add constraint categories_type_ck
  check (kind <> 'type' or (filter_value is not null and filter_value ~ '^[a-z0-9]+(-[a-z0-9]+)*$'));

update public.categories
set name = 'Gifting & Combos'
where slug = 'gift-sets-combos' and name = 'Gift Sets & Combos';

create table if not exists public.fragrance_types (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  name text not null unique check (length(btrim(name)) > 0),
  description text,
  category_slug text references public.categories (slug) on update cascade on delete set null,
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

drop trigger if exists fragrance_types_updated_at on public.fragrance_types;
create trigger fragrance_types_updated_at before update on public.fragrance_types
  for each row execute function public.catalogue_set_updated_at();

insert into public.fragrance_types (slug, name, description, category_slug, is_active, sort_order) values
  ('eau-de-parfum',       'Eau de Parfum',       'Concentrated daily signature compositions.',        'shop-all',            true, 10),
  ('extrait-de-parfum',   'Extrait de Parfum',   'Richly layered evening extrait concentrations.',  'shop-all',            true, 20),
  ('eau-de-toilette',     'Eau de Toilette',     'Crisp, airy compositions for daylight wear.',     'shop-all',            true, 30),
  ('inspired-fragrance',  'Inspired Fragrance',  'House interpretations inspired by classic profiles.', 'inspired-fragrances', true, 40),
  ('gift-set-combo',      'Gift Set & Combo',    'Curated discovery sets and multi-bottle pairings.', 'gift-sets-combos',   true, 50)
on conflict (slug) do nothing;

alter table public.fragrance_types enable row level security;
revoke all on public.fragrance_types from anon, authenticated;
grant select on public.fragrance_types to anon, authenticated;

drop policy if exists "public reads active fragrance types" on public.fragrance_types;
create policy "public reads active fragrance types" on public.fragrance_types
  for select to anon, authenticated using (is_active);

-- ── 2. Extend products with merchandising, availability & fragrance metadata ─
alter table public.products
  add column if not exists tagline text not null default '',
  add column if not exists notes jsonb not null default '{"top":[],"heart":[],"base":[]}'::jsonb,
  add column if not exists fragrance_type_id uuid references public.fragrance_types (id) on delete set null,
  add column if not exists is_trending boolean not null default false,
  add column if not exists is_signature boolean not null default false,
  add column if not exists is_best_seller boolean not null default false,
  add column if not exists popularity_score integer not null default 0,
  add column if not exists availability text not null default 'in_stock';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'products_popularity_score_ck'
  ) then
    alter table public.products add constraint products_popularity_score_ck check (popularity_score >= 0);
  end if;
  if not exists (
    select 1 from pg_constraint where conname = 'products_availability_ck'
  ) then
    alter table public.products add constraint products_availability_ck
      check (availability in ('in_stock', 'low_stock', 'out_of_stock', 'preorder'));
  end if;
end
$$;

grant select (tagline, notes, fragrance_type_id, is_trending, is_signature, is_best_seller, popularity_score, availability)
  on public.products to anon, authenticated;

-- ── 3. Admin allowlist & role verifier ─────────────────────────────────────
create table if not exists public.admin_users (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique,
  email text not null unique,
  role text not null default 'admin' check (role in ('owner', 'admin')),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Link to auth.users only when Supabase auth schema is present (keeps local PGlite tests portable).
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'auth')
     and exists (select 1 from information_schema.tables where table_schema = 'auth' and table_name = 'users')
     and not exists (select 1 from pg_constraint where conname = 'admin_users_user_id_fkey') then
    alter table public.admin_users
      add constraint admin_users_user_id_fkey foreign key (user_id) references auth.users (id) on delete set null;
  end if;
end
$$;

drop trigger if exists admin_users_updated_at on public.admin_users;
create trigger admin_users_updated_at before update on public.admin_users
  for each row execute function public.catalogue_set_updated_at();

alter table public.admin_users enable row level security;
revoke all on public.admin_users from anon, authenticated;

create or replace function public.is_admin()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  claims jsonb;
  v_uid uuid;
  v_email text;
begin
  if current_user = 'service_role' then
    return true;
  end if;
  claims := public.current_jwt_claims();
  begin
    v_uid := nullif(claims ->> 'sub', '')::uuid;
  exception when others then
    v_uid := null;
  end;
  v_email := lower(nullif(claims ->> 'email', ''));
  if v_uid is null and v_email is null then
    return false;
  end if;
  return exists (
    select 1
    from public.admin_users a
    where a.is_active
      and ((v_uid is not null and a.user_id = v_uid) or (v_email is not null and lower(a.email) = v_email))
  );
end
$$;

-- Admin RLS policies on taxonomy tables (keep non-admin authenticated denied!)
drop policy if exists "admins manage categories" on public.categories;
create policy "admins manage categories" on public.categories
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "admins manage fragrance types" on public.fragrance_types;
create policy "admins manage fragrance types" on public.fragrance_types
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "admins manage scent families" on public.scent_families;
create policy "admins manage scent families" on public.scent_families
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ── 4. Orders, Order Items, Email Outbox & Activity Log ────────────────────
create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  order_number text not null unique,
  invoice_number text not null unique,
  customer_name text not null check (length(btrim(customer_name)) >= 2),
  customer_email text not null check (customer_email ~* '^\S+@\S+\.\S+$'),
  customer_phone text not null check (length(btrim(customer_phone)) >= 10),
  shipping_address text not null check (length(btrim(shipping_address)) >= 5),
  city text not null check (length(btrim(city)) >= 2),
  state text not null check (length(btrim(state)) >= 2),
  pincode text not null check (pincode ~ '^[1-9][0-9]{5}$'),
  payment_method text not null check (payment_method in ('cod', 'upi')),
  payment_status text not null default 'pending'
    check (payment_status in ('pending', 'awaiting_verification', 'paid', 'failed', 'refunded')),
  upi_reference text,
  order_status text not null default 'placed'
    check (order_status in ('placed', 'confirmed', 'packed', 'shipped', 'delivered', 'cancelled')),
  subtotal_inr numeric(10, 2) not null check (subtotal_inr > 0),
  shipping_inr numeric(10, 2) not null default 0 check (shipping_inr >= 0),
  total_inr numeric(10, 2) not null check (total_inr > 0),
  invoice_html text,
  email_status text not null default 'pending'
    check (email_status in ('pending', 'sent', 'failed', 'queued_no_provider')),
  email_error text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint orders_upi_ref_ck check (payment_method <> 'upi' or (upi_reference is not null and length(btrim(upi_reference)) >= 6))
);

create index if not exists orders_created_idx on public.orders (created_at desc);

drop trigger if exists orders_updated_at on public.orders;
create trigger orders_updated_at before update on public.orders
  for each row execute function public.catalogue_set_updated_at();

create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete cascade,
  product_id uuid references public.products (id) on delete set null,
  variant_sku text,
  product_slug text not null,
  product_name text not null,
  collection text,
  size_ml integer not null check (size_ml > 0),
  unit_price_inr numeric(10, 2) not null check (unit_price_inr > 0),
  quantity integer not null check (quantity > 0 and quantity <= 20),
  line_total_inr numeric(10, 2) not null check (line_total_inr > 0)
);

create index if not exists order_items_order_idx on public.order_items (order_id);

create table if not exists public.email_outbox (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete cascade,
  recipient_email text not null,
  subject text not null,
  invoice_html text not null,
  provider text,
  status text not null default 'pending' check (status in ('pending', 'sent', 'failed', 'queued_no_provider')),
  provider_message_id text,
  error_message text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);

create index if not exists email_outbox_order_idx on public.email_outbox (order_id);

create table if not exists public.activity_logs (
  id uuid primary key default gen_random_uuid(),
  actor_type text not null check (actor_type in ('customer', 'admin', 'system')),
  actor_email text,
  action text not null check (length(btrim(action)) > 0),
  entity_type text not null check (length(btrim(entity_type)) > 0),
  entity_id text,
  summary text not null check (length(btrim(summary)) > 0),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists activity_logs_created_idx on public.activity_logs (created_at desc);
create index if not exists activity_logs_actor_idx on public.activity_logs (actor_type, created_at desc);

alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.email_outbox enable row level security;
alter table public.activity_logs enable row level security;

revoke all on public.orders, public.order_items, public.email_outbox, public.activity_logs from anon, authenticated;

-- ── 5. Public RPC: log_site_activity & place_order ─────────────────────────
create or replace function public.log_site_activity(
  p_action text,
  p_entity_type text,
  p_entity_id text default null,
  p_summary text default '',
  p_metadata jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text;
begin
  if p_action not in ('catalogue.searched', 'product.viewed', 'bag.item_added', 'checkout.started', 'page.visited') then
    return;
  end if;
  v_email := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    left(btrim(p_action), 64),
    left(btrim(coalesce(p_entity_type, 'site')), 64),
    left(btrim(coalesce(p_entity_id, '')), 120),
    left(btrim(coalesce(nullif(p_summary, ''), p_action)), 240),
    coalesce(p_metadata, '{}'::jsonb)
  );
end
$$;

grant execute on function public.log_site_activity(text, text, text, text, jsonb) to anon, authenticated;

create or replace function public.build_invoice_html(
  p_order_number text,
  p_invoice_number text,
  p_created_at timestamptz,
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_address text,
  p_city text,
  p_state text,
  p_pincode text,
  p_payment_method text,
  p_payment_status text,
  p_upi_reference text,
  p_items jsonb,
  p_subtotal numeric,
  p_shipping numeric,
  p_total numeric
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rows text := '';
  v_item jsonb;
  v_pay_label text;
begin
  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_rows := v_rows || format(
      '<tr><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;">%s (%s ml)</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:center;">%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td></tr>',
      replace(replace(coalesce(v_item ->> 'product_name', ''), '<', '&lt;'), '>', '&gt;'),
      coalesce((v_item ->> 'size_ml'), '50'),
      coalesce((v_item ->> 'quantity'), '1'),
      to_char(coalesce((v_item ->> 'unit_price_inr')::numeric, 0), 'FM9,99,990'),
      to_char(coalesce((v_item ->> 'line_total_inr')::numeric, 0), 'FM9,99,990')
    );
  end loop;

  v_pay_label := case when p_payment_method = 'upi'
    then 'UPI (' || coalesce(p_upi_reference, 'UTR Pending') || ')'
    else 'Cash on Delivery (COD)'
  end;

  return format(
    '<!doctype html><html><body style="margin:0;padding:24px;background:#F1EDE6;color:#1A1612;font-family:Georgia,serif;">'
    || '<div style="max-width:640px;margin:0 auto;background:#FAF8F4;border:1px solid #D6CEC1;border-radius:16px;overflow:hidden;">'
    || '<div style="background:#14110E;color:#F2E8D5;padding:24px 28px;">'
    || '<p style="margin:0;font-size:11px;letter-spacing:0.2em;text-transform:uppercase;color:#D5A35D;">Make My Perfume &middot; Official Order Invoice</p>'
    || '<h1 style="margin:8px 0 0;font-size:26px;font-weight:500;">Thank you for your order, %s</h1>'
    || '</div>'
    || '<div style="padding:24px 28px;font-family:Arial,sans-serif;font-size:14px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;"><strong>Order Number:</strong> %s &nbsp;|&nbsp; <strong>Invoice:</strong> %s<br/>'
    || '<strong>Date:</strong> %s &nbsp;|&nbsp; <strong>Payment:</strong> %s (%s)</p>'
    || '<p style="margin:0 0 20px;padding:12px 14px;background:#F1EDE6;border-radius:8px;"><strong>Shipping To:</strong><br/>%s<br/>%s, %s &ndash; %s<br/>Phone: %s &middot; Email: %s</p>'
    || '<table style="width:100%%;border-collapse:collapse;margin-bottom:20px;">'
    || '<thead><tr style="border-bottom:2px solid #1A1612;text-align:left;font-size:12px;text-transform:uppercase;letter-spacing:0.08em;">'
    || '<th style="padding:8px;">Fragrance</th><th style="padding:8px;text-align:center;">Qty</th><th style="padding:8px;text-align:right;">Price</th><th style="padding:8px;text-align:right;">Total</th>'
    || '</tr></thead><tbody>%s</tbody></table>'
    || '<div style="text-align:right;font-size:15px;">'
    || '<div>Subtotal: <strong>&#8377;%s</strong></div>'
    || '<div>Shipping: <strong>%s</strong></div>'
    || '<div style="margin-top:6px;font-size:18px;color:#7A5A22;">Grand Total: <strong>&#8377;%s</strong></div>'
    || '</div>'
    || '<p style="margin:24px 0 0;font-size:12px;color:#5E554B;">Questions? Reply to hello@makemyperfume.in &middot; Make My Perfume</p>'
    || '</div></div></body></html>',
    replace(replace(p_customer_name, '<', '&lt;'), '>', '&gt;'),
    p_order_number,
    p_invoice_number,
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    replace(replace(v_pay_label, '<', '&lt;'), '>', '&gt;'),
    replace(p_payment_status, '_', ' '),
    replace(replace(p_address, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_city, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_state, '<', '&lt;'), '>', '&gt;'),
    p_pincode,
    replace(replace(p_customer_phone, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_customer_email, '<', '&lt;'), '>', '&gt;'),
    v_rows,
    to_char(p_subtotal, 'FM9,99,990'),
    case when p_shipping = 0 then 'Complimentary' else '&#8377;' || to_char(p_shipping, 'FM9,99,990') end,
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

create or replace function public.place_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := btrim(coalesce(p_payload ->> 'customerName', ''));
  v_email text := btrim(coalesce(p_payload ->> 'customerEmail', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'customerPhone', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_items_in jsonb := coalesce(p_payload -> 'items', '[]'::jsonb);
  v_item jsonb;
  v_resolved_items jsonb := '[]'::jsonb;
  v_product_id uuid;
  v_variant_id uuid;
  v_variant_sku text;
  v_size_ml integer;
  v_qty integer;
  v_unit_price numeric(10, 2);
  v_line_total numeric(10, 2);
  v_subtotal numeric(10, 2) := 0;
  v_shipping numeric(10, 2) := 0;
  v_total numeric(10, 2);
  v_order_id uuid;
  v_outbox_id uuid;
  v_order_num text;
  v_inv_num text;
  v_payment_status text;
  v_now timestamptz := now();
  v_invoice_html text;
  v_item_slug text;
  v_item_name text;
  v_item_collection text;
  v_avail text;
begin
  if length(v_name) < 2 then raise exception 'Full name is required'; end if;
  if v_email !~* '^\S+@\S+\.\S+$' then raise exception 'Valid email address is required for invoice delivery'; end if;
  if length(regexp_replace(v_phone, '[^0-9]', '', 'g')) < 10 then raise exception 'Valid 10-digit mobile number is required'; end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then raise exception 'Complete shipping address is required'; end if;
  if v_pincode !~ '^[1-9][0-9]{5}$' then raise exception 'Valid 6-digit PIN code is required'; end if;
  if v_payment_method not in ('cod', 'upi') then raise exception 'Select COD or UPI payment method'; end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid UPI transaction reference / UTR number';
  end if;
  if jsonb_typeof(v_items_in) <> 'array' or jsonb_array_length(v_items_in) = 0 then
    raise exception 'Order must contain at least one fragrance';
  end if;

  for v_item in select * from jsonb_array_elements(v_items_in)
  loop
    v_item_slug := btrim(coalesce(v_item ->> 'slug', ''));
    v_item_name := btrim(coalesce(v_item ->> 'name', ''));
    v_item_collection := btrim(coalesce(v_item ->> 'collection', ''));
    v_size_ml := greatest(1, coalesce((v_item ->> 'sizeMl')::integer, 50));
    v_qty := greatest(1, least(20, coalesce((v_item ->> 'qty')::integer, 1)));
    v_unit_price := coalesce((v_item ->> 'unitPrice')::numeric, 0);
    v_product_id := null;
    v_variant_id := null;
    v_variant_sku := nullif(btrim(coalesce(v_item ->> 'sku', '')), '');

    -- Look up published DB product & active variant to lock authoritative price & check stock.
    select p.id, v.id, v.sku, v.price_inr, p.title, p.availability
      into v_product_id, v_variant_id, v_variant_sku, v_unit_price, v_item_name, v_avail
    from public.products p
    join public.product_variants v on v.product_id = p.id
    where p.status = 'published'
      and v.is_active
      and (
        (v_variant_sku is not null and v.sku = v_variant_sku)
        or (p.slug = v_item_slug and v.size_ml = v_size_ml)
      )
    limit 1;

    if v_product_id is not null then
      if v_avail = 'out_of_stock' then
        raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
      end if;
      -- Decrement inventory if tracked
      update public.inventory
      set quantity = case when quantity is not null then greatest(0, quantity - v_qty) else null end,
          availability = case
            when quantity is not null and greatest(0, quantity - v_qty) = 0 then 'out_of_stock'
            when quantity is not null and greatest(0, quantity - v_qty) <= 5 then 'low_stock'
            else availability
          end
      where variant_id = v_variant_id;

      update public.products
      set popularity_score = popularity_score + v_qty
      where id = v_product_id;
    else
      if v_unit_price <= 0 or length(v_item_name) = 0 or length(v_item_slug) = 0 then
        raise exception 'Invalid line item: %', coalesce(nullif(v_item_name, ''), 'unknown');
      end if;
    end if;

    v_line_total := v_unit_price * v_qty;
    v_subtotal := v_subtotal + v_line_total;

    v_resolved_items := v_resolved_items || jsonb_build_object(
      'product_id', v_product_id,
      'variant_sku', v_variant_sku,
      'product_slug', v_item_slug,
      'product_name', v_item_name,
      'collection', v_item_collection,
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', v_qty,
      'line_total_inr', v_line_total
    );
  end loop;

  v_total := v_subtotal + v_shipping;
  v_order_num := 'MMP-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_payment_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_invoice_html(
    v_order_num, v_inv_num, v_now, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref,
    v_resolved_items, v_subtotal, v_shipping, v_total
  );

  insert into public.orders (
    order_number, invoice_number, customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, created_at
  ) values (
    v_order_num, v_inv_num, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref, 'placed',
    v_subtotal, v_shipping, v_total, v_invoice_html, 'pending', v_now
  )
  returning id into v_order_id;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  )
  select
    v_order_id,
    nullif(x ->> 'product_id', '')::uuid,
    nullif(x ->> 'variant_sku', ''),
    x ->> 'product_slug',
    x ->> 'product_name',
    nullif(x ->> 'collection', ''),
    (x ->> 'size_ml')::integer,
    (x ->> 'unit_price_inr')::numeric,
    (x ->> 'quantity')::integer,
    (x ->> 'line_total_inr')::numeric
  from jsonb_array_elements(v_resolved_items) as x;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Order Confirmed (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'order.placed',
    'order',
    v_order_id::text,
    'Order ' || v_order_num || ' placed via ' || upper(v_payment_method) || ' for ₹' || to_char(v_total, 'FM9,99,990'),
    jsonb_build_object(
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'payment_method', v_payment_method,
      'upi_reference', v_upi_ref,
      'total_inr', v_total,
      'item_count', jsonb_array_length(v_resolved_items)
    )
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_payment_status,
    'order_status', 'placed',
    'subtotal_inr', v_subtotal,
    'shipping_inr', v_shipping,
    'total_inr', v_total,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', v_resolved_items
  );
end
$$;

grant execute on function public.place_order(jsonb) to anon, authenticated;

-- Safe status updater callable only with matching order_id + outbox_id (never leaks data)
create or replace function public.mark_order_email_status(
  p_order_id uuid,
  p_outbox_id uuid,
  p_status text,
  p_provider text default null,
  p_message_id text default null,
  p_error text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text;
  v_order_num text;
begin
  if p_status not in ('sent', 'failed', 'queued_no_provider') then
    raise exception 'Invalid email status';
  end if;
  update public.email_outbox
  set status = p_status,
      provider = coalesce(p_provider, provider),
      provider_message_id = coalesce(p_message_id, provider_message_id),
      error_message = p_error,
      sent_at = case when p_status = 'sent' then now() else sent_at end
  where id = p_outbox_id and order_id = p_order_id
  returning recipient_email into v_email;

  if v_email is null then
    return;
  end if;

  update public.orders
  set email_status = p_status,
      email_error = p_error
  where id = p_order_id
  returning order_number into v_order_num;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'system',
    v_email,
    'email.' || p_status,
    'order',
    p_order_id::text,
    'Invoice email status for ' || coalesce(v_order_num, p_order_id::text) || ': ' || p_status,
    jsonb_build_object('provider', p_provider, 'message_id', p_message_id, 'error', p_error)
  );
end
$$;

grant execute on function public.mark_order_email_status(uuid, uuid, text, text, text, text) to anon, authenticated;

-- ── 6. Admin RPCs (Strict is_admin() check + Transactional Audit Logs) ─────
create or replace function public.admin_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  claims jsonb := public.current_jwt_claims();
  v_uid text := nullif(claims ->> 'sub', '');
  v_email text := lower(nullif(claims ->> 'email', ''));
begin
  return jsonb_build_object(
    'authenticated', v_uid is not null,
    'is_admin', public.is_admin(),
    'has_any_admin', exists (select 1 from public.admin_users where is_active),
    'email', v_email
  );
end
$$;

grant execute on function public.admin_status() to anon, authenticated;

create or replace function public.claim_initial_admin()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  claims jsonb := public.current_jwt_claims();
  v_uid uuid;
  v_email text := lower(nullif(claims ->> 'email', ''));
begin
  begin
    v_uid := nullif(claims ->> 'sub', '')::uuid;
  exception when others then
    v_uid := null;
  end;
  if v_uid is null or v_email is null then
    raise exception 'Sign in first to claim admin access';
  end if;
  if exists (select 1 from public.admin_users) then
    raise exception 'An admin already exists. Ask an existing admin to grant access.';
  end if;

  insert into public.admin_users (user_id, email, role, is_active)
  values (v_uid, v_email, 'owner', true);

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_email, 'admin.claimed', 'auth', v_uid::text, 'Initial owner admin access claimed by ' || v_email);

  return jsonb_build_object('ok', true, 'email', v_email);
end
$$;

grant execute on function public.claim_initial_admin() to authenticated;

create or replace function public.admin_list_products()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select
        p.id,
        p.product_key,
        p.slug,
        p.title,
        p.source_title,
        p.tagline,
        p.description,
        p.notes,
        p.product_type,
        p.fragrance_type_id,
        ft.slug as fragrance_type_slug,
        ft.name as fragrance_type_name,
        p.status,
        p.is_featured,
        p.is_trending,
        p.is_signature,
        p.is_best_seller,
        p.popularity_score,
        p.availability,
        p.approved_at,
        p.published_at,
        p.created_at,
        p.updated_at,
        coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', v.id,
            'sku', v.sku,
            'size_ml', v.size_ml,
            'price_inr', v.price_inr,
            'compare_at_inr', v.compare_at_inr,
            'compare_at_approved_at', v.compare_at_approved_at,
            'sale_starts_at', v.sale_starts_at,
            'sale_ends_at', v.sale_ends_at,
            'is_active', v.is_active,
            'quantity', inv.quantity,
            'availability', coalesce(inv.availability, 'unknown')
          ) order by v.size_ml)
          from public.product_variants v
          left join public.inventory inv on inv.variant_id = v.id
          where v.product_id = p.id
        ), '[]'::jsonb) as variants,
        coalesce((
          select jsonb_agg(c.slug order by c.sort_order)
          from public.product_categories pc
          join public.categories c on c.id = pc.category_id
          where pc.product_id = p.id
        ), '[]'::jsonb) as category_slugs,
        coalesce((
          select jsonb_agg(sf.name order by sf.sort_order)
          from public.product_scent_families psf
          join public.scent_families sf on sf.id = psf.family_id
          where psf.product_id = p.id
        ), '[]'::jsonb) as scent_families,
        (
          select jsonb_build_object('id', pi.id, 'url', pi.url, 'alt_text', pi.alt_text, 'verification_status', pi.verification_status)
          from public.product_images pi
          where pi.product_id = p.id
          order by pi.sort_order
          limit 1
        ) as primary_image
      from public.products p
      left join public.fragrance_types ft on ft.id = p.fragrance_type_id
      order by p.updated_at desc
    ) q
  ), '[]'::jsonb);
end
$$;

grant execute on function public.admin_list_products() to authenticated;

create or replace function public.admin_save_product(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_id uuid := nullif(p_payload ->> 'id', '')::uuid;
  v_is_create boolean := v_id is null;
  v_title text := nullif(btrim(coalesce(p_payload ->> 'title', '')), '');
  v_slug text := nullif(lower(btrim(coalesce(p_payload ->> 'slug', ''))), '');
  v_product_key text := nullif(btrim(coalesce(p_payload ->> 'product_key', '')), '');
  v_tagline text := coalesce(p_payload ->> 'tagline', '');
  v_description text := nullif(btrim(coalesce(p_payload ->> 'description', '')), '');
  v_notes jsonb := coalesce(p_payload -> 'notes', '{"top":[],"heart":[],"base":[]}'::jsonb);
  v_product_type text := coalesce(nullif(btrim(coalesce(p_payload ->> 'product_type', '')), ''), 'fragrance');
  v_fragrance_type_id uuid := nullif(p_payload ->> 'fragrance_type_id', '')::uuid;
  v_target_status text := coalesce(nullif(btrim(coalesce(p_payload ->> 'status', '')), ''), 'draft');
  v_is_featured boolean := coalesce((p_payload ->> 'is_featured')::boolean, false);
  v_is_trending boolean := coalesce((p_payload ->> 'is_trending')::boolean, false);
  v_is_signature boolean := coalesce((p_payload ->> 'is_signature')::boolean, false);
  v_is_best_seller boolean := coalesce((p_payload ->> 'is_best_seller')::boolean, false);
  v_popularity integer := greatest(0, coalesce((p_payload ->> 'popularity_score')::integer, 0));
  v_availability text := coalesce(nullif(btrim(coalesce(p_payload ->> 'availability', '')), ''), 'in_stock');
  v_published_at timestamptz;
  v_approved_at timestamptz;
  v_variants jsonb := coalesce(p_payload -> 'variants', '[]'::jsonb);
  v_var jsonb;
  v_var_id uuid;
  v_sku text;
  v_compare_at numeric(10, 2);
  v_compare_approved timestamptz;
  v_sale_start timestamptz;
  v_sale_end timestamptz;
  v_img_url text := nullif(btrim(coalesce(p_payload ->> 'image_url', '')), '');
  v_img_alt text := nullif(btrim(coalesce(p_payload ->> 'image_alt', '')), '');
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  if v_slug is null and v_title is not null then
    v_slug := regexp_replace(regexp_replace(lower(v_title), '[^a-z0-9]+', '-', 'g'), '(^-+|-+$)', '', 'g');
  end if;

  if v_is_create then
    v_product_key := coalesce(v_product_key, coalesce(v_slug, 'product-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)));
    -- Insert initially as draft so active variants can be inserted before publishing trigger fires.
    insert into public.products (
      product_key, slug, title, tagline, description, notes, product_type, fragrance_type_id,
      status, is_featured, is_trending, is_signature, is_best_seller, popularity_score, availability
    ) values (
      v_product_key, v_slug, v_title, v_tagline, v_description, v_notes, v_product_type, v_fragrance_type_id,
      'draft', v_is_featured, v_is_trending, v_is_signature, v_is_best_seller, v_popularity, v_availability
    )
    returning id into v_id;
  else
    update public.products
    set slug = v_slug,
        title = v_title,
        tagline = v_tagline,
        description = v_description,
        notes = v_notes,
        product_type = v_product_type,
        fragrance_type_id = v_fragrance_type_id,
        status = case when v_target_status = 'published' then status else v_target_status end,
        is_featured = v_is_featured,
        is_trending = v_is_trending,
        is_signature = v_is_signature,
        is_best_seller = v_is_best_seller,
        popularity_score = v_popularity,
        availability = v_availability
    where id = v_id;
    if not found then
      raise exception 'Product not found';
    end if;
  end if;

  -- Upsert variants (size_ml, price_inr, compare_at_inr + sale windows + inventory)
  for v_var in select * from jsonb_array_elements(v_variants)
  loop
    v_var_id := nullif(v_var ->> 'id', '')::uuid;
    v_sku := upper(nullif(btrim(coalesce(v_var ->> 'sku', '')), ''));
    if v_sku is null then
      v_sku := upper(regexp_replace(coalesce(v_slug, 'MMP'), '[^A-Z0-9]+', '-', 'g')) || '-' || ((v_var ->> 'size_ml')::integer)::text;
    end if;
    v_compare_at := nullif(v_var ->> 'compare_at_inr', '')::numeric;
    v_compare_approved := case when v_compare_at is not null and v_compare_at > (v_var ->> 'price_inr')::numeric then now() else null end;
    if v_compare_at is not null and v_compare_at <= (v_var ->> 'price_inr')::numeric then
      v_compare_at := null;
    end if;
    v_sale_start := nullif(v_var ->> 'sale_starts_at', '')::timestamptz;
    v_sale_end := nullif(v_var ->> 'sale_ends_at', '')::timestamptz;

    if v_var_id is not null then
      update public.product_variants
      set sku = v_sku,
          size_ml = (v_var ->> 'size_ml')::integer,
          price_inr = (v_var ->> 'price_inr')::numeric,
          compare_at_inr = v_compare_at,
          compare_at_approved_at = v_compare_approved,
          sale_starts_at = v_sale_start,
          sale_ends_at = v_sale_end,
          is_active = coalesce((v_var ->> 'is_active')::boolean, true)
      where id = v_var_id and product_id = v_id;
    else
      insert into public.product_variants (
        product_id, sku, size_ml, price_inr, compare_at_inr, compare_at_approved_at,
        sale_starts_at, sale_ends_at, is_active
      ) values (
        v_id, v_sku, (v_var ->> 'size_ml')::integer, (v_var ->> 'price_inr')::numeric,
        v_compare_at, v_compare_approved, v_sale_start, v_sale_end,
        coalesce((v_var ->> 'is_active')::boolean, true)
      )
      on conflict (product_id, size_ml) do update set
        sku = excluded.sku,
        price_inr = excluded.price_inr,
        compare_at_inr = excluded.compare_at_inr,
        compare_at_approved_at = excluded.compare_at_approved_at,
        sale_starts_at = excluded.sale_starts_at,
        sale_ends_at = excluded.sale_ends_at,
        is_active = excluded.is_active
      returning id into v_var_id;
    end if;

    insert into public.inventory (variant_id, quantity, availability)
    values (
      v_var_id,
      nullif(v_var ->> 'quantity', '')::integer,
      coalesce(nullif(v_var ->> 'availability', ''), v_availability, 'in_stock')
    )
    on conflict (variant_id) do update set
      quantity = excluded.quantity,
      availability = excluded.availability;
  end loop;

  -- Sync categories
  if p_payload ? 'category_slugs' then
    delete from public.product_categories where product_id = v_id;
    insert into public.product_categories (product_id, category_id)
    select v_id, c.id
    from public.categories c
    where c.slug = any(array(select jsonb_array_elements_text(p_payload -> 'category_slugs')))
    on conflict do nothing;
  end if;

  -- Sync scent families
  if p_payload ? 'scent_families' then
    delete from public.product_scent_families where product_id = v_id;
    insert into public.product_scent_families (product_id, family_id)
    select v_id, sf.id
    from public.scent_families sf
    where sf.name = any(array(select jsonb_array_elements_text(p_payload -> 'scent_families')))
    on conflict do nothing;
  end if;

  -- Sync primary verified image if provided
  if v_img_url is not null then
    insert into public.product_images (product_id, url, alt_text, sort_order, verification_status, source)
    values (v_id, v_img_url, coalesce(v_img_alt, v_title), 0, 'verified', 'admin')
    on conflict (product_id, sort_order) do update set
      url = excluded.url,
      alt_text = excluded.alt_text,
      verification_status = 'verified';
  end if;

  -- Apply published status cleanly after variants exist
  if v_target_status = 'published' then
    v_approved_at := coalesce(nullif(p_payload ->> 'approved_at', '')::timestamptz, now());
    v_published_at := coalesce(nullif(p_payload ->> 'published_at', '')::timestamptz, now());
    update public.products
    set approved_at = coalesce(approved_at, v_approved_at),
        published_at = coalesce(published_at, v_published_at),
        status = 'published'
    where id = v_id;
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    case when v_is_create then 'product.created' else 'product.updated' end,
    'product',
    v_id::text,
    (case when v_is_create then 'Created ' else 'Updated ' end) || coalesce(v_title, v_product_key) || ' (' || v_target_status || ')',
    jsonb_build_object('slug', v_slug, 'status', v_target_status, 'is_trending', v_is_trending, 'is_signature', v_is_signature)
  );

  return jsonb_build_object('ok', true, 'id', v_id, 'slug', v_slug, 'status', v_target_status);
end
$$;

grant execute on function public.admin_save_product(jsonb) to authenticated;

create or replace function public.admin_delete_product(p_product_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_name text;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  select coalesce(title, source_title, product_key) into v_name from public.products where id = p_product_id;
  if v_name is null then
    raise exception 'Product not found';
  end if;

  if exists (select 1 from public.order_items where product_id = p_product_id) then
    update public.products set status = 'archived' where id = p_product_id;
    update public.product_variants set is_active = false where product_id = p_product_id;
    insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
    values ('admin', v_admin_email, 'product.archived', 'product', p_product_id::text, 'Archived product with existing orders: ' || v_name);
    return jsonb_build_object('ok', true, 'mode', 'archived');
  else
    delete from public.product_variants where product_id = p_product_id;
    delete from public.products where id = p_product_id;
    insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
    values ('admin', v_admin_email, 'product.deleted', 'product', p_product_id::text, 'Deleted product: ' || v_name);
    return jsonb_build_object('ok', true, 'mode', 'deleted');
  end if;
end
$$;

grant execute on function public.admin_delete_product(uuid) to authenticated;

create or replace function public.admin_list_taxonomy()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;
  return jsonb_build_object(
    'categories', coalesce((select jsonb_agg(c order by c.sort_order, c.name) from public.categories c), '[]'::jsonb),
    'fragrance_types', coalesce((select jsonb_agg(ft order by ft.sort_order, ft.name) from public.fragrance_types ft), '[]'::jsonb),
    'scent_families', coalesce((select jsonb_agg(sf order by sf.sort_order, sf.name) from public.scent_families sf), '[]'::jsonb)
  );
end
$$;

grant execute on function public.admin_list_taxonomy() to authenticated;

create or replace function public.admin_save_category(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_id uuid := nullif(p_payload ->> 'id', '')::uuid;
  v_slug text := regexp_replace(regexp_replace(lower(btrim(coalesce(p_payload ->> 'slug', p_payload ->> 'name', ''))), '[^a-z0-9]+', '-', 'g'), '(^-+|-+$)', '', 'g');
  v_name text := btrim(coalesce(p_payload ->> 'name', ''));
  v_kind text := coalesce(nullif(p_payload ->> 'kind', ''), 'type');
  v_filter text := nullif(btrim(coalesce(p_payload ->> 'filter_value', '')), '');
  v_landing text := nullif(btrim(coalesce(p_payload ->> 'landing_path', '')), '');
  v_sort integer := coalesce((p_payload ->> 'sort_order')::integer, 50);
  v_active boolean := coalesce((p_payload ->> 'is_active')::boolean, true);
  v_is_landing boolean := coalesce((p_payload ->> 'is_landing')::boolean, v_kind in ('all', 'landing'));
begin
  if not public.is_admin() then raise exception 'Forbidden: admin access required'; end if;
  if length(v_name) = 0 then raise exception 'Category name is required'; end if;
  if v_kind = 'type' and v_filter is null then v_filter := v_slug; end if;

  if v_id is null then
    insert into public.categories (slug, name, description, kind, filter_value, landing_path, is_landing, is_active, sort_order)
    values (v_slug, v_name, p_payload ->> 'description', v_kind, v_filter, v_landing, v_is_landing, v_active, v_sort)
    returning id into v_id;
  else
    update public.categories
    set slug = v_slug, name = v_name, description = p_payload ->> 'description',
        kind = v_kind, filter_value = v_filter, landing_path = v_landing,
        is_landing = v_is_landing, is_active = v_active, sort_order = v_sort
    where id = v_id;
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_admin_email, 'category.saved', 'category', v_id::text, 'Saved category: ' || v_name);

  return jsonb_build_object('ok', true, 'id', v_id, 'slug', v_slug);
end
$$;

grant execute on function public.admin_save_category(jsonb) to authenticated;

create or replace function public.admin_delete_category(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_name text;
begin
  if not public.is_admin() then raise exception 'Forbidden: admin access required'; end if;
  select name into v_name from public.categories where id = p_id;
  delete from public.product_categories where category_id = p_id;
  delete from public.categories where id = p_id;
  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_admin_email, 'category.deleted', 'category', p_id::text, 'Deleted category: ' || coalesce(v_name, p_id::text));
  return jsonb_build_object('ok', true);
end
$$;

grant execute on function public.admin_delete_category(uuid) to authenticated;

create or replace function public.admin_save_fragrance_type(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_id uuid := nullif(p_payload ->> 'id', '')::uuid;
  v_name text := btrim(coalesce(p_payload ->> 'name', ''));
  v_slug text := regexp_replace(regexp_replace(lower(btrim(coalesce(p_payload ->> 'slug', v_name))), '[^a-z0-9]+', '-', 'g'), '(^-+|-+$)', '', 'g');
  v_cat text := nullif(btrim(coalesce(p_payload ->> 'category_slug', '')), '');
  v_desc text := nullif(btrim(coalesce(p_payload ->> 'description', '')), '');
  v_sort integer := coalesce((p_payload ->> 'sort_order')::integer, 50);
  v_active boolean := coalesce((p_payload ->> 'is_active')::boolean, true);
begin
  if not public.is_admin() then raise exception 'Forbidden: admin access required'; end if;
  if length(v_name) = 0 then raise exception 'Fragrance type name is required'; end if;

  if v_id is null then
    insert into public.fragrance_types (slug, name, description, category_slug, is_active, sort_order)
    values (v_slug, v_name, v_desc, v_cat, v_active, v_sort)
    returning id into v_id;
  else
    update public.fragrance_types
    set slug = v_slug, name = v_name, description = v_desc, category_slug = v_cat, is_active = v_active, sort_order = v_sort
    where id = v_id;
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_admin_email, 'fragrance_type.saved', 'fragrance_type', v_id::text, 'Saved fragrance type: ' || v_name || coalesce(' (category: ' || v_cat || ')', ''));

  return jsonb_build_object('ok', true, 'id', v_id, 'slug', v_slug);
end
$$;

grant execute on function public.admin_save_fragrance_type(jsonb) to authenticated;

create or replace function public.admin_delete_fragrance_type(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_name text;
begin
  if not public.is_admin() then raise exception 'Forbidden: admin access required'; end if;
  select name into v_name from public.fragrance_types where id = p_id;
  update public.products set fragrance_type_id = null where fragrance_type_id = p_id;
  delete from public.fragrance_types where id = p_id;
  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_admin_email, 'fragrance_type.deleted', 'fragrance_type', p_id::text, 'Deleted fragrance type: ' || coalesce(v_name, p_id::text));
  return jsonb_build_object('ok', true);
end
$$;

grant execute on function public.admin_delete_fragrance_type(uuid) to authenticated;

create or replace function public.admin_list_orders()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;
  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select
        o.id, o.order_number, o.invoice_number, o.customer_name, o.customer_email, o.customer_phone,
        o.shipping_address, o.city, o.state, o.pincode,
        o.payment_method, o.payment_status, o.upi_reference, o.order_status,
        o.subtotal_inr, o.shipping_inr, o.total_inr, o.invoice_html,
        o.email_status, o.email_error, o.notes, o.created_at, o.updated_at,
        (select eo.id from public.email_outbox eo where eo.order_id = o.id order by eo.created_at desc limit 1) as outbox_id,
        coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', oi.id,
            'product_slug', oi.product_slug,
            'product_name', oi.product_name,
            'collection', oi.collection,
            'size_ml', oi.size_ml,
            'unit_price_inr', oi.unit_price_inr,
            'quantity', oi.quantity,
            'line_total_inr', oi.line_total_inr
          ))
          from public.order_items oi
          where oi.order_id = o.id
        ), '[]'::jsonb) as items
      from public.orders o
      order by o.created_at desc
    ) q
  ), '[]'::jsonb);
end
$$;

grant execute on function public.admin_list_orders() to authenticated;

create or replace function public.admin_update_order(
  p_order_id uuid,
  p_order_status text,
  p_payment_status text,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_order_num text;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;
  update public.orders
  set order_status = p_order_status,
      payment_status = p_payment_status,
      notes = coalesce(p_notes, notes)
  where id = p_order_id
  returning order_number into v_order_num;

  if v_order_num is null then
    raise exception 'Order not found';
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'order.status_updated',
    'order',
    p_order_id::text,
    'Order ' || v_order_num || ' updated -> order: ' || p_order_status || ', payment: ' || p_payment_status,
    jsonb_build_object('order_status', p_order_status, 'payment_status', p_payment_status)
  );

  return jsonb_build_object('ok', true);
end
$$;

grant execute on function public.admin_update_order(uuid, text, text, text) to authenticated;

create or replace function public.admin_list_activity_logs(
  p_limit integer default 120,
  p_actor_type text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;
  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select id, actor_type, actor_email, action, entity_type, entity_id, summary, metadata, created_at
      from public.activity_logs
      where p_actor_type is null or actor_type = p_actor_type
      order by created_at desc
      limit greatest(1, least(500, coalesce(p_limit, 120)))
    ) q
  ), '[]'::jsonb);
end
$$;

grant execute on function public.admin_list_activity_logs(integer, text) to authenticated;

-- ── 7. Dedicated Sale Promotion & Admin Access Helpers ─────────────────────
create or replace function public.admin_save_sale(
  p_variant_id uuid,
  p_price_inr numeric,
  p_compare_at_inr numeric default null,
  p_sale_starts_at timestamptz default null,
  p_sale_ends_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_sku text;
  v_compare numeric(10, 2);
begin
  if not public.is_admin() then raise exception 'Forbidden: admin access required'; end if;
  if p_price_inr is null or p_price_inr <= 0 then raise exception 'Selling price must be positive'; end if;

  v_compare := case when p_compare_at_inr is not null and p_compare_at_inr > p_price_inr then p_compare_at_inr else null end;

  update public.product_variants
  set price_inr = p_price_inr,
      compare_at_inr = v_compare,
      compare_at_approved_at = case when v_compare is not null then now() else null end,
      sale_starts_at = case when v_compare is not null then p_sale_starts_at else null end,
      sale_ends_at = case when v_compare is not null then p_sale_ends_at else null end
  where id = p_variant_id
  returning sku into v_sku;

  if v_sku is null then raise exception 'Variant not found'; end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'sale.updated',
    'sale',
    p_variant_id::text,
    case when v_compare is not null
      then 'Updated sale on ' || v_sku || ': ₹' || p_price_inr::text || ' (was ₹' || v_compare::text || ')'
      else 'Cleared sale on ' || v_sku || ': ₹' || p_price_inr::text
    end,
    jsonb_build_object('sku', v_sku, 'price_inr', p_price_inr, 'compare_at_inr', v_compare)
  );

  return jsonb_build_object('ok', true, 'sku', v_sku, 'compare_at_inr', v_compare);
end
$$;

grant execute on function public.admin_save_sale(uuid, numeric, numeric, timestamptz, timestamptz) to authenticated;

create or replace function public.admin_list_admins()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Forbidden: admin access required'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'email', email, 'role', role, 'is_active', is_active, 'created_at', created_at) order by created_at) from public.admin_users), '[]'::jsonb);
end
$$;

grant execute on function public.admin_list_admins() to authenticated;

create or replace function public.admin_add_admin(p_email text, p_role text default 'admin')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_target text := lower(btrim(coalesce(p_email, '')));
begin
  if not public.is_admin() then raise exception 'Forbidden: admin access required'; end if;
  if v_target !~* '^\S+@\S+\.\S+$' then raise exception 'Enter a valid email address'; end if;
  if p_role not in ('owner', 'admin') then raise exception 'Invalid role'; end if;

  insert into public.admin_users (email, role, is_active)
  values (v_target, p_role, true)
  on conflict (email) do update set is_active = true, role = excluded.role;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_admin_email, 'admin.granted', 'auth', v_target, 'Granted ' || p_role || ' access to ' || v_target);

  return jsonb_build_object('ok', true, 'email', v_target);
end
$$;

grant execute on function public.admin_add_admin(text, text) to authenticated;



-- ── Migration: 20261112000200_customer_orders_auth.sql ───────────────────────────────────
-- Require signed-in customer account to place orders & link orders to auth.users

alter table public.orders
  add column if not exists customer_user_id uuid references auth.users(id) on delete set null;

create index if not exists orders_customer_user_idx
  on public.orders (customer_user_id, created_at desc);

create or replace function public.place_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_name text := btrim(coalesce(p_payload ->> 'customerName', ''));
  v_email text := btrim(coalesce(p_payload ->> 'customerEmail', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'customerPhone', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_items_in jsonb := coalesce(p_payload -> 'items', '[]'::jsonb);
  v_item jsonb;
  v_resolved_items jsonb := '[]'::jsonb;
  v_product_id uuid;
  v_variant_id uuid;
  v_variant_sku text;
  v_size_ml integer;
  v_qty integer;
  v_unit_price numeric(10, 2);
  v_line_total numeric(10, 2);
  v_subtotal numeric(10, 2) := 0;
  v_shipping numeric(10, 2) := 0;
  v_total numeric(10, 2);
  v_order_id uuid;
  v_outbox_id uuid;
  v_order_num text;
  v_inv_num text;
  v_payment_status text;
  v_now timestamptz := now();
  v_invoice_html text;
  v_item_slug text;
  v_item_name text;
  v_item_collection text;
  v_avail text;
begin
  if v_uid is null then
    raise exception 'Please sign in or create an account to place an order.';
  end if;
  if length(v_name) < 2 then raise exception 'Full name is required'; end if;
  if v_email !~* '^\S+@\S+\.\S+$' then raise exception 'Valid email address is required for invoice delivery'; end if;
  if length(regexp_replace(v_phone, '[^0-9]', '', 'g')) < 10 then raise exception 'Valid 10-digit mobile number is required'; end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then raise exception 'Complete shipping address is required'; end if;
  if v_pincode !~ '^[1-9][0-9]{5}$' then raise exception 'Valid 6-digit PIN code is required'; end if;
  if v_payment_method not in ('cod', 'upi') then raise exception 'Select COD or UPI payment method'; end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid UPI transaction reference / UTR number';
  end if;
  if jsonb_typeof(v_items_in) <> 'array' or jsonb_array_length(v_items_in) = 0 then
    raise exception 'Order must contain at least one fragrance';
  end if;

  for v_item in select * from jsonb_array_elements(v_items_in)
  loop
    v_item_slug := btrim(coalesce(v_item ->> 'slug', ''));
    v_item_name := btrim(coalesce(v_item ->> 'name', ''));
    v_item_collection := btrim(coalesce(v_item ->> 'collection', ''));
    v_size_ml := greatest(1, coalesce((v_item ->> 'sizeMl')::integer, 50));
    v_qty := greatest(1, least(20, coalesce((v_item ->> 'qty')::integer, 1)));
    v_unit_price := coalesce((v_item ->> 'unitPrice')::numeric, 0);
    v_product_id := null;
    v_variant_id := null;
    v_variant_sku := nullif(btrim(coalesce(v_item ->> 'sku', '')), '');

    select p.id, v.id, v.sku, v.price_inr, p.title, p.availability
      into v_product_id, v_variant_id, v_variant_sku, v_unit_price, v_item_name, v_avail
    from public.products p
    join public.product_variants v on v.product_id = p.id
    where p.status = 'published'
      and v.is_active
      and (
        (v_variant_sku is not null and v.sku = v_variant_sku)
        or (p.slug = v_item_slug and v.size_ml = v_size_ml)
      )
    limit 1;

    if v_product_id is not null then
      if v_avail = 'out_of_stock' then
        raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
      end if;
      update public.inventory
      set quantity = case when quantity is not null then greatest(0, quantity - v_qty) else null end,
          availability = case
            when quantity is not null and greatest(0, quantity - v_qty) = 0 then 'out_of_stock'
            when quantity is not null and greatest(0, quantity - v_qty) <= 5 then 'low_stock'
            else availability
          end
      where variant_id = v_variant_id;

      update public.products
      set popularity_score = popularity_score + v_qty
      where id = v_product_id;
    else
      if v_unit_price <= 0 or length(v_item_name) = 0 or length(v_item_slug) = 0 then
        raise exception 'Invalid line item: %', coalesce(nullif(v_item_name, ''), 'unknown');
      end if;
    end if;

    v_line_total := v_unit_price * v_qty;
    v_subtotal := v_subtotal + v_line_total;

    v_resolved_items := v_resolved_items || jsonb_build_object(
      'product_id', v_product_id,
      'variant_sku', v_variant_sku,
      'product_slug', v_item_slug,
      'product_name', v_item_name,
      'collection', v_item_collection,
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', v_qty,
      'line_total_inr', v_line_total
    );
  end loop;

  v_total := v_subtotal + v_shipping;
  v_order_num := 'MMP-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_payment_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_invoice_html(
    v_order_num, v_inv_num, v_now, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref,
    v_resolved_items, v_subtotal, v_shipping, v_total
  );

  insert into public.orders (
    customer_user_id, order_number, invoice_number, customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, created_at
  ) values (
    v_uid, v_order_num, v_inv_num, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref, 'placed',
    v_subtotal, v_shipping, v_total, v_invoice_html, 'pending', v_now
  )
  returning id into v_order_id;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  )
  select
    v_order_id,
    nullif(x ->> 'product_id', '')::uuid,
    nullif(x ->> 'variant_sku', ''),
    x ->> 'product_slug',
    x ->> 'product_name',
    nullif(x ->> 'collection', ''),
    (x ->> 'size_ml')::integer,
    (x ->> 'unit_price_inr')::numeric,
    (x ->> 'quantity')::integer,
    (x ->> 'line_total_inr')::numeric
  from jsonb_array_elements(v_resolved_items) as x;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Order Confirmed (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'order.placed',
    'order',
    v_order_id::text,
    'Order ' || v_order_num || ' placed via ' || upper(v_payment_method) || ' for ₹' || to_char(v_total, 'FM9,99,990'),
    jsonb_build_object(
      'customer_user_id', v_uid,
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'payment_method', v_payment_method,
      'upi_reference', v_upi_ref,
      'total_inr', v_total,
      'item_count', jsonb_array_length(v_resolved_items)
    )
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_payment_status,
    'order_status', 'placed',
    'subtotal_inr', v_subtotal,
    'shipping_inr', v_shipping,
    'total_inr', v_total,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', v_resolved_items
  );
end
$$;

revoke execute on function public.place_order(jsonb) from anon;
grant execute on function public.place_order(jsonb) to authenticated;

create or replace function public.list_my_orders()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
begin
  if v_uid is null then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'orderId', o.id,
        'orderNumber', o.order_number,
        'invoiceNumber', o.invoice_number,
        'customerName', o.customer_name,
        'customerEmail', o.customer_email,
        'paymentMethod', o.payment_method,
        'paymentStatus', o.payment_status,
        'orderStatus', o.order_status,
        'upiReference', o.upi_reference,
        'subtotalInr', o.subtotal_inr,
        'shippingInr', o.shipping_inr,
        'totalInr', o.total_inr,
        'createdAt', o.created_at,
        'invoiceHtml', coalesce(o.invoice_html, ''),
        'emailStatus', o.email_status,
        'items', coalesce((
          select jsonb_agg(
            jsonb_build_object(
              'product_slug', oi.product_slug,
              'product_name', oi.product_name,
              'collection', oi.collection,
              'size_ml', oi.size_ml,
              'unit_price_inr', oi.unit_price_inr,
              'quantity', oi.quantity,
              'line_total_inr', oi.line_total_inr
            )
          )
          from public.order_items oi
          where oi.order_id = o.id
        ), '[]'::jsonb)
      )
      order by o.created_at desc
    )
    from public.orders o
    where o.customer_user_id = v_uid
       or (o.customer_user_id is null and v_email is not null and lower(o.customer_email) = v_email)
  ), '[]'::jsonb);
end
$$;

grant execute on function public.list_my_orders() to authenticated;




-- ── Migration: 20261112000300_custom_perfume_orders.sql ───────────────────────────────────
-- Custom / Personalised Perfumes configurator schema, orders integration, invoice HTML, and Admin RPCs

-- 1. Relax international postal/PIN format on orders safely while preserving >= 4 char codes
alter table public.orders
  drop constraint if exists orders_pincode_check;

alter table public.orders
  add constraint orders_pincode_check check (pincode ~ '^[A-Za-z0-9 \-]{4,12}$');

alter table public.orders
  add column if not exists order_type text not null default 'catalogue'
    check (order_type in ('catalogue', 'personalised'));

-- 2. Configurable custom bottle sizes & provisional studio rates (editable in Admin)
create table if not exists public.custom_perfume_sizes (
  size_ml integer primary key check (size_ml in (50, 100, 150)),
  label text not null,
  price_inr numeric(10, 2) not null check (price_inr > 0),
  is_available boolean not null default true,
  is_provisional boolean not null default true,
  availability_note text not null default 'Provisional studio consultation rate; confirmed by team',
  updated_at timestamptz not null default now()
);

drop trigger if exists custom_perfume_sizes_updated_at on public.custom_perfume_sizes;
create trigger custom_perfume_sizes_updated_at before update on public.custom_perfume_sizes
  for each row execute function public.catalogue_set_updated_at();

insert into public.custom_perfume_sizes (size_ml, label, price_inr, is_available, is_provisional, availability_note)
values
  (50, '50 ml', 1290.00, true, true, 'Provisional custom blend estimate; confirmed by studio'),
  (100, '100 ml', 1890.00, true, true, 'Provisional custom blend estimate; confirmed by studio'),
  (150, '150 ml', 2390.00, true, true, 'Provisional custom blend estimate; confirmed by studio')
on conflict (size_ml) do nothing;

alter table public.custom_perfume_sizes enable row level security;

drop policy if exists "public read custom perfume sizes" on public.custom_perfume_sizes;
create policy "public read custom perfume sizes" on public.custom_perfume_sizes
  for select to anon, authenticated using (true);

drop policy if exists "admins manage custom perfume sizes" on public.custom_perfume_sizes;
create policy "admins manage custom perfume sizes" on public.custom_perfume_sizes
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- 3. Dedicated custom perfume requests linked to personalised orders
create table if not exists public.perfume_custom_requests (
  id uuid primary key default gen_random_uuid(),
  request_ref text not null unique,
  order_id uuid unique references public.orders (id) on delete set null,
  customer_user_id uuid references auth.users (id) on delete set null,
  full_name text not null check (length(btrim(full_name)) >= 2),
  mobile_number text not null check (length(regexp_replace(mobile_number, '[^0-9]', '', 'g')) between 7 and 15),
  email text check (email is null or email ~* '^\S+@\S+\.\S+$'),
  families text[] not null check (coalesce(array_length(families, 1), 0) >= 1),
  fragrance_character text not null check (fragrance_character in ('Soft & Subtle', 'Balanced & Versatile', 'Bold & Expressive')),
  preferred_notes text[] not null default '{}',
  notes_to_avoid text,
  intensity text not null check (intensity in ('Light', 'Moderate', 'Strong')),
  occasion text check (occasion is null or occasion in ('Everyday Wear', 'Office / Professional', 'Evening / Special Occasion', 'Gifting', 'Versatile / All Occasions')),
  bottle_size_ml integer not null references public.custom_perfume_sizes (size_ml),
  bottle_label text check (bottle_label is null or length(bottle_label) <= 30),
  packaging text not null check (packaging in ('Standard Packaging', 'Gift Packaging')),
  additional_instructions text,
  consent_accepted boolean not null check (consent_accepted = true),
  consent_at timestamptz not null default now(),
  request_status text not null default 'pending_review'
    check (request_status in ('pending_review', 'under_review', 'quotation_prepared', 'awaiting_customer_approval', 'approved', 'rejected', 'closed')),
  quoted_price_inr numeric(10, 2) not null check (quoted_price_inr > 0),
  staff_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists perfume_custom_requests_created_idx
  on public.perfume_custom_requests (created_at desc);

create index if not exists perfume_custom_requests_user_idx
  on public.perfume_custom_requests (customer_user_id, created_at desc);

drop trigger if exists perfume_custom_requests_updated_at on public.perfume_custom_requests;
create trigger perfume_custom_requests_updated_at before update on public.perfume_custom_requests
  for each row execute function public.catalogue_set_updated_at();

alter table public.perfume_custom_requests enable row level security;

drop policy if exists "admins manage custom requests" on public.perfume_custom_requests;
create policy "admins manage custom requests" on public.perfume_custom_requests
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "customers read own custom requests" on public.perfume_custom_requests;
create policy "customers read own custom requests" on public.perfume_custom_requests
  for select to authenticated using (customer_user_id = auth.uid());

-- 4. Custom invoice HTML builder with bespoke perfume specifications
create or replace function public.build_custom_perfume_invoice_html(
  p_request_ref text,
  p_order_number text,
  p_invoice_number text,
  p_created_at timestamptz,
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_address text,
  p_city text,
  p_state text,
  p_pincode text,
  p_payment_method text,
  p_payment_status text,
  p_upi_ref text,
  p_families text[],
  p_character text,
  p_notes text[],
  p_avoid text,
  p_intensity text,
  p_occasion text,
  p_size_ml integer,
  p_bottle_label text,
  p_packaging text,
  p_instructions text,
  p_total numeric
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_esc_name text := replace(replace(coalesce(p_customer_name, ''), '<', '&lt;'), '>', '&gt;');
  v_esc_label text := replace(replace(coalesce(nullif(p_bottle_label, ''), 'House Signature Label'), '<', '&lt;'), '>', '&gt;');
  v_esc_families text := replace(replace(array_to_string(p_families, ', '), '<', '&lt;'), '>', '&gt;');
  v_esc_notes text := case when coalesce(array_length(p_notes, 1), 0) > 0
    then replace(replace(array_to_string(p_notes, ', '), '<', '&lt;'), '>', '&gt;')
    else 'No specific note preferences' end;
  v_esc_avoid text := replace(replace(coalesce(nullif(p_avoid, ''), 'None noted'), '<', '&lt;'), '>', '&gt;');
  v_esc_occasion text := replace(replace(coalesce(nullif(p_occasion, ''), 'Flexible'), '<', '&lt;'), '>', '&gt;');
  v_esc_pkg text := replace(replace(coalesce(p_packaging, 'Standard Packaging'), '<', '&lt;'), '>', '&gt;');
  v_esc_instr text := replace(replace(coalesce(nullif(p_instructions, ''), 'None'), '<', '&lt;'), '>', '&gt;');
  v_pay_label text := case when p_payment_method = 'upi'
    then 'UPI (' || coalesce(p_upi_ref, 'pending verification') || ')'
    else 'Cash on Delivery (COD)' end;
begin
  return format(
    '<!doctype html><html><body style="margin:0;padding:24px;background:#F1EDE6;color:#1A1612;font-family:Georgia,serif;">'
    || '<div style="max-width:680px;margin:0 auto;background:#FAF8F4;border:1px solid #D6CEC1;border-radius:12px;padding:32px;">'
    || '<div style="border-bottom:1px solid #D6CEC1;padding-bottom:16px;margin-bottom:20px;">'
    || '<p style="margin:0;font-size:11px;letter-spacing:0.2em;text-transform:uppercase;color:#7A5A22;font-family:sans-serif;">Make My Perfume · Bespoke Atelier</p>'
    || '<h1 style="margin:6px 0 0;font-size:26px;font-weight:500;">Personalised Perfume Invoice &amp; Order</h1>'
    || '</div>'
    || '<table style="width:100%%;font-family:sans-serif;font-size:13px;margin-bottom:18px;">'
    || '<tr><td><strong>Request Ref:</strong> %s<br/><strong>Order No:</strong> %s<br/><strong>Invoice:</strong> %s</td>'
    || '<td style="text-align:right;"><strong>Date:</strong> %s<br/><strong>Payment:</strong> %s<br/><strong>Status:</strong> %s</td></tr>'
    || '</table>'
    || '<div style="background:#F1EDE6;border-radius:8px;padding:12px 16px;margin-bottom:18px;font-family:sans-serif;font-size:13px;">'
    || '<strong>Billed &amp; Shipped To:</strong><br/>%s<br/>%s, %s, %s %s<br/>Phone: %s · Email: %s'
    || '</div>'
    || '<div style="border:1px solid #D6CEC1;border-radius:8px;padding:14px 16px;margin-bottom:18px;font-family:sans-serif;font-size:13px;line-height:1.55;">'
    || '<p style="margin:0 0 8px;font-weight:600;color:#7A5A22;text-transform:uppercase;letter-spacing:0.12em;font-size:11px;">Personalised Blend Brief</p>'
    || '<strong>Families:</strong> %s<br/>'
    || '<strong>Character:</strong> %s · <strong>Intensity:</strong> %s<br/>'
    || '<strong>Preferred Notes:</strong> %s<br/>'
    || '<strong>Notes to Avoid:</strong> %s<br/>'
    || '<strong>Occasion:</strong> %s<br/>'
    || '<strong>Bottle:</strong> %s ml · <strong>Label Name:</strong> %s · <strong>Packaging:</strong> %s<br/>'
    || '<strong>Notes / Instructions:</strong> %s'
    || '</div>'
    || '<table style="width:100%%;border-collapse:collapse;font-family:sans-serif;font-size:13px;">'
    || '<thead><tr style="background:#14110E;color:#F2E8D5;"><th style="text-align:left;padding:10px;">Custom Order Item</th><th style="text-align:right;padding:10px;">Amount</th></tr></thead>'
    || '<tbody><tr><td style="padding:10px;border-bottom:1px solid #D6CEC1;">Personalised Perfume (%s ml) — %s</td><td style="text-align:right;padding:10px;border-bottom:1px solid #D6CEC1;">&#8377;%s</td></tr></tbody>'
    || '<tfoot><tr><td style="padding:12px 10px;font-size:16px;font-weight:600;">Total Amount</td><td style="padding:12px 10px;text-align:right;font-size:16px;font-weight:600;">&#8377;%s</td></tr></tfoot>'
    || '</table>'
    || '<p style="margin:24px 0 0;font-family:sans-serif;font-size:12px;color:#5E554B;">Thank you for creating your signature fragrance with Make My Perfume. Support: hello@makemyperfume.in</p>'
    || '</div></body></html>',
    replace(replace(p_request_ref, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_order_number, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_invoice_number, '<', '&lt;'), '>', '&gt;'),
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    replace(replace(v_pay_label, '<', '&lt;'), '>', '&gt;'),
    replace(p_payment_status, '_', ' '),
    v_esc_name,
    replace(replace(coalesce(p_address, ''), '<', '&lt;'), '>', '&gt;'),
    replace(replace(coalesce(p_city, ''), '<', '&lt;'), '>', '&gt;'),
    replace(replace(coalesce(p_state, ''), '<', '&lt;'), '>', '&gt;'),
    replace(replace(coalesce(p_pincode, ''), '<', '&lt;'), '>', '&gt;'),
    replace(replace(coalesce(p_customer_phone, ''), '<', '&lt;'), '>', '&gt;'),
    replace(replace(coalesce(p_customer_email, ''), '<', '&lt;'), '>', '&gt;'),
    v_esc_families,
    p_character,
    p_intensity,
    v_esc_notes,
    v_esc_avoid,
    v_esc_occasion,
    p_size_ml,
    v_esc_label,
    v_esc_pkg,
    v_esc_instr,
    p_size_ml,
    v_esc_label,
    to_char(p_total, 'FM9,99,990'),
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

-- 5. Validated, rate-limited SECURITY DEFINER RPC to place a Personalised Perfume order + request
create or replace function public.create_custom_perfume_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_recent_count integer := 0;
  v_full_name text := btrim(coalesce(p_payload ->> 'fullName', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'mobileNumber', ''));
  v_phone_digits text := regexp_replace(coalesce(p_payload ->> 'mobileNumber', ''), '[^0-9]', '', 'g');
  v_email text := btrim(coalesce(p_payload ->> 'email', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_families text[];
  v_character text := btrim(coalesce(p_payload ->> 'fragranceCharacter', ''));
  v_notes text[];
  v_avoid text := nullif(left(btrim(coalesce(p_payload ->> 'notesToAvoid', '')), 250), '');
  v_intensity text := btrim(coalesce(p_payload ->> 'intensity', ''));
  v_occasion text := nullif(btrim(coalesce(p_payload ->> 'occasion', '')), '');
  v_size_ml integer := coalesce((p_payload ->> 'bottleSizeMl')::integer, 0);
  v_bottle_label text := nullif(btrim(coalesce(p_payload ->> 'bottleLabel', '')), '');
  v_packaging text := btrim(coalesce(p_payload ->> 'packaging', ''));
  v_instructions text := nullif(left(btrim(coalesce(p_payload ->> 'additionalInstructions', '')), 600), '');
  v_consent boolean := coalesce((p_payload ->> 'consentAccepted')::boolean, false);
  v_unit_price numeric(10, 2);
  v_size_avail boolean;
  v_now timestamptz := now();
  v_req_ref text;
  v_order_num text;
  v_inv_num text;
  v_pay_status text;
  v_invoice_html text;
  v_order_id uuid;
  v_request_id uuid;
  v_outbox_id uuid;
  v_item_name text;
begin
  if v_uid is null then
    raise exception 'Please sign in or create an account to place your personalised perfume order.';
  end if;

  -- Basic abuse & duplicate-burst rate limit per authenticated customer
  select count(*) into v_recent_count
  from public.perfume_custom_requests r
  where r.customer_user_id = v_uid
    and r.created_at > (v_now - interval '10 minutes');
  if v_recent_count >= 5 then
    raise exception 'Too many custom requests submitted recently. Please wait a few minutes before submitting another.';
  end if;

  if length(v_full_name) < 2 then raise exception 'Full name is required.'; end if;
  if length(v_phone_digits) < 7 or length(v_phone_digits) > 15 then
    raise exception 'Enter a valid mobile / WhatsApp number (7 to 15 digits).';
  end if;
  if v_email !~* '^\S+@\S+\.\S+$' then
    raise exception 'Valid email address is required to send price and invoice details.';
  end if;
  if not v_consent then
    raise exception 'Please accept the contact and privacy consent to continue.';
  end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then
    raise exception 'Complete delivery address is required.';
  end if;
  if v_pincode !~ '^[A-Za-z0-9 \-]{4,12}$' then
    raise exception 'Enter a valid PIN / postal code.';
  end if;
  if v_payment_method not in ('cod', 'upi') then
    raise exception 'Choose Cash on Delivery (COD) or UPI payment.';
  end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid 6–18 character UPI Transaction ID / UTR reference.';
  end if;

  select coalesce(array_agg(x order by ord), '{}'::text[])
    into v_families
  from jsonb_array_elements_text(coalesce(p_payload -> 'families', '[]'::jsonb)) with ordinality as t(x, ord)
  where x in ('Fresh', 'Warm', 'Woody', 'Aquatic', 'Sweet', 'Floral');
  if coalesce(array_length(v_families, 1), 0) < 1 then
    raise exception 'Select at least one fragrance family.';
  end if;

  if v_character not in ('Soft & Subtle', 'Balanced & Versatile', 'Bold & Expressive') then
    raise exception 'Select a valid fragrance character.';
  end if;
  if v_intensity not in ('Light', 'Moderate', 'Strong') then
    raise exception 'Select a valid fragrance intensity.';
  end if;
  if v_occasion is not null and v_occasion not in ('Everyday Wear', 'Office / Professional', 'Evening / Special Occasion', 'Gifting', 'Versatile / All Occasions') then
    raise exception 'Invalid occasion option.';
  end if;

  select coalesce(array_agg(x order by ord), '{}'::text[])
    into v_notes
  from jsonb_array_elements_text(coalesce(p_payload -> 'preferredNotes', '[]'::jsonb)) with ordinality as t(x, ord)
  where length(btrim(x)) > 0;

  if v_bottle_label is not null then
    if length(v_bottle_label) > 30 then
      raise exception 'Bottle label name cannot exceed 30 characters.';
    end if;
    if v_bottle_label !~ '^[A-Za-z0-9 ''\-&.,!]+$' then
      raise exception 'Bottle label contains unsupported characters.';
    end if;
  end if;

  if v_packaging not in ('Standard Packaging', 'Gift Packaging') then
    raise exception 'Choose Standard Packaging or Gift Packaging.';
  end if;

  select s.price_inr, s.is_available
    into v_unit_price, v_size_avail
  from public.custom_perfume_sizes s
  where s.size_ml = v_size_ml;

  if v_unit_price is null or not v_size_avail then
    raise exception 'Selected bottle size (% ml) is not currently available.', v_size_ml;
  end if;

  v_req_ref := 'MMP-REQ-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_order_num := 'MMP-CUS-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_pay_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_custom_perfume_invoice_html(
    v_req_ref, v_order_num, v_inv_num, v_now, v_full_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode, v_payment_method, v_pay_status, v_upi_ref,
    v_families, v_character, v_notes, v_avoid, v_intensity, v_occasion,
    v_size_ml, v_bottle_label, v_packaging, v_instructions, v_unit_price
  );

  insert into public.orders (
    customer_user_id, order_type, order_number, invoice_number,
    customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, notes, created_at
  ) values (
    v_uid, 'personalised', v_order_num, v_inv_num,
    v_full_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_pay_status, v_upi_ref, 'placed',
    v_unit_price, 0, v_unit_price, v_invoice_html, 'pending',
    'Custom Blend Request ' || v_req_ref, v_now
  )
  returning id into v_order_id;

  v_item_name := 'Personalised Perfume' || case when v_bottle_label is not null then ' — ' || v_bottle_label else '' end;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  ) values (
    v_order_id, null, 'BESPOKE-' || v_size_ml, 'make', v_item_name, array_to_string(v_families, ', '),
    v_size_ml, v_unit_price, 1, v_unit_price
  );

  insert into public.perfume_custom_requests (
    request_ref, order_id, customer_user_id, full_name, mobile_number, email,
    families, fragrance_character, preferred_notes, notes_to_avoid,
    intensity, occasion, bottle_size_ml, bottle_label, packaging,
    additional_instructions, consent_accepted, consent_at,
    request_status, quoted_price_inr, created_at
  ) values (
    v_req_ref, v_order_id, v_uid, v_full_name, v_phone, v_email,
    v_families, v_character, v_notes, v_avoid,
    v_intensity, v_occasion, v_size_ml, v_bottle_label, v_packaging,
    v_instructions, true, v_now,
    'pending_review', v_unit_price, v_now
  )
  returning id into v_request_id;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Personalised Perfume Order (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'custom_perfume.ordered',
    'perfume_custom_requests',
    v_request_id::text,
    'Personalised perfume ' || v_req_ref || ' (' || v_size_ml || ' ml) ordered via ' || upper(v_payment_method) || ' for ₹' || to_char(v_unit_price, 'FM9,99,990'),
    jsonb_build_object(
      'request_ref', v_req_ref,
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'families', v_families,
      'size_ml', v_size_ml,
      'payment_method', v_payment_method
    )
  );

  return jsonb_build_object(
    'request_id', v_request_id,
    'request_ref', v_req_ref,
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_pay_status,
    'order_status', 'placed',
    'request_status', 'pending_review',
    'subtotal_inr', v_unit_price,
    'shipping_inr', 0,
    'total_inr', v_unit_price,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', jsonb_build_array(jsonb_build_object(
      'product_slug', 'make',
      'product_name', v_item_name,
      'collection', array_to_string(v_families, ', '),
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', 1,
      'line_total_inr', v_unit_price
    ))
  );
end
$$;

grant execute on function public.create_custom_perfume_order(jsonb) to authenticated;

-- 6. Admin RPCs for Personalised Perfumes management
create or replace function public.admin_list_personalised_orders()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;
  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select
        r.id,
        r.request_ref,
        r.order_id,
        r.full_name,
        r.mobile_number,
        r.email,
        r.families,
        r.fragrance_character,
        r.preferred_notes,
        r.notes_to_avoid,
        r.intensity,
        r.occasion,
        r.bottle_size_ml,
        r.bottle_label,
        r.packaging,
        r.additional_instructions,
        r.consent_accepted,
        r.consent_at,
        r.request_status,
        r.quoted_price_inr,
        r.staff_notes,
        r.created_at,
        o.order_number,
        o.invoice_number,
        o.shipping_address,
        o.city,
        o.state,
        o.pincode,
        o.payment_method,
        o.payment_status,
        o.upi_reference,
        o.order_status,
        o.total_inr,
        o.invoice_html,
        o.email_status,
        (select eo.id from public.email_outbox eo where eo.order_id = o.id order by eo.created_at desc limit 1) as outbox_id
      from public.perfume_custom_requests r
      left join public.orders o on o.id = r.order_id
      order by r.created_at desc
    ) q
  ), '[]'::jsonb);
end
$$;

grant execute on function public.admin_list_personalised_orders() to authenticated;

create or replace function public.admin_update_personalised_order(
  p_request_id uuid,
  p_request_status text,
  p_order_status text,
  p_payment_status text,
  p_quoted_price_inr numeric,
  p_staff_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_req public.perfume_custom_requests%rowtype;
  v_ord public.orders%rowtype;
  v_invoice_html text;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  update public.perfume_custom_requests
  set request_status = p_request_status,
      quoted_price_inr = greatest(1, coalesce(p_quoted_price_inr, quoted_price_inr)),
      staff_notes = p_staff_notes
  where id = p_request_id
  returning * into v_req;

  if v_req.id is null then
    raise exception 'Custom request not found';
  end if;

  if v_req.order_id is not null then
    select * into v_ord from public.orders where id = v_req.order_id;
    if v_ord.id is not null then
      v_invoice_html := public.build_custom_perfume_invoice_html(
        v_req.request_ref, v_ord.order_number, v_ord.invoice_number, v_ord.created_at,
        v_ord.customer_name, v_ord.customer_email, v_ord.customer_phone,
        v_ord.shipping_address, v_ord.city, v_ord.state, v_ord.pincode,
        v_ord.payment_method, p_payment_status, v_ord.upi_reference,
        v_req.families, v_req.fragrance_character, v_req.preferred_notes, v_req.notes_to_avoid,
        v_req.intensity, v_req.occasion, v_req.bottle_size_ml, v_req.bottle_label,
        v_req.packaging, v_req.additional_instructions, v_req.quoted_price_inr
      );

      update public.orders
      set order_status = p_order_status,
          payment_status = p_payment_status,
          subtotal_inr = v_req.quoted_price_inr,
          total_inr = v_req.quoted_price_inr,
          invoice_html = v_invoice_html,
          notes = coalesce(p_staff_notes, notes)
      where id = v_ord.id;

      update public.order_items
      set unit_price_inr = v_req.quoted_price_inr,
          line_total_inr = v_req.quoted_price_inr
      where order_id = v_ord.id;
    end if;
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'custom_perfume.updated',
    'perfume_custom_requests',
    p_request_id::text,
    'Updated bespoke request ' || v_req.request_ref || ' -> ' || p_request_status || ' (₹' || to_char(v_req.quoted_price_inr, 'FM9,99,990') || ')',
    jsonb_build_object(
      'request_status', p_request_status,
      'order_status', p_order_status,
      'payment_status', p_payment_status,
      'quoted_price_inr', v_req.quoted_price_inr
    )
  );

  return jsonb_build_object('ok', true);
end
$$;

grant execute on function public.admin_update_personalised_order(uuid, text, text, text, numeric, text) to authenticated;

create or replace function public.admin_save_custom_perfume_sizes(p_sizes jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  for v_row in select * from jsonb_array_elements(coalesce(p_sizes, '[]'::jsonb))
  loop
    update public.custom_perfume_sizes
    set price_inr = greatest(1, coalesce((v_row ->> 'price_inr')::numeric, price_inr)),
        is_available = coalesce((v_row ->> 'is_available')::boolean, is_available),
        is_provisional = coalesce((v_row ->> 'is_provisional')::boolean, is_provisional),
        availability_note = coalesce(nullif(btrim(v_row ->> 'availability_note'), ''), availability_note)
    where size_ml = (v_row ->> 'size_ml')::integer;
  end loop;

  return jsonb_build_object('ok', true);
end
$$;

grant execute on function public.admin_save_custom_perfume_sizes(jsonb) to authenticated;




-- ── Migration: 20261113000400_product_images_bucket.sql ───────────────────────────────────
-- ── Make My Perfume: Storage bucket for product images ──────────────────────
-- Creates the public 'product-images' bucket for perfume bottles, packaging, and
-- notes photography with full RLS policies for public view and admin uploads.

-- 1. Create the bucket in storage.buckets if it does not already exist
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'product-images',
  'product-images',
  true,
  10485760, -- 10MB limit
  array['image/jpeg', 'image/png', 'image/webp', 'image/avif', 'image/gif']
)
on conflict (id) do update set
  public = true,
  file_size_limit = 10485760,
  allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp', 'image/avif', 'image/gif'];

-- 2. Storage RLS Policies
-- Allow anyone (public, anon, authenticated) to view images in 'product-images'
drop policy if exists "Public Access to product-images" on storage.objects;
create policy "Public Access to product-images"
  on storage.objects for select
  using (bucket_id = 'product-images');

-- Allow authenticated users and service role (and authorized admin clients) to upload
drop policy if exists "Allow upload to product-images" on storage.objects;
create policy "Allow upload to product-images"
  on storage.objects for insert
  with check (bucket_id = 'product-images');

-- Allow updating objects in product-images
drop policy if exists "Allow update to product-images" on storage.objects;
create policy "Allow update to product-images"
  on storage.objects for update
  using (bucket_id = 'product-images');

-- Allow deleting objects from product-images
drop policy if exists "Allow delete from product-images" on storage.objects;
create policy "Allow delete from product-images"
  on storage.objects for delete
  using (bucket_id = 'product-images');

-- 3. Grants for anon and authenticated API roles on storage objects for product-images
grant select, insert, update, delete on table storage.objects to anon, authenticated;
grant select, insert, update, delete on table storage.buckets to anon, authenticated;




-- ── Migration: 20261124000100_orders_logistics_tracking.sql ───────────────────────────────────
-- ==============================================================================
-- Make My Perfume: Logistics & Order Tracking Schema Extension
-- Migration: 20261124000100_orders_logistics_tracking.sql
-- Additive & Idempotent. Extends orders and custom perfume requests with
-- complete logistics, courier tracking metadata, admin fulfillment RPCs,
-- and public order tracking capabilities.
-- ==============================================================================

-- ── 1. Add logistics tracking columns to public.orders ───────────────────────
alter table public.orders
  add column if not exists courier_name text,
  add column if not exists tracking_number text,
  add column if not exists tracking_url text,
  add column if not exists shipped_at timestamptz,
  add column if not exists estimated_delivery_at timestamptz,
  add column if not exists shipping_status text default 'unfulfilled';

alter table public.orders
  drop constraint if exists orders_shipping_status_check;

alter table public.orders
  add constraint orders_shipping_status_check
  check (shipping_status in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto'));

update public.orders
set shipping_status = 'unfulfilled'
where shipping_status is null;

create index if not exists orders_shipping_status_idx
  on public.orders (shipping_status);

create index if not exists orders_tracking_number_idx
  on public.orders (tracking_number)
  where tracking_number is not null;

-- ── 2. Add logistics tracking columns to public.perfume_custom_requests ───────
alter table public.perfume_custom_requests
  add column if not exists courier_name text,
  add column if not exists tracking_number text,
  add column if not exists tracking_url text,
  add column if not exists shipped_at timestamptz,
  add column if not exists estimated_delivery_at timestamptz,
  add column if not exists shipping_status text default 'unfulfilled';

alter table public.perfume_custom_requests
  drop constraint if exists perfume_custom_requests_shipping_status_check;

alter table public.perfume_custom_requests
  add constraint perfume_custom_requests_shipping_status_check
  check (shipping_status in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto'));

update public.perfume_custom_requests
set shipping_status = 'unfulfilled'
where shipping_status is null;

create index if not exists perfume_custom_requests_shipping_status_idx
  on public.perfume_custom_requests (shipping_status);

create index if not exists perfume_custom_requests_tracking_number_idx
  on public.perfume_custom_requests (tracking_number)
  where tracking_number is not null;

-- ── 3. Admin Order Fulfillment & Logistics RPC ───────────────────────────────
create or replace function public.admin_update_order_shipping(
  p_order_id uuid,
  p_courier text default null,
  p_tracking_number text default null,
  p_tracking_url text default null,
  p_shipping_status text default null,
  p_estimated_delivery timestamptz default null,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_order public.orders%rowtype;
  v_new_shipping_status text;
  v_new_order_status text;
  v_shipped_at timestamptz;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found';
  end if;

  v_new_shipping_status := coalesce(nullif(btrim(p_shipping_status), ''), v_order.shipping_status, 'unfulfilled');

  if v_new_shipping_status not in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto') then
    raise exception 'Invalid shipping status: %', v_new_shipping_status;
  end if;

  v_new_order_status := case
    when v_new_shipping_status in ('in_transit', 'out_for_delivery') then 'shipped'
    when v_new_shipping_status = 'delivered' then 'delivered'
    else v_order.order_status
  end;

  v_shipped_at := case
    when v_new_shipping_status in ('in_transit', 'out_for_delivery', 'delivered') and v_order.shipped_at is null then now()
    else v_order.shipped_at
  end;

  update public.orders
  set
    courier_name = coalesce(p_courier, courier_name),
    tracking_number = coalesce(p_tracking_number, tracking_number),
    tracking_url = coalesce(p_tracking_url, tracking_url),
    shipping_status = v_new_shipping_status,
    order_status = v_new_order_status,
    shipped_at = v_shipped_at,
    estimated_delivery_at = coalesce(p_estimated_delivery, estimated_delivery_at),
    notes = case
      when p_notes is not null and length(btrim(p_notes)) > 0 then
        case
          when notes is null or length(btrim(notes)) = 0 then btrim(p_notes)
          else notes || E'\n' || btrim(p_notes)
        end
      else notes
    end
  where id = p_order_id
  returning * into v_order;

  -- Synchronize linked custom perfume request if present
  update public.perfume_custom_requests
  set
    courier_name = v_order.courier_name,
    tracking_number = v_order.tracking_number,
    tracking_url = v_order.tracking_url,
    shipping_status = v_order.shipping_status,
    shipped_at = v_order.shipped_at,
    estimated_delivery_at = v_order.estimated_delivery_at,
    staff_notes = case
      when p_notes is not null and length(btrim(p_notes)) > 0 then
        case
          when staff_notes is null or length(btrim(staff_notes)) = 0 then btrim(p_notes)
          else staff_notes || E'\n' || btrim(p_notes)
        end
      else staff_notes
    end
  where order_id = p_order_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'order.shipping_updated',
    'order',
    p_order_id::text,
    'Order ' || v_order.order_number || ' fulfillment updated -> shipping: ' || v_order.shipping_status || ', courier: ' || coalesce(v_order.courier_name, 'N/A') || ', tracking: ' || coalesce(v_order.tracking_number, 'N/A'),
    jsonb_build_object(
      'order_id', p_order_id,
      'order_number', v_order.order_number,
      'courier_name', v_order.courier_name,
      'tracking_number', v_order.tracking_number,
      'tracking_url', v_order.tracking_url,
      'shipping_status', v_order.shipping_status,
      'order_status', v_order.order_status,
      'shipped_at', v_order.shipped_at,
      'estimated_delivery_at', v_order.estimated_delivery_at,
      'notes', p_notes
    )
  );

  return jsonb_build_object(
    'ok', true,
    'order_id', v_order.id,
    'order_number', v_order.order_number,
    'shipping_status', v_order.shipping_status,
    'order_status', v_order.order_status
  );
end;
$$;

revoke all on function public.admin_update_order_shipping(uuid, text, text, text, text, timestamptz, text) from public;
grant execute on function public.admin_update_order_shipping(uuid, text, text, text, text, timestamptz, text) to authenticated;

-- ── 4. Admin Bespoke Custom Perfume Fulfillment & Logistics RPC ──────────────
create or replace function public.admin_update_custom_order_shipping(
  p_order_id uuid,
  p_courier text default null,
  p_tracking_number text default null,
  p_tracking_url text default null,
  p_shipping_status text default null,
  p_estimated_delivery timestamptz default null,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_req public.perfume_custom_requests%rowtype;
  v_ord public.orders%rowtype;
  v_new_shipping_status text;
  v_new_order_status text;
  v_shipped_at timestamptz;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  select * into v_req
  from public.perfume_custom_requests
  where id = p_order_id or order_id = p_order_id
  limit 1
  for update;

  if not found then
    raise exception 'Custom perfume request not found';
  end if;

  v_new_shipping_status := coalesce(nullif(btrim(p_shipping_status), ''), v_req.shipping_status, 'unfulfilled');

  if v_new_shipping_status not in ('unfulfilled', 'label_created', 'in_transit', 'out_for_delivery', 'delivered', 'failed_attempt', 'rto') then
    raise exception 'Invalid shipping status: %', v_new_shipping_status;
  end if;

  v_shipped_at := case
    when v_new_shipping_status in ('in_transit', 'out_for_delivery', 'delivered') and v_req.shipped_at is null then now()
    else v_req.shipped_at
  end;

  update public.perfume_custom_requests
  set
    courier_name = coalesce(p_courier, courier_name),
    tracking_number = coalesce(p_tracking_number, tracking_number),
    tracking_url = coalesce(p_tracking_url, tracking_url),
    shipping_status = v_new_shipping_status,
    shipped_at = v_shipped_at,
    estimated_delivery_at = coalesce(p_estimated_delivery, estimated_delivery_at),
    staff_notes = case
      when p_notes is not null and length(btrim(p_notes)) > 0 then
        case
          when staff_notes is null or length(btrim(staff_notes)) = 0 then btrim(p_notes)
          else staff_notes || E'\n' || btrim(p_notes)
        end
      else staff_notes
    end
  where id = v_req.id
  returning * into v_req;

  -- Synchronize linked order if exists
  if v_req.order_id is not null then
    select * into v_ord from public.orders where id = v_req.order_id for update;
    if found then
      v_new_order_status := case
        when v_new_shipping_status in ('in_transit', 'out_for_delivery') then 'shipped'
        when v_new_shipping_status = 'delivered' then 'delivered'
        else v_ord.order_status
      end;

      update public.orders
      set
        courier_name = v_req.courier_name,
        tracking_number = v_req.tracking_number,
        tracking_url = v_req.tracking_url,
        shipping_status = v_new_shipping_status,
        order_status = v_new_order_status,
        shipped_at = v_shipped_at,
        estimated_delivery_at = coalesce(p_estimated_delivery, estimated_delivery_at),
        notes = case
          when p_notes is not null and length(btrim(p_notes)) > 0 then
            case
              when notes is null or length(btrim(notes)) = 0 then btrim(p_notes)
              else notes || E'\n' || btrim(p_notes)
            end
          else notes
        end
      where id = v_ord.id;
    end if;
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'custom_perfume.shipping_updated',
    'perfume_custom_requests',
    v_req.id::text,
    'Bespoke perfume ' || v_req.request_ref || ' fulfillment updated -> shipping: ' || v_req.shipping_status || ', courier: ' || coalesce(v_req.courier_name, 'N/A') || ', tracking: ' || coalesce(v_req.tracking_number, 'N/A'),
    jsonb_build_object(
      'request_id', v_req.id,
      'request_ref', v_req.request_ref,
      'order_id', v_req.order_id,
      'courier_name', v_req.courier_name,
      'tracking_number', v_req.tracking_number,
      'tracking_url', v_req.tracking_url,
      'shipping_status', v_req.shipping_status,
      'shipped_at', v_req.shipped_at,
      'estimated_delivery_at', v_req.estimated_delivery_at,
      'notes', p_notes
    )
  );

  return jsonb_build_object(
    'ok', true,
    'request_id', v_req.id,
    'request_ref', v_req.request_ref,
    'shipping_status', v_req.shipping_status
  );
end;
$$;

revoke all on function public.admin_update_custom_order_shipping(uuid, text, text, text, text, timestamptz, text) from public;
grant execute on function public.admin_update_custom_order_shipping(uuid, text, text, text, text, timestamptz, text) to authenticated;

-- ── 5. Public Order Tracking RPC (Sanitized, No Auth Required) ───────────────
create or replace function public.track_order_public(
  p_order_number text,
  p_contact text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_num text := upper(btrim(coalesce(p_order_number, '')));
  v_contact text := btrim(coalesce(p_contact, ''));
  v_email text := lower(v_contact);
  v_digits text := regexp_replace(v_contact, '[^0-9]', '', 'g');
  v_res jsonb;
begin
  if v_num = '' or v_contact = '' then
    return null;
  end if;

  -- 1. Try matching against public.orders (and linked custom perfume request)
  select jsonb_build_object(
    'order_number', o.order_number,
    'orderNumber', o.order_number,
    'created_at', o.created_at,
    'createdAt', o.created_at,
    'order_status', o.order_status,
    'orderStatus', o.order_status,
    'shipping_status', coalesce(o.shipping_status, 'unfulfilled'),
    'shippingStatus', coalesce(o.shipping_status, 'unfulfilled'),
    'courier_name', o.courier_name,
    'courierName', o.courier_name,
    'tracking_number', o.tracking_number,
    'trackingNumber', o.tracking_number,
    'tracking_url', o.tracking_url,
    'trackingUrl', o.tracking_url,
    'shipped_at', o.shipped_at,
    'shippedAt', o.shipped_at,
    'estimated_delivery_at', o.estimated_delivery_at,
    'estimatedDeliveryAt', o.estimated_delivery_at,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'product_name', oi.product_name,
        'productName', oi.product_name,
        'product_slug', oi.product_slug,
        'productSlug', oi.product_slug,
        'size_ml', oi.size_ml,
        'sizeMl', oi.size_ml,
        'quantity', oi.quantity,
        'collection', oi.collection
      ))
      from public.order_items oi
      where oi.order_id = o.id
    ), '[]'::jsonb)
  )
  into v_res
  from public.orders o
  left join public.perfume_custom_requests r on r.order_id = o.id
  where (
    upper(o.order_number) = v_num
    or upper(coalesce(r.request_ref, '')) = v_num
  )
  and (
    -- Email match on order or bespoke request
    (v_email like '%@%' and (lower(o.customer_email) = v_email or lower(coalesce(r.email, '')) = v_email))
    or
    -- Phone digit match (exact or last 10 digits match)
    (
      length(v_digits) >= 7 and (
        regexp_replace(o.customer_phone, '[^0-9]', '', 'g') = v_digits
        or (length(v_digits) >= 10 and length(regexp_replace(o.customer_phone, '[^0-9]', '', 'g')) >= 10
            and right(regexp_replace(o.customer_phone, '[^0-9]', '', 'g'), 10) = right(v_digits, 10))
        or (r.mobile_number is not null and regexp_replace(r.mobile_number, '[^0-9]', '', 'g') = v_digits)
        or (r.mobile_number is not null and length(v_digits) >= 10 and length(regexp_replace(r.mobile_number, '[^0-9]', '', 'g')) >= 10
            and right(regexp_replace(r.mobile_number, '[^0-9]', '', 'g'), 10) = right(v_digits, 10))
      )
    )
  )
  limit 1;

  if v_res is not null then
    return v_res;
  end if;

  -- 2. Fallback check for unlinked bespoke custom requests (pre-order consultation stage)
  select jsonb_build_object(
    'order_number', r.request_ref,
    'orderNumber', r.request_ref,
    'created_at', r.created_at,
    'createdAt', r.created_at,
    'order_status', r.request_status,
    'orderStatus', r.request_status,
    'shipping_status', coalesce(r.shipping_status, 'unfulfilled'),
    'shippingStatus', coalesce(r.shipping_status, 'unfulfilled'),
    'courier_name', r.courier_name,
    'courierName', r.courier_name,
    'tracking_number', r.tracking_number,
    'trackingNumber', r.tracking_number,
    'tracking_url', r.tracking_url,
    'trackingUrl', r.tracking_url,
    'shipped_at', r.shipped_at,
    'shippedAt', r.shipped_at,
    'estimated_delivery_at', r.estimated_delivery_at,
    'estimatedDeliveryAt', r.estimated_delivery_at,
    'items', jsonb_build_array(jsonb_build_object(
      'product_name', 'Bespoke Custom Perfume (' || array_to_string(r.families, ', ') || ')',
      'productName', 'Bespoke Custom Perfume (' || array_to_string(r.families, ', ') || ')',
      'size_ml', r.bottle_size_ml,
      'sizeMl', r.bottle_size_ml,
      'quantity', 1,
      'collection', 'Bespoke'
    ))
  )
  into v_res
  from public.perfume_custom_requests r
  where upper(r.request_ref) = v_num
  and (
    (v_email like '%@%' and lower(coalesce(r.email, '')) = v_email)
    or
    (
      length(v_digits) >= 7 and (
        regexp_replace(r.mobile_number, '[^0-9]', '', 'g') = v_digits
        or (length(v_digits) >= 10 and length(regexp_replace(r.mobile_number, '[^0-9]', '', 'g')) >= 10
            and right(regexp_replace(r.mobile_number, '[^0-9]', '', 'g'), 10) = right(v_digits, 10))
      )
    )
  )
  limit 1;

  return v_res;
end;
$$;

revoke all on function public.track_order_public(text, text) from public;
grant execute on function public.track_order_public(text, text) to anon, authenticated;

-- ── 6. Update admin_list_orders to include tracking metadata ─────────────────
create or replace function public.admin_list_orders()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;
  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select
        o.id,
        o.order_number,
        o.invoice_number,
        o.customer_name,
        o.customer_email,
        o.customer_phone,
        o.shipping_address,
        o.city,
        o.state,
        o.pincode,
        o.payment_method,
        o.payment_status,
        o.upi_reference,
        o.order_status,
        o.subtotal_inr,
        o.shipping_inr,
        o.total_inr,
        o.invoice_html,
        o.email_status,
        o.email_error,
        o.notes,
        o.created_at,
        o.updated_at,
        o.courier_name,
        o.tracking_number,
        o.tracking_url,
        o.shipped_at,
        o.estimated_delivery_at,
        coalesce(o.shipping_status, 'unfulfilled') as shipping_status,
        (select eo.id from public.email_outbox eo where eo.order_id = o.id order by eo.created_at desc limit 1) as outbox_id,
        coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', oi.id,
            'product_slug', oi.product_slug,
            'product_name', oi.product_name,
            'collection', oi.collection,
            'size_ml', oi.size_ml,
            'unit_price_inr', oi.unit_price_inr,
            'quantity', oi.quantity,
            'line_total_inr', oi.line_total_inr
          ))
          from public.order_items oi
          where oi.order_id = o.id
        ), '[]'::jsonb) as items
      from public.orders o
      order by o.created_at desc
    ) q
  ), '[]'::jsonb);
end;
$$;

grant execute on function public.admin_list_orders() to authenticated;

-- ── 7. Update admin_list_personalised_orders to include tracking metadata ───
create or replace function public.admin_list_personalised_orders()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;
  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select
        r.id,
        r.request_ref,
        r.order_id,
        r.full_name,
        r.mobile_number,
        r.email,
        r.families,
        r.fragrance_character,
        r.preferred_notes,
        r.notes_to_avoid,
        r.intensity,
        r.occasion,
        r.bottle_size_ml,
        r.bottle_label,
        r.packaging,
        r.additional_instructions,
        r.consent_accepted,
        r.consent_at,
        r.request_status,
        r.quoted_price_inr,
        r.staff_notes,
        r.created_at,
        coalesce(r.courier_name, o.courier_name) as courier_name,
        coalesce(r.tracking_number, o.tracking_number) as tracking_number,
        coalesce(r.tracking_url, o.tracking_url) as tracking_url,
        coalesce(r.shipped_at, o.shipped_at) as shipped_at,
        coalesce(r.estimated_delivery_at, o.estimated_delivery_at) as estimated_delivery_at,
        coalesce(r.shipping_status, o.shipping_status, 'unfulfilled') as shipping_status,
        o.order_number,
        o.invoice_number,
        o.shipping_address,
        o.city,
        o.state,
        o.pincode,
        o.payment_method,
        o.payment_status,
        o.upi_reference,
        o.order_status,
        o.total_inr,
        o.invoice_html,
        o.email_status,
        (select eo.id from public.email_outbox eo where eo.order_id = o.id order by eo.created_at desc limit 1) as outbox_id
      from public.perfume_custom_requests r
      left join public.orders o on o.id = r.order_id
      order by r.created_at desc
    ) q
  ), '[]'::jsonb);
end;
$$;

grant execute on function public.admin_list_personalised_orders() to authenticated;

-- ── 8. Update list_my_orders to include tracking metadata for customer portal ──
create or replace function public.list_my_orders()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
begin
  if v_uid is null then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'orderId', o.id,
        'orderNumber', o.order_number,
        'invoiceNumber', o.invoice_number,
        'customerName', o.customer_name,
        'customerEmail', o.customer_email,
        'paymentMethod', o.payment_method,
        'paymentStatus', o.payment_status,
        'orderStatus', o.order_status,
        'shippingStatus', coalesce(o.shipping_status, 'unfulfilled'),
        'courierName', o.courier_name,
        'trackingNumber', o.tracking_number,
        'trackingUrl', o.tracking_url,
        'shippedAt', o.shipped_at,
        'estimatedDeliveryAt', o.estimated_delivery_at,
        'courier_name', o.courier_name,
        'tracking_number', o.tracking_number,
        'tracking_url', o.tracking_url,
        'shipped_at', o.shipped_at,
        'estimated_delivery_at', o.estimated_delivery_at,
        'shipping_status', coalesce(o.shipping_status, 'unfulfilled'),
        'upiReference', o.upi_reference,
        'subtotalInr', o.subtotal_inr,
        'shippingInr', o.shipping_inr,
        'totalInr', o.total_inr,
        'createdAt', o.created_at,
        'invoiceHtml', coalesce(o.invoice_html, ''),
        'emailStatus', o.email_status,
        'items', coalesce((
          select jsonb_agg(
            jsonb_build_object(
              'product_slug', oi.product_slug,
              'product_name', oi.product_name,
              'collection', oi.collection,
              'size_ml', oi.size_ml,
              'unit_price_inr', oi.unit_price_inr,
              'quantity', oi.quantity,
              'line_total_inr', oi.line_total_inr
            )
          )
          from public.order_items oi
          where oi.order_id = o.id
        ), '[]'::jsonb)
      )
      order by o.created_at desc
    )
    from public.orders o
    where o.customer_user_id = v_uid
       or (o.customer_user_id is null and v_email is not null and lower(o.customer_email) = v_email)
  ), '[]'::jsonb);
end;
$$;

grant execute on function public.list_my_orders() to authenticated;



-- ── Migration: 20261127000100_inventory_locking_and_outbox_retry.sql ───────────────────────────────────
-- ==============================================================================
-- Make My Perfume: Inventory Concurrency Locking & Email Outbox Recovery
-- Migration: 20261127000100_inventory_locking_and_outbox_retry.sql
-- Additive & Idempotent.
-- 1. Hardens public.place_order() with row-level FOR UPDATE locking on
--    product_variants & inventory, plus strict stock quantity enforcement.
-- 2. Adds public.admin_list_email_outbox() for outbox monitoring & retries.
-- ==============================================================================

-- ── 1. Harden place_order() against overselling & concurrent stock races ──────
create or replace function public.place_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_name text := btrim(coalesce(p_payload ->> 'customerName', ''));
  v_email text := btrim(coalesce(p_payload ->> 'customerEmail', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'customerPhone', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_items_in jsonb := coalesce(p_payload -> 'items', '[]'::jsonb);
  v_item jsonb;
  v_resolved_items jsonb := '[]'::jsonb;
  v_product_id uuid;
  v_variant_id uuid;
  v_variant_sku text;
  v_size_ml integer;
  v_qty integer;
  v_unit_price numeric(10, 2);
  v_line_total numeric(10, 2);
  v_subtotal numeric(10, 2) := 0;
  v_shipping numeric(10, 2) := 0;
  v_total numeric(10, 2);
  v_order_id uuid;
  v_outbox_id uuid;
  v_order_num text;
  v_inv_num text;
  v_payment_status text;
  v_now timestamptz := now();
  v_invoice_html text;
  v_item_slug text;
  v_item_name text;
  v_item_collection text;
  v_avail text;
  v_inv_qty integer;
  v_inv_avail text;
  v_eff_avail text;
  v_next_qty integer;
begin
  if v_uid is null then
    raise exception 'Please sign in or create an account to place an order.';
  end if;
  if length(v_name) < 2 then raise exception 'Full name is required'; end if;
  if v_email !~* '^\S+@\S+\.\S+$' then raise exception 'Valid email address is required for invoice delivery'; end if;
  if length(regexp_replace(v_phone, '[^0-9]', '', 'g')) < 10 then raise exception 'Valid 10-digit mobile number is required'; end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then raise exception 'Complete shipping address is required'; end if;
  if v_pincode !~ '^[1-9][0-9]{5}$' then raise exception 'Valid 6-digit PIN code is required'; end if;
  if v_payment_method not in ('cod', 'upi') then raise exception 'Select COD or UPI payment method'; end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid UPI transaction reference / UTR number';
  end if;
  if jsonb_typeof(v_items_in) <> 'array' or jsonb_array_length(v_items_in) = 0 then
    raise exception 'Order must contain at least one fragrance';
  end if;

  for v_item in select * from jsonb_array_elements(v_items_in)
  loop
    v_item_slug := btrim(coalesce(v_item ->> 'slug', ''));
    v_item_name := btrim(coalesce(v_item ->> 'name', ''));
    v_item_collection := btrim(coalesce(v_item ->> 'collection', ''));
    v_size_ml := greatest(1, coalesce((v_item ->> 'sizeMl')::integer, 50));
    v_qty := greatest(1, least(20, coalesce((v_item ->> 'qty')::integer, 1)));
    v_unit_price := coalesce((v_item ->> 'unitPrice')::numeric, 0);
    v_product_id := null;
    v_variant_id := null;
    v_variant_sku := nullif(btrim(coalesce(v_item ->> 'sku', '')), '');
    v_inv_qty := null;
    v_inv_avail := null;

    -- Lock the active variant row first so concurrent checkouts serialize cleanly
    select p.id, v.id, v.sku, v.price_inr, p.title, p.availability
      into v_product_id, v_variant_id, v_variant_sku, v_unit_price, v_item_name, v_avail
    from public.products p
    join public.product_variants v on v.product_id = p.id
    where p.status = 'published'
      and v.is_active
      and (
        (v_variant_sku is not null and v.sku = v_variant_sku)
        or (p.slug = v_item_slug and v.size_ml = v_size_ml)
      )
    order by v.id
    limit 1
    for update of v;

    if v_product_id is not null then
      -- Lock corresponding inventory row before checking quantity
      select i.quantity, i.availability
        into v_inv_qty, v_inv_avail
      from public.inventory i
      where i.variant_id = v_variant_id
      for update;

      v_eff_avail := coalesce(nullif(v_inv_avail, 'unknown'), v_avail, 'unknown');
      if v_eff_avail = 'out_of_stock' then
        raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
      end if;

      if v_inv_qty is not null then
        if v_inv_qty < v_qty then
          if v_inv_qty <= 0 then
            raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
          end if;
          raise exception 'Only % unit(s) of % (% ml) left in stock', v_inv_qty, v_item_name, v_size_ml;
        end if;

        v_next_qty := v_inv_qty - v_qty;

        update public.inventory
        set quantity = v_next_qty,
            availability = case
              when v_next_qty <= 0 then 'out_of_stock'
              when v_next_qty <= 5 then 'low_stock'
              else 'in_stock'
            end,
            updated_at = v_now
        where variant_id = v_variant_id;
      end if;

      update public.products
      set popularity_score = popularity_score + v_qty
      where id = v_product_id;
    else
      if v_unit_price <= 0 or length(v_item_name) = 0 or length(v_item_slug) = 0 then
        raise exception 'Invalid line item: %', coalesce(nullif(v_item_name, ''), 'unknown');
      end if;
    end if;

    v_line_total := v_unit_price * v_qty;
    v_subtotal := v_subtotal + v_line_total;

    v_resolved_items := v_resolved_items || jsonb_build_object(
      'product_id', v_product_id,
      'variant_sku', v_variant_sku,
      'product_slug', v_item_slug,
      'product_name', v_item_name,
      'collection', v_item_collection,
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', v_qty,
      'line_total_inr', v_line_total
    );
  end loop;

  v_total := v_subtotal + v_shipping;
  v_order_num := 'MMP-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_payment_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_invoice_html(
    v_order_num, v_inv_num, v_now, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref,
    v_resolved_items, v_subtotal, v_shipping, v_total
  );

  insert into public.orders (
    customer_user_id, order_number, invoice_number, customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, created_at
  ) values (
    v_uid, v_order_num, v_inv_num, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref, 'placed',
    v_subtotal, v_shipping, v_total, v_invoice_html, 'pending', v_now
  )
  returning id into v_order_id;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  )
  select
    v_order_id,
    nullif(x ->> 'product_id', '')::uuid,
    nullif(x ->> 'variant_sku', ''),
    x ->> 'product_slug',
    x ->> 'product_name',
    nullif(x ->> 'collection', ''),
    (x ->> 'size_ml')::integer,
    (x ->> 'unit_price_inr')::numeric,
    (x ->> 'quantity')::integer,
    (x ->> 'line_total_inr')::numeric
  from jsonb_array_elements(v_resolved_items) as x;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Order Confirmed (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'order.placed',
    'order',
    v_order_id::text,
    'Order ' || v_order_num || ' placed via ' || upper(v_payment_method) || ' for ₹' || to_char(v_total, 'FM9,99,990'),
    jsonb_build_object(
      'customer_user_id', v_uid,
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'payment_method', v_payment_method,
      'upi_reference', v_upi_ref,
      'total_inr', v_total,
      'item_count', jsonb_array_length(v_resolved_items)
    )
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_payment_status,
    'order_status', 'placed',
    'subtotal_inr', v_subtotal,
    'shipping_inr', v_shipping,
    'total_inr', v_total,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', v_resolved_items
  );
end
$$;

grant execute on function public.place_order(jsonb) to authenticated;

-- ── 2. Admin Email Outbox Diagnostic & Recovery RPC ───────────────────────────
create or replace function public.admin_list_email_outbox(
  p_status text default null,
  p_limit integer default 100
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  return coalesce((
    select jsonb_agg(row_to_json(q)::jsonb)
    from (
      select
        eo.id,
        eo.order_id,
        o.order_number,
        o.invoice_number,
        o.customer_name,
        eo.recipient_email,
        eo.subject,
        eo.provider,
        eo.status,
        eo.provider_message_id,
        eo.error_message,
        eo.created_at,
        eo.sent_at
      from public.email_outbox eo
      join public.orders o on o.id = eo.order_id
      where (
        p_status is null
        or p_status = 'all'
        or (p_status = 'attention' and eo.status in ('pending', 'failed', 'queued_no_provider'))
        or eo.status = p_status
      )
      order by eo.created_at desc
      limit greatest(1, least(coalesce(p_limit, 100), 250))
    ) q
  ), '[]'::jsonb);
end
$$;

grant execute on function public.admin_list_email_outbox(text, integer) to authenticated;



-- ── Migration: 20261128000100_razorpay_payments_and_admin_lockdown.sql ───────────────────────────────────
-- ==============================================================================
-- Make My Perfume: Razorpay Payment Gateway, Admin Lockdown & Batch Publish
-- Migration: 20261128000100_razorpay_payments_and_admin_lockdown.sql
-- Additive & Idempotent.
-- 1. Adds app_settings & hardens claim_initial_admin() against public takeover
--    when initial_admin_email is configured, plus service-only admin_seed_owner().
-- 2. Adds payment_transactions ledger with UNIQUE(gateway_payment_id) replay guard
--    and extends orders / RPCs to support verified 'razorpay' checkout alongside COD & UPI.
-- 3. Adds admin_approve_product_images() and admin_batch_publish_products() for
--    Phase 4 controlled batch publishing.
-- ==============================================================================

-- ── 1. Internal operational settings & Admin Takeover Lockdown ─────────────────
create table if not exists public.app_settings (
  key text primary key,
  value text not null,
  updated_at timestamptz not null default now()
);

alter table public.app_settings enable row level security;
revoke all on public.app_settings from anon, authenticated;

create or replace function public.admin_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  claims jsonb := public.current_jwt_claims();
  v_uid text := nullif(claims ->> 'sub', '');
  v_email text := lower(nullif(claims ->> 'email', ''));
  v_lock_email text;
begin
  select nullif(btrim(value), '') into v_lock_email
  from public.app_settings
  where key = 'initial_admin_email';

  v_lock_email := coalesce(v_lock_email, nullif(btrim(current_setting('app.initial_admin_email', true)), ''));

  return jsonb_build_object(
    'authenticated', v_uid is not null,
    'is_admin', public.is_admin(),
    'has_any_admin', exists (select 1 from public.admin_users where is_active),
    'email', v_email,
    'initial_admin_locked', v_lock_email is not null
  );
end
$$;

grant execute on function public.admin_status() to anon, authenticated;

create or replace function public.claim_initial_admin()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  claims jsonb := public.current_jwt_claims();
  v_uid uuid;
  v_email text := lower(nullif(claims ->> 'email', ''));
  v_lock_email text;
  v_claim_disabled text;
begin
  begin
    v_uid := nullif(claims ->> 'sub', '')::uuid;
  exception when others then
    v_uid := null;
  end;
  if v_uid is null or v_email is null then
    raise exception 'Sign in first to claim admin access';
  end if;
  if exists (select 1 from public.admin_users where is_active) then
    raise exception 'An admin already exists. Ask an existing admin to grant access.';
  end if;

  select nullif(btrim(value), '') into v_claim_disabled
  from public.app_settings where key = 'admin_claim_disabled';
  if lower(coalesce(v_claim_disabled, '')) = 'true' then
    raise exception 'Forbidden: Public initial admin claim is disabled. Seed owner via CLI.';
  end if;

  select nullif(lower(btrim(value)), '') into v_lock_email
  from public.app_settings where key = 'initial_admin_email';
  v_lock_email := coalesce(v_lock_email, nullif(lower(btrim(current_setting('app.initial_admin_email', true))), ''));

  if v_lock_email is not null and v_lock_email <> v_email then
    raise exception 'Forbidden: Initial admin claim is locked to the designated owner email.';
  end if;

  insert into public.admin_users (user_id, email, role, is_active)
  values (v_uid, v_email, 'owner', true)
  on conflict (email) do update set
    user_id = excluded.user_id,
    role = 'owner',
    is_active = true;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_email, 'admin.claimed', 'auth', v_uid::text, 'Initial owner admin access claimed by ' || v_email);

  return jsonb_build_object('ok', true, 'email', v_email);
end
$$;

grant execute on function public.claim_initial_admin() to authenticated;

create or replace function public.admin_seed_owner(p_email text, p_lock_claim boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_target text := lower(btrim(coalesce(p_email, '')));
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required to seed initial admin owner';
  end if;
  if v_target !~* '^\S+@\S+\.\S+$' then
    raise exception 'Valid owner email is required';
  end if;

  insert into public.admin_users (email, role, is_active)
  values (v_target, 'owner', true)
  on conflict (email) do update set
    role = 'owner',
    is_active = true,
    updated_at = now();

  if p_lock_claim then
    insert into public.app_settings (key, value, updated_at)
    values ('initial_admin_email', v_target, now())
    on conflict (key) do update set
      value = excluded.value,
      updated_at = now();
  end if;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('system', v_target, 'admin.seeded', 'auth', v_target, 'Root owner pre-registered via service CLI: ' || v_target);

  return jsonb_build_object('ok', true, 'email', v_target, 'locked', p_lock_claim);
end
$$;

revoke all on function public.admin_seed_owner(text, boolean) from public, anon, authenticated;

-- ── 2. Automated Payment Gateway Ledger & Order Extension ─────────────────────
alter table public.orders
  add column if not exists gateway_order_id text;

alter table public.orders
  drop constraint if exists orders_payment_method_check;

alter table public.orders
  add constraint orders_payment_method_check
  check (payment_method in ('cod', 'upi', 'razorpay'));

create table if not exists public.payment_transactions (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete cascade,
  gateway text not null default 'razorpay' check (gateway in ('razorpay', 'cashfree')),
  gateway_order_id text not null,
  gateway_payment_id text not null unique,
  gateway_signature text,
  amount_paise integer not null check (amount_paise > 0),
  currency text not null default 'INR',
  status text not null check (status in ('created', 'authorized', 'captured', 'paid', 'failed', 'refunded')),
  raw_payload jsonb not null default '{}'::jsonb,
  verified_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create index if not exists payment_transactions_order_idx on public.payment_transactions (order_id);
create index if not exists payment_transactions_gateway_order_idx on public.payment_transactions (gateway_order_id);

alter table public.payment_transactions enable row level security;
revoke all on public.payment_transactions from anon, authenticated;
grant select on public.payment_transactions to authenticated;

drop policy if exists "customers read own payment transactions" on public.payment_transactions;
create policy "customers read own payment transactions" on public.payment_transactions
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.orders o
      where o.id = order_id and o.customer_user_id = auth.uid()
    )
  );

create or replace function public.build_invoice_html(
  p_order_number text,
  p_invoice_number text,
  p_created_at timestamptz,
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_address text,
  p_city text,
  p_state text,
  p_pincode text,
  p_payment_method text,
  p_payment_status text,
  p_upi_reference text,
  p_items jsonb,
  p_subtotal numeric,
  p_shipping numeric,
  p_total numeric
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rows text := '';
  v_item jsonb;
  v_pay_label text;
begin
  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_rows := v_rows || format(
      '<tr><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;">%s (%s ml)</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:center;">%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td></tr>',
      replace(replace(coalesce(v_item ->> 'product_name', ''), '<', '&lt;'), '>', '&gt;'),
      coalesce((v_item ->> 'size_ml'), '50'),
      coalesce((v_item ->> 'quantity'), '1'),
      to_char(coalesce((v_item ->> 'unit_price_inr')::numeric, 0), 'FM9,99,990'),
      to_char(coalesce((v_item ->> 'line_total_inr')::numeric, 0), 'FM9,99,990')
    );
  end loop;

  v_pay_label := case
    when p_payment_method = 'upi' then 'UPI (' || coalesce(p_upi_reference, 'UTR Pending') || ')'
    when p_payment_method = 'razorpay' then 'Online Payment (Razorpay)'
    else 'Cash on Delivery (COD)'
  end;

  return format(
    '<!doctype html><html><body style="margin:0;padding:24px;background:#F1EDE6;color:#1A1612;font-family:Georgia,serif;">'
    || '<div style="max-width:640px;margin:0 auto;background:#FAF8F4;border:1px solid #D6CEC1;border-radius:16px;overflow:hidden;">'
    || '<div style="background:#14110E;color:#F2E8D5;padding:24px 28px;">'
    || '<p style="margin:0;font-size:11px;letter-spacing:0.2em;text-transform:uppercase;color:#D5A35D;">Make My Perfume &middot; Official Order Invoice</p>'
    || '<h1 style="margin:8px 0 0;font-size:26px;font-weight:500;">Thank you for your order, %s</h1>'
    || '</div>'
    || '<div style="padding:24px 28px;font-family:Arial,sans-serif;font-size:14px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;"><strong>Order Number:</strong> %s &nbsp;|&nbsp; <strong>Invoice:</strong> %s<br/>'
    || '<strong>Date:</strong> %s &nbsp;|&nbsp; <strong>Payment:</strong> %s (%s)</p>'
    || '<p style="margin:0 0 20px;padding:12px 14px;background:#F1EDE6;border-radius:8px;"><strong>Shipping To:</strong><br/>%s<br/>%s, %s &ndash; %s<br/>Phone: %s &middot; Email: %s</p>'
    || '<table style="width:100%%;border-collapse:collapse;margin-bottom:20px;">'
    || '<thead><tr style="border-bottom:2px solid #1A1612;text-align:left;font-size:12px;text-transform:uppercase;letter-spacing:0.08em;">'
    || '<th style="padding:8px;">Fragrance</th><th style="padding:8px;text-align:center;">Qty</th><th style="padding:8px;text-align:right;">Price</th><th style="padding:8px;text-align:right;">Total</th>'
    || '</tr></thead><tbody>%s</tbody></table>'
    || '<div style="text-align:right;font-size:15px;">'
    || '<div>Subtotal: <strong>&#8377;%s</strong></div>'
    || '<div>Shipping: <strong>%s</strong></div>'
    || '<div style="margin-top:6px;font-size:18px;color:#7A5A22;">Grand Total: <strong>&#8377;%s</strong></div>'
    || '</div>'
    || '<p style="margin:24px 0 0;font-size:12px;color:#5E554B;">Questions? Reply to hello@makemyperfume.in &middot; Make My Perfume</p>'
    || '</div></div></body></html>',
    replace(replace(p_customer_name, '<', '&lt;'), '>', '&gt;'),
    p_order_number,
    p_invoice_number,
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    replace(replace(v_pay_label, '<', '&lt;'), '>', '&gt;'),
    replace(p_payment_status, '_', ' '),
    replace(replace(p_address, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_city, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_state, '<', '&lt;'), '>', '&gt;'),
    p_pincode,
    replace(replace(p_customer_phone, '<', '&lt;'), '>', '&gt;'),
    replace(replace(p_customer_email, '<', '&lt;'), '>', '&gt;'),
    v_rows,
    to_char(p_subtotal, 'FM9,99,990'),
    case when p_shipping = 0 then 'Complimentary' else '&#8377;' || to_char(p_shipping, 'FM9,99,990') end,
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

-- Extend place_order() to allow 'razorpay' while keeping FOR UPDATE inventory locks
create or replace function public.place_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_name text := btrim(coalesce(p_payload ->> 'customerName', ''));
  v_email text := btrim(coalesce(p_payload ->> 'customerEmail', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'customerPhone', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_items_in jsonb := coalesce(p_payload -> 'items', '[]'::jsonb);
  v_item jsonb;
  v_resolved_items jsonb := '[]'::jsonb;
  v_product_id uuid;
  v_variant_id uuid;
  v_variant_sku text;
  v_size_ml integer;
  v_qty integer;
  v_unit_price numeric(10, 2);
  v_line_total numeric(10, 2);
  v_subtotal numeric(10, 2) := 0;
  v_shipping numeric(10, 2) := 0;
  v_total numeric(10, 2);
  v_order_id uuid;
  v_outbox_id uuid;
  v_order_num text;
  v_inv_num text;
  v_payment_status text;
  v_now timestamptz := now();
  v_invoice_html text;
  v_item_slug text;
  v_item_name text;
  v_item_collection text;
  v_avail text;
  v_inv_qty integer;
  v_inv_avail text;
  v_eff_avail text;
  v_next_qty integer;
begin
  if v_uid is null then
    raise exception 'Please sign in or create an account to place an order.';
  end if;
  if length(v_name) < 2 then raise exception 'Full name is required'; end if;
  if v_email !~* '^\S+@\S+\.\S+$' then raise exception 'Valid email address is required for invoice delivery'; end if;
  if length(regexp_replace(v_phone, '[^0-9]', '', 'g')) < 10 then raise exception 'Valid 10-digit mobile number is required'; end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then raise exception 'Complete shipping address is required'; end if;
  if v_pincode !~ '^[1-9][0-9]{5}$' then raise exception 'Valid 6-digit PIN code is required'; end if;
  if v_payment_method not in ('cod', 'upi', 'razorpay') then raise exception 'Select COD, UPI, or Razorpay payment method'; end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid UPI transaction reference / UTR number';
  end if;
  if jsonb_typeof(v_items_in) <> 'array' or jsonb_array_length(v_items_in) = 0 then
    raise exception 'Order must contain at least one fragrance';
  end if;

  for v_item in select * from jsonb_array_elements(v_items_in)
  loop
    v_item_slug := btrim(coalesce(v_item ->> 'slug', ''));
    v_item_name := btrim(coalesce(v_item ->> 'name', ''));
    v_item_collection := btrim(coalesce(v_item ->> 'collection', ''));
    v_size_ml := greatest(1, coalesce((v_item ->> 'sizeMl')::integer, 50));
    v_qty := greatest(1, least(20, coalesce((v_item ->> 'qty')::integer, 1)));
    v_unit_price := coalesce((v_item ->> 'unitPrice')::numeric, 0);
    v_product_id := null;
    v_variant_id := null;
    v_variant_sku := nullif(btrim(coalesce(v_item ->> 'sku', '')), '');
    v_inv_qty := null;
    v_inv_avail := null;

    select p.id, v.id, v.sku, v.price_inr, p.title, p.availability
      into v_product_id, v_variant_id, v_variant_sku, v_unit_price, v_item_name, v_avail
    from public.products p
    join public.product_variants v on v.product_id = p.id
    where p.status = 'published'
      and v.is_active
      and (
        (v_variant_sku is not null and v.sku = v_variant_sku)
        or (p.slug = v_item_slug and v.size_ml = v_size_ml)
      )
    order by v.id
    limit 1
    for update of v;

    if v_product_id is not null then
      select i.quantity, i.availability
        into v_inv_qty, v_inv_avail
      from public.inventory i
      where i.variant_id = v_variant_id
      for update;

      v_eff_avail := coalesce(nullif(v_inv_avail, 'unknown'), v_avail, 'unknown');
      if v_eff_avail = 'out_of_stock' then
        raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
      end if;

      if v_inv_qty is not null then
        if v_inv_qty < v_qty then
          if v_inv_qty <= 0 then
            raise exception '% (% ml) is currently out of stock', v_item_name, v_size_ml;
          end if;
          raise exception 'Only % unit(s) of % (% ml) left in stock', v_inv_qty, v_item_name, v_size_ml;
        end if;

        v_next_qty := v_inv_qty - v_qty;

        update public.inventory
        set quantity = v_next_qty,
            availability = case
              when v_next_qty <= 0 then 'out_of_stock'
              when v_next_qty <= 5 then 'low_stock'
              else 'in_stock'
            end,
            updated_at = v_now
        where variant_id = v_variant_id;
      end if;

      update public.products
      set popularity_score = popularity_score + v_qty
      where id = v_product_id;
    else
      if v_unit_price <= 0 or length(v_item_name) = 0 or length(v_item_slug) = 0 then
        raise exception 'Invalid line item: %', coalesce(nullif(v_item_name, ''), 'unknown');
      end if;
    end if;

    v_line_total := v_unit_price * v_qty;
    v_subtotal := v_subtotal + v_line_total;

    v_resolved_items := v_resolved_items || jsonb_build_object(
      'product_id', v_product_id,
      'variant_sku', v_variant_sku,
      'product_slug', v_item_slug,
      'product_name', v_item_name,
      'collection', v_item_collection,
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', v_qty,
      'line_total_inr', v_line_total
    );
  end loop;

  v_total := v_subtotal + v_shipping;
  v_order_num := 'MMP-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_payment_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_invoice_html(
    v_order_num, v_inv_num, v_now, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref,
    v_resolved_items, v_subtotal, v_shipping, v_total
  );

  insert into public.orders (
    customer_user_id, order_number, invoice_number, customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, created_at
  ) values (
    v_uid, v_order_num, v_inv_num, v_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_payment_status, v_upi_ref, 'placed',
    v_subtotal, v_shipping, v_total, v_invoice_html, 'pending', v_now
  )
  returning id into v_order_id;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  )
  select
    v_order_id,
    nullif(x ->> 'product_id', '')::uuid,
    nullif(x ->> 'variant_sku', ''),
    x ->> 'product_slug',
    x ->> 'product_name',
    nullif(x ->> 'collection', ''),
    (x ->> 'size_ml')::integer,
    (x ->> 'unit_price_inr')::numeric,
    (x ->> 'quantity')::integer,
    (x ->> 'line_total_inr')::numeric
  from jsonb_array_elements(v_resolved_items) as x;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Order Confirmed (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'order.placed',
    'order',
    v_order_id::text,
    'Order ' || v_order_num || ' placed via ' || upper(v_payment_method) || ' for ₹' || to_char(v_total, 'FM9,99,990'),
    jsonb_build_object(
      'customer_user_id', v_uid,
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'payment_method', v_payment_method,
      'upi_reference', v_upi_ref,
      'total_inr', v_total,
      'item_count', jsonb_array_length(v_resolved_items)
    )
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_payment_status,
    'order_status', 'placed',
    'subtotal_inr', v_subtotal,
    'shipping_inr', v_shipping,
    'total_inr', v_total,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', v_resolved_items
  );
end
$$;

grant execute on function public.place_order(jsonb) to authenticated;

-- Extend create_custom_perfume_order() to allow 'razorpay'
create or replace function public.create_custom_perfume_order(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_recent_count integer := 0;
  v_full_name text := btrim(coalesce(p_payload ->> 'fullName', ''));
  v_phone text := btrim(coalesce(p_payload ->> 'mobileNumber', ''));
  v_phone_digits text := regexp_replace(coalesce(p_payload ->> 'mobileNumber', ''), '[^0-9]', '', 'g');
  v_email text := btrim(coalesce(p_payload ->> 'email', ''));
  v_address text := btrim(coalesce(p_payload ->> 'shippingAddress', ''));
  v_city text := btrim(coalesce(p_payload ->> 'city', ''));
  v_state text := btrim(coalesce(p_payload ->> 'state', ''));
  v_pincode text := btrim(coalesce(p_payload ->> 'pincode', ''));
  v_payment_method text := lower(btrim(coalesce(p_payload ->> 'paymentMethod', '')));
  v_upi_ref text := nullif(btrim(coalesce(p_payload ->> 'upiReference', '')), '');
  v_families text[];
  v_character text := btrim(coalesce(p_payload ->> 'fragranceCharacter', ''));
  v_notes text[];
  v_avoid text := nullif(left(btrim(coalesce(p_payload ->> 'notesToAvoid', '')), 250), '');
  v_intensity text := btrim(coalesce(p_payload ->> 'intensity', ''));
  v_occasion text := nullif(btrim(coalesce(p_payload ->> 'occasion', '')), '');
  v_size_ml integer := coalesce((p_payload ->> 'bottleSizeMl')::integer, 0);
  v_bottle_label text := nullif(btrim(coalesce(p_payload ->> 'bottleLabel', '')), '');
  v_packaging text := btrim(coalesce(p_payload ->> 'packaging', ''));
  v_instructions text := nullif(left(btrim(coalesce(p_payload ->> 'additionalInstructions', '')), 600), '');
  v_consent boolean := coalesce((p_payload ->> 'consentAccepted')::boolean, false);
  v_unit_price numeric(10, 2);
  v_size_avail boolean;
  v_now timestamptz := now();
  v_req_ref text;
  v_order_num text;
  v_inv_num text;
  v_pay_status text;
  v_invoice_html text;
  v_order_id uuid;
  v_request_id uuid;
  v_outbox_id uuid;
  v_item_name text;
begin
  if v_uid is null then
    raise exception 'Please sign in or create an account to place your personalised perfume order.';
  end if;

  select count(*) into v_recent_count
  from public.perfume_custom_requests r
  where r.customer_user_id = v_uid
    and r.created_at > (v_now - interval '10 minutes');
  if v_recent_count >= 5 then
    raise exception 'Too many custom requests submitted recently. Please wait a few minutes before submitting another.';
  end if;

  if length(v_full_name) < 2 then raise exception 'Full name is required.'; end if;
  if length(v_phone_digits) < 7 or length(v_phone_digits) > 15 then
    raise exception 'Enter a valid mobile / WhatsApp number (7 to 15 digits).';
  end if;
  if v_email !~* '^\S+@\S+\.\S+$' then
    raise exception 'Valid email address is required to send price and invoice details.';
  end if;
  if not v_consent then
    raise exception 'Please accept the contact and privacy consent to continue.';
  end if;
  if length(v_address) < 5 or length(v_city) < 2 or length(v_state) < 2 then
    raise exception 'Complete delivery address is required.';
  end if;
  if v_pincode !~ '^[A-Za-z0-9 \-]{4,12}$' then
    raise exception 'Enter a valid PIN / postal code.';
  end if;
  if v_payment_method not in ('cod', 'upi', 'razorpay') then
    raise exception 'Choose COD, UPI, or Razorpay payment method.';
  end if;
  if v_payment_method = 'upi' and (v_upi_ref is null or length(v_upi_ref) < 6) then
    raise exception 'Enter a valid 6–18 character UPI Transaction ID / UTR reference.';
  end if;

  select coalesce(array_agg(x order by ord), '{}'::text[])
    into v_families
  from jsonb_array_elements_text(coalesce(p_payload -> 'families', '[]'::jsonb)) with ordinality as t(x, ord)
  where x in ('Fresh', 'Warm', 'Woody', 'Aquatic', 'Sweet', 'Floral');
  if coalesce(array_length(v_families, 1), 0) < 1 then
    raise exception 'Select at least one fragrance family.';
  end if;

  if v_character not in ('Soft & Subtle', 'Balanced & Versatile', 'Bold & Expressive') then
    raise exception 'Select a valid fragrance character.';
  end if;
  if v_intensity not in ('Light', 'Moderate', 'Strong') then
    raise exception 'Select a valid fragrance intensity.';
  end if;
  if v_occasion is not null and v_occasion not in ('Everyday Wear', 'Office / Professional', 'Evening / Special Occasion', 'Gifting', 'Versatile / All Occasions') then
    raise exception 'Invalid occasion option.';
  end if;

  select coalesce(array_agg(x order by ord), '{}'::text[])
    into v_notes
  from jsonb_array_elements_text(coalesce(p_payload -> 'preferredNotes', '[]'::jsonb)) with ordinality as t(x, ord)
  where length(btrim(x)) > 0;

  if v_bottle_label is not null then
    if length(v_bottle_label) > 30 then
      raise exception 'Bottle label name cannot exceed 30 characters.';
    end if;
    if v_bottle_label !~ '^[A-Za-z0-9 ''\-&.,!]+$' then
      raise exception 'Bottle label contains unsupported characters.';
    end if;
  end if;

  if v_packaging not in ('Standard Packaging', 'Gift Packaging') then
    raise exception 'Choose Standard Packaging or Gift Packaging.';
  end if;

  select s.price_inr, s.is_available
    into v_unit_price, v_size_avail
  from public.custom_perfume_sizes s
  where s.size_ml = v_size_ml;

  if v_unit_price is null or not v_size_avail then
    raise exception 'Selected bottle size (% ml) is not currently available.', v_size_ml;
  end if;

  v_req_ref := 'MMP-REQ-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_order_num := 'MMP-CUS-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_inv_num := 'INV-' || to_char(v_now at time zone 'Asia/Kolkata', 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_pay_status := case when v_payment_method = 'upi' then 'awaiting_verification' else 'pending' end;

  v_invoice_html := public.build_custom_perfume_invoice_html(
    v_req_ref, v_order_num, v_inv_num, v_now, v_full_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode, v_payment_method, v_pay_status, v_upi_ref,
    v_families, v_character, v_notes, v_avoid, v_intensity, v_occasion,
    v_size_ml, v_bottle_label, v_packaging, v_instructions, v_unit_price
  );

  insert into public.orders (
    customer_user_id, order_type, order_number, invoice_number,
    customer_name, customer_email, customer_phone,
    shipping_address, city, state, pincode,
    payment_method, payment_status, upi_reference, order_status,
    subtotal_inr, shipping_inr, total_inr, invoice_html, email_status, notes, created_at
  ) values (
    v_uid, 'personalised', v_order_num, v_inv_num,
    v_full_name, v_email, v_phone,
    v_address, v_city, v_state, v_pincode,
    v_payment_method, v_pay_status, v_upi_ref, 'placed',
    v_unit_price, 0, v_unit_price, v_invoice_html, 'pending',
    'Custom Blend Request ' || v_req_ref, v_now
  )
  returning id into v_order_id;

  v_item_name := 'Personalised Perfume' || case when v_bottle_label is not null then ' — ' || v_bottle_label else '' end;

  insert into public.order_items (
    order_id, product_id, variant_sku, product_slug, product_name, collection,
    size_ml, unit_price_inr, quantity, line_total_inr
  ) values (
    v_order_id, null, 'BESPOKE-' || v_size_ml, 'make', v_item_name, array_to_string(v_families, ', '),
    v_size_ml, v_unit_price, 1, v_unit_price
  );

  insert into public.perfume_custom_requests (
    request_ref, order_id, customer_user_id, full_name, mobile_number, email,
    families, fragrance_character, preferred_notes, notes_to_avoid,
    intensity, occasion, bottle_size_ml, bottle_label, packaging,
    additional_instructions, consent_accepted, consent_at,
    request_status, quoted_price_inr, created_at
  ) values (
    v_req_ref, v_order_id, v_uid, v_full_name, v_phone, v_email,
    v_families, v_character, v_notes, v_avoid,
    v_intensity, v_occasion, v_size_ml, v_bottle_label, v_packaging,
    v_instructions, true, v_now,
    'pending_review', v_unit_price, v_now
  )
  returning id into v_request_id;

  insert into public.email_outbox (order_id, recipient_email, subject, invoice_html, status)
  values (
    v_order_id,
    v_email,
    'Make My Perfume — Personalised Perfume Order (' || v_order_num || ') & Invoice ' || v_inv_num,
    v_invoice_html,
    'pending'
  )
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'customer',
    v_email,
    'custom_perfume.ordered',
    'perfume_custom_requests',
    v_request_id::text,
    'Personalised perfume ' || v_req_ref || ' (' || v_size_ml || ' ml) ordered via ' || upper(v_payment_method) || ' for ₹' || to_char(v_unit_price, 'FM9,99,990'),
    jsonb_build_object(
      'request_ref', v_req_ref,
      'order_number', v_order_num,
      'invoice_number', v_inv_num,
      'families', v_families,
      'size_ml', v_size_ml,
      'payment_method', v_payment_method
    )
  );

  return jsonb_build_object(
    'request_id', v_request_id,
    'request_ref', v_req_ref,
    'order_id', v_order_id,
    'outbox_id', v_outbox_id,
    'order_number', v_order_num,
    'invoice_number', v_inv_num,
    'payment_method', v_payment_method,
    'payment_status', v_pay_status,
    'order_status', 'placed',
    'request_status', 'pending_review',
    'subtotal_inr', v_unit_price,
    'shipping_inr', 0,
    'total_inr', v_unit_price,
    'created_at', v_now,
    'invoice_html', v_invoice_html,
    'items', jsonb_build_array(jsonb_build_object(
      'product_slug', 'make',
      'product_name', v_item_name,
      'collection', array_to_string(v_families, ', '),
      'size_ml', v_size_ml,
      'unit_price_inr', v_unit_price,
      'quantity', 1,
      'line_total_inr', v_unit_price
    ))
  );
end
$$;

grant execute on function public.create_custom_perfume_order(jsonb) to authenticated;

create or replace function public.set_order_gateway_reference(
  p_order_id uuid,
  p_gateway_order_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;

  update public.orders
  set gateway_order_id = p_gateway_order_id,
      updated_at = now()
  where id = p_order_id;

  if not found then
    raise exception 'Order not found';
  end if;

  return jsonb_build_object('ok', true, 'order_id', p_order_id, 'gateway_order_id', p_gateway_order_id);
end
$$;

revoke all on function public.set_order_gateway_reference(uuid, text) from public, anon, authenticated;

create or replace function public.confirm_order_payment(
  p_order_id uuid,
  p_gateway text,
  p_gateway_order_id text,
  p_gateway_payment_id text,
  p_gateway_signature text,
  p_amount_paise integer,
  p_raw_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_expected_paise integer;
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;
  if p_gateway_payment_id is null or length(btrim(p_gateway_payment_id)) = 0 then
    raise exception 'gateway_payment_id is required';
  end if;

  -- Replay protection
  if exists (select 1 from public.payment_transactions where gateway_payment_id = p_gateway_payment_id) then
    return jsonb_build_object('ok', true, 'duplicate', true, 'gateway_payment_id', p_gateway_payment_id);
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found: %', p_order_id;
  end if;

  v_expected_paise := round(v_order.total_inr * 100)::integer;
  if p_amount_paise <> v_expected_paise then
    raise exception 'Amount mismatch: expected % paise, got % paise', v_expected_paise, p_amount_paise;
  end if;

  insert into public.payment_transactions (
    order_id, gateway, gateway_order_id, gateway_payment_id, gateway_signature,
    amount_paise, currency, status, raw_payload, verified_at
  ) values (
    v_order.id, coalesce(nullif(p_gateway, ''), 'razorpay'), p_gateway_order_id,
    p_gateway_payment_id, p_gateway_signature, p_amount_paise, 'INR', 'paid',
    coalesce(p_raw_payload, '{}'::jsonb), now()
  )
  on conflict (gateway_payment_id) do nothing;

  update public.orders
  set payment_status = 'paid',
      order_status = case when order_status = 'placed' then 'confirmed' else order_status end,
      gateway_order_id = coalesce(p_gateway_order_id, gateway_order_id),
      updated_at = now()
  where id = v_order.id;

  update public.perfume_custom_requests
  set request_status = case when request_status = 'pending_review' then 'in_review' else request_status end,
      updated_at = now()
  where order_id = v_order.id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'system',
    v_order.customer_email,
    'payment.verified',
    'order',
    v_order.id::text,
    'Verified ' || coalesce(p_gateway, 'razorpay') || ' payment ' || p_gateway_payment_id || ' for ' || v_order.order_number,
    jsonb_build_object(
      'order_number', v_order.order_number,
      'gateway', p_gateway,
      'gateway_order_id', p_gateway_order_id,
      'gateway_payment_id', p_gateway_payment_id,
      'amount_paise', p_amount_paise
    )
  );

  return jsonb_build_object(
    'ok', true,
    'duplicate', false,
    'order_id', v_order.id,
    'order_number', v_order.order_number,
    'payment_status', 'paid'
  );
end
$$;

revoke all on function public.confirm_order_payment(uuid, text, text, text, text, integer, jsonb) from public, anon, authenticated;

-- ── 3. Phase 4 Controlled Batch Image Verification & Catalog Publishing RPCs ───
create or replace function public.admin_approve_product_images(p_product_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_count integer := 0;
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  update public.product_images
  set verification_status = 'verified'
  where verification_status = 'unverified'
    and url is not null
    and length(btrim(url)) > 0
    and (p_product_ids is null or product_id = any(p_product_ids));

  get diagnostics v_count = row_count;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary)
  values ('admin', v_admin_email, 'images.verified', 'product_images', null, 'Verified ' || v_count::text || ' staged product image derivative(s)');

  return jsonb_build_object('ok', true, 'verified_count', v_count);
end
$$;

grant execute on function public.admin_approve_product_images(uuid[]) to authenticated;

create or replace function public.admin_batch_publish_products(
  p_product_ids uuid[],
  p_verify_images boolean default true,
  p_activate_variants boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_email text := lower(nullif(public.current_jwt_claims() ->> 'email', ''));
  v_id uuid;
  v_title text;
  v_slug text;
  v_published integer := 0;
  v_skipped integer := 0;
  v_now timestamptz := now();
begin
  if not public.is_admin() then
    raise exception 'Forbidden: admin access required';
  end if;

  if p_product_ids is null or coalesce(array_length(p_product_ids, 1), 0) = 0 then
    return jsonb_build_object('ok', true, 'published_count', 0, 'skipped_count', 0);
  end if;

  if p_verify_images then
    update public.product_images
    set verification_status = 'verified'
    where product_id = any(p_product_ids)
      and verification_status = 'unverified'
      and url is not null
      and length(btrim(url)) > 0;
  end if;

  foreach v_id in array p_product_ids
  loop
    select title, slug into v_title, v_slug
    from public.products
    where id = v_id;

    if v_title is null or length(btrim(v_title)) = 0 or v_slug is null or length(btrim(v_slug)) = 0 then
      v_skipped := v_skipped + 1;
      continue;
    end if;

    if p_activate_variants then
      update public.product_variants
      set is_active = true
      where product_id = v_id and price_inr > 0;
    end if;

    if not exists (select 1 from public.product_variants where product_id = v_id and is_active) then
      v_skipped := v_skipped + 1;
      continue;
    end if;

    update public.products
    set status = 'published',
        approved_at = coalesce(approved_at, v_now),
        published_at = coalesce(published_at, v_now)
    where id = v_id;

    v_published := v_published + 1;
  end loop;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'admin',
    v_admin_email,
    'products.batch_published',
    'product',
    null,
    'Batch published ' || v_published::text || ' product(s) (' || v_skipped::text || ' skipped due to missing title/slug/variants)',
    jsonb_build_object('published_count', v_published, 'skipped_count', v_skipped)
  );

  return jsonb_build_object('ok', true, 'published_count', v_published, 'skipped_count', v_skipped);
end
$$;

grant execute on function public.admin_batch_publish_products(uuid[], boolean, boolean) to authenticated;



-- ── Migration: 20261128000200_production_hardening_and_variant_labels.sql ───────────────────────────────────
-- ==============================================================================
-- Make My Perfume: Security Hardening, Variant Labels, Payment Outbox Lock &
-- Batch Catalog Service RPC
-- Migration: 20261128000200_production_hardening_and_variant_labels.sql
-- Additive & Idempotent.
-- ==============================================================================

-- ── 1. Tighten Storage RLS on `product-images` bucket (Admin-only mutations) ─
drop policy if exists "Allow upload to product-images" on storage.objects;
create policy "Allow admin upload to product-images"
  on storage.objects for insert
  to authenticated
  with check (bucket_id = 'product-images' and public.is_admin());

drop policy if exists "Allow update to product-images" on storage.objects;
create policy "Allow admin update to product-images"
  on storage.objects for update
  to authenticated
  using (bucket_id = 'product-images' and public.is_admin());

drop policy if exists "Allow delete from product-images" on storage.objects;
create policy "Allow admin delete from product-images"
  on storage.objects for delete
  to authenticated
  using (bucket_id = 'product-images' and public.is_admin());

revoke insert, update, delete on table storage.objects from anon;
revoke insert, update, delete on table storage.buckets from anon, authenticated;

-- ── 2. Lock down `mark_order_email_status` to service_role only ───────────────
revoke all on function public.mark_order_email_status(uuid, uuid, text, text, text, text) from public, anon, authenticated;

-- Allow email_outbox status `'awaiting_payment'` and `'cancelled'` cleanly
alter table public.email_outbox
  drop constraint if exists email_outbox_status_check;

alter table public.email_outbox
  add constraint email_outbox_status_check
  check (status in ('pending', 'awaiting_payment', 'sent', 'failed', 'queued_no_provider', 'cancelled'));

-- ── 3. Add optional concentration/format label onto `product_variants` (D4) ───
alter table public.product_variants
  add column if not exists label text;

-- ── 4. Full HTML escaping helper & hardened Invoice HTML builders ─────────────
create or replace function public.escape_html(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select replace(
    replace(
      replace(
        replace(
          replace(coalesce(p_text, ''), '&', '&amp;'),
          '<', '&lt;'
        ),
        '>', '&gt;'
      ),
      '"', '&quot;'
    ),
    '''', '&#39;'
  );
$$;

create or replace function public.build_invoice_html(
  p_order_number text,
  p_invoice_number text,
  p_created_at timestamptz,
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_address text,
  p_city text,
  p_state text,
  p_pincode text,
  p_payment_method text,
  p_payment_status text,
  p_upi_reference text,
  p_items jsonb,
  p_subtotal numeric,
  p_shipping numeric,
  p_total numeric
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rows text := '';
  v_item jsonb;
  v_pay_label text;
begin
  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_rows := v_rows || format(
      '<tr><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;">%s (%s ml)</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:center;">%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td><td style="padding:10px 8px;border-bottom:1px solid #D6CEC1;text-align:right;">&#8377;%s</td></tr>',
      public.escape_html(v_item ->> 'product_name'),
      coalesce((v_item ->> 'size_ml'), '50'),
      coalesce((v_item ->> 'quantity'), '1'),
      to_char(coalesce((v_item ->> 'unit_price_inr')::numeric, 0), 'FM9,99,990'),
      to_char(coalesce((v_item ->> 'line_total_inr')::numeric, 0), 'FM9,99,990')
    );
  end loop;

  v_pay_label := case
    when p_payment_method = 'upi' then 'UPI (' || coalesce(p_upi_reference, 'UTR Pending') || ')'
    when p_payment_method = 'razorpay' then 'Online Payment (Razorpay)'
    else 'Cash on Delivery (COD)'
  end;

  return format(
    '<!doctype html><html><body style="margin:0;padding:24px;background:#F1EDE6;color:#1A1612;font-family:Georgia,serif;">'
    || '<div style="max-width:640px;margin:0 auto;background:#FAF8F4;border:1px solid #D6CEC1;border-radius:16px;overflow:hidden;">'
    || '<div style="background:#14110E;color:#F2E8D5;padding:24px 28px;">'
    || '<p style="margin:0;font-size:11px;letter-spacing:0.2em;text-transform:uppercase;color:#D5A35D;">Make My Perfume &middot; Official Order Invoice</p>'
    || '<h1 style="margin:8px 0 0;font-size:26px;font-weight:500;">Thank you for your order, %s</h1>'
    || '</div>'
    || '<div style="padding:24px 28px;font-family:Arial,sans-serif;font-size:14px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;"><strong>Order Number:</strong> %s &nbsp;|&nbsp; <strong>Invoice:</strong> %s<br/>'
    || '<strong>Date:</strong> %s &nbsp;|&nbsp; <strong>Payment:</strong> %s (%s)</p>'
    || '<p style="margin:0 0 20px;padding:12px 14px;background:#F1EDE6;border-radius:8px;"><strong>Shipping To:</strong><br/>%s<br/>%s, %s &ndash; %s<br/>Phone: %s &middot; Email: %s</p>'
    || '<table style="width:100%%;border-collapse:collapse;margin-bottom:20px;">'
    || '<thead><tr style="border-bottom:2px solid #1A1612;text-align:left;font-size:12px;text-transform:uppercase;letter-spacing:0.08em;">'
    || '<th style="padding:8px;">Fragrance</th><th style="padding:8px;text-align:center;">Qty</th><th style="padding:8px;text-align:right;">Price</th><th style="padding:8px;text-align:right;">Total</th>'
    || '</tr></thead><tbody>%s</tbody></table>'
    || '<div style="text-align:right;font-size:15px;">'
    || '<div>Subtotal: <strong>&#8377;%s</strong></div>'
    || '<div>Shipping: <strong>%s</strong></div>'
    || '<div style="margin-top:6px;font-size:18px;color:#7A5A22;">Grand Total (incl. applicable taxes): <strong>&#8377;%s</strong></div>'
    || '</div>'
    || '<p style="margin:18px 0 0;font-size:11px;color:#5E554B;">HSN 33030010 &middot; Prices inclusive of applicable GST &middot; Download the PDF invoice in your Profile for full statutory tax split.</p>'
    || '<p style="margin:10px 0 0;font-size:12px;color:#5E554B;">Questions? Reply to hello@makemyperfume.in &middot; Make My Perfume, Chennai</p>'
    || '</div></div></body></html>',
    public.escape_html(p_customer_name),
    public.escape_html(p_order_number),
    public.escape_html(p_invoice_number),
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    public.escape_html(v_pay_label),
    public.escape_html(replace(p_payment_status, '_', ' ')),
    public.escape_html(p_address),
    public.escape_html(p_city),
    public.escape_html(p_state),
    public.escape_html(p_pincode),
    public.escape_html(p_customer_phone),
    public.escape_html(p_customer_email),
    v_rows,
    to_char(p_subtotal, 'FM9,99,990'),
    case when p_shipping = 0 then 'Complimentary' else '&#8377;' || to_char(p_shipping, 'FM9,99,990') end,
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

create or replace function public.build_custom_perfume_invoice_html(
  p_request_ref text,
  p_order_number text,
  p_invoice_number text,
  p_created_at timestamptz,
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_address text,
  p_city text,
  p_state text,
  p_pincode text,
  p_payment_method text,
  p_payment_status text,
  p_upi_ref text,
  p_families text[],
  p_character text,
  p_notes text[],
  p_avoid text,
  p_intensity text,
  p_occasion text,
  p_size_ml integer,
  p_bottle_label text,
  p_packaging text,
  p_instructions text,
  p_total numeric
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_esc_name text := public.escape_html(p_customer_name);
  v_esc_label text := public.escape_html(coalesce(nullif(p_bottle_label, ''), 'House Signature Label'));
  v_esc_families text := public.escape_html(array_to_string(p_families, ', '));
  v_esc_notes text := case when coalesce(array_length(p_notes, 1), 0) > 0
    then public.escape_html(array_to_string(p_notes, ', '))
    else 'No specific note preferences' end;
  v_esc_avoid text := public.escape_html(coalesce(nullif(p_avoid, ''), 'None noted'));
  v_esc_occasion text := public.escape_html(coalesce(nullif(p_occasion, ''), 'Flexible'));
  v_esc_pkg text := public.escape_html(coalesce(p_packaging, 'Standard Packaging'));
  v_esc_instr text := public.escape_html(coalesce(nullif(p_instructions, ''), 'None'));
  v_pay_label text := case
    when p_payment_method = 'upi' then 'UPI (' || public.escape_html(coalesce(p_upi_ref, 'pending verification')) || ')'
    when p_payment_method = 'razorpay' then 'Online Payment (Razorpay)'
    else 'Cash on Delivery (COD)'
  end;
begin
  return format(
    '<!doctype html><html><body style="margin:0;padding:24px;background:#F1EDE6;color:#1A1612;font-family:Georgia,serif;">'
    || '<div style="max-width:680px;margin:0 auto;background:#FAF8F4;border:1px solid #D6CEC1;border-radius:12px;padding:32px;">'
    || '<div style="border-bottom:1px solid #D6CEC1;padding-bottom:16px;margin-bottom:20px;">'
    || '<p style="margin:0;font-size:11px;letter-spacing:0.2em;text-transform:uppercase;color:#7A5A22;font-family:sans-serif;">Make My Perfume &middot; Bespoke Atelier</p>'
    || '<h1 style="margin:6px 0 0;font-size:26px;font-weight:500;">Personalised Perfume Invoice &amp; Order</h1>'
    || '</div>'
    || '<table style="width:100%%;font-family:sans-serif;font-size:13px;margin-bottom:18px;">'
    || '<tr><td><strong>Request Ref:</strong> %s<br/><strong>Order No:</strong> %s<br/><strong>Invoice:</strong> %s</td>'
    || '<td style="text-align:right;"><strong>Date:</strong> %s<br/><strong>Payment:</strong> %s<br/><strong>Status:</strong> %s</td></tr>'
    || '</table>'
    || '<div style="background:#F1EDE6;border-radius:8px;padding:12px 16px;margin-bottom:18px;font-family:sans-serif;font-size:13px;">'
    || '<strong>Billed &amp; Shipped To:</strong><br/>%s<br/>%s, %s, %s %s<br/>Phone: %s &middot; Email: %s'
    || '</div>'
    || '<div style="border:1px solid #D6CEC1;border-radius:8px;padding:14px 16px;margin-bottom:18px;font-family:sans-serif;font-size:13px;line-height:1.55;">'
    || '<p style="margin:0 0 8px;font-weight:600;color:#7A5A22;text-transform:uppercase;letter-spacing:0.12em;font-size:11px;">Personalised Blend Brief</p>'
    || '<strong>Families:</strong> %s<br/>'
    || '<strong>Character:</strong> %s &middot; <strong>Intensity:</strong> %s<br/>'
    || '<strong>Preferred Notes:</strong> %s<br/>'
    || '<strong>Notes to Avoid:</strong> %s<br/>'
    || '<strong>Occasion:</strong> %s<br/>'
    || '<strong>Bottle:</strong> %s ml &middot; <strong>Label Name:</strong> %s &middot; <strong>Packaging:</strong> %s<br/>'
    || '<strong>Notes / Instructions:</strong> %s'
    || '</div>'
    || '<table style="width:100%%;border-collapse:collapse;font-family:sans-serif;font-size:13px;margin-bottom:18px;">'
    || '<tr style="border-bottom:2px solid #1A1612;"><th style="text-align:left;padding:8px 0;">Description</th><th style="text-align:right;padding:8px 0;">Total</th></tr>'
    || '<tr><td style="padding:10px 0;">Personalised Bespoke Perfume (%s ml EDP) &mdash; 1 bottle</td><td style="text-align:right;font-weight:600;">&#8377;%s</td></tr>'
    || '<tr><td style="padding:6px 0;color:#5E554B;">Shipping &amp; Packaging</td><td style="text-align:right;color:#5E554B;">Complimentary</td></tr>'
    || '<tr style="border-top:2px solid #1A1612;"><td style="padding:10px 0;font-weight:700;">Total Payable (incl. applicable taxes)</td><td style="text-align:right;font-weight:700;font-size:15px;">&#8377;%s</td></tr>'
    || '</table>'
    || '<p style="margin:0;font-size:11px;color:#5E554B;font-family:sans-serif;">HSN 33030010 &middot; Prices inclusive of applicable GST &middot; Crafted at Make My Perfume, Chennai.</p>'
    || '</div></body></html>',
    public.escape_html(p_request_ref),
    public.escape_html(p_order_number),
    public.escape_html(p_invoice_number),
    to_char(p_created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI IST'),
    v_pay_label,
    public.escape_html(replace(p_payment_status, '_', ' ')),
    v_esc_name,
    public.escape_html(p_address),
    public.escape_html(p_city),
    public.escape_html(p_state),
    public.escape_html(p_pincode),
    public.escape_html(p_customer_phone),
    public.escape_html(p_customer_email),
    v_esc_families,
    public.escape_html(p_character),
    public.escape_html(p_intensity),
    v_esc_notes,
    v_esc_avoid,
    v_esc_occasion,
    p_size_ml::text,
    v_esc_label,
    v_esc_pkg,
    v_esc_instr,
    p_size_ml::text,
    to_char(p_total, 'FM9,99,990'),
    to_char(p_total, 'FM9,99,990')
  );
end
$$;

-- ── 5. Hold outbox emails until payment settles for Razorpay + allow clean cancel ─
create or replace function public.confirm_order_payment(
  p_order_id uuid,
  p_gateway text,
  p_gateway_order_id text,
  p_gateway_payment_id text,
  p_gateway_signature text,
  p_amount_paise integer,
  p_raw_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_expected_paise integer;
  v_outbox_id uuid;
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;
  if p_gateway_payment_id is null or length(btrim(p_gateway_payment_id)) = 0 then
    raise exception 'gateway_payment_id is required';
  end if;

  if exists (select 1 from public.payment_transactions where gateway_payment_id = p_gateway_payment_id) then
    return jsonb_build_object('ok', true, 'duplicate', true, 'gateway_payment_id', p_gateway_payment_id);
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found: %', p_order_id;
  end if;

  v_expected_paise := round(v_order.total_inr * 100)::integer;
  if p_amount_paise <> v_expected_paise then
    raise exception 'Amount mismatch: expected % paise, got % paise', v_expected_paise, p_amount_paise;
  end if;

  insert into public.payment_transactions (
    order_id, gateway, gateway_order_id, gateway_payment_id, gateway_signature,
    amount_paise, currency, status, raw_payload, verified_at
  ) values (
    v_order.id, coalesce(nullif(p_gateway, ''), 'razorpay'), p_gateway_order_id,
    p_gateway_payment_id, p_gateway_signature, p_amount_paise, 'INR', 'paid',
    coalesce(p_raw_payload, '{}'::jsonb), now()
  )
  on conflict (gateway_payment_id) do nothing;

  update public.orders
  set payment_status = 'paid',
      order_status = case when order_status in ('placed', 'cancelled') then 'confirmed' else order_status end,
      gateway_order_id = coalesce(p_gateway_order_id, gateway_order_id),
      updated_at = now()
  where id = v_order.id;

  update public.perfume_custom_requests
  set request_status = case when request_status = 'pending_review' then 'in_review' else request_status end,
      updated_at = now()
  where order_id = v_order.id;

  update public.email_outbox
  set status = 'pending'
  where order_id = v_order.id
    and status = 'awaiting_payment'
  returning id into v_outbox_id;

  insert into public.activity_logs (actor_type, actor_email, action, entity_type, entity_id, summary, metadata)
  values (
    'system',
    v_order.customer_email,
    'payment.verified',
    'order',
    v_order.id::text,
    'Verified ' || coalesce(p_gateway, 'razorpay') || ' payment ' || p_gateway_payment_id || ' for ' || v_order.order_number,
    jsonb_build_object(
      'order_number', v_order.order_number,
      'gateway', p_gateway,
      'gateway_order_id', p_gateway_order_id,
      'gateway_payment_id', p_gateway_payment_id,
      'amount_paise', p_amount_paise
    )
  );

  return jsonb_build_object(
    'ok', true,
    'duplicate', false,
    'order_id', v_order.id,
    'outbox_id', v_outbox_id,
    'order_number', v_order.order_number,
    'invoice_number', v_order.invoice_number,
    'recipient_email', v_order.customer_email,
    'recipient_name', v_order.customer_name,
    'recipient_phone', v_order.customer_phone,
    'invoice_html', v_order.invoice_html,
    'payment_status', 'paid'
  );
end
$$;

revoke all on function public.confirm_order_payment(uuid, text, text, text, text, integer, jsonb) from public, anon, authenticated;

create or replace function public.release_unpaid_razorpay_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_order public.orders%rowtype;
  v_item record;
  v_var_id uuid;
  v_cur_qty integer;
  v_next_qty integer;
begin
  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    return jsonb_build_object('ok', false, 'reason', 'not_found');
  end if;

  if current_user <> 'service_role' and not public.is_admin() then
    if v_uid is null or v_order.customer_user_id <> v_uid then
      raise exception 'Forbidden: cannot release another customer order';
    end if;
  end if;

  if v_order.payment_method <> 'razorpay' or v_order.payment_status <> 'pending' or v_order.order_status <> 'placed' then
    return jsonb_build_object('ok', false, 'reason', 'not_releasable');
  end if;

  for v_item in
    select oi.product_id, oi.variant_sku, oi.size_ml, oi.quantity
    from public.order_items oi
    where oi.order_id = v_order.id
  loop
    if v_item.product_id is not null then
      select pv.id into v_var_id
      from public.product_variants pv
      where pv.product_id = v_item.product_id
        and ((v_item.variant_sku is not null and pv.sku = v_item.variant_sku) or pv.size_ml = v_item.size_ml)
      limit 1;

      if v_var_id is not null then
        select i.quantity into v_cur_qty
        from public.inventory i
        where i.variant_id = v_var_id
        for update;

        if v_cur_qty is not null then
          v_next_qty := v_cur_qty + coalesce(v_item.quantity, 0);
          update public.inventory
          set quantity = v_next_qty,
              availability = case
                when v_next_qty <= 0 then 'out_of_stock'
                when v_next_qty <= 5 then 'low_stock'
                else 'in_stock'
              end,
              updated_at = now()
          where variant_id = v_var_id;
        end if;
      end if;
    end if;
  end loop;

  update public.orders
  set order_status = 'cancelled',
      payment_status = 'failed',
      updated_at = now()
  where id = v_order.id;

  update public.email_outbox
  set status = 'cancelled'
  where order_id = v_order.id and status in ('pending', 'awaiting_payment');

  return jsonb_build_object('ok', true, 'released', true, 'order_id', v_order.id);
end
$$;

grant execute on function public.release_unpaid_razorpay_order(uuid) to authenticated;

-- ── 6. Trigger to mark new Razorpay email_outbox rows as awaiting_payment ─────
create or replace function public.trg_hold_razorpay_outbox()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pm text;
  v_ps text;
begin
  select payment_method, payment_status into v_pm, v_ps
  from public.orders
  where id = new.order_id;

  if v_pm = 'razorpay' and v_ps <> 'paid' and new.status = 'pending' then
    new.status := 'awaiting_payment';
  end if;
  return new;
end
$$;

drop trigger if exists hold_razorpay_outbox_before_insert on public.email_outbox;
create trigger hold_razorpay_outbox_before_insert
  before insert on public.email_outbox
  for each row execute function public.trg_hold_razorpay_outbox();

-- ── 7. Service-role Phase 4 Batch Catalog Upsert & Publish RPC ────────────────
create or replace function public.service_publish_catalog_batch(p_items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item jsonb;
  v_prod_id uuid;
  v_ft_id uuid;
  v_var jsonb;
  v_var_id uuid;
  v_img jsonb;
  v_cat text;
  v_cat_id uuid;
  v_fam text;
  v_fam_id uuid;
  v_now timestamptz := now();
  v_published integer := 0;
begin
  if current_user <> 'service_role' then
    raise exception 'Forbidden: service role required';
  end if;

  for v_item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    select id into v_ft_id
    from public.fragrance_types
    where slug = coalesce(nullif(v_item ->> 'fragranceTypeSlug', ''), 'inspired-fragrance')
    limit 1;

    insert into public.products (
      product_key, slug, title, source_title, tagline, description, notes,
      product_type, fragrance_type_id, availability, status,
      approved_at, published_at
    ) values (
      v_item ->> 'productKey',
      v_item ->> 'slug',
      v_item ->> 'title',
      coalesce(v_item ->> 'sourceTitle', v_item ->> 'title'),
      v_item ->> 'tagline',
      coalesce(v_item ->> 'description', ''),
      coalesce(v_item -> 'notes', '{"top":[],"heart":[],"base":[]}'::jsonb),
      coalesce(nullif(v_item ->> 'productType', ''), 'fragrance'),
      v_ft_id,
      coalesce(nullif(v_item ->> 'availability', ''), 'preorder'),
      'published',
      v_now,
      v_now
    )
    on conflict (product_key) do update set
      slug = excluded.slug,
      title = excluded.title,
      tagline = coalesce(nullif(excluded.tagline, ''), public.products.tagline),
      description = case when length(btrim(coalesce(public.products.description, ''))) > 0 then public.products.description else excluded.description end,
      notes = case when jsonb_array_length(coalesce(public.products.notes -> 'top', '[]'::jsonb)) > 0 then public.products.notes else excluded.notes end,
      product_type = excluded.product_type,
      fragrance_type_id = coalesce(excluded.fragrance_type_id, public.products.fragrance_type_id),
      availability = excluded.availability,
      status = 'published',
      approved_at = coalesce(public.products.approved_at, v_now),
      published_at = coalesce(public.products.published_at, v_now)
    returning id into v_prod_id;

    for v_var in select * from jsonb_array_elements(coalesce(v_item -> 'variants', '[]'::jsonb))
    loop
      insert into public.product_variants (product_id, sku, size_ml, label, price_inr, is_active)
      values (
        v_prod_id,
        v_var ->> 'sku',
        (v_var ->> 'size_ml')::integer,
        nullif(btrim(coalesce(v_var ->> 'label', '')), ''),
        (v_var ->> 'price_inr')::numeric,
        true
      )
      on conflict (sku) do update set
        product_id = v_prod_id,
        size_ml = excluded.size_ml,
        label = coalesce(excluded.label, public.product_variants.label),
        price_inr = excluded.price_inr,
        is_active = true
      returning id into v_var_id;

      insert into public.inventory (variant_id, availability, quantity)
      values (v_var_id, coalesce(nullif(v_item ->> 'availability', ''), 'preorder'), null)
      on conflict (variant_id) do update set
        availability = excluded.availability;
    end loop;

    for v_cat in select * from jsonb_array_elements_text(coalesce(v_item -> 'categorySlugs', '[]'::jsonb))
    loop
      select id into v_cat_id from public.categories where slug = v_cat limit 1;
      if v_cat_id is not null then
        insert into public.product_categories (product_id, category_id)
        values (v_prod_id, v_cat_id)
        on conflict do nothing;
      end if;
    end loop;

    for v_fam in select * from jsonb_array_elements_text(coalesce(v_item -> 'scentFamilies', '[]'::jsonb))
    loop
      select id into v_fam_id from public.scent_families where name = v_fam limit 1;
      if v_fam_id is not null then
        insert into public.product_scent_families (product_id, family_id)
        values (v_prod_id, v_fam_id)
        on conflict do nothing;
      end if;
    end loop;

    for v_img in select * from jsonb_array_elements(coalesce(v_item -> 'images', '[]'::jsonb))
    loop
      if nullif(btrim(coalesce(v_img ->> 'publicUrl', '')), '') is not null then
        insert into public.product_images (
          product_id, storage_path, url, alt_text, sort_order, verification_status, source
        ) values (
          v_prod_id,
          v_img ->> 'storagePath',
          v_img ->> 'publicUrl',
          coalesce(v_img ->> 'altText', v_item ->> 'title'),
          coalesce((v_img ->> 'sortOrder')::integer, 1),
          'verified',
          coalesce(v_item ->> 'imageSource', 'atelier-hybrid')
        )
        on conflict (product_id, sort_order) do update set
          storage_path = excluded.storage_path,
          url = excluded.url,
          alt_text = excluded.alt_text,
          verification_status = 'verified',
          source = excluded.source;
      end if;
    end loop;

    v_published := v_published + 1;
  end loop;

  return jsonb_build_object('ok', true, 'published_count', v_published);
end
$$;

revoke all on function public.service_publish_catalog_batch(jsonb) from public, anon, authenticated;

-- Ensure storefront anon & authenticated roles have full select on catalog tables (RLS governs rows)
grant select on public.products, public.product_variants, public.inventory to anon, authenticated;




-- ── Master Fragrance Catalog (178 Items & Variants) ──────────
-- GENERATED by scripts/stage-stock-catalog.py from STOCK.xlsx (sha256 1375e5326993...). Do not edit by hand.
-- Idempotent draft-only transaction: zero published products, variants remain is_active = false.
begin;

insert into public.product_import_batches (source_file, source_sha256, source_label, status, row_count, notes)
values ('STOCK.xlsx', '1375e5326993e6a777713c02497e0f1aa9a8857909a50a8e7f1ce28ca8dedce7', 'Phase 2 Master Stock Staging', 'staged', 178, 'Phase 2 master stock stage from STOCK.xlsx; new_stock_status=skipped_by_d1 (STOCK.xlsx master); naming=inspired; stock_mode=preorder. Stages DRAFTS only (variants inactive).')
on conflict (source_sha256) do nothing;

insert into public.products (product_key, slug, title, source_title, source_url, description, notes, status, product_type, fragrance_type_id, availability)
select v.product_key, v.slug, v.title, v.source_title, v.source_url, v.description, v.notes, 'draft', v.product_type, ft.id, v.availability
from (values
  ('stock-nobc-a63606c4', 'inspired-by-amouage-interlude', 'Inspired by Amouage Interlude', 'AMOUAGE INTERLUDE', null, 'Inspired by Amouage Interlude — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Oregano, Bergamot, Pimento.', '{"top":["Oregano","Bergamot","Pimento"],"heart":["Incense","Opoponax","Amber"],"base":["Agarwood","Leather","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-f9793741', 'inspired-by-amouage-reflection', 'Inspired by Amouage Reflection', 'AMOUAGE REFLECTION', null, 'Inspired by Amouage Reflection — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Rosemary, Pink Pepper, Neroli.', '{"top":["Rosemary","Pink Pepper","Neroli"],"heart":["Jasmine","Orris Root","Ylang-Ylang"],"base":["Sandalwood","Vetiver","Cedarwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0188', 'inspired-by-armaf-club', 'Inspired by Armaf Club', 'ARMAF CLUB', null, 'Inspired by Armaf Club — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lemon, Pineapple, Blackcurrant.', '{"top":["Lemon","Pineapple","Blackcurrant"],"heart":["Birch","Jasmine","Rose"],"base":["Musk","Ambergris","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0189', 'inspired-by-azzaro-chrome', 'Inspired by Azzaro Chrome', 'AZZARO CHROME', 'https://www.makemyperfumestore.com/products/azzaro-chrome-eau-de-parfum-100-ml/6', 'Inspired by Azzaro Chrome — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lemon, Rosemary, Bergamot.', '{"top":["Lemon","Rosemary","Bergamot"],"heart":["Coriander","Jasmine","Cyclamen"],"base":["Oakmoss","Musk","Cedarwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0190', 'inspired-by-azzaro-wanted', 'Inspired by Azzaro Wanted', 'AZZARO WANTED', 'https://www.makemyperfumestore.com/products/azzaro-wanted/137', 'Azzaro Wanted – Bold, Addictive, Irresistible Azzaro Wanted is a powerful woody-spicy fragrance for the confident man who lives life on his own terms. Designed for those who dare to stand out, this iconic scent blends fresh citrus, warm spices, and deep woody notes to create an unforgettable signature. Fragrance Profile Top Notes: Lemon, Ginger Heart Notes: Cardamom, Juniper Base Notes: Tonka Bean, Amberwood, Vetiver Why You’ll Love It Long-lasting and attention-grabbing Perfect for evening wear & special occasions Masculine, warm, and seductive character Signature scent for modern gentlemen', '{"top":["Lemon","Ginger"],"heart":["Cardamom","Juniper"],"base":["Tonka Bean","Amberwood","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0191', 'inspired-by-azzaro-most-wanted', 'Inspired by Azzaro Most Wanted', 'AZZARO MOST WANTED', null, 'Inspired by Azzaro Most Wanted — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cardamom, Toffee, Black Pepper.', '{"top":["Cardamom","Toffee","Black Pepper"],"heart":["Toffee","Cinnamon","Sage"],"base":["Amberwood","Bourbon Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0192', 'inspired-by-bulgari-aqua-pour-homme', 'Inspired by Bulgari Aqua Pour Homme', 'BULGARI AQUA POUR HOMME', 'https://www.makemyperfumestore.com/products/bulgari-bvlgari-aqua-pour-homme-atlantiqve-100ml/10', 'Inspired by Bulgari Aqua Pour Homme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Mandarin, Petitgrain, Orange.', '{"top":["Mandarin","Petitgrain","Orange"],"heart":["Seaweed","Lavender","Cotton Flower"],"base":["Mineral Amber","Cedarwood","Clary Sage"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0193', 'inspired-by-bulgari-men-in-black', 'Inspired by Bulgari Men in Black', 'BULGARI MEN IN BLACK', 'https://www.makemyperfumestore.com/products/bulgari-bvlgari-man-in-black-all-black-100-ml/39', 'Inspired by Bulgari Men in Black — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Spiced Rum, Tobacco, Cardamom.', '{"top":["Spiced Rum","Tobacco","Cardamom"],"heart":["Leather","Iris","Tuberose"],"base":["Tonka Bean","Guaiac Wood","Benzoin"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0194', 'inspired-by-bulgari-aqua-marine', 'Inspired by Bulgari Aqua Marine', 'BULGARI AQUA MARINE', null, 'Inspired by Bulgari Aqua Marine — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Neroli, Mandarin.', '{"top":["Grapefruit","Neroli","Mandarin"],"heart":["Posidonia Seaweed","Water Accord","Rosemary"],"base":["White Cedar","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0195', 'inspired-by-bulgari-wood-essence', 'Inspired by Bulgari Wood Essence', 'BULGARI WOOD ESSENCE', null, 'Inspired by Bulgari Wood Essence — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Italian Citrus, Coriander, Sugar.', '{"top":["Italian Citrus","Coriander","Sugar"],"heart":["Cypress","Vetiver","Cedarwood"],"base":["Benzoin","Smoked Woods"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0196', 'inspired-by-burberry-mr-burberry', 'Inspired by Burberry Mr Burberry', 'BURBERRY MR BURBERRY', null, 'Inspired by Burberry Mr Burberry — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Cardamom, Tarragon.', '{"top":["Grapefruit","Cardamom","Tarragon"],"heart":["Birch Leaf","Nutmeg","Cedar"],"base":["Sandalwood","Guaiac Wood","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0197', 'offer-bundle-6-variety-discovery-set', 'Offer Bundle: 6 Variety Discovery Set', 'OFFER STOCK 6 VERAITY', null, 'Offer Bundle: 6 Variety Discovery Set — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Neroli, Saffron.', '{"top":["Bergamot","Neroli","Saffron"],"heart":["Jasmine","Cardamom","Damask Rose"],"base":["Sandalwood","Agarwood","Vanilla"]}'::jsonb, 'bundle', 'gift-set-combo', 'preorder'),
  ('stock-mh0198', 'inspired-by-burberry-weekend', 'Inspired by Burberry Weekend', 'BURBERRY WEEKEND', null, 'Inspired by Burberry Weekend — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Lemon, Pineapple.', '{"top":["Grapefruit","Lemon","Pineapple"],"heart":["Ivy","Oakmoss","Sandalwood"],"base":["Honey","Amber","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0199', 'inspired-by-byredo-rose-of-no-mans-land', 'Inspired by Byredo Rose of No Mans Land', 'BYREDO ROSE OF NO MANS LAND', null, 'Inspired by Byredo Rose of No Mans Land — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pink Pepper, Turkish Rose.', '{"top":["Pink Pepper","Turkish Rose"],"heart":["Raspberry Blossom","Red Rose"],"base":["Papyrus","White Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0200', 'inspired-by-calvin-klein-one', 'Inspired by Calvin Klein One', 'CALVIN KLEIN ONE', null, 'Inspired by Calvin Klein One — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Green Tea, Pineapple.', '{"top":["Bergamot","Green Tea","Pineapple"],"heart":["Jasmine","Violet","Nutmeg"],"base":["Clean Musk","Cedar","Oakmoss"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0201', 'inspired-by-calvin-klein-eternity', 'Inspired by Calvin Klein Eternity', 'CALVIN KLEIN ETERNITY', null, 'Inspired by Calvin Klein Eternity — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Mandarin, Bergamot.', '{"top":["Lavender","Mandarin","Bergamot"],"heart":["Basil","Sage","Geranium"],"base":["Sandalwood","Vetiver","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0202', 'inspired-by-calvin-klein-be', 'Inspired by Calvin Klein Be', 'CALVIN KLEIN BE', null, 'Inspired by Calvin Klein Be — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Juniper Berry, Mint.', '{"top":["Lavender","Juniper Berry","Mint"],"heart":["White Peach","Magnolia","Green Grass"],"base":["White Musk","Sandalwood","Opoponax"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0203', 'inspired-by-carolina-herrera-212nyc', 'Inspired by Carolina Herrera 212nyc', 'CAROLINA HERRERA 212NYC', null, 'Inspired by Carolina Herrera 212nyc — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Green Leaves, Grapefruit, Bergamot.', '{"top":["Green Leaves","Grapefruit","Bergamot"],"heart":["Ginger","Gardenia","Violet"],"base":["Sandalwood","Incense","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0204', 'inspired-by-carolina-herrera-212sexy', 'Inspired by Carolina Herrera 212sexy', 'CAROLINA HERRERA 212SEXY', null, 'Inspired by Carolina Herrera 212sexy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Mandarin, Bergamot, Green Accord.', '{"top":["Mandarin","Bergamot","Green Accord"],"heart":["Cardamom","Black Pepper","Gardenia"],"base":["Vanilla","Guaiac Wood","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0205', 'inspired-by-carolina-herrera-vip', 'Inspired by Carolina Herrera VIP', 'CAROLINA HERRERA VIP', null, 'Inspired by Carolina Herrera VIP — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Passionfruit, Lime, Caviar Pepper.', '{"top":["Passionfruit","Lime","Caviar Pepper"],"heart":["Vodka Accord","Gin Botanicals","Ginger"],"base":["Amber","Leather","King Wood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0206', 'inspired-by-carolina-herrera-bad-boy', 'Inspired by Carolina Herrera Bad Boy', 'CAROLINA HERRERA BAD BOY', null, 'Inspired by Carolina Herrera Bad Boy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with White Pepper, Bergamot, Grapefruit.', '{"top":["White Pepper","Bergamot","Grapefruit"],"heart":["Cedar","Clary Sage"],"base":["Tonka Bean","Cacao","Amberwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0207', 'inspired-by-chanel-allure-homme-sports', 'Inspired by Chanel Allure Homme Sports', 'CHANEL ALLURE HOMME SPORTS', null, 'Inspired by Chanel Allure Homme Sports — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Blood Mandarin, Sea Notes, Aldehydes.', '{"top":["Blood Mandarin","Sea Notes","Aldehydes"],"heart":["Black Pepper","Neroli","Cedar"],"base":["Tonka Bean","White Musk","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0208', 'inspired-by-chanel-bleu-de-chanel', 'Inspired by Chanel Bleu de Chanel', 'CHANEL BLEU DE CHANEL', null, 'Inspired by Chanel Bleu de Chanel — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Lemon, Mint.', '{"top":["Grapefruit","Lemon","Mint"],"heart":["Ginger","Nutmeg","Iso E Super"],"base":["Incense","Vetiver","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0209', 'inspired-by-chopard-oud-malaki', 'Inspired by Chopard Oud Malaki', 'CHOPARD OUD MALAKI', null, 'Inspired by Chopard Oud Malaki — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Lavender, Artemisia.', '{"top":["Grapefruit","Lavender","Artemisia"],"heart":["Leather","Tobacco","Warm Spices"],"base":["Agarwood (Oud)","Ambergris"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0210', 'inspired-by-christian-dior-homme-intense', 'Inspired by Christian Dior Homme Intense', 'CHRISTIAN DIOR HOMME INTENSE', null, 'Inspired by Christian Dior Homme Intense — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Tuscan Lavender, Bergamot.', '{"top":["Tuscan Lavender","Bergamot"],"heart":["Iris","Ambrette","Pear"],"base":["Virginia Cedar","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0211', 'inspired-by-christian-dior-sauvage', 'Inspired by Christian Dior Sauvage', 'CHRISTIAN DIOR SAUVAGE', null, 'Inspired by Christian Dior Sauvage — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Calabrian Bergamot, Sichuan Pepper.', '{"top":["Calabrian Bergamot","Sichuan Pepper"],"heart":["Lavender","Ambroxan","Elemi"],"base":["Cedarwood","Labdanum","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0212', 'inspired-by-christian-dior-sauvage-elixir', 'Inspired by Christian Dior Sauvage Elixir', 'CHRISTIAN DIOR SAUVAGE ELIXIR', null, 'Inspired by Christian Dior Sauvage Elixir — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Nutmeg, Cinnamon, Cardamom.', '{"top":["Nutmeg","Cinnamon","Cardamom"],"heart":["Lavender","Spiced Woods"],"base":["Licorice","Sandalwood","Haitian Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0215', 'inspired-by-clinique-happy', 'Inspired by Clinique Happy', 'CLINIQUE HAPPY', null, 'Inspired by Clinique Happy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Mandarin, Lime, Sea Notes.', '{"top":["Mandarin","Lime","Sea Notes"],"heart":["Freesia","Jasmine","Rose"],"base":["Cypress","Cedar","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-5ad46533', 'inspired-by-cr7', 'Inspired by CR7', 'CR7 CR7', null, 'Inspired by CR7 — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Artemisia, Cardamom.', '{"top":["Bergamot","Artemisia","Cardamom"],"heart":["Lavender","Cinnamon","Cedar"],"base":["Tonka Bean","Musk","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0216', 'inspired-by-creed-aventus', 'Inspired by Creed Aventus', 'CREED AVENTUS', null, 'Inspired by Creed Aventus — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pineapple, Bergamot, Blackcurrant.', '{"top":["Pineapple","Bergamot","Blackcurrant"],"heart":["Birch","Patchouli","Moroccan Jasmine"],"base":["Oakmoss","Musk","Ambergris"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0217', 'inspired-by-creed-millesime-imperial', 'Inspired by Creed Millesime Imperial', 'CREED MILLESIME IMPERIAL', null, 'Inspired by Creed Millesime Imperial — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sea Salt, Sicilian Lemon, Mandarin.', '{"top":["Sea Salt","Sicilian Lemon","Mandarin"],"heart":["Iris","Marine Accord","Bergamot"],"base":["Musk","Sandalwood","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0218', 'inspired-by-creed-silver-mountain-water', 'Inspired by Creed Silver Mountain Water', 'CREED SILVER MOUNTAIN WATER', null, 'Inspired by Creed Silver Mountain Water — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Mandarin Orange.', '{"top":["Bergamot","Mandarin Orange"],"heart":["Green Tea","Blackcurrant","Mountain Air"],"base":["Musk","Petitgrain","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0219', 'inspired-by-davidoff-cool-water', 'Inspired by Davidoff Cool Water', 'DAVID OFF COOL WATER', null, 'Inspired by Davidoff Cool Water — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sea Water, Mint, Lavender.', '{"top":["Sea Water","Mint","Lavender"],"heart":["Geranium","Neroli","Sandalwood"],"base":["Musk","Oakmoss","Cedar"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0220', 'inspired-by-davidoff-cool-water-game', 'Inspired by Davidoff Cool Water Game', 'DAVID OFF COOL WATER GAME', null, 'Inspired by Davidoff Cool Water Game — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Watermelon, Grapefruit, Coriander.', '{"top":["Watermelon","Grapefruit","Coriander"],"heart":["Blackcurrant","Violet Leaf","Lavender"],"base":["Guaiac Wood","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-848d30c1', 'inspired-by-dior-fahrenheit', 'Inspired by Dior Fahrenheit', 'DIOR FAHRENHEIT', null, 'Inspired by Dior Fahrenheit — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sicilian Mandarin, Violet Flower, Nutmeg.', '{"top":["Sicilian Mandarin","Violet Flower","Nutmeg"],"heart":["Leather","Violet Leaf","Carnation"],"base":["Bourbon Vetiver","Cedar","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0221', 'inspired-by-diptyque-tamdao', 'Inspired by Diptyque Tamdao', 'DIPTYQ TAMDAO', null, 'Inspired by Diptyque Tamdao — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cypress, Myrtle, Rosewood.', '{"top":["Cypress","Myrtle","Rosewood"],"heart":["Mysore Sandalwood","Cedarwood"],"base":["Spices","Amber","White Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0213', 'inspired-by-dolce-gabbana-k', 'Inspired by Dolce & Gabbana K', 'DOLCE & GABBANA K', null, 'Inspired by Dolce & Gabbana K — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Blood Orange, Juniper Berry, Sicilian Lemon.', '{"top":["Blood Orange","Juniper Berry","Sicilian Lemon"],"heart":["Pimento","Clary Sage","Lavender"],"base":["Cedarwood","Vetiver","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0214', 'inspired-by-dolce-gabbana-velvet-desert-oud', 'Inspired by Dolce & Gabbana Velvet Desert Oud', 'DOLCE & GABBANA VELVET DESERT OUD', null, 'Inspired by Dolce & Gabbana Velvet Desert Oud — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Incense, Saffron.', '{"top":["Incense","Saffron"],"heart":["Oud","Amber"],"base":["Musk","Woody Notes"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0222', 'inspired-by-dolce-gabbana-light-blue-intense', 'Inspired by Dolce & Gabbana Light Blue Intense', 'DOLCE & GABBANA LIGHT BLUE INTENSE', null, 'Inspired by Dolce & Gabbana Light Blue Intense — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Mandarin.', '{"top":["Grapefruit","Mandarin"],"heart":["Juniper","Sea Water"],"base":["Amberwood","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0223', 'inspired-by-dolce-gabbana-the-one', 'Inspired by Dolce & Gabbana The One', 'DOLCE & GABBANA THE ONE', null, 'Inspired by Dolce & Gabbana The One — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Coriander, Basil.', '{"top":["Grapefruit","Coriander","Basil"],"heart":["Cardamom","Ginger","Orange Blossom"],"base":["Amber","Tobacco","Cedarwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0224', 'inspired-by-dunhill-desire-blue', 'Inspired by Dunhill Desire Blue', 'DUNHILL DESIRE BLUE', null, 'Inspired by Dunhill Desire Blue — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Litchi, Mandarin, Lotus.', '{"top":["Litchi","Mandarin","Lotus"],"heart":["Sea Notes","Orange","Rosewood"],"base":["Tonka Bean","Amber","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0225', 'inspired-by-dunhill-desire-red', 'Inspired by Dunhill Desire Red', 'DUNHILL DERSIRE RED', null, 'Inspired by Dunhill Desire Red — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Apple, Lemon, Bergamot.', '{"top":["Apple","Lemon","Bergamot"],"heart":["Rose","Teak Wood","Patchouli"],"base":["Vanilla","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0226', 'inspired-by-dunhill-icon', 'Inspired by Dunhill Icon', 'DUNHILL ICON', null, 'Inspired by Dunhill Icon — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Neroli, Bergamot, Black Pepper.', '{"top":["Neroli","Bergamot","Black Pepper"],"heart":["Lavender","Cardamom","Juniper"],"base":["Vetiver","Oakmoss","Iris"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0227', 'inspired-by-fendi-life-essence', 'Inspired by Fendi Life Essence', 'FENDI LIFE ESSENCE', null, 'Inspired by Fendi Life Essence — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Lemon, Cardamom.', '{"top":["Bergamot","Lemon","Cardamom"],"heart":["Cypress","Geranium","Jasmine"],"base":["Sandalwood","Oakmoss","Cedar"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0228', 'inspired-by-ferrari-black', 'Inspired by Ferrari Black', 'FERRARI BLACK', null, 'Inspired by Ferrari Black — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lime, Red Apple, Plum.', '{"top":["Lime","Red Apple","Plum"],"heart":["Cinnamon","Cardamom","Jasmine"],"base":["Amber","Vanilla","Cedar"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0229', 'inspired-by-ferrari-passion', 'Inspired by Ferrari Passion', 'FERRARI PASSION', null, 'Inspired by Ferrari Passion — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Sicilian Lemon.', '{"top":["Grapefruit","Sicilian Lemon"],"heart":["Caraway","Cypress","Lavender"],"base":["Suede","Oud","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0230', 'inspired-by-giorgio-armani-acqua-di-gio', 'Inspired by Giorgio Armani Acqua di Gio', 'GIORGIO ARMANI ACQUA DI GIO', 'https://www.makemyperfumestore.com/products/giorgio-armani-acqua-di-gio-100ml/135', 'Inspired by Giorgio Armani Acqua di Gio — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lime, Lemon, Bergamot.', '{"top":["Lime","Lemon","Bergamot"],"heart":["Sea Notes","Calone","Rosemary"],"base":["White Musk","Cedar","Oakmoss"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0231', 'inspired-by-giorgio-armani-profumo', 'Inspired by Giorgio Armani Profumo', 'GIORGIO ARMANI PROFUMO', 'https://www.makemyperfumestore.com/products/giorgio-armani-acqua-di-gio-profumo-100ml/132', 'Inspired by Giorgio Armani Profumo — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sea Notes, Bergamot.', '{"top":["Sea Notes","Bergamot"],"heart":["Rosemary","Sage","Geranium"],"base":["Incense","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0232', 'inspired-by-giorgio-armani-profondo', 'Inspired by Giorgio Armani Profondo', 'GIORGIO ARMANI PROFONDO', 'https://www.makemyperfumestore.com/products/giorgio-armani-acqua-di-gio-profundo-100ml/129', 'Inspired by Giorgio Armani Profondo — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sea Notes, Aquozone, Green Mandarin.', '{"top":["Sea Notes","Aquozone","Green Mandarin"],"heart":["Rosemary","Lavender","Cypress"],"base":["Mineral Notes","Patchouli","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0233', 'inspired-by-giorgio-armani-code-absolu', 'Inspired by Giorgio Armani Code Absolu', 'GIORGIO ARMANI CODE ABSOLU', null, 'Inspired by Giorgio Armani Code Absolu — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Green Mandarin, Apple.', '{"top":["Green Mandarin","Apple"],"heart":["Nutmeg","Orange Blossom","Carrot Seeds"],"base":["Tonka Bean","Suede","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0234', 'inspired-by-giorgio-armani-stronger-with-you', 'Inspired by Giorgio Armani Stronger With You', 'GIORGIO ARMANI STRONGER WITH YOU', 'https://www.makemyperfumestore.com/products/giorgio-armani-stronger-with-you-100ml/123', 'Inspired by Giorgio Armani Stronger With You — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cardamom, Pink Pepper, Violet Leaf.', '{"top":["Cardamom","Pink Pepper","Violet Leaf"],"heart":["Sage","Cinnamon","Lavender"],"base":["Glazed Chestnut","Vanilla","Amberwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0235', 'inspired-by-giorgio-armani-black-oud-profumo', 'Inspired by Giorgio Armani Black Oud Profumo', 'GIORGIO ARMANI BLACK OUD PROFUMO', null, 'Inspired by Giorgio Armani Black Oud Profumo — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Black Pepper.', '{"top":["Bergamot","Black Pepper"],"heart":["Agarwood (Oud)","Incense","Rose"],"base":["Dark Amber","Leather"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0236', 'inspired-by-giorgio-armani-prive-oud-royale', 'Inspired by Giorgio Armani Prive Oud Royale', 'GIORGIO ARMANI PRIVE OUD ROYALE', 'https://www.makemyperfumestore.com/products/giorgio-armani-armani-prive-oud-royal-100ml/117', 'Inspired by Giorgio Armani Prive Oud Royale — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Saffron, Damask Rose.', '{"top":["Saffron","Damask Rose"],"heart":["Agarwood","Incense"],"base":["Sandalwood","Amber","Guaiac Wood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0237', 'inspired-by-givenchy-blue-label', 'Inspired by Givenchy Blue Label', 'GIVENCHEY BLUE LABEL', 'https://www.makemyperfumestore.com/products/givenchy-givenchy-pour-homme-blue-label-100ml/114', 'Inspired by Givenchy Blue Label — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Bergamot.', '{"top":["Grapefruit","Bergamot"],"heart":["Lavender","Pepper","Cardamom"],"base":["Vetiver","Cedar","Olibanum"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0238', 'inspired-by-givenchy-gentleman', 'Inspired by Givenchy Gentleman', 'GIVENCHEY GENTLEMEN', 'https://www.makemyperfumestore.com/products/givenchy-gentleman-2017-100ml/111', 'Inspired by Givenchy Gentleman — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Black Pepper, Lavender, Bergamot.', '{"top":["Black Pepper","Lavender","Bergamot"],"heart":["Orris","Cloves","Cinnamon"],"base":["Black Vanilla Husk","Patchouli","Tol\u00f9 Balsam"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0239', 'inspired-by-gucci-guilty', 'Inspired by Gucci Guilty', 'GUCCI GUILTY', 'https://www.makemyperfumestore.com/products/gucci-guilty-eau-100ml/108', 'Inspired by Gucci Guilty — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Amalfi Lemon.', '{"top":["Lavender","Amalfi Lemon"],"heart":["African Orange Flower"],"base":["Virginia Cedar","Patchouli","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0240', 'inspired-by-gucci-oud', 'Inspired by Gucci Oud', 'GUCCI OUD', 'https://www.makemyperfumestore.com/products/gucci-oud-100ml/105', 'Inspired by Gucci Oud — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pear, Raspberry, Saffron.', '{"top":["Pear","Raspberry","Saffron"],"heart":["Bulgarian Rose","Orange Blossom"],"base":["Agarwood (Oud)","Amber","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0241', 'inspired-by-gucci-voice-of-the-snake', 'Inspired by Gucci Voice of The Snake', 'GUCCI VOICE OF THE SNAKE', 'https://www.makemyperfumestore.com/products/gucci-the-voice-of-the-snake-eau-de-parfum-100ml/102', 'Inspired by Gucci Voice of The Snake — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Saffron, Oud.', '{"top":["Saffron","Oud"],"heart":["Oud Wood","Patchouli"],"base":["Saffron","Dry Woods"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0242', 'inspired-by-gucci-guilty-intense', 'Inspired by Gucci Guilty Intense', 'GUCCI GUITY INTENSE', 'https://www.makemyperfumestore.com/products/gucci-gucci-guilty-intense-pour-homme-100ml/99', 'Inspired by Gucci Guilty Intense — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Coriander, Amalfi Lemon.', '{"top":["Lavender","Coriander","Amalfi Lemon"],"heart":["Orange Blossom","Neroli"],"base":["Patchouli","Cedar","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0243', 'inspired-by-hermes-terre-de-hermes', 'Inspired by Hermes Terre de Hermes', 'HERMES TERRE DE HERMES', 'https://www.makemyperfumestore.com/products/hermes-terre-dhermes-pure-parfum-100ml/96', 'Inspired by Hermes Terre de Hermes — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bitter Orange, Grapefruit.', '{"top":["Bitter Orange","Grapefruit"],"heart":["Flint","Black Pepper","Pelargonium"],"base":["Vetiver","Atlas Cedar","Benzoin"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-bdf6b8ec', 'inspired-by-hugo-boss-scent', 'Inspired by Hugo Boss Scent', 'HUGO BOSS SCENT', null, 'Inspired by Hugo Boss Scent — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Ginger, Mandarin, Bergamot.', '{"top":["Ginger","Mandarin","Bergamot"],"heart":["Maninka Fruit","Lavender"],"base":["Leather","Woody Notes"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0244', 'inspired-by-hugo-boss-orange-man', 'Inspired by Hugo Boss Orange Man', 'HUGO BOSS ORANGE MAN', null, 'Inspired by Hugo Boss Orange Man — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Crisp Red Apple, Coriander.', '{"top":["Crisp Red Apple","Coriander"],"heart":["Incense","Sichuan Pepper"],"base":["Vanilla","Bubinga Wood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0245', 'inspired-by-hugo-boss-bottled-night', 'Inspired by Hugo Boss Bottled Night', 'HUGO BOSS BOTTLED NIGHT', 'https://www.makemyperfumestore.com/products/hugo-boss-boss-bottled-night-100ml/93', 'Inspired by Hugo Boss Bottled Night — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Birch.', '{"top":["Lavender","Birch"],"heart":["Violet","Warm Woods"],"base":["Musky Woods","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0246', 'inspired-by-hugo-boss-hugo-man', 'Inspired by Hugo Boss Hugo Man', 'HUGO BOSS HUGO MAN', 'https://www.makemyperfumestore.com/products/hugo-boss-hugo-man-100ml/90', 'Inspired by Hugo Boss Hugo Man — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Green Apple, Mint, Lavender.', '{"top":["Green Apple","Mint","Lavender"],"heart":["Pine","Sage","Geranium"],"base":["Fir Balsam","Cedar","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0247', 'inspired-by-issey-miyake-pour-homme', 'Inspired by Issey Miyake Pour Homme', 'ISSEYMIYAKE POUR HOMME', 'https://www.makemyperfumestore.com/products/issey-miyake-leau-dissey-pour-homme-100ml/87', 'Inspired by Issey Miyake Pour Homme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Yuzu, Lemon, Bergamot.', '{"top":["Yuzu","Lemon","Bergamot"],"heart":["Water Lily","Nutmeg","Blue Lotus"],"base":["Vetiver","Cedar","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0248', 'inspired-by-issey-miyake-intense', 'Inspired by Issey Miyake Intense', 'ISSEYMIYAKE INTENSE', 'https://www.makemyperfumestore.com/products/issey-miyake-leau-dissey-pour-homme-in-fragrance-100ml/84', 'Inspired by Issey Miyake Intense — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Yuzu, Bergamot, Sweet Orange.', '{"top":["Yuzu","Bergamot","Sweet Orange"],"heart":["Nutmeg","Incense","Cinnamon"],"base":["Black Amber","Benzoin","Papyrus"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-f78e84d9', 'inspired-by-jaguar-classic', 'Inspired by Jaguar Classic', 'JAGUAR CLASSIC', 'https://www.makemyperfumestore.com/products/jaquar-classic-black-100ml/75', 'Inspired by Jaguar Classic — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Orange, Juniper, Basil.', '{"top":["Orange","Juniper","Basil"],"heart":["Lotus","Orange Blossom","Ginger"],"base":["Sandalwood","Benzoin","White Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0249', 'inspired-by-jean-paul-gaultier-ultra-male', 'Inspired by Jean Paul Gaultier Ultra Male', 'JEAN PAUL GAULTIER ULTRA MALE', 'https://www.makemyperfumestore.com/products/jean-paul-gaultier-ultra-male-100-ml/81', 'Inspired by Jean Paul Gaultier Ultra Male — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pear, Black Lavender, Mint.', '{"top":["Pear","Black Lavender","Mint"],"heart":["Cinnamon","Clary Sage","Caraway"],"base":["Black Vanilla Husk","Amber","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0250', 'inspired-by-jean-paul-gaultier-le-male-le-parfum', 'Inspired by Jean Paul Gaultier le Male le Parfum', 'JEAN PAUL GAULTIER LE MALE LE', null, 'Inspired by Jean Paul Gaultier le Male le Parfum — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cardamom.', '{"top":["Cardamom"],"heart":["Lavender","Iris"],"base":["Vanilla","Oriental Woods"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-3afa4379', 'inspired-by-jean-paul-gaultier-le-male', 'Inspired by Jean Paul Gaultier le Male', 'JEAN PAUL GAUTIER LEMALE', null, 'Inspired by Jean Paul Gaultier le Male — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Mint, Bergamot.', '{"top":["Lavender","Mint","Bergamot"],"heart":["Cinnamon","Cumin","Orange Blossom"],"base":["Vanilla","Tonka Bean","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0252', 'inspired-by-jimmy-choo-choo', 'Inspired by Jimmy Choo Choo', 'JIMMY CHOO CHOO', 'https://www.makemyperfumestore.com/products/jimmy-choo-100ml/78', 'Inspired by Jimmy Choo Choo — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Melon, Mandarin.', '{"top":["Melon","Mandarin"],"heart":["Pink Pepper","Pineapple Leaf","Lavender"],"base":["Suede","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0251', 'inspired-by-jpg-scandal', 'Inspired by Jpg Scandal', 'JPG SCANDAL', null, 'Inspired by Jpg Scandal — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Clary Sage, Mandarin.', '{"top":["Clary Sage","Mandarin"],"heart":["Caramel","Tonka Bean"],"base":["Vetiver","Roasted Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0253', 'inspired-by-kilian-black-phantom', 'Inspired by Kilian Black Phantom', 'KILLIAN BLACK PHANTOM', null, 'Inspired by Kilian Black Phantom — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Dark Rum, Cyanide Almond.', '{"top":["Dark Rum","Cyanide Almond"],"heart":["Roasted Coffee","Dark Chocolate","Caramel"],"base":["Sandalwood","Heliotrope","Sugar Cane"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0254', 'inspired-by-kilian-angels-share', 'Inspired by Kilian Angels Share', 'KILLIAN ANGLE SHARE', null, 'Inspired by Kilian Angels Share — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cognac.', '{"top":["Cognac"],"heart":["Cinnamon","Tonka Bean","Oak"],"base":["Praline","Vanilla","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0255', 'inspired-by-kilian-intoxicated', 'Inspired by Kilian Intoxicated', 'KILLIAN INTOXICATED', null, 'Inspired by Kilian Intoxicated — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Turkish Coffee, Green Cardamom.', '{"top":["Turkish Coffee","Green Cardamom"],"heart":["Nutmeg","Cinnamon"],"base":["Mocha Amber","Tobacco"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0256', 'inspired-by-lacoste-12-12-black', 'Inspired by Lacoste 12.12. Black', 'LACOSTE 12.12. BLACK', null, 'Inspired by Lacoste 12.12. Black — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Watermelon, Basil, Verbena.', '{"top":["Watermelon","Basil","Verbena"],"heart":["Dark Chocolate","Cashmeran","Patchouli"],"base":["Coumarin","Woody Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0257', 'inspired-by-lacoste-red', 'Inspired by Lacoste Red', 'LACOSTE RED', 'https://www.makemyperfumestore.com/products/lacoste-eau-de-lacoste-12-12-red-100ml/69', 'Inspired by Lacoste Red — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Green Apple, Thuja.', '{"top":["Green Apple","Thuja"],"heart":["Pine","Jasmine","Cedar"],"base":["Patchouli","Vetiver","White Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0258', 'inspired-by-lancome-oud-boutique', 'Inspired by Lancome Oud Boutique', 'LANCOME OUD BOUTIQUE', null, 'Inspired by Lancome Oud Boutique — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Agarwood (Oud), Incense.', '{"top":["Agarwood (Oud)","Incense"],"heart":["Saffron","May Rose"],"base":["Praline","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0259', 'inspired-by-louis-vuitton-afternoon-swim', 'Inspired by Louis Vuitton Afternoon Swim', 'LOUISE VUITTON AFTERNOON SWIM', 'https://www.makemyperfumestore.com/products/louis-vitton-afternoon-swim-100ml/66', 'Inspired by Louis Vuitton Afternoon Swim — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sicilian Orange, Mandarin, Bergamot.', '{"top":["Sicilian Orange","Mandarin","Bergamot"],"heart":["Ginger","Aquatic Accord"],"base":["Ambergris","Clean Driftwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0260', 'inspired-by-louis-vuitton-ombre-nomade', 'Inspired by Louis Vuitton Ombre Nomade', 'LOUISE VUITTON OMBRE NOMADE', 'https://www.makemyperfumestore.com/products/louis-vuitton-ombre-nomade-100ml/63', 'Inspired by Louis Vuitton Ombre Nomade — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Saffron, Raspberry.', '{"top":["Saffron","Raspberry"],"heart":["Rose","Geranium","Birch"],"base":["Agarwood (Oud)","Incense","Leather"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-4322809f', 'inspired-by-louis-vuitton-imagination', 'Inspired by Louis Vuitton Imagination', 'LOUISE VUITTON IMAGINATION', null, 'Inspired by Louis Vuitton Imagination — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Citron, Calabrian Bergamot, Sicilian Orange.', '{"top":["Citron","Calabrian Bergamot","Sicilian Orange"],"heart":["Neroli","Nigerian Ginger","Cinnamon"],"base":["Chinese Black Tea","Ambroxan","Guaiac Wood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-ddc27373', 'inspired-by-louis-vuitton-pacific-chill', 'Inspired by Louis Vuitton Pacific Chill', 'LOUISE VUITTON PACIFIC CHILL', null, 'Inspired by Louis Vuitton Pacific Chill — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Citron, Orange, Mint.', '{"top":["Citron","Orange","Mint","Blackcurrant"],"heart":["Apricot","Basil","Carrot Seed","Rose"],"base":["Fig","Dates","Ambrette"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0261', 'inspired-by-maison-francis-kurkdjian-baccarat-rouge-540', 'Inspired by Maison Francis Kurkdjian Baccarat Rouge 540', 'MAISON FRANCIS KURKDJIAN BACCART ROUGE 540', 'https://www.makemyperfumestore.com/products/maison-francis-kurdjian-baccarat-rouge-540-100-ml/60', 'Inspired by Maison Francis Kurkdjian Baccarat Rouge 540 — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Saffron, Jasmine.', '{"top":["Saffron","Jasmine"],"heart":["Amberwood","Ambergris"],"base":["Fir Resin","Cedarwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0262', 'inspired-by-mancera-red-tobacco', 'Inspired by Mancera Red Tobacco', 'MANCERA RED TOBACCO', 'https://www.makemyperfumestore.com/products/mancera-red-tobacco-100-ml/57', 'Inspired by Mancera Red Tobacco — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cinnamon, Agarwood, Saffron.', '{"top":["Cinnamon","Agarwood","Saffron","Pear"],"heart":["Patchouli","Jasmine"],"base":["Tobacco","Madagascar Vanilla","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0263', 'inspired-by-mancera-roses-vanilla', 'Inspired by Mancera Roses Vanilla', 'MANCERA ROSES VANILLA', 'https://www.makemyperfumestore.com/products/mancera-roses-vanille-100-ml/54', 'Inspired by Mancera Roses Vanilla — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Calabrian Lemon, Water Notes.', '{"top":["Calabrian Lemon","Water Notes"],"heart":["Turkish Rose","Sugar"],"base":["Vanilla","White Musk","Cedar"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0264', 'inspired-by-mercedes-benz-men', 'Inspired by Mercedes Benz Men', 'MERCEDES BENZ MEN', 'https://www.makemyperfumestore.com/products/mercedes-benz-man-100-ml/51', 'Inspired by Mercedes Benz Men — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Calabrian Lemon, Pear.', '{"top":["Bergamot","Calabrian Lemon","Pear"],"heart":["Cedar Leaf","Geranium","Violet"],"base":["Vetiver","Cedarwood","Oakmoss"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0265', 'inspired-by-montblanc-emblem', 'Inspired by Montblanc Emblem', 'MONTBLAC EMBLEM', 'https://www.makemyperfumestore.com/products/montblanc-emblem-100-ml/48', 'Inspired by Montblanc Emblem — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Clary Sage, Cardamom, Grapefruit.', '{"top":["Clary Sage","Cardamom","Grapefruit"],"heart":["Violet Leaf","Cinnamon"],"base":["Tonka Bean","Woods"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0266', 'inspired-by-montblanc-explorer', 'Inspired by Montblanc Explorer', 'MONTBLAC EXPLOPER', 'https://www.makemyperfumestore.com/products/montblanc-explorer-100ml/45', 'Inspired by Montblanc Explorer — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Pink Pepper, Clary Sage.', '{"top":["Bergamot","Pink Pepper","Clary Sage"],"heart":["Haitian Vetiver","Leather"],"base":["Ambroxan","Akigalawood","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0267', 'inspired-by-montblanc-legend', 'Inspired by Montblanc Legend', 'MONTBLAC LEGEND', 'https://www.makemyperfumestore.com/products/montblanc-legend-100-ml/42', 'Inspired by Montblanc Legend — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Pineapple, Bergamot.', '{"top":["Lavender","Pineapple","Bergamot"],"heart":["Red Apple","Dried Fruits","Oakmoss"],"base":["Tonka Bean","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0268', 'inspired-by-moschino-toy-boy', 'Inspired by Moschino Toy Boy', 'MOCHINO TOY BOY', 'https://www.makemyperfumestore.com/products/moschino-toy-boy-100-ml/37', 'Inspired by Moschino Toy Boy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pink Pepper, Pear, Indonesian Nutmeg.', '{"top":["Pink Pepper","Pear","Indonesian Nutmeg"],"heart":["Rose","Magnolia","Clove"],"base":["Cashmeran","Haitian Vetiver","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0269', 'inspired-by-nasomatto-black-afgano', 'Inspired by Nasomatto Black Afgano', 'NASOMATTO BLACK AFGANO', 'https://www.makemyperfumestore.com/products/nasomatto-black-afgano-100-ml/34', 'Inspired by Nasomatto Black Afgano — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cannabis Accord, Green Notes.', '{"top":["Cannabis Accord","Green Notes"],"heart":["Resins","Woody Notes","Coffee","Tobacco"],"base":["Incense","Agarwood (Oud)"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0270', 'inspired-by-paco-rabanne-black-xs', 'Inspired by Paco Rabanne Black Xs', 'PACO RABANNE BLACK XS', 'https://www.makemyperfumestore.com/products/paco-rabanne-black-xs-100-ml/31', 'Inspired by Paco Rabanne Black Xs — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lemon, Sage, Tagetes.', '{"top":["Lemon","Sage","Tagetes"],"heart":["Praline","Cinnamon","Black Cardamom"],"base":["Ebony Wood","Black Amber","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0271', 'inspired-by-paco-rabanne-invictus', 'Inspired by Paco Rabanne Invictus', 'PACO RABANNE INVCTUS', null, 'Inspired by Paco Rabanne Invictus — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sea Notes, Grapefruit, Mandarin.', '{"top":["Sea Notes","Grapefruit","Mandarin"],"heart":["Bay Leaf","Jasmine"],"base":["Ambergris","Guaiac Wood","Oakmoss"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0272', 'inspired-by-paco-rabanne-one-million', 'Inspired by Paco Rabanne One Million', 'PACO RABANNE ONE MILLION', null, 'Inspired by Paco Rabanne One Million — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Blood Mandarin, Grapefruit, Mint.', '{"top":["Blood Mandarin","Grapefruit","Mint"],"heart":["Cinnamon","Spicy Notes","Rose"],"base":["Amber","Leather","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0273', 'inspired-by-paco-rabanne-one-million-lucky', 'Inspired by Paco Rabanne One Million Lucky', 'PACO RABANNE ONE MILLION LUCKY', 'https://www.makemyperfumestore.com/products/1-million-lucky-100-ml/25', 'Inspired by Paco Rabanne One Million Lucky — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Plum, Ozonic Notes, Grapefruit.', '{"top":["Plum","Ozonic Notes","Grapefruit"],"heart":["Hazelnut","Honey","Cedar"],"base":["Amberwood","Patchouli","Oakmoss"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0274', 'inspired-by-paco-rabanne-one-million-prive', 'Inspired by Paco Rabanne One Million Prive', 'PACO RABANNE ONE MILLION PRIVE', 'https://www.makemyperfumestore.com/products/1-million-prive-100-ml/22', 'Inspired by Paco Rabanne One Million Prive — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cinnamon, Blood Mandarin.', '{"top":["Cinnamon","Blood Mandarin"],"heart":["Tobacco","Myrrh"],"base":["Tonka Bean","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-41239083', 'inspired-by-paco-rabanne-one-million-elixir', 'Inspired by Paco Rabanne One Million Elixir', 'PACO RABANNE ONE MILLION ELIXIR', null, 'Inspired by Paco Rabanne One Million Elixir — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Davana, Apple.', '{"top":["Davana","Apple"],"heart":["Damask Rose","Osmanthus","Cedar"],"base":["Vanilla Absolute","Tonka Bean","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0275', 'inspired-by-parfums-de-marly-pegasus', 'Inspired by Parfums de Marly Pegasus', 'PARFUM DE MARLEY PEGASUS', null, 'Inspired by Parfums de Marly Pegasus — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cypress, Bergamot, Heliotrope.', '{"top":["Cypress","Bergamot","Heliotrope"],"heart":["Jasmine","Lavender","Bitter Almond"],"base":["Vanilla","Amber","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0276', 'inspired-by-parfums-de-marly-herod', 'Inspired by Parfums de Marly Herod', 'PARFUM DE MARLEY HEROD', null, 'Inspired by Parfums de Marly Herod — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cinnamon, Pepperwood.', '{"top":["Cinnamon","Pepperwood"],"heart":["Tobacco Leaf","Incense","Osmanthus"],"base":["Vanilla","Iso E Super","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0277', 'inspired-by-parfums-de-marly-layton', 'Inspired by Parfums de Marly Layton', 'PARFUM DE MARLEY LAYTON', null, 'Inspired by Parfums de Marly Layton — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Apple, Lavender, Bergamot.', '{"top":["Apple","Lavender","Bergamot","Mandarin"],"heart":["Geranium","Violet","Jasmine"],"base":["Vanilla","Cardamom","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0278', 'inspired-by-prada-l-homme', 'Inspired by Prada L''homme', 'PRADA L HOMME', 'https://www.makemyperfumestore.com/products/prada-i-homme-100-ml/16', 'Inspired by Prada L''homme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Neroli, Black Pepper, Cardamom.', '{"top":["Neroli","Black Pepper","Cardamom"],"heart":["Iris","Violet","Amber"],"base":["Cedarwood","Patchouli","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0279', 'inspired-by-prada-l-homme-intense', 'Inspired by Prada L''homme Intense', 'PRADA L HOMME INTENSE', 'https://www.makemyperfumestore.com/products/i-homme-intense-100-ml/19', 'Inspired by Prada L''homme Intense — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Iris.', '{"top":["Iris"],"heart":["Amber","Patchouli"],"base":["Tonka Bean","Leather","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0280', 'inspired-by-prada-luna-rossa-carbon', 'Inspired by Prada Luna Rossa Carbon', 'PRADA LUNA ROSSA CARBON', 'https://www.makemyperfumestore.com/products/prada-luna-rossa-carbon-100ml/13', 'Inspired by Prada Luna Rossa Carbon — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Black Pepper.', '{"top":["Bergamot","Black Pepper"],"heart":["Lavender","Metallic Accord","Coal"],"base":["Patchouli","Ambroxan"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0281', 'inspired-by-ralph-lauren-polo-blue', 'Inspired by Ralph Lauren Polo Blue', 'RALPH LAUREN POLO BLUE', null, 'Inspired by Ralph Lauren Polo Blue — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cucumber, Melon, Mandarin.', '{"top":["Cucumber","Melon","Mandarin"],"heart":["Basil","Sage","Geranium"],"base":["Suede","Woody Notes","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-7d21fba2', 'inspired-by-rasasi-hawas', 'Inspired by Rasasi Hawas', 'RASASE HAWAS', null, 'Inspired by Rasasi Hawas — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Apple, Bergamot, Lemon.', '{"top":["Apple","Bergamot","Lemon","Cinnamon"],"heart":["Watery Notes","Plum","Cardamom"],"base":["Ambergris","Musk","Driftwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0282', 'inspired-by-rasasi-blue-for-men', 'Inspired by Rasasi Blue For Men', 'RASASE BLUE FOR MEN', null, 'Inspired by Rasasi Blue For Men — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Mint, Mandarin.', '{"top":["Mint","Mandarin"],"heart":["Coriander","Geranium","Jasmine","Pepper"],"base":["Woody Notes","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0283', 'inspired-by-rasasi-daarej', 'Inspired by Rasasi Daarej', 'RASASE DAAREJ', null, 'Inspired by Rasasi Daarej — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cumin, Cardamom, Artemisia.', '{"top":["Cumin","Cardamom","Artemisia"],"heart":["Rose","Orris Root"],"base":["Vanilla","Tonka Bean","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0284', 'inspired-by-roja-dove-amber-aoud', 'Inspired by Roja Dove Amber Aoud', 'ROJA DOVE AMBER AOUD', null, 'Inspired by Roja Dove Amber Aoud — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Bergamot, Lime.', '{"top":["Bergamot","Lime"],"heart":["Rose de Mai","Jasmine","Fig"],"base":["Ambergris","Agarwood (Oud)","Saffron"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0285', 'inspired-by-roja-dove-elysium', 'Inspired by Roja Dove Elysium', 'ROJA DOVE ELYSIUM', null, 'Inspired by Roja Dove Elysium — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Grapefruit, Lemon, Bergamot.', '{"top":["Grapefruit","Lemon","Bergamot","Lime"],"heart":["Vetiver","Juniper Berry","Blackcurrant"],"base":["Ambergris","Leather","Benzoin"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0286', 'inspired-by-thierry-mugler-amen-pure-havane', 'Inspired by Thierry Mugler Amen Pure Havane', 'THEIRY MUGLER AMEN PURE HAVANE', null, 'Inspired by Thierry Mugler Amen Pure Havane — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Tobacco, White Honey.', '{"top":["Tobacco","White Honey"],"heart":["Vanilla","Cacao","Patchouli"],"base":["Amber","Styrax","Labdanum"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0287', 'inspired-by-tom-ford-lost-cherry', 'Inspired by Tom Ford Lost Cherry', 'TOM FORD LOST CHERRY', null, 'Inspired by Tom Ford Lost Cherry — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Black Cherry, Bitter Almond, Cherry Liqueur.', '{"top":["Black Cherry","Bitter Almond","Cherry Liqueur"],"heart":["Sour Cherry","Plum","Turkish Rose"],"base":["Tonka Bean","Peru Balsam","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0288', 'inspired-by-tom-ford-ombre-leather', 'Inspired by Tom Ford Ombre Leather', 'TOM FORD OMBRE LEATHER', null, 'Inspired by Tom Ford Ombre Leather — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cardamom.', '{"top":["Cardamom"],"heart":["Leather","Jasmine Sambac"],"base":["Amber","Moss","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0289', 'inspired-by-tom-ford-tuscan-leather', 'Inspired by Tom Ford Tuscan Leather', 'TOM FORD TUSCAN LEATHER', null, 'Inspired by Tom Ford Tuscan Leather — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Saffron, Raspberry, Thyme.', '{"top":["Saffron","Raspberry","Thyme"],"heart":["Olibanum","Night-blooming Jasmine"],"base":["Leather","Suede","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0290', 'inspired-by-tom-ford-oud-fleur', 'Inspired by Tom Ford Oud Fleur', 'TOM FORD OUD FLEUR', null, 'Inspired by Tom Ford Oud Fleur — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Turkish Rose, Cardamom, Ginger.', '{"top":["Turkish Rose","Cardamom","Ginger"],"heart":["Agarwood (Oud)","Patchouli","Sandalwood"],"base":["Resins","Castoreum"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0291', 'inspired-by-tom-ford-oud-wood', 'Inspired by Tom Ford Oud Wood', 'TOM FORD OUD WOOD', null, 'Inspired by Tom Ford Oud Wood — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Rosewood, Cardamom, Chinese Pepper.', '{"top":["Rosewood","Cardamom","Chinese Pepper"],"heart":["Agarwood (Oud)","Sandalwood","Vetiver"],"base":["Tonka Bean","Amber","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0292', 'inspired-by-tom-ford-tobacco-vanilla', 'Inspired by Tom Ford Tobacco Vanilla', 'TOM FORD TOBACCO VANILLA', null, 'Inspired by Tom Ford Tobacco Vanilla — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Tobacco Leaf, Warm Spices.', '{"top":["Tobacco Leaf","Warm Spices"],"heart":["Vanilla","Cacao","Tonka Bean"],"base":["Dried Fruits","Woody Notes"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-8a3aae16', 'inspired-by-tom-ford-noir-extreme', 'Inspired by Tom Ford Noir Extreme', 'TOM FORD NOIR EXTREME', null, 'Inspired by Tom Ford Noir Extreme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cardamom, Nutmeg, Saffron.', '{"top":["Cardamom","Nutmeg","Saffron"],"heart":["Kulfi Accord","Rose","Mastic","Jasmine"],"base":["Vanilla","Amber","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-16683696', 'inspired-by-tom-ford-black-orchid', 'Inspired by Tom Ford Black Orchid', 'TOM FORD BLACK ORCHID', null, 'Inspired by Tom Ford Black Orchid — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Black Truffle, Ylang-Ylang, Bergamot.', '{"top":["Black Truffle","Ylang-Ylang","Bergamot"],"heart":["Black Orchid","Spices","Lotus Wood"],"base":["Dark Chocolate","Incense","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0293', 'inspired-by-tommy-hilfiger-tommy-boy', 'Inspired by Tommy Hilfiger Tommy Boy', 'TOMMY HILFIGER TOMMY BOY', null, 'Inspired by Tommy Hilfiger Tommy Boy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Mint, Bergamot, Grapefruit.', '{"top":["Mint","Bergamot","Grapefruit","Lavender"],"heart":["Cranberry","Granny Smith Apple","Rose"],"base":["Cactus","Cotton Flower","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0294', 'inspired-by-versace-dylan-blue', 'Inspired by Versace Dylan Blue', 'VERSACE DYLAN BLUE', null, 'Inspired by Versace Dylan Blue — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Calabrian Bergamot, Grapefruit, Water Notes.', '{"top":["Calabrian Bergamot","Grapefruit","Water Notes"],"heart":["Ambroxan","Black Pepper","Papyrus"],"base":["Incense","Musk","Tonka Bean"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0295', 'inspired-by-versace-eros', 'Inspired by Versace Eros', 'VERSACE EROS', null, 'Inspired by Versace Eros — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Mint, Green Apple, Lemon.', '{"top":["Mint","Green Apple","Lemon"],"heart":["Tonka Bean","Ambroxan","Geranium"],"base":["Madagascar Vanilla","Virginian Cedar","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0296', 'inspired-by-versace-pour-homme', 'Inspired by Versace Pour Homme', 'VERSACE POUR HOMME', null, 'Inspired by Versace Pour Homme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lemon, Bergamot, Neroli.', '{"top":["Lemon","Bergamot","Neroli"],"heart":["Hyacinth","Cedar","Clary Sage"],"base":["Tonka Bean","Musk","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-ae0cb4c1', 'inspired-by-viktor-rolf-spicebomb-extreme', 'Inspired by Viktor & Rolf Spicebomb Extreme', 'VIKTOR & ROLF SPICEBOMB EXTREME', null, 'Inspired by Viktor & Rolf Spicebomb Extreme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Black Pepper, Cumin, Cinnamon.', '{"top":["Black Pepper","Cumin","Cinnamon"],"heart":["Black Bourbon Vanilla","Tobacco"],"base":["Amber","Incense"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0298', 'inspired-by-ysl-y', 'Inspired by YSL Y', 'YSL Y', null, 'Inspired by YSL Y — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Apple, Ginger, Bergamot.', '{"top":["Apple","Ginger","Bergamot"],"heart":["Sage","Juniper Berries","Geranium"],"base":["Amberwood","Tonka Bean","Cedar"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0299', 'inspired-by-ysl-tuxedo', 'Inspired by YSL Tuxedo', 'YSL TUXEDO', null, 'Inspired by YSL Tuxedo — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Violet Leaf, Bergamot, Coriander.', '{"top":["Violet Leaf","Bergamot","Coriander"],"heart":["Black Pepper","Rose","Lily-of-the-Valley"],"base":["Patchouli","Ambergris","Bourbon Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0300', 'inspired-by-ysl-supreme-bouquet', 'Inspired by YSL Supreme Bouquet', 'YSL SUPREME BOUQUET', null, 'Inspired by YSL Supreme Bouquet — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pink Pepper, Bergamot.', '{"top":["Pink Pepper","Bergamot"],"heart":["Tuberose","Ylang-Ylang"],"base":["Amber","Woody Notes","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0301', 'inspired-by-ysl-la-nuit-de-lhomme', 'Inspired by YSL la Nuit de Lhomme', 'YSL LA NUIT DE LHOMME', null, 'Inspired by YSL la Nuit de Lhomme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cardamom.', '{"top":["Cardamom"],"heart":["Lavender","Virginia Cedar","Bergamot"],"base":["Vetiver","Caraway"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0297', 'inspired-by-ysl-myself', 'Inspired by YSL Myself', 'YSL MYSELF', null, 'Inspired by YSL Myself — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Calabrian Bergamot, Green Bergamot.', '{"top":["Calabrian Bergamot","Green Bergamot"],"heart":["Tunisian Orange Blossom"],"base":["Ambrofix","Indonesian Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0302', 'inspired-by-britney-spears-fantasy', 'Inspired by Britney Spears Fantasy', 'BRITNEY SPEARS FANTASY', null, 'Inspired by Britney Spears Fantasy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Kiwi, Red Litchi, Quince.', '{"top":["Kiwi","Red Litchi","Quince"],"heart":["White Chocolate","Cupcake","Jasmine","Orchid"],"base":["Musk","Orris Root","Woody Notes"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0303', 'inspired-by-burberry-body', 'Inspired by Burberry Body', 'BURBERRY BODY', null, 'Inspired by Burberry Body — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Peach, Wormwood, Freesia.', '{"top":["Peach","Wormwood","Freesia"],"heart":["Rose","Iris","Sandalwood"],"base":["Cashmere Wood","Musk","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0304', 'inspired-by-burberry-my-burberry', 'Inspired by Burberry My Burberry', 'BURBERRY MY BURBERRY', null, 'Inspired by Burberry My Burberry — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sweet Pea, Bergamot, Mandarin.', '{"top":["Sweet Pea","Bergamot","Mandarin"],"heart":["Damask Rose","Geranium","Freesia"],"base":["Patchouli","Centifolia Rose"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0305', 'inspired-by-calvin-klein-eternity-mh0305', 'Inspired by Calvin Klein Eternity', 'CALVIN KLEIN ETERNITY', null, 'Inspired by Calvin Klein Eternity — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Green Notes, Freesia, Sage.', '{"top":["Green Notes","Freesia","Sage","Mandarin"],"heart":["White Lily","Carnation","Violet","Jasmine"],"base":["Sandalwood","Amber","Heliotrope"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0306', 'inspired-by-calvin-klein-euphoria', 'Inspired by Calvin Klein Euphoria', 'CALVIN KLEIN EUPHORIA', null, 'Inspired by Calvin Klein Euphoria — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pomegranate, Persimmon, Green Accord.', '{"top":["Pomegranate","Persimmon","Green Accord"],"heart":["Black Orchid","Lotus"],"base":["Mahogany","Amber","Black Violet"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0307', 'inspired-by-carolina-herrera-good-girl', 'Inspired by Carolina Herrera Good Girl', 'CAROLINA HERRERA GOOD GIRL', null, 'Inspired by Carolina Herrera Good Girl — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Almond, Coffee, Bergamot.', '{"top":["Almond","Coffee","Bergamot"],"heart":["Tuberose","Jasmine Sambac","Orris"],"base":["Tonka Bean","Cacao","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0308', 'inspired-by-chanel-no-5', 'Inspired by Chanel No. 5', 'CHANEL N0 5', null, 'Inspired by Chanel No. 5 — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Aldehydes, Ylang-Ylang, Neroli.', '{"top":["Aldehydes","Ylang-Ylang","Neroli"],"heart":["Jasmine","May Rose"],"base":["Sandalwood","Vetiver","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0309', 'inspired-by-chanel-chance', 'Inspired by Chanel Chance', 'CHANEL CHANCE', null, 'Inspired by Chanel Chance — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Quince, Grapefruit.', '{"top":["Quince","Grapefruit"],"heart":["Hyacinth","Jasmine"],"base":["White Musk","Iris","Cedar"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0310', 'inspired-by-chanel-coco-mademoiselle', 'Inspired by Chanel Coco Mademoiselle', 'CHANEL COCO MADEMOISELLE', null, 'Inspired by Chanel Coco Mademoiselle — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sicilian Orange, Calabrian Bergamot.', '{"top":["Sicilian Orange","Calabrian Bergamot"],"heart":["Morning Rose","Jasmine"],"base":["Indonesian Patchouli","Vetiver","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0311', 'inspired-by-christian-dior-hypnotic-poison', 'Inspired by Christian Dior Hypnotic Poison', 'CHRISTIAN DIOR HYPNOTIC POISON', null, 'Inspired by Christian Dior Hypnotic Poison — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Coconut, Plum, Apricot.', '{"top":["Coconut","Plum","Apricot"],"heart":["Brazilian Rosewood","Jasmine","Tuberose"],"base":["Vanilla","Almond","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0312', 'inspired-by-christian-dior-jadore', 'Inspired by Christian Dior Jadore', 'CHRISTIAN DIOR JADORE', null, 'Inspired by Christian Dior Jadore — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pear, Melon, Bergamot.', '{"top":["Pear","Melon","Bergamot"],"heart":["Jasmine","Lily-of-the-Valley","Damask Rose"],"base":["Musk","Vanilla","Blackberry"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0313', 'inspired-by-christian-dior-rose-kabuki', 'Inspired by Christian Dior Rose Kabuki', 'CHRISTIAN DIOR ROSE KABUKI', null, 'Inspired by Christian Dior Rose Kabuki — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Centifolia Rose, Powdery Musk.', '{"top":["Centifolia Rose","Powdery Musk"],"heart":["Dewy Rose Petals","White Flowers"],"base":["White Musk","Cedarwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0314', 'inspired-by-davidoff-cool-water-mh0314', 'Inspired by Davidoff Cool Water', 'DAVID OFF COOL WATER', null, 'Inspired by Davidoff Cool Water — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Melon, Lotus, Pineapple.', '{"top":["Melon","Lotus","Pineapple","Lemon"],"heart":["Water Lily","Jasmine","May Rose"],"base":["Vetiver","Blackberry","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0315', 'inspired-by-davidoff-echo', 'Inspired by Davidoff Echo', 'DAVID OFF ECHO', null, 'Inspired by Davidoff Echo — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with White Musk, Grappa Accord.', '{"top":["White Musk","Grappa Accord"],"heart":["Peony","Iris","Osmanthus"],"base":["Violet","Crystal Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-71bd10f6', 'inspired-by-dior-miss-dior', 'Inspired by Dior Miss Dior', 'DIOR MISS DIOR', null, 'Inspired by Dior Miss Dior — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lily-of-the-Valley, Peony, Iris.', '{"top":["Lily-of-the-Valley","Peony","Iris"],"heart":["Centifolia Rose","Apricot","Peach"],"base":["Musk","Tonka Bean","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0316', 'inspired-by-dkny-be-delicious', 'Inspired by Dkny Be Delicious', 'DKNY BE DELICIOUS', null, 'Inspired by Dkny Be Delicious — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Green Apple, Cucumber, Magnolia.', '{"top":["Green Apple","Cucumber","Magnolia"],"heart":["Tuberose","Rose","Violet"],"base":["White Amber","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0317', 'inspired-by-dolce-gabbana-light-blue', 'Inspired by Dolce & Gabbana Light Blue', 'DOLCE & GABBANA LIGHT BLUE', null, 'Inspired by Dolce & Gabbana Light Blue — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sicilian Lemon, Granny Smith Apple, Bluebell.', '{"top":["Sicilian Lemon","Granny Smith Apple","Bluebell"],"heart":["Bamboo","Jasmine","White Rose"],"base":["Cedarwood","Amber","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0318', 'inspired-by-escada-taj-sunset', 'Inspired by Escada Taj Sunset', 'ESCADA TAJ SUNSET', null, 'Inspired by Escada Taj Sunset — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Mango, Nectarine, Blood Orange.', '{"top":["Mango","Nectarine","Blood Orange"],"heart":["Lotus","Water Lily","Raspberry"],"base":["Coconut","Musk","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0319', 'inspired-by-escada-island-kiss', 'Inspired by Escada Island Kiss', 'ESCADA KISS ISLAND', null, 'Inspired by Escada Island Kiss — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Orange, Passion Flower, Mango.', '{"top":["Orange","Passion Flower","Mango"],"heart":["Magnolia","White Peach"],"base":["Musk","Red Fruits","Blonde Woods"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0320', 'inspired-by-giorgio-armani-si', 'Inspired by Giorgio Armani Si', 'GIORGIO ARMANI SI', null, 'Inspired by Giorgio Armani Si — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cassis Nectar.', '{"top":["Cassis Nectar"],"heart":["Freesia","May Rose"],"base":["Vanilla","Patchouli","Ambroxan"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0321', 'inspired-by-giorgio-armani-my-way', 'Inspired by Giorgio Armani My Way', 'GIORGIO ARMANI MY WAY', null, 'Inspired by Giorgio Armani My Way — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Orange Blossom, Calabrian Bergamot.', '{"top":["Orange Blossom","Calabrian Bergamot"],"heart":["Tuberose","Indian Jasmine"],"base":["Madagascar Vanilla","White Musk","Cedar"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0322', 'inspired-by-gucci-bloom', 'Inspired by Gucci Bloom', 'GUCCI BLOOM', null, 'Inspired by Gucci Bloom — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Natural Jasmine.', '{"top":["Natural Jasmine"],"heart":["Tuberose"],"base":["Rangoon Creeper","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0323', 'inspired-by-gucci-flora', 'Inspired by Gucci Flora', 'GUCCI FLORA', null, 'Inspired by Gucci Flora — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Peony, Citrus, Mandarin.', '{"top":["Peony","Citrus","Mandarin"],"heart":["Osmanthus","Rose"],"base":["Sandalwood","Patchouli","Pink Pepper"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0324', 'inspired-by-gucci-rush', 'Inspired by Gucci Rush', 'GUCCI RUSH', null, 'Inspired by Gucci Rush — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Peach, Californian Gardenia, Freesia.', '{"top":["Peach","Californian Gardenia","Freesia"],"heart":["Coriander","Damask Rose","Jasmine"],"base":["Patchouli","Vanilla","Vetiver"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0325', 'inspired-by-hugo-boss-orange', 'Inspired by Hugo Boss Orange', 'HUGO BOSS ORANGE', null, 'Inspired by Hugo Boss Orange — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sweet Red Apple.', '{"top":["Sweet Red Apple"],"heart":["White Flowers","African Orange Flower"],"base":["Sandalwood","Olive Tree","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0326', 'inspired-by-kayali-utopia-vanilla-coco-21', 'Inspired by Kayali Utopia Vanilla Coco 21', 'KAY ALI UTOPIA VENNILA COCO 21', null, 'Inspired by Kayali Utopia Vanilla Coco 21 — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pear Blossom, Honeysuckle, Italian Lemon.', '{"top":["Pear Blossom","Honeysuckle","Italian Lemon"],"heart":["Jasmine","Gardenia","Tuberose"],"base":["Bourbon Vanilla","Coconut Milk","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0327', 'inspired-by-kayali-eden-juicy-apple', 'Inspired by Kayali Eden Juicy Apple', 'KAY ALI EDEN JUICY APPLE', null, 'Inspired by Kayali Eden Juicy Apple — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Red Apple, Blackcurrant, Pink Grapefruit.', '{"top":["Red Apple","Blackcurrant","Pink Grapefruit"],"heart":["Wild Berries","Rose Blossom","Jasmine"],"base":["Vanilla Flower","Sugar Moss","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0328', 'inspired-by-lancome-poeme', 'Inspired by Lancome Poeme', 'LANCOME POEME', null, 'Inspired by Lancome Poeme — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Blue Poppy, Peach, Plum.', '{"top":["Blue Poppy","Peach","Plum","Narcissus"],"heart":["Mimosa","Jasmine","Orange Blossom"],"base":["Vanilla","Amber","Tonka Bean"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0329', 'inspired-by-narciso-rodriguez', 'Inspired by Narciso Rodriguez', 'NARSICO RODRIGUES', null, 'Inspired by Narciso Rodriguez — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pink Rose, Peach Pulp.', '{"top":["Pink Rose","Peach Pulp"],"heart":["Egyptian Musk","Amber"],"base":["Patchouli","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0330', 'inspired-by-paco-rabanne-black-xs-woman', 'Inspired by Paco Rabanne Black Xs Woman', 'POCO RABANNE BLACK XS WOMAN', null, 'Inspired by Paco Rabanne Black Xs Woman — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Cranberry, Pink Pepper, Tamarind.', '{"top":["Cranberry","Pink Pepper","Tamarind"],"heart":["Black Violet","Cacao Flower","Rose"],"base":["Black Vanilla","Massoia Wood","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0331', 'inspired-by-paco-rabanne-lady-million', 'Inspired by Paco Rabanne Lady Million', 'POCO RABANNE LADY MILLION', null, 'Inspired by Paco Rabanne Lady Million — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Raspberry, Amalfi Lemon, Neroli.', '{"top":["Raspberry","Amalfi Lemon","Neroli"],"heart":["Gardenia","African Orange Flower","Jasmine"],"base":["White Honey","Patchouli","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0332', 'inspired-by-paco-rabanne-olympia', 'Inspired by Paco Rabanne Olympia', 'POCO RABANNE OLYMPIA', null, 'Inspired by Paco Rabanne Olympia — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Water Jasmine, Green Mandarin, Ginger Flower.', '{"top":["Water Jasmine","Green Mandarin","Ginger Flower"],"heart":["Salted Vanilla"],"base":["Ambergris","Cashmere Wood","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0333', 'inspired-by-parfums-de-marly-delina', 'Inspired by Parfums de Marly Delina', 'PARFUM DE MARLEY DELINA', null, 'Inspired by Parfums de Marly Delina — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lychee, Rhubarb, Bergamot.', '{"top":["Lychee","Rhubarb","Bergamot","Nutmeg"],"heart":["Turkish Rose","Peony","Musk"],"base":["Cashmeran","Incense","Cedarwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0334', 'inspired-by-prada-candy', 'Inspired by Prada Candy', 'PRADA CANDY', null, 'Inspired by Prada Candy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Caramel.', '{"top":["Caramel"],"heart":["Powdery Musk","Benzoin"],"base":["Vanilla","Sweet Resin"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-ef785c17', 'inspired-by-prada-luna-rosa', 'Inspired by Prada Luna Rosa', 'PRADA LUNA ROSA', null, 'Inspired by Prada Luna Rosa — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Bitter Orange.', '{"top":["Lavender","Bitter Orange"],"heart":["Clary Sage","Spearmint"],"base":["Ambrettolide","Ambroxan"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0335', 'inspired-by-tom-ford-noir-woman', 'Inspired by Tom Ford Noir Woman', 'TOM FORD NOIR WOMAN', null, 'Inspired by Tom Ford Noir Woman — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Ginger, Bitter Orange, Mandarin.', '{"top":["Ginger","Bitter Orange","Mandarin"],"heart":["Kulfi Accord","Rose","Jasmine"],"base":["Vanilla","Amber","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0336', 'inspired-by-versace-bright-crystal', 'Inspired by Versace Bright Crystal', 'VERSACE BRIGHT CRYSTAL', null, 'Inspired by Versace Bright Crystal — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Yuzu, Pomegranate, Ice Accord.', '{"top":["Yuzu","Pomegranate","Ice Accord"],"heart":["Peony","Lotus","Magnolia"],"base":["Musk","Mahogany","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0337', 'inspired-by-versace-dylan-blue-mh0337', 'Inspired by Versace Dylan Blue', 'VERSACE DYLAN BLUE', null, 'Inspired by Versace Dylan Blue — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Granny Smith Apple, Blackcurrant, Clover.', '{"top":["Granny Smith Apple","Blackcurrant","Clover"],"heart":["Peach","Petalia","Rosehip","Jasmine"],"base":["Musk","White Woods","Patchouli"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0338', 'inspired-by-versace-yellow-diamond', 'Inspired by Versace Yellow Diamond', 'VERSACE YELLOW DIAMOND', null, 'Inspired by Versace Yellow Diamond — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Amalfi Lemon, Pear, Bergamot.', '{"top":["Amalfi Lemon","Pear","Bergamot","Neroli"],"heart":["Mimosa","Freesia","Water Lily"],"base":["Musk","Guaiac Wood","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-95bbd19b', 'inspired-by-versace-crystal-noir', 'Inspired by Versace Crystal Noir', 'VERSACE CRYSTAL NOIR', null, 'Inspired by Versace Crystal Noir — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pepper, Ginger, Cardamom.', '{"top":["Pepper","Ginger","Cardamom"],"heart":["Coconut","Gardenia","Orange Blossom","Peony"],"base":["Sandalwood","Musk","Amber"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-a0c4ce00', 'inspired-by-viktor-rolf-flowerbomb', 'Inspired by Viktor & Rolf Flowerbomb', 'VICTOR & ROLF FLOWER BOMB', null, 'Inspired by Viktor & Rolf Flowerbomb — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Tea, Bergamot, Osmanthus.', '{"top":["Tea","Bergamot","Osmanthus"],"heart":["Orchid","Jasmine","Rose","Freesia"],"base":["Patchouli","Musk","Vanilla"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-nobc-45a93fdd', 'inspired-by-valentino-roma', 'Inspired by Valentino Roma', 'VALTINO ROMA', null, 'Inspired by Valentino Roma — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Blackcurrant, Pink Pepper, Bergamot.', '{"top":["Blackcurrant","Pink Pepper","Bergamot"],"heart":["Three Jasmines"],"base":["Bourbon Vanilla","Cashmeran","Guaiac Wood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0339', 'inspired-by-victoria-secret-bombshell', 'Inspired by Victoria Secret Bombshell', 'VICTORIA SECRET BOMBSHELL', null, 'Inspired by Victoria Secret Bombshell — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Passionfruit, Grapefruit, Pineapple.', '{"top":["Passionfruit","Grapefruit","Pineapple","Tangerine"],"heart":["Peony","Vanilla Orchid","Red Berries"],"base":["Musk","Woody Notes","Oakmoss"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0340', 'inspired-by-victoria-secret-pink-diamond', 'Inspired by Victoria Secret Pink Diamond', 'VICTORIA SECRET PINK DIAMOND', null, 'Inspired by Victoria Secret Pink Diamond — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Red Berries, Pink Pepper.', '{"top":["Red Berries","Pink Pepper"],"heart":["Rose","Peony"],"base":["Warm Amber","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0341', 'inspired-by-victoria-secret-bombshell-paradise', 'Inspired by Victoria Secret Bombshell Paradise', 'VICTORIA SECRET BOMBSHELL PARADISE', null, 'Inspired by Victoria Secret Bombshell Paradise — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Sparkling Grapefruit, Blackcurrant.', '{"top":["Sparkling Grapefruit","Blackcurrant"],"heart":["Lily-of-the-Valley","Sunlit Woods"],"base":["Pine","White Woods"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0342', 'inspired-by-victoria-secret-very-sexy', 'Inspired by Victoria Secret Very Sexy', 'VICTORIA SECRET VERY SEXY', null, 'Inspired by Victoria Secret Very Sexy — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Clementine, Wild Blackberry, Cappuccino.', '{"top":["Clementine","Wild Blackberry","Cappuccino"],"heart":["Camellia","Vanilla Orchid","Mimosa"],"base":["White Amber","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0343', 'inspired-by-victoria-secret-very-sexy-now', 'Inspired by Victoria Secret Very Sexy Now', 'VICTORIA SECRET VERY SEXY NOW', null, 'Inspired by Victoria Secret Very Sexy Now — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Tropical Guava, Sorbet Accord.', '{"top":["Tropical Guava","Sorbet Accord"],"heart":["Mariposa Lily","Coconut Water"],"base":["Musk","Sandalwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0344', 'inspired-by-ysl-black-opium', 'Inspired by YSL Black Opium', 'YSL BLACK OPIUM', null, 'Inspired by YSL Black Opium — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pear, Pink Pepper, Orange Blossom.', '{"top":["Pear","Pink Pepper","Orange Blossom"],"heart":["Roasted Coffee","Jasmine","Bitter Almond"],"base":["Vanilla","Patchouli","Cedarwood"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0345', 'inspired-by-ysl-libre', 'Inspired by YSL Libre', 'YSL LIBRE', null, 'Inspired by YSL Libre — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Mandarin Orange, Blackcurrant.', '{"top":["Lavender","Mandarin Orange","Blackcurrant"],"heart":["Orange Blossom","Jasmine"],"base":["Madagascar Vanilla","Cedar","Musk"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder'),
  ('stock-mh0346', 'inspired-by-ysl-mon-paris', 'Inspired by YSL Mon Paris', 'YSL MON PARIS', null, 'Inspired by YSL Mon Paris — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Strawberry, Raspberry, Pear.', '{"top":["Strawberry","Raspberry","Pear","Bergamot"],"heart":["Datura","Peony","Orange Blossom","Jasmine"],"base":["Patchouli","White Musk","Ambroxan"]}'::jsonb, 'fragrance', 'inspired-fragrance', 'preorder')
) as v(product_key, slug, title, source_title, source_url, description, notes, product_type, ft_slug, availability)
left join public.fragrance_types ft on ft.slug = v.ft_slug
on conflict (product_key) do update set
  fragrance_type_id = coalesce(excluded.fragrance_type_id, public.products.fragrance_type_id),
  availability = excluded.availability;

insert into public.product_variants (product_id, sku, size_ml, price_inr, label, is_active)
select p.id, v.sku, v.size_ml, v.price_inr, v.label, false
from (values
  ('stock-nobc-a63606c4', 'MMP-NOBCB5F9E7-6ML', 6, 809, 'Concentrated Perfume Oil'),
  ('stock-nobc-a63606c4', 'MMP-NOBCB5F9E7-12ML', 12, 1509, 'Concentrated Perfume Oil'),
  ('stock-nobc-a63606c4', 'MMP-NOBCB5F9E7-30ML', 30, 919, 'Eau de Parfum Spray'),
  ('stock-nobc-a63606c4', 'MMP-NOBCB5F9E7-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-nobc-a63606c4', 'MMP-NOBCB5F9E7-100ML', 100, 2779, 'Eau de Parfum Spray'),
  ('stock-nobc-f9793741', 'MMP-NOBC7164ED-6ML', 6, 809, 'Concentrated Perfume Oil'),
  ('stock-nobc-f9793741', 'MMP-NOBC7164ED-12ML', 12, 1509, 'Concentrated Perfume Oil'),
  ('stock-nobc-f9793741', 'MMP-NOBC7164ED-30ML', 30, 919, 'Eau de Parfum Spray'),
  ('stock-nobc-f9793741', 'MMP-NOBC7164ED-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-nobc-f9793741', 'MMP-NOBC7164ED-100ML', 100, 2779, 'Eau de Parfum Spray'),
  ('stock-mh0188', 'MMP-MH0188-6ML', 6, 677, 'Concentrated Perfume Oil'),
  ('stock-mh0188', 'MMP-MH0188-12ML', 12, 1230, 'Concentrated Perfume Oil'),
  ('stock-mh0188', 'MMP-MH0188-30ML', 30, 737, 'Eau de Parfum Spray'),
  ('stock-mh0188', 'MMP-MH0188-50ML', 50, 1181, 'Eau de Parfum Spray'),
  ('stock-mh0188', 'MMP-MH0188-100ML', 100, 2125, 'Eau de Parfum Spray'),
  ('stock-mh0189', 'MMP-MH0189-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0189', 'MMP-MH0189-12ML', 12, 849, 'Concentrated Perfume Oil'),
  ('stock-mh0189', 'MMP-MH0189-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0189', 'MMP-MH0189-50ML', 50, 769, 'Eau de Parfum Spray'),
  ('stock-mh0189', 'MMP-MH0189-100ML', 100, 1349, 'Eau de Parfum Spray'),
  ('stock-mh0190', 'MMP-MH0190-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0190', 'MMP-MH0190-12ML', 12, 849, 'Concentrated Perfume Oil'),
  ('stock-mh0190', 'MMP-MH0190-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0190', 'MMP-MH0190-50ML', 50, 819, 'Eau de Parfum Spray'),
  ('stock-mh0190', 'MMP-MH0190-100ML', 100, 1449, 'Eau de Parfum Spray'),
  ('stock-mh0191', 'MMP-MH0191-6ML', 6, 589, 'Concentrated Perfume Oil'),
  ('stock-mh0191', 'MMP-MH0191-12ML', 12, 1059, 'Concentrated Perfume Oil'),
  ('stock-mh0191', 'MMP-MH0191-30ML', 30, 679, 'Eau de Parfum Spray'),
  ('stock-mh0191', 'MMP-MH0191-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-mh0191', 'MMP-MH0191-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0192', 'MMP-MH0192-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0192', 'MMP-MH0192-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0192', 'MMP-MH0192-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0192', 'MMP-MH0192-50ML', 50, 779, 'Eau de Parfum Spray'),
  ('stock-mh0192', 'MMP-MH0192-100ML', 100, 1359, 'Eau de Parfum Spray'),
  ('stock-mh0193', 'MMP-MH0193-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0193', 'MMP-MH0193-12ML', 12, 899, 'Concentrated Perfume Oil'),
  ('stock-mh0193', 'MMP-MH0193-30ML', 30, 599, 'Eau de Parfum Spray'),
  ('stock-mh0193', 'MMP-MH0193-50ML', 50, 859, 'Eau de Parfum Spray'),
  ('stock-mh0193', 'MMP-MH0193-100ML', 100, 1519, 'Eau de Parfum Spray'),
  ('stock-mh0194', 'MMP-MH0194-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0194', 'MMP-MH0194-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0194', 'MMP-MH0194-30ML', 30, 809, 'Eau de Parfum Spray'),
  ('stock-mh0194', 'MMP-MH0194-50ML', 50, 829, 'Eau de Parfum Spray'),
  ('stock-mh0194', 'MMP-MH0194-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0195', 'MMP-MH0195-6ML', 6, 579, 'Concentrated Perfume Oil'),
  ('stock-mh0195', 'MMP-MH0195-12ML', 12, 1039, 'Concentrated Perfume Oil'),
  ('stock-mh0195', 'MMP-MH0195-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-mh0195', 'MMP-MH0195-50ML', 50, 1019, 'Eau de Parfum Spray'),
  ('stock-mh0195', 'MMP-MH0195-100ML', 100, 1849, 'Eau de Parfum Spray'),
  ('stock-mh0196', 'MMP-MH0196-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0196', 'MMP-MH0196-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0196', 'MMP-MH0196-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0196', 'MMP-MH0196-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0196', 'MMP-MH0196-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0197', 'MMP-MH0197-30ML', 30, 399, 'Eau de Parfum Spray'),
  ('stock-mh0198', 'MMP-MH0198-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0198', 'MMP-MH0198-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0198', 'MMP-MH0198-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0198', 'MMP-MH0198-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0198', 'MMP-MH0198-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-mh0199', 'MMP-MH0199-6ML', 6, 749, 'Concentrated Perfume Oil'),
  ('stock-mh0199', 'MMP-MH0199-12ML', 12, 1379, 'Concentrated Perfume Oil'),
  ('stock-mh0199', 'MMP-MH0199-30ML', 30, 839, 'Eau de Parfum Spray'),
  ('stock-mh0199', 'MMP-MH0199-50ML', 50, 1269, 'Eau de Parfum Spray'),
  ('stock-mh0199', 'MMP-MH0199-100ML', 100, 2349, 'Eau de Parfum Spray'),
  ('stock-mh0200', 'MMP-MH0200-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0200', 'MMP-MH0200-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0200', 'MMP-MH0200-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0200', 'MMP-MH0200-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0200', 'MMP-MH0200-100ML', 100, 1369, 'Eau de Parfum Spray'),
  ('stock-mh0201', 'MMP-MH0201-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0201', 'MMP-MH0201-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0201', 'MMP-MH0201-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0201', 'MMP-MH0201-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0201', 'MMP-MH0201-100ML', 100, 1369, 'Eau de Parfum Spray'),
  ('stock-mh0202', 'MMP-MH0202-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0202', 'MMP-MH0202-12ML', 12, 839, 'Concentrated Perfume Oil'),
  ('stock-mh0202', 'MMP-MH0202-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0202', 'MMP-MH0202-50ML', 50, 849, 'Eau de Parfum Spray'),
  ('stock-mh0202', 'MMP-MH0202-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0203', 'MMP-MH0203-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0203', 'MMP-MH0203-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0203', 'MMP-MH0203-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0203', 'MMP-MH0203-50ML', 50, 769, 'Eau de Parfum Spray'),
  ('stock-mh0203', 'MMP-MH0203-100ML', 100, 1349, 'Eau de Parfum Spray'),
  ('stock-mh0204', 'MMP-MH0204-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0204', 'MMP-MH0204-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0204', 'MMP-MH0204-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0204', 'MMP-MH0204-50ML', 50, 779, 'Eau de Parfum Spray'),
  ('stock-mh0204', 'MMP-MH0204-100ML', 100, 1349, 'Eau de Parfum Spray'),
  ('stock-mh0205', 'MMP-MH0205-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0205', 'MMP-MH0205-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0205', 'MMP-MH0205-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0205', 'MMP-MH0205-50ML', 50, 779, 'Eau de Parfum Spray'),
  ('stock-mh0205', 'MMP-MH0205-100ML', 100, 1359, 'Eau de Parfum Spray'),
  ('stock-mh0206', 'MMP-MH0206-6ML', 6, 529, 'Concentrated Perfume Oil'),
  ('stock-mh0206', 'MMP-MH0206-12ML', 12, 889, 'Concentrated Perfume Oil'),
  ('stock-mh0206', 'MMP-MH0206-30ML', 30, 599, 'Eau de Parfum Spray'),
  ('stock-mh0206', 'MMP-MH0206-50ML', 50, 899, 'Eau de Parfum Spray'),
  ('stock-mh0206', 'MMP-MH0206-100ML', 100, 1519, 'Eau de Parfum Spray'),
  ('stock-mh0207', 'MMP-MH0207-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0207', 'MMP-MH0207-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0207', 'MMP-MH0207-30ML', 30, 539, 'Eau de Parfum Spray'),
  ('stock-mh0207', 'MMP-MH0207-50ML', 50, 769, 'Eau de Parfum Spray'),
  ('stock-mh0207', 'MMP-MH0207-100ML', 100, 1329, 'Eau de Parfum Spray'),
  ('stock-mh0208', 'MMP-MH0208-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0208', 'MMP-MH0208-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0208', 'MMP-MH0208-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0208', 'MMP-MH0208-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0208', 'MMP-MH0208-100ML', 100, 1369, 'Eau de Parfum Spray'),
  ('stock-mh0209', 'MMP-MH0209-6ML', 6, 509, 'Concentrated Perfume Oil'),
  ('stock-mh0209', 'MMP-MH0209-12ML', 12, 909, 'Concentrated Perfume Oil'),
  ('stock-mh0209', 'MMP-MH0209-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0209', 'MMP-MH0209-50ML', 50, 889, 'Eau de Parfum Spray'),
  ('stock-mh0209', 'MMP-MH0209-100ML', 100, 1589, 'Eau de Parfum Spray'),
  ('stock-mh0210', 'MMP-MH0210-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0210', 'MMP-MH0210-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0210', 'MMP-MH0210-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0210', 'MMP-MH0210-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0210', 'MMP-MH0210-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-mh0211', 'MMP-MH0211-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0211', 'MMP-MH0211-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0211', 'MMP-MH0211-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0211', 'MMP-MH0211-50ML', 50, 779, 'Eau de Parfum Spray'),
  ('stock-mh0211', 'MMP-MH0211-100ML', 100, 1379, 'Eau de Parfum Spray'),
  ('stock-mh0212', 'MMP-MH0212-6ML', 6, 649, 'Concentrated Perfume Oil'),
  ('stock-mh0212', 'MMP-MH0212-12ML', 12, 1179, 'Concentrated Perfume Oil'),
  ('stock-mh0212', 'MMP-MH0212-30ML', 30, 749, 'Eau de Parfum Spray'),
  ('stock-mh0212', 'MMP-MH0212-50ML', 50, 1099, 'Eau de Parfum Spray'),
  ('stock-mh0212', 'MMP-MH0212-100ML', 100, 1999, 'Eau de Parfum Spray'),
  ('stock-mh0215', 'MMP-MH0215-6ML', 6, 509, 'Concentrated Perfume Oil'),
  ('stock-mh0215', 'MMP-MH0215-12ML', 12, 889, 'Concentrated Perfume Oil'),
  ('stock-mh0215', 'MMP-MH0215-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0215', 'MMP-MH0215-50ML', 50, 889, 'Eau de Parfum Spray'),
  ('stock-mh0215', 'MMP-MH0215-100ML', 100, 1589, 'Eau de Parfum Spray'),
  ('stock-nobc-5ad46533', 'MMP-NOBCD33CB5-6ML', 6, 589, 'Concentrated Perfume Oil'),
  ('stock-nobc-5ad46533', 'MMP-NOBCD33CB5-12ML', 12, 1059, 'Concentrated Perfume Oil'),
  ('stock-nobc-5ad46533', 'MMP-NOBCD33CB5-30ML', 30, 679, 'Eau de Parfum Spray'),
  ('stock-nobc-5ad46533', 'MMP-NOBCD33CB5-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-nobc-5ad46533', 'MMP-NOBCD33CB5-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0216', 'MMP-MH0216-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0216', 'MMP-MH0216-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0216', 'MMP-MH0216-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0216', 'MMP-MH0216-50ML', 50, 769, 'Eau de Parfum Spray'),
  ('stock-mh0216', 'MMP-MH0216-100ML', 100, 1349, 'Eau de Parfum Spray'),
  ('stock-mh0217', 'MMP-MH0217-6ML', 6, 649, 'Concentrated Perfume Oil'),
  ('stock-mh0217', 'MMP-MH0217-12ML', 12, 1189, 'Concentrated Perfume Oil'),
  ('stock-mh0217', 'MMP-MH0217-30ML', 30, 739, 'Eau de Parfum Spray'),
  ('stock-mh0217', 'MMP-MH0217-50ML', 50, 1099, 'Eau de Parfum Spray'),
  ('stock-mh0217', 'MMP-MH0217-100ML', 100, 1999, 'Eau de Parfum Spray'),
  ('stock-mh0218', 'MMP-MH0218-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0218', 'MMP-MH0218-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0218', 'MMP-MH0218-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0218', 'MMP-MH0218-50ML', 50, 769, 'Eau de Parfum Spray'),
  ('stock-mh0218', 'MMP-MH0218-100ML', 100, 1339, 'Eau de Parfum Spray'),
  ('stock-mh0219', 'MMP-MH0219-6ML', 6, 549, 'Concentrated Perfume Oil'),
  ('stock-mh0219', 'MMP-MH0219-12ML', 12, 969, 'Concentrated Perfume Oil'),
  ('stock-mh0219', 'MMP-MH0219-30ML', 30, 639, 'Eau de Parfum Spray'),
  ('stock-mh0219', 'MMP-MH0219-50ML', 50, 919, 'Eau de Parfum Spray'),
  ('stock-mh0219', 'MMP-MH0219-100ML', 100, 1639, 'Eau de Parfum Spray'),
  ('stock-mh0220', 'MMP-MH0220-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0220', 'MMP-MH0220-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0220', 'MMP-MH0220-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0220', 'MMP-MH0220-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0220', 'MMP-MH0220-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-nobc-848d30c1', 'MMP-NOBC192FC1-6ML', 6, 789, 'Concentrated Perfume Oil'),
  ('stock-nobc-848d30c1', 'MMP-NOBC192FC1-12ML', 12, 1439, 'Concentrated Perfume Oil'),
  ('stock-nobc-848d30c1', 'MMP-NOBC192FC1-30ML', 30, 879, 'Eau de Parfum Spray'),
  ('stock-nobc-848d30c1', 'MMP-NOBC192FC1-50ML', 50, 1302, 'Eau de Parfum Spray'),
  ('stock-nobc-848d30c1', 'MMP-NOBC192FC1-100ML', 100, 2389, 'Eau de Parfum Spray'),
  ('stock-mh0221', 'MMP-MH0221-6ML', 6, 880, 'Concentrated Perfume Oil'),
  ('stock-mh0221', 'MMP-MH0221-12ML', 12, 1678, 'Concentrated Perfume Oil'),
  ('stock-mh0221', 'MMP-MH0221-30ML', 30, 929, 'Eau de Parfum Spray'),
  ('stock-mh0221', 'MMP-MH0221-50ML', 50, 1554, 'Eau de Parfum Spray'),
  ('stock-mh0221', 'MMP-MH0221-100ML', 100, 2925, 'Eau de Parfum Spray'),
  ('stock-mh0213', 'MMP-MH0213-6ML', 6, 529, 'Concentrated Perfume Oil'),
  ('stock-mh0213', 'MMP-MH0213-12ML', 12, 949, 'Concentrated Perfume Oil'),
  ('stock-mh0213', 'MMP-MH0213-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0213', 'MMP-MH0213-50ML', 50, 939, 'Eau de Parfum Spray'),
  ('stock-mh0213', 'MMP-MH0213-100ML', 100, 1679, 'Eau de Parfum Spray'),
  ('stock-mh0214', 'MMP-MH0214-6ML', 6, 479, 'Concentrated Perfume Oil'),
  ('stock-mh0214', 'MMP-MH0214-12ML', 12, 839, 'Concentrated Perfume Oil'),
  ('stock-mh0214', 'MMP-MH0214-30ML', 30, 539, 'Eau de Parfum Spray'),
  ('stock-mh0214', 'MMP-MH0214-50ML', 50, 839, 'Eau de Parfum Spray'),
  ('stock-mh0214', 'MMP-MH0214-100ML', 100, 1479, 'Eau de Parfum Spray'),
  ('stock-mh0222', 'MMP-MH0222-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0222', 'MMP-MH0222-12ML', 12, 889, 'Concentrated Perfume Oil'),
  ('stock-mh0222', 'MMP-MH0222-30ML', 30, 599, 'Eau de Parfum Spray'),
  ('stock-mh0222', 'MMP-MH0222-50ML', 50, 849, 'Eau de Parfum Spray'),
  ('stock-mh0222', 'MMP-MH0222-100ML', 100, 1499, 'Eau de Parfum Spray'),
  ('stock-mh0223', 'MMP-MH0223-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0223', 'MMP-MH0223-12ML', 12, 819, 'Concentrated Perfume Oil'),
  ('stock-mh0223', 'MMP-MH0223-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0223', 'MMP-MH0223-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0223', 'MMP-MH0223-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0224', 'MMP-MH0224-6ML', 6, 479, 'Concentrated Perfume Oil'),
  ('stock-mh0224', 'MMP-MH0224-12ML', 12, 829, 'Concentrated Perfume Oil'),
  ('stock-mh0224', 'MMP-MH0224-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0224', 'MMP-MH0224-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0224', 'MMP-MH0224-100ML', 100, 1419, 'Eau de Parfum Spray'),
  ('stock-mh0225', 'MMP-MH0225-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0225', 'MMP-MH0225-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0225', 'MMP-MH0225-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0225', 'MMP-MH0225-50ML', 50, 779, 'Eau de Parfum Spray'),
  ('stock-mh0225', 'MMP-MH0225-100ML', 100, 1379, 'Eau de Parfum Spray'),
  ('stock-mh0226', 'MMP-MH0226-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0226', 'MMP-MH0226-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0226', 'MMP-MH0226-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0226', 'MMP-MH0226-50ML', 50, 779, 'Eau de Parfum Spray'),
  ('stock-mh0226', 'MMP-MH0226-100ML', 100, 1379, 'Eau de Parfum Spray'),
  ('stock-mh0227', 'MMP-MH0227-6ML', 6, 589, 'Concentrated Perfume Oil'),
  ('stock-mh0227', 'MMP-MH0227-12ML', 12, 1059, 'Concentrated Perfume Oil'),
  ('stock-mh0227', 'MMP-MH0227-30ML', 30, 669, 'Eau de Parfum Spray'),
  ('stock-mh0227', 'MMP-MH0227-50ML', 50, 1049, 'Eau de Parfum Spray'),
  ('stock-mh0227', 'MMP-MH0227-100ML', 100, 1899, 'Eau de Parfum Spray'),
  ('stock-mh0228', 'MMP-MH0228-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0228', 'MMP-MH0228-12ML', 12, 899, 'Concentrated Perfume Oil'),
  ('stock-mh0228', 'MMP-MH0228-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0228', 'MMP-MH0228-50ML', 50, 859, 'Eau de Parfum Spray'),
  ('stock-mh0228', 'MMP-MH0228-100ML', 100, 1539, 'Eau de Parfum Spray'),
  ('stock-mh0229', 'MMP-MH0229-6ML', 6, 539, 'Concentrated Perfume Oil'),
  ('stock-mh0229', 'MMP-MH0229-12ML', 12, 969, 'Concentrated Perfume Oil'),
  ('stock-mh0229', 'MMP-MH0229-30ML', 30, 639, 'Eau de Parfum Spray'),
  ('stock-mh0229', 'MMP-MH0229-50ML', 50, 919, 'Eau de Parfum Spray'),
  ('stock-mh0229', 'MMP-MH0229-100ML', 100, 1649, 'Eau de Parfum Spray'),
  ('stock-mh0230', 'MMP-MH0230-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0230', 'MMP-MH0230-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0230', 'MMP-MH0230-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0230', 'MMP-MH0230-50ML', 50, 770, 'Eau de Parfum Spray'),
  ('stock-mh0230', 'MMP-MH0230-100ML', 100, 1349, 'Eau de Parfum Spray'),
  ('stock-mh0231', 'MMP-MH0231-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0231', 'MMP-MH0231-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0231', 'MMP-MH0231-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0231', 'MMP-MH0231-50ML', 50, 770, 'Eau de Parfum Spray'),
  ('stock-mh0231', 'MMP-MH0231-100ML', 100, 1349, 'Eau de Parfum Spray'),
  ('stock-mh0232', 'MMP-MH0232-6ML', 6, 570, 'Concentrated Perfume Oil'),
  ('stock-mh0232', 'MMP-MH0232-12ML', 12, 1019, 'Concentrated Perfume Oil'),
  ('stock-mh0232', 'MMP-MH0232-30ML', 30, 669, 'Eau de Parfum Spray'),
  ('stock-mh0232', 'MMP-MH0232-50ML', 50, 959, 'Eau de Parfum Spray'),
  ('stock-mh0232', 'MMP-MH0232-100ML', 100, 1739, 'Eau de Parfum Spray'),
  ('stock-mh0233', 'MMP-MH0233-6ML', 6, 529, 'Concentrated Perfume Oil'),
  ('stock-mh0233', 'MMP-MH0233-12ML', 12, 929, 'Concentrated Perfume Oil'),
  ('stock-mh0233', 'MMP-MH0233-30ML', 30, 619, 'Eau de Parfum Spray'),
  ('stock-mh0233', 'MMP-MH0233-50ML', 50, 889, 'Eau de Parfum Spray'),
  ('stock-mh0233', 'MMP-MH0233-100ML', 100, 1589, 'Eau de Parfum Spray'),
  ('stock-mh0234', 'MMP-MH0234-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0234', 'MMP-MH0234-12ML', 12, 899, 'Concentrated Perfume Oil'),
  ('stock-mh0234', 'MMP-MH0234-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0234', 'MMP-MH0234-50ML', 50, 869, 'Eau de Parfum Spray'),
  ('stock-mh0234', 'MMP-MH0234-100ML', 100, 1539, 'Eau de Parfum Spray'),
  ('stock-mh0235', 'MMP-MH0235-6ML', 6, 479, 'Concentrated Perfume Oil'),
  ('stock-mh0235', 'MMP-MH0235-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0235', 'MMP-MH0235-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0235', 'MMP-MH0235-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0235', 'MMP-MH0235-100ML', 100, 1379, 'Eau de Parfum Spray'),
  ('stock-mh0236', 'MMP-MH0236-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0236', 'MMP-MH0236-12ML', 12, 860, 'Concentrated Perfume Oil'),
  ('stock-mh0236', 'MMP-MH0236-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0236', 'MMP-MH0236-50ML', 50, 859, 'Eau de Parfum Spray'),
  ('stock-mh0236', 'MMP-MH0236-100ML', 100, 1519, 'Eau de Parfum Spray'),
  ('stock-mh0237', 'MMP-MH0237-6ML', 6, 559, 'Concentrated Perfume Oil'),
  ('stock-mh0237', 'MMP-MH0237-12ML', 12, 999, 'Concentrated Perfume Oil'),
  ('stock-mh0237', 'MMP-MH0237-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-mh0237', 'MMP-MH0237-50ML', 50, 949, 'Eau de Parfum Spray'),
  ('stock-mh0237', 'MMP-MH0237-100ML', 100, 1699, 'Eau de Parfum Spray'),
  ('stock-mh0238', 'MMP-MH0238-6ML', 6, 509, 'Concentrated Perfume Oil'),
  ('stock-mh0238', 'MMP-MH0238-12ML', 12, 859, 'Concentrated Perfume Oil'),
  ('stock-mh0238', 'MMP-MH0238-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0238', 'MMP-MH0238-50ML', 50, 889, 'Eau de Parfum Spray'),
  ('stock-mh0238', 'MMP-MH0238-100ML', 100, 1589, 'Eau de Parfum Spray'),
  ('stock-mh0239', 'MMP-MH0239-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0239', 'MMP-MH0239-12ML', 12, 899, 'Concentrated Perfume Oil'),
  ('stock-mh0239', 'MMP-MH0239-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0239', 'MMP-MH0239-50ML', 50, 869, 'Eau de Parfum Spray'),
  ('stock-mh0239', 'MMP-MH0239-100ML', 100, 1539, 'Eau de Parfum Spray'),
  ('stock-mh0240', 'MMP-MH0240-6ML', 6, 519, 'Concentrated Perfume Oil'),
  ('stock-mh0240', 'MMP-MH0240-12ML', 12, 919, 'Concentrated Perfume Oil'),
  ('stock-mh0240', 'MMP-MH0240-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0240', 'MMP-MH0240-50ML', 50, 879, 'Eau de Parfum Spray'),
  ('stock-mh0240', 'MMP-MH0240-100ML', 100, 1539, 'Eau de Parfum Spray'),
  ('stock-mh0241', 'MMP-MH0241-6ML', 6, 590, 'Concentrated Perfume Oil'),
  ('stock-mh0241', 'MMP-MH0241-12ML', 12, 1059, 'Concentrated Perfume Oil'),
  ('stock-mh0241', 'MMP-MH0241-30ML', 30, 679, 'Eau de Parfum Spray'),
  ('stock-mh0241', 'MMP-MH0241-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-mh0241', 'MMP-MH0241-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0242', 'MMP-MH0242-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0242', 'MMP-MH0242-12ML', 12, 879, 'Concentrated Perfume Oil'),
  ('stock-mh0242', 'MMP-MH0242-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0242', 'MMP-MH0242-50ML', 50, 879, 'Eau de Parfum Spray'),
  ('stock-mh0242', 'MMP-MH0242-100ML', 100, 1559, 'Eau de Parfum Spray'),
  ('stock-mh0243', 'MMP-MH0243-6ML', 6, 559, 'Concentrated Perfume Oil'),
  ('stock-mh0243', 'MMP-MH0243-12ML', 12, 999, 'Concentrated Perfume Oil'),
  ('stock-mh0243', 'MMP-MH0243-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-mh0243', 'MMP-MH0243-50ML', 50, 949, 'Eau de Parfum Spray'),
  ('stock-mh0243', 'MMP-MH0243-100ML', 100, 1699, 'Eau de Parfum Spray'),
  ('stock-nobc-bdf6b8ec', 'MMP-NOBCE09273-6ML', 6, 590, 'Concentrated Perfume Oil'),
  ('stock-nobc-bdf6b8ec', 'MMP-NOBCE09273-12ML', 12, 1059, 'Concentrated Perfume Oil'),
  ('stock-nobc-bdf6b8ec', 'MMP-NOBCE09273-30ML', 30, 679, 'Eau de Parfum Spray'),
  ('stock-nobc-bdf6b8ec', 'MMP-NOBCE09273-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-nobc-bdf6b8ec', 'MMP-NOBCE09273-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0244', 'MMP-MH0244-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0244', 'MMP-MH0244-12ML', 12, 849, 'Concentrated Perfume Oil'),
  ('stock-mh0244', 'MMP-MH0244-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0244', 'MMP-MH0244-50ML', 50, 819, 'Eau de Parfum Spray'),
  ('stock-mh0244', 'MMP-MH0244-100ML', 100, 1449, 'Eau de Parfum Spray'),
  ('stock-mh0245', 'MMP-MH0245-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0245', 'MMP-MH0245-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0245', 'MMP-MH0245-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0245', 'MMP-MH0245-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0245', 'MMP-MH0245-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-mh0246', 'MMP-MH0246-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0246', 'MMP-MH0246-12ML', 12, 769, 'Concentrated Perfume Oil'),
  ('stock-mh0246', 'MMP-MH0246-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0246', 'MMP-MH0246-50ML', 50, 759, 'Eau de Parfum Spray'),
  ('stock-mh0246', 'MMP-MH0246-100ML', 100, 1319, 'Eau de Parfum Spray'),
  ('stock-mh0247', 'MMP-MH0247-6ML', 6, 539, 'Concentrated Perfume Oil'),
  ('stock-mh0247', 'MMP-MH0247-12ML', 12, 949, 'Concentrated Perfume Oil'),
  ('stock-mh0247', 'MMP-MH0247-30ML', 30, 629, 'Eau de Parfum Spray'),
  ('stock-mh0247', 'MMP-MH0247-50ML', 50, 899, 'Eau de Parfum Spray'),
  ('stock-mh0247', 'MMP-MH0247-100ML', 100, 1619, 'Eau de Parfum Spray'),
  ('stock-mh0248', 'MMP-MH0248-6ML', 6, 479, 'Concentrated Perfume Oil'),
  ('stock-mh0248', 'MMP-MH0248-12ML', 12, 839, 'Concentrated Perfume Oil'),
  ('stock-mh0248', 'MMP-MH0248-30ML', 30, 539, 'Eau de Parfum Spray'),
  ('stock-mh0248', 'MMP-MH0248-50ML', 50, 839, 'Eau de Parfum Spray'),
  ('stock-mh0248', 'MMP-MH0248-100ML', 100, 1479, 'Eau de Parfum Spray'),
  ('stock-nobc-f78e84d9', 'MMP-NOBC9DB480-6ML', 6, 590, 'Concentrated Perfume Oil'),
  ('stock-nobc-f78e84d9', 'MMP-NOBC9DB480-12ML', 12, 1059, 'Concentrated Perfume Oil'),
  ('stock-nobc-f78e84d9', 'MMP-NOBC9DB480-30ML', 30, 679, 'Eau de Parfum Spray'),
  ('stock-nobc-f78e84d9', 'MMP-NOBC9DB480-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-nobc-f78e84d9', 'MMP-NOBC9DB480-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0249', 'MMP-MH0249-6ML', 6, 739, 'Concentrated Perfume Oil'),
  ('stock-mh0249', 'MMP-MH0249-12ML', 12, 1359, 'Concentrated Perfume Oil'),
  ('stock-mh0249', 'MMP-MH0249-30ML', 30, 819, 'Eau de Parfum Spray'),
  ('stock-mh0249', 'MMP-MH0249-50ML', 50, 1239, 'Eau de Parfum Spray'),
  ('stock-mh0249', 'MMP-MH0249-100ML', 100, 2289, 'Eau de Parfum Spray'),
  ('stock-mh0250', 'MMP-MH0250-6ML', 6, 569, 'Concentrated Perfume Oil'),
  ('stock-mh0250', 'MMP-MH0250-12ML', 12, 983, 'Concentrated Perfume Oil'),
  ('stock-mh0250', 'MMP-MH0250-30ML', 30, 631, 'Eau de Parfum Spray'),
  ('stock-mh0250', 'MMP-MH0250-50ML', 50, 975, 'Eau de Parfum Spray'),
  ('stock-mh0250', 'MMP-MH0250-100ML', 100, 1684, 'Eau de Parfum Spray'),
  ('stock-nobc-3afa4379', 'MMP-NOBCA61B13-6ML', 6, 590, 'Concentrated Perfume Oil'),
  ('stock-nobc-3afa4379', 'MMP-NOBCA61B13-12ML', 12, 1059, 'Concentrated Perfume Oil'),
  ('stock-nobc-3afa4379', 'MMP-NOBCA61B13-30ML', 30, 679, 'Eau de Parfum Spray'),
  ('stock-nobc-3afa4379', 'MMP-NOBCA61B13-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-nobc-3afa4379', 'MMP-NOBCA61B13-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0252', 'MMP-MH0252-6ML', 6, 519, 'Concentrated Perfume Oil'),
  ('stock-mh0252', 'MMP-MH0252-12ML', 12, 899, 'Concentrated Perfume Oil'),
  ('stock-mh0252', 'MMP-MH0252-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0252', 'MMP-MH0252-50ML', 50, 869, 'Eau de Parfum Spray'),
  ('stock-mh0252', 'MMP-MH0252-100ML', 100, 1539, 'Eau de Parfum Spray'),
  ('stock-mh0251', 'MMP-MH0251-6ML', 6, 579, 'Concentrated Perfume Oil'),
  ('stock-mh0251', 'MMP-MH0251-12ML', 12, 999, 'Concentrated Perfume Oil'),
  ('stock-mh0251', 'MMP-MH0251-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-mh0251', 'MMP-MH0251-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-mh0251', 'MMP-MH0251-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0253', 'MMP-MH0253-6ML', 6, 1236, 'Concentrated Perfume Oil'),
  ('stock-mh0253', 'MMP-MH0253-12ML', 12, 2348, 'Concentrated Perfume Oil'),
  ('stock-mh0253', 'MMP-MH0253-30ML', 30, 1266, 'Eau de Parfum Spray'),
  ('stock-mh0253', 'MMP-MH0253-50ML', 50, 2210, 'Eau de Parfum Spray'),
  ('stock-mh0253', 'MMP-MH0253-100ML', 100, 4331, 'Eau de Parfum Spray'),
  ('stock-mh0254', 'MMP-MH0254-6ML', 6, 945, 'Concentrated Perfume Oil'),
  ('stock-mh0254', 'MMP-MH0254-12ML', 12, 1823, 'Concentrated Perfume Oil'),
  ('stock-mh0254', 'MMP-MH0254-30ML', 30, 991, 'Eau de Parfum Spray'),
  ('stock-mh0254', 'MMP-MH0254-50ML', 50, 1675, 'Eau de Parfum Spray'),
  ('stock-mh0254', 'MMP-MH0254-100ML', 100, 3184, 'Eau de Parfum Spray'),
  ('stock-mh0255', 'MMP-MH0255-6ML', 6, 829, 'Concentrated Perfume Oil'),
  ('stock-mh0255', 'MMP-MH0255-12ML', 12, 1559, 'Concentrated Perfume Oil'),
  ('stock-mh0255', 'MMP-MH0255-30ML', 30, 879, 'Eau de Parfum Spray'),
  ('stock-mh0255', 'MMP-MH0255-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-mh0255', 'MMP-MH0255-100ML', 100, 2709, 'Eau de Parfum Spray'),
  ('stock-mh0256', 'MMP-MH0256-6ML', 6, 519, 'Concentrated Perfume Oil'),
  ('stock-mh0256', 'MMP-MH0256-12ML', 12, 899, 'Concentrated Perfume Oil'),
  ('stock-mh0256', 'MMP-MH0256-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0256', 'MMP-MH0256-50ML', 50, 869, 'Eau de Parfum Spray'),
  ('stock-mh0256', 'MMP-MH0256-100ML', 100, 1539, 'Eau de Parfum Spray'),
  ('stock-mh0257', 'MMP-MH0257-6ML', 6, 539, 'Concentrated Perfume Oil'),
  ('stock-mh0257', 'MMP-MH0257-12ML', 12, 969, 'Concentrated Perfume Oil'),
  ('stock-mh0257', 'MMP-MH0257-30ML', 30, 639, 'Eau de Parfum Spray'),
  ('stock-mh0257', 'MMP-MH0257-50ML', 50, 919, 'Eau de Parfum Spray'),
  ('stock-mh0257', 'MMP-MH0257-100ML', 100, 1649, 'Eau de Parfum Spray'),
  ('stock-mh0258', 'MMP-MH0258-6ML', 6, 879, 'Concentrated Perfume Oil'),
  ('stock-mh0258', 'MMP-MH0258-12ML', 12, 1679, 'Concentrated Perfume Oil'),
  ('stock-mh0258', 'MMP-MH0258-30ML', 30, 929, 'Eau de Parfum Spray'),
  ('stock-mh0258', 'MMP-MH0258-50ML', 50, 1549, 'Eau de Parfum Spray'),
  ('stock-mh0258', 'MMP-MH0258-100ML', 100, 2919, 'Eau de Parfum Spray'),
  ('stock-mh0259', 'MMP-MH0259-6ML', 6, 749, 'Concentrated Perfume Oil'),
  ('stock-mh0259', 'MMP-MH0259-12ML', 12, 1379, 'Concentrated Perfume Oil'),
  ('stock-mh0259', 'MMP-MH0259-30ML', 30, 849, 'Eau de Parfum Spray'),
  ('stock-mh0259', 'MMP-MH0259-50ML', 50, 1259, 'Eau de Parfum Spray'),
  ('stock-mh0259', 'MMP-MH0259-100ML', 100, 2329, 'Eau de Parfum Spray'),
  ('stock-mh0260', 'MMP-MH0260-6ML', 6, 719, 'Concentrated Perfume Oil'),
  ('stock-mh0260', 'MMP-MH0260-12ML', 12, 1319, 'Concentrated Perfume Oil'),
  ('stock-mh0260', 'MMP-MH0260-30ML', 30, 809, 'Eau de Parfum Spray'),
  ('stock-mh0260', 'MMP-MH0260-50ML', 50, 1199, 'Eau de Parfum Spray'),
  ('stock-mh0260', 'MMP-MH0260-100ML', 100, 2229, 'Eau de Parfum Spray'),
  ('stock-nobc-4322809f', 'MMP-NOBCBE5CC3-6ML', 6, 1649, 'Concentrated Perfume Oil'),
  ('stock-nobc-4322809f', 'MMP-NOBCBE5CC3-12ML', 12, 3219, 'Concentrated Perfume Oil'),
  ('stock-nobc-4322809f', 'MMP-NOBCBE5CC3-30ML', 30, 1659, 'Eau de Parfum Spray'),
  ('stock-nobc-4322809f', 'MMP-NOBCBE5CC3-50ML', 50, 2969, 'Eau de Parfum Spray'),
  ('stock-nobc-4322809f', 'MMP-NOBCBE5CC3-100ML', 100, 5959, 'Eau de Parfum Spray'),
  ('stock-nobc-ddc27373', 'MMP-NOBC087624-6ML', 6, 1649, 'Concentrated Perfume Oil'),
  ('stock-nobc-ddc27373', 'MMP-NOBC087624-12ML', 12, 3219, 'Concentrated Perfume Oil'),
  ('stock-nobc-ddc27373', 'MMP-NOBC087624-30ML', 30, 1659, 'Eau de Parfum Spray'),
  ('stock-nobc-ddc27373', 'MMP-NOBC087624-50ML', 50, 2969, 'Eau de Parfum Spray'),
  ('stock-nobc-ddc27373', 'MMP-NOBC087624-100ML', 100, 5959, 'Eau de Parfum Spray'),
  ('stock-mh0261', 'MMP-MH0261-6ML', 6, 599, 'Concentrated Perfume Oil'),
  ('stock-mh0261', 'MMP-MH0261-12ML', 12, 1109, 'Concentrated Perfume Oil'),
  ('stock-mh0261', 'MMP-MH0261-30ML', 30, 699, 'Eau de Parfum Spray'),
  ('stock-mh0261', 'MMP-MH0261-50ML', 50, 1029, 'Eau de Parfum Spray'),
  ('stock-mh0261', 'MMP-MH0261-100ML', 100, 1869, 'Eau de Parfum Spray'),
  ('stock-mh0262', 'MMP-MH0262-6ML', 6, 639, 'Concentrated Perfume Oil'),
  ('stock-mh0262', 'MMP-MH0262-12ML', 12, 1159, 'Concentrated Perfume Oil'),
  ('stock-mh0262', 'MMP-MH0262-30ML', 30, 729, 'Eau de Parfum Spray'),
  ('stock-mh0262', 'MMP-MH0262-50ML', 50, 1069, 'Eau de Parfum Spray'),
  ('stock-mh0262', 'MMP-MH0262-100ML', 100, 1949, 'Eau de Parfum Spray'),
  ('stock-mh0263', 'MMP-MH0263-6ML', 6, 599, 'Concentrated Perfume Oil'),
  ('stock-mh0263', 'MMP-MH0263-12ML', 12, 1089, 'Concentrated Perfume Oil'),
  ('stock-mh0263', 'MMP-MH0263-30ML', 30, 689, 'Eau de Parfum Spray'),
  ('stock-mh0263', 'MMP-MH0263-50ML', 50, 1019, 'Eau de Parfum Spray'),
  ('stock-mh0263', 'MMP-MH0263-100ML', 100, 1839, 'Eau de Parfum Spray'),
  ('stock-mh0264', 'MMP-MH0264-6ML', 6, 510, 'Concentrated Perfume Oil'),
  ('stock-mh0264', 'MMP-MH0264-12ML', 12, 909, 'Concentrated Perfume Oil'),
  ('stock-mh0264', 'MMP-MH0264-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0264', 'MMP-MH0264-50ML', 50, 889, 'Eau de Parfum Spray'),
  ('stock-mh0264', 'MMP-MH0264-100ML', 100, 1609, 'Eau de Parfum Spray'),
  ('stock-mh0265', 'MMP-MH0265-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0265', 'MMP-MH0265-12ML', 12, 899, 'Concentrated Perfume Oil'),
  ('stock-mh0265', 'MMP-MH0265-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0265', 'MMP-MH0265-50ML', 50, 869, 'Eau de Parfum Spray'),
  ('stock-mh0265', 'MMP-MH0265-100ML', 100, 1539, 'Eau de Parfum Spray'),
  ('stock-mh0266', 'MMP-MH0266-6ML', 6, 819, 'Concentrated Perfume Oil'),
  ('stock-mh0266', 'MMP-MH0266-12ML', 12, 1519, 'Concentrated Perfume Oil'),
  ('stock-mh0266', 'MMP-MH0266-30ML', 30, 909, 'Eau de Parfum Spray'),
  ('stock-mh0266', 'MMP-MH0266-50ML', 50, 1370, 'Eau de Parfum Spray'),
  ('stock-mh0266', 'MMP-MH0266-100ML', 100, 2549, 'Eau de Parfum Spray'),
  ('stock-mh0267', 'MMP-MH0267-6ML', 6, 539, 'Concentrated Perfume Oil'),
  ('stock-mh0267', 'MMP-MH0267-12ML', 12, 969, 'Concentrated Perfume Oil'),
  ('stock-mh0267', 'MMP-MH0267-30ML', 30, 639, 'Eau de Parfum Spray'),
  ('stock-mh0267', 'MMP-MH0267-50ML', 50, 919, 'Eau de Parfum Spray'),
  ('stock-mh0267', 'MMP-MH0267-100ML', 100, 1639, 'Eau de Parfum Spray'),
  ('stock-mh0268', 'MMP-MH0268-6ML', 6, 523, 'Concentrated Perfume Oil'),
  ('stock-mh0268', 'MMP-MH0268-12ML', 12, 939, 'Concentrated Perfume Oil'),
  ('stock-mh0268', 'MMP-MH0268-30ML', 30, 639, 'Eau de Parfum Spray'),
  ('stock-mh0268', 'MMP-MH0268-50ML', 50, 929, 'Eau de Parfum Spray'),
  ('stock-mh0268', 'MMP-MH0268-100ML', 100, 1659, 'Eau de Parfum Spray'),
  ('stock-mh0269', 'MMP-MH0269-6ML', 6, 539, 'Concentrated Perfume Oil'),
  ('stock-mh0269', 'MMP-MH0269-12ML', 12, 970, 'Concentrated Perfume Oil'),
  ('stock-mh0269', 'MMP-MH0269-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-mh0269', 'MMP-MH0269-50ML', 50, 959, 'Eau de Parfum Spray'),
  ('stock-mh0269', 'MMP-MH0269-100ML', 100, 1719, 'Eau de Parfum Spray'),
  ('stock-mh0270', 'MMP-MH0270-6ML', 6, 549, 'Concentrated Perfume Oil'),
  ('stock-mh0270', 'MMP-MH0270-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0270', 'MMP-MH0270-30ML', 30, 509, 'Eau de Parfum Spray'),
  ('stock-mh0270', 'MMP-MH0270-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0270', 'MMP-MH0270-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-mh0271', 'MMP-MH0271-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0271', 'MMP-MH0271-12ML', 12, 779, 'Concentrated Perfume Oil'),
  ('stock-mh0271', 'MMP-MH0271-30ML', 30, 509, 'Eau de Parfum Spray'),
  ('stock-mh0271', 'MMP-MH0271-50ML', 50, 779, 'Eau de Parfum Spray'),
  ('stock-mh0271', 'MMP-MH0271-100ML', 100, 1369, 'Eau de Parfum Spray'),
  ('stock-mh0272', 'MMP-MH0272-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0272', 'MMP-MH0272-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0272', 'MMP-MH0272-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0272', 'MMP-MH0272-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0272', 'MMP-MH0272-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-mh0273', 'MMP-MH0273-6ML', 6, 519, 'Concentrated Perfume Oil'),
  ('stock-mh0273', 'MMP-MH0273-12ML', 12, 919, 'Concentrated Perfume Oil'),
  ('stock-mh0273', 'MMP-MH0273-30ML', 30, 589, 'Eau de Parfum Spray'),
  ('stock-mh0273', 'MMP-MH0273-50ML', 50, 909, 'Eau de Parfum Spray'),
  ('stock-mh0273', 'MMP-MH0273-100ML', 100, 1629, 'Eau de Parfum Spray'),
  ('stock-mh0274', 'MMP-MH0274-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0274', 'MMP-MH0274-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0274', 'MMP-MH0274-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0274', 'MMP-MH0274-50ML', 50, 810, 'Eau de Parfum Spray'),
  ('stock-mh0274', 'MMP-MH0274-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-nobc-41239083', 'MMP-NOBCF4CD40-6ML', 6, 719, 'Concentrated Perfume Oil'),
  ('stock-nobc-41239083', 'MMP-NOBCF4CD40-12ML', 12, 1319, 'Concentrated Perfume Oil'),
  ('stock-nobc-41239083', 'MMP-NOBCF4CD40-30ML', 30, 809, 'Eau de Parfum Spray'),
  ('stock-nobc-41239083', 'MMP-NOBCF4CD40-50ML', 50, 1199, 'Eau de Parfum Spray'),
  ('stock-nobc-41239083', 'MMP-NOBCF4CD40-100ML', 100, 2229, 'Eau de Parfum Spray'),
  ('stock-mh0275', 'MMP-MH0275-6ML', 6, 722, 'Concentrated Perfume Oil'),
  ('stock-mh0275', 'MMP-MH0275-12ML', 12, 1329, 'Concentrated Perfume Oil'),
  ('stock-mh0275', 'MMP-MH0275-30ML', 30, 780, 'Eau de Parfum Spray'),
  ('stock-mh0275', 'MMP-MH0275-50ML', 50, 1263, 'Eau de Parfum Spray'),
  ('stock-mh0275', 'MMP-MH0275-100ML', 100, 2302, 'Eau de Parfum Spray'),
  ('stock-mh0276', 'MMP-MH0276-6ML', 6, 1030, 'Concentrated Perfume Oil'),
  ('stock-mh0276', 'MMP-MH0276-12ML', 12, 1915, 'Concentrated Perfume Oil'),
  ('stock-mh0276', 'MMP-MH0276-30ML', 30, 1072, 'Eau de Parfum Spray'),
  ('stock-mh0276', 'MMP-MH0276-50ML', 50, 1832, 'Eau de Parfum Spray'),
  ('stock-mh0276', 'MMP-MH0276-100ML', 100, 3520, 'Eau de Parfum Spray'),
  ('stock-mh0277', 'MMP-MH0277-6ML', 6, 722, 'Concentrated Perfume Oil'),
  ('stock-mh0277', 'MMP-MH0277-12ML', 12, 1329, 'Concentrated Perfume Oil'),
  ('stock-mh0277', 'MMP-MH0277-30ML', 30, 780, 'Eau de Parfum Spray'),
  ('stock-mh0277', 'MMP-MH0277-50ML', 50, 1263, 'Eau de Parfum Spray'),
  ('stock-mh0277', 'MMP-MH0277-100ML', 100, 2302, 'Eau de Parfum Spray'),
  ('stock-mh0278', 'MMP-MH0278-6ML', 6, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0278', 'MMP-MH0278-12ML', 12, 1469, 'Concentrated Perfume Oil'),
  ('stock-mh0278', 'MMP-MH0278-30ML', 30, 889, 'Eau de Parfum Spray'),
  ('stock-mh0278', 'MMP-MH0278-50ML', 50, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0278', 'MMP-MH0278-100ML', 100, 2659, 'Eau de Parfum Spray'),
  ('stock-mh0279', 'MMP-MH0279-6ML', 6, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0279', 'MMP-MH0279-12ML', 12, 1469, 'Concentrated Perfume Oil'),
  ('stock-mh0279', 'MMP-MH0279-30ML', 30, 889, 'Eau de Parfum Spray'),
  ('stock-mh0279', 'MMP-MH0279-50ML', 50, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0279', 'MMP-MH0279-100ML', 100, 2659, 'Eau de Parfum Spray'),
  ('stock-mh0280', 'MMP-MH0280-6ML', 6, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0280', 'MMP-MH0280-12ML', 12, 1509, 'Concentrated Perfume Oil'),
  ('stock-mh0280', 'MMP-MH0280-30ML', 30, 919, 'Eau de Parfum Spray'),
  ('stock-mh0280', 'MMP-MH0280-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-mh0280', 'MMP-MH0280-100ML', 100, 2779, 'Eau de Parfum Spray'),
  ('stock-mh0281', 'MMP-MH0281-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0281', 'MMP-MH0281-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0281', 'MMP-MH0281-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0281', 'MMP-MH0281-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0281', 'MMP-MH0281-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-nobc-7d21fba2', 'MMP-NOBCFB3A88-6ML', 6, 809, 'Concentrated Perfume Oil'),
  ('stock-nobc-7d21fba2', 'MMP-NOBCFB3A88-12ML', 12, 1509, 'Concentrated Perfume Oil'),
  ('stock-nobc-7d21fba2', 'MMP-NOBCFB3A88-30ML', 30, 919, 'Eau de Parfum Spray'),
  ('stock-nobc-7d21fba2', 'MMP-NOBCFB3A88-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-nobc-7d21fba2', 'MMP-NOBCFB3A88-100ML', 100, 2779, 'Eau de Parfum Spray'),
  ('stock-mh0282', 'MMP-MH0282-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0282', 'MMP-MH0282-12ML', 12, 879, 'Concentrated Perfume Oil'),
  ('stock-mh0282', 'MMP-MH0282-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0282', 'MMP-MH0282-50ML', 50, 869, 'Eau de Parfum Spray'),
  ('stock-mh0282', 'MMP-MH0282-100ML', 100, 1559, 'Eau de Parfum Spray'),
  ('stock-mh0283', 'MMP-MH0283-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0283', 'MMP-MH0283-12ML', 12, 839, 'Concentrated Perfume Oil'),
  ('stock-mh0283', 'MMP-MH0283-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0283', 'MMP-MH0283-50ML', 50, 839, 'Eau de Parfum Spray'),
  ('stock-mh0283', 'MMP-MH0283-100ML', 100, 1479, 'Eau de Parfum Spray'),
  ('stock-mh0284', 'MMP-MH0284-6ML', 6, 736, 'Concentrated Perfume Oil'),
  ('stock-mh0284', 'MMP-MH0284-12ML', 12, 1360, 'Concentrated Perfume Oil'),
  ('stock-mh0284', 'MMP-MH0284-30ML', 30, 793, 'Eau de Parfum Spray'),
  ('stock-mh0284', 'MMP-MH0284-50ML', 50, 1290, 'Eau de Parfum Spray'),
  ('stock-mh0284', 'MMP-MH0284-100ML', 100, 2359, 'Eau de Parfum Spray'),
  ('stock-mh0285', 'MMP-MH0285-6ML', 6, 1647, 'Concentrated Perfume Oil'),
  ('stock-mh0285', 'MMP-MH0285-12ML', 12, 3214, 'Concentrated Perfume Oil'),
  ('stock-mh0285', 'MMP-MH0285-30ML', 30, 1656, 'Eau de Parfum Spray'),
  ('stock-mh0285', 'MMP-MH0285-50ML', 50, 2968, 'Eau de Parfum Spray'),
  ('stock-mh0285', 'MMP-MH0285-100ML', 100, 5956, 'Eau de Parfum Spray'),
  ('stock-mh0286', 'MMP-MH0286-6ML', 6, 569, 'Concentrated Perfume Oil'),
  ('stock-mh0286', 'MMP-MH0286-12ML', 12, 1039, 'Concentrated Perfume Oil'),
  ('stock-mh0286', 'MMP-MH0286-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-mh0286', 'MMP-MH0286-50ML', 50, 1019, 'Eau de Parfum Spray'),
  ('stock-mh0286', 'MMP-MH0286-100ML', 100, 1839, 'Eau de Parfum Spray'),
  ('stock-mh0287', 'MMP-MH0287-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0287', 'MMP-MH0287-12ML', 12, 879, 'Concentrated Perfume Oil'),
  ('stock-mh0287', 'MMP-MH0287-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0287', 'MMP-MH0287-50ML', 50, 879, 'Eau de Parfum Spray'),
  ('stock-mh0287', 'MMP-MH0287-100ML', 100, 1559, 'Eau de Parfum Spray'),
  ('stock-mh0288', 'MMP-MH0288-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0288', 'MMP-MH0288-12ML', 12, 879, 'Concentrated Perfume Oil'),
  ('stock-mh0288', 'MMP-MH0288-30ML', 30, 569, 'Eau de Parfum Spray'),
  ('stock-mh0288', 'MMP-MH0288-50ML', 50, 879, 'Eau de Parfum Spray'),
  ('stock-mh0288', 'MMP-MH0288-100ML', 100, 1559, 'Eau de Parfum Spray'),
  ('stock-mh0289', 'MMP-MH0289-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0289', 'MMP-MH0289-12ML', 12, 819, 'Concentrated Perfume Oil'),
  ('stock-mh0289', 'MMP-MH0289-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0289', 'MMP-MH0289-50ML', 50, 819, 'Eau de Parfum Spray'),
  ('stock-mh0289', 'MMP-MH0289-100ML', 100, 1439, 'Eau de Parfum Spray'),
  ('stock-mh0290', 'MMP-MH0290-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0290', 'MMP-MH0290-12ML', 12, 859, 'Concentrated Perfume Oil'),
  ('stock-mh0290', 'MMP-MH0290-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0290', 'MMP-MH0290-50ML', 50, 849, 'Eau de Parfum Spray'),
  ('stock-mh0290', 'MMP-MH0290-100ML', 100, 1509, 'Eau de Parfum Spray'),
  ('stock-mh0291', 'MMP-MH0291-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0291', 'MMP-MH0291-12ML', 12, 859, 'Concentrated Perfume Oil'),
  ('stock-mh0291', 'MMP-MH0291-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0291', 'MMP-MH0291-50ML', 50, 859, 'Eau de Parfum Spray'),
  ('stock-mh0291', 'MMP-MH0291-100ML', 100, 1519, 'Eau de Parfum Spray'),
  ('stock-mh0292', 'MMP-MH0292-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0292', 'MMP-MH0292-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0292', 'MMP-MH0292-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0292', 'MMP-MH0292-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0292', 'MMP-MH0292-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-nobc-8a3aae16', 'MMP-NOBCA857F2-6ML', 6, 789, 'Concentrated Perfume Oil'),
  ('stock-nobc-8a3aae16', 'MMP-NOBCA857F2-12ML', 12, 1399, 'Concentrated Perfume Oil'),
  ('stock-nobc-8a3aae16', 'MMP-NOBCA857F2-30ML', 30, 879, 'Eau de Parfum Spray'),
  ('stock-nobc-8a3aae16', 'MMP-NOBCA857F2-50ML', 50, 1302, 'Eau de Parfum Spray'),
  ('stock-nobc-8a3aae16', 'MMP-NOBCA857F2-100ML', 100, 2389, 'Eau de Parfum Spray'),
  ('stock-nobc-16683696', 'MMP-NOBCE57641-6ML', 6, 789, 'Concentrated Perfume Oil'),
  ('stock-nobc-16683696', 'MMP-NOBCE57641-12ML', 12, 1399, 'Concentrated Perfume Oil'),
  ('stock-nobc-16683696', 'MMP-NOBCE57641-30ML', 30, 879, 'Eau de Parfum Spray'),
  ('stock-nobc-16683696', 'MMP-NOBCE57641-50ML', 50, 1302, 'Eau de Parfum Spray'),
  ('stock-nobc-16683696', 'MMP-NOBCE57641-100ML', 100, 2389, 'Eau de Parfum Spray'),
  ('stock-mh0293', 'MMP-MH0293-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0293', 'MMP-MH0293-12ML', 12, 859, 'Concentrated Perfume Oil'),
  ('stock-mh0293', 'MMP-MH0293-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0293', 'MMP-MH0293-50ML', 50, 859, 'Eau de Parfum Spray'),
  ('stock-mh0293', 'MMP-MH0293-100ML', 100, 1519, 'Eau de Parfum Spray'),
  ('stock-mh0294', 'MMP-MH0294-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0294', 'MMP-MH0294-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0294', 'MMP-MH0294-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0294', 'MMP-MH0294-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0294', 'MMP-MH0294-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0295', 'MMP-MH0295-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0295', 'MMP-MH0295-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0295', 'MMP-MH0295-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0295', 'MMP-MH0295-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0295', 'MMP-MH0295-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0296', 'MMP-MH0296-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0296', 'MMP-MH0296-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0296', 'MMP-MH0296-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0296', 'MMP-MH0296-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0296', 'MMP-MH0296-100ML', 100, 1389, 'Eau de Parfum Spray'),
  ('stock-nobc-ae0cb4c1', 'MMP-NOBC1F5D95-6ML', 6, 1259, 'Concentrated Perfume Oil'),
  ('stock-nobc-ae0cb4c1', 'MMP-NOBC1F5D95-12ML', 12, 2179, 'Concentrated Perfume Oil'),
  ('stock-nobc-ae0cb4c1', 'MMP-NOBC1F5D95-30ML', 30, 1279, 'Eau de Parfum Spray'),
  ('stock-nobc-ae0cb4c1', 'MMP-NOBC1F5D95-50ML', 50, 1999, 'Eau de Parfum Spray'),
  ('stock-nobc-ae0cb4c1', 'MMP-NOBC1F5D95-100ML', 100, 3799, 'Eau de Parfum Spray'),
  ('stock-mh0298', 'MMP-MH0298-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0298', 'MMP-MH0298-12ML', 12, 819, 'Concentrated Perfume Oil'),
  ('stock-mh0298', 'MMP-MH0298-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0298', 'MMP-MH0298-50ML', 50, 819, 'Eau de Parfum Spray'),
  ('stock-mh0298', 'MMP-MH0298-100ML', 100, 1439, 'Eau de Parfum Spray'),
  ('stock-mh0299', 'MMP-MH0299-6ML', 6, 743, 'Concentrated Perfume Oil'),
  ('stock-mh0299', 'MMP-MH0299-12ML', 12, 1376, 'Concentrated Perfume Oil'),
  ('stock-mh0299', 'MMP-MH0299-30ML', 30, 800, 'Eau de Parfum Spray'),
  ('stock-mh0299', 'MMP-MH0299-50ML', 50, 1302, 'Eau de Parfum Spray'),
  ('stock-mh0299', 'MMP-MH0299-100ML', 100, 2385, 'Eau de Parfum Spray'),
  ('stock-mh0300', 'MMP-MH0300-6ML', 6, 542, 'Concentrated Perfume Oil'),
  ('stock-mh0300', 'MMP-MH0300-12ML', 12, 931, 'Concentrated Perfume Oil'),
  ('stock-mh0300', 'MMP-MH0300-30ML', 30, 609, 'Eau de Parfum Spray'),
  ('stock-mh0300', 'MMP-MH0300-50ML', 50, 932, 'Eau de Parfum Spray'),
  ('stock-mh0300', 'MMP-MH0300-100ML', 100, 1592, 'Eau de Parfum Spray'),
  ('stock-mh0301', 'MMP-MH0301-50ML', 50, 1099, 'Eau de Parfum Spray'),
  ('stock-mh0301', 'MMP-MH0301-100ML', 100, 1999, 'Eau de Parfum Spray'),
  ('stock-mh0297', 'MMP-MH0297-50ML', 50, 1199, 'Eau de Parfum Spray'),
  ('stock-mh0297', 'MMP-MH0297-100ML', 100, 2229, 'Eau de Parfum Spray'),
  ('stock-mh0302', 'MMP-MH0302-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0302', 'MMP-MH0302-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0302', 'MMP-MH0302-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0302', 'MMP-MH0302-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0302', 'MMP-MH0302-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0303', 'MMP-MH0303-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0303', 'MMP-MH0303-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0303', 'MMP-MH0303-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0303', 'MMP-MH0303-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0303', 'MMP-MH0303-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0304', 'MMP-MH0304-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0304', 'MMP-MH0304-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0304', 'MMP-MH0304-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0304', 'MMP-MH0304-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0304', 'MMP-MH0304-100ML', 100, 1409, 'Eau de Parfum Spray'),
  ('stock-mh0305', 'MMP-MH0305-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0305', 'MMP-MH0305-12ML', 12, 829, 'Concentrated Perfume Oil'),
  ('stock-mh0305', 'MMP-MH0305-30ML', 30, 539, 'Eau de Parfum Spray'),
  ('stock-mh0305', 'MMP-MH0305-50ML', 50, 830, 'Eau de Parfum Spray'),
  ('stock-mh0305', 'MMP-MH0305-100ML', 100, 1469, 'Eau de Parfum Spray'),
  ('stock-mh0306', 'MMP-MH0306-6ML', 6, 479, 'Concentrated Perfume Oil'),
  ('stock-mh0306', 'MMP-MH0306-12ML', 12, 829, 'Concentrated Perfume Oil'),
  ('stock-mh0306', 'MMP-MH0306-30ML', 30, 539, 'Eau de Parfum Spray'),
  ('stock-mh0306', 'MMP-MH0306-50ML', 50, 839, 'Eau de Parfum Spray'),
  ('stock-mh0306', 'MMP-MH0306-100ML', 100, 1479, 'Eau de Parfum Spray'),
  ('stock-mh0307', 'MMP-MH0307-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0307', 'MMP-MH0307-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0307', 'MMP-MH0307-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0307', 'MMP-MH0307-50ML', 50, 810, 'Eau de Parfum Spray'),
  ('stock-mh0307', 'MMP-MH0307-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0308', 'MMP-MH0308-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0308', 'MMP-MH0308-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0308', 'MMP-MH0308-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0308', 'MMP-MH0308-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0308', 'MMP-MH0308-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0309', 'MMP-MH0309-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0309', 'MMP-MH0309-12ML', 12, 819, 'Concentrated Perfume Oil'),
  ('stock-mh0309', 'MMP-MH0309-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0309', 'MMP-MH0309-50ML', 50, 819, 'Eau de Parfum Spray'),
  ('stock-mh0309', 'MMP-MH0309-100ML', 100, 1439, 'Eau de Parfum Spray'),
  ('stock-mh0310', 'MMP-MH0310-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0310', 'MMP-MH0310-12ML', 12, 819, 'Concentrated Perfume Oil'),
  ('stock-mh0310', 'MMP-MH0310-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0310', 'MMP-MH0310-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0310', 'MMP-MH0310-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0311', 'MMP-MH0311-6ML', 6, 479, 'Concentrated Perfume Oil'),
  ('stock-mh0311', 'MMP-MH0311-12ML', 12, 849, 'Concentrated Perfume Oil'),
  ('stock-mh0311', 'MMP-MH0311-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0311', 'MMP-MH0311-50ML', 50, 839, 'Eau de Parfum Spray'),
  ('stock-mh0311', 'MMP-MH0311-100ML', 100, 1490, 'Eau de Parfum Spray'),
  ('stock-mh0312', 'MMP-MH0312-6ML', 6, 479, 'Concentrated Perfume Oil'),
  ('stock-mh0312', 'MMP-MH0312-12ML', 12, 829, 'Concentrated Perfume Oil'),
  ('stock-mh0312', 'MMP-MH0312-30ML', 30, 539, 'Eau de Parfum Spray'),
  ('stock-mh0312', 'MMP-MH0312-50ML', 50, 830, 'Eau de Parfum Spray'),
  ('stock-mh0312', 'MMP-MH0312-100ML', 100, 1469, 'Eau de Parfum Spray'),
  ('stock-mh0313', 'MMP-MH0313-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0313', 'MMP-MH0313-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0313', 'MMP-MH0313-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0313', 'MMP-MH0313-50ML', 50, 810, 'Eau de Parfum Spray'),
  ('stock-mh0313', 'MMP-MH0313-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0314', 'MMP-MH0314-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0314', 'MMP-MH0314-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0314', 'MMP-MH0314-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0314', 'MMP-MH0314-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0314', 'MMP-MH0314-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0315', 'MMP-MH0315-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0315', 'MMP-MH0315-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0315', 'MMP-MH0315-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0315', 'MMP-MH0315-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0315', 'MMP-MH0315-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-nobc-71bd10f6', 'MMP-NOBC474D39-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-nobc-71bd10f6', 'MMP-NOBC474D39-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-nobc-71bd10f6', 'MMP-NOBC474D39-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-nobc-71bd10f6', 'MMP-NOBC474D39-50ML', 50, 819, 'Eau de Parfum Spray'),
  ('stock-nobc-71bd10f6', 'MMP-NOBC474D39-100ML', 100, 1459, 'Eau de Parfum Spray'),
  ('stock-mh0316', 'MMP-MH0316-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0316', 'MMP-MH0316-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0316', 'MMP-MH0316-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0316', 'MMP-MH0316-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0316', 'MMP-MH0316-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0317', 'MMP-MH0317-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0317', 'MMP-MH0317-12ML', 12, 839, 'Concentrated Perfume Oil'),
  ('stock-mh0317', 'MMP-MH0317-30ML', 30, 539, 'Eau de Parfum Spray'),
  ('stock-mh0317', 'MMP-MH0317-50ML', 50, 829, 'Eau de Parfum Spray'),
  ('stock-mh0317', 'MMP-MH0317-100ML', 100, 1469, 'Eau de Parfum Spray'),
  ('stock-mh0318', 'MMP-MH0318-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0318', 'MMP-MH0318-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0318', 'MMP-MH0318-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0318', 'MMP-MH0318-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0318', 'MMP-MH0318-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0319', 'MMP-MH0319-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0319', 'MMP-MH0319-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0319', 'MMP-MH0319-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0319', 'MMP-MH0319-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0319', 'MMP-MH0319-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0320', 'MMP-MH0320-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0320', 'MMP-MH0320-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0320', 'MMP-MH0320-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0320', 'MMP-MH0320-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0320', 'MMP-MH0320-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0321', 'MMP-MH0321-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0321', 'MMP-MH0321-12ML', 12, 919, 'Concentrated Perfume Oil'),
  ('stock-mh0321', 'MMP-MH0321-30ML', 30, 604, 'Eau de Parfum Spray'),
  ('stock-mh0321', 'MMP-MH0321-50ML', 50, 922, 'Eau de Parfum Spray'),
  ('stock-mh0321', 'MMP-MH0321-100ML', 100, 1571, 'Eau de Parfum Spray'),
  ('stock-mh0322', 'MMP-MH0322-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0322', 'MMP-MH0322-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0322', 'MMP-MH0322-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0322', 'MMP-MH0322-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0322', 'MMP-MH0322-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0323', 'MMP-MH0323-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0323', 'MMP-MH0323-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0323', 'MMP-MH0323-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0323', 'MMP-MH0323-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0323', 'MMP-MH0323-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0324', 'MMP-MH0324-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0324', 'MMP-MH0324-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0324', 'MMP-MH0324-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0324', 'MMP-MH0324-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0324', 'MMP-MH0324-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0325', 'MMP-MH0325-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0325', 'MMP-MH0325-12ML', 12, 860, 'Concentrated Perfume Oil'),
  ('stock-mh0325', 'MMP-MH0325-30ML', 30, 549, 'Eau de Parfum Spray'),
  ('stock-mh0325', 'MMP-MH0325-50ML', 50, 859, 'Eau de Parfum Spray'),
  ('stock-mh0325', 'MMP-MH0325-100ML', 100, 1519, 'Eau de Parfum Spray'),
  ('stock-mh0326', 'MMP-MH0326-6ML', 6, 599, 'Concentrated Perfume Oil'),
  ('stock-mh0326', 'MMP-MH0326-12ML', 12, 1029, 'Concentrated Perfume Oil'),
  ('stock-mh0326', 'MMP-MH0326-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-mh0326', 'MMP-MH0326-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-mh0326', 'MMP-MH0326-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-mh0327', 'MMP-MH0327-6ML', 6, 549, 'Concentrated Perfume Oil'),
  ('stock-mh0327', 'MMP-MH0327-12ML', 12, 969, 'Concentrated Perfume Oil'),
  ('stock-mh0327', 'MMP-MH0327-30ML', 30, 639, 'Eau de Parfum Spray'),
  ('stock-mh0327', 'MMP-MH0327-50ML', 50, 929, 'Eau de Parfum Spray'),
  ('stock-mh0327', 'MMP-MH0327-100ML', 100, 1639, 'Eau de Parfum Spray'),
  ('stock-mh0328', 'MMP-MH0328-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0328', 'MMP-MH0328-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0328', 'MMP-MH0328-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0328', 'MMP-MH0328-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0328', 'MMP-MH0328-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0329', 'MMP-MH0329-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0329', 'MMP-MH0329-12ML', 12, 869, 'Concentrated Perfume Oil'),
  ('stock-mh0329', 'MMP-MH0329-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0329', 'MMP-MH0329-50ML', 50, 869, 'Eau de Parfum Spray'),
  ('stock-mh0329', 'MMP-MH0329-100ML', 100, 1469, 'Eau de Parfum Spray'),
  ('stock-mh0330', 'MMP-MH0330-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0330', 'MMP-MH0330-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0330', 'MMP-MH0330-30ML', 30, 510, 'Eau de Parfum Spray'),
  ('stock-mh0330', 'MMP-MH0330-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0330', 'MMP-MH0330-100ML', 100, 1379, 'Eau de Parfum Spray'),
  ('stock-mh0331', 'MMP-MH0331-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0331', 'MMP-MH0331-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0331', 'MMP-MH0331-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0331', 'MMP-MH0331-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0331', 'MMP-MH0331-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0332', 'MMP-MH0332-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0332', 'MMP-MH0332-12ML', 12, 789, 'Concentrated Perfume Oil'),
  ('stock-mh0332', 'MMP-MH0332-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0332', 'MMP-MH0332-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0332', 'MMP-MH0332-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0333', 'MMP-MH0333-6ML', 6, 749, 'Concentrated Perfume Oil'),
  ('stock-mh0333', 'MMP-MH0333-12ML', 12, 1379, 'Concentrated Perfume Oil'),
  ('stock-mh0333', 'MMP-MH0333-30ML', 30, 839, 'Eau de Parfum Spray'),
  ('stock-mh0333', 'MMP-MH0333-50ML', 50, 1269, 'Eau de Parfum Spray'),
  ('stock-mh0333', 'MMP-MH0333-100ML', 100, 2349, 'Eau de Parfum Spray'),
  ('stock-mh0334', 'MMP-MH0334-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0334', 'MMP-MH0334-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0334', 'MMP-MH0334-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0334', 'MMP-MH0334-50ML', 50, 799, 'Eau de Parfum Spray'),
  ('stock-mh0334', 'MMP-MH0334-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-nobc-ef785c17', 'MMP-NOBC3251CC-6ML', 6, 809, 'Concentrated Perfume Oil'),
  ('stock-nobc-ef785c17', 'MMP-NOBC3251CC-12ML', 12, 1509, 'Concentrated Perfume Oil'),
  ('stock-nobc-ef785c17', 'MMP-NOBC3251CC-30ML', 30, 919, 'Eau de Parfum Spray'),
  ('stock-nobc-ef785c17', 'MMP-NOBC3251CC-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-nobc-ef785c17', 'MMP-NOBC3251CC-100ML', 100, 2779, 'Eau de Parfum Spray'),
  ('stock-mh0335', 'MMP-MH0335-6ML', 6, 549, 'Concentrated Perfume Oil'),
  ('stock-mh0335', 'MMP-MH0335-12ML', 12, 849, 'Concentrated Perfume Oil'),
  ('stock-mh0335', 'MMP-MH0335-30ML', 30, 579, 'Eau de Parfum Spray'),
  ('stock-mh0335', 'MMP-MH0335-50ML', 50, 819, 'Eau de Parfum Spray'),
  ('stock-mh0335', 'MMP-MH0335-100ML', 100, 1449, 'Eau de Parfum Spray'),
  ('stock-mh0336', 'MMP-MH0336-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0336', 'MMP-MH0336-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0336', 'MMP-MH0336-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0336', 'MMP-MH0336-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0336', 'MMP-MH0336-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0337', 'MMP-MH0337-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0337', 'MMP-MH0337-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0337', 'MMP-MH0337-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0337', 'MMP-MH0337-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0337', 'MMP-MH0337-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0338', 'MMP-MH0338-6ML', 6, 639, 'Concentrated Perfume Oil'),
  ('stock-mh0338', 'MMP-MH0338-12ML', 12, 1149, 'Concentrated Perfume Oil'),
  ('stock-mh0338', 'MMP-MH0338-30ML', 30, 729, 'Eau de Parfum Spray'),
  ('stock-mh0338', 'MMP-MH0338-50ML', 50, 1069, 'Eau de Parfum Spray'),
  ('stock-mh0338', 'MMP-MH0338-100ML', 100, 1949, 'Eau de Parfum Spray'),
  ('stock-nobc-95bbd19b', 'MMP-NOBC8EC7F4-6ML', 6, 599, 'Concentrated Perfume Oil'),
  ('stock-nobc-95bbd19b', 'MMP-NOBC8EC7F4-12ML', 12, 1029, 'Concentrated Perfume Oil'),
  ('stock-nobc-95bbd19b', 'MMP-NOBC8EC7F4-30ML', 30, 649, 'Eau de Parfum Spray'),
  ('stock-nobc-95bbd19b', 'MMP-NOBC8EC7F4-50ML', 50, 999, 'Eau de Parfum Spray'),
  ('stock-nobc-95bbd19b', 'MMP-NOBC8EC7F4-100ML', 100, 1799, 'Eau de Parfum Spray'),
  ('stock-nobc-a0c4ce00', 'MMP-NOBCF95C95-6ML', 6, 809, 'Concentrated Perfume Oil'),
  ('stock-nobc-a0c4ce00', 'MMP-NOBCF95C95-12ML', 12, 1509, 'Concentrated Perfume Oil'),
  ('stock-nobc-a0c4ce00', 'MMP-NOBCF95C95-30ML', 30, 919, 'Eau de Parfum Spray'),
  ('stock-nobc-a0c4ce00', 'MMP-NOBCF95C95-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-nobc-a0c4ce00', 'MMP-NOBCF95C95-100ML', 100, 2779, 'Eau de Parfum Spray'),
  ('stock-nobc-45a93fdd', 'MMP-NOBC84F2E9-6ML', 6, 809, 'Concentrated Perfume Oil'),
  ('stock-nobc-45a93fdd', 'MMP-NOBC84F2E9-12ML', 12, 1509, 'Concentrated Perfume Oil'),
  ('stock-nobc-45a93fdd', 'MMP-NOBC84F2E9-30ML', 30, 919, 'Eau de Parfum Spray'),
  ('stock-nobc-45a93fdd', 'MMP-NOBC84F2E9-50ML', 50, 1459, 'Eau de Parfum Spray'),
  ('stock-nobc-45a93fdd', 'MMP-NOBC84F2E9-100ML', 100, 2779, 'Eau de Parfum Spray'),
  ('stock-mh0339', 'MMP-MH0339-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0339', 'MMP-MH0339-12ML', 12, 799, 'Concentrated Perfume Oil'),
  ('stock-mh0339', 'MMP-MH0339-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0339', 'MMP-MH0339-50ML', 50, 790, 'Eau de Parfum Spray'),
  ('stock-mh0339', 'MMP-MH0339-100ML', 100, 1399, 'Eau de Parfum Spray'),
  ('stock-mh0340', 'MMP-MH0340-6ML', 6, 469, 'Concentrated Perfume Oil'),
  ('stock-mh0340', 'MMP-MH0340-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0340', 'MMP-MH0340-30ML', 30, 559, 'Eau de Parfum Spray'),
  ('stock-mh0340', 'MMP-MH0340-50ML', 50, 829, 'Eau de Parfum Spray'),
  ('stock-mh0340', 'MMP-MH0340-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0341', 'MMP-MH0341-6ML', 6, 499, 'Concentrated Perfume Oil'),
  ('stock-mh0341', 'MMP-MH0341-12ML', 12, 889, 'Concentrated Perfume Oil'),
  ('stock-mh0341', 'MMP-MH0341-30ML', 30, 599, 'Eau de Parfum Spray'),
  ('stock-mh0341', 'MMP-MH0341-50ML', 50, 849, 'Eau de Parfum Spray'),
  ('stock-mh0341', 'MMP-MH0341-100ML', 100, 1499, 'Eau de Parfum Spray'),
  ('stock-mh0342', 'MMP-MH0342-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0342', 'MMP-MH0342-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0342', 'MMP-MH0342-30ML', 30, 554, 'Eau de Parfum Spray'),
  ('stock-mh0342', 'MMP-MH0342-50ML', 50, 826, 'Eau de Parfum Spray'),
  ('stock-mh0342', 'MMP-MH0342-100ML', 100, 1365, 'Eau de Parfum Spray'),
  ('stock-mh0343', 'MMP-MH0343-6ML', 6, 449, 'Concentrated Perfume Oil'),
  ('stock-mh0343', 'MMP-MH0343-12ML', 12, 804, 'Concentrated Perfume Oil'),
  ('stock-mh0343', 'MMP-MH0343-30ML', 30, 554, 'Eau de Parfum Spray'),
  ('stock-mh0343', 'MMP-MH0343-50ML', 50, 826, 'Eau de Parfum Spray'),
  ('stock-mh0343', 'MMP-MH0343-100ML', 100, 1365, 'Eau de Parfum Spray'),
  ('stock-mh0344', 'MMP-MH0344-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0344', 'MMP-MH0344-12ML', 12, 809, 'Concentrated Perfume Oil'),
  ('stock-mh0344', 'MMP-MH0344-30ML', 30, 529, 'Eau de Parfum Spray'),
  ('stock-mh0344', 'MMP-MH0344-50ML', 50, 809, 'Eau de Parfum Spray'),
  ('stock-mh0344', 'MMP-MH0344-100ML', 100, 1429, 'Eau de Parfum Spray'),
  ('stock-mh0345', 'MMP-MH0345-6ML', 6, 489, 'Concentrated Perfume Oil'),
  ('stock-mh0345', 'MMP-MH0345-12ML', 12, 869, 'Concentrated Perfume Oil'),
  ('stock-mh0345', 'MMP-MH0345-30ML', 30, 559, 'Eau de Parfum Spray'),
  ('stock-mh0345', 'MMP-MH0345-50ML', 50, 859, 'Eau de Parfum Spray'),
  ('stock-mh0345', 'MMP-MH0345-100ML', 100, 1529, 'Eau de Parfum Spray'),
  ('stock-mh0346', 'MMP-MH0346-6ML', 6, 459, 'Concentrated Perfume Oil'),
  ('stock-mh0346', 'MMP-MH0346-12ML', 12, 796, 'Concentrated Perfume Oil'),
  ('stock-mh0346', 'MMP-MH0346-30ML', 30, 519, 'Eau de Parfum Spray'),
  ('stock-mh0346', 'MMP-MH0346-50ML', 50, 789, 'Eau de Parfum Spray'),
  ('stock-mh0346', 'MMP-MH0346-100ML', 100, 1399, 'Eau de Parfum Spray')
) as v(product_key, sku, size_ml, price_inr, label)
join public.products p on p.product_key = v.product_key
on conflict (sku) do update set
  label = coalesce(excluded.label, public.product_variants.label);

insert into public.inventory (variant_id, quantity, availability)
select pv.id, inv.quantity, inv.availability
from (values
  ('MMP-NOBCB5F9E7-6ML', null::integer, 'preorder'),
  ('MMP-NOBCB5F9E7-12ML', null::integer, 'preorder'),
  ('MMP-NOBCB5F9E7-30ML', null::integer, 'preorder'),
  ('MMP-NOBCB5F9E7-50ML', null::integer, 'preorder'),
  ('MMP-NOBCB5F9E7-100ML', null::integer, 'preorder'),
  ('MMP-NOBC7164ED-6ML', null::integer, 'preorder'),
  ('MMP-NOBC7164ED-12ML', null::integer, 'preorder'),
  ('MMP-NOBC7164ED-30ML', null::integer, 'preorder'),
  ('MMP-NOBC7164ED-50ML', null::integer, 'preorder'),
  ('MMP-NOBC7164ED-100ML', null::integer, 'preorder'),
  ('MMP-MH0188-6ML', null::integer, 'preorder'),
  ('MMP-MH0188-12ML', null::integer, 'preorder'),
  ('MMP-MH0188-30ML', null::integer, 'preorder'),
  ('MMP-MH0188-50ML', null::integer, 'preorder'),
  ('MMP-MH0188-100ML', null::integer, 'preorder'),
  ('MMP-MH0189-6ML', null::integer, 'preorder'),
  ('MMP-MH0189-12ML', null::integer, 'preorder'),
  ('MMP-MH0189-30ML', null::integer, 'preorder'),
  ('MMP-MH0189-50ML', null::integer, 'preorder'),
  ('MMP-MH0189-100ML', null::integer, 'preorder'),
  ('MMP-MH0190-6ML', null::integer, 'preorder'),
  ('MMP-MH0190-12ML', null::integer, 'preorder'),
  ('MMP-MH0190-30ML', null::integer, 'preorder'),
  ('MMP-MH0190-50ML', null::integer, 'preorder'),
  ('MMP-MH0190-100ML', null::integer, 'preorder'),
  ('MMP-MH0191-6ML', null::integer, 'preorder'),
  ('MMP-MH0191-12ML', null::integer, 'preorder'),
  ('MMP-MH0191-30ML', null::integer, 'preorder'),
  ('MMP-MH0191-50ML', null::integer, 'preorder'),
  ('MMP-MH0191-100ML', null::integer, 'preorder'),
  ('MMP-MH0192-6ML', null::integer, 'preorder'),
  ('MMP-MH0192-12ML', null::integer, 'preorder'),
  ('MMP-MH0192-30ML', null::integer, 'preorder'),
  ('MMP-MH0192-50ML', null::integer, 'preorder'),
  ('MMP-MH0192-100ML', null::integer, 'preorder'),
  ('MMP-MH0193-6ML', null::integer, 'preorder'),
  ('MMP-MH0193-12ML', null::integer, 'preorder'),
  ('MMP-MH0193-30ML', null::integer, 'preorder'),
  ('MMP-MH0193-50ML', null::integer, 'preorder'),
  ('MMP-MH0193-100ML', null::integer, 'preorder'),
  ('MMP-MH0194-6ML', null::integer, 'preorder'),
  ('MMP-MH0194-12ML', null::integer, 'preorder'),
  ('MMP-MH0194-30ML', null::integer, 'preorder'),
  ('MMP-MH0194-50ML', null::integer, 'preorder'),
  ('MMP-MH0194-100ML', null::integer, 'preorder'),
  ('MMP-MH0195-6ML', null::integer, 'preorder'),
  ('MMP-MH0195-12ML', null::integer, 'preorder'),
  ('MMP-MH0195-30ML', null::integer, 'preorder'),
  ('MMP-MH0195-50ML', null::integer, 'preorder'),
  ('MMP-MH0195-100ML', null::integer, 'preorder'),
  ('MMP-MH0196-6ML', null::integer, 'preorder'),
  ('MMP-MH0196-12ML', null::integer, 'preorder'),
  ('MMP-MH0196-30ML', null::integer, 'preorder'),
  ('MMP-MH0196-50ML', null::integer, 'preorder'),
  ('MMP-MH0196-100ML', null::integer, 'preorder'),
  ('MMP-MH0197-30ML', null::integer, 'preorder'),
  ('MMP-MH0198-6ML', null::integer, 'preorder'),
  ('MMP-MH0198-12ML', null::integer, 'preorder'),
  ('MMP-MH0198-30ML', null::integer, 'preorder'),
  ('MMP-MH0198-50ML', null::integer, 'preorder'),
  ('MMP-MH0198-100ML', null::integer, 'preorder'),
  ('MMP-MH0199-6ML', null::integer, 'preorder'),
  ('MMP-MH0199-12ML', null::integer, 'preorder'),
  ('MMP-MH0199-30ML', null::integer, 'preorder'),
  ('MMP-MH0199-50ML', null::integer, 'preorder'),
  ('MMP-MH0199-100ML', null::integer, 'preorder'),
  ('MMP-MH0200-6ML', null::integer, 'preorder'),
  ('MMP-MH0200-12ML', null::integer, 'preorder'),
  ('MMP-MH0200-30ML', null::integer, 'preorder'),
  ('MMP-MH0200-50ML', null::integer, 'preorder'),
  ('MMP-MH0200-100ML', null::integer, 'preorder'),
  ('MMP-MH0201-6ML', null::integer, 'preorder'),
  ('MMP-MH0201-12ML', null::integer, 'preorder'),
  ('MMP-MH0201-30ML', null::integer, 'preorder'),
  ('MMP-MH0201-50ML', null::integer, 'preorder'),
  ('MMP-MH0201-100ML', null::integer, 'preorder'),
  ('MMP-MH0202-6ML', null::integer, 'preorder'),
  ('MMP-MH0202-12ML', null::integer, 'preorder'),
  ('MMP-MH0202-30ML', null::integer, 'preorder'),
  ('MMP-MH0202-50ML', null::integer, 'preorder'),
  ('MMP-MH0202-100ML', null::integer, 'preorder'),
  ('MMP-MH0203-6ML', null::integer, 'preorder'),
  ('MMP-MH0203-12ML', null::integer, 'preorder'),
  ('MMP-MH0203-30ML', null::integer, 'preorder'),
  ('MMP-MH0203-50ML', null::integer, 'preorder'),
  ('MMP-MH0203-100ML', null::integer, 'preorder'),
  ('MMP-MH0204-6ML', null::integer, 'preorder'),
  ('MMP-MH0204-12ML', null::integer, 'preorder'),
  ('MMP-MH0204-30ML', null::integer, 'preorder'),
  ('MMP-MH0204-50ML', null::integer, 'preorder'),
  ('MMP-MH0204-100ML', null::integer, 'preorder'),
  ('MMP-MH0205-6ML', null::integer, 'preorder'),
  ('MMP-MH0205-12ML', null::integer, 'preorder'),
  ('MMP-MH0205-30ML', null::integer, 'preorder'),
  ('MMP-MH0205-50ML', null::integer, 'preorder'),
  ('MMP-MH0205-100ML', null::integer, 'preorder'),
  ('MMP-MH0206-6ML', null::integer, 'preorder'),
  ('MMP-MH0206-12ML', null::integer, 'preorder'),
  ('MMP-MH0206-30ML', null::integer, 'preorder'),
  ('MMP-MH0206-50ML', null::integer, 'preorder'),
  ('MMP-MH0206-100ML', null::integer, 'preorder'),
  ('MMP-MH0207-6ML', null::integer, 'preorder'),
  ('MMP-MH0207-12ML', null::integer, 'preorder'),
  ('MMP-MH0207-30ML', null::integer, 'preorder'),
  ('MMP-MH0207-50ML', null::integer, 'preorder'),
  ('MMP-MH0207-100ML', null::integer, 'preorder'),
  ('MMP-MH0208-6ML', null::integer, 'preorder'),
  ('MMP-MH0208-12ML', null::integer, 'preorder'),
  ('MMP-MH0208-30ML', null::integer, 'preorder'),
  ('MMP-MH0208-50ML', null::integer, 'preorder'),
  ('MMP-MH0208-100ML', null::integer, 'preorder'),
  ('MMP-MH0209-6ML', null::integer, 'preorder'),
  ('MMP-MH0209-12ML', null::integer, 'preorder'),
  ('MMP-MH0209-30ML', null::integer, 'preorder'),
  ('MMP-MH0209-50ML', null::integer, 'preorder'),
  ('MMP-MH0209-100ML', null::integer, 'preorder'),
  ('MMP-MH0210-6ML', null::integer, 'preorder'),
  ('MMP-MH0210-12ML', null::integer, 'preorder'),
  ('MMP-MH0210-30ML', null::integer, 'preorder'),
  ('MMP-MH0210-50ML', null::integer, 'preorder'),
  ('MMP-MH0210-100ML', null::integer, 'preorder'),
  ('MMP-MH0211-6ML', null::integer, 'preorder'),
  ('MMP-MH0211-12ML', null::integer, 'preorder'),
  ('MMP-MH0211-30ML', null::integer, 'preorder'),
  ('MMP-MH0211-50ML', null::integer, 'preorder'),
  ('MMP-MH0211-100ML', null::integer, 'preorder'),
  ('MMP-MH0212-6ML', null::integer, 'preorder'),
  ('MMP-MH0212-12ML', null::integer, 'preorder'),
  ('MMP-MH0212-30ML', null::integer, 'preorder'),
  ('MMP-MH0212-50ML', null::integer, 'preorder'),
  ('MMP-MH0212-100ML', null::integer, 'preorder'),
  ('MMP-MH0215-6ML', null::integer, 'preorder'),
  ('MMP-MH0215-12ML', null::integer, 'preorder'),
  ('MMP-MH0215-30ML', null::integer, 'preorder'),
  ('MMP-MH0215-50ML', null::integer, 'preorder'),
  ('MMP-MH0215-100ML', null::integer, 'preorder'),
  ('MMP-NOBCD33CB5-6ML', null::integer, 'preorder'),
  ('MMP-NOBCD33CB5-12ML', null::integer, 'preorder'),
  ('MMP-NOBCD33CB5-30ML', null::integer, 'preorder'),
  ('MMP-NOBCD33CB5-50ML', null::integer, 'preorder'),
  ('MMP-NOBCD33CB5-100ML', null::integer, 'preorder'),
  ('MMP-MH0216-6ML', null::integer, 'preorder'),
  ('MMP-MH0216-12ML', null::integer, 'preorder'),
  ('MMP-MH0216-30ML', null::integer, 'preorder'),
  ('MMP-MH0216-50ML', null::integer, 'preorder'),
  ('MMP-MH0216-100ML', null::integer, 'preorder'),
  ('MMP-MH0217-6ML', null::integer, 'preorder'),
  ('MMP-MH0217-12ML', null::integer, 'preorder'),
  ('MMP-MH0217-30ML', null::integer, 'preorder'),
  ('MMP-MH0217-50ML', null::integer, 'preorder'),
  ('MMP-MH0217-100ML', null::integer, 'preorder'),
  ('MMP-MH0218-6ML', null::integer, 'preorder'),
  ('MMP-MH0218-12ML', null::integer, 'preorder'),
  ('MMP-MH0218-30ML', null::integer, 'preorder'),
  ('MMP-MH0218-50ML', null::integer, 'preorder'),
  ('MMP-MH0218-100ML', null::integer, 'preorder'),
  ('MMP-MH0219-6ML', null::integer, 'preorder'),
  ('MMP-MH0219-12ML', null::integer, 'preorder'),
  ('MMP-MH0219-30ML', null::integer, 'preorder'),
  ('MMP-MH0219-50ML', null::integer, 'preorder'),
  ('MMP-MH0219-100ML', null::integer, 'preorder'),
  ('MMP-MH0220-6ML', null::integer, 'preorder'),
  ('MMP-MH0220-12ML', null::integer, 'preorder'),
  ('MMP-MH0220-30ML', null::integer, 'preorder'),
  ('MMP-MH0220-50ML', null::integer, 'preorder'),
  ('MMP-MH0220-100ML', null::integer, 'preorder'),
  ('MMP-NOBC192FC1-6ML', null::integer, 'preorder'),
  ('MMP-NOBC192FC1-12ML', null::integer, 'preorder'),
  ('MMP-NOBC192FC1-30ML', null::integer, 'preorder'),
  ('MMP-NOBC192FC1-50ML', null::integer, 'preorder'),
  ('MMP-NOBC192FC1-100ML', null::integer, 'preorder'),
  ('MMP-MH0221-6ML', null::integer, 'preorder'),
  ('MMP-MH0221-12ML', null::integer, 'preorder'),
  ('MMP-MH0221-30ML', null::integer, 'preorder'),
  ('MMP-MH0221-50ML', null::integer, 'preorder'),
  ('MMP-MH0221-100ML', null::integer, 'preorder'),
  ('MMP-MH0213-6ML', null::integer, 'preorder'),
  ('MMP-MH0213-12ML', null::integer, 'preorder'),
  ('MMP-MH0213-30ML', null::integer, 'preorder'),
  ('MMP-MH0213-50ML', null::integer, 'preorder'),
  ('MMP-MH0213-100ML', null::integer, 'preorder'),
  ('MMP-MH0214-6ML', null::integer, 'preorder'),
  ('MMP-MH0214-12ML', null::integer, 'preorder'),
  ('MMP-MH0214-30ML', null::integer, 'preorder'),
  ('MMP-MH0214-50ML', null::integer, 'preorder'),
  ('MMP-MH0214-100ML', null::integer, 'preorder'),
  ('MMP-MH0222-6ML', null::integer, 'preorder'),
  ('MMP-MH0222-12ML', null::integer, 'preorder'),
  ('MMP-MH0222-30ML', null::integer, 'preorder'),
  ('MMP-MH0222-50ML', null::integer, 'preorder'),
  ('MMP-MH0222-100ML', null::integer, 'preorder'),
  ('MMP-MH0223-6ML', null::integer, 'preorder'),
  ('MMP-MH0223-12ML', null::integer, 'preorder'),
  ('MMP-MH0223-30ML', null::integer, 'preorder'),
  ('MMP-MH0223-50ML', null::integer, 'preorder'),
  ('MMP-MH0223-100ML', null::integer, 'preorder'),
  ('MMP-MH0224-6ML', null::integer, 'preorder'),
  ('MMP-MH0224-12ML', null::integer, 'preorder'),
  ('MMP-MH0224-30ML', null::integer, 'preorder'),
  ('MMP-MH0224-50ML', null::integer, 'preorder'),
  ('MMP-MH0224-100ML', null::integer, 'preorder'),
  ('MMP-MH0225-6ML', null::integer, 'preorder'),
  ('MMP-MH0225-12ML', null::integer, 'preorder'),
  ('MMP-MH0225-30ML', null::integer, 'preorder'),
  ('MMP-MH0225-50ML', null::integer, 'preorder'),
  ('MMP-MH0225-100ML', null::integer, 'preorder'),
  ('MMP-MH0226-6ML', null::integer, 'preorder'),
  ('MMP-MH0226-12ML', null::integer, 'preorder'),
  ('MMP-MH0226-30ML', null::integer, 'preorder'),
  ('MMP-MH0226-50ML', null::integer, 'preorder'),
  ('MMP-MH0226-100ML', null::integer, 'preorder'),
  ('MMP-MH0227-6ML', null::integer, 'preorder'),
  ('MMP-MH0227-12ML', null::integer, 'preorder'),
  ('MMP-MH0227-30ML', null::integer, 'preorder'),
  ('MMP-MH0227-50ML', null::integer, 'preorder'),
  ('MMP-MH0227-100ML', null::integer, 'preorder'),
  ('MMP-MH0228-6ML', null::integer, 'preorder'),
  ('MMP-MH0228-12ML', null::integer, 'preorder'),
  ('MMP-MH0228-30ML', null::integer, 'preorder'),
  ('MMP-MH0228-50ML', null::integer, 'preorder'),
  ('MMP-MH0228-100ML', null::integer, 'preorder'),
  ('MMP-MH0229-6ML', null::integer, 'preorder'),
  ('MMP-MH0229-12ML', null::integer, 'preorder'),
  ('MMP-MH0229-30ML', null::integer, 'preorder'),
  ('MMP-MH0229-50ML', null::integer, 'preorder'),
  ('MMP-MH0229-100ML', null::integer, 'preorder'),
  ('MMP-MH0230-6ML', null::integer, 'preorder'),
  ('MMP-MH0230-12ML', null::integer, 'preorder'),
  ('MMP-MH0230-30ML', null::integer, 'preorder'),
  ('MMP-MH0230-50ML', null::integer, 'preorder'),
  ('MMP-MH0230-100ML', null::integer, 'preorder'),
  ('MMP-MH0231-6ML', null::integer, 'preorder'),
  ('MMP-MH0231-12ML', null::integer, 'preorder'),
  ('MMP-MH0231-30ML', null::integer, 'preorder'),
  ('MMP-MH0231-50ML', null::integer, 'preorder'),
  ('MMP-MH0231-100ML', null::integer, 'preorder'),
  ('MMP-MH0232-6ML', null::integer, 'preorder'),
  ('MMP-MH0232-12ML', null::integer, 'preorder'),
  ('MMP-MH0232-30ML', null::integer, 'preorder'),
  ('MMP-MH0232-50ML', null::integer, 'preorder'),
  ('MMP-MH0232-100ML', null::integer, 'preorder'),
  ('MMP-MH0233-6ML', null::integer, 'preorder'),
  ('MMP-MH0233-12ML', null::integer, 'preorder'),
  ('MMP-MH0233-30ML', null::integer, 'preorder'),
  ('MMP-MH0233-50ML', null::integer, 'preorder'),
  ('MMP-MH0233-100ML', null::integer, 'preorder'),
  ('MMP-MH0234-6ML', null::integer, 'preorder'),
  ('MMP-MH0234-12ML', null::integer, 'preorder'),
  ('MMP-MH0234-30ML', null::integer, 'preorder'),
  ('MMP-MH0234-50ML', null::integer, 'preorder'),
  ('MMP-MH0234-100ML', null::integer, 'preorder'),
  ('MMP-MH0235-6ML', null::integer, 'preorder'),
  ('MMP-MH0235-12ML', null::integer, 'preorder'),
  ('MMP-MH0235-30ML', null::integer, 'preorder'),
  ('MMP-MH0235-50ML', null::integer, 'preorder'),
  ('MMP-MH0235-100ML', null::integer, 'preorder'),
  ('MMP-MH0236-6ML', null::integer, 'preorder'),
  ('MMP-MH0236-12ML', null::integer, 'preorder'),
  ('MMP-MH0236-30ML', null::integer, 'preorder'),
  ('MMP-MH0236-50ML', null::integer, 'preorder'),
  ('MMP-MH0236-100ML', null::integer, 'preorder'),
  ('MMP-MH0237-6ML', null::integer, 'preorder'),
  ('MMP-MH0237-12ML', null::integer, 'preorder'),
  ('MMP-MH0237-30ML', null::integer, 'preorder'),
  ('MMP-MH0237-50ML', null::integer, 'preorder'),
  ('MMP-MH0237-100ML', null::integer, 'preorder'),
  ('MMP-MH0238-6ML', null::integer, 'preorder'),
  ('MMP-MH0238-12ML', null::integer, 'preorder'),
  ('MMP-MH0238-30ML', null::integer, 'preorder'),
  ('MMP-MH0238-50ML', null::integer, 'preorder'),
  ('MMP-MH0238-100ML', null::integer, 'preorder'),
  ('MMP-MH0239-6ML', null::integer, 'preorder'),
  ('MMP-MH0239-12ML', null::integer, 'preorder'),
  ('MMP-MH0239-30ML', null::integer, 'preorder'),
  ('MMP-MH0239-50ML', null::integer, 'preorder'),
  ('MMP-MH0239-100ML', null::integer, 'preorder'),
  ('MMP-MH0240-6ML', null::integer, 'preorder'),
  ('MMP-MH0240-12ML', null::integer, 'preorder'),
  ('MMP-MH0240-30ML', null::integer, 'preorder'),
  ('MMP-MH0240-50ML', null::integer, 'preorder'),
  ('MMP-MH0240-100ML', null::integer, 'preorder'),
  ('MMP-MH0241-6ML', null::integer, 'preorder'),
  ('MMP-MH0241-12ML', null::integer, 'preorder'),
  ('MMP-MH0241-30ML', null::integer, 'preorder'),
  ('MMP-MH0241-50ML', null::integer, 'preorder'),
  ('MMP-MH0241-100ML', null::integer, 'preorder'),
  ('MMP-MH0242-6ML', null::integer, 'preorder'),
  ('MMP-MH0242-12ML', null::integer, 'preorder'),
  ('MMP-MH0242-30ML', null::integer, 'preorder'),
  ('MMP-MH0242-50ML', null::integer, 'preorder'),
  ('MMP-MH0242-100ML', null::integer, 'preorder'),
  ('MMP-MH0243-6ML', null::integer, 'preorder'),
  ('MMP-MH0243-12ML', null::integer, 'preorder'),
  ('MMP-MH0243-30ML', null::integer, 'preorder'),
  ('MMP-MH0243-50ML', null::integer, 'preorder'),
  ('MMP-MH0243-100ML', null::integer, 'preorder'),
  ('MMP-NOBCE09273-6ML', null::integer, 'preorder'),
  ('MMP-NOBCE09273-12ML', null::integer, 'preorder'),
  ('MMP-NOBCE09273-30ML', null::integer, 'preorder'),
  ('MMP-NOBCE09273-50ML', null::integer, 'preorder'),
  ('MMP-NOBCE09273-100ML', null::integer, 'preorder'),
  ('MMP-MH0244-6ML', null::integer, 'preorder'),
  ('MMP-MH0244-12ML', null::integer, 'preorder'),
  ('MMP-MH0244-30ML', null::integer, 'preorder'),
  ('MMP-MH0244-50ML', null::integer, 'preorder'),
  ('MMP-MH0244-100ML', null::integer, 'preorder'),
  ('MMP-MH0245-6ML', null::integer, 'preorder'),
  ('MMP-MH0245-12ML', null::integer, 'preorder'),
  ('MMP-MH0245-30ML', null::integer, 'preorder'),
  ('MMP-MH0245-50ML', null::integer, 'preorder'),
  ('MMP-MH0245-100ML', null::integer, 'preorder'),
  ('MMP-MH0246-6ML', null::integer, 'preorder'),
  ('MMP-MH0246-12ML', null::integer, 'preorder'),
  ('MMP-MH0246-30ML', null::integer, 'preorder'),
  ('MMP-MH0246-50ML', null::integer, 'preorder'),
  ('MMP-MH0246-100ML', null::integer, 'preorder'),
  ('MMP-MH0247-6ML', null::integer, 'preorder'),
  ('MMP-MH0247-12ML', null::integer, 'preorder'),
  ('MMP-MH0247-30ML', null::integer, 'preorder'),
  ('MMP-MH0247-50ML', null::integer, 'preorder'),
  ('MMP-MH0247-100ML', null::integer, 'preorder'),
  ('MMP-MH0248-6ML', null::integer, 'preorder'),
  ('MMP-MH0248-12ML', null::integer, 'preorder'),
  ('MMP-MH0248-30ML', null::integer, 'preorder'),
  ('MMP-MH0248-50ML', null::integer, 'preorder'),
  ('MMP-MH0248-100ML', null::integer, 'preorder'),
  ('MMP-NOBC9DB480-6ML', null::integer, 'preorder'),
  ('MMP-NOBC9DB480-12ML', null::integer, 'preorder'),
  ('MMP-NOBC9DB480-30ML', null::integer, 'preorder'),
  ('MMP-NOBC9DB480-50ML', null::integer, 'preorder'),
  ('MMP-NOBC9DB480-100ML', null::integer, 'preorder'),
  ('MMP-MH0249-6ML', null::integer, 'preorder'),
  ('MMP-MH0249-12ML', null::integer, 'preorder'),
  ('MMP-MH0249-30ML', null::integer, 'preorder'),
  ('MMP-MH0249-50ML', null::integer, 'preorder'),
  ('MMP-MH0249-100ML', null::integer, 'preorder'),
  ('MMP-MH0250-6ML', null::integer, 'preorder'),
  ('MMP-MH0250-12ML', null::integer, 'preorder'),
  ('MMP-MH0250-30ML', null::integer, 'preorder'),
  ('MMP-MH0250-50ML', null::integer, 'preorder'),
  ('MMP-MH0250-100ML', null::integer, 'preorder'),
  ('MMP-NOBCA61B13-6ML', null::integer, 'preorder'),
  ('MMP-NOBCA61B13-12ML', null::integer, 'preorder'),
  ('MMP-NOBCA61B13-30ML', null::integer, 'preorder'),
  ('MMP-NOBCA61B13-50ML', null::integer, 'preorder'),
  ('MMP-NOBCA61B13-100ML', null::integer, 'preorder'),
  ('MMP-MH0252-6ML', null::integer, 'preorder'),
  ('MMP-MH0252-12ML', null::integer, 'preorder'),
  ('MMP-MH0252-30ML', null::integer, 'preorder'),
  ('MMP-MH0252-50ML', null::integer, 'preorder'),
  ('MMP-MH0252-100ML', null::integer, 'preorder'),
  ('MMP-MH0251-6ML', null::integer, 'preorder'),
  ('MMP-MH0251-12ML', null::integer, 'preorder'),
  ('MMP-MH0251-30ML', null::integer, 'preorder'),
  ('MMP-MH0251-50ML', null::integer, 'preorder'),
  ('MMP-MH0251-100ML', null::integer, 'preorder'),
  ('MMP-MH0253-6ML', null::integer, 'preorder'),
  ('MMP-MH0253-12ML', null::integer, 'preorder'),
  ('MMP-MH0253-30ML', null::integer, 'preorder'),
  ('MMP-MH0253-50ML', null::integer, 'preorder'),
  ('MMP-MH0253-100ML', null::integer, 'preorder'),
  ('MMP-MH0254-6ML', null::integer, 'preorder'),
  ('MMP-MH0254-12ML', null::integer, 'preorder'),
  ('MMP-MH0254-30ML', null::integer, 'preorder'),
  ('MMP-MH0254-50ML', null::integer, 'preorder'),
  ('MMP-MH0254-100ML', null::integer, 'preorder'),
  ('MMP-MH0255-6ML', null::integer, 'preorder'),
  ('MMP-MH0255-12ML', null::integer, 'preorder'),
  ('MMP-MH0255-30ML', null::integer, 'preorder'),
  ('MMP-MH0255-50ML', null::integer, 'preorder'),
  ('MMP-MH0255-100ML', null::integer, 'preorder'),
  ('MMP-MH0256-6ML', null::integer, 'preorder'),
  ('MMP-MH0256-12ML', null::integer, 'preorder'),
  ('MMP-MH0256-30ML', null::integer, 'preorder'),
  ('MMP-MH0256-50ML', null::integer, 'preorder'),
  ('MMP-MH0256-100ML', null::integer, 'preorder'),
  ('MMP-MH0257-6ML', null::integer, 'preorder'),
  ('MMP-MH0257-12ML', null::integer, 'preorder'),
  ('MMP-MH0257-30ML', null::integer, 'preorder'),
  ('MMP-MH0257-50ML', null::integer, 'preorder'),
  ('MMP-MH0257-100ML', null::integer, 'preorder'),
  ('MMP-MH0258-6ML', null::integer, 'preorder'),
  ('MMP-MH0258-12ML', null::integer, 'preorder'),
  ('MMP-MH0258-30ML', null::integer, 'preorder'),
  ('MMP-MH0258-50ML', null::integer, 'preorder'),
  ('MMP-MH0258-100ML', null::integer, 'preorder'),
  ('MMP-MH0259-6ML', null::integer, 'preorder'),
  ('MMP-MH0259-12ML', null::integer, 'preorder'),
  ('MMP-MH0259-30ML', null::integer, 'preorder'),
  ('MMP-MH0259-50ML', null::integer, 'preorder'),
  ('MMP-MH0259-100ML', null::integer, 'preorder'),
  ('MMP-MH0260-6ML', null::integer, 'preorder'),
  ('MMP-MH0260-12ML', null::integer, 'preorder'),
  ('MMP-MH0260-30ML', null::integer, 'preorder'),
  ('MMP-MH0260-50ML', null::integer, 'preorder'),
  ('MMP-MH0260-100ML', null::integer, 'preorder'),
  ('MMP-NOBCBE5CC3-6ML', null::integer, 'preorder'),
  ('MMP-NOBCBE5CC3-12ML', null::integer, 'preorder'),
  ('MMP-NOBCBE5CC3-30ML', null::integer, 'preorder'),
  ('MMP-NOBCBE5CC3-50ML', null::integer, 'preorder'),
  ('MMP-NOBCBE5CC3-100ML', null::integer, 'preorder'),
  ('MMP-NOBC087624-6ML', null::integer, 'preorder'),
  ('MMP-NOBC087624-12ML', null::integer, 'preorder'),
  ('MMP-NOBC087624-30ML', null::integer, 'preorder'),
  ('MMP-NOBC087624-50ML', null::integer, 'preorder'),
  ('MMP-NOBC087624-100ML', null::integer, 'preorder'),
  ('MMP-MH0261-6ML', null::integer, 'preorder'),
  ('MMP-MH0261-12ML', null::integer, 'preorder'),
  ('MMP-MH0261-30ML', null::integer, 'preorder'),
  ('MMP-MH0261-50ML', null::integer, 'preorder'),
  ('MMP-MH0261-100ML', null::integer, 'preorder'),
  ('MMP-MH0262-6ML', null::integer, 'preorder'),
  ('MMP-MH0262-12ML', null::integer, 'preorder'),
  ('MMP-MH0262-30ML', null::integer, 'preorder'),
  ('MMP-MH0262-50ML', null::integer, 'preorder'),
  ('MMP-MH0262-100ML', null::integer, 'preorder'),
  ('MMP-MH0263-6ML', null::integer, 'preorder'),
  ('MMP-MH0263-12ML', null::integer, 'preorder'),
  ('MMP-MH0263-30ML', null::integer, 'preorder'),
  ('MMP-MH0263-50ML', null::integer, 'preorder'),
  ('MMP-MH0263-100ML', null::integer, 'preorder'),
  ('MMP-MH0264-6ML', null::integer, 'preorder'),
  ('MMP-MH0264-12ML', null::integer, 'preorder'),
  ('MMP-MH0264-30ML', null::integer, 'preorder'),
  ('MMP-MH0264-50ML', null::integer, 'preorder'),
  ('MMP-MH0264-100ML', null::integer, 'preorder'),
  ('MMP-MH0265-6ML', null::integer, 'preorder'),
  ('MMP-MH0265-12ML', null::integer, 'preorder'),
  ('MMP-MH0265-30ML', null::integer, 'preorder'),
  ('MMP-MH0265-50ML', null::integer, 'preorder'),
  ('MMP-MH0265-100ML', null::integer, 'preorder'),
  ('MMP-MH0266-6ML', null::integer, 'preorder'),
  ('MMP-MH0266-12ML', null::integer, 'preorder'),
  ('MMP-MH0266-30ML', null::integer, 'preorder'),
  ('MMP-MH0266-50ML', null::integer, 'preorder'),
  ('MMP-MH0266-100ML', null::integer, 'preorder'),
  ('MMP-MH0267-6ML', null::integer, 'preorder'),
  ('MMP-MH0267-12ML', null::integer, 'preorder'),
  ('MMP-MH0267-30ML', null::integer, 'preorder'),
  ('MMP-MH0267-50ML', null::integer, 'preorder'),
  ('MMP-MH0267-100ML', null::integer, 'preorder'),
  ('MMP-MH0268-6ML', null::integer, 'preorder'),
  ('MMP-MH0268-12ML', null::integer, 'preorder'),
  ('MMP-MH0268-30ML', null::integer, 'preorder'),
  ('MMP-MH0268-50ML', null::integer, 'preorder'),
  ('MMP-MH0268-100ML', null::integer, 'preorder'),
  ('MMP-MH0269-6ML', null::integer, 'preorder'),
  ('MMP-MH0269-12ML', null::integer, 'preorder'),
  ('MMP-MH0269-30ML', null::integer, 'preorder'),
  ('MMP-MH0269-50ML', null::integer, 'preorder'),
  ('MMP-MH0269-100ML', null::integer, 'preorder'),
  ('MMP-MH0270-6ML', null::integer, 'preorder'),
  ('MMP-MH0270-12ML', null::integer, 'preorder'),
  ('MMP-MH0270-30ML', null::integer, 'preorder'),
  ('MMP-MH0270-50ML', null::integer, 'preorder'),
  ('MMP-MH0270-100ML', null::integer, 'preorder'),
  ('MMP-MH0271-6ML', null::integer, 'preorder'),
  ('MMP-MH0271-12ML', null::integer, 'preorder'),
  ('MMP-MH0271-30ML', null::integer, 'preorder'),
  ('MMP-MH0271-50ML', null::integer, 'preorder'),
  ('MMP-MH0271-100ML', null::integer, 'preorder'),
  ('MMP-MH0272-6ML', null::integer, 'preorder'),
  ('MMP-MH0272-12ML', null::integer, 'preorder'),
  ('MMP-MH0272-30ML', null::integer, 'preorder'),
  ('MMP-MH0272-50ML', null::integer, 'preorder'),
  ('MMP-MH0272-100ML', null::integer, 'preorder'),
  ('MMP-MH0273-6ML', null::integer, 'preorder'),
  ('MMP-MH0273-12ML', null::integer, 'preorder'),
  ('MMP-MH0273-30ML', null::integer, 'preorder'),
  ('MMP-MH0273-50ML', null::integer, 'preorder'),
  ('MMP-MH0273-100ML', null::integer, 'preorder'),
  ('MMP-MH0274-6ML', null::integer, 'preorder'),
  ('MMP-MH0274-12ML', null::integer, 'preorder'),
  ('MMP-MH0274-30ML', null::integer, 'preorder'),
  ('MMP-MH0274-50ML', null::integer, 'preorder'),
  ('MMP-MH0274-100ML', null::integer, 'preorder'),
  ('MMP-NOBCF4CD40-6ML', null::integer, 'preorder'),
  ('MMP-NOBCF4CD40-12ML', null::integer, 'preorder'),
  ('MMP-NOBCF4CD40-30ML', null::integer, 'preorder'),
  ('MMP-NOBCF4CD40-50ML', null::integer, 'preorder'),
  ('MMP-NOBCF4CD40-100ML', null::integer, 'preorder'),
  ('MMP-MH0275-6ML', null::integer, 'preorder'),
  ('MMP-MH0275-12ML', null::integer, 'preorder'),
  ('MMP-MH0275-30ML', null::integer, 'preorder'),
  ('MMP-MH0275-50ML', null::integer, 'preorder'),
  ('MMP-MH0275-100ML', null::integer, 'preorder'),
  ('MMP-MH0276-6ML', null::integer, 'preorder'),
  ('MMP-MH0276-12ML', null::integer, 'preorder'),
  ('MMP-MH0276-30ML', null::integer, 'preorder'),
  ('MMP-MH0276-50ML', null::integer, 'preorder'),
  ('MMP-MH0276-100ML', null::integer, 'preorder'),
  ('MMP-MH0277-6ML', null::integer, 'preorder'),
  ('MMP-MH0277-12ML', null::integer, 'preorder'),
  ('MMP-MH0277-30ML', null::integer, 'preorder'),
  ('MMP-MH0277-50ML', null::integer, 'preorder'),
  ('MMP-MH0277-100ML', null::integer, 'preorder'),
  ('MMP-MH0278-6ML', null::integer, 'preorder'),
  ('MMP-MH0278-12ML', null::integer, 'preorder'),
  ('MMP-MH0278-30ML', null::integer, 'preorder'),
  ('MMP-MH0278-50ML', null::integer, 'preorder'),
  ('MMP-MH0278-100ML', null::integer, 'preorder'),
  ('MMP-MH0279-6ML', null::integer, 'preorder'),
  ('MMP-MH0279-12ML', null::integer, 'preorder'),
  ('MMP-MH0279-30ML', null::integer, 'preorder'),
  ('MMP-MH0279-50ML', null::integer, 'preorder'),
  ('MMP-MH0279-100ML', null::integer, 'preorder'),
  ('MMP-MH0280-6ML', null::integer, 'preorder'),
  ('MMP-MH0280-12ML', null::integer, 'preorder'),
  ('MMP-MH0280-30ML', null::integer, 'preorder'),
  ('MMP-MH0280-50ML', null::integer, 'preorder'),
  ('MMP-MH0280-100ML', null::integer, 'preorder'),
  ('MMP-MH0281-6ML', null::integer, 'preorder'),
  ('MMP-MH0281-12ML', null::integer, 'preorder'),
  ('MMP-MH0281-30ML', null::integer, 'preorder'),
  ('MMP-MH0281-50ML', null::integer, 'preorder'),
  ('MMP-MH0281-100ML', null::integer, 'preorder'),
  ('MMP-NOBCFB3A88-6ML', null::integer, 'preorder'),
  ('MMP-NOBCFB3A88-12ML', null::integer, 'preorder'),
  ('MMP-NOBCFB3A88-30ML', null::integer, 'preorder'),
  ('MMP-NOBCFB3A88-50ML', null::integer, 'preorder'),
  ('MMP-NOBCFB3A88-100ML', null::integer, 'preorder'),
  ('MMP-MH0282-6ML', null::integer, 'preorder'),
  ('MMP-MH0282-12ML', null::integer, 'preorder'),
  ('MMP-MH0282-30ML', null::integer, 'preorder'),
  ('MMP-MH0282-50ML', null::integer, 'preorder'),
  ('MMP-MH0282-100ML', null::integer, 'preorder'),
  ('MMP-MH0283-6ML', null::integer, 'preorder'),
  ('MMP-MH0283-12ML', null::integer, 'preorder'),
  ('MMP-MH0283-30ML', null::integer, 'preorder'),
  ('MMP-MH0283-50ML', null::integer, 'preorder'),
  ('MMP-MH0283-100ML', null::integer, 'preorder'),
  ('MMP-MH0284-6ML', null::integer, 'preorder'),
  ('MMP-MH0284-12ML', null::integer, 'preorder'),
  ('MMP-MH0284-30ML', null::integer, 'preorder'),
  ('MMP-MH0284-50ML', null::integer, 'preorder'),
  ('MMP-MH0284-100ML', null::integer, 'preorder'),
  ('MMP-MH0285-6ML', null::integer, 'preorder'),
  ('MMP-MH0285-12ML', null::integer, 'preorder'),
  ('MMP-MH0285-30ML', null::integer, 'preorder'),
  ('MMP-MH0285-50ML', null::integer, 'preorder'),
  ('MMP-MH0285-100ML', null::integer, 'preorder'),
  ('MMP-MH0286-6ML', null::integer, 'preorder'),
  ('MMP-MH0286-12ML', null::integer, 'preorder'),
  ('MMP-MH0286-30ML', null::integer, 'preorder'),
  ('MMP-MH0286-50ML', null::integer, 'preorder'),
  ('MMP-MH0286-100ML', null::integer, 'preorder'),
  ('MMP-MH0287-6ML', null::integer, 'preorder'),
  ('MMP-MH0287-12ML', null::integer, 'preorder'),
  ('MMP-MH0287-30ML', null::integer, 'preorder'),
  ('MMP-MH0287-50ML', null::integer, 'preorder'),
  ('MMP-MH0287-100ML', null::integer, 'preorder'),
  ('MMP-MH0288-6ML', null::integer, 'preorder'),
  ('MMP-MH0288-12ML', null::integer, 'preorder'),
  ('MMP-MH0288-30ML', null::integer, 'preorder'),
  ('MMP-MH0288-50ML', null::integer, 'preorder'),
  ('MMP-MH0288-100ML', null::integer, 'preorder'),
  ('MMP-MH0289-6ML', null::integer, 'preorder'),
  ('MMP-MH0289-12ML', null::integer, 'preorder'),
  ('MMP-MH0289-30ML', null::integer, 'preorder'),
  ('MMP-MH0289-50ML', null::integer, 'preorder'),
  ('MMP-MH0289-100ML', null::integer, 'preorder'),
  ('MMP-MH0290-6ML', null::integer, 'preorder'),
  ('MMP-MH0290-12ML', null::integer, 'preorder'),
  ('MMP-MH0290-30ML', null::integer, 'preorder'),
  ('MMP-MH0290-50ML', null::integer, 'preorder'),
  ('MMP-MH0290-100ML', null::integer, 'preorder'),
  ('MMP-MH0291-6ML', null::integer, 'preorder'),
  ('MMP-MH0291-12ML', null::integer, 'preorder'),
  ('MMP-MH0291-30ML', null::integer, 'preorder'),
  ('MMP-MH0291-50ML', null::integer, 'preorder'),
  ('MMP-MH0291-100ML', null::integer, 'preorder'),
  ('MMP-MH0292-6ML', null::integer, 'preorder'),
  ('MMP-MH0292-12ML', null::integer, 'preorder'),
  ('MMP-MH0292-30ML', null::integer, 'preorder'),
  ('MMP-MH0292-50ML', null::integer, 'preorder'),
  ('MMP-MH0292-100ML', null::integer, 'preorder'),
  ('MMP-NOBCA857F2-6ML', null::integer, 'preorder'),
  ('MMP-NOBCA857F2-12ML', null::integer, 'preorder'),
  ('MMP-NOBCA857F2-30ML', null::integer, 'preorder'),
  ('MMP-NOBCA857F2-50ML', null::integer, 'preorder'),
  ('MMP-NOBCA857F2-100ML', null::integer, 'preorder'),
  ('MMP-NOBCE57641-6ML', null::integer, 'preorder'),
  ('MMP-NOBCE57641-12ML', null::integer, 'preorder'),
  ('MMP-NOBCE57641-30ML', null::integer, 'preorder'),
  ('MMP-NOBCE57641-50ML', null::integer, 'preorder'),
  ('MMP-NOBCE57641-100ML', null::integer, 'preorder'),
  ('MMP-MH0293-6ML', null::integer, 'preorder'),
  ('MMP-MH0293-12ML', null::integer, 'preorder'),
  ('MMP-MH0293-30ML', null::integer, 'preorder'),
  ('MMP-MH0293-50ML', null::integer, 'preorder'),
  ('MMP-MH0293-100ML', null::integer, 'preorder'),
  ('MMP-MH0294-6ML', null::integer, 'preorder'),
  ('MMP-MH0294-12ML', null::integer, 'preorder'),
  ('MMP-MH0294-30ML', null::integer, 'preorder'),
  ('MMP-MH0294-50ML', null::integer, 'preorder'),
  ('MMP-MH0294-100ML', null::integer, 'preorder'),
  ('MMP-MH0295-6ML', null::integer, 'preorder'),
  ('MMP-MH0295-12ML', null::integer, 'preorder'),
  ('MMP-MH0295-30ML', null::integer, 'preorder'),
  ('MMP-MH0295-50ML', null::integer, 'preorder'),
  ('MMP-MH0295-100ML', null::integer, 'preorder'),
  ('MMP-MH0296-6ML', null::integer, 'preorder'),
  ('MMP-MH0296-12ML', null::integer, 'preorder'),
  ('MMP-MH0296-30ML', null::integer, 'preorder'),
  ('MMP-MH0296-50ML', null::integer, 'preorder'),
  ('MMP-MH0296-100ML', null::integer, 'preorder'),
  ('MMP-NOBC1F5D95-6ML', null::integer, 'preorder'),
  ('MMP-NOBC1F5D95-12ML', null::integer, 'preorder'),
  ('MMP-NOBC1F5D95-30ML', null::integer, 'preorder'),
  ('MMP-NOBC1F5D95-50ML', null::integer, 'preorder'),
  ('MMP-NOBC1F5D95-100ML', null::integer, 'preorder'),
  ('MMP-MH0298-6ML', null::integer, 'preorder'),
  ('MMP-MH0298-12ML', null::integer, 'preorder'),
  ('MMP-MH0298-30ML', null::integer, 'preorder'),
  ('MMP-MH0298-50ML', null::integer, 'preorder'),
  ('MMP-MH0298-100ML', null::integer, 'preorder'),
  ('MMP-MH0299-6ML', null::integer, 'preorder'),
  ('MMP-MH0299-12ML', null::integer, 'preorder'),
  ('MMP-MH0299-30ML', null::integer, 'preorder'),
  ('MMP-MH0299-50ML', null::integer, 'preorder'),
  ('MMP-MH0299-100ML', null::integer, 'preorder'),
  ('MMP-MH0300-6ML', null::integer, 'preorder'),
  ('MMP-MH0300-12ML', null::integer, 'preorder'),
  ('MMP-MH0300-30ML', null::integer, 'preorder'),
  ('MMP-MH0300-50ML', null::integer, 'preorder'),
  ('MMP-MH0300-100ML', null::integer, 'preorder'),
  ('MMP-MH0301-50ML', null::integer, 'preorder'),
  ('MMP-MH0301-100ML', null::integer, 'preorder'),
  ('MMP-MH0297-50ML', null::integer, 'preorder'),
  ('MMP-MH0297-100ML', null::integer, 'preorder'),
  ('MMP-MH0302-6ML', null::integer, 'preorder'),
  ('MMP-MH0302-12ML', null::integer, 'preorder'),
  ('MMP-MH0302-30ML', null::integer, 'preorder'),
  ('MMP-MH0302-50ML', null::integer, 'preorder'),
  ('MMP-MH0302-100ML', null::integer, 'preorder'),
  ('MMP-MH0303-6ML', null::integer, 'preorder'),
  ('MMP-MH0303-12ML', null::integer, 'preorder'),
  ('MMP-MH0303-30ML', null::integer, 'preorder'),
  ('MMP-MH0303-50ML', null::integer, 'preorder'),
  ('MMP-MH0303-100ML', null::integer, 'preorder'),
  ('MMP-MH0304-6ML', null::integer, 'preorder'),
  ('MMP-MH0304-12ML', null::integer, 'preorder'),
  ('MMP-MH0304-30ML', null::integer, 'preorder'),
  ('MMP-MH0304-50ML', null::integer, 'preorder'),
  ('MMP-MH0304-100ML', null::integer, 'preorder'),
  ('MMP-MH0305-6ML', null::integer, 'preorder'),
  ('MMP-MH0305-12ML', null::integer, 'preorder'),
  ('MMP-MH0305-30ML', null::integer, 'preorder'),
  ('MMP-MH0305-50ML', null::integer, 'preorder'),
  ('MMP-MH0305-100ML', null::integer, 'preorder'),
  ('MMP-MH0306-6ML', null::integer, 'preorder'),
  ('MMP-MH0306-12ML', null::integer, 'preorder'),
  ('MMP-MH0306-30ML', null::integer, 'preorder'),
  ('MMP-MH0306-50ML', null::integer, 'preorder'),
  ('MMP-MH0306-100ML', null::integer, 'preorder'),
  ('MMP-MH0307-6ML', null::integer, 'preorder'),
  ('MMP-MH0307-12ML', null::integer, 'preorder'),
  ('MMP-MH0307-30ML', null::integer, 'preorder'),
  ('MMP-MH0307-50ML', null::integer, 'preorder'),
  ('MMP-MH0307-100ML', null::integer, 'preorder'),
  ('MMP-MH0308-6ML', null::integer, 'preorder'),
  ('MMP-MH0308-12ML', null::integer, 'preorder'),
  ('MMP-MH0308-30ML', null::integer, 'preorder'),
  ('MMP-MH0308-50ML', null::integer, 'preorder'),
  ('MMP-MH0308-100ML', null::integer, 'preorder'),
  ('MMP-MH0309-6ML', null::integer, 'preorder'),
  ('MMP-MH0309-12ML', null::integer, 'preorder'),
  ('MMP-MH0309-30ML', null::integer, 'preorder'),
  ('MMP-MH0309-50ML', null::integer, 'preorder'),
  ('MMP-MH0309-100ML', null::integer, 'preorder'),
  ('MMP-MH0310-6ML', null::integer, 'preorder'),
  ('MMP-MH0310-12ML', null::integer, 'preorder'),
  ('MMP-MH0310-30ML', null::integer, 'preorder'),
  ('MMP-MH0310-50ML', null::integer, 'preorder'),
  ('MMP-MH0310-100ML', null::integer, 'preorder'),
  ('MMP-MH0311-6ML', null::integer, 'preorder'),
  ('MMP-MH0311-12ML', null::integer, 'preorder'),
  ('MMP-MH0311-30ML', null::integer, 'preorder'),
  ('MMP-MH0311-50ML', null::integer, 'preorder'),
  ('MMP-MH0311-100ML', null::integer, 'preorder'),
  ('MMP-MH0312-6ML', null::integer, 'preorder'),
  ('MMP-MH0312-12ML', null::integer, 'preorder'),
  ('MMP-MH0312-30ML', null::integer, 'preorder'),
  ('MMP-MH0312-50ML', null::integer, 'preorder'),
  ('MMP-MH0312-100ML', null::integer, 'preorder'),
  ('MMP-MH0313-6ML', null::integer, 'preorder'),
  ('MMP-MH0313-12ML', null::integer, 'preorder'),
  ('MMP-MH0313-30ML', null::integer, 'preorder'),
  ('MMP-MH0313-50ML', null::integer, 'preorder'),
  ('MMP-MH0313-100ML', null::integer, 'preorder'),
  ('MMP-MH0314-6ML', null::integer, 'preorder'),
  ('MMP-MH0314-12ML', null::integer, 'preorder'),
  ('MMP-MH0314-30ML', null::integer, 'preorder'),
  ('MMP-MH0314-50ML', null::integer, 'preorder'),
  ('MMP-MH0314-100ML', null::integer, 'preorder'),
  ('MMP-MH0315-6ML', null::integer, 'preorder'),
  ('MMP-MH0315-12ML', null::integer, 'preorder'),
  ('MMP-MH0315-30ML', null::integer, 'preorder'),
  ('MMP-MH0315-50ML', null::integer, 'preorder'),
  ('MMP-MH0315-100ML', null::integer, 'preorder'),
  ('MMP-NOBC474D39-6ML', null::integer, 'preorder'),
  ('MMP-NOBC474D39-12ML', null::integer, 'preorder'),
  ('MMP-NOBC474D39-30ML', null::integer, 'preorder'),
  ('MMP-NOBC474D39-50ML', null::integer, 'preorder'),
  ('MMP-NOBC474D39-100ML', null::integer, 'preorder'),
  ('MMP-MH0316-6ML', null::integer, 'preorder'),
  ('MMP-MH0316-12ML', null::integer, 'preorder'),
  ('MMP-MH0316-30ML', null::integer, 'preorder'),
  ('MMP-MH0316-50ML', null::integer, 'preorder'),
  ('MMP-MH0316-100ML', null::integer, 'preorder'),
  ('MMP-MH0317-6ML', null::integer, 'preorder'),
  ('MMP-MH0317-12ML', null::integer, 'preorder'),
  ('MMP-MH0317-30ML', null::integer, 'preorder'),
  ('MMP-MH0317-50ML', null::integer, 'preorder'),
  ('MMP-MH0317-100ML', null::integer, 'preorder'),
  ('MMP-MH0318-6ML', null::integer, 'preorder'),
  ('MMP-MH0318-12ML', null::integer, 'preorder'),
  ('MMP-MH0318-30ML', null::integer, 'preorder'),
  ('MMP-MH0318-50ML', null::integer, 'preorder'),
  ('MMP-MH0318-100ML', null::integer, 'preorder'),
  ('MMP-MH0319-6ML', null::integer, 'preorder'),
  ('MMP-MH0319-12ML', null::integer, 'preorder'),
  ('MMP-MH0319-30ML', null::integer, 'preorder'),
  ('MMP-MH0319-50ML', null::integer, 'preorder'),
  ('MMP-MH0319-100ML', null::integer, 'preorder'),
  ('MMP-MH0320-6ML', null::integer, 'preorder'),
  ('MMP-MH0320-12ML', null::integer, 'preorder'),
  ('MMP-MH0320-30ML', null::integer, 'preorder'),
  ('MMP-MH0320-50ML', null::integer, 'preorder'),
  ('MMP-MH0320-100ML', null::integer, 'preorder'),
  ('MMP-MH0321-6ML', null::integer, 'preorder'),
  ('MMP-MH0321-12ML', null::integer, 'preorder'),
  ('MMP-MH0321-30ML', null::integer, 'preorder'),
  ('MMP-MH0321-50ML', null::integer, 'preorder'),
  ('MMP-MH0321-100ML', null::integer, 'preorder'),
  ('MMP-MH0322-6ML', null::integer, 'preorder'),
  ('MMP-MH0322-12ML', null::integer, 'preorder'),
  ('MMP-MH0322-30ML', null::integer, 'preorder'),
  ('MMP-MH0322-50ML', null::integer, 'preorder'),
  ('MMP-MH0322-100ML', null::integer, 'preorder'),
  ('MMP-MH0323-6ML', null::integer, 'preorder'),
  ('MMP-MH0323-12ML', null::integer, 'preorder'),
  ('MMP-MH0323-30ML', null::integer, 'preorder'),
  ('MMP-MH0323-50ML', null::integer, 'preorder'),
  ('MMP-MH0323-100ML', null::integer, 'preorder'),
  ('MMP-MH0324-6ML', null::integer, 'preorder'),
  ('MMP-MH0324-12ML', null::integer, 'preorder'),
  ('MMP-MH0324-30ML', null::integer, 'preorder'),
  ('MMP-MH0324-50ML', null::integer, 'preorder'),
  ('MMP-MH0324-100ML', null::integer, 'preorder'),
  ('MMP-MH0325-6ML', null::integer, 'preorder'),
  ('MMP-MH0325-12ML', null::integer, 'preorder'),
  ('MMP-MH0325-30ML', null::integer, 'preorder'),
  ('MMP-MH0325-50ML', null::integer, 'preorder'),
  ('MMP-MH0325-100ML', null::integer, 'preorder'),
  ('MMP-MH0326-6ML', null::integer, 'preorder'),
  ('MMP-MH0326-12ML', null::integer, 'preorder'),
  ('MMP-MH0326-30ML', null::integer, 'preorder'),
  ('MMP-MH0326-50ML', null::integer, 'preorder'),
  ('MMP-MH0326-100ML', null::integer, 'preorder'),
  ('MMP-MH0327-6ML', null::integer, 'preorder'),
  ('MMP-MH0327-12ML', null::integer, 'preorder'),
  ('MMP-MH0327-30ML', null::integer, 'preorder'),
  ('MMP-MH0327-50ML', null::integer, 'preorder'),
  ('MMP-MH0327-100ML', null::integer, 'preorder'),
  ('MMP-MH0328-6ML', null::integer, 'preorder'),
  ('MMP-MH0328-12ML', null::integer, 'preorder'),
  ('MMP-MH0328-30ML', null::integer, 'preorder'),
  ('MMP-MH0328-50ML', null::integer, 'preorder'),
  ('MMP-MH0328-100ML', null::integer, 'preorder'),
  ('MMP-MH0329-6ML', null::integer, 'preorder'),
  ('MMP-MH0329-12ML', null::integer, 'preorder'),
  ('MMP-MH0329-30ML', null::integer, 'preorder'),
  ('MMP-MH0329-50ML', null::integer, 'preorder'),
  ('MMP-MH0329-100ML', null::integer, 'preorder'),
  ('MMP-MH0330-6ML', null::integer, 'preorder'),
  ('MMP-MH0330-12ML', null::integer, 'preorder'),
  ('MMP-MH0330-30ML', null::integer, 'preorder'),
  ('MMP-MH0330-50ML', null::integer, 'preorder'),
  ('MMP-MH0330-100ML', null::integer, 'preorder'),
  ('MMP-MH0331-6ML', null::integer, 'preorder'),
  ('MMP-MH0331-12ML', null::integer, 'preorder'),
  ('MMP-MH0331-30ML', null::integer, 'preorder'),
  ('MMP-MH0331-50ML', null::integer, 'preorder'),
  ('MMP-MH0331-100ML', null::integer, 'preorder'),
  ('MMP-MH0332-6ML', null::integer, 'preorder'),
  ('MMP-MH0332-12ML', null::integer, 'preorder'),
  ('MMP-MH0332-30ML', null::integer, 'preorder'),
  ('MMP-MH0332-50ML', null::integer, 'preorder'),
  ('MMP-MH0332-100ML', null::integer, 'preorder'),
  ('MMP-MH0333-6ML', null::integer, 'preorder'),
  ('MMP-MH0333-12ML', null::integer, 'preorder'),
  ('MMP-MH0333-30ML', null::integer, 'preorder'),
  ('MMP-MH0333-50ML', null::integer, 'preorder'),
  ('MMP-MH0333-100ML', null::integer, 'preorder'),
  ('MMP-MH0334-6ML', null::integer, 'preorder'),
  ('MMP-MH0334-12ML', null::integer, 'preorder'),
  ('MMP-MH0334-30ML', null::integer, 'preorder'),
  ('MMP-MH0334-50ML', null::integer, 'preorder'),
  ('MMP-MH0334-100ML', null::integer, 'preorder'),
  ('MMP-NOBC3251CC-6ML', null::integer, 'preorder'),
  ('MMP-NOBC3251CC-12ML', null::integer, 'preorder'),
  ('MMP-NOBC3251CC-30ML', null::integer, 'preorder'),
  ('MMP-NOBC3251CC-50ML', null::integer, 'preorder'),
  ('MMP-NOBC3251CC-100ML', null::integer, 'preorder'),
  ('MMP-MH0335-6ML', null::integer, 'preorder'),
  ('MMP-MH0335-12ML', null::integer, 'preorder'),
  ('MMP-MH0335-30ML', null::integer, 'preorder'),
  ('MMP-MH0335-50ML', null::integer, 'preorder'),
  ('MMP-MH0335-100ML', null::integer, 'preorder'),
  ('MMP-MH0336-6ML', null::integer, 'preorder'),
  ('MMP-MH0336-12ML', null::integer, 'preorder'),
  ('MMP-MH0336-30ML', null::integer, 'preorder'),
  ('MMP-MH0336-50ML', null::integer, 'preorder'),
  ('MMP-MH0336-100ML', null::integer, 'preorder'),
  ('MMP-MH0337-6ML', null::integer, 'preorder'),
  ('MMP-MH0337-12ML', null::integer, 'preorder'),
  ('MMP-MH0337-30ML', null::integer, 'preorder'),
  ('MMP-MH0337-50ML', null::integer, 'preorder'),
  ('MMP-MH0337-100ML', null::integer, 'preorder'),
  ('MMP-MH0338-6ML', null::integer, 'preorder'),
  ('MMP-MH0338-12ML', null::integer, 'preorder'),
  ('MMP-MH0338-30ML', null::integer, 'preorder'),
  ('MMP-MH0338-50ML', null::integer, 'preorder'),
  ('MMP-MH0338-100ML', null::integer, 'preorder'),
  ('MMP-NOBC8EC7F4-6ML', null::integer, 'preorder'),
  ('MMP-NOBC8EC7F4-12ML', null::integer, 'preorder'),
  ('MMP-NOBC8EC7F4-30ML', null::integer, 'preorder'),
  ('MMP-NOBC8EC7F4-50ML', null::integer, 'preorder'),
  ('MMP-NOBC8EC7F4-100ML', null::integer, 'preorder'),
  ('MMP-NOBCF95C95-6ML', null::integer, 'preorder'),
  ('MMP-NOBCF95C95-12ML', null::integer, 'preorder'),
  ('MMP-NOBCF95C95-30ML', null::integer, 'preorder'),
  ('MMP-NOBCF95C95-50ML', null::integer, 'preorder'),
  ('MMP-NOBCF95C95-100ML', null::integer, 'preorder'),
  ('MMP-NOBC84F2E9-6ML', null::integer, 'preorder'),
  ('MMP-NOBC84F2E9-12ML', null::integer, 'preorder'),
  ('MMP-NOBC84F2E9-30ML', null::integer, 'preorder'),
  ('MMP-NOBC84F2E9-50ML', null::integer, 'preorder'),
  ('MMP-NOBC84F2E9-100ML', null::integer, 'preorder'),
  ('MMP-MH0339-6ML', null::integer, 'preorder'),
  ('MMP-MH0339-12ML', null::integer, 'preorder'),
  ('MMP-MH0339-30ML', null::integer, 'preorder'),
  ('MMP-MH0339-50ML', null::integer, 'preorder'),
  ('MMP-MH0339-100ML', null::integer, 'preorder'),
  ('MMP-MH0340-6ML', null::integer, 'preorder'),
  ('MMP-MH0340-12ML', null::integer, 'preorder'),
  ('MMP-MH0340-30ML', null::integer, 'preorder'),
  ('MMP-MH0340-50ML', null::integer, 'preorder'),
  ('MMP-MH0340-100ML', null::integer, 'preorder'),
  ('MMP-MH0341-6ML', null::integer, 'preorder'),
  ('MMP-MH0341-12ML', null::integer, 'preorder'),
  ('MMP-MH0341-30ML', null::integer, 'preorder'),
  ('MMP-MH0341-50ML', null::integer, 'preorder'),
  ('MMP-MH0341-100ML', null::integer, 'preorder'),
  ('MMP-MH0342-6ML', null::integer, 'preorder'),
  ('MMP-MH0342-12ML', null::integer, 'preorder'),
  ('MMP-MH0342-30ML', null::integer, 'preorder'),
  ('MMP-MH0342-50ML', null::integer, 'preorder'),
  ('MMP-MH0342-100ML', null::integer, 'preorder'),
  ('MMP-MH0343-6ML', null::integer, 'preorder'),
  ('MMP-MH0343-12ML', null::integer, 'preorder'),
  ('MMP-MH0343-30ML', null::integer, 'preorder'),
  ('MMP-MH0343-50ML', null::integer, 'preorder'),
  ('MMP-MH0343-100ML', null::integer, 'preorder'),
  ('MMP-MH0344-6ML', null::integer, 'preorder'),
  ('MMP-MH0344-12ML', null::integer, 'preorder'),
  ('MMP-MH0344-30ML', null::integer, 'preorder'),
  ('MMP-MH0344-50ML', null::integer, 'preorder'),
  ('MMP-MH0344-100ML', null::integer, 'preorder'),
  ('MMP-MH0345-6ML', null::integer, 'preorder'),
  ('MMP-MH0345-12ML', null::integer, 'preorder'),
  ('MMP-MH0345-30ML', null::integer, 'preorder'),
  ('MMP-MH0345-50ML', null::integer, 'preorder'),
  ('MMP-MH0345-100ML', null::integer, 'preorder'),
  ('MMP-MH0346-6ML', null::integer, 'preorder'),
  ('MMP-MH0346-12ML', null::integer, 'preorder'),
  ('MMP-MH0346-30ML', null::integer, 'preorder'),
  ('MMP-MH0346-50ML', null::integer, 'preorder'),
  ('MMP-MH0346-100ML', null::integer, 'preorder')
) as inv(sku, quantity, availability)
join public.product_variants pv on pv.sku = inv.sku
on conflict (variant_id) do update set
  availability = excluded.availability;

insert into public.product_categories (product_id, category_id)
select p.id, c.id
from (values
  ('stock-nobc-a63606c4', 'shop-all'),
  ('stock-nobc-a63606c4', 'mens-perfumes'),
  ('stock-nobc-a63606c4', 'inspired-fragrances'),
  ('stock-nobc-f9793741', 'shop-all'),
  ('stock-nobc-f9793741', 'mens-perfumes'),
  ('stock-nobc-f9793741', 'inspired-fragrances'),
  ('stock-mh0188', 'shop-all'),
  ('stock-mh0188', 'mens-perfumes'),
  ('stock-mh0188', 'inspired-fragrances'),
  ('stock-mh0189', 'shop-all'),
  ('stock-mh0189', 'mens-perfumes'),
  ('stock-mh0189', 'inspired-fragrances'),
  ('stock-mh0190', 'shop-all'),
  ('stock-mh0190', 'mens-perfumes'),
  ('stock-mh0190', 'inspired-fragrances'),
  ('stock-mh0191', 'shop-all'),
  ('stock-mh0191', 'mens-perfumes'),
  ('stock-mh0191', 'inspired-fragrances'),
  ('stock-mh0192', 'shop-all'),
  ('stock-mh0192', 'mens-perfumes'),
  ('stock-mh0192', 'inspired-fragrances'),
  ('stock-mh0193', 'shop-all'),
  ('stock-mh0193', 'mens-perfumes'),
  ('stock-mh0193', 'inspired-fragrances'),
  ('stock-mh0194', 'shop-all'),
  ('stock-mh0194', 'mens-perfumes'),
  ('stock-mh0194', 'inspired-fragrances'),
  ('stock-mh0195', 'shop-all'),
  ('stock-mh0195', 'mens-perfumes'),
  ('stock-mh0195', 'inspired-fragrances'),
  ('stock-mh0196', 'shop-all'),
  ('stock-mh0196', 'mens-perfumes'),
  ('stock-mh0196', 'inspired-fragrances'),
  ('stock-mh0197', 'shop-all'),
  ('stock-mh0197', 'gift-sets-combos'),
  ('stock-mh0198', 'shop-all'),
  ('stock-mh0198', 'mens-perfumes'),
  ('stock-mh0198', 'inspired-fragrances'),
  ('stock-mh0199', 'shop-all'),
  ('stock-mh0199', 'mens-perfumes'),
  ('stock-mh0199', 'inspired-fragrances'),
  ('stock-mh0200', 'shop-all'),
  ('stock-mh0200', 'mens-perfumes'),
  ('stock-mh0200', 'inspired-fragrances'),
  ('stock-mh0201', 'shop-all'),
  ('stock-mh0201', 'mens-perfumes'),
  ('stock-mh0201', 'inspired-fragrances'),
  ('stock-mh0202', 'shop-all'),
  ('stock-mh0202', 'mens-perfumes'),
  ('stock-mh0202', 'inspired-fragrances'),
  ('stock-mh0203', 'shop-all'),
  ('stock-mh0203', 'mens-perfumes'),
  ('stock-mh0203', 'inspired-fragrances'),
  ('stock-mh0204', 'shop-all'),
  ('stock-mh0204', 'mens-perfumes'),
  ('stock-mh0204', 'inspired-fragrances'),
  ('stock-mh0205', 'shop-all'),
  ('stock-mh0205', 'mens-perfumes'),
  ('stock-mh0205', 'inspired-fragrances'),
  ('stock-mh0206', 'shop-all'),
  ('stock-mh0206', 'mens-perfumes'),
  ('stock-mh0206', 'inspired-fragrances'),
  ('stock-mh0207', 'shop-all'),
  ('stock-mh0207', 'mens-perfumes'),
  ('stock-mh0207', 'inspired-fragrances'),
  ('stock-mh0208', 'shop-all'),
  ('stock-mh0208', 'mens-perfumes'),
  ('stock-mh0208', 'inspired-fragrances'),
  ('stock-mh0209', 'shop-all'),
  ('stock-mh0209', 'mens-perfumes'),
  ('stock-mh0209', 'inspired-fragrances'),
  ('stock-mh0210', 'shop-all'),
  ('stock-mh0210', 'mens-perfumes'),
  ('stock-mh0210', 'inspired-fragrances'),
  ('stock-mh0211', 'shop-all'),
  ('stock-mh0211', 'mens-perfumes'),
  ('stock-mh0211', 'inspired-fragrances'),
  ('stock-mh0212', 'shop-all'),
  ('stock-mh0212', 'mens-perfumes'),
  ('stock-mh0212', 'inspired-fragrances'),
  ('stock-mh0215', 'shop-all'),
  ('stock-mh0215', 'mens-perfumes'),
  ('stock-mh0215', 'inspired-fragrances'),
  ('stock-nobc-5ad46533', 'shop-all'),
  ('stock-nobc-5ad46533', 'mens-perfumes'),
  ('stock-nobc-5ad46533', 'inspired-fragrances'),
  ('stock-mh0216', 'shop-all'),
  ('stock-mh0216', 'mens-perfumes'),
  ('stock-mh0216', 'inspired-fragrances'),
  ('stock-mh0217', 'shop-all'),
  ('stock-mh0217', 'mens-perfumes'),
  ('stock-mh0217', 'inspired-fragrances'),
  ('stock-mh0218', 'shop-all'),
  ('stock-mh0218', 'mens-perfumes'),
  ('stock-mh0218', 'inspired-fragrances'),
  ('stock-mh0219', 'shop-all'),
  ('stock-mh0219', 'mens-perfumes'),
  ('stock-mh0219', 'inspired-fragrances'),
  ('stock-mh0220', 'shop-all'),
  ('stock-mh0220', 'mens-perfumes'),
  ('stock-mh0220', 'inspired-fragrances'),
  ('stock-nobc-848d30c1', 'shop-all'),
  ('stock-nobc-848d30c1', 'mens-perfumes'),
  ('stock-nobc-848d30c1', 'inspired-fragrances'),
  ('stock-mh0221', 'shop-all'),
  ('stock-mh0221', 'mens-perfumes'),
  ('stock-mh0221', 'inspired-fragrances'),
  ('stock-mh0213', 'shop-all'),
  ('stock-mh0213', 'mens-perfumes'),
  ('stock-mh0213', 'inspired-fragrances'),
  ('stock-mh0214', 'shop-all'),
  ('stock-mh0214', 'mens-perfumes'),
  ('stock-mh0214', 'inspired-fragrances'),
  ('stock-mh0222', 'shop-all'),
  ('stock-mh0222', 'mens-perfumes'),
  ('stock-mh0222', 'inspired-fragrances'),
  ('stock-mh0223', 'shop-all'),
  ('stock-mh0223', 'mens-perfumes'),
  ('stock-mh0223', 'inspired-fragrances'),
  ('stock-mh0224', 'shop-all'),
  ('stock-mh0224', 'mens-perfumes'),
  ('stock-mh0224', 'inspired-fragrances'),
  ('stock-mh0225', 'shop-all'),
  ('stock-mh0225', 'mens-perfumes'),
  ('stock-mh0225', 'inspired-fragrances'),
  ('stock-mh0226', 'shop-all'),
  ('stock-mh0226', 'mens-perfumes'),
  ('stock-mh0226', 'inspired-fragrances'),
  ('stock-mh0227', 'shop-all'),
  ('stock-mh0227', 'mens-perfumes'),
  ('stock-mh0227', 'inspired-fragrances'),
  ('stock-mh0228', 'shop-all'),
  ('stock-mh0228', 'mens-perfumes'),
  ('stock-mh0228', 'inspired-fragrances'),
  ('stock-mh0229', 'shop-all'),
  ('stock-mh0229', 'mens-perfumes'),
  ('stock-mh0229', 'inspired-fragrances'),
  ('stock-mh0230', 'shop-all'),
  ('stock-mh0230', 'mens-perfumes'),
  ('stock-mh0230', 'inspired-fragrances'),
  ('stock-mh0231', 'shop-all'),
  ('stock-mh0231', 'mens-perfumes'),
  ('stock-mh0231', 'inspired-fragrances'),
  ('stock-mh0232', 'shop-all'),
  ('stock-mh0232', 'mens-perfumes'),
  ('stock-mh0232', 'inspired-fragrances'),
  ('stock-mh0233', 'shop-all'),
  ('stock-mh0233', 'mens-perfumes'),
  ('stock-mh0233', 'inspired-fragrances'),
  ('stock-mh0234', 'shop-all'),
  ('stock-mh0234', 'mens-perfumes'),
  ('stock-mh0234', 'inspired-fragrances'),
  ('stock-mh0235', 'shop-all'),
  ('stock-mh0235', 'mens-perfumes'),
  ('stock-mh0235', 'inspired-fragrances'),
  ('stock-mh0236', 'shop-all'),
  ('stock-mh0236', 'mens-perfumes'),
  ('stock-mh0236', 'inspired-fragrances'),
  ('stock-mh0237', 'shop-all'),
  ('stock-mh0237', 'mens-perfumes'),
  ('stock-mh0237', 'inspired-fragrances'),
  ('stock-mh0238', 'shop-all'),
  ('stock-mh0238', 'mens-perfumes'),
  ('stock-mh0238', 'inspired-fragrances'),
  ('stock-mh0239', 'shop-all'),
  ('stock-mh0239', 'mens-perfumes'),
  ('stock-mh0239', 'inspired-fragrances'),
  ('stock-mh0240', 'shop-all'),
  ('stock-mh0240', 'mens-perfumes'),
  ('stock-mh0240', 'inspired-fragrances'),
  ('stock-mh0241', 'shop-all'),
  ('stock-mh0241', 'mens-perfumes'),
  ('stock-mh0241', 'inspired-fragrances'),
  ('stock-mh0242', 'shop-all'),
  ('stock-mh0242', 'mens-perfumes'),
  ('stock-mh0242', 'inspired-fragrances'),
  ('stock-mh0243', 'shop-all'),
  ('stock-mh0243', 'mens-perfumes'),
  ('stock-mh0243', 'inspired-fragrances'),
  ('stock-nobc-bdf6b8ec', 'shop-all'),
  ('stock-nobc-bdf6b8ec', 'mens-perfumes'),
  ('stock-nobc-bdf6b8ec', 'inspired-fragrances'),
  ('stock-mh0244', 'shop-all'),
  ('stock-mh0244', 'mens-perfumes'),
  ('stock-mh0244', 'inspired-fragrances'),
  ('stock-mh0245', 'shop-all'),
  ('stock-mh0245', 'mens-perfumes'),
  ('stock-mh0245', 'inspired-fragrances'),
  ('stock-mh0246', 'shop-all'),
  ('stock-mh0246', 'mens-perfumes'),
  ('stock-mh0246', 'inspired-fragrances'),
  ('stock-mh0247', 'shop-all'),
  ('stock-mh0247', 'mens-perfumes'),
  ('stock-mh0247', 'inspired-fragrances'),
  ('stock-mh0248', 'shop-all'),
  ('stock-mh0248', 'mens-perfumes'),
  ('stock-mh0248', 'inspired-fragrances'),
  ('stock-nobc-f78e84d9', 'shop-all'),
  ('stock-nobc-f78e84d9', 'mens-perfumes'),
  ('stock-nobc-f78e84d9', 'inspired-fragrances'),
  ('stock-mh0249', 'shop-all'),
  ('stock-mh0249', 'mens-perfumes'),
  ('stock-mh0249', 'inspired-fragrances'),
  ('stock-mh0250', 'shop-all'),
  ('stock-mh0250', 'mens-perfumes'),
  ('stock-mh0250', 'inspired-fragrances'),
  ('stock-nobc-3afa4379', 'shop-all'),
  ('stock-nobc-3afa4379', 'mens-perfumes'),
  ('stock-nobc-3afa4379', 'inspired-fragrances'),
  ('stock-mh0252', 'shop-all'),
  ('stock-mh0252', 'mens-perfumes'),
  ('stock-mh0252', 'inspired-fragrances'),
  ('stock-mh0251', 'shop-all'),
  ('stock-mh0251', 'mens-perfumes'),
  ('stock-mh0251', 'inspired-fragrances'),
  ('stock-mh0253', 'shop-all'),
  ('stock-mh0253', 'mens-perfumes'),
  ('stock-mh0253', 'inspired-fragrances'),
  ('stock-mh0254', 'shop-all'),
  ('stock-mh0254', 'mens-perfumes'),
  ('stock-mh0254', 'inspired-fragrances'),
  ('stock-mh0255', 'shop-all'),
  ('stock-mh0255', 'mens-perfumes'),
  ('stock-mh0255', 'inspired-fragrances'),
  ('stock-mh0256', 'shop-all'),
  ('stock-mh0256', 'mens-perfumes'),
  ('stock-mh0256', 'inspired-fragrances'),
  ('stock-mh0257', 'shop-all'),
  ('stock-mh0257', 'mens-perfumes'),
  ('stock-mh0257', 'inspired-fragrances'),
  ('stock-mh0258', 'shop-all'),
  ('stock-mh0258', 'mens-perfumes'),
  ('stock-mh0258', 'inspired-fragrances'),
  ('stock-mh0259', 'shop-all'),
  ('stock-mh0259', 'mens-perfumes'),
  ('stock-mh0259', 'inspired-fragrances'),
  ('stock-mh0260', 'shop-all'),
  ('stock-mh0260', 'mens-perfumes'),
  ('stock-mh0260', 'inspired-fragrances'),
  ('stock-nobc-4322809f', 'shop-all'),
  ('stock-nobc-4322809f', 'mens-perfumes'),
  ('stock-nobc-4322809f', 'inspired-fragrances'),
  ('stock-nobc-ddc27373', 'shop-all'),
  ('stock-nobc-ddc27373', 'mens-perfumes'),
  ('stock-nobc-ddc27373', 'inspired-fragrances'),
  ('stock-mh0261', 'shop-all'),
  ('stock-mh0261', 'mens-perfumes'),
  ('stock-mh0261', 'inspired-fragrances'),
  ('stock-mh0262', 'shop-all'),
  ('stock-mh0262', 'mens-perfumes'),
  ('stock-mh0262', 'inspired-fragrances'),
  ('stock-mh0263', 'shop-all'),
  ('stock-mh0263', 'mens-perfumes'),
  ('stock-mh0263', 'inspired-fragrances'),
  ('stock-mh0264', 'shop-all'),
  ('stock-mh0264', 'mens-perfumes'),
  ('stock-mh0264', 'inspired-fragrances'),
  ('stock-mh0265', 'shop-all'),
  ('stock-mh0265', 'mens-perfumes'),
  ('stock-mh0265', 'inspired-fragrances'),
  ('stock-mh0266', 'shop-all'),
  ('stock-mh0266', 'mens-perfumes'),
  ('stock-mh0266', 'inspired-fragrances'),
  ('stock-mh0267', 'shop-all'),
  ('stock-mh0267', 'mens-perfumes'),
  ('stock-mh0267', 'inspired-fragrances'),
  ('stock-mh0268', 'shop-all'),
  ('stock-mh0268', 'mens-perfumes'),
  ('stock-mh0268', 'inspired-fragrances'),
  ('stock-mh0269', 'shop-all'),
  ('stock-mh0269', 'mens-perfumes'),
  ('stock-mh0269', 'inspired-fragrances'),
  ('stock-mh0270', 'shop-all'),
  ('stock-mh0270', 'mens-perfumes'),
  ('stock-mh0270', 'inspired-fragrances'),
  ('stock-mh0271', 'shop-all'),
  ('stock-mh0271', 'mens-perfumes'),
  ('stock-mh0271', 'inspired-fragrances'),
  ('stock-mh0272', 'shop-all'),
  ('stock-mh0272', 'mens-perfumes'),
  ('stock-mh0272', 'inspired-fragrances'),
  ('stock-mh0273', 'shop-all'),
  ('stock-mh0273', 'mens-perfumes'),
  ('stock-mh0273', 'inspired-fragrances'),
  ('stock-mh0274', 'shop-all'),
  ('stock-mh0274', 'mens-perfumes'),
  ('stock-mh0274', 'inspired-fragrances'),
  ('stock-nobc-41239083', 'shop-all'),
  ('stock-nobc-41239083', 'mens-perfumes'),
  ('stock-nobc-41239083', 'inspired-fragrances'),
  ('stock-mh0275', 'shop-all'),
  ('stock-mh0275', 'mens-perfumes'),
  ('stock-mh0275', 'inspired-fragrances'),
  ('stock-mh0276', 'shop-all'),
  ('stock-mh0276', 'mens-perfumes'),
  ('stock-mh0276', 'inspired-fragrances'),
  ('stock-mh0277', 'shop-all'),
  ('stock-mh0277', 'mens-perfumes'),
  ('stock-mh0277', 'inspired-fragrances'),
  ('stock-mh0278', 'shop-all'),
  ('stock-mh0278', 'mens-perfumes'),
  ('stock-mh0278', 'inspired-fragrances'),
  ('stock-mh0279', 'shop-all'),
  ('stock-mh0279', 'mens-perfumes'),
  ('stock-mh0279', 'inspired-fragrances'),
  ('stock-mh0280', 'shop-all'),
  ('stock-mh0280', 'mens-perfumes'),
  ('stock-mh0280', 'inspired-fragrances'),
  ('stock-mh0281', 'shop-all'),
  ('stock-mh0281', 'mens-perfumes'),
  ('stock-mh0281', 'inspired-fragrances'),
  ('stock-nobc-7d21fba2', 'shop-all'),
  ('stock-nobc-7d21fba2', 'mens-perfumes'),
  ('stock-nobc-7d21fba2', 'inspired-fragrances'),
  ('stock-mh0282', 'shop-all'),
  ('stock-mh0282', 'mens-perfumes'),
  ('stock-mh0282', 'inspired-fragrances'),
  ('stock-mh0283', 'shop-all'),
  ('stock-mh0283', 'mens-perfumes'),
  ('stock-mh0283', 'inspired-fragrances'),
  ('stock-mh0284', 'shop-all'),
  ('stock-mh0284', 'mens-perfumes'),
  ('stock-mh0284', 'inspired-fragrances'),
  ('stock-mh0285', 'shop-all'),
  ('stock-mh0285', 'mens-perfumes'),
  ('stock-mh0285', 'inspired-fragrances'),
  ('stock-mh0286', 'shop-all'),
  ('stock-mh0286', 'mens-perfumes'),
  ('stock-mh0286', 'inspired-fragrances'),
  ('stock-mh0287', 'shop-all'),
  ('stock-mh0287', 'mens-perfumes'),
  ('stock-mh0287', 'inspired-fragrances'),
  ('stock-mh0288', 'shop-all'),
  ('stock-mh0288', 'mens-perfumes'),
  ('stock-mh0288', 'inspired-fragrances'),
  ('stock-mh0289', 'shop-all'),
  ('stock-mh0289', 'mens-perfumes'),
  ('stock-mh0289', 'inspired-fragrances'),
  ('stock-mh0290', 'shop-all'),
  ('stock-mh0290', 'mens-perfumes'),
  ('stock-mh0290', 'inspired-fragrances'),
  ('stock-mh0291', 'shop-all'),
  ('stock-mh0291', 'mens-perfumes'),
  ('stock-mh0291', 'inspired-fragrances'),
  ('stock-mh0292', 'shop-all'),
  ('stock-mh0292', 'mens-perfumes'),
  ('stock-mh0292', 'inspired-fragrances'),
  ('stock-nobc-8a3aae16', 'shop-all'),
  ('stock-nobc-8a3aae16', 'mens-perfumes'),
  ('stock-nobc-8a3aae16', 'inspired-fragrances'),
  ('stock-nobc-16683696', 'shop-all'),
  ('stock-nobc-16683696', 'mens-perfumes'),
  ('stock-nobc-16683696', 'inspired-fragrances'),
  ('stock-mh0293', 'shop-all'),
  ('stock-mh0293', 'mens-perfumes'),
  ('stock-mh0293', 'inspired-fragrances'),
  ('stock-mh0294', 'shop-all'),
  ('stock-mh0294', 'mens-perfumes'),
  ('stock-mh0294', 'inspired-fragrances'),
  ('stock-mh0295', 'shop-all'),
  ('stock-mh0295', 'mens-perfumes'),
  ('stock-mh0295', 'inspired-fragrances'),
  ('stock-mh0296', 'shop-all'),
  ('stock-mh0296', 'mens-perfumes'),
  ('stock-mh0296', 'inspired-fragrances'),
  ('stock-nobc-ae0cb4c1', 'shop-all'),
  ('stock-nobc-ae0cb4c1', 'mens-perfumes'),
  ('stock-nobc-ae0cb4c1', 'inspired-fragrances'),
  ('stock-mh0298', 'shop-all'),
  ('stock-mh0298', 'mens-perfumes'),
  ('stock-mh0298', 'inspired-fragrances'),
  ('stock-mh0299', 'shop-all'),
  ('stock-mh0299', 'mens-perfumes'),
  ('stock-mh0299', 'inspired-fragrances'),
  ('stock-mh0300', 'shop-all'),
  ('stock-mh0300', 'mens-perfumes'),
  ('stock-mh0300', 'inspired-fragrances'),
  ('stock-mh0301', 'shop-all'),
  ('stock-mh0301', 'mens-perfumes'),
  ('stock-mh0301', 'inspired-fragrances'),
  ('stock-mh0297', 'shop-all'),
  ('stock-mh0297', 'mens-perfumes'),
  ('stock-mh0297', 'inspired-fragrances'),
  ('stock-mh0302', 'shop-all'),
  ('stock-mh0302', 'womens-perfumes'),
  ('stock-mh0302', 'inspired-fragrances'),
  ('stock-mh0303', 'shop-all'),
  ('stock-mh0303', 'womens-perfumes'),
  ('stock-mh0303', 'inspired-fragrances'),
  ('stock-mh0304', 'shop-all'),
  ('stock-mh0304', 'womens-perfumes'),
  ('stock-mh0304', 'inspired-fragrances'),
  ('stock-mh0305', 'shop-all'),
  ('stock-mh0305', 'womens-perfumes'),
  ('stock-mh0305', 'inspired-fragrances'),
  ('stock-mh0306', 'shop-all'),
  ('stock-mh0306', 'womens-perfumes'),
  ('stock-mh0306', 'inspired-fragrances'),
  ('stock-mh0307', 'shop-all'),
  ('stock-mh0307', 'womens-perfumes'),
  ('stock-mh0307', 'inspired-fragrances'),
  ('stock-mh0308', 'shop-all'),
  ('stock-mh0308', 'womens-perfumes'),
  ('stock-mh0308', 'inspired-fragrances'),
  ('stock-mh0309', 'shop-all'),
  ('stock-mh0309', 'womens-perfumes'),
  ('stock-mh0309', 'inspired-fragrances'),
  ('stock-mh0310', 'shop-all'),
  ('stock-mh0310', 'womens-perfumes'),
  ('stock-mh0310', 'inspired-fragrances'),
  ('stock-mh0311', 'shop-all'),
  ('stock-mh0311', 'womens-perfumes'),
  ('stock-mh0311', 'inspired-fragrances'),
  ('stock-mh0312', 'shop-all'),
  ('stock-mh0312', 'womens-perfumes'),
  ('stock-mh0312', 'inspired-fragrances'),
  ('stock-mh0313', 'shop-all'),
  ('stock-mh0313', 'womens-perfumes'),
  ('stock-mh0313', 'inspired-fragrances'),
  ('stock-mh0314', 'shop-all'),
  ('stock-mh0314', 'womens-perfumes'),
  ('stock-mh0314', 'inspired-fragrances'),
  ('stock-mh0315', 'shop-all'),
  ('stock-mh0315', 'womens-perfumes'),
  ('stock-mh0315', 'inspired-fragrances'),
  ('stock-nobc-71bd10f6', 'shop-all'),
  ('stock-nobc-71bd10f6', 'womens-perfumes'),
  ('stock-nobc-71bd10f6', 'inspired-fragrances'),
  ('stock-mh0316', 'shop-all'),
  ('stock-mh0316', 'womens-perfumes'),
  ('stock-mh0316', 'inspired-fragrances'),
  ('stock-mh0317', 'shop-all'),
  ('stock-mh0317', 'womens-perfumes'),
  ('stock-mh0317', 'inspired-fragrances'),
  ('stock-mh0318', 'shop-all'),
  ('stock-mh0318', 'womens-perfumes'),
  ('stock-mh0318', 'inspired-fragrances'),
  ('stock-mh0319', 'shop-all'),
  ('stock-mh0319', 'womens-perfumes'),
  ('stock-mh0319', 'inspired-fragrances'),
  ('stock-mh0320', 'shop-all'),
  ('stock-mh0320', 'womens-perfumes'),
  ('stock-mh0320', 'inspired-fragrances'),
  ('stock-mh0321', 'shop-all'),
  ('stock-mh0321', 'womens-perfumes'),
  ('stock-mh0321', 'inspired-fragrances'),
  ('stock-mh0322', 'shop-all'),
  ('stock-mh0322', 'womens-perfumes'),
  ('stock-mh0322', 'inspired-fragrances'),
  ('stock-mh0323', 'shop-all'),
  ('stock-mh0323', 'womens-perfumes'),
  ('stock-mh0323', 'inspired-fragrances'),
  ('stock-mh0324', 'shop-all'),
  ('stock-mh0324', 'womens-perfumes'),
  ('stock-mh0324', 'inspired-fragrances'),
  ('stock-mh0325', 'shop-all'),
  ('stock-mh0325', 'womens-perfumes'),
  ('stock-mh0325', 'inspired-fragrances'),
  ('stock-mh0326', 'shop-all'),
  ('stock-mh0326', 'womens-perfumes'),
  ('stock-mh0326', 'inspired-fragrances'),
  ('stock-mh0327', 'shop-all'),
  ('stock-mh0327', 'womens-perfumes'),
  ('stock-mh0327', 'inspired-fragrances'),
  ('stock-mh0328', 'shop-all'),
  ('stock-mh0328', 'womens-perfumes'),
  ('stock-mh0328', 'inspired-fragrances'),
  ('stock-mh0329', 'shop-all'),
  ('stock-mh0329', 'womens-perfumes'),
  ('stock-mh0329', 'inspired-fragrances'),
  ('stock-mh0330', 'shop-all'),
  ('stock-mh0330', 'womens-perfumes'),
  ('stock-mh0330', 'inspired-fragrances'),
  ('stock-mh0331', 'shop-all'),
  ('stock-mh0331', 'womens-perfumes'),
  ('stock-mh0331', 'inspired-fragrances'),
  ('stock-mh0332', 'shop-all'),
  ('stock-mh0332', 'womens-perfumes'),
  ('stock-mh0332', 'inspired-fragrances'),
  ('stock-mh0333', 'shop-all'),
  ('stock-mh0333', 'womens-perfumes'),
  ('stock-mh0333', 'inspired-fragrances'),
  ('stock-mh0334', 'shop-all'),
  ('stock-mh0334', 'womens-perfumes'),
  ('stock-mh0334', 'inspired-fragrances'),
  ('stock-nobc-ef785c17', 'shop-all'),
  ('stock-nobc-ef785c17', 'womens-perfumes'),
  ('stock-nobc-ef785c17', 'inspired-fragrances'),
  ('stock-mh0335', 'shop-all'),
  ('stock-mh0335', 'womens-perfumes'),
  ('stock-mh0335', 'inspired-fragrances'),
  ('stock-mh0336', 'shop-all'),
  ('stock-mh0336', 'womens-perfumes'),
  ('stock-mh0336', 'inspired-fragrances'),
  ('stock-mh0337', 'shop-all'),
  ('stock-mh0337', 'womens-perfumes'),
  ('stock-mh0337', 'inspired-fragrances'),
  ('stock-mh0338', 'shop-all'),
  ('stock-mh0338', 'womens-perfumes'),
  ('stock-mh0338', 'inspired-fragrances'),
  ('stock-nobc-95bbd19b', 'shop-all'),
  ('stock-nobc-95bbd19b', 'womens-perfumes'),
  ('stock-nobc-95bbd19b', 'inspired-fragrances'),
  ('stock-nobc-a0c4ce00', 'shop-all'),
  ('stock-nobc-a0c4ce00', 'womens-perfumes'),
  ('stock-nobc-a0c4ce00', 'inspired-fragrances'),
  ('stock-nobc-45a93fdd', 'shop-all'),
  ('stock-nobc-45a93fdd', 'womens-perfumes'),
  ('stock-nobc-45a93fdd', 'inspired-fragrances'),
  ('stock-mh0339', 'shop-all'),
  ('stock-mh0339', 'womens-perfumes'),
  ('stock-mh0339', 'inspired-fragrances'),
  ('stock-mh0340', 'shop-all'),
  ('stock-mh0340', 'womens-perfumes'),
  ('stock-mh0340', 'inspired-fragrances'),
  ('stock-mh0341', 'shop-all'),
  ('stock-mh0341', 'womens-perfumes'),
  ('stock-mh0341', 'inspired-fragrances'),
  ('stock-mh0342', 'shop-all'),
  ('stock-mh0342', 'womens-perfumes'),
  ('stock-mh0342', 'inspired-fragrances'),
  ('stock-mh0343', 'shop-all'),
  ('stock-mh0343', 'womens-perfumes'),
  ('stock-mh0343', 'inspired-fragrances'),
  ('stock-mh0344', 'shop-all'),
  ('stock-mh0344', 'womens-perfumes'),
  ('stock-mh0344', 'inspired-fragrances'),
  ('stock-mh0345', 'shop-all'),
  ('stock-mh0345', 'womens-perfumes'),
  ('stock-mh0345', 'inspired-fragrances'),
  ('stock-mh0346', 'shop-all'),
  ('stock-mh0346', 'womens-perfumes'),
  ('stock-mh0346', 'inspired-fragrances')
) as vc(product_key, cat_slug)
join public.products p on p.product_key = vc.product_key
join public.categories c on c.slug = vc.cat_slug
on conflict do nothing;

insert into public.product_scent_families (product_id, family_id)
select p.id, sf.id
from (values
  ('stock-nobc-a63606c4', 'Warm'),
  ('stock-nobc-a63606c4', 'Woody'),
  ('stock-nobc-f9793741', 'Fresh'),
  ('stock-nobc-f9793741', 'Woody'),
  ('stock-mh0188', 'Fresh'),
  ('stock-mh0188', 'Woody'),
  ('stock-mh0189', 'Fresh'),
  ('stock-mh0189', 'Aquatic'),
  ('stock-mh0190', 'Warm'),
  ('stock-mh0190', 'Woody'),
  ('stock-mh0191', 'Warm'),
  ('stock-mh0191', 'Sweet'),
  ('stock-mh0192', 'Aquatic'),
  ('stock-mh0192', 'Fresh'),
  ('stock-mh0193', 'Warm'),
  ('stock-mh0193', 'Woody'),
  ('stock-mh0194', 'Aquatic'),
  ('stock-mh0194', 'Fresh'),
  ('stock-mh0195', 'Woody'),
  ('stock-mh0195', 'Fresh'),
  ('stock-mh0196', 'Woody'),
  ('stock-mh0196', 'Fresh'),
  ('stock-mh0197', 'Warm'),
  ('stock-mh0197', 'Fresh'),
  ('stock-mh0198', 'Fresh'),
  ('stock-mh0198', 'Warm'),
  ('stock-mh0199', 'Floral'),
  ('stock-mh0199', 'Warm'),
  ('stock-mh0200', 'Fresh'),
  ('stock-mh0200', 'Aquatic'),
  ('stock-mh0201', 'Fresh'),
  ('stock-mh0201', 'Woody'),
  ('stock-mh0202', 'Fresh'),
  ('stock-mh0202', 'Woody'),
  ('stock-mh0203', 'Fresh'),
  ('stock-mh0203', 'Woody'),
  ('stock-mh0204', 'Warm'),
  ('stock-mh0204', 'Sweet'),
  ('stock-mh0205', 'Warm'),
  ('stock-mh0205', 'Fresh'),
  ('stock-mh0206', 'Warm'),
  ('stock-mh0206', 'Sweet'),
  ('stock-mh0207', 'Aquatic'),
  ('stock-mh0207', 'Fresh'),
  ('stock-mh0208', 'Woody'),
  ('stock-mh0208', 'Fresh'),
  ('stock-mh0209', 'Woody'),
  ('stock-mh0209', 'Warm'),
  ('stock-mh0210', 'Woody'),
  ('stock-mh0210', 'Warm'),
  ('stock-mh0211', 'Fresh'),
  ('stock-mh0211', 'Woody'),
  ('stock-mh0212', 'Warm'),
  ('stock-mh0212', 'Woody'),
  ('stock-mh0215', 'Fresh'),
  ('stock-mh0215', 'Aquatic'),
  ('stock-nobc-5ad46533', 'Warm'),
  ('stock-nobc-5ad46533', 'Fresh'),
  ('stock-mh0216', 'Fresh'),
  ('stock-mh0216', 'Woody'),
  ('stock-mh0217', 'Aquatic'),
  ('stock-mh0217', 'Fresh'),
  ('stock-mh0218', 'Fresh'),
  ('stock-mh0218', 'Aquatic'),
  ('stock-mh0219', 'Aquatic'),
  ('stock-mh0219', 'Fresh'),
  ('stock-mh0220', 'Aquatic'),
  ('stock-mh0220', 'Fresh'),
  ('stock-nobc-848d30c1', 'Woody'),
  ('stock-nobc-848d30c1', 'Warm'),
  ('stock-mh0221', 'Woody'),
  ('stock-mh0221', 'Warm'),
  ('stock-mh0213', 'Fresh'),
  ('stock-mh0213', 'Woody'),
  ('stock-mh0214', 'Woody'),
  ('stock-mh0214', 'Warm'),
  ('stock-mh0222', 'Aquatic'),
  ('stock-mh0222', 'Fresh'),
  ('stock-mh0223', 'Warm'),
  ('stock-mh0223', 'Woody'),
  ('stock-mh0224', 'Aquatic'),
  ('stock-mh0224', 'Fresh'),
  ('stock-mh0225', 'Sweet'),
  ('stock-mh0225', 'Warm'),
  ('stock-mh0226', 'Woody'),
  ('stock-mh0226', 'Fresh'),
  ('stock-mh0227', 'Woody'),
  ('stock-mh0227', 'Warm'),
  ('stock-mh0228', 'Warm'),
  ('stock-mh0228', 'Woody'),
  ('stock-mh0229', 'Warm'),
  ('stock-mh0229', 'Woody'),
  ('stock-mh0230', 'Aquatic'),
  ('stock-mh0230', 'Fresh'),
  ('stock-mh0231', 'Aquatic'),
  ('stock-mh0231', 'Woody'),
  ('stock-mh0232', 'Aquatic'),
  ('stock-mh0232', 'Fresh'),
  ('stock-mh0233', 'Warm'),
  ('stock-mh0233', 'Sweet'),
  ('stock-mh0234', 'Warm'),
  ('stock-mh0234', 'Sweet'),
  ('stock-mh0235', 'Woody'),
  ('stock-mh0235', 'Warm'),
  ('stock-mh0236', 'Woody'),
  ('stock-mh0236', 'Warm'),
  ('stock-mh0237', 'Fresh'),
  ('stock-mh0237', 'Aquatic'),
  ('stock-mh0238', 'Woody'),
  ('stock-mh0238', 'Warm'),
  ('stock-mh0239', 'Fresh'),
  ('stock-mh0239', 'Woody'),
  ('stock-mh0240', 'Woody'),
  ('stock-mh0240', 'Warm'),
  ('stock-mh0241', 'Woody'),
  ('stock-mh0241', 'Warm'),
  ('stock-mh0242', 'Warm'),
  ('stock-mh0242', 'Woody'),
  ('stock-mh0243', 'Woody'),
  ('stock-mh0243', 'Fresh'),
  ('stock-nobc-bdf6b8ec', 'Warm'),
  ('stock-nobc-bdf6b8ec', 'Woody'),
  ('stock-mh0244', 'Warm'),
  ('stock-mh0244', 'Woody'),
  ('stock-mh0245', 'Woody'),
  ('stock-mh0245', 'Warm'),
  ('stock-mh0246', 'Fresh'),
  ('stock-mh0246', 'Aquatic'),
  ('stock-mh0247', 'Fresh'),
  ('stock-mh0247', 'Aquatic'),
  ('stock-mh0248', 'Warm'),
  ('stock-mh0248', 'Woody'),
  ('stock-nobc-f78e84d9', 'Fresh'),
  ('stock-nobc-f78e84d9', 'Aquatic'),
  ('stock-mh0249', 'Sweet'),
  ('stock-mh0249', 'Warm'),
  ('stock-mh0250', 'Warm'),
  ('stock-mh0250', 'Sweet'),
  ('stock-nobc-3afa4379', 'Fresh'),
  ('stock-nobc-3afa4379', 'Sweet'),
  ('stock-mh0252', 'Fresh'),
  ('stock-mh0252', 'Woody'),
  ('stock-mh0251', 'Sweet'),
  ('stock-mh0251', 'Warm'),
  ('stock-mh0253', 'Sweet'),
  ('stock-mh0253', 'Warm'),
  ('stock-mh0254', 'Sweet'),
  ('stock-mh0254', 'Warm'),
  ('stock-mh0255', 'Warm'),
  ('stock-mh0255', 'Sweet'),
  ('stock-mh0256', 'Woody'),
  ('stock-mh0256', 'Fresh'),
  ('stock-mh0257', 'Fresh'),
  ('stock-mh0257', 'Woody'),
  ('stock-mh0258', 'Woody'),
  ('stock-mh0258', 'Sweet'),
  ('stock-mh0259', 'Fresh'),
  ('stock-mh0259', 'Aquatic'),
  ('stock-mh0260', 'Woody'),
  ('stock-mh0260', 'Warm'),
  ('stock-nobc-4322809f', 'Fresh'),
  ('stock-nobc-4322809f', 'Aquatic'),
  ('stock-nobc-ddc27373', 'Fresh'),
  ('stock-nobc-ddc27373', 'Aquatic'),
  ('stock-mh0261', 'Sweet'),
  ('stock-mh0261', 'Warm'),
  ('stock-mh0262', 'Warm'),
  ('stock-mh0262', 'Woody'),
  ('stock-mh0263', 'Floral'),
  ('stock-mh0263', 'Sweet'),
  ('stock-mh0264', 'Fresh'),
  ('stock-mh0264', 'Woody'),
  ('stock-mh0265', 'Warm'),
  ('stock-mh0265', 'Woody'),
  ('stock-mh0266', 'Woody'),
  ('stock-mh0266', 'Fresh'),
  ('stock-mh0267', 'Fresh'),
  ('stock-mh0267', 'Woody'),
  ('stock-mh0268', 'Floral'),
  ('stock-mh0268', 'Warm'),
  ('stock-mh0269', 'Woody'),
  ('stock-mh0269', 'Warm'),
  ('stock-mh0270', 'Warm'),
  ('stock-mh0270', 'Sweet'),
  ('stock-mh0271', 'Aquatic'),
  ('stock-mh0271', 'Fresh'),
  ('stock-mh0272', 'Warm'),
  ('stock-mh0272', 'Sweet'),
  ('stock-mh0273', 'Sweet'),
  ('stock-mh0273', 'Woody'),
  ('stock-mh0274', 'Warm'),
  ('stock-mh0274', 'Sweet'),
  ('stock-nobc-41239083', 'Sweet'),
  ('stock-nobc-41239083', 'Warm'),
  ('stock-mh0275', 'Warm'),
  ('stock-mh0275', 'Sweet'),
  ('stock-mh0276', 'Warm'),
  ('stock-mh0276', 'Woody'),
  ('stock-mh0277', 'Warm'),
  ('stock-mh0277', 'Fresh'),
  ('stock-mh0278', 'Fresh'),
  ('stock-mh0278', 'Woody'),
  ('stock-mh0279', 'Woody'),
  ('stock-mh0279', 'Warm'),
  ('stock-mh0280', 'Fresh'),
  ('stock-mh0280', 'Woody'),
  ('stock-mh0281', 'Aquatic'),
  ('stock-mh0281', 'Fresh'),
  ('stock-nobc-7d21fba2', 'Aquatic'),
  ('stock-nobc-7d21fba2', 'Fresh'),
  ('stock-mh0282', 'Aquatic'),
  ('stock-mh0282', 'Fresh'),
  ('stock-mh0283', 'Warm'),
  ('stock-mh0283', 'Sweet'),
  ('stock-mh0284', 'Woody'),
  ('stock-mh0284', 'Warm'),
  ('stock-mh0285', 'Fresh'),
  ('stock-mh0285', 'Aquatic'),
  ('stock-mh0286', 'Warm'),
  ('stock-mh0286', 'Sweet'),
  ('stock-mh0287', 'Sweet'),
  ('stock-mh0287', 'Warm'),
  ('stock-mh0288', 'Woody'),
  ('stock-mh0288', 'Warm'),
  ('stock-mh0289', 'Woody'),
  ('stock-mh0289', 'Warm'),
  ('stock-mh0290', 'Woody'),
  ('stock-mh0290', 'Floral'),
  ('stock-mh0291', 'Woody'),
  ('stock-mh0291', 'Warm'),
  ('stock-mh0292', 'Warm'),
  ('stock-mh0292', 'Sweet'),
  ('stock-nobc-8a3aae16', 'Warm'),
  ('stock-nobc-8a3aae16', 'Sweet'),
  ('stock-nobc-16683696', 'Warm'),
  ('stock-nobc-16683696', 'Floral'),
  ('stock-mh0293', 'Fresh'),
  ('stock-mh0293', 'Aquatic'),
  ('stock-mh0294', 'Aquatic'),
  ('stock-mh0294', 'Fresh'),
  ('stock-mh0295', 'Fresh'),
  ('stock-mh0295', 'Sweet'),
  ('stock-mh0296', 'Fresh'),
  ('stock-mh0296', 'Aquatic'),
  ('stock-nobc-ae0cb4c1', 'Warm'),
  ('stock-nobc-ae0cb4c1', 'Woody'),
  ('stock-mh0298', 'Fresh'),
  ('stock-mh0298', 'Woody'),
  ('stock-mh0299', 'Warm'),
  ('stock-mh0299', 'Woody'),
  ('stock-mh0300', 'Warm'),
  ('stock-mh0300', 'Floral'),
  ('stock-mh0301', 'Warm'),
  ('stock-mh0301', 'Woody'),
  ('stock-mh0297', 'Fresh'),
  ('stock-mh0297', 'Woody'),
  ('stock-mh0302', 'Sweet'),
  ('stock-mh0302', 'Floral'),
  ('stock-mh0303', 'Floral'),
  ('stock-mh0303', 'Warm'),
  ('stock-mh0304', 'Floral'),
  ('stock-mh0304', 'Fresh'),
  ('stock-mh0305', 'Floral'),
  ('stock-mh0305', 'Fresh'),
  ('stock-mh0306', 'Warm'),
  ('stock-mh0306', 'Floral'),
  ('stock-mh0307', 'Sweet'),
  ('stock-mh0307', 'Floral'),
  ('stock-mh0308', 'Floral'),
  ('stock-mh0308', 'Fresh'),
  ('stock-mh0309', 'Fresh'),
  ('stock-mh0309', 'Floral'),
  ('stock-mh0310', 'Floral'),
  ('stock-mh0310', 'Warm'),
  ('stock-mh0311', 'Sweet'),
  ('stock-mh0311', 'Warm'),
  ('stock-mh0312', 'Floral'),
  ('stock-mh0312', 'Fresh'),
  ('stock-mh0313', 'Floral'),
  ('stock-mh0313', 'Fresh'),
  ('stock-mh0314', 'Aquatic'),
  ('stock-mh0314', 'Fresh'),
  ('stock-mh0315', 'Floral'),
  ('stock-mh0315', 'Fresh'),
  ('stock-nobc-71bd10f6', 'Floral'),
  ('stock-nobc-71bd10f6', 'Sweet'),
  ('stock-mh0316', 'Fresh'),
  ('stock-mh0316', 'Floral'),
  ('stock-mh0317', 'Fresh'),
  ('stock-mh0317', 'Aquatic'),
  ('stock-mh0318', 'Sweet'),
  ('stock-mh0318', 'Fresh'),
  ('stock-mh0319', 'Sweet'),
  ('stock-mh0319', 'Fresh'),
  ('stock-mh0320', 'Floral'),
  ('stock-mh0320', 'Sweet'),
  ('stock-mh0321', 'Floral'),
  ('stock-mh0321', 'Fresh'),
  ('stock-mh0322', 'Floral'),
  ('stock-mh0322', 'Fresh'),
  ('stock-mh0323', 'Floral'),
  ('stock-mh0323', 'Fresh'),
  ('stock-mh0324', 'Warm'),
  ('stock-mh0324', 'Floral'),
  ('stock-mh0325', 'Sweet'),
  ('stock-mh0325', 'Floral'),
  ('stock-mh0326', 'Sweet'),
  ('stock-mh0326', 'Floral'),
  ('stock-mh0327', 'Sweet'),
  ('stock-mh0327', 'Fresh'),
  ('stock-mh0328', 'Floral'),
  ('stock-mh0328', 'Warm'),
  ('stock-mh0329', 'Floral'),
  ('stock-mh0329', 'Warm'),
  ('stock-mh0330', 'Warm'),
  ('stock-mh0330', 'Sweet'),
  ('stock-mh0331', 'Sweet'),
  ('stock-mh0331', 'Warm'),
  ('stock-mh0332', 'Sweet'),
  ('stock-mh0332', 'Warm'),
  ('stock-mh0333', 'Floral'),
  ('stock-mh0333', 'Fresh'),
  ('stock-mh0334', 'Sweet'),
  ('stock-mh0334', 'Warm'),
  ('stock-nobc-ef785c17', 'Fresh'),
  ('stock-nobc-ef785c17', 'Aquatic'),
  ('stock-mh0335', 'Warm'),
  ('stock-mh0335', 'Sweet'),
  ('stock-mh0336', 'Fresh'),
  ('stock-mh0336', 'Floral'),
  ('stock-mh0337', 'Floral'),
  ('stock-mh0337', 'Fresh'),
  ('stock-mh0338', 'Fresh'),
  ('stock-mh0338', 'Floral'),
  ('stock-nobc-95bbd19b', 'Warm'),
  ('stock-nobc-95bbd19b', 'Floral'),
  ('stock-nobc-a0c4ce00', 'Floral'),
  ('stock-nobc-a0c4ce00', 'Sweet'),
  ('stock-nobc-45a93fdd', 'Floral'),
  ('stock-nobc-45a93fdd', 'Warm'),
  ('stock-mh0339', 'Fresh'),
  ('stock-mh0339', 'Floral'),
  ('stock-mh0340', 'Floral'),
  ('stock-mh0340', 'Fresh'),
  ('stock-mh0341', 'Fresh'),
  ('stock-mh0341', 'Floral'),
  ('stock-mh0342', 'Warm'),
  ('stock-mh0342', 'Floral'),
  ('stock-mh0343', 'Sweet'),
  ('stock-mh0343', 'Fresh'),
  ('stock-mh0344', 'Sweet'),
  ('stock-mh0344', 'Warm'),
  ('stock-mh0345', 'Floral'),
  ('stock-mh0345', 'Warm'),
  ('stock-mh0346', 'Sweet'),
  ('stock-mh0346', 'Floral')
) as vf(product_key, fam_name)
join public.products p on p.product_key = vf.product_key
join public.scent_families sf on sf.name = vf.fam_name
on conflict do nothing;

insert into public.product_import_rows
  (batch_id, source_sheet, source_row, source_url, original, normalized, validation_errors, review_status, product_id)
select b.id, r.source_sheet, r.source_row, r.source_url, r.original, r.normalized, r.validation_errors, r.review_status, p.id
from (values
  ('MAN', 2, null, '{"BARCODE":null,"BRAND":"AMOUAGE","FRAGRANCE":"INTERLUDE","prices":{"6ML":809,"12ML":1509,"30ML":919,"50ML":1459,"100ML":2779},"T_NAGAR_BALANCE":93,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-a63606c4","barcode":null,"proposed_inspired_title":"Inspired by Amouage Interlude","proposed_raw_title":"Amouage Interlude","audience":"men","variants":[{"sku":"MMP-NOBCB5F9E7-6ML","size_ml":6,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCB5F9E7-12ML","size_ml":12,"price_inr":1509,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCB5F9E7-30ML","size_ml":30,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-NOBCB5F9E7-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-NOBCB5F9E7-100ML","size_ml":100,"price_inr":2779,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-a63606c4'),
  ('MAN', 3, null, '{"BARCODE":null,"BRAND":"AMOUAGE","FRAGRANCE":"REFLECTION","prices":{"6ML":809,"12ML":1509,"30ML":919,"50ML":1459,"100ML":2779},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-f9793741","barcode":null,"proposed_inspired_title":"Inspired by Amouage Reflection","proposed_raw_title":"Amouage Reflection","audience":"men","variants":[{"sku":"MMP-NOBC7164ED-6ML","size_ml":6,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC7164ED-12ML","size_ml":12,"price_inr":1509,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC7164ED-30ML","size_ml":30,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-NOBC7164ED-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-NOBC7164ED-100ML","size_ml":100,"price_inr":2779,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-f9793741'),
  ('MAN', 4, null, '{"BARCODE":"MH0188","BRAND":"ARMAF","FRAGRANCE":"CLUB","prices":{"6ML":677,"12ML":1230,"30ML":737,"50ML":1181,"100ML":2125},"T_NAGAR_BALANCE":15,"MYPLORE_BALANCE":27}'::jsonb, '{"product_key":"stock-mh0188","barcode":"MH0188","proposed_inspired_title":"Inspired by Armaf Club","proposed_raw_title":"Armaf Club","audience":"men","variants":[{"sku":"MMP-MH0188-6ML","size_ml":6,"price_inr":677,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0188-12ML","size_ml":12,"price_inr":1230,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0188-30ML","size_ml":30,"price_inr":737,"hint":"edp_spray"},{"sku":"MMP-MH0188-50ML","size_ml":50,"price_inr":1181,"hint":"edp_spray"},{"sku":"MMP-MH0188-100ML","size_ml":100,"price_inr":2125,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0188'),
  ('MAN', 5, 'https://www.makemyperfumestore.com/products/azzaro-chrome-eau-de-parfum-100-ml/6', '{"BARCODE":"MH0189","BRAND":"AZZARO","FRAGRANCE":"CHROME","prices":{"6ML":489,"12ML":849,"30ML":579,"50ML":769,"100ML":1349},"T_NAGAR_BALANCE":141,"MYPLORE_BALANCE":45}'::jsonb, '{"product_key":"stock-mh0189","barcode":"MH0189","proposed_inspired_title":"Inspired by Azzaro Chrome","proposed_raw_title":"Azzaro Chrome","audience":"men","variants":[{"sku":"MMP-MH0189-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0189-12ML","size_ml":12,"price_inr":849,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0189-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0189-50ML","size_ml":50,"price_inr":769,"hint":"edp_spray"},{"sku":"MMP-MH0189-100ML","size_ml":100,"price_inr":1349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0189'),
  ('MAN', 6, 'https://www.makemyperfumestore.com/products/azzaro-wanted/137', '{"BARCODE":"MH0190","BRAND":"AZZARO","FRAGRANCE":"WANTED","prices":{"6ML":489,"12ML":849,"30ML":579,"50ML":819,"100ML":1449},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":-10}'::jsonb, '{"product_key":"stock-mh0190","barcode":"MH0190","proposed_inspired_title":"Inspired by Azzaro Wanted","proposed_raw_title":"Azzaro Wanted","audience":"men","variants":[{"sku":"MMP-MH0190-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0190-12ML","size_ml":12,"price_inr":849,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0190-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0190-50ML","size_ml":50,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-MH0190-100ML","size_ml":100,"price_inr":1449,"hint":"edp_spray"}]}'::jsonb, '[{"code":"negative_branch_balance","message":"Negative branch stock (T.NAGAR=0, MYPLORE=-10); clamped at 0."}]'::jsonb, 'flagged', 'stock-mh0190'),
  ('MAN', 7, null, '{"BARCODE":"MH0191","BRAND":"AZZARO","FRAGRANCE":"MOST WANTED","prices":{"6ML":589,"12ML":1059,"30ML":679,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":13,"MYPLORE_BALANCE":108}'::jsonb, '{"product_key":"stock-mh0191","barcode":"MH0191","proposed_inspired_title":"Inspired by Azzaro Most Wanted","proposed_raw_title":"Azzaro Most Wanted","audience":"men","variants":[{"sku":"MMP-MH0191-6ML","size_ml":6,"price_inr":589,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0191-12ML","size_ml":12,"price_inr":1059,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0191-30ML","size_ml":30,"price_inr":679,"hint":"edp_spray"},{"sku":"MMP-MH0191-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-MH0191-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0191'),
  ('MAN', 8, 'https://www.makemyperfumestore.com/products/bulgari-bvlgari-aqua-pour-homme-atlantiqve-100ml/10', '{"BARCODE":"MH0192","BRAND":"BULGARI","FRAGRANCE":"AQUA POUR HOMME","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":779,"100ML":1359},"T_NAGAR_BALANCE":51,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0192","barcode":"MH0192","proposed_inspired_title":"Inspired by Bulgari Aqua Pour Homme","proposed_raw_title":"Bulgari Aqua Pour Homme","audience":"men","variants":[{"sku":"MMP-MH0192-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0192-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0192-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0192-50ML","size_ml":50,"price_inr":779,"hint":"edp_spray"},{"sku":"MMP-MH0192-100ML","size_ml":100,"price_inr":1359,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0192'),
  ('MAN', 9, 'https://www.makemyperfumestore.com/products/bulgari-bvlgari-man-in-black-all-black-100-ml/39', '{"BARCODE":"MH0193","BRAND":"BULGARI","FRAGRANCE":"MEN IN BLACK","prices":{"6ML":499,"12ML":899,"30ML":599,"50ML":859,"100ML":1519},"T_NAGAR_BALANCE":80,"MYPLORE_BALANCE":42}'::jsonb, '{"product_key":"stock-mh0193","barcode":"MH0193","proposed_inspired_title":"Inspired by Bulgari Men in Black","proposed_raw_title":"Bulgari Men in Black","audience":"men","variants":[{"sku":"MMP-MH0193-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0193-12ML","size_ml":12,"price_inr":899,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0193-30ML","size_ml":30,"price_inr":599,"hint":"edp_spray"},{"sku":"MMP-MH0193-50ML","size_ml":50,"price_inr":859,"hint":"edp_spray"},{"sku":"MMP-MH0193-100ML","size_ml":100,"price_inr":1519,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0193'),
  ('MAN', 10, null, '{"BARCODE":"MH0194","BRAND":"BULGARI","FRAGRANCE":"AQUA MARINE","prices":{"6ML":469,"12ML":809,"30ML":809,"50ML":829,"100ML":1429},"T_NAGAR_BALANCE":46,"MYPLORE_BALANCE":62}'::jsonb, '{"product_key":"stock-mh0194","barcode":"MH0194","proposed_inspired_title":"Inspired by Bulgari Aqua Marine","proposed_raw_title":"Bulgari Aqua Marine","audience":"men","variants":[{"sku":"MMP-MH0194-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0194-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0194-30ML","size_ml":30,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0194-50ML","size_ml":50,"price_inr":829,"hint":"edp_spray"},{"sku":"MMP-MH0194-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0194'),
  ('MAN', 11, null, '{"BARCODE":"MH0195","BRAND":"BULGARI","FRAGRANCE":"WOOD ESSENCE","prices":{"6ML":579,"12ML":1039,"30ML":649,"50ML":1019,"100ML":1849},"T_NAGAR_BALANCE":85,"MYPLORE_BALANCE":101}'::jsonb, '{"product_key":"stock-mh0195","barcode":"MH0195","proposed_inspired_title":"Inspired by Bulgari Wood Essence","proposed_raw_title":"Bulgari Wood Essence","audience":"men","variants":[{"sku":"MMP-MH0195-6ML","size_ml":6,"price_inr":579,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0195-12ML","size_ml":12,"price_inr":1039,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0195-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-MH0195-50ML","size_ml":50,"price_inr":1019,"hint":"edp_spray"},{"sku":"MMP-MH0195-100ML","size_ml":100,"price_inr":1849,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0195'),
  ('MAN', 12, null, '{"BARCODE":"MH0196","BRAND":"BURBERRY","FRAGRANCE":"MR BURBERRY","prices":{"6ML":469,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":130,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0196","barcode":"MH0196","proposed_inspired_title":"Inspired by Burberry Mr Burberry","proposed_raw_title":"Burberry Mr Burberry","audience":"men","variants":[{"sku":"MMP-MH0196-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0196-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0196-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0196-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0196-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0196'),
  ('MAN', 13, null, '{"BARCODE":"MH0197","BRAND":"OFFER STOCK","FRAGRANCE":"6 VERAITY","prices":{"6ML":null,"12ML":null,"30ML":399,"50ML":null,"100ML":null},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0197","barcode":"MH0197","proposed_inspired_title":"Offer Bundle: 6 Variety Discovery Set","proposed_raw_title":"Offer Stock 6 Variety","audience":"men","variants":[{"sku":"MMP-MH0197-30ML","size_ml":30,"price_inr":399,"hint":"edp_spray"}]}'::jsonb, '[{"code":"bundle_row","message":"Bundle/offer stock row isolated as product_type=bundle."}]'::jsonb, 'flagged', 'stock-mh0197'),
  ('MAN', 14, null, '{"BARCODE":"MH0198","BRAND":"BURBERRY","FRAGRANCE":"WEEKEND","prices":{"6ML":459,"12ML":789,"30ML":519,"50ML":789,"100ML":1389},"T_NAGAR_BALANCE":66,"MYPLORE_BALANCE":80}'::jsonb, '{"product_key":"stock-mh0198","barcode":"MH0198","proposed_inspired_title":"Inspired by Burberry Weekend","proposed_raw_title":"Burberry Weekend","audience":"men","variants":[{"sku":"MMP-MH0198-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0198-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0198-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0198-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0198-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0198'),
  ('MAN', 15, null, '{"BARCODE":"MH0199","BRAND":"BYREDO","FRAGRANCE":"ROSE OF NO MANS LAND","prices":{"6ML":749,"12ML":1379,"30ML":839,"50ML":1269,"100ML":2349},"T_NAGAR_BALANCE":29,"MYPLORE_BALANCE":178}'::jsonb, '{"product_key":"stock-mh0199","barcode":"MH0199","proposed_inspired_title":"Inspired by Byredo Rose of No Mans Land","proposed_raw_title":"Byredo Rose of No Mans Land","audience":"men","variants":[{"sku":"MMP-MH0199-6ML","size_ml":6,"price_inr":749,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0199-12ML","size_ml":12,"price_inr":1379,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0199-30ML","size_ml":30,"price_inr":839,"hint":"edp_spray"},{"sku":"MMP-MH0199-50ML","size_ml":50,"price_inr":1269,"hint":"edp_spray"},{"sku":"MMP-MH0199-100ML","size_ml":100,"price_inr":2349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0199'),
  ('MAN', 16, null, '{"BARCODE":"MH0200","BRAND":"CALVIN KLEIN","FRAGRANCE":"ONE","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":789,"100ML":1369},"T_NAGAR_BALANCE":102,"MYPLORE_BALANCE":127}'::jsonb, '{"product_key":"stock-mh0200","barcode":"MH0200","proposed_inspired_title":"Inspired by Calvin Klein One","proposed_raw_title":"Calvin Klein One","audience":"men","variants":[{"sku":"MMP-MH0200-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0200-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0200-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0200-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0200-100ML","size_ml":100,"price_inr":1369,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0200'),
  ('MAN', 17, null, '{"BARCODE":"MH0201","BRAND":"CALVIN KLEIN","FRAGRANCE":"ETERNITY","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":789,"100ML":1369},"T_NAGAR_BALANCE":28,"MYPLORE_BALANCE":105}'::jsonb, '{"product_key":"stock-mh0201","barcode":"MH0201","proposed_inspired_title":"Inspired by Calvin Klein Eternity","proposed_raw_title":"Calvin Klein Eternity","audience":"men","variants":[{"sku":"MMP-MH0201-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0201-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0201-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0201-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0201-100ML","size_ml":100,"price_inr":1369,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0201'),
  ('MAN', 18, null, '{"BARCODE":"MH0202","BRAND":"CALVIN KLEIN","FRAGRANCE":"BE","prices":{"6ML":499,"12ML":839,"30ML":569,"50ML":849,"100ML":1429},"T_NAGAR_BALANCE":117,"MYPLORE_BALANCE":56}'::jsonb, '{"product_key":"stock-mh0202","barcode":"MH0202","proposed_inspired_title":"Inspired by Calvin Klein Be","proposed_raw_title":"Calvin Klein Be","audience":"men","variants":[{"sku":"MMP-MH0202-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0202-12ML","size_ml":12,"price_inr":839,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0202-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0202-50ML","size_ml":50,"price_inr":849,"hint":"edp_spray"},{"sku":"MMP-MH0202-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0202'),
  ('MAN', 19, null, '{"BARCODE":"MH0203","BRAND":"CAROLINA HERRERA","FRAGRANCE":"212NYC","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":769,"100ML":1349},"T_NAGAR_BALANCE":106,"MYPLORE_BALANCE":10}'::jsonb, '{"product_key":"stock-mh0203","barcode":"MH0203","proposed_inspired_title":"Inspired by Carolina Herrera 212nyc","proposed_raw_title":"Carolina Herrera 212nyc","audience":"men","variants":[{"sku":"MMP-MH0203-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0203-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0203-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0203-50ML","size_ml":50,"price_inr":769,"hint":"edp_spray"},{"sku":"MMP-MH0203-100ML","size_ml":100,"price_inr":1349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0203'),
  ('MAN', 20, null, '{"BARCODE":"MH0204","BRAND":"CAROLINA HERRERA","FRAGRANCE":"212SEXY","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":779,"100ML":1349},"T_NAGAR_BALANCE":250,"MYPLORE_BALANCE":51}'::jsonb, '{"product_key":"stock-mh0204","barcode":"MH0204","proposed_inspired_title":"Inspired by Carolina Herrera 212sexy","proposed_raw_title":"Carolina Herrera 212sexy","audience":"men","variants":[{"sku":"MMP-MH0204-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0204-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0204-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0204-50ML","size_ml":50,"price_inr":779,"hint":"edp_spray"},{"sku":"MMP-MH0204-100ML","size_ml":100,"price_inr":1349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0204'),
  ('MAN', 21, null, '{"BARCODE":"MH0205","BRAND":"CAROLINA HERRERA","FRAGRANCE":"VIP","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":779,"100ML":1359},"T_NAGAR_BALANCE":80,"MYPLORE_BALANCE":30}'::jsonb, '{"product_key":"stock-mh0205","barcode":"MH0205","proposed_inspired_title":"Inspired by Carolina Herrera VIP","proposed_raw_title":"Carolina Herrera VIP","audience":"men","variants":[{"sku":"MMP-MH0205-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0205-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0205-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0205-50ML","size_ml":50,"price_inr":779,"hint":"edp_spray"},{"sku":"MMP-MH0205-100ML","size_ml":100,"price_inr":1359,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0205'),
  ('MAN', 22, null, '{"BARCODE":"MH0206","BRAND":"CAROLINA HERRERA","FRAGRANCE":"BAD BOY","prices":{"6ML":529,"12ML":889,"30ML":599,"50ML":899,"100ML":1519},"T_NAGAR_BALANCE":96,"MYPLORE_BALANCE":57}'::jsonb, '{"product_key":"stock-mh0206","barcode":"MH0206","proposed_inspired_title":"Inspired by Carolina Herrera Bad Boy","proposed_raw_title":"Carolina Herrera Bad Boy","audience":"men","variants":[{"sku":"MMP-MH0206-6ML","size_ml":6,"price_inr":529,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0206-12ML","size_ml":12,"price_inr":889,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0206-30ML","size_ml":30,"price_inr":599,"hint":"edp_spray"},{"sku":"MMP-MH0206-50ML","size_ml":50,"price_inr":899,"hint":"edp_spray"},{"sku":"MMP-MH0206-100ML","size_ml":100,"price_inr":1519,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0206'),
  ('MAN', 23, null, '{"BARCODE":"MH0207","BRAND":"CHANEL","FRAGRANCE":"ALLURE HOMME SPORTS","prices":{"6ML":449,"12ML":789,"30ML":539,"50ML":769,"100ML":1329},"T_NAGAR_BALANCE":115,"MYPLORE_BALANCE":25}'::jsonb, '{"product_key":"stock-mh0207","barcode":"MH0207","proposed_inspired_title":"Inspired by Chanel Allure Homme Sports","proposed_raw_title":"Chanel Allure Homme Sports","audience":"men","variants":[{"sku":"MMP-MH0207-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0207-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0207-30ML","size_ml":30,"price_inr":539,"hint":"edp_spray"},{"sku":"MMP-MH0207-50ML","size_ml":50,"price_inr":769,"hint":"edp_spray"},{"sku":"MMP-MH0207-100ML","size_ml":100,"price_inr":1329,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0207'),
  ('MAN', 24, null, '{"BARCODE":"MH0208","BRAND":"CHANEL","FRAGRANCE":"BLEU DE CHANEL","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":789,"100ML":1369},"T_NAGAR_BALANCE":56,"MYPLORE_BALANCE":-10}'::jsonb, '{"product_key":"stock-mh0208","barcode":"MH0208","proposed_inspired_title":"Inspired by Chanel Bleu de Chanel","proposed_raw_title":"Chanel Bleu de Chanel","audience":"men","variants":[{"sku":"MMP-MH0208-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0208-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0208-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0208-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0208-100ML","size_ml":100,"price_inr":1369,"hint":"edp_spray"}]}'::jsonb, '[{"code":"negative_branch_balance","message":"Negative branch stock (T.NAGAR=56, MYPLORE=-10); clamped at 0."}]'::jsonb, 'flagged', 'stock-mh0208'),
  ('MAN', 25, null, '{"BARCODE":"MH0209","BRAND":"CHOPARD","FRAGRANCE":"OUD MALAKI","prices":{"6ML":509,"12ML":909,"30ML":579,"50ML":889,"100ML":1589},"T_NAGAR_BALANCE":2,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0209","barcode":"MH0209","proposed_inspired_title":"Inspired by Chopard Oud Malaki","proposed_raw_title":"Chopard Oud Malaki","audience":"men","variants":[{"sku":"MMP-MH0209-6ML","size_ml":6,"price_inr":509,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0209-12ML","size_ml":12,"price_inr":909,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0209-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0209-50ML","size_ml":50,"price_inr":889,"hint":"edp_spray"},{"sku":"MMP-MH0209-100ML","size_ml":100,"price_inr":1589,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0209'),
  ('MAN', 26, null, '{"BARCODE":"MH0210","BRAND":"CHRISTIAN DIOR","FRAGRANCE":"HOMME INTENSE","prices":{"6ML":469,"12ML":799,"30ML":549,"50ML":789,"100ML":1389},"T_NAGAR_BALANCE":181,"MYPLORE_BALANCE":98}'::jsonb, '{"product_key":"stock-mh0210","barcode":"MH0210","proposed_inspired_title":"Inspired by Christian Dior Homme Intense","proposed_raw_title":"Christian Dior Homme Intense","audience":"men","variants":[{"sku":"MMP-MH0210-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0210-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0210-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0210-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0210-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0210'),
  ('MAN', 27, null, '{"BARCODE":"MH0211","BRAND":"CHRISTIAN DIOR","FRAGRANCE":"SAUVAGE","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":779,"100ML":1379},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":110}'::jsonb, '{"product_key":"stock-mh0211","barcode":"MH0211","proposed_inspired_title":"Inspired by Christian Dior Sauvage","proposed_raw_title":"Christian Dior Sauvage","audience":"men","variants":[{"sku":"MMP-MH0211-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0211-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0211-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0211-50ML","size_ml":50,"price_inr":779,"hint":"edp_spray"},{"sku":"MMP-MH0211-100ML","size_ml":100,"price_inr":1379,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0211'),
  ('MAN', 28, null, '{"BARCODE":"MH0212","BRAND":"CHRISTIAN DIOR","FRAGRANCE":"SAUVAGE ELIXIR","prices":{"6ML":649,"12ML":1179,"30ML":749,"50ML":1099,"100ML":1999},"T_NAGAR_BALANCE":60,"MYPLORE_BALANCE":10}'::jsonb, '{"product_key":"stock-mh0212","barcode":"MH0212","proposed_inspired_title":"Inspired by Christian Dior Sauvage Elixir","proposed_raw_title":"Christian Dior Sauvage Elixir","audience":"men","variants":[{"sku":"MMP-MH0212-6ML","size_ml":6,"price_inr":649,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0212-12ML","size_ml":12,"price_inr":1179,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0212-30ML","size_ml":30,"price_inr":749,"hint":"edp_spray"},{"sku":"MMP-MH0212-50ML","size_ml":50,"price_inr":1099,"hint":"edp_spray"},{"sku":"MMP-MH0212-100ML","size_ml":100,"price_inr":1999,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0212'),
  ('MAN', 29, null, '{"BARCODE":"MH0215","BRAND":"CLINIQUE","FRAGRANCE":"HAPPY","prices":{"6ML":509,"12ML":889,"30ML":569,"50ML":889,"100ML":1589},"T_NAGAR_BALANCE":106,"MYPLORE_BALANCE":107}'::jsonb, '{"product_key":"stock-mh0215","barcode":"MH0215","proposed_inspired_title":"Inspired by Clinique Happy","proposed_raw_title":"Clinique Happy","audience":"men","variants":[{"sku":"MMP-MH0215-6ML","size_ml":6,"price_inr":509,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0215-12ML","size_ml":12,"price_inr":889,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0215-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0215-50ML","size_ml":50,"price_inr":889,"hint":"edp_spray"},{"sku":"MMP-MH0215-100ML","size_ml":100,"price_inr":1589,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0215'),
  ('MAN', 30, null, '{"BARCODE":null,"BRAND":"CR7","FRAGRANCE":"CR7","prices":{"6ML":589,"12ML":1059,"30ML":679,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":5,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-5ad46533","barcode":null,"proposed_inspired_title":"Inspired by CR7","proposed_raw_title":"CR7","audience":"men","variants":[{"sku":"MMP-NOBCD33CB5-6ML","size_ml":6,"price_inr":589,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCD33CB5-12ML","size_ml":12,"price_inr":1059,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCD33CB5-30ML","size_ml":30,"price_inr":679,"hint":"edp_spray"},{"sku":"MMP-NOBCD33CB5-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-NOBCD33CB5-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-5ad46533'),
  ('MAN', 31, null, '{"BARCODE":"MH0216","BRAND":"CREED","FRAGRANCE":"AVENTUS","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":769,"100ML":1349},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":120}'::jsonb, '{"product_key":"stock-mh0216","barcode":"MH0216","proposed_inspired_title":"Inspired by Creed Aventus","proposed_raw_title":"Creed Aventus","audience":"men","variants":[{"sku":"MMP-MH0216-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0216-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0216-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0216-50ML","size_ml":50,"price_inr":769,"hint":"edp_spray"},{"sku":"MMP-MH0216-100ML","size_ml":100,"price_inr":1349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0216'),
  ('MAN', 32, null, '{"BARCODE":"MH0217","BRAND":"CREED","FRAGRANCE":"MILLESIME IMPERIAL","prices":{"6ML":649,"12ML":1189,"30ML":739,"50ML":1099,"100ML":1999},"T_NAGAR_BALANCE":32,"MYPLORE_BALANCE":65}'::jsonb, '{"product_key":"stock-mh0217","barcode":"MH0217","proposed_inspired_title":"Inspired by Creed Millesime Imperial","proposed_raw_title":"Creed Millesime Imperial","audience":"men","variants":[{"sku":"MMP-MH0217-6ML","size_ml":6,"price_inr":649,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0217-12ML","size_ml":12,"price_inr":1189,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0217-30ML","size_ml":30,"price_inr":739,"hint":"edp_spray"},{"sku":"MMP-MH0217-50ML","size_ml":50,"price_inr":1099,"hint":"edp_spray"},{"sku":"MMP-MH0217-100ML","size_ml":100,"price_inr":1999,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0217'),
  ('MAN', 33, null, '{"BARCODE":"MH0218","BRAND":"CREED","FRAGRANCE":"SILVER MOUNTAIN WATER","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":769,"100ML":1339},"T_NAGAR_BALANCE":75,"MYPLORE_BALANCE":79}'::jsonb, '{"product_key":"stock-mh0218","barcode":"MH0218","proposed_inspired_title":"Inspired by Creed Silver Mountain Water","proposed_raw_title":"Creed Silver Mountain Water","audience":"men","variants":[{"sku":"MMP-MH0218-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0218-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0218-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0218-50ML","size_ml":50,"price_inr":769,"hint":"edp_spray"},{"sku":"MMP-MH0218-100ML","size_ml":100,"price_inr":1339,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0218'),
  ('MAN', 34, null, '{"BARCODE":"MH0219","BRAND":"DAVID OFF","FRAGRANCE":"COOL WATER","prices":{"6ML":549,"12ML":969,"30ML":639,"50ML":919,"100ML":1639},"T_NAGAR_BALANCE":135,"MYPLORE_BALANCE":188}'::jsonb, '{"product_key":"stock-mh0219","barcode":"MH0219","proposed_inspired_title":"Inspired by Davidoff Cool Water","proposed_raw_title":"Davidoff Cool Water","audience":"men","variants":[{"sku":"MMP-MH0219-6ML","size_ml":6,"price_inr":549,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0219-12ML","size_ml":12,"price_inr":969,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0219-30ML","size_ml":30,"price_inr":639,"hint":"edp_spray"},{"sku":"MMP-MH0219-50ML","size_ml":50,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-MH0219-100ML","size_ml":100,"price_inr":1639,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0219'),
  ('MAN', 35, null, '{"BARCODE":"MH0220","BRAND":"DAVID OFF","FRAGRANCE":"COOL WATER GAME","prices":{"6ML":459,"12ML":789,"30ML":519,"50ML":789,"100ML":1389},"T_NAGAR_BALANCE":138,"MYPLORE_BALANCE":84}'::jsonb, '{"product_key":"stock-mh0220","barcode":"MH0220","proposed_inspired_title":"Inspired by Davidoff Cool Water Game","proposed_raw_title":"Davidoff Cool Water Game","audience":"men","variants":[{"sku":"MMP-MH0220-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0220-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0220-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0220-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0220-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0220'),
  ('MAN', 36, null, '{"BARCODE":null,"BRAND":"DIOR","FRAGRANCE":"FAHRENHEIT","prices":{"6ML":789,"12ML":1439,"30ML":879,"50ML":1302,"100ML":2389},"T_NAGAR_BALANCE":55,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-848d30c1","barcode":null,"proposed_inspired_title":"Inspired by Dior Fahrenheit","proposed_raw_title":"Dior Fahrenheit","audience":"men","variants":[{"sku":"MMP-NOBC192FC1-6ML","size_ml":6,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC192FC1-12ML","size_ml":12,"price_inr":1439,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC192FC1-30ML","size_ml":30,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-NOBC192FC1-50ML","size_ml":50,"price_inr":1302,"hint":"edp_spray"},{"sku":"MMP-NOBC192FC1-100ML","size_ml":100,"price_inr":2389,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-848d30c1'),
  ('MAN', 37, null, '{"BARCODE":"MH0221","BRAND":"DIPTYQ","FRAGRANCE":"TAMDAO","prices":{"6ML":880,"12ML":1678,"30ML":929,"50ML":1554,"100ML":2925},"T_NAGAR_BALANCE":102,"MYPLORE_BALANCE":97}'::jsonb, '{"product_key":"stock-mh0221","barcode":"MH0221","proposed_inspired_title":"Inspired by Diptyque Tamdao","proposed_raw_title":"Diptyque Tamdao","audience":"men","variants":[{"sku":"MMP-MH0221-6ML","size_ml":6,"price_inr":880,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0221-12ML","size_ml":12,"price_inr":1678,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0221-30ML","size_ml":30,"price_inr":929,"hint":"edp_spray"},{"sku":"MMP-MH0221-50ML","size_ml":50,"price_inr":1554,"hint":"edp_spray"},{"sku":"MMP-MH0221-100ML","size_ml":100,"price_inr":2925,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0221'),
  ('MAN', 38, null, '{"BARCODE":"MH0213","BRAND":"DOLCE & GABBANA","FRAGRANCE":"K","prices":{"6ML":529,"12ML":949,"30ML":609,"50ML":939,"100ML":1679},"T_NAGAR_BALANCE":86,"MYPLORE_BALANCE":108}'::jsonb, '{"product_key":"stock-mh0213","barcode":"MH0213","proposed_inspired_title":"Inspired by Dolce & Gabbana K","proposed_raw_title":"Dolce & Gabbana K","audience":"men","variants":[{"sku":"MMP-MH0213-6ML","size_ml":6,"price_inr":529,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0213-12ML","size_ml":12,"price_inr":949,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0213-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0213-50ML","size_ml":50,"price_inr":939,"hint":"edp_spray"},{"sku":"MMP-MH0213-100ML","size_ml":100,"price_inr":1679,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0213'),
  ('MAN', 39, null, '{"BARCODE":"MH0214","BRAND":"DOLCE & GABBANA","FRAGRANCE":"VELVET DESERT OUD","prices":{"6ML":479,"12ML":839,"30ML":539,"50ML":839,"100ML":1479},"T_NAGAR_BALANCE":52,"MYPLORE_BALANCE":45}'::jsonb, '{"product_key":"stock-mh0214","barcode":"MH0214","proposed_inspired_title":"Inspired by Dolce & Gabbana Velvet Desert Oud","proposed_raw_title":"Dolce & Gabbana Velvet Desert Oud","audience":"men","variants":[{"sku":"MMP-MH0214-6ML","size_ml":6,"price_inr":479,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0214-12ML","size_ml":12,"price_inr":839,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0214-30ML","size_ml":30,"price_inr":539,"hint":"edp_spray"},{"sku":"MMP-MH0214-50ML","size_ml":50,"price_inr":839,"hint":"edp_spray"},{"sku":"MMP-MH0214-100ML","size_ml":100,"price_inr":1479,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0214'),
  ('MAN', 40, null, '{"BARCODE":"MH0222","BRAND":"DOLCE & GABBANA","FRAGRANCE":"LIGHT BLUE INTENSE","prices":{"6ML":499,"12ML":889,"30ML":599,"50ML":849,"100ML":1499},"T_NAGAR_BALANCE":215,"MYPLORE_BALANCE":74}'::jsonb, '{"product_key":"stock-mh0222","barcode":"MH0222","proposed_inspired_title":"Inspired by Dolce & Gabbana Light Blue Intense","proposed_raw_title":"Dolce & Gabbana Light Blue Intense","audience":"men","variants":[{"sku":"MMP-MH0222-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0222-12ML","size_ml":12,"price_inr":889,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0222-30ML","size_ml":30,"price_inr":599,"hint":"edp_spray"},{"sku":"MMP-MH0222-50ML","size_ml":50,"price_inr":849,"hint":"edp_spray"},{"sku":"MMP-MH0222-100ML","size_ml":100,"price_inr":1499,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0222'),
  ('MAN', 41, null, '{"BARCODE":"MH0223","BRAND":"DOLCE & GABBANA","FRAGRANCE":"THE ONE","prices":{"6ML":469,"12ML":819,"30ML":569,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":127,"MYPLORE_BALANCE":62}'::jsonb, '{"product_key":"stock-mh0223","barcode":"MH0223","proposed_inspired_title":"Inspired by Dolce & Gabbana The One","proposed_raw_title":"Dolce & Gabbana The One","audience":"men","variants":[{"sku":"MMP-MH0223-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0223-12ML","size_ml":12,"price_inr":819,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0223-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0223-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0223-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0223'),
  ('MAN', 42, null, '{"BARCODE":"MH0224","BRAND":"DUNHILL","FRAGRANCE":"DESIRE BLUE","prices":{"6ML":479,"12ML":829,"30ML":569,"50ML":799,"100ML":1419},"T_NAGAR_BALANCE":117,"MYPLORE_BALANCE":91}'::jsonb, '{"product_key":"stock-mh0224","barcode":"MH0224","proposed_inspired_title":"Inspired by Dunhill Desire Blue","proposed_raw_title":"Dunhill Desire Blue","audience":"men","variants":[{"sku":"MMP-MH0224-6ML","size_ml":6,"price_inr":479,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0224-12ML","size_ml":12,"price_inr":829,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0224-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0224-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0224-100ML","size_ml":100,"price_inr":1419,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0224'),
  ('MAN', 43, null, '{"BARCODE":"MH0225","BRAND":"DUNHILL","FRAGRANCE":"DERSIRE RED","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":779,"100ML":1379},"T_NAGAR_BALANCE":50,"MYPLORE_BALANCE":50}'::jsonb, '{"product_key":"stock-mh0225","barcode":"MH0225","proposed_inspired_title":"Inspired by Dunhill Desire Red","proposed_raw_title":"Dunhill Desire Red","audience":"men","variants":[{"sku":"MMP-MH0225-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0225-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0225-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0225-50ML","size_ml":50,"price_inr":779,"hint":"edp_spray"},{"sku":"MMP-MH0225-100ML","size_ml":100,"price_inr":1379,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0225'),
  ('MAN', 44, null, '{"BARCODE":"MH0226","BRAND":"DUNHILL","FRAGRANCE":"ICON","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":779,"100ML":1379},"T_NAGAR_BALANCE":115,"MYPLORE_BALANCE":110}'::jsonb, '{"product_key":"stock-mh0226","barcode":"MH0226","proposed_inspired_title":"Inspired by Dunhill Icon","proposed_raw_title":"Dunhill Icon","audience":"men","variants":[{"sku":"MMP-MH0226-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0226-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0226-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0226-50ML","size_ml":50,"price_inr":779,"hint":"edp_spray"},{"sku":"MMP-MH0226-100ML","size_ml":100,"price_inr":1379,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0226'),
  ('MAN', 45, null, '{"BARCODE":"MH0227","BRAND":"FENDI","FRAGRANCE":"LIFE ESSENCE","prices":{"6ML":589,"12ML":1059,"30ML":669,"50ML":1049,"100ML":1899},"T_NAGAR_BALANCE":21,"MYPLORE_BALANCE":105}'::jsonb, '{"product_key":"stock-mh0227","barcode":"MH0227","proposed_inspired_title":"Inspired by Fendi Life Essence","proposed_raw_title":"Fendi Life Essence","audience":"men","variants":[{"sku":"MMP-MH0227-6ML","size_ml":6,"price_inr":589,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0227-12ML","size_ml":12,"price_inr":1059,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0227-30ML","size_ml":30,"price_inr":669,"hint":"edp_spray"},{"sku":"MMP-MH0227-50ML","size_ml":50,"price_inr":1049,"hint":"edp_spray"},{"sku":"MMP-MH0227-100ML","size_ml":100,"price_inr":1899,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0227'),
  ('MAN', 46, null, '{"BARCODE":"MH0228","BRAND":"FERRARI","FRAGRANCE":"BLACK","prices":{"6ML":499,"12ML":899,"30ML":609,"50ML":859,"100ML":1539},"T_NAGAR_BALANCE":139,"MYPLORE_BALANCE":64}'::jsonb, '{"product_key":"stock-mh0228","barcode":"MH0228","proposed_inspired_title":"Inspired by Ferrari Black","proposed_raw_title":"Ferrari Black","audience":"men","variants":[{"sku":"MMP-MH0228-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0228-12ML","size_ml":12,"price_inr":899,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0228-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0228-50ML","size_ml":50,"price_inr":859,"hint":"edp_spray"},{"sku":"MMP-MH0228-100ML","size_ml":100,"price_inr":1539,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0228'),
  ('MAN', 47, null, '{"BARCODE":"MH0229","BRAND":"FERRARI","FRAGRANCE":"PASSION","prices":{"6ML":539,"12ML":969,"30ML":639,"50ML":919,"100ML":1649},"T_NAGAR_BALANCE":130,"MYPLORE_BALANCE":101}'::jsonb, '{"product_key":"stock-mh0229","barcode":"MH0229","proposed_inspired_title":"Inspired by Ferrari Passion","proposed_raw_title":"Ferrari Passion","audience":"men","variants":[{"sku":"MMP-MH0229-6ML","size_ml":6,"price_inr":539,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0229-12ML","size_ml":12,"price_inr":969,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0229-30ML","size_ml":30,"price_inr":639,"hint":"edp_spray"},{"sku":"MMP-MH0229-50ML","size_ml":50,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-MH0229-100ML","size_ml":100,"price_inr":1649,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0229'),
  ('MAN', 48, 'https://www.makemyperfumestore.com/products/giorgio-armani-acqua-di-gio-100ml/135', '{"BARCODE":"MH0230","BRAND":"GIORGIO ARMANI","FRAGRANCE":"ACQUA DI GIO","prices":{"6ML":449,"12ML":799,"30ML":549,"50ML":770,"100ML":1349},"T_NAGAR_BALANCE":123,"MYPLORE_BALANCE":170}'::jsonb, '{"product_key":"stock-mh0230","barcode":"MH0230","proposed_inspired_title":"Inspired by Giorgio Armani Acqua di Gio","proposed_raw_title":"Giorgio Armani Acqua di Gio","audience":"men","variants":[{"sku":"MMP-MH0230-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0230-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0230-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0230-50ML","size_ml":50,"price_inr":770,"hint":"edp_spray"},{"sku":"MMP-MH0230-100ML","size_ml":100,"price_inr":1349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0230'),
  ('MAN', 49, 'https://www.makemyperfumestore.com/products/giorgio-armani-acqua-di-gio-profumo-100ml/132', '{"BARCODE":"MH0231","BRAND":"GIORGIO ARMANI","FRAGRANCE":"PROFUMO","prices":{"6ML":459,"12ML":799,"30ML":549,"50ML":770,"100ML":1349},"T_NAGAR_BALANCE":145,"MYPLORE_BALANCE":87}'::jsonb, '{"product_key":"stock-mh0231","barcode":"MH0231","proposed_inspired_title":"Inspired by Giorgio Armani Profumo","proposed_raw_title":"Giorgio Armani Profumo","audience":"men","variants":[{"sku":"MMP-MH0231-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0231-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0231-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0231-50ML","size_ml":50,"price_inr":770,"hint":"edp_spray"},{"sku":"MMP-MH0231-100ML","size_ml":100,"price_inr":1349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0231'),
  ('MAN', 50, 'https://www.makemyperfumestore.com/products/giorgio-armani-acqua-di-gio-profundo-100ml/129', '{"BARCODE":"MH0232","BRAND":"GIORGIO ARMANI","FRAGRANCE":"PROFONDO","prices":{"6ML":570,"12ML":1019,"30ML":669,"50ML":959,"100ML":1739},"T_NAGAR_BALANCE":149,"MYPLORE_BALANCE":63}'::jsonb, '{"product_key":"stock-mh0232","barcode":"MH0232","proposed_inspired_title":"Inspired by Giorgio Armani Profondo","proposed_raw_title":"Giorgio Armani Profondo","audience":"men","variants":[{"sku":"MMP-MH0232-6ML","size_ml":6,"price_inr":570,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0232-12ML","size_ml":12,"price_inr":1019,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0232-30ML","size_ml":30,"price_inr":669,"hint":"edp_spray"},{"sku":"MMP-MH0232-50ML","size_ml":50,"price_inr":959,"hint":"edp_spray"},{"sku":"MMP-MH0232-100ML","size_ml":100,"price_inr":1739,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0232'),
  ('MAN', 51, null, '{"BARCODE":"MH0233","BRAND":"GIORGIO ARMANI","FRAGRANCE":"CODE ABSOLU","prices":{"6ML":529,"12ML":929,"30ML":619,"50ML":889,"100ML":1589},"T_NAGAR_BALANCE":176,"MYPLORE_BALANCE":60}'::jsonb, '{"product_key":"stock-mh0233","barcode":"MH0233","proposed_inspired_title":"Inspired by Giorgio Armani Code Absolu","proposed_raw_title":"Giorgio Armani Code Absolu","audience":"men","variants":[{"sku":"MMP-MH0233-6ML","size_ml":6,"price_inr":529,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0233-12ML","size_ml":12,"price_inr":929,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0233-30ML","size_ml":30,"price_inr":619,"hint":"edp_spray"},{"sku":"MMP-MH0233-50ML","size_ml":50,"price_inr":889,"hint":"edp_spray"},{"sku":"MMP-MH0233-100ML","size_ml":100,"price_inr":1589,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0233'),
  ('MAN', 52, 'https://www.makemyperfumestore.com/products/giorgio-armani-stronger-with-you-100ml/123', '{"BARCODE":"MH0234","BRAND":"GIORGIO ARMANI","FRAGRANCE":"STRONGER WITH YOU","prices":{"6ML":499,"12ML":899,"30ML":609,"50ML":869,"100ML":1539},"T_NAGAR_BALANCE":40,"MYPLORE_BALANCE":170}'::jsonb, '{"product_key":"stock-mh0234","barcode":"MH0234","proposed_inspired_title":"Inspired by Giorgio Armani Stronger With You","proposed_raw_title":"Giorgio Armani Stronger With You","audience":"men","variants":[{"sku":"MMP-MH0234-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0234-12ML","size_ml":12,"price_inr":899,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0234-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0234-50ML","size_ml":50,"price_inr":869,"hint":"edp_spray"},{"sku":"MMP-MH0234-100ML","size_ml":100,"price_inr":1539,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0234'),
  ('MAN', 53, null, '{"BARCODE":"MH0235","BRAND":"GIORGIO ARMANI","FRAGRANCE":"BLACK OUD PROFUMO","prices":{"6ML":479,"12ML":789,"30ML":549,"50ML":789,"100ML":1379},"T_NAGAR_BALANCE":24,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0235","barcode":"MH0235","proposed_inspired_title":"Inspired by Giorgio Armani Black Oud Profumo","proposed_raw_title":"Giorgio Armani Black Oud Profumo","audience":"men","variants":[{"sku":"MMP-MH0235-6ML","size_ml":6,"price_inr":479,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0235-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0235-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0235-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0235-100ML","size_ml":100,"price_inr":1379,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0235'),
  ('MAN', 54, 'https://www.makemyperfumestore.com/products/giorgio-armani-armani-prive-oud-royal-100ml/117', '{"BARCODE":"MH0236","BRAND":"GIORGIO ARMANI","FRAGRANCE":"PRIVE OUD ROYALE","prices":{"6ML":489,"12ML":860,"30ML":549,"50ML":859,"100ML":1519},"T_NAGAR_BALANCE":38,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0236","barcode":"MH0236","proposed_inspired_title":"Inspired by Giorgio Armani Prive Oud Royale","proposed_raw_title":"Giorgio Armani Prive Oud Royale","audience":"men","variants":[{"sku":"MMP-MH0236-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0236-12ML","size_ml":12,"price_inr":860,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0236-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0236-50ML","size_ml":50,"price_inr":859,"hint":"edp_spray"},{"sku":"MMP-MH0236-100ML","size_ml":100,"price_inr":1519,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0236'),
  ('MAN', 56, 'https://www.makemyperfumestore.com/products/givenchy-givenchy-pour-homme-blue-label-100ml/114', '{"BARCODE":"MH0237","BRAND":"GIVENCHEY","FRAGRANCE":"BLUE LABEL","prices":{"6ML":559,"12ML":999,"30ML":649,"50ML":949,"100ML":1699},"T_NAGAR_BALANCE":100,"MYPLORE_BALANCE":105}'::jsonb, '{"product_key":"stock-mh0237","barcode":"MH0237","proposed_inspired_title":"Inspired by Givenchy Blue Label","proposed_raw_title":"Givenchy Blue Label","audience":"men","variants":[{"sku":"MMP-MH0237-6ML","size_ml":6,"price_inr":559,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0237-12ML","size_ml":12,"price_inr":999,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0237-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-MH0237-50ML","size_ml":50,"price_inr":949,"hint":"edp_spray"},{"sku":"MMP-MH0237-100ML","size_ml":100,"price_inr":1699,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0237'),
  ('MAN', 57, 'https://www.makemyperfumestore.com/products/givenchy-gentleman-2017-100ml/111', '{"BARCODE":"MH0238","BRAND":"GIVENCHEY","FRAGRANCE":"GENTLEMEN","prices":{"6ML":509,"12ML":859,"30ML":579,"50ML":889,"100ML":1589},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0238","barcode":"MH0238","proposed_inspired_title":"Inspired by Givenchy Gentleman","proposed_raw_title":"Givenchy Gentleman","audience":"men","variants":[{"sku":"MMP-MH0238-6ML","size_ml":6,"price_inr":509,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0238-12ML","size_ml":12,"price_inr":859,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0238-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0238-50ML","size_ml":50,"price_inr":889,"hint":"edp_spray"},{"sku":"MMP-MH0238-100ML","size_ml":100,"price_inr":1589,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0238'),
  ('MAN', 58, 'https://www.makemyperfumestore.com/products/gucci-guilty-eau-100ml/108', '{"BARCODE":"MH0239","BRAND":"GUCCI","FRAGRANCE":"GUILTY","prices":{"6ML":499,"12ML":899,"30ML":609,"50ML":869,"100ML":1539},"T_NAGAR_BALANCE":130,"MYPLORE_BALANCE":85}'::jsonb, '{"product_key":"stock-mh0239","barcode":"MH0239","proposed_inspired_title":"Inspired by Gucci Guilty","proposed_raw_title":"Gucci Guilty","audience":"men","variants":[{"sku":"MMP-MH0239-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0239-12ML","size_ml":12,"price_inr":899,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0239-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0239-50ML","size_ml":50,"price_inr":869,"hint":"edp_spray"},{"sku":"MMP-MH0239-100ML","size_ml":100,"price_inr":1539,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0239'),
  ('MAN', 59, 'https://www.makemyperfumestore.com/products/gucci-oud-100ml/105', '{"BARCODE":"MH0240","BRAND":"GUCCI","FRAGRANCE":"OUD","prices":{"6ML":519,"12ML":919,"30ML":609,"50ML":879,"100ML":1539},"T_NAGAR_BALANCE":23,"MYPLORE_BALANCE":90}'::jsonb, '{"product_key":"stock-mh0240","barcode":"MH0240","proposed_inspired_title":"Inspired by Gucci Oud","proposed_raw_title":"Gucci Oud","audience":"men","variants":[{"sku":"MMP-MH0240-6ML","size_ml":6,"price_inr":519,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0240-12ML","size_ml":12,"price_inr":919,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0240-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0240-50ML","size_ml":50,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-MH0240-100ML","size_ml":100,"price_inr":1539,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0240'),
  ('MAN', 60, 'https://www.makemyperfumestore.com/products/gucci-the-voice-of-the-snake-eau-de-parfum-100ml/102', '{"BARCODE":"MH0241","BRAND":"GUCCI","FRAGRANCE":"VOICE OF THE SNAKE","prices":{"6ML":590,"12ML":1059,"30ML":679,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":18,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0241","barcode":"MH0241","proposed_inspired_title":"Inspired by Gucci Voice of The Snake","proposed_raw_title":"Gucci Voice of The Snake","audience":"men","variants":[{"sku":"MMP-MH0241-6ML","size_ml":6,"price_inr":590,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0241-12ML","size_ml":12,"price_inr":1059,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0241-30ML","size_ml":30,"price_inr":679,"hint":"edp_spray"},{"sku":"MMP-MH0241-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-MH0241-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0241'),
  ('MAN', 61, 'https://www.makemyperfumestore.com/products/gucci-gucci-guilty-intense-pour-homme-100ml/99', '{"BARCODE":"MH0242","BRAND":"GUCCI","FRAGRANCE":"GUITY INTENSE","prices":{"6ML":489,"12ML":879,"30ML":569,"50ML":879,"100ML":1559},"T_NAGAR_BALANCE":45,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0242","barcode":"MH0242","proposed_inspired_title":"Inspired by Gucci Guilty Intense","proposed_raw_title":"Gucci Guilty Intense","audience":"men","variants":[{"sku":"MMP-MH0242-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0242-12ML","size_ml":12,"price_inr":879,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0242-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0242-50ML","size_ml":50,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-MH0242-100ML","size_ml":100,"price_inr":1559,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0242'),
  ('MAN', 62, 'https://www.makemyperfumestore.com/products/hermes-terre-dhermes-pure-parfum-100ml/96', '{"BARCODE":"MH0243","BRAND":"HERMES","FRAGRANCE":"TERRE DE HERMES","prices":{"6ML":559,"12ML":999,"30ML":649,"50ML":949,"100ML":1699},"T_NAGAR_BALANCE":45,"MYPLORE_BALANCE":35}'::jsonb, '{"product_key":"stock-mh0243","barcode":"MH0243","proposed_inspired_title":"Inspired by Hermes Terre de Hermes","proposed_raw_title":"Hermes Terre de Hermes","audience":"men","variants":[{"sku":"MMP-MH0243-6ML","size_ml":6,"price_inr":559,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0243-12ML","size_ml":12,"price_inr":999,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0243-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-MH0243-50ML","size_ml":50,"price_inr":949,"hint":"edp_spray"},{"sku":"MMP-MH0243-100ML","size_ml":100,"price_inr":1699,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0243'),
  ('MAN', 63, null, '{"BARCODE":null,"BRAND":"HUGO BOSS","FRAGRANCE":"SCENT","prices":{"6ML":590,"12ML":1059,"30ML":679,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-nobc-bdf6b8ec","barcode":null,"proposed_inspired_title":"Inspired by Hugo Boss Scent","proposed_raw_title":"Hugo Boss Scent","audience":"men","variants":[{"sku":"MMP-NOBCE09273-6ML","size_ml":6,"price_inr":590,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCE09273-12ML","size_ml":12,"price_inr":1059,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCE09273-30ML","size_ml":30,"price_inr":679,"hint":"edp_spray"},{"sku":"MMP-NOBCE09273-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-NOBCE09273-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-bdf6b8ec'),
  ('MAN', 64, null, '{"BARCODE":"MH0244","BRAND":"HUGO BOSS","FRAGRANCE":"ORANGE MAN","prices":{"6ML":489,"12ML":849,"30ML":579,"50ML":819,"100ML":1449},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":120}'::jsonb, '{"product_key":"stock-mh0244","barcode":"MH0244","proposed_inspired_title":"Inspired by Hugo Boss Orange Man","proposed_raw_title":"Hugo Boss Orange Man","audience":"men","variants":[{"sku":"MMP-MH0244-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0244-12ML","size_ml":12,"price_inr":849,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0244-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0244-50ML","size_ml":50,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-MH0244-100ML","size_ml":100,"price_inr":1449,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0244'),
  ('MAN', 65, 'https://www.makemyperfumestore.com/products/hugo-boss-boss-bottled-night-100ml/93', '{"BARCODE":"MH0245","BRAND":"HUGO BOSS","FRAGRANCE":"BOTTLED NIGHT","prices":{"6ML":459,"12ML":789,"30ML":549,"50ML":789,"100ML":1389},"T_NAGAR_BALANCE":157,"MYPLORE_BALANCE":185}'::jsonb, '{"product_key":"stock-mh0245","barcode":"MH0245","proposed_inspired_title":"Inspired by Hugo Boss Bottled Night","proposed_raw_title":"Hugo Boss Bottled Night","audience":"men","variants":[{"sku":"MMP-MH0245-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0245-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0245-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0245-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0245-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0245'),
  ('MAN', 66, 'https://www.makemyperfumestore.com/products/hugo-boss-hugo-man-100ml/90', '{"BARCODE":"MH0246","BRAND":"HUGO BOSS","FRAGRANCE":"HUGO MAN","prices":{"6ML":449,"12ML":769,"30ML":549,"50ML":759,"100ML":1319},"T_NAGAR_BALANCE":137,"MYPLORE_BALANCE":115}'::jsonb, '{"product_key":"stock-mh0246","barcode":"MH0246","proposed_inspired_title":"Inspired by Hugo Boss Hugo Man","proposed_raw_title":"Hugo Boss Hugo Man","audience":"men","variants":[{"sku":"MMP-MH0246-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0246-12ML","size_ml":12,"price_inr":769,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0246-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0246-50ML","size_ml":50,"price_inr":759,"hint":"edp_spray"},{"sku":"MMP-MH0246-100ML","size_ml":100,"price_inr":1319,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0246'),
  ('MAN', 67, 'https://www.makemyperfumestore.com/products/issey-miyake-leau-dissey-pour-homme-100ml/87', '{"BARCODE":"MH0247","BRAND":"ISSEYMIYAKE","FRAGRANCE":"POUR HOMME","prices":{"6ML":539,"12ML":949,"30ML":629,"50ML":899,"100ML":1619},"T_NAGAR_BALANCE":73,"MYPLORE_BALANCE":65}'::jsonb, '{"product_key":"stock-mh0247","barcode":"MH0247","proposed_inspired_title":"Inspired by Issey Miyake Pour Homme","proposed_raw_title":"Issey Miyake Pour Homme","audience":"men","variants":[{"sku":"MMP-MH0247-6ML","size_ml":6,"price_inr":539,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0247-12ML","size_ml":12,"price_inr":949,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0247-30ML","size_ml":30,"price_inr":629,"hint":"edp_spray"},{"sku":"MMP-MH0247-50ML","size_ml":50,"price_inr":899,"hint":"edp_spray"},{"sku":"MMP-MH0247-100ML","size_ml":100,"price_inr":1619,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0247'),
  ('MAN', 68, 'https://www.makemyperfumestore.com/products/issey-miyake-leau-dissey-pour-homme-in-fragrance-100ml/84', '{"BARCODE":"MH0248","BRAND":"ISSEYMIYAKE","FRAGRANCE":"INTENSE","prices":{"6ML":479,"12ML":839,"30ML":539,"50ML":839,"100ML":1479},"T_NAGAR_BALANCE":112,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0248","barcode":"MH0248","proposed_inspired_title":"Inspired by Issey Miyake Intense","proposed_raw_title":"Issey Miyake Intense","audience":"men","variants":[{"sku":"MMP-MH0248-6ML","size_ml":6,"price_inr":479,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0248-12ML","size_ml":12,"price_inr":839,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0248-30ML","size_ml":30,"price_inr":539,"hint":"edp_spray"},{"sku":"MMP-MH0248-50ML","size_ml":50,"price_inr":839,"hint":"edp_spray"},{"sku":"MMP-MH0248-100ML","size_ml":100,"price_inr":1479,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0248'),
  ('MAN', 69, 'https://www.makemyperfumestore.com/products/jaquar-classic-black-100ml/75', '{"BARCODE":null,"BRAND":"JAGUAR","FRAGRANCE":"CLASSIC","prices":{"6ML":590,"12ML":1059,"30ML":679,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":71}'::jsonb, '{"product_key":"stock-nobc-f78e84d9","barcode":null,"proposed_inspired_title":"Inspired by Jaguar Classic","proposed_raw_title":"Jaguar Classic","audience":"men","variants":[{"sku":"MMP-NOBC9DB480-6ML","size_ml":6,"price_inr":590,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC9DB480-12ML","size_ml":12,"price_inr":1059,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC9DB480-30ML","size_ml":30,"price_inr":679,"hint":"edp_spray"},{"sku":"MMP-NOBC9DB480-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-NOBC9DB480-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-f78e84d9'),
  ('MAN', 70, 'https://www.makemyperfumestore.com/products/jean-paul-gaultier-ultra-male-100-ml/81', '{"BARCODE":"MH0249","BRAND":"JEAN PAUL GAULTIER","FRAGRANCE":"ULTRA MALE","prices":{"6ML":739,"12ML":1359,"30ML":819,"50ML":1239,"100ML":2289},"T_NAGAR_BALANCE":38,"MYPLORE_BALANCE":375}'::jsonb, '{"product_key":"stock-mh0249","barcode":"MH0249","proposed_inspired_title":"Inspired by Jean Paul Gaultier Ultra Male","proposed_raw_title":"Jean Paul Gaultier Ultra Male","audience":"men","variants":[{"sku":"MMP-MH0249-6ML","size_ml":6,"price_inr":739,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0249-12ML","size_ml":12,"price_inr":1359,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0249-30ML","size_ml":30,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-MH0249-50ML","size_ml":50,"price_inr":1239,"hint":"edp_spray"},{"sku":"MMP-MH0249-100ML","size_ml":100,"price_inr":2289,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0249'),
  ('MAN', 71, null, '{"BARCODE":"MH0250","BRAND":"JEAN PAUL GAULTIER","FRAGRANCE":"LE MALE LE","prices":{"6ML":569,"12ML":983,"30ML":631,"50ML":975,"100ML":1684},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":20}'::jsonb, '{"product_key":"stock-mh0250","barcode":"MH0250","proposed_inspired_title":"Inspired by Jean Paul Gaultier le Male le Parfum","proposed_raw_title":"Jean Paul Gaultier le Male le Parfum","audience":"men","variants":[{"sku":"MMP-MH0250-6ML","size_ml":6,"price_inr":569,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0250-12ML","size_ml":12,"price_inr":983,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0250-30ML","size_ml":30,"price_inr":631,"hint":"edp_spray"},{"sku":"MMP-MH0250-50ML","size_ml":50,"price_inr":975,"hint":"edp_spray"},{"sku":"MMP-MH0250-100ML","size_ml":100,"price_inr":1684,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0250'),
  ('MAN', 72, null, '{"BARCODE":null,"BRAND":"JEAN PAUL GAUTIER","FRAGRANCE":"LEMALE","prices":{"6ML":590,"12ML":1059,"30ML":679,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":160,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-nobc-3afa4379","barcode":null,"proposed_inspired_title":"Inspired by Jean Paul Gaultier le Male","proposed_raw_title":"Jean Paul Gaultier le Male","audience":"men","variants":[{"sku":"MMP-NOBCA61B13-6ML","size_ml":6,"price_inr":590,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCA61B13-12ML","size_ml":12,"price_inr":1059,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCA61B13-30ML","size_ml":30,"price_inr":679,"hint":"edp_spray"},{"sku":"MMP-NOBCA61B13-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-NOBCA61B13-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-3afa4379'),
  ('MAN', 73, 'https://www.makemyperfumestore.com/products/jimmy-choo-100ml/78', '{"BARCODE":"MH0252","BRAND":"JIMMY CHOO","FRAGRANCE":"CHOO","prices":{"6ML":519,"12ML":899,"30ML":609,"50ML":869,"100ML":1539},"T_NAGAR_BALANCE":83,"MYPLORE_BALANCE":105}'::jsonb, '{"product_key":"stock-mh0252","barcode":"MH0252","proposed_inspired_title":"Inspired by Jimmy Choo Choo","proposed_raw_title":"Jimmy Choo Choo","audience":"men","variants":[{"sku":"MMP-MH0252-6ML","size_ml":6,"price_inr":519,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0252-12ML","size_ml":12,"price_inr":899,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0252-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0252-50ML","size_ml":50,"price_inr":869,"hint":"edp_spray"},{"sku":"MMP-MH0252-100ML","size_ml":100,"price_inr":1539,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0252'),
  ('MAN', 74, null, '{"BARCODE":"MH0251","BRAND":"JPG","FRAGRANCE":"SCANDAL","prices":{"6ML":579,"12ML":999,"30ML":649,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":65,"MYPLORE_BALANCE":104}'::jsonb, '{"product_key":"stock-mh0251","barcode":"MH0251","proposed_inspired_title":"Inspired by Jpg Scandal","proposed_raw_title":"Jpg Scandal","audience":"men","variants":[{"sku":"MMP-MH0251-6ML","size_ml":6,"price_inr":579,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0251-12ML","size_ml":12,"price_inr":999,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0251-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-MH0251-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-MH0251-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0251'),
  ('MAN', 75, null, '{"BARCODE":"MH0253","BRAND":"KILLIAN","FRAGRANCE":"BLACK PHANTOM","prices":{"6ML":1236,"12ML":2348,"30ML":1266,"50ML":2210,"100ML":4331},"T_NAGAR_BALANCE":22,"MYPLORE_BALANCE":101}'::jsonb, '{"product_key":"stock-mh0253","barcode":"MH0253","proposed_inspired_title":"Inspired by Kilian Black Phantom","proposed_raw_title":"Kilian Black Phantom","audience":"men","variants":[{"sku":"MMP-MH0253-6ML","size_ml":6,"price_inr":1236,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0253-12ML","size_ml":12,"price_inr":2348,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0253-30ML","size_ml":30,"price_inr":1266,"hint":"edp_spray"},{"sku":"MMP-MH0253-50ML","size_ml":50,"price_inr":2210,"hint":"edp_spray"},{"sku":"MMP-MH0253-100ML","size_ml":100,"price_inr":4331,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0253'),
  ('MAN', 76, null, '{"BARCODE":"MH0254","BRAND":"KILLIAN","FRAGRANCE":"ANGLE SHARE","prices":{"6ML":945,"12ML":1823,"30ML":991,"50ML":1675,"100ML":3184},"T_NAGAR_BALANCE":55,"MYPLORE_BALANCE":205}'::jsonb, '{"product_key":"stock-mh0254","barcode":"MH0254","proposed_inspired_title":"Inspired by Kilian Angels Share","proposed_raw_title":"Kilian Angels Share","audience":"men","variants":[{"sku":"MMP-MH0254-6ML","size_ml":6,"price_inr":945,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0254-12ML","size_ml":12,"price_inr":1823,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0254-30ML","size_ml":30,"price_inr":991,"hint":"edp_spray"},{"sku":"MMP-MH0254-50ML","size_ml":50,"price_inr":1675,"hint":"edp_spray"},{"sku":"MMP-MH0254-100ML","size_ml":100,"price_inr":3184,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0254'),
  ('MAN', 77, null, '{"BARCODE":"MH0255","BRAND":"KILLIAN","FRAGRANCE":"INTOXICATED","prices":{"6ML":829,"12ML":1559,"30ML":879,"50ML":1459,"100ML":2709},"T_NAGAR_BALANCE":42,"MYPLORE_BALANCE":36}'::jsonb, '{"product_key":"stock-mh0255","barcode":"MH0255","proposed_inspired_title":"Inspired by Kilian Intoxicated","proposed_raw_title":"Kilian Intoxicated","audience":"men","variants":[{"sku":"MMP-MH0255-6ML","size_ml":6,"price_inr":829,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0255-12ML","size_ml":12,"price_inr":1559,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0255-30ML","size_ml":30,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-MH0255-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-MH0255-100ML","size_ml":100,"price_inr":2709,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0255'),
  ('MAN', 78, null, '{"BARCODE":"MH0256","BRAND":"LACOSTE","FRAGRANCE":"12.12. BLACK","prices":{"6ML":519,"12ML":899,"30ML":609,"50ML":869,"100ML":1539},"T_NAGAR_BALANCE":74,"MYPLORE_BALANCE":90}'::jsonb, '{"product_key":"stock-mh0256","barcode":"MH0256","proposed_inspired_title":"Inspired by Lacoste 12.12. Black","proposed_raw_title":"Lacoste 12.12. Black","audience":"men","variants":[{"sku":"MMP-MH0256-6ML","size_ml":6,"price_inr":519,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0256-12ML","size_ml":12,"price_inr":899,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0256-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0256-50ML","size_ml":50,"price_inr":869,"hint":"edp_spray"},{"sku":"MMP-MH0256-100ML","size_ml":100,"price_inr":1539,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0256'),
  ('MAN', 79, 'https://www.makemyperfumestore.com/products/lacoste-eau-de-lacoste-12-12-red-100ml/69', '{"BARCODE":"MH0257","BRAND":"LACOSTE","FRAGRANCE":"RED","prices":{"6ML":539,"12ML":969,"30ML":639,"50ML":919,"100ML":1649},"T_NAGAR_BALANCE":130,"MYPLORE_BALANCE":105}'::jsonb, '{"product_key":"stock-mh0257","barcode":"MH0257","proposed_inspired_title":"Inspired by Lacoste Red","proposed_raw_title":"Lacoste Red","audience":"men","variants":[{"sku":"MMP-MH0257-6ML","size_ml":6,"price_inr":539,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0257-12ML","size_ml":12,"price_inr":969,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0257-30ML","size_ml":30,"price_inr":639,"hint":"edp_spray"},{"sku":"MMP-MH0257-50ML","size_ml":50,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-MH0257-100ML","size_ml":100,"price_inr":1649,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0257'),
  ('MAN', 80, null, '{"BARCODE":"MH0258","BRAND":"LANCOME","FRAGRANCE":"OUD BOUTIQUE","prices":{"6ML":879,"12ML":1679,"30ML":929,"50ML":1549,"100ML":2919},"T_NAGAR_BALANCE":62,"MYPLORE_BALANCE":90}'::jsonb, '{"product_key":"stock-mh0258","barcode":"MH0258","proposed_inspired_title":"Inspired by Lancome Oud Boutique","proposed_raw_title":"Lancome Oud Boutique","audience":"men","variants":[{"sku":"MMP-MH0258-6ML","size_ml":6,"price_inr":879,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0258-12ML","size_ml":12,"price_inr":1679,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0258-30ML","size_ml":30,"price_inr":929,"hint":"edp_spray"},{"sku":"MMP-MH0258-50ML","size_ml":50,"price_inr":1549,"hint":"edp_spray"},{"sku":"MMP-MH0258-100ML","size_ml":100,"price_inr":2919,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0258'),
  ('MAN', 81, 'https://www.makemyperfumestore.com/products/louis-vitton-afternoon-swim-100ml/66', '{"BARCODE":"MH0259","BRAND":"LOUISE VUITTON","FRAGRANCE":"AFTERNOON SWIM","prices":{"6ML":749,"12ML":1379,"30ML":849,"50ML":1259,"100ML":2329},"T_NAGAR_BALANCE":8,"MYPLORE_BALANCE":120}'::jsonb, '{"product_key":"stock-mh0259","barcode":"MH0259","proposed_inspired_title":"Inspired by Louis Vuitton Afternoon Swim","proposed_raw_title":"Louis Vuitton Afternoon Swim","audience":"men","variants":[{"sku":"MMP-MH0259-6ML","size_ml":6,"price_inr":749,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0259-12ML","size_ml":12,"price_inr":1379,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0259-30ML","size_ml":30,"price_inr":849,"hint":"edp_spray"},{"sku":"MMP-MH0259-50ML","size_ml":50,"price_inr":1259,"hint":"edp_spray"},{"sku":"MMP-MH0259-100ML","size_ml":100,"price_inr":2329,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0259'),
  ('MAN', 82, 'https://www.makemyperfumestore.com/products/louis-vuitton-ombre-nomade-100ml/63', '{"BARCODE":"MH0260","BRAND":"LOUISE VUITTON","FRAGRANCE":"OMBRE NOMADE","prices":{"6ML":719,"12ML":1319,"30ML":809,"50ML":1199,"100ML":2229},"T_NAGAR_BALANCE":73,"MYPLORE_BALANCE":22}'::jsonb, '{"product_key":"stock-mh0260","barcode":"MH0260","proposed_inspired_title":"Inspired by Louis Vuitton Ombre Nomade","proposed_raw_title":"Louis Vuitton Ombre Nomade","audience":"men","variants":[{"sku":"MMP-MH0260-6ML","size_ml":6,"price_inr":719,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0260-12ML","size_ml":12,"price_inr":1319,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0260-30ML","size_ml":30,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0260-50ML","size_ml":50,"price_inr":1199,"hint":"edp_spray"},{"sku":"MMP-MH0260-100ML","size_ml":100,"price_inr":2229,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0260'),
  ('MAN', 83, null, '{"BARCODE":null,"BRAND":"LOUISE VUITTON","FRAGRANCE":"IMAGINATION","prices":{"6ML":1649,"12ML":3219,"30ML":1659,"50ML":2969,"100ML":5959},"T_NAGAR_BALANCE":88,"MYPLORE_BALANCE":45}'::jsonb, '{"product_key":"stock-nobc-4322809f","barcode":null,"proposed_inspired_title":"Inspired by Louis Vuitton Imagination","proposed_raw_title":"Louis Vuitton Imagination","audience":"men","variants":[{"sku":"MMP-NOBCBE5CC3-6ML","size_ml":6,"price_inr":1649,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCBE5CC3-12ML","size_ml":12,"price_inr":3219,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCBE5CC3-30ML","size_ml":30,"price_inr":1659,"hint":"edp_spray"},{"sku":"MMP-NOBCBE5CC3-50ML","size_ml":50,"price_inr":2969,"hint":"edp_spray"},{"sku":"MMP-NOBCBE5CC3-100ML","size_ml":100,"price_inr":5959,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-4322809f'),
  ('MAN', 84, null, '{"BARCODE":null,"BRAND":"LOUISE VUITTON","FRAGRANCE":"PACIFIC CHILL","prices":{"6ML":1649,"12ML":3219,"30ML":1659,"50ML":2969,"100ML":5959},"T_NAGAR_BALANCE":90,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-ddc27373","barcode":null,"proposed_inspired_title":"Inspired by Louis Vuitton Pacific Chill","proposed_raw_title":"Louis Vuitton Pacific Chill","audience":"men","variants":[{"sku":"MMP-NOBC087624-6ML","size_ml":6,"price_inr":1649,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC087624-12ML","size_ml":12,"price_inr":3219,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC087624-30ML","size_ml":30,"price_inr":1659,"hint":"edp_spray"},{"sku":"MMP-NOBC087624-50ML","size_ml":50,"price_inr":2969,"hint":"edp_spray"},{"sku":"MMP-NOBC087624-100ML","size_ml":100,"price_inr":5959,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-ddc27373'),
  ('MAN', 85, 'https://www.makemyperfumestore.com/products/maison-francis-kurdjian-baccarat-rouge-540-100-ml/60', '{"BARCODE":"MH0261","BRAND":"MAISON FRANCIS KURKDJIAN","FRAGRANCE":"BACCART ROUGE 540","prices":{"6ML":599,"12ML":1109,"30ML":699,"50ML":1029,"100ML":1869},"T_NAGAR_BALANCE":151,"MYPLORE_BALANCE":40}'::jsonb, '{"product_key":"stock-mh0261","barcode":"MH0261","proposed_inspired_title":"Inspired by Maison Francis Kurkdjian Baccarat Rouge 540","proposed_raw_title":"Maison Francis Kurkdjian Baccarat Rouge 540","audience":"men","variants":[{"sku":"MMP-MH0261-6ML","size_ml":6,"price_inr":599,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0261-12ML","size_ml":12,"price_inr":1109,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0261-30ML","size_ml":30,"price_inr":699,"hint":"edp_spray"},{"sku":"MMP-MH0261-50ML","size_ml":50,"price_inr":1029,"hint":"edp_spray"},{"sku":"MMP-MH0261-100ML","size_ml":100,"price_inr":1869,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0261'),
  ('MAN', 86, 'https://www.makemyperfumestore.com/products/mancera-red-tobacco-100-ml/57', '{"BARCODE":"MH0262","BRAND":"MANCERA","FRAGRANCE":"RED TOBACCO","prices":{"6ML":639,"12ML":1159,"30ML":729,"50ML":1069,"100ML":1949},"T_NAGAR_BALANCE":63,"MYPLORE_BALANCE":145}'::jsonb, '{"product_key":"stock-mh0262","barcode":"MH0262","proposed_inspired_title":"Inspired by Mancera Red Tobacco","proposed_raw_title":"Mancera Red Tobacco","audience":"men","variants":[{"sku":"MMP-MH0262-6ML","size_ml":6,"price_inr":639,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0262-12ML","size_ml":12,"price_inr":1159,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0262-30ML","size_ml":30,"price_inr":729,"hint":"edp_spray"},{"sku":"MMP-MH0262-50ML","size_ml":50,"price_inr":1069,"hint":"edp_spray"},{"sku":"MMP-MH0262-100ML","size_ml":100,"price_inr":1949,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0262'),
  ('MAN', 87, 'https://www.makemyperfumestore.com/products/mancera-roses-vanille-100-ml/54', '{"BARCODE":"MH0263","BRAND":"MANCERA","FRAGRANCE":"ROSES VANILLA","prices":{"6ML":599,"12ML":1089,"30ML":689,"50ML":1019,"100ML":1839},"T_NAGAR_BALANCE":106,"MYPLORE_BALANCE":220}'::jsonb, '{"product_key":"stock-mh0263","barcode":"MH0263","proposed_inspired_title":"Inspired by Mancera Roses Vanilla","proposed_raw_title":"Mancera Roses Vanilla","audience":"men","variants":[{"sku":"MMP-MH0263-6ML","size_ml":6,"price_inr":599,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0263-12ML","size_ml":12,"price_inr":1089,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0263-30ML","size_ml":30,"price_inr":689,"hint":"edp_spray"},{"sku":"MMP-MH0263-50ML","size_ml":50,"price_inr":1019,"hint":"edp_spray"},{"sku":"MMP-MH0263-100ML","size_ml":100,"price_inr":1839,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0263'),
  ('MAN', 88, 'https://www.makemyperfumestore.com/products/mercedes-benz-man-100-ml/51', '{"BARCODE":"MH0264","BRAND":"MERCEDES BENZ","FRAGRANCE":"MEN","prices":{"6ML":510,"12ML":909,"30ML":579,"50ML":889,"100ML":1609},"T_NAGAR_BALANCE":146,"MYPLORE_BALANCE":122}'::jsonb, '{"product_key":"stock-mh0264","barcode":"MH0264","proposed_inspired_title":"Inspired by Mercedes Benz Men","proposed_raw_title":"Mercedes Benz Men","audience":"men","variants":[{"sku":"MMP-MH0264-6ML","size_ml":6,"price_inr":510,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0264-12ML","size_ml":12,"price_inr":909,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0264-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0264-50ML","size_ml":50,"price_inr":889,"hint":"edp_spray"},{"sku":"MMP-MH0264-100ML","size_ml":100,"price_inr":1609,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0264'),
  ('MAN', 89, 'https://www.makemyperfumestore.com/products/montblanc-emblem-100-ml/48', '{"BARCODE":"MH0265","BRAND":"MONTBLAC","FRAGRANCE":"EMBLEM","prices":{"6ML":499,"12ML":899,"30ML":609,"50ML":869,"100ML":1539},"T_NAGAR_BALANCE":210,"MYPLORE_BALANCE":28}'::jsonb, '{"product_key":"stock-mh0265","barcode":"MH0265","proposed_inspired_title":"Inspired by Montblanc Emblem","proposed_raw_title":"Montblanc Emblem","audience":"men","variants":[{"sku":"MMP-MH0265-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0265-12ML","size_ml":12,"price_inr":899,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0265-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0265-50ML","size_ml":50,"price_inr":869,"hint":"edp_spray"},{"sku":"MMP-MH0265-100ML","size_ml":100,"price_inr":1539,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0265'),
  ('MAN', 90, 'https://www.makemyperfumestore.com/products/montblanc-explorer-100ml/45', '{"BARCODE":"MH0266","BRAND":"MONTBLAC","FRAGRANCE":"EXPLOPER","prices":{"6ML":819,"12ML":1519,"30ML":909,"50ML":1370,"100ML":2549},"T_NAGAR_BALANCE":20,"MYPLORE_BALANCE":66}'::jsonb, '{"product_key":"stock-mh0266","barcode":"MH0266","proposed_inspired_title":"Inspired by Montblanc Explorer","proposed_raw_title":"Montblanc Explorer","audience":"men","variants":[{"sku":"MMP-MH0266-6ML","size_ml":6,"price_inr":819,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0266-12ML","size_ml":12,"price_inr":1519,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0266-30ML","size_ml":30,"price_inr":909,"hint":"edp_spray"},{"sku":"MMP-MH0266-50ML","size_ml":50,"price_inr":1370,"hint":"edp_spray"},{"sku":"MMP-MH0266-100ML","size_ml":100,"price_inr":2549,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0266'),
  ('MAN', 91, 'https://www.makemyperfumestore.com/products/montblanc-legend-100-ml/42', '{"BARCODE":"MH0267","BRAND":"MONTBLAC","FRAGRANCE":"LEGEND","prices":{"6ML":539,"12ML":969,"30ML":639,"50ML":919,"100ML":1639},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":150}'::jsonb, '{"product_key":"stock-mh0267","barcode":"MH0267","proposed_inspired_title":"Inspired by Montblanc Legend","proposed_raw_title":"Montblanc Legend","audience":"men","variants":[{"sku":"MMP-MH0267-6ML","size_ml":6,"price_inr":539,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0267-12ML","size_ml":12,"price_inr":969,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0267-30ML","size_ml":30,"price_inr":639,"hint":"edp_spray"},{"sku":"MMP-MH0267-50ML","size_ml":50,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-MH0267-100ML","size_ml":100,"price_inr":1639,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0267'),
  ('MAN', 92, 'https://www.makemyperfumestore.com/products/moschino-toy-boy-100-ml/37', '{"BARCODE":"MH0268","BRAND":"MOCHINO","FRAGRANCE":"TOY BOY","prices":{"6ML":523,"12ML":939,"30ML":639,"50ML":929,"100ML":1659},"T_NAGAR_BALANCE":100,"MYPLORE_BALANCE":95}'::jsonb, '{"product_key":"stock-mh0268","barcode":"MH0268","proposed_inspired_title":"Inspired by Moschino Toy Boy","proposed_raw_title":"Moschino Toy Boy","audience":"men","variants":[{"sku":"MMP-MH0268-6ML","size_ml":6,"price_inr":523,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0268-12ML","size_ml":12,"price_inr":939,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0268-30ML","size_ml":30,"price_inr":639,"hint":"edp_spray"},{"sku":"MMP-MH0268-50ML","size_ml":50,"price_inr":929,"hint":"edp_spray"},{"sku":"MMP-MH0268-100ML","size_ml":100,"price_inr":1659,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0268'),
  ('MAN', 93, 'https://www.makemyperfumestore.com/products/nasomatto-black-afgano-100-ml/34', '{"BARCODE":"MH0269","BRAND":"NASOMATTO","FRAGRANCE":"BLACK AFGANO","prices":{"6ML":539,"12ML":970,"30ML":649,"50ML":959,"100ML":1719},"T_NAGAR_BALANCE":33,"MYPLORE_BALANCE":30}'::jsonb, '{"product_key":"stock-mh0269","barcode":"MH0269","proposed_inspired_title":"Inspired by Nasomatto Black Afgano","proposed_raw_title":"Nasomatto Black Afgano","audience":"men","variants":[{"sku":"MMP-MH0269-6ML","size_ml":6,"price_inr":539,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0269-12ML","size_ml":12,"price_inr":970,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0269-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-MH0269-50ML","size_ml":50,"price_inr":959,"hint":"edp_spray"},{"sku":"MMP-MH0269-100ML","size_ml":100,"price_inr":1719,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0269'),
  ('MAN', 94, 'https://www.makemyperfumestore.com/products/paco-rabanne-black-xs-100-ml/31', '{"BARCODE":"MH0270","BRAND":"PACO RABANNE","FRAGRANCE":"BLACK XS","prices":{"6ML":549,"12ML":789,"30ML":509,"50ML":789,"100ML":1389},"T_NAGAR_BALANCE":105,"MYPLORE_BALANCE":35}'::jsonb, '{"product_key":"stock-mh0270","barcode":"MH0270","proposed_inspired_title":"Inspired by Paco Rabanne Black Xs","proposed_raw_title":"Paco Rabanne Black Xs","audience":"men","variants":[{"sku":"MMP-MH0270-6ML","size_ml":6,"price_inr":549,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0270-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0270-30ML","size_ml":30,"price_inr":509,"hint":"edp_spray"},{"sku":"MMP-MH0270-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0270-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0270'),
  ('MAN', 95, null, '{"BARCODE":"MH0271","BRAND":"PACO RABANNE","FRAGRANCE":"INVCTUS","prices":{"6ML":449,"12ML":779,"30ML":509,"50ML":779,"100ML":1369},"T_NAGAR_BALANCE":72,"MYPLORE_BALANCE":117}'::jsonb, '{"product_key":"stock-mh0271","barcode":"MH0271","proposed_inspired_title":"Inspired by Paco Rabanne Invictus","proposed_raw_title":"Paco Rabanne Invictus","audience":"men","variants":[{"sku":"MMP-MH0271-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0271-12ML","size_ml":12,"price_inr":779,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0271-30ML","size_ml":30,"price_inr":509,"hint":"edp_spray"},{"sku":"MMP-MH0271-50ML","size_ml":50,"price_inr":779,"hint":"edp_spray"},{"sku":"MMP-MH0271-100ML","size_ml":100,"price_inr":1369,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0271'),
  ('MAN', 96, null, '{"BARCODE":"MH0272","BRAND":"PACO RABANNE","FRAGRANCE":"ONE MILLION","prices":{"6ML":459,"12ML":789,"30ML":519,"50ML":799,"100ML":1389},"T_NAGAR_BALANCE":169,"MYPLORE_BALANCE":170}'::jsonb, '{"product_key":"stock-mh0272","barcode":"MH0272","proposed_inspired_title":"Inspired by Paco Rabanne One Million","proposed_raw_title":"Paco Rabanne One Million","audience":"men","variants":[{"sku":"MMP-MH0272-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0272-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0272-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0272-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0272-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0272'),
  ('MAN', 97, 'https://www.makemyperfumestore.com/products/1-million-lucky-100-ml/25', '{"BARCODE":"MH0273","BRAND":"PACO RABANNE","FRAGRANCE":"ONE MILLION LUCKY","prices":{"6ML":519,"12ML":919,"30ML":589,"50ML":909,"100ML":1629},"T_NAGAR_BALANCE":64,"MYPLORE_BALANCE":105}'::jsonb, '{"product_key":"stock-mh0273","barcode":"MH0273","proposed_inspired_title":"Inspired by Paco Rabanne One Million Lucky","proposed_raw_title":"Paco Rabanne One Million Lucky","audience":"men","variants":[{"sku":"MMP-MH0273-6ML","size_ml":6,"price_inr":519,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0273-12ML","size_ml":12,"price_inr":919,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0273-30ML","size_ml":30,"price_inr":589,"hint":"edp_spray"},{"sku":"MMP-MH0273-50ML","size_ml":50,"price_inr":909,"hint":"edp_spray"},{"sku":"MMP-MH0273-100ML","size_ml":100,"price_inr":1629,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0273'),
  ('MAN', 98, 'https://www.makemyperfumestore.com/products/1-million-prive-100-ml/22', '{"BARCODE":"MH0274","BRAND":"PACO RABANNE","FRAGRANCE":"ONE MILLION PRIVE","prices":{"6ML":459,"12ML":809,"30ML":529,"50ML":810,"100ML":1429},"T_NAGAR_BALANCE":156,"MYPLORE_BALANCE":102}'::jsonb, '{"product_key":"stock-mh0274","barcode":"MH0274","proposed_inspired_title":"Inspired by Paco Rabanne One Million Prive","proposed_raw_title":"Paco Rabanne One Million Prive","audience":"men","variants":[{"sku":"MMP-MH0274-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0274-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0274-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0274-50ML","size_ml":50,"price_inr":810,"hint":"edp_spray"},{"sku":"MMP-MH0274-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0274'),
  ('MAN', 99, null, '{"BARCODE":null,"BRAND":"PACO RABANNE","FRAGRANCE":"ONE MILLION ELIXIR","prices":{"6ML":719,"12ML":1319,"30ML":809,"50ML":1199,"100ML":2229},"T_NAGAR_BALANCE":100,"MYPLORE_BALANCE":71}'::jsonb, '{"product_key":"stock-nobc-41239083","barcode":null,"proposed_inspired_title":"Inspired by Paco Rabanne One Million Elixir","proposed_raw_title":"Paco Rabanne One Million Elixir","audience":"men","variants":[{"sku":"MMP-NOBCF4CD40-6ML","size_ml":6,"price_inr":719,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCF4CD40-12ML","size_ml":12,"price_inr":1319,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCF4CD40-30ML","size_ml":30,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-NOBCF4CD40-50ML","size_ml":50,"price_inr":1199,"hint":"edp_spray"},{"sku":"MMP-NOBCF4CD40-100ML","size_ml":100,"price_inr":2229,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-41239083'),
  ('MAN', 100, null, '{"BARCODE":"MH0275","BRAND":"PARFUM DE MARLEY","FRAGRANCE":"PEGASUS","prices":{"6ML":722,"12ML":1329,"30ML":780,"50ML":1263,"100ML":2302},"T_NAGAR_BALANCE":21,"MYPLORE_BALANCE":89}'::jsonb, '{"product_key":"stock-mh0275","barcode":"MH0275","proposed_inspired_title":"Inspired by Parfums de Marly Pegasus","proposed_raw_title":"Parfums de Marly Pegasus","audience":"men","variants":[{"sku":"MMP-MH0275-6ML","size_ml":6,"price_inr":722,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0275-12ML","size_ml":12,"price_inr":1329,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0275-30ML","size_ml":30,"price_inr":780,"hint":"edp_spray"},{"sku":"MMP-MH0275-50ML","size_ml":50,"price_inr":1263,"hint":"edp_spray"},{"sku":"MMP-MH0275-100ML","size_ml":100,"price_inr":2302,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0275'),
  ('MAN', 101, null, '{"BARCODE":"MH0276","BRAND":"PARFUM DE MARLEY","FRAGRANCE":"HEROD","prices":{"6ML":1030,"12ML":1915,"30ML":1072,"50ML":1832,"100ML":3520},"T_NAGAR_BALANCE":29,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0276","barcode":"MH0276","proposed_inspired_title":"Inspired by Parfums de Marly Herod","proposed_raw_title":"Parfums de Marly Herod","audience":"men","variants":[{"sku":"MMP-MH0276-6ML","size_ml":6,"price_inr":1030,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0276-12ML","size_ml":12,"price_inr":1915,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0276-30ML","size_ml":30,"price_inr":1072,"hint":"edp_spray"},{"sku":"MMP-MH0276-50ML","size_ml":50,"price_inr":1832,"hint":"edp_spray"},{"sku":"MMP-MH0276-100ML","size_ml":100,"price_inr":3520,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0276'),
  ('MAN', 102, null, '{"BARCODE":"MH0277","BRAND":"PARFUM DE MARLEY","FRAGRANCE":"LAYTON","prices":{"6ML":722,"12ML":1329,"30ML":780,"50ML":1263,"100ML":2302},"T_NAGAR_BALANCE":11,"MYPLORE_BALANCE":102}'::jsonb, '{"product_key":"stock-mh0277","barcode":"MH0277","proposed_inspired_title":"Inspired by Parfums de Marly Layton","proposed_raw_title":"Parfums de Marly Layton","audience":"men","variants":[{"sku":"MMP-MH0277-6ML","size_ml":6,"price_inr":722,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0277-12ML","size_ml":12,"price_inr":1329,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0277-30ML","size_ml":30,"price_inr":780,"hint":"edp_spray"},{"sku":"MMP-MH0277-50ML","size_ml":50,"price_inr":1263,"hint":"edp_spray"},{"sku":"MMP-MH0277-100ML","size_ml":100,"price_inr":2302,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0277'),
  ('MAN', 103, 'https://www.makemyperfumestore.com/products/prada-i-homme-100-ml/16', '{"BARCODE":"MH0278","BRAND":"PRADA","FRAGRANCE":"L HOMME","prices":{"6ML":789,"12ML":1469,"30ML":889,"50ML":1429,"100ML":2659},"T_NAGAR_BALANCE":100,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0278","barcode":"MH0278","proposed_inspired_title":"Inspired by Prada L''homme","proposed_raw_title":"Prada L''homme","audience":"men","variants":[{"sku":"MMP-MH0278-6ML","size_ml":6,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0278-12ML","size_ml":12,"price_inr":1469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0278-30ML","size_ml":30,"price_inr":889,"hint":"edp_spray"},{"sku":"MMP-MH0278-50ML","size_ml":50,"price_inr":1429,"hint":"edp_spray"},{"sku":"MMP-MH0278-100ML","size_ml":100,"price_inr":2659,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0278'),
  ('MAN', 104, 'https://www.makemyperfumestore.com/products/i-homme-intense-100-ml/19', '{"BARCODE":"MH0279","BRAND":"PRADA","FRAGRANCE":"L HOMME INTENSE","prices":{"6ML":789,"12ML":1469,"30ML":889,"50ML":1429,"100ML":2659},"T_NAGAR_BALANCE":109,"MYPLORE_BALANCE":22}'::jsonb, '{"product_key":"stock-mh0279","barcode":"MH0279","proposed_inspired_title":"Inspired by Prada L''homme Intense","proposed_raw_title":"Prada L''homme Intense","audience":"men","variants":[{"sku":"MMP-MH0279-6ML","size_ml":6,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0279-12ML","size_ml":12,"price_inr":1469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0279-30ML","size_ml":30,"price_inr":889,"hint":"edp_spray"},{"sku":"MMP-MH0279-50ML","size_ml":50,"price_inr":1429,"hint":"edp_spray"},{"sku":"MMP-MH0279-100ML","size_ml":100,"price_inr":2659,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0279'),
  ('MAN', 105, 'https://www.makemyperfumestore.com/products/prada-luna-rossa-carbon-100ml/13', '{"BARCODE":"MH0280","BRAND":"PRADA","FRAGRANCE":"LUNA ROSSA CARBON","prices":{"6ML":809,"12ML":1509,"30ML":919,"50ML":1459,"100ML":2779},"T_NAGAR_BALANCE":20,"MYPLORE_BALANCE":104}'::jsonb, '{"product_key":"stock-mh0280","barcode":"MH0280","proposed_inspired_title":"Inspired by Prada Luna Rossa Carbon","proposed_raw_title":"Prada Luna Rossa Carbon","audience":"men","variants":[{"sku":"MMP-MH0280-6ML","size_ml":6,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0280-12ML","size_ml":12,"price_inr":1509,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0280-30ML","size_ml":30,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-MH0280-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-MH0280-100ML","size_ml":100,"price_inr":2779,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0280'),
  ('MAN', 106, null, '{"BARCODE":"MH0281","BRAND":"RALPH LAUREN","FRAGRANCE":"POLO BLUE","prices":{"6ML":459,"12ML":789,"30ML":519,"50ML":789,"100ML":1389},"T_NAGAR_BALANCE":64,"MYPLORE_BALANCE":31}'::jsonb, '{"product_key":"stock-mh0281","barcode":"MH0281","proposed_inspired_title":"Inspired by Ralph Lauren Polo Blue","proposed_raw_title":"Ralph Lauren Polo Blue","audience":"men","variants":[{"sku":"MMP-MH0281-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0281-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0281-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0281-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0281-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0281'),
  ('MAN', 107, null, '{"BARCODE":null,"BRAND":"RASASE","FRAGRANCE":"HAWAS","prices":{"6ML":809,"12ML":1509,"30ML":919,"50ML":1459,"100ML":2779},"T_NAGAR_BALANCE":-3,"MYPLORE_BALANCE":85}'::jsonb, '{"product_key":"stock-nobc-7d21fba2","barcode":null,"proposed_inspired_title":"Inspired by Rasasi Hawas","proposed_raw_title":"Rasasi Hawas","audience":"men","variants":[{"sku":"MMP-NOBCFB3A88-6ML","size_ml":6,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCFB3A88-12ML","size_ml":12,"price_inr":1509,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCFB3A88-30ML","size_ml":30,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-NOBCFB3A88-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-NOBCFB3A88-100ML","size_ml":100,"price_inr":2779,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."},{"code":"negative_branch_balance","message":"Negative branch stock (T.NAGAR=-3, MYPLORE=85); clamped at 0."}]'::jsonb, 'flagged', 'stock-nobc-7d21fba2'),
  ('MAN', 108, null, '{"BARCODE":"MH0282","BRAND":"RASASE","FRAGRANCE":"BLUE FOR MEN","prices":{"6ML":489,"12ML":879,"30ML":569,"50ML":869,"100ML":1559},"T_NAGAR_BALANCE":47,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0282","barcode":"MH0282","proposed_inspired_title":"Inspired by Rasasi Blue For Men","proposed_raw_title":"Rasasi Blue For Men","audience":"men","variants":[{"sku":"MMP-MH0282-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0282-12ML","size_ml":12,"price_inr":879,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0282-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0282-50ML","size_ml":50,"price_inr":869,"hint":"edp_spray"},{"sku":"MMP-MH0282-100ML","size_ml":100,"price_inr":1559,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0282'),
  ('MAN', 109, null, '{"BARCODE":"MH0283","BRAND":"RASASE","FRAGRANCE":"DAAREJ","prices":{"6ML":489,"12ML":839,"30ML":569,"50ML":839,"100ML":1479},"T_NAGAR_BALANCE":90,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0283","barcode":"MH0283","proposed_inspired_title":"Inspired by Rasasi Daarej","proposed_raw_title":"Rasasi Daarej","audience":"men","variants":[{"sku":"MMP-MH0283-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0283-12ML","size_ml":12,"price_inr":839,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0283-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0283-50ML","size_ml":50,"price_inr":839,"hint":"edp_spray"},{"sku":"MMP-MH0283-100ML","size_ml":100,"price_inr":1479,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0283'),
  ('MAN', 110, null, '{"BARCODE":"MH0284","BRAND":"ROJA DOVE","FRAGRANCE":"AMBER AOUD","prices":{"6ML":736,"12ML":1360,"30ML":793,"50ML":1290,"100ML":2359},"T_NAGAR_BALANCE":8,"MYPLORE_BALANCE":55}'::jsonb, '{"product_key":"stock-mh0284","barcode":"MH0284","proposed_inspired_title":"Inspired by Roja Dove Amber Aoud","proposed_raw_title":"Roja Dove Amber Aoud","audience":"men","variants":[{"sku":"MMP-MH0284-6ML","size_ml":6,"price_inr":736,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0284-12ML","size_ml":12,"price_inr":1360,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0284-30ML","size_ml":30,"price_inr":793,"hint":"edp_spray"},{"sku":"MMP-MH0284-50ML","size_ml":50,"price_inr":1290,"hint":"edp_spray"},{"sku":"MMP-MH0284-100ML","size_ml":100,"price_inr":2359,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0284'),
  ('MAN', 111, null, '{"BARCODE":"MH0285","BRAND":"ROJA DOVE","FRAGRANCE":"ELYSIUM","prices":{"6ML":1647,"12ML":3214,"30ML":1656,"50ML":2968,"100ML":5956},"T_NAGAR_BALANCE":55,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0285","barcode":"MH0285","proposed_inspired_title":"Inspired by Roja Dove Elysium","proposed_raw_title":"Roja Dove Elysium","audience":"men","variants":[{"sku":"MMP-MH0285-6ML","size_ml":6,"price_inr":1647,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0285-12ML","size_ml":12,"price_inr":3214,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0285-30ML","size_ml":30,"price_inr":1656,"hint":"edp_spray"},{"sku":"MMP-MH0285-50ML","size_ml":50,"price_inr":2968,"hint":"edp_spray"},{"sku":"MMP-MH0285-100ML","size_ml":100,"price_inr":5956,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0285'),
  ('MAN', 112, null, '{"BARCODE":"MH0286","BRAND":"THEIRY MUGLER","FRAGRANCE":"AMEN PURE HAVANE","prices":{"6ML":569,"12ML":1039,"30ML":649,"50ML":1019,"100ML":1839},"T_NAGAR_BALANCE":30,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0286","barcode":"MH0286","proposed_inspired_title":"Inspired by Thierry Mugler Amen Pure Havane","proposed_raw_title":"Thierry Mugler Amen Pure Havane","audience":"men","variants":[{"sku":"MMP-MH0286-6ML","size_ml":6,"price_inr":569,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0286-12ML","size_ml":12,"price_inr":1039,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0286-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-MH0286-50ML","size_ml":50,"price_inr":1019,"hint":"edp_spray"},{"sku":"MMP-MH0286-100ML","size_ml":100,"price_inr":1839,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0286'),
  ('MAN', 113, null, '{"BARCODE":"MH0287","BRAND":"TOM FORD","FRAGRANCE":"LOST CHERRY","prices":{"6ML":489,"12ML":879,"30ML":569,"50ML":879,"100ML":1559},"T_NAGAR_BALANCE":40,"MYPLORE_BALANCE":35}'::jsonb, '{"product_key":"stock-mh0287","barcode":"MH0287","proposed_inspired_title":"Inspired by Tom Ford Lost Cherry","proposed_raw_title":"Tom Ford Lost Cherry","audience":"men","variants":[{"sku":"MMP-MH0287-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0287-12ML","size_ml":12,"price_inr":879,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0287-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0287-50ML","size_ml":50,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-MH0287-100ML","size_ml":100,"price_inr":1559,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0287'),
  ('MAN', 114, null, '{"BARCODE":"MH0288","BRAND":"TOM FORD","FRAGRANCE":"OMBRE LEATHER","prices":{"6ML":489,"12ML":879,"30ML":569,"50ML":879,"100ML":1559},"T_NAGAR_BALANCE":29,"MYPLORE_BALANCE":15}'::jsonb, '{"product_key":"stock-mh0288","barcode":"MH0288","proposed_inspired_title":"Inspired by Tom Ford Ombre Leather","proposed_raw_title":"Tom Ford Ombre Leather","audience":"men","variants":[{"sku":"MMP-MH0288-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0288-12ML","size_ml":12,"price_inr":879,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0288-30ML","size_ml":30,"price_inr":569,"hint":"edp_spray"},{"sku":"MMP-MH0288-50ML","size_ml":50,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-MH0288-100ML","size_ml":100,"price_inr":1559,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0288'),
  ('MAN', 115, null, '{"BARCODE":"MH0289","BRAND":"TOM FORD","FRAGRANCE":"TUSCAN LEATHER","prices":{"6ML":469,"12ML":819,"30ML":529,"50ML":819,"100ML":1439},"T_NAGAR_BALANCE":140,"MYPLORE_BALANCE":140}'::jsonb, '{"product_key":"stock-mh0289","barcode":"MH0289","proposed_inspired_title":"Inspired by Tom Ford Tuscan Leather","proposed_raw_title":"Tom Ford Tuscan Leather","audience":"men","variants":[{"sku":"MMP-MH0289-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0289-12ML","size_ml":12,"price_inr":819,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0289-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0289-50ML","size_ml":50,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-MH0289-100ML","size_ml":100,"price_inr":1439,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0289'),
  ('MAN', 116, null, '{"BARCODE":"MH0290","BRAND":"TOM FORD","FRAGRANCE":"OUD FLEUR","prices":{"6ML":489,"12ML":859,"30ML":549,"50ML":849,"100ML":1509},"T_NAGAR_BALANCE":155,"MYPLORE_BALANCE":181}'::jsonb, '{"product_key":"stock-mh0290","barcode":"MH0290","proposed_inspired_title":"Inspired by Tom Ford Oud Fleur","proposed_raw_title":"Tom Ford Oud Fleur","audience":"men","variants":[{"sku":"MMP-MH0290-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0290-12ML","size_ml":12,"price_inr":859,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0290-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0290-50ML","size_ml":50,"price_inr":849,"hint":"edp_spray"},{"sku":"MMP-MH0290-100ML","size_ml":100,"price_inr":1509,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0290'),
  ('MAN', 117, null, '{"BARCODE":"MH0291","BRAND":"TOM FORD","FRAGRANCE":"OUD WOOD","prices":{"6ML":489,"12ML":859,"30ML":549,"50ML":859,"100ML":1519},"T_NAGAR_BALANCE":67,"MYPLORE_BALANCE":132}'::jsonb, '{"product_key":"stock-mh0291","barcode":"MH0291","proposed_inspired_title":"Inspired by Tom Ford Oud Wood","proposed_raw_title":"Tom Ford Oud Wood","audience":"men","variants":[{"sku":"MMP-MH0291-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0291-12ML","size_ml":12,"price_inr":859,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0291-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0291-50ML","size_ml":50,"price_inr":859,"hint":"edp_spray"},{"sku":"MMP-MH0291-100ML","size_ml":100,"price_inr":1519,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0291'),
  ('MAN', 118, null, '{"BARCODE":"MH0292","BRAND":"TOM FORD","FRAGRANCE":"TOBACCO VANILLA","prices":{"6ML":469,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":63,"MYPLORE_BALANCE":30}'::jsonb, '{"product_key":"stock-mh0292","barcode":"MH0292","proposed_inspired_title":"Inspired by Tom Ford Tobacco Vanilla","proposed_raw_title":"Tom Ford Tobacco Vanilla","audience":"men","variants":[{"sku":"MMP-MH0292-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0292-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0292-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0292-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0292-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0292'),
  ('MAN', 119, null, '{"BARCODE":null,"BRAND":"TOM FORD","FRAGRANCE":"NOIR EXTREME","prices":{"6ML":789,"12ML":1399,"30ML":879,"50ML":1302,"100ML":2389},"T_NAGAR_BALANCE":40,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-8a3aae16","barcode":null,"proposed_inspired_title":"Inspired by Tom Ford Noir Extreme","proposed_raw_title":"Tom Ford Noir Extreme","audience":"men","variants":[{"sku":"MMP-NOBCA857F2-6ML","size_ml":6,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCA857F2-12ML","size_ml":12,"price_inr":1399,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCA857F2-30ML","size_ml":30,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-NOBCA857F2-50ML","size_ml":50,"price_inr":1302,"hint":"edp_spray"},{"sku":"MMP-NOBCA857F2-100ML","size_ml":100,"price_inr":2389,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-8a3aae16'),
  ('MAN', 120, null, '{"BARCODE":null,"BRAND":"TOM FORD","FRAGRANCE":"BLACK ORCHID","prices":{"6ML":789,"12ML":1399,"30ML":879,"50ML":1302,"100ML":2389},"T_NAGAR_BALANCE":55,"MYPLORE_BALANCE":90}'::jsonb, '{"product_key":"stock-nobc-16683696","barcode":null,"proposed_inspired_title":"Inspired by Tom Ford Black Orchid","proposed_raw_title":"Tom Ford Black Orchid","audience":"men","variants":[{"sku":"MMP-NOBCE57641-6ML","size_ml":6,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCE57641-12ML","size_ml":12,"price_inr":1399,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCE57641-30ML","size_ml":30,"price_inr":879,"hint":"edp_spray"},{"sku":"MMP-NOBCE57641-50ML","size_ml":50,"price_inr":1302,"hint":"edp_spray"},{"sku":"MMP-NOBCE57641-100ML","size_ml":100,"price_inr":2389,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-16683696'),
  ('MAN', 121, null, '{"BARCODE":"MH0293","BRAND":"TOMMY HILFIGER","FRAGRANCE":"TOMMY BOY","prices":{"6ML":489,"12ML":859,"30ML":549,"50ML":859,"100ML":1519},"T_NAGAR_BALANCE":52,"MYPLORE_BALANCE":90}'::jsonb, '{"product_key":"stock-mh0293","barcode":"MH0293","proposed_inspired_title":"Inspired by Tommy Hilfiger Tommy Boy","proposed_raw_title":"Tommy Hilfiger Tommy Boy","audience":"men","variants":[{"sku":"MMP-MH0293-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0293-12ML","size_ml":12,"price_inr":859,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0293-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0293-50ML","size_ml":50,"price_inr":859,"hint":"edp_spray"},{"sku":"MMP-MH0293-100ML","size_ml":100,"price_inr":1519,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0293'),
  ('MAN', 122, null, '{"BARCODE":"MH0294","BRAND":"VERSACE","FRAGRANCE":"DYLAN BLUE","prices":{"6ML":469,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":115,"MYPLORE_BALANCE":80}'::jsonb, '{"product_key":"stock-mh0294","barcode":"MH0294","proposed_inspired_title":"Inspired by Versace Dylan Blue","proposed_raw_title":"Versace Dylan Blue","audience":"men","variants":[{"sku":"MMP-MH0294-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0294-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0294-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0294-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0294-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0294'),
  ('MAN', 123, null, '{"BARCODE":"MH0295","BRAND":"VERSACE","FRAGRANCE":"EROS","prices":{"6ML":469,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":101,"MYPLORE_BALANCE":58}'::jsonb, '{"product_key":"stock-mh0295","barcode":"MH0295","proposed_inspired_title":"Inspired by Versace Eros","proposed_raw_title":"Versace Eros","audience":"men","variants":[{"sku":"MMP-MH0295-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0295-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0295-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0295-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0295-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0295'),
  ('MAN', 124, null, '{"BARCODE":"MH0296","BRAND":"VERSACE","FRAGRANCE":"POUR HOMME","prices":{"6ML":459,"12ML":789,"30ML":519,"50ML":789,"100ML":1389},"T_NAGAR_BALANCE":105,"MYPLORE_BALANCE":44}'::jsonb, '{"product_key":"stock-mh0296","barcode":"MH0296","proposed_inspired_title":"Inspired by Versace Pour Homme","proposed_raw_title":"Versace Pour Homme","audience":"men","variants":[{"sku":"MMP-MH0296-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0296-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0296-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0296-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0296-100ML","size_ml":100,"price_inr":1389,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0296'),
  ('MAN', 125, null, '{"BARCODE":null,"BRAND":"VIKTOR & ROLF","FRAGRANCE":"SPICEBOMB EXTREME","prices":{"6ML":1259,"12ML":2179,"30ML":1279,"50ML":1999,"100ML":3799},"T_NAGAR_BALANCE":2,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-ae0cb4c1","barcode":null,"proposed_inspired_title":"Inspired by Viktor & Rolf Spicebomb Extreme","proposed_raw_title":"Viktor & Rolf Spicebomb Extreme","audience":"men","variants":[{"sku":"MMP-NOBC1F5D95-6ML","size_ml":6,"price_inr":1259,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC1F5D95-12ML","size_ml":12,"price_inr":2179,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC1F5D95-30ML","size_ml":30,"price_inr":1279,"hint":"edp_spray"},{"sku":"MMP-NOBC1F5D95-50ML","size_ml":50,"price_inr":1999,"hint":"edp_spray"},{"sku":"MMP-NOBC1F5D95-100ML","size_ml":100,"price_inr":3799,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-ae0cb4c1'),
  ('MAN', 126, null, '{"BARCODE":"MH0298","BRAND":"YSL","FRAGRANCE":"Y","prices":{"6ML":469,"12ML":819,"30ML":529,"50ML":819,"100ML":1439},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":35}'::jsonb, '{"product_key":"stock-mh0298","barcode":"MH0298","proposed_inspired_title":"Inspired by YSL Y","proposed_raw_title":"YSL Y","audience":"men","variants":[{"sku":"MMP-MH0298-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0298-12ML","size_ml":12,"price_inr":819,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0298-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0298-50ML","size_ml":50,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-MH0298-100ML","size_ml":100,"price_inr":1439,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0298'),
  ('MAN', 127, null, '{"BARCODE":"MH0299","BRAND":"YSL","FRAGRANCE":"TUXEDO","prices":{"6ML":743,"12ML":1376,"30ML":800,"50ML":1302,"100ML":2385},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0299","barcode":"MH0299","proposed_inspired_title":"Inspired by YSL Tuxedo","proposed_raw_title":"YSL Tuxedo","audience":"men","variants":[{"sku":"MMP-MH0299-6ML","size_ml":6,"price_inr":743,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0299-12ML","size_ml":12,"price_inr":1376,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0299-30ML","size_ml":30,"price_inr":800,"hint":"edp_spray"},{"sku":"MMP-MH0299-50ML","size_ml":50,"price_inr":1302,"hint":"edp_spray"},{"sku":"MMP-MH0299-100ML","size_ml":100,"price_inr":2385,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0299'),
  ('MAN', 128, null, '{"BARCODE":"MH0300","BRAND":"YSL","FRAGRANCE":"SUPREME BOUQUET","prices":{"6ML":542,"12ML":931,"30ML":609,"50ML":932,"100ML":1592},"T_NAGAR_BALANCE":15,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0300","barcode":"MH0300","proposed_inspired_title":"Inspired by YSL Supreme Bouquet","proposed_raw_title":"YSL Supreme Bouquet","audience":"men","variants":[{"sku":"MMP-MH0300-6ML","size_ml":6,"price_inr":542,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0300-12ML","size_ml":12,"price_inr":931,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0300-30ML","size_ml":30,"price_inr":609,"hint":"edp_spray"},{"sku":"MMP-MH0300-50ML","size_ml":50,"price_inr":932,"hint":"edp_spray"},{"sku":"MMP-MH0300-100ML","size_ml":100,"price_inr":1592,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0300'),
  ('MAN', 129, null, '{"BARCODE":"MH0301","BRAND":"YSL","FRAGRANCE":"LA NUIT DE LHOMME","prices":{"6ML":null,"12ML":null,"30ML":null,"50ML":1099,"100ML":1999},"T_NAGAR_BALANCE":10,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0301","barcode":"MH0301","proposed_inspired_title":"Inspired by YSL la Nuit de Lhomme","proposed_raw_title":"YSL la Nuit de Lhomme","audience":"men","variants":[{"sku":"MMP-MH0301-50ML","size_ml":50,"price_inr":1099,"hint":"edp_spray"},{"sku":"MMP-MH0301-100ML","size_ml":100,"price_inr":1999,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0301'),
  ('MAN', 130, null, '{"BARCODE":"MH0297","BRAND":"YSL","FRAGRANCE":"MYSELF","prices":{"6ML":null,"12ML":null,"30ML":null,"50ML":1199,"100ML":2229},"T_NAGAR_BALANCE":15,"MYPLORE_BALANCE":75}'::jsonb, '{"product_key":"stock-mh0297","barcode":"MH0297","proposed_inspired_title":"Inspired by YSL Myself","proposed_raw_title":"YSL Myself","audience":"men","variants":[{"sku":"MMP-MH0297-50ML","size_ml":50,"price_inr":1199,"hint":"edp_spray"},{"sku":"MMP-MH0297-100ML","size_ml":100,"price_inr":2229,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0297'),
  ('WOMAN', 2, null, '{"BARCODE":"MH0302","BRAND":"BRITNEY SPEARS","FRAGRANCE":"FANTASY","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":65,"MYPLORE_BALANCE":60}'::jsonb, '{"product_key":"stock-mh0302","barcode":"MH0302","proposed_inspired_title":"Inspired by Britney Spears Fantasy","proposed_raw_title":"Britney Spears Fantasy","audience":"women","variants":[{"sku":"MMP-MH0302-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0302-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0302-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0302-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0302-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0302'),
  ('WOMAN', 3, null, '{"BARCODE":"MH0303","BRAND":"BURBERRY","FRAGRANCE":"BODY","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":121,"MYPLORE_BALANCE":87}'::jsonb, '{"product_key":"stock-mh0303","barcode":"MH0303","proposed_inspired_title":"Inspired by Burberry Body","proposed_raw_title":"Burberry Body","audience":"women","variants":[{"sku":"MMP-MH0303-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0303-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0303-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0303-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0303-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0303'),
  ('WOMAN', 4, null, '{"BARCODE":"MH0304","BRAND":"BURBERRY","FRAGRANCE":"MY BURBERRY","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1409},"T_NAGAR_BALANCE":140,"MYPLORE_BALANCE":70}'::jsonb, '{"product_key":"stock-mh0304","barcode":"MH0304","proposed_inspired_title":"Inspired by Burberry My Burberry","proposed_raw_title":"Burberry My Burberry","audience":"women","variants":[{"sku":"MMP-MH0304-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0304-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0304-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0304-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0304-100ML","size_ml":100,"price_inr":1409,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0304'),
  ('WOMAN', 5, null, '{"BARCODE":"MH0305","BRAND":"CALVIN KLEIN","FRAGRANCE":"ETERNITY","prices":{"6ML":469,"12ML":829,"30ML":539,"50ML":830,"100ML":1469},"T_NAGAR_BALANCE":265,"MYPLORE_BALANCE":52}'::jsonb, '{"product_key":"stock-mh0305","barcode":"MH0305","proposed_inspired_title":"Inspired by Calvin Klein Eternity","proposed_raw_title":"Calvin Klein Eternity","audience":"women","variants":[{"sku":"MMP-MH0305-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0305-12ML","size_ml":12,"price_inr":829,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0305-30ML","size_ml":30,"price_inr":539,"hint":"edp_spray"},{"sku":"MMP-MH0305-50ML","size_ml":50,"price_inr":830,"hint":"edp_spray"},{"sku":"MMP-MH0305-100ML","size_ml":100,"price_inr":1469,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0305'),
  ('WOMAN', 6, null, '{"BARCODE":"MH0306","BRAND":"CALVIN KLEIN","FRAGRANCE":"EUPHORIA","prices":{"6ML":479,"12ML":829,"30ML":539,"50ML":839,"100ML":1479},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":102}'::jsonb, '{"product_key":"stock-mh0306","barcode":"MH0306","proposed_inspired_title":"Inspired by Calvin Klein Euphoria","proposed_raw_title":"Calvin Klein Euphoria","audience":"women","variants":[{"sku":"MMP-MH0306-6ML","size_ml":6,"price_inr":479,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0306-12ML","size_ml":12,"price_inr":829,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0306-30ML","size_ml":30,"price_inr":539,"hint":"edp_spray"},{"sku":"MMP-MH0306-50ML","size_ml":50,"price_inr":839,"hint":"edp_spray"},{"sku":"MMP-MH0306-100ML","size_ml":100,"price_inr":1479,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0306'),
  ('WOMAN', 7, null, '{"BARCODE":"MH0307","BRAND":"CAROLINA HERRERA","FRAGRANCE":"GOOD GIRL","prices":{"6ML":459,"12ML":809,"30ML":529,"50ML":810,"100ML":1429},"T_NAGAR_BALANCE":45,"MYPLORE_BALANCE":76}'::jsonb, '{"product_key":"stock-mh0307","barcode":"MH0307","proposed_inspired_title":"Inspired by Carolina Herrera Good Girl","proposed_raw_title":"Carolina Herrera Good Girl","audience":"women","variants":[{"sku":"MMP-MH0307-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0307-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0307-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0307-50ML","size_ml":50,"price_inr":810,"hint":"edp_spray"},{"sku":"MMP-MH0307-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0307'),
  ('WOMAN', 8, null, '{"BARCODE":"MH0308","BRAND":"CHANEL","FRAGRANCE":"N0 5","prices":{"6ML":449,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":91,"MYPLORE_BALANCE":103}'::jsonb, '{"product_key":"stock-mh0308","barcode":"MH0308","proposed_inspired_title":"Inspired by Chanel No. 5","proposed_raw_title":"Chanel No. 5","audience":"women","variants":[{"sku":"MMP-MH0308-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0308-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0308-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0308-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0308-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0308'),
  ('WOMAN', 9, null, '{"BARCODE":"MH0309","BRAND":"CHANEL","FRAGRANCE":"CHANCE","prices":{"6ML":469,"12ML":819,"30ML":529,"50ML":819,"100ML":1439},"T_NAGAR_BALANCE":150,"MYPLORE_BALANCE":190}'::jsonb, '{"product_key":"stock-mh0309","barcode":"MH0309","proposed_inspired_title":"Inspired by Chanel Chance","proposed_raw_title":"Chanel Chance","audience":"women","variants":[{"sku":"MMP-MH0309-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0309-12ML","size_ml":12,"price_inr":819,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0309-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0309-50ML","size_ml":50,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-MH0309-100ML","size_ml":100,"price_inr":1439,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0309'),
  ('WOMAN', 10, null, '{"BARCODE":"MH0310","BRAND":"CHANEL","FRAGRANCE":"COCO MADEMOISELLE","prices":{"6ML":459,"12ML":819,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":15}'::jsonb, '{"product_key":"stock-mh0310","barcode":"MH0310","proposed_inspired_title":"Inspired by Chanel Coco Mademoiselle","proposed_raw_title":"Chanel Coco Mademoiselle","audience":"women","variants":[{"sku":"MMP-MH0310-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0310-12ML","size_ml":12,"price_inr":819,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0310-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0310-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0310-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0310'),
  ('WOMAN', 11, null, '{"BARCODE":"MH0311","BRAND":"CHRISTIAN DIOR","FRAGRANCE":"HYPNOTIC POISON","prices":{"6ML":479,"12ML":849,"30ML":549,"50ML":839,"100ML":1490},"T_NAGAR_BALANCE":91,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0311","barcode":"MH0311","proposed_inspired_title":"Inspired by Christian Dior Hypnotic Poison","proposed_raw_title":"Christian Dior Hypnotic Poison","audience":"women","variants":[{"sku":"MMP-MH0311-6ML","size_ml":6,"price_inr":479,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0311-12ML","size_ml":12,"price_inr":849,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0311-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0311-50ML","size_ml":50,"price_inr":839,"hint":"edp_spray"},{"sku":"MMP-MH0311-100ML","size_ml":100,"price_inr":1490,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0311'),
  ('WOMAN', 12, null, '{"BARCODE":"MH0312","BRAND":"CHRISTIAN DIOR","FRAGRANCE":"JADORE","prices":{"6ML":479,"12ML":829,"30ML":539,"50ML":830,"100ML":1469},"T_NAGAR_BALANCE":90,"MYPLORE_BALANCE":57}'::jsonb, '{"product_key":"stock-mh0312","barcode":"MH0312","proposed_inspired_title":"Inspired by Christian Dior Jadore","proposed_raw_title":"Christian Dior Jadore","audience":"women","variants":[{"sku":"MMP-MH0312-6ML","size_ml":6,"price_inr":479,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0312-12ML","size_ml":12,"price_inr":829,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0312-30ML","size_ml":30,"price_inr":539,"hint":"edp_spray"},{"sku":"MMP-MH0312-50ML","size_ml":50,"price_inr":830,"hint":"edp_spray"},{"sku":"MMP-MH0312-100ML","size_ml":100,"price_inr":1469,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0312'),
  ('WOMAN', 13, null, '{"BARCODE":"MH0313","BRAND":"CHRISTIAN DIOR","FRAGRANCE":"ROSE KABUKI","prices":{"6ML":459,"12ML":809,"30ML":529,"50ML":810,"100ML":1429},"T_NAGAR_BALANCE":150,"MYPLORE_BALANCE":70}'::jsonb, '{"product_key":"stock-mh0313","barcode":"MH0313","proposed_inspired_title":"Inspired by Christian Dior Rose Kabuki","proposed_raw_title":"Christian Dior Rose Kabuki","audience":"women","variants":[{"sku":"MMP-MH0313-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0313-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0313-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0313-50ML","size_ml":50,"price_inr":810,"hint":"edp_spray"},{"sku":"MMP-MH0313-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0313'),
  ('WOMAN', 14, null, '{"BARCODE":"MH0314","BRAND":"DAVID OFF","FRAGRANCE":"COOL WATER","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":80,"MYPLORE_BALANCE":60}'::jsonb, '{"product_key":"stock-mh0314","barcode":"MH0314","proposed_inspired_title":"Inspired by Davidoff Cool Water","proposed_raw_title":"Davidoff Cool Water","audience":"women","variants":[{"sku":"MMP-MH0314-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0314-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0314-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0314-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0314-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0314'),
  ('WOMAN', 15, null, '{"BARCODE":"MH0315","BRAND":"DAVID OFF","FRAGRANCE":"ECHO","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":142,"MYPLORE_BALANCE":21}'::jsonb, '{"product_key":"stock-mh0315","barcode":"MH0315","proposed_inspired_title":"Inspired by Davidoff Echo","proposed_raw_title":"Davidoff Echo","audience":"women","variants":[{"sku":"MMP-MH0315-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0315-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0315-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0315-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0315-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0315'),
  ('WOMAN', 16, null, '{"BARCODE":null,"BRAND":"DIOR","FRAGRANCE":"MISS DIOR","prices":{"6ML":449,"12ML":809,"30ML":529,"50ML":819,"100ML":1459},"T_NAGAR_BALANCE":10,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-71bd10f6","barcode":null,"proposed_inspired_title":"Inspired by Dior Miss Dior","proposed_raw_title":"Dior Miss Dior","audience":"women","variants":[{"sku":"MMP-NOBC474D39-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC474D39-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC474D39-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-NOBC474D39-50ML","size_ml":50,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-NOBC474D39-100ML","size_ml":100,"price_inr":1459,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-71bd10f6'),
  ('WOMAN', 17, null, '{"BARCODE":"MH0316","BRAND":"DKNY","FRAGRANCE":"BE DELICIOUS","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":130,"MYPLORE_BALANCE":46}'::jsonb, '{"product_key":"stock-mh0316","barcode":"MH0316","proposed_inspired_title":"Inspired by Dkny Be Delicious","proposed_raw_title":"Dkny Be Delicious","audience":"women","variants":[{"sku":"MMP-MH0316-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0316-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0316-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0316-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0316-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0316'),
  ('WOMAN', 18, null, '{"BARCODE":"MH0317","BRAND":"DOLCE & GABBANA","FRAGRANCE":"LIGHT BLUE","prices":{"6ML":469,"12ML":839,"30ML":539,"50ML":829,"100ML":1469},"T_NAGAR_BALANCE":99,"MYPLORE_BALANCE":105}'::jsonb, '{"product_key":"stock-mh0317","barcode":"MH0317","proposed_inspired_title":"Inspired by Dolce & Gabbana Light Blue","proposed_raw_title":"Dolce & Gabbana Light Blue","audience":"women","variants":[{"sku":"MMP-MH0317-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0317-12ML","size_ml":12,"price_inr":839,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0317-30ML","size_ml":30,"price_inr":539,"hint":"edp_spray"},{"sku":"MMP-MH0317-50ML","size_ml":50,"price_inr":829,"hint":"edp_spray"},{"sku":"MMP-MH0317-100ML","size_ml":100,"price_inr":1469,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0317'),
  ('WOMAN', 19, null, '{"BARCODE":"MH0318","BRAND":"ESCADA","FRAGRANCE":"TAJ SUNSET","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":145,"MYPLORE_BALANCE":162}'::jsonb, '{"product_key":"stock-mh0318","barcode":"MH0318","proposed_inspired_title":"Inspired by Escada Taj Sunset","proposed_raw_title":"Escada Taj Sunset","audience":"women","variants":[{"sku":"MMP-MH0318-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0318-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0318-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0318-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0318-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0318'),
  ('WOMAN', 20, null, '{"BARCODE":"MH0319","BRAND":"ESCADA","FRAGRANCE":"KISS ISLAND","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":146,"MYPLORE_BALANCE":12}'::jsonb, '{"product_key":"stock-mh0319","barcode":"MH0319","proposed_inspired_title":"Inspired by Escada Island Kiss","proposed_raw_title":"Escada Island Kiss","audience":"women","variants":[{"sku":"MMP-MH0319-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0319-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0319-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0319-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0319-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0319'),
  ('WOMAN', 21, null, '{"BARCODE":"MH0320","BRAND":"GIORGIO ARMANI","FRAGRANCE":"SI","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":36,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0320","barcode":"MH0320","proposed_inspired_title":"Inspired by Giorgio Armani Si","proposed_raw_title":"Giorgio Armani Si","audience":"women","variants":[{"sku":"MMP-MH0320-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0320-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0320-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0320-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0320-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0320'),
  ('WOMAN', 22, null, '{"BARCODE":"MH0321","BRAND":"GIORGIO ARMANI","FRAGRANCE":"MY WAY","prices":{"6ML":499,"12ML":919,"30ML":604,"50ML":922,"100ML":1571},"T_NAGAR_BALANCE":155,"MYPLORE_BALANCE":70}'::jsonb, '{"product_key":"stock-mh0321","barcode":"MH0321","proposed_inspired_title":"Inspired by Giorgio Armani My Way","proposed_raw_title":"Giorgio Armani My Way","audience":"women","variants":[{"sku":"MMP-MH0321-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0321-12ML","size_ml":12,"price_inr":919,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0321-30ML","size_ml":30,"price_inr":604,"hint":"edp_spray"},{"sku":"MMP-MH0321-50ML","size_ml":50,"price_inr":922,"hint":"edp_spray"},{"sku":"MMP-MH0321-100ML","size_ml":100,"price_inr":1571,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0321'),
  ('WOMAN', 23, null, '{"BARCODE":"MH0322","BRAND":"GUCCI","FRAGRANCE":"BLOOM","prices":{"6ML":459,"12ML":809,"30ML":519,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":85,"MYPLORE_BALANCE":195}'::jsonb, '{"product_key":"stock-mh0322","barcode":"MH0322","proposed_inspired_title":"Inspired by Gucci Bloom","proposed_raw_title":"Gucci Bloom","audience":"women","variants":[{"sku":"MMP-MH0322-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0322-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0322-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0322-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0322-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0322'),
  ('WOMAN', 24, null, '{"BARCODE":"MH0323","BRAND":"GUCCI","FRAGRANCE":"FLORA","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":115,"MYPLORE_BALANCE":170}'::jsonb, '{"product_key":"stock-mh0323","barcode":"MH0323","proposed_inspired_title":"Inspired by Gucci Flora","proposed_raw_title":"Gucci Flora","audience":"women","variants":[{"sku":"MMP-MH0323-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0323-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0323-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0323-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0323-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0323'),
  ('WOMAN', 25, null, '{"BARCODE":"MH0324","BRAND":"GUCCI","FRAGRANCE":"RUSH","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":120,"MYPLORE_BALANCE":185}'::jsonb, '{"product_key":"stock-mh0324","barcode":"MH0324","proposed_inspired_title":"Inspired by Gucci Rush","proposed_raw_title":"Gucci Rush","audience":"women","variants":[{"sku":"MMP-MH0324-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0324-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0324-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0324-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0324-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0324'),
  ('WOMAN', 26, null, '{"BARCODE":"MH0325","BRAND":"HUGO BOSS","FRAGRANCE":"ORANGE","prices":{"6ML":489,"12ML":860,"30ML":549,"50ML":859,"100ML":1519},"T_NAGAR_BALANCE":138,"MYPLORE_BALANCE":65}'::jsonb, '{"product_key":"stock-mh0325","barcode":"MH0325","proposed_inspired_title":"Inspired by Hugo Boss Orange","proposed_raw_title":"Hugo Boss Orange","audience":"women","variants":[{"sku":"MMP-MH0325-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0325-12ML","size_ml":12,"price_inr":860,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0325-30ML","size_ml":30,"price_inr":549,"hint":"edp_spray"},{"sku":"MMP-MH0325-50ML","size_ml":50,"price_inr":859,"hint":"edp_spray"},{"sku":"MMP-MH0325-100ML","size_ml":100,"price_inr":1519,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0325'),
  ('WOMAN', 27, null, '{"BARCODE":"MH0326","BRAND":"KAY ALI","FRAGRANCE":"UTOPIA VENNILA COCO 21","prices":{"6ML":599,"12ML":1029,"30ML":649,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":285,"MYPLORE_BALANCE":67}'::jsonb, '{"product_key":"stock-mh0326","barcode":"MH0326","proposed_inspired_title":"Inspired by Kayali Utopia Vanilla Coco 21","proposed_raw_title":"Kayali Utopia Vanilla Coco 21","audience":"women","variants":[{"sku":"MMP-MH0326-6ML","size_ml":6,"price_inr":599,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0326-12ML","size_ml":12,"price_inr":1029,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0326-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-MH0326-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-MH0326-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0326'),
  ('WOMAN', 28, null, '{"BARCODE":"MH0327","BRAND":"KAY ALI","FRAGRANCE":"EDEN JUICY APPLE","prices":{"6ML":549,"12ML":969,"30ML":639,"50ML":929,"100ML":1639},"T_NAGAR_BALANCE":105,"MYPLORE_BALANCE":117}'::jsonb, '{"product_key":"stock-mh0327","barcode":"MH0327","proposed_inspired_title":"Inspired by Kayali Eden Juicy Apple","proposed_raw_title":"Kayali Eden Juicy Apple","audience":"women","variants":[{"sku":"MMP-MH0327-6ML","size_ml":6,"price_inr":549,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0327-12ML","size_ml":12,"price_inr":969,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0327-30ML","size_ml":30,"price_inr":639,"hint":"edp_spray"},{"sku":"MMP-MH0327-50ML","size_ml":50,"price_inr":929,"hint":"edp_spray"},{"sku":"MMP-MH0327-100ML","size_ml":100,"price_inr":1639,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0327'),
  ('WOMAN', 29, null, '{"BARCODE":"MH0328","BRAND":"LANCOME","FRAGRANCE":"POEME","prices":{"6ML":459,"12ML":799,"30ML":529,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":30,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0328","barcode":"MH0328","proposed_inspired_title":"Inspired by Lancome Poeme","proposed_raw_title":"Lancome Poeme","audience":"women","variants":[{"sku":"MMP-MH0328-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0328-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0328-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0328-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0328-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0328'),
  ('WOMAN', 30, null, '{"BARCODE":"MH0329","BRAND":"NARSICO","FRAGRANCE":"RODRIGUES","prices":{"6ML":489,"12ML":869,"30ML":579,"50ML":869,"100ML":1469},"T_NAGAR_BALANCE":100,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0329","barcode":"MH0329","proposed_inspired_title":"Inspired by Narciso Rodriguez","proposed_raw_title":"Narciso Rodriguez","audience":"women","variants":[{"sku":"MMP-MH0329-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0329-12ML","size_ml":12,"price_inr":869,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0329-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0329-50ML","size_ml":50,"price_inr":869,"hint":"edp_spray"},{"sku":"MMP-MH0329-100ML","size_ml":100,"price_inr":1469,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0329'),
  ('WOMAN', 31, null, '{"BARCODE":"MH0330","BRAND":"POCO RABANNE","FRAGRANCE":"BLACK XS WOMAN","prices":{"6ML":449,"12ML":789,"30ML":510,"50ML":789,"100ML":1379},"T_NAGAR_BALANCE":150,"MYPLORE_BALANCE":56}'::jsonb, '{"product_key":"stock-mh0330","barcode":"MH0330","proposed_inspired_title":"Inspired by Paco Rabanne Black Xs Woman","proposed_raw_title":"Paco Rabanne Black Xs Woman","audience":"women","variants":[{"sku":"MMP-MH0330-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0330-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0330-30ML","size_ml":30,"price_inr":510,"hint":"edp_spray"},{"sku":"MMP-MH0330-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0330-100ML","size_ml":100,"price_inr":1379,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0330'),
  ('WOMAN', 32, null, '{"BARCODE":"MH0331","BRAND":"POCO RABANNE","FRAGRANCE":"LADY MILLION","prices":{"6ML":449,"12ML":789,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":55,"MYPLORE_BALANCE":103}'::jsonb, '{"product_key":"stock-mh0331","barcode":"MH0331","proposed_inspired_title":"Inspired by Paco Rabanne Lady Million","proposed_raw_title":"Paco Rabanne Lady Million","audience":"women","variants":[{"sku":"MMP-MH0331-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0331-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0331-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0331-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0331-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0331'),
  ('WOMAN', 33, null, '{"BARCODE":"MH0332","BRAND":"POCO RABANNE","FRAGRANCE":"OLYMPIA","prices":{"6ML":449,"12ML":789,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":110,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0332","barcode":"MH0332","proposed_inspired_title":"Inspired by Paco Rabanne Olympia","proposed_raw_title":"Paco Rabanne Olympia","audience":"women","variants":[{"sku":"MMP-MH0332-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0332-12ML","size_ml":12,"price_inr":789,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0332-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0332-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0332-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0332'),
  ('WOMAN', 34, null, '{"BARCODE":"MH0333","BRAND":"PARFUM DE MARLEY","FRAGRANCE":"DELINA","prices":{"6ML":749,"12ML":1379,"30ML":839,"50ML":1269,"100ML":2349},"T_NAGAR_BALANCE":65,"MYPLORE_BALANCE":72}'::jsonb, '{"product_key":"stock-mh0333","barcode":"MH0333","proposed_inspired_title":"Inspired by Parfums de Marly Delina","proposed_raw_title":"Parfums de Marly Delina","audience":"women","variants":[{"sku":"MMP-MH0333-6ML","size_ml":6,"price_inr":749,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0333-12ML","size_ml":12,"price_inr":1379,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0333-30ML","size_ml":30,"price_inr":839,"hint":"edp_spray"},{"sku":"MMP-MH0333-50ML","size_ml":50,"price_inr":1269,"hint":"edp_spray"},{"sku":"MMP-MH0333-100ML","size_ml":100,"price_inr":2349,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0333'),
  ('WOMAN', 35, null, '{"BARCODE":"MH0334","BRAND":"PRADA","FRAGRANCE":"CANDY","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":799,"100ML":1399},"T_NAGAR_BALANCE":90,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0334","barcode":"MH0334","proposed_inspired_title":"Inspired by Prada Candy","proposed_raw_title":"Prada Candy","audience":"women","variants":[{"sku":"MMP-MH0334-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0334-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0334-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0334-50ML","size_ml":50,"price_inr":799,"hint":"edp_spray"},{"sku":"MMP-MH0334-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0334'),
  ('WOMAN', 36, null, '{"BARCODE":null,"BRAND":"PRADA","FRAGRANCE":"LUNA ROSA","prices":{"6ML":809,"12ML":1509,"30ML":919,"50ML":1459,"100ML":2779},"T_NAGAR_BALANCE":0,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-nobc-ef785c17","barcode":null,"proposed_inspired_title":"Inspired by Prada Luna Rosa","proposed_raw_title":"Prada Luna Rosa","audience":"women","variants":[{"sku":"MMP-NOBC3251CC-6ML","size_ml":6,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC3251CC-12ML","size_ml":12,"price_inr":1509,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC3251CC-30ML","size_ml":30,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-NOBC3251CC-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-NOBC3251CC-100ML","size_ml":100,"price_inr":2779,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-ef785c17'),
  ('WOMAN', 37, null, '{"BARCODE":"MH0335","BRAND":"TOM FORD","FRAGRANCE":"NOIR WOMAN","prices":{"6ML":549,"12ML":849,"30ML":579,"50ML":819,"100ML":1449},"T_NAGAR_BALANCE":180,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0335","barcode":"MH0335","proposed_inspired_title":"Inspired by Tom Ford Noir Woman","proposed_raw_title":"Tom Ford Noir Woman","audience":"women","variants":[{"sku":"MMP-MH0335-6ML","size_ml":6,"price_inr":549,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0335-12ML","size_ml":12,"price_inr":849,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0335-30ML","size_ml":30,"price_inr":579,"hint":"edp_spray"},{"sku":"MMP-MH0335-50ML","size_ml":50,"price_inr":819,"hint":"edp_spray"},{"sku":"MMP-MH0335-100ML","size_ml":100,"price_inr":1449,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0335'),
  ('WOMAN', 38, null, '{"BARCODE":"MH0336","BRAND":"VERSACE","FRAGRANCE":"BRIGHT CRYSTAL","prices":{"6ML":459,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":148,"MYPLORE_BALANCE":122}'::jsonb, '{"product_key":"stock-mh0336","barcode":"MH0336","proposed_inspired_title":"Inspired by Versace Bright Crystal","proposed_raw_title":"Versace Bright Crystal","audience":"women","variants":[{"sku":"MMP-MH0336-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0336-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0336-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0336-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0336-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0336'),
  ('WOMAN', 39, null, '{"BARCODE":"MH0337","BRAND":"VERSACE","FRAGRANCE":"DYLAN BLUE","prices":{"6ML":459,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":107,"MYPLORE_BALANCE":87}'::jsonb, '{"product_key":"stock-mh0337","barcode":"MH0337","proposed_inspired_title":"Inspired by Versace Dylan Blue","proposed_raw_title":"Versace Dylan Blue","audience":"women","variants":[{"sku":"MMP-MH0337-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0337-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0337-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0337-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0337-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0337'),
  ('WOMAN', 40, null, '{"BARCODE":"MH0338","BRAND":"VERSACE","FRAGRANCE":"YELLOW DIAMOND","prices":{"6ML":639,"12ML":1149,"30ML":729,"50ML":1069,"100ML":1949},"T_NAGAR_BALANCE":40,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-mh0338","barcode":"MH0338","proposed_inspired_title":"Inspired by Versace Yellow Diamond","proposed_raw_title":"Versace Yellow Diamond","audience":"women","variants":[{"sku":"MMP-MH0338-6ML","size_ml":6,"price_inr":639,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0338-12ML","size_ml":12,"price_inr":1149,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0338-30ML","size_ml":30,"price_inr":729,"hint":"edp_spray"},{"sku":"MMP-MH0338-50ML","size_ml":50,"price_inr":1069,"hint":"edp_spray"},{"sku":"MMP-MH0338-100ML","size_ml":100,"price_inr":1949,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0338'),
  ('WOMAN', 41, null, '{"BARCODE":null,"BRAND":"VERSACE","FRAGRANCE":"CRYSTAL NOIR","prices":{"6ML":599,"12ML":1029,"30ML":649,"50ML":999,"100ML":1799},"T_NAGAR_BALANCE":15,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-95bbd19b","barcode":null,"proposed_inspired_title":"Inspired by Versace Crystal Noir","proposed_raw_title":"Versace Crystal Noir","audience":"women","variants":[{"sku":"MMP-NOBC8EC7F4-6ML","size_ml":6,"price_inr":599,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC8EC7F4-12ML","size_ml":12,"price_inr":1029,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC8EC7F4-30ML","size_ml":30,"price_inr":649,"hint":"edp_spray"},{"sku":"MMP-NOBC8EC7F4-50ML","size_ml":50,"price_inr":999,"hint":"edp_spray"},{"sku":"MMP-NOBC8EC7F4-100ML","size_ml":100,"price_inr":1799,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-95bbd19b'),
  ('WOMAN', 42, null, '{"BARCODE":null,"BRAND":"VICTOR & ROLF","FRAGRANCE":"FLOWER BOMB","prices":{"6ML":809,"12ML":1509,"30ML":919,"50ML":1459,"100ML":2779},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":0}'::jsonb, '{"product_key":"stock-nobc-a0c4ce00","barcode":null,"proposed_inspired_title":"Inspired by Viktor & Rolf Flowerbomb","proposed_raw_title":"Viktor & Rolf Flowerbomb","audience":"women","variants":[{"sku":"MMP-NOBCF95C95-6ML","size_ml":6,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCF95C95-12ML","size_ml":12,"price_inr":1509,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBCF95C95-30ML","size_ml":30,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-NOBCF95C95-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-NOBCF95C95-100ML","size_ml":100,"price_inr":2779,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-a0c4ce00'),
  ('WOMAN', 43, null, '{"BARCODE":null,"BRAND":"VALTINO","FRAGRANCE":"ROMA","prices":{"6ML":809,"12ML":1509,"30ML":919,"50ML":1459,"100ML":2779},"T_NAGAR_BALANCE":115,"MYPLORE_BALANCE":90}'::jsonb, '{"product_key":"stock-nobc-45a93fdd","barcode":null,"proposed_inspired_title":"Inspired by Valentino Roma","proposed_raw_title":"Valentino Roma","audience":"women","variants":[{"sku":"MMP-NOBC84F2E9-6ML","size_ml":6,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC84F2E9-12ML","size_ml":12,"price_inr":1509,"hint":"concentrated_oil_attar"},{"sku":"MMP-NOBC84F2E9-30ML","size_ml":30,"price_inr":919,"hint":"edp_spray"},{"sku":"MMP-NOBC84F2E9-50ML","size_ml":50,"price_inr":1459,"hint":"edp_spray"},{"sku":"MMP-NOBC84F2E9-100ML","size_ml":100,"price_inr":2779,"hint":"edp_spray"}]}'::jsonb, '[{"code":"missing_barcode","message":"No MH barcode in master stock sheet."}]'::jsonb, 'flagged', 'stock-nobc-45a93fdd'),
  ('WOMAN', 44, null, '{"BARCODE":"MH0339","BRAND":"VICTORIA SECRET","FRAGRANCE":"BOMBSHELL","prices":{"6ML":459,"12ML":799,"30ML":519,"50ML":790,"100ML":1399},"T_NAGAR_BALANCE":56,"MYPLORE_BALANCE":318}'::jsonb, '{"product_key":"stock-mh0339","barcode":"MH0339","proposed_inspired_title":"Inspired by Victoria Secret Bombshell","proposed_raw_title":"Victoria Secret Bombshell","audience":"women","variants":[{"sku":"MMP-MH0339-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0339-12ML","size_ml":12,"price_inr":799,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0339-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0339-50ML","size_ml":50,"price_inr":790,"hint":"edp_spray"},{"sku":"MMP-MH0339-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0339'),
  ('WOMAN', 45, null, '{"BARCODE":"MH0340","BRAND":"VICTORIA SECRET","FRAGRANCE":"PINK DIAMOND","prices":{"6ML":469,"12ML":809,"30ML":559,"50ML":829,"100ML":1429},"T_NAGAR_BALANCE":85,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0340","barcode":"MH0340","proposed_inspired_title":"Inspired by Victoria Secret Pink Diamond","proposed_raw_title":"Victoria Secret Pink Diamond","audience":"women","variants":[{"sku":"MMP-MH0340-6ML","size_ml":6,"price_inr":469,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0340-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0340-30ML","size_ml":30,"price_inr":559,"hint":"edp_spray"},{"sku":"MMP-MH0340-50ML","size_ml":50,"price_inr":829,"hint":"edp_spray"},{"sku":"MMP-MH0340-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0340'),
  ('WOMAN', 46, null, '{"BARCODE":"MH0341","BRAND":"VICTORIA SECRET","FRAGRANCE":"BOMBSHELL PARADISE","prices":{"6ML":499,"12ML":889,"30ML":599,"50ML":849,"100ML":1499},"T_NAGAR_BALANCE":10,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0341","barcode":"MH0341","proposed_inspired_title":"Inspired by Victoria Secret Bombshell Paradise","proposed_raw_title":"Victoria Secret Bombshell Paradise","audience":"women","variants":[{"sku":"MMP-MH0341-6ML","size_ml":6,"price_inr":499,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0341-12ML","size_ml":12,"price_inr":889,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0341-30ML","size_ml":30,"price_inr":599,"hint":"edp_spray"},{"sku":"MMP-MH0341-50ML","size_ml":50,"price_inr":849,"hint":"edp_spray"},{"sku":"MMP-MH0341-100ML","size_ml":100,"price_inr":1499,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0341'),
  ('WOMAN', 47, null, '{"BARCODE":"MH0342","BRAND":"VICTORIA SECRET","FRAGRANCE":"VERY SEXY","prices":{"6ML":449,"12ML":809,"30ML":554,"50ML":826,"100ML":1365},"T_NAGAR_BALANCE":120,"MYPLORE_BALANCE":90}'::jsonb, '{"product_key":"stock-mh0342","barcode":"MH0342","proposed_inspired_title":"Inspired by Victoria Secret Very Sexy","proposed_raw_title":"Victoria Secret Very Sexy","audience":"women","variants":[{"sku":"MMP-MH0342-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0342-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0342-30ML","size_ml":30,"price_inr":554,"hint":"edp_spray"},{"sku":"MMP-MH0342-50ML","size_ml":50,"price_inr":826,"hint":"edp_spray"},{"sku":"MMP-MH0342-100ML","size_ml":100,"price_inr":1365,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0342'),
  ('WOMAN', 48, null, '{"BARCODE":"MH0343","BRAND":"VICTORIA SECRET","FRAGRANCE":"VERY SEXY NOW","prices":{"6ML":449,"12ML":804,"30ML":554,"50ML":826,"100ML":1365},"T_NAGAR_BALANCE":80,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0343","barcode":"MH0343","proposed_inspired_title":"Inspired by Victoria Secret Very Sexy Now","proposed_raw_title":"Victoria Secret Very Sexy Now","audience":"women","variants":[{"sku":"MMP-MH0343-6ML","size_ml":6,"price_inr":449,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0343-12ML","size_ml":12,"price_inr":804,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0343-30ML","size_ml":30,"price_inr":554,"hint":"edp_spray"},{"sku":"MMP-MH0343-50ML","size_ml":50,"price_inr":826,"hint":"edp_spray"},{"sku":"MMP-MH0343-100ML","size_ml":100,"price_inr":1365,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0343'),
  ('WOMAN', 49, null, '{"BARCODE":"MH0344","BRAND":"YSL","FRAGRANCE":"BLACK OPIUM","prices":{"6ML":459,"12ML":809,"30ML":529,"50ML":809,"100ML":1429},"T_NAGAR_BALANCE":103,"MYPLORE_BALANCE":115}'::jsonb, '{"product_key":"stock-mh0344","barcode":"MH0344","proposed_inspired_title":"Inspired by YSL Black Opium","proposed_raw_title":"YSL Black Opium","audience":"women","variants":[{"sku":"MMP-MH0344-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0344-12ML","size_ml":12,"price_inr":809,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0344-30ML","size_ml":30,"price_inr":529,"hint":"edp_spray"},{"sku":"MMP-MH0344-50ML","size_ml":50,"price_inr":809,"hint":"edp_spray"},{"sku":"MMP-MH0344-100ML","size_ml":100,"price_inr":1429,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0344'),
  ('WOMAN', 50, null, '{"BARCODE":"MH0345","BRAND":"YSL","FRAGRANCE":"LIBRE","prices":{"6ML":489,"12ML":869,"30ML":559,"50ML":859,"100ML":1529},"T_NAGAR_BALANCE":70,"MYPLORE_BALANCE":85}'::jsonb, '{"product_key":"stock-mh0345","barcode":"MH0345","proposed_inspired_title":"Inspired by YSL Libre","proposed_raw_title":"YSL Libre","audience":"women","variants":[{"sku":"MMP-MH0345-6ML","size_ml":6,"price_inr":489,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0345-12ML","size_ml":12,"price_inr":869,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0345-30ML","size_ml":30,"price_inr":559,"hint":"edp_spray"},{"sku":"MMP-MH0345-50ML","size_ml":50,"price_inr":859,"hint":"edp_spray"},{"sku":"MMP-MH0345-100ML","size_ml":100,"price_inr":1529,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0345'),
  ('WOMAN', 51, null, '{"BARCODE":"MH0346","BRAND":"YSL","FRAGRANCE":"MON PARIS","prices":{"6ML":459,"12ML":796,"30ML":519,"50ML":789,"100ML":1399},"T_NAGAR_BALANCE":15,"MYPLORE_BALANCE":100}'::jsonb, '{"product_key":"stock-mh0346","barcode":"MH0346","proposed_inspired_title":"Inspired by YSL Mon Paris","proposed_raw_title":"YSL Mon Paris","audience":"women","variants":[{"sku":"MMP-MH0346-6ML","size_ml":6,"price_inr":459,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0346-12ML","size_ml":12,"price_inr":796,"hint":"concentrated_oil_attar"},{"sku":"MMP-MH0346-30ML","size_ml":30,"price_inr":519,"hint":"edp_spray"},{"sku":"MMP-MH0346-50ML","size_ml":50,"price_inr":789,"hint":"edp_spray"},{"sku":"MMP-MH0346-100ML","size_ml":100,"price_inr":1399,"hint":"edp_spray"}]}'::jsonb, '[]'::jsonb, 'pending', 'stock-mh0346')
) as r(source_sheet, source_row, source_url, original, normalized, validation_errors, review_status, product_key)
cross join (select id from public.product_import_batches where source_sha256 = '1375e5326993e6a777713c02497e0f1aa9a8857909a50a8e7f1ce28ca8dedce7') b
left join public.products p on p.product_key = r.product_key
on conflict (batch_id, source_sheet, source_row) do nothing;

update public.product_import_batches
set finished_at = coalesce(finished_at, now())
where source_sha256 = '1375e5326993e6a777713c02497e0f1aa9a8857909a50a8e7f1ce28ca8dedce7';

commit;



-- ── Product Images & Atelier Photography Mappings ───────────
-- GENERATED by scripts/derive-product-images.mjs. Do not edit by hand.
-- Inserts unverified product_images rows for staged products (sort_order 1 = 480w, 2 = 960w).
-- Requires uploaded WebP files in Supabase Storage bucket 'product-images'.
begin;

insert into public.product_images (product_id, storage_path, url, alt_text, sort_order, verification_status, source)
select p.id, v.storage_path, v.url, v.alt_text, v.sort_order, 'unverified', v.source
from (values
  ('stock-nobc-a63606c4', 'perfumes/stock-nobc-a63606c4-480.webp', null, 'Inspired by Amouage Interlude — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-nobc-a63606c4', 'perfumes/stock-nobc-a63606c4-960.webp', null, 'Inspired by Amouage Interlude — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-nobc-f9793741', 'perfumes/stock-nobc-f9793741-480.webp', null, 'Inspired by Amouage Reflection — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-f9793741', 'perfumes/stock-nobc-f9793741-960.webp', null, 'Inspired by Amouage Reflection — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0188', 'perfumes/stock-mh0188-480.webp', null, 'Inspired by Armaf Club — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0188', 'perfumes/stock-mh0188-960.webp', null, 'Inspired by Armaf Club — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0189', 'perfumes/stock-mh0189-480.webp', null, 'Inspired by Azzaro Chrome — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0189', 'perfumes/stock-mh0189-960.webp', null, 'Inspired by Azzaro Chrome — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0190', 'perfumes/stock-mh0190-480.webp', null, 'Inspired by Azzaro Wanted — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0190', 'perfumes/stock-mh0190-960.webp', null, 'Inspired by Azzaro Wanted — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0191', 'perfumes/stock-mh0191-480.webp', null, 'Inspired by Azzaro Most Wanted — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0191', 'perfumes/stock-mh0191-960.webp', null, 'Inspired by Azzaro Most Wanted — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0192', 'perfumes/stock-mh0192-480.webp', null, 'Inspired by Bulgari Aqua Pour Homme — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0192', 'perfumes/stock-mh0192-960.webp', null, 'Inspired by Bulgari Aqua Pour Homme — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0193', 'perfumes/stock-mh0193-480.webp', null, 'Inspired by Bulgari Men in Black — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0193', 'perfumes/stock-mh0193-960.webp', null, 'Inspired by Bulgari Men in Black — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0194', 'perfumes/stock-mh0194-480.webp', null, 'Inspired by Bulgari Aqua Marine — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0194', 'perfumes/stock-mh0194-960.webp', null, 'Inspired by Bulgari Aqua Marine — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0195', 'perfumes/stock-mh0195-480.webp', null, 'Inspired by Bulgari Wood Essence — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0195', 'perfumes/stock-mh0195-960.webp', null, 'Inspired by Bulgari Wood Essence — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-mh0196', 'perfumes/stock-mh0196-480.webp', null, 'Inspired by Burberry Mr Burberry — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0196', 'perfumes/stock-mh0196-960.webp', null, 'Inspired by Burberry Mr Burberry — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0197', 'perfumes/stock-mh0197-480.webp', null, 'Offer Bundle: 6 Variety Discovery Set — Make My Perfume 6-bottle cream linen discovery gift set coffret box', 1, 'mmp-unique:mmp-discovery'),
  ('stock-mh0197', 'perfumes/stock-mh0197-960.webp', null, 'Offer Bundle: 6 Variety Discovery Set — Make My Perfume 6-bottle cream linen discovery gift set coffret box', 2, 'mmp-unique:mmp-discovery'),
  ('stock-mh0198', 'perfumes/stock-mh0198-480.webp', null, 'Inspired by Burberry Weekend — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0198', 'perfumes/stock-mh0198-960.webp', null, 'Inspired by Burberry Weekend — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0199', 'perfumes/stock-mh0199-480.webp', null, 'Inspired by Byredo Rose of No Mans Land — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0199', 'perfumes/stock-mh0199-960.webp', null, 'Inspired by Byredo Rose of No Mans Land — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0200', 'perfumes/stock-mh0200-480.webp', null, 'Inspired by Calvin Klein One — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0200', 'perfumes/stock-mh0200-960.webp', null, 'Inspired by Calvin Klein One — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0201', 'perfumes/stock-mh0201-480.webp', null, 'Inspired by Calvin Klein Eternity — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0201', 'perfumes/stock-mh0201-960.webp', null, 'Inspired by Calvin Klein Eternity — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0202', 'perfumes/stock-mh0202-480.webp', null, 'Inspired by Calvin Klein Be — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0202', 'perfumes/stock-mh0202-960.webp', null, 'Inspired by Calvin Klein Be — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0203', 'perfumes/stock-mh0203-480.webp', null, 'Inspired by Carolina Herrera 212nyc — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0203', 'perfumes/stock-mh0203-960.webp', null, 'Inspired by Carolina Herrera 212nyc — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0204', 'perfumes/stock-mh0204-480.webp', null, 'Inspired by Carolina Herrera 212sexy — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0204', 'perfumes/stock-mh0204-960.webp', null, 'Inspired by Carolina Herrera 212sexy — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0205', 'perfumes/stock-mh0205-480.webp', null, 'Inspired by Carolina Herrera VIP — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0205', 'perfumes/stock-mh0205-960.webp', null, 'Inspired by Carolina Herrera VIP — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0206', 'perfumes/stock-mh0206-480.webp', null, 'Inspired by Carolina Herrera Bad Boy — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0206', 'perfumes/stock-mh0206-960.webp', null, 'Inspired by Carolina Herrera Bad Boy — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0207', 'perfumes/stock-mh0207-480.webp', null, 'Inspired by Chanel Allure Homme Sports — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0207', 'perfumes/stock-mh0207-960.webp', null, 'Inspired by Chanel Allure Homme Sports — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0208', 'perfumes/stock-mh0208-480.webp', null, 'Inspired by Chanel Bleu de Chanel — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0208', 'perfumes/stock-mh0208-960.webp', null, 'Inspired by Chanel Bleu de Chanel — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0209', 'perfumes/stock-mh0209-480.webp', null, 'Inspired by Chopard Oud Malaki — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0209', 'perfumes/stock-mh0209-960.webp', null, 'Inspired by Chopard Oud Malaki — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0210', 'perfumes/stock-mh0210-480.webp', null, 'Inspired by Christian Dior Homme Intense — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0210', 'perfumes/stock-mh0210-960.webp', null, 'Inspired by Christian Dior Homme Intense — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0211', 'perfumes/stock-mh0211-480.webp', null, 'Inspired by Christian Dior Sauvage — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0211', 'perfumes/stock-mh0211-960.webp', null, 'Inspired by Christian Dior Sauvage — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0212', 'perfumes/stock-mh0212-480.webp', null, 'Inspired by Christian Dior Sauvage Elixir — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0212', 'perfumes/stock-mh0212-960.webp', null, 'Inspired by Christian Dior Sauvage Elixir — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0215', 'perfumes/stock-mh0215-480.webp', null, 'Inspired by Clinique Happy — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0215', 'perfumes/stock-mh0215-960.webp', null, 'Inspired by Clinique Happy — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-5ad46533', 'perfumes/stock-nobc-5ad46533-480.webp', null, 'Inspired by CR7 — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-nobc-5ad46533', 'perfumes/stock-nobc-5ad46533-960.webp', null, 'Inspired by CR7 — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0216', 'perfumes/stock-mh0216-480.webp', null, 'Inspired by Creed Aventus — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0216', 'perfumes/stock-mh0216-960.webp', null, 'Inspired by Creed Aventus — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0217', 'perfumes/stock-mh0217-480.webp', null, 'Inspired by Creed Millesime Imperial — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0217', 'perfumes/stock-mh0217-960.webp', null, 'Inspired by Creed Millesime Imperial — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0218', 'perfumes/stock-mh0218-480.webp', null, 'Inspired by Creed Silver Mountain Water — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0218', 'perfumes/stock-mh0218-960.webp', null, 'Inspired by Creed Silver Mountain Water — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0219', 'perfumes/stock-mh0219-480.webp', null, 'Inspired by Davidoff Cool Water — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0219', 'perfumes/stock-mh0219-960.webp', null, 'Inspired by Davidoff Cool Water — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0220', 'perfumes/stock-mh0220-480.webp', null, 'Inspired by Davidoff Cool Water Game — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0220', 'perfumes/stock-mh0220-960.webp', null, 'Inspired by Davidoff Cool Water Game — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-nobc-848d30c1', 'perfumes/stock-nobc-848d30c1-480.webp', null, 'Inspired by Dior Fahrenheit — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-848d30c1', 'perfumes/stock-nobc-848d30c1-960.webp', null, 'Inspired by Dior Fahrenheit — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0221', 'perfumes/stock-mh0221-480.webp', null, 'Inspired by Diptyque Tamdao — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0221', 'perfumes/stock-mh0221-960.webp', null, 'Inspired by Diptyque Tamdao — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-mh0213', 'perfumes/stock-mh0213-480.webp', null, 'Inspired by Dolce & Gabbana K — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0213', 'perfumes/stock-mh0213-960.webp', null, 'Inspired by Dolce & Gabbana K — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0214', 'perfumes/stock-mh0214-480.webp', null, 'Inspired by Dolce & Gabbana Velvet Desert Oud — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0214', 'perfumes/stock-mh0214-960.webp', null, 'Inspired by Dolce & Gabbana Velvet Desert Oud — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0222', 'perfumes/stock-mh0222-480.webp', null, 'Inspired by Dolce & Gabbana Light Blue Intense — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0222', 'perfumes/stock-mh0222-960.webp', null, 'Inspired by Dolce & Gabbana Light Blue Intense — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0223', 'perfumes/stock-mh0223-480.webp', null, 'Inspired by Dolce & Gabbana The One — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0223', 'perfumes/stock-mh0223-960.webp', null, 'Inspired by Dolce & Gabbana The One — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0224', 'perfumes/stock-mh0224-480.webp', null, 'Inspired by Dunhill Desire Blue — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0224', 'perfumes/stock-mh0224-960.webp', null, 'Inspired by Dunhill Desire Blue — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0225', 'perfumes/stock-mh0225-480.webp', null, 'Inspired by Dunhill Desire Red — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0225', 'perfumes/stock-mh0225-960.webp', null, 'Inspired by Dunhill Desire Red — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0226', 'perfumes/stock-mh0226-480.webp', null, 'Inspired by Dunhill Icon — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0226', 'perfumes/stock-mh0226-960.webp', null, 'Inspired by Dunhill Icon — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0227', 'perfumes/stock-mh0227-480.webp', null, 'Inspired by Fendi Life Essence — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0227', 'perfumes/stock-mh0227-960.webp', null, 'Inspired by Fendi Life Essence — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-mh0228', 'perfumes/stock-mh0228-480.webp', null, 'Inspired by Ferrari Black — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0228', 'perfumes/stock-mh0228-960.webp', null, 'Inspired by Ferrari Black — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0229', 'perfumes/stock-mh0229-480.webp', null, 'Inspired by Ferrari Passion — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0229', 'perfumes/stock-mh0229-960.webp', null, 'Inspired by Ferrari Passion — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0230', 'perfumes/stock-mh0230-480.webp', null, 'Inspired by Giorgio Armani Acqua di Gio — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0230', 'perfumes/stock-mh0230-960.webp', null, 'Inspired by Giorgio Armani Acqua di Gio — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0231', 'perfumes/stock-mh0231-480.webp', null, 'Inspired by Giorgio Armani Profumo — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0231', 'perfumes/stock-mh0231-960.webp', null, 'Inspired by Giorgio Armani Profumo — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0232', 'perfumes/stock-mh0232-480.webp', null, 'Inspired by Giorgio Armani Profondo — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0232', 'perfumes/stock-mh0232-960.webp', null, 'Inspired by Giorgio Armani Profondo — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0233', 'perfumes/stock-mh0233-480.webp', null, 'Inspired by Giorgio Armani Code Absolu — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0233', 'perfumes/stock-mh0233-960.webp', null, 'Inspired by Giorgio Armani Code Absolu — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0234', 'perfumes/stock-mh0234-480.webp', null, 'Inspired by Giorgio Armani Stronger With You — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0234', 'perfumes/stock-mh0234-960.webp', null, 'Inspired by Giorgio Armani Stronger With You — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0235', 'perfumes/stock-mh0235-480.webp', null, 'Inspired by Giorgio Armani Black Oud Profumo — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0235', 'perfumes/stock-mh0235-960.webp', null, 'Inspired by Giorgio Armani Black Oud Profumo — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0236', 'perfumes/stock-mh0236-480.webp', null, 'Inspired by Giorgio Armani Prive Oud Royale — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0236', 'perfumes/stock-mh0236-960.webp', null, 'Inspired by Giorgio Armani Prive Oud Royale — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-mh0237', 'perfumes/stock-mh0237-480.webp', null, 'Inspired by Givenchy Blue Label — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0237', 'perfumes/stock-mh0237-960.webp', null, 'Inspired by Givenchy Blue Label — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0238', 'perfumes/stock-mh0238-480.webp', null, 'Inspired by Givenchy Gentleman — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0238', 'perfumes/stock-mh0238-960.webp', null, 'Inspired by Givenchy Gentleman — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0239', 'perfumes/stock-mh0239-480.webp', null, 'Inspired by Gucci Guilty — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0239', 'perfumes/stock-mh0239-960.webp', null, 'Inspired by Gucci Guilty — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0240', 'perfumes/stock-mh0240-480.webp', null, 'Inspired by Gucci Oud — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0240', 'perfumes/stock-mh0240-960.webp', null, 'Inspired by Gucci Oud — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0241', 'perfumes/stock-mh0241-480.webp', null, 'Inspired by Gucci Voice of The Snake — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0241', 'perfumes/stock-mh0241-960.webp', null, 'Inspired by Gucci Voice of The Snake — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0242', 'perfumes/stock-mh0242-480.webp', null, 'Inspired by Gucci Guilty Intense — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0242', 'perfumes/stock-mh0242-960.webp', null, 'Inspired by Gucci Guilty Intense — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0243', 'perfumes/stock-mh0243-480.webp', null, 'Inspired by Hermes Terre de Hermes — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0243', 'perfumes/stock-mh0243-960.webp', null, 'Inspired by Hermes Terre de Hermes — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-nobc-bdf6b8ec', 'perfumes/stock-nobc-bdf6b8ec-480.webp', null, 'Inspired by Hugo Boss Scent — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-bdf6b8ec', 'perfumes/stock-nobc-bdf6b8ec-960.webp', null, 'Inspired by Hugo Boss Scent — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0244', 'perfumes/stock-mh0244-480.webp', null, 'Inspired by Hugo Boss Orange Man — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0244', 'perfumes/stock-mh0244-960.webp', null, 'Inspired by Hugo Boss Orange Man — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0245', 'perfumes/stock-mh0245-480.webp', null, 'Inspired by Hugo Boss Bottled Night — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0245', 'perfumes/stock-mh0245-960.webp', null, 'Inspired by Hugo Boss Bottled Night — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0246', 'perfumes/stock-mh0246-480.webp', null, 'Inspired by Hugo Boss Hugo Man — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0246', 'perfumes/stock-mh0246-960.webp', null, 'Inspired by Hugo Boss Hugo Man — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0247', 'perfumes/stock-mh0247-480.webp', null, 'Inspired by Issey Miyake Pour Homme — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0247', 'perfumes/stock-mh0247-960.webp', null, 'Inspired by Issey Miyake Pour Homme — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0248', 'perfumes/stock-mh0248-480.webp', null, 'Inspired by Issey Miyake Intense — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0248', 'perfumes/stock-mh0248-960.webp', null, 'Inspired by Issey Miyake Intense — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-nobc-f78e84d9', 'perfumes/stock-nobc-f78e84d9-480.webp', null, 'Inspired by Jaguar Classic — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-f78e84d9', 'perfumes/stock-nobc-f78e84d9-960.webp', null, 'Inspired by Jaguar Classic — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0249', 'perfumes/stock-mh0249-480.webp', null, 'Inspired by Jean Paul Gaultier Ultra Male — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0249', 'perfumes/stock-mh0249-960.webp', null, 'Inspired by Jean Paul Gaultier Ultra Male — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0250', 'perfumes/stock-mh0250-480.webp', null, 'Inspired by Jean Paul Gaultier le Male le Parfum — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0250', 'perfumes/stock-mh0250-960.webp', null, 'Inspired by Jean Paul Gaultier le Male le Parfum — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-3afa4379', 'perfumes/stock-nobc-3afa4379-480.webp', null, 'Inspired by Jean Paul Gaultier le Male — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-nobc-3afa4379', 'perfumes/stock-nobc-3afa4379-960.webp', null, 'Inspired by Jean Paul Gaultier le Male — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0252', 'perfumes/stock-mh0252-480.webp', null, 'Inspired by Jimmy Choo Choo — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0252', 'perfumes/stock-mh0252-960.webp', null, 'Inspired by Jimmy Choo Choo — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-mh0251', 'perfumes/stock-mh0251-480.webp', null, 'Inspired by Jpg Scandal — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0251', 'perfumes/stock-mh0251-960.webp', null, 'Inspired by Jpg Scandal — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0253', 'perfumes/stock-mh0253-480.webp', null, 'Inspired by Kilian Black Phantom — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0253', 'perfumes/stock-mh0253-960.webp', null, 'Inspired by Kilian Black Phantom — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0254', 'perfumes/stock-mh0254-480.webp', null, 'Inspired by Kilian Angels Share — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0254', 'perfumes/stock-mh0254-960.webp', null, 'Inspired by Kilian Angels Share — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0255', 'perfumes/stock-mh0255-480.webp', null, 'Inspired by Kilian Intoxicated — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0255', 'perfumes/stock-mh0255-960.webp', null, 'Inspired by Kilian Intoxicated — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0256', 'perfumes/stock-mh0256-480.webp', null, 'Inspired by Lacoste 12.12. Black — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0256', 'perfumes/stock-mh0256-960.webp', null, 'Inspired by Lacoste 12.12. Black — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0257', 'perfumes/stock-mh0257-480.webp', null, 'Inspired by Lacoste Red — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0257', 'perfumes/stock-mh0257-960.webp', null, 'Inspired by Lacoste Red — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0258', 'perfumes/stock-mh0258-480.webp', null, 'Inspired by Lancome Oud Boutique — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0258', 'perfumes/stock-mh0258-960.webp', null, 'Inspired by Lancome Oud Boutique — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0259', 'perfumes/stock-mh0259-480.webp', null, 'Inspired by Louis Vuitton Afternoon Swim — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0259', 'perfumes/stock-mh0259-960.webp', null, 'Inspired by Louis Vuitton Afternoon Swim — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0260', 'perfumes/stock-mh0260-480.webp', null, 'Inspired by Louis Vuitton Ombre Nomade — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0260', 'perfumes/stock-mh0260-960.webp', null, 'Inspired by Louis Vuitton Ombre Nomade — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-4322809f', 'perfumes/stock-nobc-4322809f-480.webp', null, 'Inspired by Louis Vuitton Imagination — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-4322809f', 'perfumes/stock-nobc-4322809f-960.webp', null, 'Inspired by Louis Vuitton Imagination — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-ddc27373', 'perfumes/stock-nobc-ddc27373-480.webp', null, 'Inspired by Louis Vuitton Pacific Chill — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-nobc-ddc27373', 'perfumes/stock-nobc-ddc27373-960.webp', null, 'Inspired by Louis Vuitton Pacific Chill — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0261', 'perfumes/stock-mh0261-480.webp', null, 'Inspired by Maison Francis Kurkdjian Baccarat Rouge 540 — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0261', 'perfumes/stock-mh0261-960.webp', null, 'Inspired by Maison Francis Kurkdjian Baccarat Rouge 540 — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0262', 'perfumes/stock-mh0262-480.webp', null, 'Inspired by Mancera Red Tobacco — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0262', 'perfumes/stock-mh0262-960.webp', null, 'Inspired by Mancera Red Tobacco — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0263', 'perfumes/stock-mh0263-480.webp', null, 'Inspired by Mancera Roses Vanilla — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0263', 'perfumes/stock-mh0263-960.webp', null, 'Inspired by Mancera Roses Vanilla — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0264', 'perfumes/stock-mh0264-480.webp', null, 'Inspired by Mercedes Benz Men — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0264', 'perfumes/stock-mh0264-960.webp', null, 'Inspired by Mercedes Benz Men — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0265', 'perfumes/stock-mh0265-480.webp', null, 'Inspired by Montblanc Emblem — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0265', 'perfumes/stock-mh0265-960.webp', null, 'Inspired by Montblanc Emblem — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0266', 'perfumes/stock-mh0266-480.webp', null, 'Inspired by Montblanc Explorer — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0266', 'perfumes/stock-mh0266-960.webp', null, 'Inspired by Montblanc Explorer — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0267', 'perfumes/stock-mh0267-480.webp', null, 'Inspired by Montblanc Legend — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0267', 'perfumes/stock-mh0267-960.webp', null, 'Inspired by Montblanc Legend — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0268', 'perfumes/stock-mh0268-480.webp', null, 'Inspired by Moschino Toy Boy — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0268', 'perfumes/stock-mh0268-960.webp', null, 'Inspired by Moschino Toy Boy — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0269', 'perfumes/stock-mh0269-480.webp', null, 'Inspired by Nasomatto Black Afgano — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0269', 'perfumes/stock-mh0269-960.webp', null, 'Inspired by Nasomatto Black Afgano — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0270', 'perfumes/stock-mh0270-480.webp', null, 'Inspired by Paco Rabanne Black Xs — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0270', 'perfumes/stock-mh0270-960.webp', null, 'Inspired by Paco Rabanne Black Xs — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0271', 'perfumes/stock-mh0271-480.webp', null, 'Inspired by Paco Rabanne Invictus — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0271', 'perfumes/stock-mh0271-960.webp', null, 'Inspired by Paco Rabanne Invictus — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0272', 'perfumes/stock-mh0272-480.webp', null, 'Inspired by Paco Rabanne One Million — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0272', 'perfumes/stock-mh0272-960.webp', null, 'Inspired by Paco Rabanne One Million — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0273', 'perfumes/stock-mh0273-480.webp', null, 'Inspired by Paco Rabanne One Million Lucky — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0273', 'perfumes/stock-mh0273-960.webp', null, 'Inspired by Paco Rabanne One Million Lucky — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0274', 'perfumes/stock-mh0274-480.webp', null, 'Inspired by Paco Rabanne One Million Prive — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0274', 'perfumes/stock-mh0274-960.webp', null, 'Inspired by Paco Rabanne One Million Prive — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-nobc-41239083', 'perfumes/stock-nobc-41239083-480.webp', null, 'Inspired by Paco Rabanne One Million Elixir — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-41239083', 'perfumes/stock-nobc-41239083-960.webp', null, 'Inspired by Paco Rabanne One Million Elixir — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0275', 'perfumes/stock-mh0275-480.webp', null, 'Inspired by Parfums de Marly Pegasus — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0275', 'perfumes/stock-mh0275-960.webp', null, 'Inspired by Parfums de Marly Pegasus — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-mh0276', 'perfumes/stock-mh0276-480.webp', null, 'Inspired by Parfums de Marly Herod — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0276', 'perfumes/stock-mh0276-960.webp', null, 'Inspired by Parfums de Marly Herod — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0277', 'perfumes/stock-mh0277-480.webp', null, 'Inspired by Parfums de Marly Layton — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0277', 'perfumes/stock-mh0277-960.webp', null, 'Inspired by Parfums de Marly Layton — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0278', 'perfumes/stock-mh0278-480.webp', null, 'Inspired by Prada L''homme — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0278', 'perfumes/stock-mh0278-960.webp', null, 'Inspired by Prada L''homme — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0279', 'perfumes/stock-mh0279-480.webp', null, 'Inspired by Prada L''homme Intense — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0279', 'perfumes/stock-mh0279-960.webp', null, 'Inspired by Prada L''homme Intense — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0280', 'perfumes/stock-mh0280-480.webp', null, 'Inspired by Prada Luna Rossa Carbon — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0280', 'perfumes/stock-mh0280-960.webp', null, 'Inspired by Prada Luna Rossa Carbon — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0281', 'perfumes/stock-mh0281-480.webp', null, 'Inspired by Ralph Lauren Polo Blue — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0281', 'perfumes/stock-mh0281-960.webp', null, 'Inspired by Ralph Lauren Polo Blue — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-nobc-7d21fba2', 'perfumes/stock-nobc-7d21fba2-480.webp', null, 'Inspired by Rasasi Hawas — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-7d21fba2', 'perfumes/stock-nobc-7d21fba2-960.webp', null, 'Inspired by Rasasi Hawas — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0282', 'perfumes/stock-mh0282-480.webp', null, 'Inspired by Rasasi Blue For Men — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0282', 'perfumes/stock-mh0282-960.webp', null, 'Inspired by Rasasi Blue For Men — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0283', 'perfumes/stock-mh0283-480.webp', null, 'Inspired by Rasasi Daarej — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0283', 'perfumes/stock-mh0283-960.webp', null, 'Inspired by Rasasi Daarej — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0284', 'perfumes/stock-mh0284-480.webp', null, 'Inspired by Roja Dove Amber Aoud — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0284', 'perfumes/stock-mh0284-960.webp', null, 'Inspired by Roja Dove Amber Aoud — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0285', 'perfumes/stock-mh0285-480.webp', null, 'Inspired by Roja Dove Elysium — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0285', 'perfumes/stock-mh0285-960.webp', null, 'Inspired by Roja Dove Elysium — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0286', 'perfumes/stock-mh0286-480.webp', null, 'Inspired by Thierry Mugler Amen Pure Havane — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0286', 'perfumes/stock-mh0286-960.webp', null, 'Inspired by Thierry Mugler Amen Pure Havane — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0287', 'perfumes/stock-mh0287-480.webp', null, 'Inspired by Tom Ford Lost Cherry — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0287', 'perfumes/stock-mh0287-960.webp', null, 'Inspired by Tom Ford Lost Cherry — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0288', 'perfumes/stock-mh0288-480.webp', null, 'Inspired by Tom Ford Ombre Leather — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0288', 'perfumes/stock-mh0288-960.webp', null, 'Inspired by Tom Ford Ombre Leather — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0289', 'perfumes/stock-mh0289-480.webp', null, 'Inspired by Tom Ford Tuscan Leather — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0289', 'perfumes/stock-mh0289-960.webp', null, 'Inspired by Tom Ford Tuscan Leather — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0290', 'perfumes/stock-mh0290-480.webp', null, 'Inspired by Tom Ford Oud Fleur — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0290', 'perfumes/stock-mh0290-960.webp', null, 'Inspired by Tom Ford Oud Fleur — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0291', 'perfumes/stock-mh0291-480.webp', null, 'Inspired by Tom Ford Oud Wood — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 1, 'mmp-unique:mmp-attar'),
  ('stock-mh0291', 'perfumes/stock-mh0291-960.webp', null, 'Inspired by Tom Ford Oud Wood — Make My Perfume concentrated perfume oil vial beside golden compounding flask', 2, 'mmp-unique:mmp-attar'),
  ('stock-mh0292', 'perfumes/stock-mh0292-480.webp', null, 'Inspired by Tom Ford Tobacco Vanilla — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0292', 'perfumes/stock-mh0292-960.webp', null, 'Inspired by Tom Ford Tobacco Vanilla — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-8a3aae16', 'perfumes/stock-nobc-8a3aae16-480.webp', null, 'Inspired by Tom Ford Noir Extreme — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-nobc-8a3aae16', 'perfumes/stock-nobc-8a3aae16-960.webp', null, 'Inspired by Tom Ford Noir Extreme — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-nobc-16683696', 'perfumes/stock-nobc-16683696-480.webp', null, 'Inspired by Tom Ford Black Orchid — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-nobc-16683696', 'perfumes/stock-nobc-16683696-960.webp', null, 'Inspired by Tom Ford Black Orchid — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0293', 'perfumes/stock-mh0293-480.webp', null, 'Inspired by Tommy Hilfiger Tommy Boy — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0293', 'perfumes/stock-mh0293-960.webp', null, 'Inspired by Tommy Hilfiger Tommy Boy — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0294', 'perfumes/stock-mh0294-480.webp', null, 'Inspired by Versace Dylan Blue — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0294', 'perfumes/stock-mh0294-960.webp', null, 'Inspired by Versace Dylan Blue — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0295', 'perfumes/stock-mh0295-480.webp', null, 'Inspired by Versace Eros — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0295', 'perfumes/stock-mh0295-960.webp', null, 'Inspired by Versace Eros — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0296', 'perfumes/stock-mh0296-480.webp', null, 'Inspired by Versace Pour Homme — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0296', 'perfumes/stock-mh0296-960.webp', null, 'Inspired by Versace Pour Homme — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-ae0cb4c1', 'perfumes/stock-nobc-ae0cb4c1-480.webp', null, 'Inspired by Viktor & Rolf Spicebomb Extreme — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-ae0cb4c1', 'perfumes/stock-nobc-ae0cb4c1-960.webp', null, 'Inspired by Viktor & Rolf Spicebomb Extreme — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0298', 'perfumes/stock-mh0298-480.webp', null, 'Inspired by YSL Y — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 1, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0298', 'perfumes/stock-mh0298-960.webp', null, 'Inspired by YSL Y — Make My Perfume smoked charcoal bottle with golden pineapple, birch bark, and oakmoss', 2, 'mmp-unique:mmp-birch-smoke'),
  ('stock-mh0299', 'perfumes/stock-mh0299-480.webp', null, 'Inspired by YSL Tuxedo — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0299', 'perfumes/stock-mh0299-960.webp', null, 'Inspired by YSL Tuxedo — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0300', 'perfumes/stock-mh0300-480.webp', null, 'Inspired by YSL Supreme Bouquet — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 1, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0300', 'perfumes/stock-mh0300-960.webp', null, 'Inspired by YSL Supreme Bouquet — Make My Perfume amber bottle with hammered gold cap, aged oud wood, and saffron threads', 2, 'mmp-unique:mmp-oud-saffron'),
  ('stock-mh0301', 'perfumes/stock-mh0301-480.webp', null, 'Inspired by YSL la Nuit de Lhomme — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0301', 'perfumes/stock-mh0301-960.webp', null, 'Inspired by YSL la Nuit de Lhomme — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0297', 'perfumes/stock-mh0297-480.webp', null, 'Inspired by YSL Myself — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 1, 'mmp-unique:mmp-flagship'),
  ('stock-mh0297', 'perfumes/stock-mh0297-960.webp', null, 'Inspired by YSL Myself — Make My Perfume signature matte-black bottle with knurled gold cap and cream box', 2, 'mmp-unique:mmp-flagship'),
  ('stock-mh0302', 'perfumes/stock-mh0302-480.webp', null, 'Inspired by Britney Spears Fantasy — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0302', 'perfumes/stock-mh0302-960.webp', null, 'Inspired by Britney Spears Fantasy — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0303', 'perfumes/stock-mh0303-480.webp', null, 'Inspired by Burberry Body — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0303', 'perfumes/stock-mh0303-960.webp', null, 'Inspired by Burberry Body — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0304', 'perfumes/stock-mh0304-480.webp', null, 'Inspired by Burberry My Burberry — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0304', 'perfumes/stock-mh0304-960.webp', null, 'Inspired by Burberry My Burberry — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0305', 'perfumes/stock-mh0305-480.webp', null, 'Inspired by Calvin Klein Eternity — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0305', 'perfumes/stock-mh0305-960.webp', null, 'Inspired by Calvin Klein Eternity — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0306', 'perfumes/stock-mh0306-480.webp', null, 'Inspired by Calvin Klein Euphoria — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0306', 'perfumes/stock-mh0306-960.webp', null, 'Inspired by Calvin Klein Euphoria — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0307', 'perfumes/stock-mh0307-480.webp', null, 'Inspired by Carolina Herrera Good Girl — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0307', 'perfumes/stock-mh0307-960.webp', null, 'Inspired by Carolina Herrera Good Girl — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0308', 'perfumes/stock-mh0308-480.webp', null, 'Inspired by Chanel No. 5 — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0308', 'perfumes/stock-mh0308-960.webp', null, 'Inspired by Chanel No. 5 — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0309', 'perfumes/stock-mh0309-480.webp', null, 'Inspired by Chanel Chance — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0309', 'perfumes/stock-mh0309-960.webp', null, 'Inspired by Chanel Chance — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0310', 'perfumes/stock-mh0310-480.webp', null, 'Inspired by Chanel Coco Mademoiselle — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0310', 'perfumes/stock-mh0310-960.webp', null, 'Inspired by Chanel Coco Mademoiselle — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0311', 'perfumes/stock-mh0311-480.webp', null, 'Inspired by Christian Dior Hypnotic Poison — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0311', 'perfumes/stock-mh0311-960.webp', null, 'Inspired by Christian Dior Hypnotic Poison — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0312', 'perfumes/stock-mh0312-480.webp', null, 'Inspired by Christian Dior Jadore — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0312', 'perfumes/stock-mh0312-960.webp', null, 'Inspired by Christian Dior Jadore — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0313', 'perfumes/stock-mh0313-480.webp', null, 'Inspired by Christian Dior Rose Kabuki — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0313', 'perfumes/stock-mh0313-960.webp', null, 'Inspired by Christian Dior Rose Kabuki — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0314', 'perfumes/stock-mh0314-480.webp', null, 'Inspired by Davidoff Cool Water — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0314', 'perfumes/stock-mh0314-960.webp', null, 'Inspired by Davidoff Cool Water — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0315', 'perfumes/stock-mh0315-480.webp', null, 'Inspired by Davidoff Echo — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0315', 'perfumes/stock-mh0315-960.webp', null, 'Inspired by Davidoff Echo — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-nobc-71bd10f6', 'perfumes/stock-nobc-71bd10f6-480.webp', null, 'Inspired by Dior Miss Dior — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-nobc-71bd10f6', 'perfumes/stock-nobc-71bd10f6-960.webp', null, 'Inspired by Dior Miss Dior — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0316', 'perfumes/stock-mh0316-480.webp', null, 'Inspired by Dkny Be Delicious — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0316', 'perfumes/stock-mh0316-960.webp', null, 'Inspired by Dkny Be Delicious — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0317', 'perfumes/stock-mh0317-480.webp', null, 'Inspired by Dolce & Gabbana Light Blue — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 1, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0317', 'perfumes/stock-mh0317-960.webp', null, 'Inspired by Dolce & Gabbana Light Blue — Make My Perfume deep sapphire crystal bottle on coastal slate with sea salt', 2, 'mmp-unique:mmp-aquatic-marine'),
  ('stock-mh0318', 'perfumes/stock-mh0318-480.webp', null, 'Inspired by Escada Taj Sunset — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0318', 'perfumes/stock-mh0318-960.webp', null, 'Inspired by Escada Taj Sunset — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0319', 'perfumes/stock-mh0319-480.webp', null, 'Inspired by Escada Island Kiss — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0319', 'perfumes/stock-mh0319-960.webp', null, 'Inspired by Escada Island Kiss — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0320', 'perfumes/stock-mh0320-480.webp', null, 'Inspired by Giorgio Armani Si — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0320', 'perfumes/stock-mh0320-960.webp', null, 'Inspired by Giorgio Armani Si — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0321', 'perfumes/stock-mh0321-480.webp', null, 'Inspired by Giorgio Armani My Way — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0321', 'perfumes/stock-mh0321-960.webp', null, 'Inspired by Giorgio Armani My Way — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0322', 'perfumes/stock-mh0322-480.webp', null, 'Inspired by Gucci Bloom — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0322', 'perfumes/stock-mh0322-960.webp', null, 'Inspired by Gucci Bloom — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0323', 'perfumes/stock-mh0323-480.webp', null, 'Inspired by Gucci Flora — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0323', 'perfumes/stock-mh0323-960.webp', null, 'Inspired by Gucci Flora — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0324', 'perfumes/stock-mh0324-480.webp', null, 'Inspired by Gucci Rush — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0324', 'perfumes/stock-mh0324-960.webp', null, 'Inspired by Gucci Rush — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0325', 'perfumes/stock-mh0325-480.webp', null, 'Inspired by Hugo Boss Orange — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0325', 'perfumes/stock-mh0325-960.webp', null, 'Inspired by Hugo Boss Orange — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0326', 'perfumes/stock-mh0326-480.webp', null, 'Inspired by Kayali Utopia Vanilla Coco 21 — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0326', 'perfumes/stock-mh0326-960.webp', null, 'Inspired by Kayali Utopia Vanilla Coco 21 — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0327', 'perfumes/stock-mh0327-480.webp', null, 'Inspired by Kayali Eden Juicy Apple — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0327', 'perfumes/stock-mh0327-960.webp', null, 'Inspired by Kayali Eden Juicy Apple — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0328', 'perfumes/stock-mh0328-480.webp', null, 'Inspired by Lancome Poeme — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0328', 'perfumes/stock-mh0328-960.webp', null, 'Inspired by Lancome Poeme — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0329', 'perfumes/stock-mh0329-480.webp', null, 'Inspired by Narciso Rodriguez — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0329', 'perfumes/stock-mh0329-960.webp', null, 'Inspired by Narciso Rodriguez — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0330', 'perfumes/stock-mh0330-480.webp', null, 'Inspired by Paco Rabanne Black Xs Woman — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0330', 'perfumes/stock-mh0330-960.webp', null, 'Inspired by Paco Rabanne Black Xs Woman — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0331', 'perfumes/stock-mh0331-480.webp', null, 'Inspired by Paco Rabanne Lady Million — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0331', 'perfumes/stock-mh0331-960.webp', null, 'Inspired by Paco Rabanne Lady Million — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0332', 'perfumes/stock-mh0332-480.webp', null, 'Inspired by Paco Rabanne Olympia — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0332', 'perfumes/stock-mh0332-960.webp', null, 'Inspired by Paco Rabanne Olympia — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0333', 'perfumes/stock-mh0333-480.webp', null, 'Inspired by Parfums de Marly Delina — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0333', 'perfumes/stock-mh0333-960.webp', null, 'Inspired by Parfums de Marly Delina — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0334', 'perfumes/stock-mh0334-480.webp', null, 'Inspired by Prada Candy — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0334', 'perfumes/stock-mh0334-960.webp', null, 'Inspired by Prada Candy — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-nobc-ef785c17', 'perfumes/stock-nobc-ef785c17-480.webp', null, 'Inspired by Prada Luna Rosa — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-nobc-ef785c17', 'perfumes/stock-nobc-ef785c17-960.webp', null, 'Inspired by Prada Luna Rosa — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0335', 'perfumes/stock-mh0335-480.webp', null, 'Inspired by Tom Ford Noir Woman — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0335', 'perfumes/stock-mh0335-960.webp', null, 'Inspired by Tom Ford Noir Woman — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-mh0336', 'perfumes/stock-mh0336-480.webp', null, 'Inspired by Versace Bright Crystal — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0336', 'perfumes/stock-mh0336-960.webp', null, 'Inspired by Versace Bright Crystal — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0337', 'perfumes/stock-mh0337-480.webp', null, 'Inspired by Versace Dylan Blue — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0337', 'perfumes/stock-mh0337-960.webp', null, 'Inspired by Versace Dylan Blue — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0338', 'perfumes/stock-mh0338-480.webp', null, 'Inspired by Versace Yellow Diamond — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0338', 'perfumes/stock-mh0338-960.webp', null, 'Inspired by Versace Yellow Diamond — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-nobc-95bbd19b', 'perfumes/stock-nobc-95bbd19b-480.webp', null, 'Inspired by Versace Crystal Noir — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 1, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-95bbd19b', 'perfumes/stock-nobc-95bbd19b-960.webp', null, 'Inspired by Versace Crystal Noir — Make My Perfume espresso-black bottle with cardamom, cinnamon, tobacco leaf, and leather', 2, 'mmp-unique:mmp-spiced-leather'),
  ('stock-nobc-a0c4ce00', 'perfumes/stock-nobc-a0c4ce00-480.webp', null, 'Inspired by Viktor & Rolf Flowerbomb — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-nobc-a0c4ce00', 'perfumes/stock-nobc-a0c4ce00-960.webp', null, 'Inspired by Viktor & Rolf Flowerbomb — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-nobc-45a93fdd', 'perfumes/stock-nobc-45a93fdd-480.webp', null, 'Inspired by Valentino Roma — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-nobc-45a93fdd', 'perfumes/stock-nobc-45a93fdd-960.webp', null, 'Inspired by Valentino Roma — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0339', 'perfumes/stock-mh0339-480.webp', null, 'Inspired by Victoria Secret Bombshell — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0339', 'perfumes/stock-mh0339-960.webp', null, 'Inspired by Victoria Secret Bombshell — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0340', 'perfumes/stock-mh0340-480.webp', null, 'Inspired by Victoria Secret Pink Diamond — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0340', 'perfumes/stock-mh0340-960.webp', null, 'Inspired by Victoria Secret Pink Diamond — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig'),
  ('stock-mh0341', 'perfumes/stock-mh0341-480.webp', null, 'Inspired by Victoria Secret Bombshell Paradise — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 1, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0341', 'perfumes/stock-mh0341-960.webp', null, 'Inspired by Victoria Secret Bombshell Paradise — Make My Perfume frosted celadon bottle with fresh halved bergamot and mint', 2, 'mmp-unique:mmp-fresh-citrus'),
  ('stock-mh0342', 'perfumes/stock-mh0342-480.webp', null, 'Inspired by Victoria Secret Very Sexy — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0342', 'perfumes/stock-mh0342-960.webp', null, 'Inspired by Victoria Secret Very Sexy — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0343', 'perfumes/stock-mh0343-480.webp', null, 'Inspired by Victoria Secret Very Sexy Now — Square clear glass bottle filled with golden amber extract in crisp studio light', 1, 'mmp-unique:amber-veil'),
  ('stock-mh0343', 'perfumes/stock-mh0343-960.webp', null, 'Inspired by Victoria Secret Very Sexy Now — Square clear glass bottle filled with golden amber extract in crisp studio light', 2, 'mmp-unique:amber-veil'),
  ('stock-mh0344', 'perfumes/stock-mh0344-480.webp', null, 'Inspired by YSL Black Opium — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0344', 'perfumes/stock-mh0344-960.webp', null, 'Inspired by YSL Black Opium — Make My Perfume whiskey-amber bottle with coffee beans, vanilla pod, and resin crystal', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0345', 'perfumes/stock-mh0345-480.webp', null, 'Inspired by YSL Libre — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0345', 'perfumes/stock-mh0345-960.webp', null, 'Inspired by YSL Libre — Clear crystal gold-cap fragrance flacon labeled for Make My Perfume on cream silk satin', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0346', 'perfumes/stock-mh0346-480.webp', null, 'Inspired by YSL Mon Paris — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0346', 'perfumes/stock-mh0346-960.webp', null, 'Inspired by YSL Mon Paris — Ruby-tinted blush glass fragrance bottle photographed in sunlit studio light', 2, 'mmp-unique:velvet-fig')
) as v(product_key, storage_path, url, alt_text, sort_order, source)
join public.products p on p.product_key = v.product_key
on conflict (product_id, sort_order) do nothing;

commit;


