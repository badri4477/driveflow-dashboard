/**
 * Vehicle reference catalogue ("vehicle referance data" workbook, sheet "in")
 * and the Carzzi Vahan price-lookup rules (vehicle referance data - lookup logic.pdf).
 *
 * Workbook columns: A Brand · B Model · C Variant · D Year Range · E Fuel Type ·
 * F Body Type · G Tyre Size · H Battery Details · I–K wash prices · L General
 * Service · M Pickup & Drop · N–AL "Tyre - <Brand> <Pattern>" prices (₹).
 *
 * Stored records keep the long-standing field names (brand_model = Variant,
 * car_wash_*_price, general_service_price, tyre_price_<slug>, …) so every
 * existing pricing/display path keeps working, plus the new fields
 * year_range/year_from/year_to, body_type, tyre_size.
 */

export const FUEL_TYPES = ['Petrol', 'Diesel', 'EV', 'CNG', 'Hybrid'];

/**
 * Workbook header → record field, in workbook order (admin table follows this).
 * `aliases` covers both workbook versions: the first catalogue ("Fuel Type",
 * "Exterior Wash", "Tyre - <Brand> <Pattern>") and the "Data base" sheet
 * ("Fuel", "Wash (Ext)", "General Svc", "P/D Price", "<Brand>_<Pattern>").
 */
export const CATALOG_FIELDS = [
  { header: 'Brand', field: 'brand_name', aliases: ['Brand', 'Brand Name', 'brand_name'] },
  { header: 'Model', field: 'model', aliases: ['Model'] },
  { header: 'Variant', field: 'brand_model', aliases: ['Variant', 'brand_model'] },
  { header: 'Year Range', field: 'year_range', aliases: ['Year Range'] },
  { header: 'Fuel Type', field: 'fuel_type', aliases: ['Fuel Type', 'Fuel', 'fuel_type'] },
  { header: 'Body Type', field: 'body_type', aliases: ['Body Type'] },
  { header: 'Event', field: 'event', aliases: ['Event'] },
  { header: 'Tyre Size', field: 'tyre_size', aliases: ['Tyre Size', 'Tire Size'] },
  { header: 'Battery Details', field: 'battery_details', aliases: ['Battery Details', 'battery_details', 'Battery'] },
  { header: 'Exterior Wash', field: 'car_wash_exterior_price', aliases: ['Exterior Wash', 'Wash (Ext)', 'Wash Ext'] },
  { header: 'Interior + Exterior Wash', field: 'car_wash_interior_exterior_price', aliases: ['Interior + Exterior Wash', 'Wash (Int+Ext)', 'Wash Int+Ext'] },
  { header: 'Full Wash', field: 'car_wash_interior_exterior_underbody_price', aliases: ['Full Wash', 'Wash (Full)', 'Wash Full'] },
  { header: 'General Service', field: 'general_service_price', aliases: ['General Service', 'General Svc', 'General Service Price'] },
  { header: 'Pickup & Drop', field: 'pickup_drop_price', aliases: ['Pickup & Drop', 'P/D Price', 'Pickup/Drop Price', 'Pickup Drop'] },
];

const TYRE_HEADER_RE = /^tyre\s*[-–:]\s*(.+)$/i;
const BATTERY_HEADER_RE = /^battery[_\s]*price[_\s]+(.+)$/i;
const TYRE_BRANDS = ['bridgestone', 'yokohama', 'apollo', 'michelin', 'continental', 'mrf', 'ceat', 'jk', 'goodyear', 'pirelli', 'falken', 'hankook'];

const str = (v) => (v === undefined || v === null ? '' : String(v).trim());
const norm = (v) => str(v).replace(/\s+/g, ' ').toLowerCase();
const slugAlnum = (s) => str(s).toLowerCase().replace(/[^a-z0-9]/g, '');
const headerKey = (h) => str(h).toLowerCase().replace(/[^a-z0-9+&/]/g, '');
// "sturdo" → "Sturdo"; leave "B250", "4G", "XP", "Earth-1" as written.
const titleWord = (w) => (/^[a-z]+$/.test(w) ? w[0].toUpperCase() + w.slice(1) : w);
const labelFrom = (raw) => str(raw).replace(/_/g, ' ').replace(/\s+/g, ' ').trim().split(' ').map(titleWord).join(' ');

/**
 * Tyre price column from a header: "Tyre - Bridgestone Sturdo" or
 * "Bridgestone_sturdo" → { label: 'Bridgestone Sturdo', fieldName: 'tyre_price_bridgestonesturdo' }.
 */
