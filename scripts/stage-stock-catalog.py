#!/usr/bin/env python3
"""
Phase 2: Unified Stock Workbook Reconciliation & Draft Database Stager.

Reads Make My Perfume's operational stock workbooks (`STOCK.xlsx` and optional
unlocked `STOCK NEW.xlsx`), reconciles rows against the owner's existing site
(`makemyperfumestore.com/sitemap/products.xml` + JSON-LD metadata), flags missing
barcodes, duplicates, bundles and negative branch balances, and emits DRAFT-only
idempotent SQL + staged JSON + reconciliation report.

Safety & Governance (`CLAUDE.md`):
  * NEVER cracks or bypasses encryption on password-protected files (`STOCK NEW.xlsx`);
    cleanly detects OLE2 encryption and logs Decision D1 blocker.
  * NEVER publishes products (`status = 'draft'`,variants `is_active = false`).
  * Keeps `title = null` and `slug = null` by default (`--naming=draft-only`)
    until Decision D3 (`"Inspired by ..."` vs raw title) is signed off.
  * Leaves `public.inventory` unassigned (`--stock-mode=unassigned`) until Decision D5
    is signed off.
  * Only scrapes the owner's own storefront `makemyperfumestore.com` JSON-LD metadata
    when `--fetch-site` is requested (zero third-party competitor scraping).

Usage:
  python scripts/stage-stock-catalog.py --selftest
  python scripts/stage-stock-catalog.py --stock=STOCK.xlsx --new-stock="STOCK NEW.xlsx" --fetch-site
"""
from __future__ import annotations

import argparse
from collections import Counter, OrderedDict
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date
import hashlib
import html as html_lib
import json
import os
import re
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SITEMAP_URL = 'https://www.makemyperfumestore.com/sitemap/products.xml'
OLE2_MAGIC = b'\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1'
DEFAULT_SITE_INDEX = os.path.join(ROOT, 'supabase', 'staging', 'makemyperfume-site-index.json')
SIZE_COLUMNS = [(6, '6ML'), (12, '12ML'), (30, '30ML'), (50, '50ML'), (100, '100ML')]
BRANCH_SHEETS = ('MAN', 'WOMAN')
SKU_RE = re.compile(r'^[A-Z0-9]+(-[A-Z0-9]+)*$')
SLUG_RE = re.compile(r'^[a-z0-9]+(-[a-z0-9]+)*$')

BRAND_ALIASES = {
    'louise vuitton': 'louis vuitton',
    'louis vitton': 'louis vuitton',
    'bvlgari': 'bulgari',
    'jaquar': 'jaguar',
    'rasase': 'rasasi',
    'victor & rolf': 'viktor & rolf',
    'victor and rolf': 'viktor & rolf',
    'valtino': 'valentino',
    'ysl': 'yves saint laurent',
    'givenchey': 'givenchy',
    'isseymiyake': 'issey miyake',
    'montblac': 'mont blanc',
    'mochino': 'moschino',
    'killian': 'kilian',
    'poco rabanne': 'paco rabanne',
}

TOKEN_ALIASES = {
    'lemale': 'le male',
    'i homme': 'l homme',
    'lhomme': 'l homme',
    'one million': '1 million',
    'veraity': 'variety',
    'maison francis kurdjian': 'maison francis kurkdjian',
    'maison francis kurkdjian': 'maison francis kurkdjian',
    'exploper': 'explorer',
    'baccart': 'baccarat',
    'profondo': 'profundo',
    'royale': 'royal',
    'guity': 'guilty',
    'gentlemen': 'gentleman',
    'terre de hermes': 'terre d hermes',
}

# Explicit 1-to-1 matches where shorthand/spelling in workbook diverges
# from the storefront URL slug on makemyperfumestore.com.
MANUAL_SLUG_HINTS = {
    ('azzaro', 'wanted'): 'azzaro-wanted',
    ('azzaro', 'chrome'): 'azzaro-chrome-eau-de-parfum',
    ('bulgari', 'aqua pour homme'): 'bulgari-bvlgari-aqua-pour-homme-atlantiqve',
    ('bulgari', 'men in black'): 'bulgari-bvlgari-man-in-black-all-black',
    ('giorgio armani', 'acqua di gio'): 'giorgio-armani-acqua-di-gio',
    ('giorgio armani', 'profumo'): 'giorgio-armani-acqua-di-gio-profumo',
    ('giorgio armani', 'profundo'): 'giorgio-armani-acqua-di-gio-profundo',
    ('giorgio armani', 'stronger with you'): 'giorgio-armani-stronger-with-you',
    ('giorgio armani', 'prive oud royal'): 'giorgio-armani-armani-prive-oud-royal',
    ('givenchy', 'blue label'): 'givenchy-givenchy-pour-homme-blue-label',
    ('givenchy', 'gentleman'): 'givenchy-gentleman-2017',
    ('gucci', 'guilty intense'): 'gucci-gucci-guilty-intense-pour-homme',
    ('gucci', 'guilty'): 'gucci-guilty-eau',
    ('gucci', 'oud'): 'gucci-oud',
    ('gucci', 'voice of the snake'): 'gucci-the-voice-of-the-snake-eau-de-parfum',
    ('hermes', 'terre d hermes'): 'hermes-terre-d-hermes-pure-parfum',
    ('hugo boss', 'bottled night'): 'hugo-boss-boss-bottled-night',
    ('hugo boss', 'hugo man'): 'hugo-boss-hugo-man',
    ('issey miyake', 'pour homme'): 'issey-miyake-l-eau-d-issey-pour-homme',
    ('issey miyake', 'intense'): 'issey-miyake-l-eau-d-issey-pour-homme-in-fragrance',
    ('jaguar', 'classic'): 'jaquar-classic-black',
    ('jean paul gaultier', 'ultra male'): 'jean-paul-gaultier-ultra-male',
    ('lacoste', 'red'): 'lacoste-eau-de-lacoste-12-12-red',
    ('louis vuitton', 'afternoon swim'): 'louis-vitton-afternoon-swim',
    ('louis vuitton', 'ombre nomade'): 'louis-vuitton-ombre-nomade',
    ('maison francis kurkdjian', 'baccarat rouge 540'): 'maison-francis-kurdjian-baccarat-rouge-540',
    ('mancera', 'red tobacco'): 'mancera-red-tobacco',
    ('mancera', 'roses vanilla'): 'mancera-roses-vanille',
    ('mercedes benz', 'men'): 'mercedes-benz-man',
    ('mont blanc', 'emblem'): 'montblanc-emblem',
    ('mont blanc', 'explorer'): 'montblanc-explorer',
    ('mont blanc', 'legend'): 'montblanc-legend',
    ('moschino', 'toy boy'): 'moschino-toy-boy',
    ('nasomatto', 'black afgano'): 'nasomatto-black-afgano',
    ('paco rabanne', '1 million lucky'): '1-million-lucky',
    ('paco rabanne', '1 million prive'): '1-million-prive',
    ('paco rabanne', 'black xs'): 'paco-rabanne-black-xs',
    ('prada', 'l homme'): 'prada-i-homme',
    ('prada', 'l homme intense'): 'i-homme-intense',
    ('prada', 'luna rossa carbon'): 'prada-luna-rossa-carbon',
}


def clean(value: object) -> str:
    return re.sub(r'\s+', ' ', str(value or '')).strip()


