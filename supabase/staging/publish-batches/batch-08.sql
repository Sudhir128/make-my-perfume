-- Phase 4 Controlled Publish Batch 8 (3 products)
begin;

-- 1. Assign reviewed public title, slug, type, availability & metadata
update public.products p
set title = v.title,
    slug = v.slug,
    fragrance_type_id = coalesce((select id from public.fragrance_types where slug = v.ft_slug limit 1), p.fragrance_type_id),
    availability = v.availability,
    tagline = coalesce(nullif(p.tagline, ''), v.tagline),
    description = case when length(btrim(coalesce(p.description, ''))) > 0 then p.description else v.description end,
    approved_at = coalesce(p.approved_at, '2026-11-28T16:30:00Z'::timestamptz),
    published_at = coalesce(p.published_at, '2026-11-28T16:30:00Z'::timestamptz)
from (values
  ('stock-mh0344', 'Inspired by YSL Black Opium', 'inspired-by-ysl-black-opium', 'inspired-fragrance', 'preorder', 'Bottled to order across concentrated oils and EDP sprays.', 'Inspired by YSL Black Opium — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Pear, Pink Pepper, Orange Blossom.', '{"top":["Pear","Pink Pepper","Orange Blossom"],"heart":["Roasted Coffee","Jasmine","Bitter Almond"],"base":["Vanilla","Patchouli","Cedarwood"]}'::jsonb),
  ('stock-mh0345', 'Inspired by YSL Libre', 'inspired-by-ysl-libre', 'inspired-fragrance', 'preorder', 'Bottled to order across concentrated oils and EDP sprays.', 'Inspired by YSL Libre — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Lavender, Mandarin Orange, Blackcurrant.', '{"top":["Lavender","Mandarin Orange","Blackcurrant"],"heart":["Orange Blossom","Jasmine"],"base":["Madagascar Vanilla","Cedar","Musk"]}'::jsonb),
  ('stock-mh0346', 'Inspired by YSL Mon Paris', 'inspired-by-ysl-mon-paris', 'inspired-fragrance', 'preorder', 'Bottled to order across concentrated oils and EDP sprays.', 'Inspired by YSL Mon Paris — hand-blended inspired composition crafted at Make My Perfume Chennai, opening with Strawberry, Raspberry, Pear.', '{"top":["Strawberry","Raspberry","Pear","Bergamot"],"heart":["Datura","Peony","Orange Blossom","Jasmine"],"base":["Patchouli","White Musk","Ambroxan"]}'::jsonb)
) as v(product_key, title, slug, ft_slug, availability, tagline, description, notes)
where p.product_key = v.product_key;

-- 2. Activate priced variants & stamp Decision D4 oil/spray labels + inventory availability
update public.product_variants pv
set is_active = true,
    label = coalesce(vv.label, pv.label)
from (values
  ('MMP-MH0344-6ML', 'Concentrated Perfume Oil', 'preorder'),
  ('MMP-MH0344-12ML', 'Concentrated Perfume Oil', 'preorder'),
  ('MMP-MH0344-30ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0344-50ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0344-100ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0345-6ML', 'Concentrated Perfume Oil', 'preorder'),
  ('MMP-MH0345-12ML', 'Concentrated Perfume Oil', 'preorder'),
  ('MMP-MH0345-30ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0345-50ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0345-100ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0346-6ML', 'Concentrated Perfume Oil', 'preorder'),
  ('MMP-MH0346-12ML', 'Concentrated Perfume Oil', 'preorder'),
  ('MMP-MH0346-30ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0346-50ML', 'Eau de Parfum Spray', 'preorder'),
  ('MMP-MH0346-100ML', 'Eau de Parfum Spray', 'preorder')
) as vv(sku, label, availability)
where pv.sku = vv.sku
  and pv.price_inr > 0;

-- 3. Link categories & scent families
insert into public.product_categories (product_id, category_id)
select p.id, c.id
from (values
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

-- 4. Upsert uploaded public image URLs & mark verified
insert into public.product_images (product_id, storage_path, url, alt_text, sort_order, verification_status, source)
select p.id, vi.storage_path, vi.url, vi.alt_text, vi.sort_order, case when vi.url is not null then 'verified' else 'unverified' end, vi.source
from (values
  ('stock-mh0344', 'perfumes/stock-mh0344-480.webp', null, 'Inspired by YSL Black Opium bottle', 1, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0344', 'perfumes/stock-mh0344-960.webp', null, 'Inspired by YSL Black Opium bottle', 2, 'mmp-unique:mmp-amber-vanilla'),
  ('stock-mh0345', 'perfumes/stock-mh0345-480.webp', null, 'Inspired by YSL Libre bottle', 1, 'mmp-unique:saffron-neroli'),
  ('stock-mh0345', 'perfumes/stock-mh0345-960.webp', null, 'Inspired by YSL Libre bottle', 2, 'mmp-unique:saffron-neroli'),
  ('stock-mh0346', 'perfumes/stock-mh0346-480.webp', null, 'Inspired by YSL Mon Paris bottle', 1, 'mmp-unique:velvet-fig'),
  ('stock-mh0346', 'perfumes/stock-mh0346-960.webp', null, 'Inspired by YSL Mon Paris bottle', 2, 'mmp-unique:velvet-fig')
) as vi(product_key, storage_path, url, alt_text, sort_order, source)
join public.products p on p.product_key = vi.product_key
on conflict (product_id, sort_order) do update set
  storage_path = excluded.storage_path,
  url = coalesce(excluded.url, public.product_images.url),
  alt_text = excluded.alt_text,
  verification_status = case when coalesce(excluded.url, public.product_images.url) is not null then 'verified' else public.product_images.verification_status end,
  source = excluded.source;

-- 5. Promote ready products to published
update public.products p
set status = 'published'
where p.product_key in ('stock-mh0344', 'stock-mh0345', 'stock-mh0346')
  and p.title is not null
  and p.slug is not null
  and p.approved_at is not null
  and p.published_at is not null
  and exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active);

commit;