export const tyreColumnFromHeader = (header) => {
  const h = str(header);
  let label = null;
  const m = TYRE_HEADER_RE.exec(h);
  if (m) label = labelFrom(m[1]);
  else if (h.includes('_') && TYRE_BRANDS.some((b) => h.toLowerCase().startsWith(`${b}_`))) label = labelFrom(h);
  if (!label) return null;
  const key = slugAlnum(label);
  return key ? { key, label, category: 'tyre', fieldName: `tyre_price_${key}` } : null;
};

/** "battery_price_Amaron" → { label: 'Amaron', fieldName: 'battery_price_amaron' }. */
export const batteryColumnFromHeader = (header) => {
  const m = BATTERY_HEADER_RE.exec(str(header));
  if (!m) return null;
  const label = labelFrom(m[1]);
  const key = slugAlnum(label);
  return key ? { key, label, category: 'battery', fieldName: `battery_price_${key}` } : null;
};

/** True when a sheet's header row is the Carzzi catalogue (has "Year Range" and "Variant"). */
export const isCatalogWorkbook = (headers) =>
  headers.some((h) => norm(h) === 'year range') && headers.some((h) => norm(h) === 'variant');

export const normalizeFuel = (v) => {
  const s = norm(v);
  if (!s) return '';
  if (s.includes('hybrid')) return 'Hybrid';
  if (s.includes('cng')) return 'CNG';
  if (s === 'ev' || s.includes('electric') || s.includes('battery')) return 'EV';
  if (s.includes('diesel')) return 'Diesel';
  if (s.includes('petrol')) return 'Petrol';
  return '';
};

const BODY_FIX = {
  covertible: 'Convertible',
  convertible: 'Convertible',
  hatchback: 'Hatchback',
  'station wagon': 'Station Wagon',
  'gran coupe': 'Gran Coupe',
  suv: 'SUV',
  muv: 'MUV',
  mpv: 'MPV',
  lcv: 'LCV',
};
export const normalizeBody = (v) => {
  const s = norm(v);
  if (!s) return '';
  if (BODY_FIX[s]) return BODY_FIX[s];
  return s.replace(/\b\w/g, (c) => c.toUpperCase());
};

/**
 * "2016–2020" → {from:2016,to:2020}; "2021 onwards" → {from:2021,to:null}.
 * Closed range: both bounds included.
 */
export const parseYearRange = (v) => {
  const s = str(v);
  let m = s.match(/^(\d{4})\s*[-–—]\s*(\d{4})$/);
  if (m) return { from: Number(m[1]), to: Number(m[2]) };
  m = s.match(/^(\d{4})\s*(onwards|\+|-?\s*present)?$/i);
  if (m) return { from: Number(m[1]), to: null };
  return { from: null, to: null };
};

/** "Front: 135/70 R12 / Rear: 155/65 R12" → {front, rear}; a single size fits both axles. */
export const parseTyreSize = (v) => {
  const s = str(v);
  const front = s.match(/front\s*:\s*([^/]+\/[^/]+?)(?:\s*\/\s*rear|$)/i);
  const rear = s.match(/rear\s*:\s*(.+)$/i);
  if (front || rear) {
    return { front: str(front?.[1]), rear: str(rear?.[1]) || str(front?.[1]) };
  }
  return { front: s, rear: s };
};

/**
 * Price cell meaning (PDF "When to request a price"):
 * number > 0 → 'price'; "Contact Carzzi"/other text → 'quote';
 * PENDING → 'pending'; blank / NA → 'none'.
 */
export const priceInfo = (raw) => {
  const s = str(raw);
  if (!s) return { status: 'none', amount: null };
  // "500/-", "7,000-", "₹1,200" → numbers (Indian price notation).
  const n = Number(s.replace(/[₹,\s]/g, '').replace(/\/?-+$/, ''));
  if (Number.isFinite(n)) return n > 0 ? { status: 'price', amount: n } : { status: 'none', amount: null };
  const u = s.toUpperCase();
  if (u === 'NA' || u === 'N/A' || u === '-' || u === 'NULL') return { status: 'none', amount: null };
  if (u.includes('PENDING')) return { status: 'pending', amount: null };
  return { status: 'quote', amount: null };
};

/** Numeric price or null — anything else needs a Carzzi quote. */
export const numericPrice = (raw) => priceInfo(raw).amount;

/** Old-catalogue variants embedded the year: "2014 [ Era ]" → {year:2014, variant:'Era'}. */
export const parseLegacyVariant = (v) => {
  const m = str(v).match(/^(\d{4})\s*\[\s*(.*?)\s*\]$/);
  return m ? { year: Number(m[1]), variant: m[2] } : { year: null, variant: str(v) };
};