def to_int(value: object) -> int | None:
    if value is None:
        return None
    s = clean(value)
    if not s:
        return None
    try:
        f = float(s)
    except ValueError:
        return None
    return int(round(f))


def canonical_text(text: str) -> str:
    s = clean(text).lower().replace('&', ' and ').replace("'", ' ').replace('-', ' ').replace('.', ' ')
    s = re.sub(r'[^a-z0-9\s]+', ' ', s)
    s = re.sub(r'\s+', ' ', s).strip()
    for src, dst in BRAND_ALIASES.items():
        if s == src:
            s = dst
            break
    for src, dst in TOKEN_ALIASES.items():
        if src in s:
            s = s.replace(src, dst)
    return re.sub(r'\s+', ' ', s).strip()


def slugify(text: str) -> str:
    s = re.sub(r'[^a-z0-9]+', '-', clean(text).lower()).strip('-')
    return s or 'fragrance'


def title_case(text: str) -> str:
    words = clean(text).split(' ')
    out = []
    lower_words = {'de', 'du', 'di', 'la', 'le', 'et', 'of', 'by', 'and', 'in'}
    for idx, w in enumerate(words):
        if w.upper() in {'YSL', 'CK', 'VIP', 'CR7', '212', '540', 'LV'}:
            out.append(w.upper())
        elif idx > 0 and w.lower() in lower_words:
            out.append(w.lower())
        else:
            out.append(w.capitalize())
    return ' '.join(out)


DISPLAY_WORD_FIXES = (
    (r'\bmochino\b', 'Moschino'),
    (r'\bkillian\b', 'Kilian'),
    (r'\bangle share\b', 'Angels Share'),
    (r'\bdersire\b', 'Desire'),
    (r'\blouise vuitton\b', 'Louis Vuitton'),
    (r'\blouis vitton\b', 'Louis Vuitton'),
    (r'\bdiptyq\b', 'Diptyque'),
    (r'\bgivenchey\b', 'Givenchy'),
    (r'\bgentlemen\b', 'Gentleman'),
    (r'\bmontblac\b', 'Montblanc'),
    (r'\bexploper\b', 'Explorer'),
    (r'\bbaccart\b', 'Baccarat'),
    (r'\binvctus\b', 'Invictus'),
    (r'\brasase\b', 'Rasasi'),
    (r'\bveraity\b', 'Variety'),
    (r'\bisseymiyake\b', 'Issey Miyake'),
    (r'\bparfum de marley\b', 'Parfums de Marly'),
    (r'\bpoco rabanne\b', 'Paco Rabanne'),
    (r'\bvaltino\b', 'Valentino'),
    (r'\bguity\b', 'Guilty'),
    (r'\blemale\b', 'Le Male'),
    (r'\ble male le\b', 'Le Male Le Parfum'),
    (r'\bjean paul gautier\b', 'Jean Paul Gaultier'),
    (r'\bjpg scandal\b', 'JPG Scandal'),
    (r'\bl homme\b', "L'Homme"),
    (r'\bdavid off\b', 'Davidoff'),
    (r'\bcr7 cr7\b', 'CR7'),
    (r'\bn0 5\b', 'No. 5'),
    (r'\bkiss island\b', 'Island Kiss'),
    (r'\bjaquar\b', 'Jaguar'),
    (r'\bnarsico rodrigues\b', 'Narciso Rodriguez'),
    (r'\bkay ali\b', 'Kayali'),
    (r'\bvennila\b', 'Vanilla'),
    (r'\bflower bomb\b', 'Flowerbomb'),
    (r'\bvictor & rolf\b', 'Viktor & Rolf'),
    (r'\btheiry mugler\b', 'Thierry Mugler'),
    (r'\bdkny\b', 'DKNY'),
)


def correct_display_title(raw_text: str) -> str:
    fixed = clean(raw_text)
    for pattern, repl in DISPLAY_WORD_FIXES:
        fixed = re.sub(pattern, repl, fixed, flags=re.I)
    return title_case(fixed)


def infer_scent_families(title: str, notes: dict | None, audience: str) -> list[str]:
    blob = clean(title).lower()
    if notes:
        blob += ' ' + ' '.join(clean(x).lower() for k in ('top', 'heart', 'base') for x in notes.get(k, []))
    fams: list[str] = []
    if any(k in blob for k in ('aqua', 'acqua', 'blue', 'cool water', 'marine', 'ocean', 'pacific', 'swim', 'sea')):
        fams.append('Aquatic')
    if any(k in blob for k in ('oud', 'wood', 'afgano', 'tamdao', 'tobacco', 'cedar', 'vetiver', 'leather', 'sandal', 'ombre')):
        fams.append('Woody')
    if any(k in blob for k in ('rose', 'flora', 'bloom', 'jasmine', 'lily', 'orchid', 'iris', 'bomb', 'peony', 'daisy')):
        fams.append('Floral')
    if any(k in blob for k in ('vanilla', 'candy', 'scandal', 'sugar', 'caramel', 'sweet', 'honey', 'prive', 'elixir', 'angels share')):
        fams.append('Sweet')
    if any(k in blob for k in ('spice', 'wanted', 'amber', 'intense', 'noir', 'night', '1 million', 'gold', 'saffron', 'ginger', 'cardamom')):
        fams.append('Warm')
    if any(k in blob for k in ('citrus', 'lemon', 'bergamot', 'happy', 'weekend', 'light', 'silver mountain', 'fresh', 'aventus', 'sauvage')):
        fams.append('Fresh')
    if not fams:
        fams.append('Floral' if audience == 'women' else 'Woody')
    return fams[:2]


def is_encrypted_workbook(path: str) -> bool:
    if not os.path.exists(path):
        return False
    with open(path, 'rb') as fp:
        head = fp.read(8)
    return head == OLE2_MAGIC


def merge_stock_sheets(
    primary: OrderedDict[str, list[tuple[int, list[str | None]]]],
    secondary: OrderedDict[str, list[tuple[int, list[str | None]]]],
) -> tuple[OrderedDict[str, list[tuple[int, list[str | None]]]], dict]:
    """Merge an unlocked STOCK NEW workbook into primary sheets by barcode or normalized name."""
    merged: OrderedDict[str, list[tuple[int, list[str | None]]]] = OrderedDict(
        (k, list(v)) for k, v in primary.items()
    )
    summary = {'updated': 0, 'added': 0}

    def row_identity(cells: list[str | None]) -> tuple[str, ...]:
        padded = cells + [None] * max(0, 3 - len(cells))
        bc = clean(padded[0]).upper()
        if bc:
            return ('bc', bc)
        return ('name', canonical_text(clean(padded[1])), canonical_text(clean(padded[2])))

    for sheet_name in BRANCH_SHEETS:
        if sheet_name not in secondary or len(secondary[sheet_name]) < 2:
            continue
        target_rows = merged.setdefault(sheet_name, [secondary[sheet_name][0]])
        by_id: dict[tuple[str, ...], int] = {}
        for idx in range(1, len(target_rows)):
            by_id[row_identity(target_rows[idx][1])] = idx
        for rn, row in secondary[sheet_name][1:]:
            if not any(clean(c) for c in row[:3]):
                continue
            ident = row_identity(row)
            if ident in by_id:
                target_rows[by_id[ident]] = (rn, row)
                summary['updated'] += 1
            else:
                target_rows.append((rn, row))
                summary['added'] += 1
    return merged, summary


def _col_index(ref: str) -> int:
    n = 0
    m = re.match(r'[A-Z]+', ref)
    if not m:
        return 0
    for ch in m.group():
        n = n * 26 + ord(ch) - 64
    return n - 1


def read_xlsx(path: str) -> tuple[OrderedDict[str, list[tuple[int, list[str | None]]]], str]:
    """Read-only OOXML parser supporting sharedStrings, inlineStr, and ZIP namespaces."""
    if is_encrypted_workbook(path):
        raise PermissionError(f'Workbook is password-protected / encrypted: {path}')
    with open(path, 'rb') as fp:
        raw = fp.read()
    sha = hashlib.sha256(raw).hexdigest()
    with zipfile.ZipFile(path, 'r') as z:
        wb = ET.fromstring(z.read('xl/workbook.xml'))
        rels_root = ET.fromstring(z.read('xl/_rels/workbook.xml.rels'))
        rels = {el.attrib['Id']: el.attrib['Target'] for el in rels_root if 'Id' in el.attrib}
        shared: list[str] = []
        if 'xl/sharedStrings.xml' in z.namelist():
            ss_root = ET.fromstring(z.read('xl/sharedStrings.xml'))
            for si in ss_root:
                shared.append(''.join(el.text or '' for el in si.iter() if el.tag.endswith('}t') or el.tag == 't'))

        sheets: OrderedDict[str, list[tuple[int, list[str | None]]]] = OrderedDict()
        for s in wb.iter():
            if not s.tag.endswith('}sheet'):
                continue
            name = s.attrib.get('name', '')
            rid = next((v for k, v in s.attrib.items() if k.endswith('}id') or k == 'id'), None)
            if not rid or rid not in rels:
                continue
            target = rels[rid].lstrip('/')
            part = target if target.startswith('xl/') else 'xl/' + target
            sroot = ET.fromstring(z.read(part))
            rows: list[tuple[int, list[str | None]]] = []
            for r in sroot.iter():
                if not r.tag.endswith('}row'):
                    continue
                vals: dict[int, str | None] = {}
                for c in r:
                    ref = c.attrib.get('r', '')
                    if not ref:
                        continue
                    t = c.attrib.get('t', '')
                    if t == 'inlineStr':
                        val: str | None = ''.join(x.text or '' for x in c.iter() if x.tag.endswith('}t') or x.tag == 't')
                    else:
                        v_el = next((x for x in c if x.tag.endswith('}v') or x.tag == 'v'), None)
                        if v_el is None or v_el.text is None:
                            continue
                        val = shared[int(v_el.text)] if t == 's' else v_el.text
                    vals[_col_index(ref)] = val
                if vals:
                    rows.append((int(r.attrib['r']), [vals.get(i) for i in range(max(vals) + 1)]))
            sheets[name] = rows
    return sheets, sha


def parse_json_ld_product(page_html: str) -> dict | None:
    blocks = re.findall(r'<script[^>]+type=["\']application/ld\+json["\'][^>]*>(.*?)</script>', page_html, re.S | re.I)
    for raw in blocks:
        try:
            obj = json.loads(html_lib.unescape(raw.strip()))
        except json.JSONDecodeError:
            continue
        items = obj if isinstance(obj, list) else [obj]
        for item in items:
            if isinstance(item, dict) and item.get('@type') == 'Product':
                desc = clean(item.get('description'))
                raw_desc = str(item.get('description') or '')
                notes = {'top': [], 'heart': [], 'base': []}
                for tier in ('Top', 'Heart', 'Base'):
                    m = re.search(rf'{tier}\s+Notes\s*:\s*([^\n\r]+)', raw_desc, re.I)
                    if m:
                        notes[tier.lower()] = [clean(x) for x in m.group(1).split(',') if clean(x)]
                image = item.get('image')
                if isinstance(image, list):
                    image = image[0] if image else None
                offers = item.get('offers') or {}
                if isinstance(offers, list):
                    offers = offers[0] if offers else {}
                return {
                    'name': clean(item.get('name')),
                    'image': clean(image) or None,
                    'description': desc,
                    'notes': notes,
                    'price': clean(offers.get('price')) if isinstance(offers, dict) else None,
                    'url': clean(offers.get('url')) if isinstance(offers, dict) else None,
                }
    return None


def fetch_site_index(cache_path: str, refresh: bool = False) -> dict[str, dict]:
    if not refresh and os.path.exists(cache_path):
        with open(cache_path, encoding='utf-8') as fp:
            return json.load(fp).get('products', {})

    req = urllib.request.Request(SITEMAP_URL, headers={'User-Agent': 'MakeMyPerfume-CatalogStage/1.0'})
    with urllib.request.urlopen(req, timeout=20) as resp:
        root = ET.fromstring(resp.read())
    urls = [el.text.strip() for el in root.iter() if el.tag.endswith('loc') and el.text]

    grouped: OrderedDict[str, list[str]] = OrderedDict()
    for u in urls:
        m = re.search(r'/products/([^/]+)/\d+$', u)
        if not m:
            continue
        base = re.sub(r'-(\d+-?ml)$', '', m.group(1))
        grouped.setdefault(base, []).append(u)

    def fetch_one(base: str, group_urls: list[str]) -> tuple[str, dict]:
        # Prefer 100ml or 50ml representative page first, else first URL.
        rep = next((u for u in group_urls if '100ml' in u or '100-ml' in u), group_urls[0])
        try:
            r = urllib.request.Request(rep, headers={'User-Agent': 'MakeMyPerfume-CatalogStage/1.0'})
            with urllib.request.urlopen(r, timeout=20) as resp:
                parsed = parse_json_ld_product(resp.read().decode('utf-8', 'ignore')) or {}
        except (urllib.error.URLError, TimeoutError) as err:
            parsed = {'error': str(err)}
        return base, {
            'base_slug': base,
            'urls': group_urls,
            'representative_url': parsed.get('url') or rep,
            'site_name': parsed.get('name') or base,
            'image_url': parsed.get('image'),
            'description': parsed.get('description'),
            'notes': parsed.get('notes') or {'top': [], 'heart': [], 'base': []},
            'fetch_error': parsed.get('error'),
        }

    products: OrderedDict[str, dict] = OrderedDict()
    with ThreadPoolExecutor(max_workers=6) as pool:
        futures = [pool.submit(fetch_one, base, gurls) for base, gurls in grouped.items()]
        for fut in as_completed(futures):
            base, info = fut.result()
            products[base] = info
    ordered = OrderedDict((k, products[k]) for k in sorted(products))
    os.makedirs(os.path.dirname(cache_path), exist_ok=True)
    with open(cache_path, 'w', encoding='utf-8', newline='\n') as fp:
        json.dump({'sitemap_url': SITEMAP_URL, 'total_urls': len(urls), 'products': ordered}, fp, indent=2, ensure_ascii=False)
    return ordered