/** One workbook row (header→value object) → stored catalogue record. */
export const recordFromRow = (row, priceColumns) => {
  const keys = Object.keys(row);
  const get = (aliases) => {
    const wanted = aliases.map(headerKey);
    const key = keys.find((k) => wanted.includes(headerKey(k)));
    return key === undefined ? '' : row[key];
  };
  const rec = {};
  for (const { field, aliases } of CATALOG_FIELDS) rec[field] = get(aliases);
  for (const k of ['brand_name', 'model', 'brand_model', 'year_range', 'tyre_size', 'battery_details', 'event']) {
    rec[k] = str(rec[k]).replace(/\s+/g, ' ');
  }
  if (/^n\/?a$/i.test(rec.battery_details)) rec.battery_details = '';
  rec.fuel_type = normalizeFuel(rec.fuel_type);
  rec.body_type = normalizeBody(rec.body_type);
  // "Data base" sheet has Start Year / End Year ("Onwards"); else read the range text.
  const start = Number(get(['Start Year']));
  const endRaw = str(get(['End Year']));
  let yr = parseYearRange(rec.year_range);
  if (Number.isFinite(start) && start > 1900) {
    const end = Number(endRaw);
    yr = { from: start, to: Number.isFinite(end) && end >= start ? end : null };
    if (!rec.year_range) rec.year_range = yr.to ? `${yr.from}–${yr.to}` : `${yr.from} onwards`;
  }
  rec.year_from = yr.from;
  rec.year_to = yr.to;
  const ts = parseTyreSize(rec.tyre_size);
  rec.front_tyres = ts.front;
  rec.rear_tyres = ts.rear;
  // Store real numbers ("500/-" → 500, "14,000/-" → 14000) so every client,
  // including older app builds doing Number(x), reads the price; text such as
  // "Contact Carzzi…", "NA", "N/A" is kept as written.
  const clean = (v) => {
    if (v === undefined || v === null) return '';
    const p = priceInfo(v);
    return p.status === 'price' ? p.amount : typeof v === 'number' ? v : str(v);
  };
  for (const col of priceColumns) rec[col.fieldName] = clean(row[col.header]);
  for (const k of ['car_wash_exterior_price', 'car_wash_interior_exterior_price',
    'car_wash_interior_exterior_underbody_price', 'general_service_price', 'pickup_drop_price']) {
    rec[k] = clean(rec[k]);
  }
  return rec;
};

/**
 * Parses the whole sheet. Returns { records, tyreColumns, batteryColumns, errors }.
 * Rows without Brand/Model/Variant are skipped (reported in errors).
 */
export const parseCatalogSheet = (rawRows) => {
  const headers = (rawRows[0] || []).map((h) => str(h));
  const tyreColumns = [];
  const batteryColumns = [];
  headers.forEach((h) => {
    const t = tyreColumnFromHeader(h);
    if (t && !tyreColumns.some((c) => c.fieldName === t.fieldName)) tyreColumns.push({ ...t, header: h });
    const b = batteryColumnFromHeader(h);
    if (b && !batteryColumns.some((c) => c.fieldName === b.fieldName)) batteryColumns.push({ ...b, header: h });
  });
  const records = [];
  const errors = [];
  rawRows.slice(1).forEach((arr, i) => {
    if (!Array.isArray(arr) || arr.every((c) => str(c) === '')) return;
    const row = {};
    headers.forEach((h, idx) => { if (h && !(h in row)) row[h] = arr[idx]; });
    const rec = recordFromRow(row, [...tyreColumns, ...batteryColumns]);
    if (!rec.brand_name || !rec.model || !rec.brand_model) {
      errors.push(`Row ${i + 2}: Brand, Model and Variant are required`);
      return;
    }
    if (rec.year_range && rec.year_from === null) errors.push(`Row ${i + 2}: unreadable Year Range "${rec.year_range}"`);
    records.push(rec);
  });
  return { records, tyreColumns, batteryColumns, errors };
};

const inYear = (r, year) => {
  const from = Number(r.year_from);
  if (!Number.isFinite(from) || r.year_from === null || r.year_from === '') return false;
  const to = r.year_to === null || r.year_to === undefined || r.year_to === '' ? Infinity : Number(r.year_to);
  return year >= from && year <= to;
};

const stripBrackets = (s) => norm(String(s || '').replace(/\[[^\]]*\]/g, ''));

/**
 * PDF "Price decision": filter by brand, model, year range and fuel, then
 * narrow by variant. Returns { row, yearMatched, variantMatched, candidates }
 * (row is null when the brand/model isn't in the catalogue).
 * When the year is unknown the newest catalogue period is preferred.
 */