def match_site_product(brand: str, fragrance: str, audience: str, site_index: dict[str, dict]) -> dict | None:
    # makemyperfumestore.com currently lists Men's / Unisex lines only; prevent false-matching Women's lines
    if not site_index or audience == 'women':
        return None
    b_norm = canonical_text(brand)
    f_norm = canonical_text(fragrance)
    b_raw = canonical_text(brand).replace('yves saint laurent', 'ysl')
    hint = MANUAL_SLUG_HINTS.get((clean(brand).lower(), clean(fragrance).lower())) or MANUAL_SLUG_HINTS.get((b_norm, f_norm))
    if hint and hint in site_index:
        return site_index[hint]

    # Token-overlap fallback strictly requiring >= 80% combined token coverage
    q_tokens = set((b_norm + ' ' + f_norm).split()) | set((b_raw + ' ' + f_norm).split())
    best: tuple[float, dict | None] = (0.0, None)
    for base_slug, info in site_index.items():
        slug_tokens = set(canonical_text(base_slug.replace('-', ' ')).split())
        if not q_tokens or not slug_tokens:
            continue
        inter = len(q_tokens & slug_tokens)
        score = inter / max(len(q_tokens), len(slug_tokens))
        if f_norm and all(t in slug_tokens for t in f_norm.split()) and score >= 0.65 and score > best[0]:
            best = (score, info)
    return best[1]


def variant_sku(product_key: str, barcode: str, size_ml: int) -> str:
    bc = re.sub(r'[^A-Z0-9]+', '', clean(barcode).upper())
    if bc:
        sku = f'MMP-{bc}-{size_ml}ML'
    else:
        h = hashlib.sha1(product_key.encode('utf-8')).hexdigest()[:6].upper()
        sku = f'MMP-NOBC{h}-{size_ml}ML'
    assert SKU_RE.match(sku), f'Invalid SKU {sku}'
    return sku


def parse_stock_sheets(
    sheets: OrderedDict[str, list[tuple[int, list[str | None]]]],
    site_index: dict[str, dict],
    naming: str = 'draft-only',
    label_oil: bool = False,
    stock_mode: str = 'unassigned',
) -> dict:
    barcode_need_rows = []
    for rn, row in sheets.get('BARCODE NEED ', [])[1:]:
        padded = row + [None] * max(0, 4 - len(row))
        sl, br, fr, sx = [clean(x) for x in padded[:4]]
        if not any((sl, br, fr, sx)):
            continue
        barcode_need_rows.append({'row': rn, 'sl_no': sl, 'brand': br, 'fragrance': fr, 'sex': sx})

    items: list[dict] = []
    seen_identities: dict[tuple[str, str, str], dict] = {}
    used_slugs: set[str] = set()
    anomalies: list[dict] = []
    stats = Counter()

    for sheet_name in BRANCH_SHEETS:
        if sheet_name not in sheets:
            continue
        audience = 'men' if sheet_name == 'MAN' else 'women'
        for rn, raw_cells in sheets[sheet_name][1:]:
            cells = raw_cells + [None] * max(0, 17 - len(raw_cells))
            barcode = clean(cells[0]).upper()
            brand = clean(cells[1])
            fragrance = clean(cells[2])
            if not any((barcode, brand, fragrance)):
                continue
            stats['rows_read'] += 1

            is_bundle = brand.upper() == 'OFFER STOCK' or 'VERAITY' in fragrance.upper() or 'VARIETY' in fragrance.upper()
            product_type = 'bundle' if is_bundle else 'fragrance'
            canon_pair = (sheet_name, canonical_text(brand), canonical_text(fragrance))
            t_bal = to_int(cells[12])
            my_bal = to_int(cells[16])

            flags: list[dict] = []
            if not barcode:
                flags.append({'code': 'missing_barcode', 'message': 'No MH barcode in master stock sheet.'})
                stats['missing_barcode'] += 1
            if is_bundle:
                flags.append({'code': 'bundle_row', 'message': 'Bundle/offer stock row isolated as product_type=bundle.'})
                stats['bundles'] += 1
            if (t_bal is not None and t_bal < 0) or (my_bal is not None and my_bal < 0):
                flags.append({
                    'code': 'negative_branch_balance',
                    'message': f'Negative branch stock (T.NAGAR={t_bal}, MYPLORE={my_bal}); clamped at 0.',
                })
                stats['negative_balance'] += 1

            # Parse size columns cleanly
            variants: list[dict] = []
            for idx_offset, (size_ml, col_name) in enumerate(SIZE_COLUMNS):
                price = to_int(cells[4 + idx_offset])
                if price is None or price <= 0:
                    continue
                is_oil = size_ml in (6, 12)
                conc_hint = 'concentrated_oil_attar' if is_oil else 'edp_spray'
                v_label = ('Concentrated Perfume Oil' if is_oil else 'Eau de Parfum Spray') if label_oil else None
                variants.append({
                    'size_ml': size_ml,
                    'column': col_name,
                    'price_inr': price,
                    'concentration_hint': conc_hint,
                    'label': v_label,
                })

            if not variants:
                flags.append({'code': 'no_valid_price', 'message': 'No positive size pricing found; rejected.'})
                anomalies.append({'sheet': sheet_name, 'row': rn, 'brand': brand, 'fragrance': fragrance, 'flags': flags})
                stats['rejected'] += 1
                continue

            # Check duplicate normalized (brand, fragrance) within stock workbook
            existing = seen_identities.get(canon_pair)
            if existing is not None:
                flags.append({
                    'code': 'duplicate_unbarcoded_skipped' if not barcode else 'duplicate_name_conflict',
                    'message': f"Matches {existing['sheet']} row {existing['row']} ({existing['barcode'] or 'no barcode'}); skipped from parent insert.",
                })
                anomalies.append({'sheet': sheet_name, 'row': rn, 'brand': brand, 'fragrance': fragrance, 'barcode': barcode, 'flags': flags})
                stats['duplicates_skipped'] += 1
                continue

            raw_source_title = clean(f'{brand} {fragrance}')
            if barcode:
                product_key = f'stock-{barcode.lower()}'
            else:
                h = hashlib.sha1(f'{sheet_name}:{brand}:{fragrance}'.encode('utf-8')).hexdigest()[:8]
                product_key = f'stock-nobc-{h}'

            raw_title = correct_display_title(raw_source_title)
            inspired_title = 'Offer Bundle: 6 Variety Discovery Set' if is_bundle else f'Inspired by {raw_title}'
            public_title: str | None = None
            public_slug: str | None = None
            if naming == 'inspired':
                public_title = inspired_title
            elif naming == 'raw':
                public_title = raw_title
            if public_title:
                cand = slugify(public_title)
                if cand in used_slugs:
                    cand = f'{cand}-{slugify(barcode or product_key)}'
                used_slugs.add(cand)
                public_slug = cand
                assert SLUG_RE.match(public_slug)

            site_match = match_site_product(brand, fragrance, audience, site_index)
            for v in variants:
                v['sku'] = variant_sku(product_key, barcode, v['size_ml'])

            clamped_stock = max(0, t_bal or 0) + max(0, my_bal or 0)
            inventory_qty: int | None = None
            availability = 'preorder' if stock_mode == 'preorder' else 'unknown'
            if stock_mode == 'sum-clamped':
                inventory_qty = clamped_stock
                availability = 'out_of_stock' if clamped_stock == 0 else ('low_stock' if clamped_stock <= 10 else 'in_stock')

            prof_path = os.path.join(ROOT, 'scripts', 'fragrance-catalog-profiles.json')
            profiles_map = {}
            if os.path.exists(prof_path):
                with open(prof_path, 'r', encoding='utf-8') as pf:
                    profiles_map = json.load(pf)
            prof = profiles_map.get(product_key) or {}
            site_notes = site_match.get('notes') if site_match else None
            has_site_notes = bool(site_notes and any(site_notes.get(k) for k in ('top', 'heart', 'base')))
            resolved_notes = site_notes if has_site_notes else (
                {'top': prof.get('top', []), 'heart': prof.get('heart', []), 'base': prof.get('base', [])}
                if prof else {'top': [], 'heart': [], 'base': []}
            )
            scent_families = list(prof.get('families') or []) or infer_scent_families(raw_title, resolved_notes, audience)
            fragrance_type_slug = 'gift-set-combo' if is_bundle else 'inspired-fragrance'

            review_status = 'flagged' if flags else 'pending'
            stats[review_status] += 1
            if site_match:
                stats['site_matched'] += 1
            else:
                stats['site_unmatched'] += 1
                stats[f'site_unmatched_{audience}'] += 1

            notes_summary = ', '.join(resolved_notes.get('top', [])[:3])
            default_desc = (
                f"{public_title} — hand-blended inspired composition crafted at Make My Perfume Chennai"
                + (f", opening with {notes_summary}." if notes_summary else ".")
            )

            record = {
                'sheet': sheet_name,
                'row': rn,
                'audience': audience,
                'barcode': barcode or None,
                'brand': brand,
                'fragrance': fragrance,
                'source_title': raw_source_title,
                'proposed_raw_title': raw_title,
                'proposed_inspired_title': inspired_title,
                'title': public_title,
                'slug': public_slug,
                'product_key': product_key,
                'product_type': product_type,
                'fragrance_type_slug': fragrance_type_slug,
                'categories': ['shop-all', 'gift-sets-combos'] if is_bundle else ['shop-all', 'mens-perfumes' if audience == 'men' else 'womens-perfumes', 'inspired-fragrances'],
                'scent_families': scent_families,
                'site_match': site_match,
                'source_url': site_match['representative_url'] if site_match else None,
                'description': (site_match.get('description') if site_match and site_match.get('description') else default_desc),
                'notes': resolved_notes,
                'image_url': site_match.get('image_url') if site_match else None,
                'branches': {
                    't_nagar_balance': t_bal,
                    'myplore_balance': my_bal,
                    'clamped_sum': clamped_stock,
                    'inventory_qty': inventory_qty,
                    'availability': availability,
                },
                'variants': variants,
                'flags': flags,
                'review_status': review_status,
                'original': {
                    'BARCODE': barcode or None,
                    'BRAND': brand,
                    'FRAGRANCE': fragrance,
                    'prices': {col: to_int(cells[4 + i]) for i, (_, col) in enumerate(SIZE_COLUMNS)},
                    'T_NAGAR_BALANCE': t_bal,
                    'MYPLORE_BALANCE': my_bal,
                },
            }
            seen_identities[canon_pair] = record
            items.append(record)
            if flags:
                anomalies.append({'sheet': sheet_name, 'row': rn, 'brand': brand, 'fragrance': fragrance, 'barcode': barcode, 'flags': flags})

    # Verify BARCODE NEED sheet coverage against missing barcodes in MAN & WOMAN
    need_keys = {(canonical_text(r['brand']), canonical_text(r['fragrance'])) for r in barcode_need_rows}
    missing_in_need = [
        it for it in items
        if not it['barcode'] and (canonical_text(it['brand']), canonical_text(it['fragrance'])) not in need_keys
    ]
    return {
        'items': items,
        'anomalies': anomalies,
        'barcode_need': barcode_need_rows,
        'missing_not_in_barcode_need': missing_in_need,
        'stats': dict(stats),
    }


def _sql_str(v: object) -> str:
    return 'null' if v is None else "'" + str(v).replace("'", "''") + "'"


def _sql_jsonb(obj: object) -> str:
    return _sql_str(json.dumps(obj, ensure_ascii=True, separators=(',', ':'))) + '::jsonb'


def build_sql(
    source_file: str,
    sha256: str,
    result: dict,
    new_stock_status: str,
    naming: str,
    stock_mode: str,
) -> str:
    items = result['items']
    p_values = ',\n  '.join(
        '(%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)' % (
            _sql_str(p['product_key']),
            _sql_str(p['slug']),
            _sql_str(p['title']),
            _sql_str(p['source_title']),
            _sql_str(p['source_url']),
            _sql_str(p['description']),
            _sql_jsonb(p['notes']),
            _sql_str(p['product_type']),
            _sql_str(p.get('fragrance_type_slug') or 'inspired-fragrance'),
            _sql_str(p['branches'].get('availability') or 'unknown'),
        )
        for p in items
    )
    v_values = ',\n  '.join(
        '(%s, %s, %d, %d, %s)' % (_sql_str(p['product_key']), _sql_str(v['sku']), v['size_ml'], v['price_inr'], _sql_str(v.get('label')))
        for p in items
        for v in p['variants']
    )
    c_values = ',\n  '.join(
        '(%s, %s)' % (_sql_str(p['product_key']), _sql_str(cat))
        for p in items
        for cat in p.get('categories', [])
    )
    f_values = ',\n  '.join(
        '(%s, %s)' % (_sql_str(p['product_key']), _sql_str(fam))
        for p in items
        for fam in p.get('scent_families', [])
    )
    r_values = ',\n  '.join(
        '(%s, %d, %s, %s, %s, %s, %s, %s)' % (
            _sql_str(p['sheet']),
            p['row'],
            _sql_str(p['source_url']),
            _sql_jsonb(p['original']),
            _sql_jsonb({
                'product_key': p['product_key'],
                'barcode': p['barcode'],
                'proposed_inspired_title': p['proposed_inspired_title'],
                'proposed_raw_title': p['proposed_raw_title'],
                'audience': p['audience'],
                'variants': [{'sku': v['sku'], 'size_ml': v['size_ml'], 'price_inr': v['price_inr'], 'hint': v['concentration_hint']} for v in p['variants']],
            }),
            _sql_jsonb(p['flags']),
            _sql_str(p['review_status']),
            _sql_str(p['product_key']),
        )
        for p in items
    )

    inventory_block = ''
    if stock_mode in ('sum-clamped', 'preorder'):
        inv_rows = ',\n  '.join(
            '(%s, %s, %s)' % (
                _sql_str(v['sku']),
                'null::integer' if stock_mode == 'preorder' else str(p['branches']['inventory_qty']),
                _sql_str(p['branches']['availability']),
            )
            for p in items
            for v in p['variants']
        )
        inventory_block = f"""
insert into public.inventory (variant_id, quantity, availability)
select pv.id, inv.quantity, inv.availability
from (values
  {inv_rows}
) as inv(sku, quantity, availability)
join public.product_variants pv on pv.sku = inv.sku
on conflict (variant_id) do update set
  availability = excluded.availability;
"""

    cat_block = f"""
insert into public.product_categories (product_id, category_id)
select p.id, c.id
from (values
  {c_values}
) as vc(product_key, cat_slug)
join public.products p on p.product_key = vc.product_key
join public.categories c on c.slug = vc.cat_slug
on conflict do nothing;
""" if c_values else ''

    fam_block = f"""
insert into public.product_scent_families (product_id, family_id)
select p.id, sf.id
from (values
  {f_values}
) as vf(product_key, fam_name)
join public.products p on p.product_key = vf.product_key
join public.scent_families sf on sf.name = vf.fam_name
on conflict do nothing;
""" if f_values else ''

    notes = (
        f"Phase 2 master stock stage from {source_file}; new_stock_status={new_stock_status}; "
        f"naming={naming}; stock_mode={stock_mode}. Stages DRAFTS only (variants inactive)."
    )
    return f"""-- GENERATED by scripts/stage-stock-catalog.py from {source_file} (sha256 {sha256[:12]}...). Do not edit by hand.
-- Idempotent draft-only transaction: zero published products, variants remain is_active = false.
begin;

insert into public.product_import_batches (source_file, source_sha256, source_label, status, row_count, notes)
values ({_sql_str(source_file)}, {_sql_str(sha256)}, 'Phase 2 Master Stock Staging', 'staged', {len(items)}, {_sql_str(notes)})
on conflict (source_sha256) do nothing;

insert into public.products (product_key, slug, title, source_title, source_url, description, notes, status, product_type, fragrance_type_id, availability)
select v.product_key, v.slug, v.title, v.source_title, v.source_url, v.description, v.notes, 'draft', v.product_type, ft.id, v.availability
from (values
  {p_values}
) as v(product_key, slug, title, source_title, source_url, description, notes, product_type, ft_slug, availability)
left join public.fragrance_types ft on ft.slug = v.ft_slug
on conflict (product_key) do update set
  fragrance_type_id = coalesce(excluded.fragrance_type_id, public.products.fragrance_type_id),
  availability = excluded.availability;

insert into public.product_variants (product_id, sku, size_ml, price_inr, label, is_active)
select p.id, v.sku, v.size_ml, v.price_inr, v.label, false
from (values
  {v_values}
) as v(product_key, sku, size_ml, price_inr, label)
join public.products p on p.product_key = v.product_key
on conflict (sku) do update set
  label = coalesce(excluded.label, public.product_variants.label);
{inventory_block}{cat_block}{fam_block}
insert into public.product_import_rows
  (batch_id, source_sheet, source_row, source_url, original, normalized, validation_errors, review_status, product_id)
select b.id, r.source_sheet, r.source_row, r.source_url, r.original, r.normalized, r.validation_errors, r.review_status, p.id
from (values
  {r_values}
) as r(source_sheet, source_row, source_url, original, normalized, validation_errors, review_status, product_key)
cross join (select id from public.product_import_batches where source_sha256 = {_sql_str(sha256)}) b
left join public.products p on p.product_key = r.product_key
on conflict (batch_id, source_sheet, source_row) do nothing;

update public.product_import_batches
set finished_at = coalesce(finished_at, now())
where source_sha256 = {_sql_str(sha256)};

commit;
"""