export const findCatalogMatch = (rows, { brand, model, variant, fuel, year } = {}) => {
  const b = norm(brand);
  const mFull = norm(model);
  const mClean = stripBrackets(model);
  if (!b || !mFull || !Array.isArray(rows)) return { row: null, yearMatched: false, variantMatched: false, candidates: [] };

  const legacy = parseLegacyVariant(variant);
  const v = norm(legacy.variant);
  let y = Number(year) || legacy.year || null;
  if (y && (y < 1950 || y > 2100)) y = null;

  const brandRows = rows.filter((r) => norm(r.brand_name) === b);
  let cands = brandRows.filter((r) => norm(r.model) === mFull || norm(r.model) === mClean || stripBrackets(r.model) === mClean);
  if (!cands.length) {
    cands = brandRows.filter((r) => {
      const rm = norm(r.model);
      return rm && (rm.includes(mClean) || mClean.includes(rm));
    });
  }
  if (!cands.length) return { row: null, yearMatched: false, variantMatched: false, candidates: [] };

  // Old-format rows (before the catalogue workbook) have no year ranges:
  // the year can't be checked, so it mustn't make the match "unsure".
  const hasRanges = cands.some((r) => r.year_from !== undefined && r.year_from !== null && r.year_from !== '');
  let yearMatched = false;
  if (y) {
    const inRange = cands.filter((r) => inYear(r, y));
    if (inRange.length) {
      cands = inRange;
      yearMatched = true;
    }
  }

  const f = normalizeFuel(fuel);
  if (f) {
    const byFuel = cands.filter((r) => normalizeFuel(r.fuel_type) === f);
    if (byFuel.length) cands = byFuel;
  }

  let variantMatched = false;
  if (v) {
    const byVariant = cands.filter((r) => norm(r.brand_model) === v || norm(parseLegacyVariant(r.brand_model).variant) === v);
    if (byVariant.length) {
      cands = byVariant;
      variantMatched = true;
    } else {
      // Catalogue renamed the trim ("Style MT" → "1.8L TSI - Style MT"): accept
      // it only when exactly ONE variant contains the saved name as whole words.
      const words = (s) => ` ${norm(s).replace(/[^a-z0-9+]+/g, ' ').trim()} `;
      const needle = words(v);
      const containing = cands.filter((r) => words(r.brand_model).includes(needle));
      if (needle.trim() && new Set(containing.map((r) => norm(r.brand_model))).size === 1) {
        cands = containing;
        variantMatched = true;
      }
    }
  }

  if (!yearMatched) {
    cands = [...cands].sort((a, z) => (Number(z.year_from) || 0) - (Number(a.year_from) || 0));
  }
  const row = cands[0] || null;
  // PDF: a variant that isn't in the catalogue, or a year outside every
  // period, "goes to Carzzi for confirmation" — prices from a near-miss row
  // must not be charged.
  const confident = !!row && (!v || variantMatched) && (!y || !hasRanges || yearMatched);
  return { row, yearMatched, variantMatched, confident, candidates: cands };
};

/** Service price fields that switch to a Carzzi quote when not numeric. */
export const SERVICE_PRICE_FIELDS = [
  'general_service_price',
  'car_wash_exterior_price',
  'car_wash_interior_exterior_price',
  'car_wash_interior_exterior_underbody_price',
  'car_wash_price',
];
export const QUOTE_TEXT = 'Contact Carzzi';

/**
 * Row as served to booking clients: any service price that isn't a number
 * (blank, NA, PENDING, text) reads "Contact Carzzi"; when the match isn't
 * confident every price (service, tyre, battery) does. Older app builds
 * then also stop showing a price Carzzi wouldn't charge.
 */
export const pricedView = (row, confident) => {
  if (!row) return row;
  const out = { ...row };
  for (const k of SERVICE_PRICE_FIELDS) {
    if (k in out && numericPrice(out[k]) === null) out[k] = QUOTE_TEXT;
  }
  if (!confident) {
    for (const k of Object.keys(out)) {
      if (SERVICE_PRICE_FIELDS.includes(k) || k.startsWith('tyre_price_') || k.startsWith('battery_price_')) {
        out[k] = QUOTE_TEXT;
      }
    }
  }
  return out;
};

/** Vehicle document → match. */
export const findCatalogMatchForVehicle = (rows, vehicle) =>
  findCatalogMatch(rows, {
    brand: vehicle?.make,
    model: vehicle?.model,
    variant: vehicle?.variant,
    fuel: vehicle?.fuelType,
    year: vehicle?.year,
  });