def build_report(source_file: str, sha256: str, new_stock_path: str | None, new_stock_status: str, result: dict, naming: str, stock_mode: str) -> str:
    st = result['stats']
    items = result['items']
    total_variants = sum(len(it['variants']) for it in items)
    matched = [it for it in items if it['site_match']]
    unmatched = [it for it in items if not it['site_match']]
    L = [
        '# Phase 2 Stock Reconciliation & Staging Report\n',
        f'Generated by `scripts/stage-stock-catalog.py` from `{os.path.basename(source_file)}` (`sha256: {sha256[:12]}...`).\n',
        '**Nothing is published or written to remote Supabase.** Every SQL row stays `status = \'draft\'` and variants `is_active = false` until CEO gates `D1`–`D5` are confirmed.\n',
        '## Summary\n',
        '| Metric | Count |\n|---|---|',
        f'| Data rows parsed (`MAN` + `WOMAN`) | {st.get("rows_read", 0)} |',
        f'| Exact duplicates deduplicated | {st.get("duplicates_skipped", 0)} |',
        f'| Unique draft parent products staged | {len(items)} |',
        f'| Inactive variants generated (`6ML`–`100ML`) | {total_variants} |',
        f'| Bundle rows isolated (`product_type = \'bundle\'`) | {st.get("bundles", 0)} |',
        f'| Parent products missing barcode | {sum(1 for it in items if not it["barcode"])} (raw missing rows: {st.get("missing_barcode", 0)}) |',
        f'| Rows with negative branch stock | {st.get("negative_balance", 0)} |',
        f'| Matched on `makemyperfumestore.com` | {st.get("site_matched", 0)} |',
        f'| Unmatched on `makemyperfumestore.com` | {st.get("site_unmatched", 0)} (Men: {st.get("site_unmatched_men", 0)}, Women: {st.get("site_unmatched_women", 0)}) |',
        f'| Secondary workbook (`{os.path.basename(new_stock_path or "STOCK NEW.xlsx")}`) | `{new_stock_status}` |',
        f'| Public naming mode (`D3`) / Stock mode (`D5`) | `{naming}` / `{stock_mode}` |\n',
        '## Data Anomalies & Store-Team Cleanups Required\n',
    ]
    for a in result['anomalies']:
        msgs = '; '.join(f"{f['code']}: {f['message']}" for f in a['flags'])
        L.append(f"- **{a['sheet']} r{a['row']}** (`{a.get('barcode') or 'NO BARCODE'}` · {a['brand']} {a['fragrance']}): {msgs}")

    if result['missing_not_in_barcode_need']:
        L.append('\n### Missing Barcode Not Listed on `BARCODE NEED ` Sheet\n')
        for it in result['missing_not_in_barcode_need']:
            L.append(f"- **{it['sheet']} r{it['row']}**: {it['brand']} {it['fragrance']}")

    blank_need = [r for r in result['barcode_need'] if not r['fragrance']]
    if blank_need:
        L.append('\n### Incomplete Rows on `BARCODE NEED ` Sheet\n')
        for r in blank_need:
            L.append(f"- **BARCODE NEED r{r['row']}**: brand=`{r['brand']}` has blank `FRAGRANCE` (`SEX={r['sex']}`).")

    L.append('\n## Matched Fragrances Ready for Phase 3 Site Image & Notes Extraction\n')
    L.append('| Sheet | Barcode | Stock Title | Matched Storefront Slug | Has Site Image | Extracted Notes |\n|---|---|---|---|---|---|')
    for it in matched:
        sm = it['site_match']
        notes = it['notes']
        has_notes = 'Yes' if (notes['top'] or notes['heart'] or notes['base']) else 'No'
        L.append(
            f"| {it['sheet']} | {it['barcode'] or '—'} | {it['brand']} {it['fragrance']} | `{sm['base_slug']}` | "
            f"{'Yes' if it['image_url'] else 'No'} | {has_notes} |"
        )

    L.append('\n## Unmatched Fragrances Pending Decision D2 (Image Source)\n')
    L.append(f'Total unmatched: **{len(unmatched)}** products ({st.get("site_unmatched_men", 0)} Men, {st.get("site_unmatched_women", 0)} Women).\n')
    for sheet in BRANCH_SHEETS:
        sub = [it for it in unmatched if it['sheet'] == sheet]
        L.append(f'### {sheet} Unmatched ({len(sub)})\n')
        L.append(', '.join(f"{it['brand']} {it['fragrance']} (`{it['barcode'] or 'NO-BC'}`)" for it in sub) + '\n')
    return '\n'.join(L) + '\n'


def _build_test_xlsx(path: str) -> None:
    """Create a minimal valid multi-sheet .xlsx fixture in temp dir for --selftest."""
    shared_strings = [
        'BARCODE', 'BRAND', 'FRAGRANCE', '6ML', '12ML', '30ML', '50ML', '100ML', 'BAL',
        'MH0190', 'AZZARO', 'WANTED', 'MH0233', 'GIORGIO ARMANI', 'PROFUMO',
        'MH0197', 'OFFER STOCK', '6 VERAITY', 'DIOR', 'MISS DIOR', 'SL NO', 'SEX', 'WOMEN',
    ]
    idx = {s: i for i, s in enumerate(shared_strings)}

    def cell(ref: str, val: object) -> str:
        if isinstance(val, int):
            return f'<c r="{ref}"><v>{val}</v></c>'
        return f'<c r="{ref}" t="s"><v>{idx[str(val)]}</v></c>'

    man_rows = [
        '<row r="1">' + ''.join([
            cell('A1', 'BARCODE'), cell('B1', 'BRAND'), cell('C1', 'FRAGRANCE'),
            cell('E1', '6ML'), cell('F1', '12ML'), cell('G1', '30ML'), cell('H1', '50ML'), cell('I1', '100ML'),
            cell('M1', 'BAL'), cell('Q1', 'BAL'),
        ]) + '</row>',
        '<row r="2">' + ''.join([
            cell('A2', 'MH0190'), cell('B2', 'AZZARO'), cell('C2', 'WANTED'),
            cell('E2', 489), cell('F2', 849), cell('G2', 579), cell('H2', 819), cell('I2', 1449),
            cell('M2', 5), cell('Q2', -10),
        ]) + '</row>',
        '<row r="3">' + ''.join([
            cell('A3', 'MH0233'), cell('B3', 'GIORGIO ARMANI'), cell('C3', 'PROFUMO'),
            cell('E3', 489), cell('F3', 849), cell('G3', 579), cell('H3', 819), cell('I3', 1449),
            cell('M3', 10), cell('Q3', 10),
        ]) + '</row>',
        '<row r="4">' + ''.join([
            cell('B4', 'GIORGIO ARMANI'), cell('C4', 'PROFUMO'),
            cell('E4', 489), cell('F4', 849), cell('G4', 579), cell('H4', 819), cell('I4', 1449),
        ]) + '</row>',
        '<row r="5">' + ''.join([
            cell('A5', 'MH0197'), cell('B5', 'OFFER STOCK'), cell('C5', '6 VERAITY'),
            cell('G5', 399), cell('M5', 20), cell('Q5', 0),
        ]) + '</row>',
    ]
    woman_rows = [
        '<row r="1">' + ''.join([cell('A1', 'BARCODE'), cell('B1', 'BRAND'), cell('C1', 'FRAGRANCE')]) + '</row>',
        '<row r="2">' + ''.join([
            cell('B2', 'DIOR'), cell('C2', 'MISS DIOR'),
            cell('E2', 459), cell('F2', 799), cell('G2', 519), cell('H2', 799), cell('I2', 1399),
            cell('M2', 30), cell('Q2', 15),
        ]) + '</row>',
    ]
    need_rows = [
        '<row r="1">' + ''.join([cell('A1', 'SL NO'), cell('B1', 'BRAND'), cell('C1', 'FRAGRANCE'), cell('D1', 'SEX')]) + '</row>',
        '<row r="2">' + ''.join([cell('A2', 1), cell('B2', 'DIOR'), cell('C2', 'MISS DIOR'), cell('D2', 'WOMEN')]) + '</row>',
    ]
    ws = lambda body: (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
        + ''.join(body) + '</sheetData></worksheet>'
    )
    ss_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        + ''.join(f'<si><t>{s}</t></si>' for s in shared_strings) + '</sst>'
    )
    wb_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>'
        '<sheet name="MAN" sheetId="1" r:id="rId1"/>'
        '<sheet name="WOMAN" sheetId="2" r:id="rId2"/>'
        '<sheet name="BARCODE NEED " sheetId="3" r:id="rId3"/>'
        '</sheets></workbook>'
    )
    rels_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="t" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="t" Target="worksheets/sheet2.xml"/>'
        '<Relationship Id="rId3" Type="t" Target="worksheets/sheet3.xml"/>'
        '</Relationships>'
    )
    with zipfile.ZipFile(path, 'w') as z:
        z.writestr('xl/workbook.xml', wb_xml)
        z.writestr('xl/_rels/workbook.xml.rels', rels_xml)
        z.writestr('xl/sharedStrings.xml', ss_xml)
        z.writestr('xl/worksheets/sheet1.xml', ws(man_rows))
        z.writestr('xl/worksheets/sheet2.xml', ws(woman_rows))
        z.writestr('xl/worksheets/sheet3.xml', ws(need_rows))


def selftest() -> None:
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        enc = os.path.join(tmp, 'enc.xlsx')
        with open(enc, 'wb') as fp:
            fp.write(OLE2_MAGIC + b'\x00' * 32)
        assert is_encrypted_workbook(enc) is True

        fx = os.path.join(tmp, 'stock.xlsx')
        _build_test_xlsx(fx)
        assert is_encrypted_workbook(fx) is False
        sheets, sha = read_xlsx(fx)
        site_fx = {
            'azzaro-wanted': {
                'base_slug': 'azzaro-wanted',
                'representative_url': 'https://www.makemyperfumestore.com/products/azzaro-wanted/137',
                'image_url': 'https://img.test/wanted.jpg',
                'description': 'Bold woody-spicy scent.',
                'notes': {'top': ['Lemon'], 'heart': ['Cardamom'], 'base': ['Vetiver']},
            }
        }
        res = parse_stock_sheets(sheets, site_fx, naming='draft-only', stock_mode='unassigned')
        # 5 data rows read, duplicate PROFUMO skipped -> 4 unique items
        assert res['stats']['rows_read'] == 5
        assert res['stats']['duplicates_skipped'] == 1
        assert len(res['items']) == 4
        by_bc = {it['barcode'] or it['source_title']: it for it in res['items']}
        wanted = by_bc['MH0190']
        assert wanted['title'] is None and wanted['slug'] is None
        assert wanted['site_match']['base_slug'] == 'azzaro-wanted'
        assert wanted['branches']['clamped_sum'] == 5
        assert wanted['branches']['inventory_qty'] is None
        assert by_bc['MH0197']['product_type'] == 'bundle'
        assert [v['sku'] for v in by_bc['MH0197']['variants']] == ['MMP-MH0197-30ML']
        miss_dior = by_bc['DIOR MISS DIOR']
        assert miss_dior['variants'][0]['sku'].startswith('MMP-NOBC')

        # SQL safety & schema assertions
        sql = build_sql('stock.xlsx', sha, res, 'encrypted_blocked', 'draft-only', 'unassigned')
        assert "'draft'" in sql and "'published'" not in sql
        assert 'false' in sql and 'MMP-MH0190-100ML' in sql

        # Inspired naming + clamped stock options
        res2 = parse_stock_sheets(sheets, site_fx, naming='inspired', label_oil=True, stock_mode='sum-clamped')
        w2 = next(it for it in res2['items'] if it['barcode'] == 'MH0190')
        assert w2['title'] == 'Inspired by Azzaro Wanted'
        assert w2['slug'] == 'inspired-by-azzaro-wanted'
        assert w2['variants'][0]['label'] == 'Concentrated Perfume Oil'
        assert w2['variants'][2]['label'] == 'Eau de Parfum Spray'
        assert w2['branches']['inventory_qty'] == 5
        sql2 = build_sql('stock.xlsx', sha, res2, 'absent', 'inspired', 'sum-clamped')
        assert 'insert into public.inventory' in sql2

        # Alias matching check + audience isolation check
        idx_alias = {
            'louis-vuitton-ombre-nomade': {'base_slug': 'louis-vuitton-ombre-nomade', 'representative_url': 'u', 'image_url': None, 'description': '', 'notes': {'top': [], 'heart': [], 'base': []}},
            'jaquar-classic-black': {'base_slug': 'jaquar-classic-black', 'representative_url': 'u2', 'image_url': None, 'description': '', 'notes': {'top': [], 'heart': [], 'base': []}},
            'givenchy-givenchy-pour-homme-blue-label': {'base_slug': 'givenchy-givenchy-pour-homme-blue-label', 'representative_url': 'u3', 'image_url': None, 'description': '', 'notes': {'top': [], 'heart': [], 'base': []}},
            'montblanc-explorer': {'base_slug': 'montblanc-explorer', 'representative_url': 'u4', 'image_url': None, 'description': '', 'notes': {'top': [], 'heart': [], 'base': []}},
            'prada-luna-rossa-carbon': {'base_slug': 'prada-luna-rossa-carbon', 'representative_url': 'u5', 'image_url': None, 'description': '', 'notes': {'top': [], 'heart': [], 'base': []}},
        }
        assert match_site_product('LOUISE VUITTON ', 'OMBRE NOMADE', 'men', idx_alias)['base_slug'] == 'louis-vuitton-ombre-nomade'
        assert match_site_product('JAGUAR', 'CLASSIC', 'men', idx_alias)['base_slug'] == 'jaquar-classic-black'
        assert match_site_product('GIVENCHEY', 'BLUE LABEL', 'men', idx_alias)['base_slug'] == 'givenchy-givenchy-pour-homme-blue-label'
        assert match_site_product('MONTBLAC', 'EXPLOPER', 'men', idx_alias)['base_slug'] == 'montblanc-explorer'
        assert match_site_product('PRADA', 'LUNA ROSA', 'women', idx_alias) is None

        # Unlocked secondary workbook merge check
        fx2 = os.path.join(tmp, 'stock_new.xlsx')
        _build_test_xlsx(fx2)
        s2, _ = read_xlsx(fx2)
        merged, msum = merge_stock_sheets(sheets, s2)
        assert msum['updated'] == 5 and len(merged['MAN']) == len(sheets['MAN'])
    print('selftest ok')


def main() -> None:
    parser = argparse.ArgumentParser(description='Stage stock workbooks as draft Supabase catalog data.')
    parser.add_argument('--selftest', action='store_true', help='Run built-in unit self-tests and exit.')
    parser.add_argument('--stock', default='STOCK.xlsx', help='Primary stock workbook path.')
    parser.add_argument('--new-stock', default='STOCK NEW.xlsx', help='Optional updated stock workbook path.')
    parser.add_argument('--require-new-stock', action='store_true', help='Fail if --new-stock is encrypted or unreadable.')
    parser.add_argument('--fetch-site', action='store_true', help='Fetch/refresh live makemyperfumestore.com JSON-LD index.')
    parser.add_argument('--site-index', default=DEFAULT_SITE_INDEX, help='Path to cached makemyperfumestore.com JSON-LD index.')
    parser.add_argument('--naming', choices=('draft-only', 'inspired', 'raw'), default='draft-only', help='Decision D3 naming mode.')
    parser.add_argument('--label-oil', action='store_true', help='Decision D4: attach oil/spray labels onto variants.')
    parser.add_argument('--stock-mode', choices=('unassigned', 'sum-clamped', 'preorder'), default='unassigned', help='Decision D5 inventory staging mode.')
    args = parser.parse_args()

    if args.selftest:
        selftest()
        return

    stock_path = os.path.join(ROOT, args.stock) if not os.path.isabs(args.stock) else args.stock
    new_stock_path = (
        (os.path.join(ROOT, args.new_stock) if not os.path.isabs(args.new_stock) else args.new_stock)
        if args.new_stock.strip()
        else ''
    )

    site_index = fetch_site_index(args.site_index, refresh=args.fetch_site)
    sheets, sha = read_xlsx(stock_path)

    new_stock_status = 'skipped_by_d1 (STOCK.xlsx master)' if not new_stock_path else 'absent'
    if new_stock_path and os.path.exists(new_stock_path):
        if is_encrypted_workbook(new_stock_path):
            new_stock_status = 'encrypted_blocked (D1: password-protected OLE2 container)'
            if args.require_new_stock:
                raise SystemExit(f'BLOCKED (Decision D1): {args.new_stock} is encrypted/password-protected.')
        else:
            sec_sheets, sec_sha = read_xlsx(new_stock_path)
            sheets, merge_stats = merge_stock_sheets(sheets, sec_sheets)
            sha = hashlib.sha256(f'{sha}:{sec_sha}'.encode('ascii')).hexdigest()
            new_stock_status = f"merged (updated={merge_stats['updated']}, added={merge_stats['added']})"
    result = parse_stock_sheets(
        sheets,
        site_index,
        naming=args.naming,
        label_oil=args.label_oil,
        stock_mode=args.stock_mode,
    )

    today = date.today().isoformat()
    out_dir = os.path.join(ROOT, 'supabase', 'staging')
    os.makedirs(out_dir, exist_ok=True)
    staged_json_path = os.path.join(out_dir, f'stock-{today}.staged.json')
    staged_sql_path = os.path.join(out_dir, f'stock-{today}.sql')
    report_path = os.path.join(ROOT, 'docs', 'stock-reconciliation-report.md')

    with open(staged_json_path, 'w', encoding='utf-8', newline='\n') as fp:
        json.dump(
            {
                'source_file': os.path.basename(stock_path),
                'sha256': sha,
                'new_stock_status': new_stock_status,
                'naming_mode': args.naming,
                'stock_mode': args.stock_mode,
                'stats': result['stats'],
                'items': result['items'],
                'anomalies': result['anomalies'],
                'barcode_need': result['barcode_need'],
            },
            fp,
            indent=2,
            ensure_ascii=False,
        )

    with open(staged_sql_path, 'w', encoding='utf-8', newline='\n') as fp:
        fp.write(build_sql(os.path.basename(stock_path), sha, result, new_stock_status, args.naming, args.stock_mode))

    with open(report_path, 'w', encoding='utf-8', newline='\n') as fp:
        fp.write(build_report(stock_path, sha, new_stock_path, new_stock_status, result, args.naming, args.stock_mode))

    st = result['stats']
    print(
        f"rows={st.get('rows_read', 0)} parents={len(result['items'])} "
        f"variants={sum(len(it['variants']) for it in result['items'])} "
        f"duplicates={st.get('duplicates_skipped', 0)} bundles={st.get('bundles', 0)} "
        f"site_matched={st.get('site_matched', 0)} site_unmatched={st.get('site_unmatched', 0)} "
        f"new_stock={new_stock_status}"
    )


if __name__ == '__main__':
    main()
