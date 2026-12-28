// Unit tests for pure helpers: escaping, formatting, cart arithmetic.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { installDom } from './helpers/dom.js';

installDom();
const { html, escapeHtml, raw, formatINR, formatQty, statusBadge } = await import('../web/js/core/ui.js');
const cart = await import('../web/js/pages/restaurant/cart.js');

test('html`` escapes interpolated values', () => {
  const evil = '<img src=x onerror="alert(1)">';
  assert.equal(html`<p>${evil}</p>`.toString(),
    '<p>&lt;img src=x onerror=&quot;alert(1)&quot;&gt;</p>');
});

test('html`` leaves nested html`` and raw() untouched, drops null/false', () => {
  const inner = html`<b>${'a&b'}</b>`;
  assert.equal(html`${inner}${raw('<i>x</i>')}${null}${false}${undefined}`.toString(), '<b>a&amp;b</b><i>x</i>');
});

test('html`` renders arrays and escapes each item', () => {
  assert.equal(html`<ul>${['<a>', 'b'].map((x) => html`<li>${x}</li>`)}</ul>`.toString(),
    '<ul><li>&lt;a&gt;</li><li>b</li></ul>');
});

test('escapeHtml handles quotes and numbers', () => {
  assert.equal(escapeHtml(`"'&`), '&quot;&#39;&amp;');
  assert.equal(escapeHtml(5), '5');
});

test('formatINR uses rupees and Indian digit grouping', () => {
  assert.equal(formatINR(1234567.5).replace(/\s/g, ''), '₹12,34,567.50');
  assert.equal(formatINR('abc').replace(/\s/g, ''), '₹0.00');
});

test('formatQty drops trailing zeros', () => assert.equal(formatQty('2.50'), '2.5'));

test('statusBadge uses a readable label', () => {
  assert.match(statusBadge('out_for_delivery').toString(), /Out for delivery/);
});

test('cart: set, merge, remove and total', () => {
  cart.clearCart();
  cart.setQty('a', 2);
  cart.setQty('b', 1.5);
  assert.equal(cart.cartCount(), 2);
  assert.equal(cart.cartTotal({ a: { price: 10 }, b: { price: 100 } }), 170);
  cart.setQty('a', 0);
  assert.equal(cart.getQty('a'), 0);
  assert.deepEqual(cart.toOrderItems(), [{ product_id: 'b', quantity: 1.5 }]);
});

test('cart: ignores unknown products in the total and persists to storage', () => {
  cart.clearCart();
  cart.setQty('ghost', 3);
  assert.equal(cart.cartTotal({}), 0);
  assert.ok(localStorage.getItem('fresh-supply-cart-v1').includes('ghost'));
});

// ---------- Migration 006 helpers: CSV, permissions, order preview, audit ----

// audit.js imports api.js, which needs a Supabase client to exist; a blank fake will do.
const { createFake, useFake } = await import('./helpers/fake-supabase.js');
useFake(createFake());
const { toCsv } = await import('../web/js/core/csv.js');
const { can, visibleNav, toPermissionSet } = await import('../web/js/core/permissions.js');
const { describeChanges } = await import('../web/js/pages/admin/audit.js');

test('toCsv: header row, quoting of commas, quotes and newlines, value functions', () => {
  const csv = toCsv([{ name: 'Spice, Hut', note: 'He said "hi"\nbye', total: 10 }], [
    { key: 'name', label: 'Customer' }, { key: 'note', label: 'Note' }, { label: 'Total', value: (r) => r.total * 2 },
  ]);
  assert.equal(csv, 'Customer,Note,Total\r\n"Spice, Hut","He said ""hi""\nbye",20');
});

test('toCsv: null and undefined become empty cells', () => {
  assert.equal(toCsv([{ a: null }], [{ key: 'a', label: 'A' }, { key: 'b', label: 'B' }]), 'A,B\r\n,');
});

test('can: super admin may do everything, others only what the matrix allows, customers nothing', () => {
  const superAdmin = { profile: { role: 'admin', team_role: 'super_admin' }, permissions: new Set() };
  const picker = { profile: { role: 'admin', team_role: 'picker' }, permissions: toPermissionSet([{ module: 'orders', action: 'view' }, { module: 'orders', action: 'edit' }]) };
  const customer = { profile: { role: 'restaurant' }, permissions: new Set() };
  assert.equal(can(superAdmin, 'team', 'edit'), true);
  assert.equal(can(picker, 'orders', 'edit'), true);
  assert.equal(can(picker, 'payments', 'edit'), false);
  assert.equal(can(customer, 'orders', 'view'), false);
  assert.equal(can(null, 'orders', 'view'), false);
  assert.deepEqual(visibleNav(picker), [{ href: '#orders', label: 'Orders' }]);
  assert.equal(visibleNav(superAdmin).length, 14, 'every module with a nav entry (pricing 009, procurement 011, fulfilment 012, payments 015, reports 019, knowledge_base 025)');
  // Launch modes (014) hide modules on top of the matrix.
  assert.equal(visibleNav(superAdmin, new Set(['pricing', 'inventory', 'procurement'])).length, 11);
  assert.deepEqual(visibleNav(picker, new Set(['orders'])), [], 'hidden beats granted');
});

test('orderPreview: below the minimum the delivery fee applies; with no fee the order is blocked', () => {
  cart.clearCart();
  cart.setQty('a', 10);                                   // 10 x 32 = 320
  const products = { a: { price: 32, gst_rate: 5 } };
  const withFee = cart.orderPreview(products, { min_order_value: 2000, delivery_fee_below_mov: 99 });
  assert.equal(withFee.subtotal, 320);
  assert.equal(withFee.tax, 16);
  assert.equal(withFee.shortfall, 1680);
  assert.equal(withFee.deliveryFee, 99);
  assert.equal(withFee.total, 435);
  assert.equal(withFee.canPlace, true);

  const noFee = cart.orderPreview(products, { min_order_value: 2000, delivery_fee_below_mov: 0 });
  assert.equal(noFee.canPlace, false);
  assert.equal(noFee.deliveryFee, 0);

  const above = cart.orderPreview(products, { min_order_value: 300, delivery_fee_below_mov: 99 });
  assert.equal(above.deliveryFee, 0);
  assert.equal(above.total, 336);
  assert.equal(cart.orderPreview(products, null).total, 336, 'no terms = no rules');
  cart.clearCart();
});

test('describeChanges: wrong delivery codes, the lock and the unlock read as sentences, and never show a code', () => {
  const line = (changes) => describeChanges({ table_name: 'delivery_code', action: 'update', row_id: '0f8c…', changes })[0].key;
  assert.equal(line({ event: 'wrong_try', order: 'ORD-1069', tries: 2 }), 'entered a wrong delivery code for ORD-1069 (wrong try 2 of 5)');
  assert.equal(line({ event: 'locked', order: 'ORD-1069', tries: 5 }), 'entered a fifth wrong delivery code for ORD-1069: the delivery is locked');
  assert.equal(line({ event: 'unlocked', order: 'ORD-1069', tries: 5 }), 'unlocked the delivery of ORD-1069 after 5 wrong codes');
  assert.equal(line({ event: 'unlocked', order: 'ORD-1069', tries: 1 }), 'unlocked the delivery of ORD-1069 after 1 wrong code');
  assert.equal(line({ event: 'reissued', count: 2, reason: 'Delivery codes are 6 digits from migration 044' }), '2 delivery codes were issued again as 6 digits');
  assert.equal(line({ event: 'reissued', count: 1 }), '1 delivery code was issued again as 6 digits');
  assert.equal(line({ event: 'wrong_try', tries: 1 }), 'entered a wrong delivery code for an order (wrong try 1 of 5)');
});

test('describeChanges: a two-step event tells its own short story, and one removed for someone else names them', () => {
  const line = (changes, action = 'insert') => describeChanges({ table_name: 'two_step', action, changes })[0].key;
  assert.equal(line({ event: 'enrolled' }), 'set up two-step login');
  assert.equal(line({ event: 'removed' }), 'removed their own two-step login');
  assert.equal(line({ event: 'code_rejected' }), 'entered a wrong two-step code');
  assert.equal(line({ event: 'removed', by_other: true, for: 'Sana Second', sessions_ended: 2 }, 'delete'),
    'removed two-step login for Sana Second, and signed them out of 2 devices');
  assert.equal(line({ event: 'removed', by_other: true, for: 'Sana Second', sessions_ended: 1 }, 'delete'),
    'removed two-step login for Sana Second, and signed them out of 1 device');
  assert.equal(line({ event: 'removed', by_other: true, sessions_ended: 0 }, 'delete'), 'removed two-step login for someone else');
});

test('describeChanges: updates list each changed column with old and new', () => {
  const lines = describeChanges({ action: 'update', changes: { price: { old: 32, new: 33 }, brand: { old: null, new: 'Farm' } } });
  assert.deepEqual(lines, [{ key: 'price', old: '32', new: '33' }, { key: 'brand', old: '—', new: 'Farm' }]);
  assert.deepEqual(describeChanges({ action: 'insert', changes: {} }), [{ key: 'created', old: null, new: null }]);
});

// ---------- Pricing engine (migration 009) -----------------------------------
// The four cases below are the SAME inputs as security_test.sql T30a–T30e; the
// SQL function and this JS one must give these numbers.
const pricing = await import('../web/js/core/pricing.js');

test('computePrice: cost + per-kg costs + fee + wastage + markup, rounded to ₹0.50 (= SQL T30a)', () => {
  const r = pricing.computePrice({ pricing_mode: 'rule', cost_method: 'quote', supplier_quote: 24, weight_kg: 1, transport_per_kg: 1.5, handling_per_kg: 0.5,
    packing_per_unit: 0, market_fee_pct: 2, other_cost_pct: 0, yield_pct: 100, wastage_pct: 8, markup_pct: 15, min_markup_pct: 8,
    rounding_step: 0.5, round_mode: 'nearest', benchmark_price: 32, benchmark_cap_pct: 10, benchmark_age_days: 1 });
  assert.equal(r.landed_cost, 28.83);
  assert.equal(r.suggested_price, 33);
  assert.equal(r.margin_amount, 4.17);
  assert.equal(r.markup_effective_pct, 14.48);
  assert.equal(r.margin_pct, 12.64);
  assert.deepEqual(r.flags, []);
});

test('computePrice: yield and wastage, round up to ₹5, stale benchmark and cost move flagged (= SQL T30b)', () => {
  const r = pricing.computePrice({ pricing_mode: 'rule', cost_method: 'weighted_avg_30d', avg_cost_30d: 100, latest_cost: 120, weight_kg: 1, yield_pct: 70,
    wastage_pct: 3, markup_pct: 10, min_markup_pct: 5, rounding_step: 5, round_mode: 'up', benchmark_price: 150, benchmark_age_days: 9 });
  assert.equal(r.landed_cost, 147.28);
  assert.equal(r.suggested_price, 165);
  assert.equal(r.margin_amount, 17.72);
  assert.deepEqual(r.flags, ['stale_benchmark', 'cost_moved']);
});

test('computePrice: manual price below cost, benchmark cap, no cost (= SQL T30c–e)', () => {
  const manual = pricing.computePrice({ pricing_mode: 'manual', manual_price: 20, latest_cost: 25, cost_method: 'latest', rounding_step: 1, round_mode: 'nearest' });
  assert.equal(manual.suggested_price, 20);
  assert.deepEqual(manual.flags, ['manual', 'below_cost']);

  const capped = pricing.computePrice({ pricing_mode: 'rule', cost_method: 'quote', supplier_quote: 100, markup_pct: 50, benchmark_price: 120, benchmark_cap_pct: 10,
    rounding_step: 1, round_mode: 'nearest', min_markup_pct: 40 });
  assert.equal(capped.suggested_price, 132);
  assert.equal(capped.capped, true);
  assert.deepEqual(capped.flags, ['capped', 'below_min_markup']);

  const none = pricing.computePrice({ pricing_mode: 'rule', cost_method: 'latest', markup_pct: 10 });
  assert.equal(none.suggested_price, null);
  assert.deepEqual(none.flags, ['no_cost']);

  const eggs = pricing.computePrice({ pricing_mode: 'fixed_over_benchmark', fixed_margin_amount: 9, benchmark_price: 180, rounding_step: 1, round_mode: 'nearest', latest_cost: 170, cost_method: 'latest' });
  assert.equal(eggs.suggested_price, 189, 'NECC + ₹9 per tray');
  assert.deepEqual(pricing.computePrice({ pricing_mode: 'fixed_over_benchmark', fixed_margin_amount: 9, latest_cost: 170, cost_method: 'latest' }).flags, ['no_benchmark']);
});

test('roundPrice, weightKg, marginOf, sparklinePath', () => {
  assert.equal(pricing.roundPrice(33.15, 0.5, 'nearest'), 33);
  assert.equal(pricing.roundPrice(33.26, 0.5, 'nearest'), 33.5);
  assert.equal(pricing.roundPrice(162.0029, 5, 'up'), 165);
  assert.equal(pricing.roundPrice(165, 5, 'up'), 165, 'already on the step stays');
  assert.equal(pricing.roundPrice(12.345, 0, 'nearest'), 12.35, 'no step = 2 decimals');
  assert.equal(pricing.weightKg({ pack_size: 15, pack_unit: 'l' }), 15);
  assert.equal(pricing.weightKg({ pack_size: 500, pack_unit: 'g' }), 0.5);
  assert.equal(pricing.weightKg({ pack_size: 30, pack_unit: 'pc' }), null);
  assert.deepEqual(pricing.marginOf(24, 21.74), { amount: 2.26, pct: 9.42, markupPct: 10.4 });
  assert.deepEqual(pricing.marginOf(24, null), { amount: null, pct: null, markupPct: null });
  assert.equal(pricing.sparklinePath([1], 100, 20), '', 'one point draws nothing');
  assert.match(pricing.sparklinePath([10, 20, 15], 100, 20), /^M0,19 L50,1 L100,10$/);
});

const { parseCsv } = await import('../web/js/core/csv.js');
const { csvToBenchmarks } = await import('../web/js/pages/admin/benchmarks.js');

test('parseCsv: quoted cells, doubled quotes, CRLF, BOM, blank lines', () => {
  const parsed = parseCsv('﻿SKU,Price,Market\r\nVEG-001,24.5,"MVP Colony, gate 2"\r\n"X-""1""",10,\r\n\r\n');
  assert.deepEqual(parsed.headers, ['sku', 'price', 'market']);
  assert.deepEqual(parsed.rows, [{ sku: 'VEG-001', price: '24.5', market: 'MVP Colony, gate 2' }, { sku: 'X-"1"', price: '10', market: '' }]);
  assert.deepEqual(parseCsv(''), { headers: [], rows: [] });
});

test('csvToBenchmarks: resolves SKU and source, fills defaults, reports bad lines by number', () => {
  const parsed = parseCsv('sku,price,source,date\nVEG-001,24,rythu_bazaar,2026-10-15\nveg-002,22,,\nNOPE,5,,\nVEG-001,abc,,\nVEG-001,30,necc,15/10/2026');
  const { rows, problems } = csvToBenchmarks(parsed, [{ id: 'p1', sku: 'VEG-001' }, { id: 'p2', sku: 'VEG-002' }],
    [{ id: 's1', code: 'rythu_bazaar' }, { id: 's2', code: 'necc' }], { source_id: 's2', price_date: '2026-10-14' });
  assert.deepEqual(rows, [
    { source_id: 's1', product_id: 'p1', price_date: '2026-10-15', price: 24, market: null },
    { source_id: 's2', product_id: 'p2', price_date: '2026-10-14', price: 22, market: null },
  ]);
  assert.deepEqual(problems, ['line 4: unknown SKU "NOPE"', 'line 5: price "abc" is not a number', 'line 6: date "15/10/2026" must be YYYY-MM-DD']);
});

const { ruleInForce } = await import('../web/js/pages/admin/pricing-rules.js');
const { displayPrice } = await import('../web/js/pages/restaurant/catalogue.js');

test('ruleInForce picks the newest started, unexpired row for the category; displayPrice honours the GST setting', () => {
  const rules = [
    { id: 'g', category_id: null, effective_from: '2026-01-01', effective_to: null, markup_pct: 10 },
    { id: 'v1', category_id: 'c1', effective_from: '2026-01-01', effective_to: '2026-10-31', markup_pct: 15 },
    { id: 'v2', category_id: 'c1', effective_from: '2026-11-01', effective_to: null, markup_pct: 14 },
  ];
  assert.equal(ruleInForce(rules, 'c1', '2026-10-15').id, 'v1');
  assert.equal(ruleInForce(rules, 'c1', '2026-11-01').id, 'v2');
  assert.equal(ruleInForce(rules, 'c2', '2026-10-15'), null, 'no own rule → caller falls back to global');
  assert.equal(ruleInForce(rules, null, '2026-10-15').id, 'g');
  assert.deepEqual(displayPrice({ price: 100, gst_rate: 5 }, { show_prices_incl_gst: true }), { amount: 105, inclGst: true });
  assert.deepEqual(displayPrice({ price: 100, gst_rate: 5 }, null), { amount: 100, inclGst: false });
});

// ---------- Catalogue + (migration 010) -------------------------------------
const cat = await import('../web/js/core/catalogue.js');
const { csvToProducts, categoryByName } = await import('../web/js/core/csv-import.js');
const { listPrice } = await import('../web/js/pages/admin/price-lists.js');

const CATS = [
  { id: 'veg', name: 'Vegetables', parent_id: null, sort_order: 10 },
  { id: 'leafy', name: 'Leafy greens', parent_id: 'veg', sort_order: 11 },
  { id: 'root', name: 'Root vegetables', parent_id: 'veg', sort_order: 12 },
  { id: 'dairy', name: 'Dairy & Eggs', parent_id: null, sort_order: 30 },
];
const PRODS = [
  { id: 'a', sku: 'VEG-001', name: 'Tomato', price: 32, category_id: 'veg', brand: null, veg_type: 'veg', in_stock: true, stock_qty: 10 },
  { id: 'b', sku: 'VEG-005', name: 'Coriander', price: 60, category_id: 'leafy', brand: 'Farm', veg_type: 'veg', in_stock: true, stock_qty: 0 },
  { id: 'c', sku: 'DAI-005', name: 'Eggs', price: 195, category_id: 'dairy', brand: 'Suguna', veg_type: 'non_veg', in_stock: true, stock_qty: 5 },
  { id: 'r1', sku: 'GRN-001', name: 'Basmati Rice', price: 110, category_id: 'dairy', brand: null, in_stock: true, stock_qty: 5 },
  { id: 'r25', sku: 'GRN-001-25', name: 'Basmati Rice (25 kg bag)', price: 2600, category_id: 'dairy', parent_product_id: 'r1', variant_label: '25 kg bag', in_stock: true, stock_qty: 5 },
];

test('categoryTree / categoryOptions / categoryFamily: two levels in order with paths', () => {
  const tree = cat.categoryTree(CATS);
  assert.deepEqual(tree.map((t) => [t.name, t.children.map((c) => c.name)]), [['Vegetables', ['Leafy greens', 'Root vegetables']], ['Dairy & Eggs', []]]);
  assert.deepEqual(cat.categoryOptions(CATS).map((c) => `${c.depth}:${c.path}`), ['0:Vegetables', '1:Vegetables › Leafy greens', '1:Vegetables › Root vegetables', '0:Dairy & Eggs']);
  assert.deepEqual(cat.categoryFamily(CATS, 'veg'), ['veg', 'leafy', 'root']);
  assert.deepEqual(cat.categoryFamily(CATS, 'leafy'), ['leafy']);
  assert.equal(cat.categoryFamily(CATS, ''), null);
});

test('filterProducts: category family, search, brand, veg type, in-stock and sort', () => {
  const names = (opts) => cat.filterProducts(PRODS, { categories: CATS, ...opts }).map((p) => p.name);
  assert.deepEqual(names({ categoryId: 'veg' }), ['Coriander', 'Tomato'], 'a parent includes its sub-categories, sorted by name');
  assert.deepEqual(names({ categoryId: 'leafy' }), ['Coriander']);
  assert.deepEqual(names({ search: 'farm' }), ['Coriander'], 'search also matches the brand');
  assert.deepEqual(names({ brand: 'Suguna' }), ['Eggs']);
  assert.deepEqual(names({ vegType: 'non_veg' }), ['Eggs']);
  assert.deepEqual(names({ categoryId: 'veg', inStockOnly: true }), ['Tomato']);
  assert.deepEqual(names({ sort: 'price_desc' }).slice(0, 2), ['Basmati Rice (25 kg bag)', 'Eggs']);
  assert.deepEqual(names({ sort: 'price_asc' })[0], 'Tomato');
  assert.deepEqual(cat.brandsOf(PRODS), ['Farm', 'Suguna']);
});

test('groupVariants: one card per main product with its packs; applyPriceList keeps the published price', () => {
  const groups = cat.groupVariants(PRODS);
  assert.equal(groups.length, 4);
  const rice = groups.find((g) => g.main.id === 'r1');
  assert.deepEqual(rice.variants.map((v) => v.id), ['r1', 'r25']);
  assert.deepEqual(cat.groupVariants([PRODS[4]]).map((g) => g.main.id), ['r25'], 'a pack whose main product is filtered out stands alone');
  const priced = cat.applyPriceList(PRODS, [{ product_id: 'a', price: 30.4 }]);
  assert.equal(priced[0].price, 30.4);
  assert.equal(priced[0].list_price, 32);
  assert.equal(priced[1].list_price, undefined);
});

test('csvToProducts: new rows need the basics, existing rows take just the columns given, bad lines are reported', () => {
  const parsed = parseCsv([
    'sku,name,category,price,unit,gst_rate,hsn_code,veg_type,sold_by_weight,parent_sku,variant_label',
    'VEG-009,Spinach,Vegetables › Leafy greens,40,kg,0,0709,veg,yes,,',
    'VEG-001,,,35,,,,,,,',
    'RULE-1,,,99,,,,,,,',
    'NEW-2,No category,,10,kg,,,,,,',
    'NEW-3,Bad gst,Vegetables,10,kg,7,,,,,',
    'GRN-001-5,Rice 5 kg,Dairy & Eggs,560,bag,5,,,no,GRN-001,5 kg bag',
    'BAD-4,Veg?,Vegetables,10,kg,,,maybe,,,',
  ].join('\n'));
  const existing = [{ id: 'a', sku: 'VEG-001', price_source: 'manual' }, { id: 'x', sku: 'RULE-1', price_source: 'rule' }, { id: 'r1', sku: 'GRN-001' }];
  const { rows, problems, created, updated } = csvToProducts(parsed, { categories: CATS, hsnCodes: [{ code: '0709' }], existing });
  assert.equal(created, 2);
  assert.equal(updated, 2);
  assert.deepEqual(rows[0], { sku: 'VEG-009', name: 'Spinach', category_id: 'leafy', price: 40, unit: 'kg', gst_rate: 0, hsn_code: '0709', veg_type: 'veg', sold_by_weight: true });
  assert.deepEqual(rows[1], { sku: 'VEG-001', price: 35, id: 'a' }, 'only the columns present');
  assert.deepEqual(rows[2], { sku: 'RULE-1', id: 'x' }, 'board-priced product keeps its price');
  assert.deepEqual(rows[3], { sku: 'GRN-001-5', name: 'Rice 5 kg', category_id: 'dairy', price: 560, unit: 'bag', gst_rate: 5, sold_by_weight: false, parent_product_id: 'r1', variant_label: '5 kg bag' });
  assert.deepEqual(problems, [
    'line 4 (RULE-1): price skipped — published from the price board',
    'line 5 (NEW-2): new product needs category',
    'line 6 (NEW-3): gst_rate must be 0, 5, 12, 18 or 28',
    'line 8 (BAD-4): veg_type must be veg or non_veg',
  ]);
  assert.equal(categoryByName(CATS, 'vegetables > leafy greens').id, 'leafy');
  assert.equal(categoryByName(CATS, 'Nope'), null);
});

test('listPrice: a fixed item beats the % adjustment (mirror of customer_price)', () => {
  const list = { adjustment_pct: -5 };
  assert.equal(listPrice({ id: 'a', price: 32 }, list, []), 30.4);
  assert.equal(listPrice({ id: 'a', price: 32 }, list, [{ product_id: 'a', price: 30 }]), 30);
  assert.equal(listPrice({ id: 'a', price: 32 }, { adjustment_pct: 0 }, []), 32);
});

// ---------------------------------------------------------------------------
// Procurement helpers (migration 011). suggestedBuy uses the same numbers as
// security_test.sql T45c: demand 20.8, free stock 180, alert level 20, open PO 0.
// ---------------------------------------------------------------------------
import { suggestedBuy, roundToMoq, groupBySupplier, poTotals, outstandingLines, poMessage, whatsappLink } from '../web/js/core/procurement.js';

test('suggestedBuy: demand × cover + alert level − free stock − on order, never negative (mirror of buying_list)', () => {
  const tomato = { demand_qty: 20.8, free_stock: 180, open_po_qty: 0, low_stock_threshold: 20 };
  assert.equal(suggestedBuy(tomato, 1), 0, 'stock already covers the day');
  assert.equal(suggestedBuy(tomato, 10), 48, '20.8 × 10 + 20 − 180 = 48 (T45d)');
  assert.equal(suggestedBuy({ demand_qty: 30, free_stock: 5, open_po_qty: 10, low_stock_threshold: 10 }), 25);
  assert.equal(suggestedBuy({ demand_qty: '12.5', free_stock: null, open_po_qty: undefined, low_stock_threshold: '0' }, 2), 25, 'strings and nulls are tolerated');
  assert.equal(suggestedBuy({ demand_qty: 1, free_stock: 1, open_po_qty: 0, low_stock_threshold: 0.1 }, 1), 0.1, 'rounded to 2 dp');
});

test('roundToMoq: rounds up to a multiple of the MOQ; zero stays zero', () => {
  assert.equal(roundToMoq(48, 50), 50);
  assert.equal(roundToMoq(51, 50), 100);
  assert.equal(roundToMoq(7.2, 1), 8);
  assert.equal(roundToMoq(7.2, null), 8, 'no MOQ behaves like 1');
  assert.equal(roundToMoq(0, 50), 0);
  assert.equal(roundToMoq(-3, 10), 0);
});

test('groupBySupplier: one group per supplier with the rate as line cost; no supplier → null group', () => {
  const groups = groupBySupplier([
    { product_id: 'p1', name: 'Tomato', unit: 'kg', quantity: 50, supplier_id: 's1', supplier_name: 'Farm Co', rate: '21' },
    { product_id: 'p3', name: 'Paneer', unit: 'kg', quantity: 10, supplier_id: 's2', supplier_name: 'Dairy', rate: 290 },
    { product_id: 'p2', name: 'Onion', unit: 'kg', quantity: 20, supplier_id: 's1', supplier_name: 'Farm Co', rate: null },
    { product_id: 'p4', name: 'Ginger', unit: 'kg', quantity: 5, supplier_id: null, supplier_name: null, rate: null },
  ]);
  assert.equal(groups.length, 3);
  assert.deepEqual(groups[0], { supplier_id: 's1', supplier_name: 'Farm Co', lines: [
    { product_id: 'p1', name: 'Tomato', unit: 'kg', quantity: 50, unit_cost: 21 }, { product_id: 'p2', name: 'Onion', unit: 'kg', quantity: 20, unit_cost: null }] });
  assert.equal(groups[1].lines[0].unit_cost, 290);
  assert.equal(groups[2].supplier_id, null);
});

test('poTotals / outstandingLines: value counts only costed lines; outstanding = ordered − received − rejected, floored at 0', () => {
  const items = [
    { qty_ordered: 60, unit_cost: 21, qty_received: 55, qty_rejected: 5 },
    { qty_ordered: 10, unit_cost: 290, qty_received: 0, qty_rejected: 0 },
    { qty_ordered: 4, unit_cost: null, qty_received: 6, qty_rejected: 0 },
  ];
  assert.deepEqual(poTotals(items), { ordered: 74, received: 61, rejected: 5, value: 60 * 21 + 10 * 290 });
  assert.deepEqual(outstandingLines(items).map((i) => i.outstanding), [0, 10, 0]);
  assert.deepEqual(poTotals([]), { ordered: 0, received: 0, rejected: 0, value: 0 });
});

test('poMessage / whatsappLink: readable PO text; 10-digit Indian numbers get the 91 prefix', () => {
  const po = {
    po_number: 'PO-1000', expected_date: '2026-10-16', notes: 'Gate 2', warehouses: { name: 'Vizag main', address: 'Marripalem' },
    purchase_order_items: [{ products: { name: 'Tomato', unit: 'kg' }, qty_ordered: 60, unit_cost: 21 }, { product_id: 'x', qty_ordered: 4, unit_cost: null }],
  };
  const text = poMessage(po, { name: 'Fresh Supply Pvt Ltd', phone: '040-123' });
  assert.match(text, /^Purchase order PO-1000 from Fresh Supply Pvt Ltd\n/);
  assert.match(text, /Deliver by 2026-10-16 to Vizag main, Marripalem/);
  assert.match(text, /• Tomato: 60 kg @ ₹21\.00\n• x: 4/);
  assert.match(text, /Note: Gate 2/);
  assert.match(text, /Call 040-123\.$/);
  assert.equal(whatsappLink('98480 12345', 'hi there'), 'https://wa.me/919848012345?text=hi%20there');
  assert.equal(whatsappLink('+91 98480 12345', 'x'), 'https://wa.me/919848012345?text=x');
  assert.equal(whatsappLink(null, 'x'), 'https://wa.me/?text=x', 'no phone → WhatsApp asks for a contact');
});

// ---------------------------------------------------------------------------
// Fulfilment helpers (migration 012)
// ---------------------------------------------------------------------------
import { tripStops, tripCodToCollect, tripOpenStops, expiryTone, pickListTotals, cashInHand, buildReturns } from '../web/js/core/fulfilment.js';

test('tripStops: orders in stop order; cod-to-collect sums unpaid COD only', () => {
  const trip = { trip_orders: [
    { stop_seq: 2, orders: { id: 'b', payment_method: 'cod', payment_status: 'unpaid', total_amount: 200, status: 'out_for_delivery' } },
    { stop_seq: 1, orders: { id: 'a', payment_method: 'cod', payment_status: 'paid', total_amount: 100, status: 'delivered' } },
    { stop_seq: 3, orders: { id: 'c', payment_method: 'credit', payment_status: 'unpaid', total_amount: 500, status: 'out_for_delivery' } },
  ] };
  assert.deepEqual(tripStops(trip).map((o) => o.id), ['a', 'b', 'c']);
  assert.equal(tripCodToCollect(trip), 200, 'only the unpaid COD order (b) counts');
  assert.equal(tripOpenStops(trip), 2, 'a is delivered, b and c still open');
  assert.equal(tripCodToCollect({}), 0);
});

test('expiryTone: expired / soon / ok', () => {
  assert.equal(expiryTone(-1), 'expired');
  assert.equal(expiryTone(0), 'soon');
  assert.equal(expiryTone(2), 'soon');
  assert.equal(expiryTone(3), 'ok');
  assert.equal(expiryTone(null), 'ok');
});

test('pickListTotals: products, units and short count', () => {
  assert.deepEqual(pickListTotals([
    { pick_qty: 10, short: 0 }, { pick_qty: 5.5, short: 2 }, { pick_qty: 3, short: 0 },
  ]), { products: 3, units: 18.5, shortProducts: 1 });
  assert.deepEqual(pickListTotals([]), { products: 0, units: 0, shortProducts: 0 });
});

test('cashInHand: collected minus settled', () => {
  assert.equal(cashInHand({ collected: 355, settled: 100 }), 255);
  assert.equal(cashInHand({}), 0);
});

test('buildReturns: a return must be >0 and strictly below the billed quantity', () => {
  const items = [{ id: 'i1', product_name: 'Tomato', quantity: 10 }, { id: 'i2', product_name: 'Paneer', quantity: 2 }];
  assert.deepEqual(buildReturns(items, new Map([['i1', '2'], ['i2', '0']])), { lines: [{ order_item_id: 'i1', qty: 2 }] });
  assert.match(buildReturns(items, new Map([['i1', '10']])).error, /refuse the whole order/);
  assert.match(buildReturns(items, new Map([['i1', '-1']])).error, /negative/);
  assert.match(buildReturns(items, new Map([['x', '1']])).error, /Unknown line/);
  assert.deepEqual(buildReturns(items, new Map()), { lines: [] });
});

// ---------- Launch control (migration 014) ------------------------------------
const launch = await import('../web/js/core/launch.js');

test('launch: the two modes decide which admin modules hide; the full app hides nothing', () => {
  assert.deepEqual([...launch.hiddenModules({ pricing_mode: 'advanced', stock_mode: 'counted' })], []);
  assert.deepEqual([...launch.hiddenModules({ pricing_mode: 'simple', stock_mode: 'counted' })], ['pricing']);
  assert.deepEqual([...launch.hiddenModules({ pricing_mode: 'advanced', stock_mode: 'simple' })], ['inventory', 'procurement']);
  assert.deepEqual([...launch.hiddenModules({ pricing_mode: 'simple', stock_mode: 'simple' })], ['pricing', 'inventory', 'procurement']);
  assert.deepEqual([...launch.hiddenModules(undefined)], [], 'no settings read = full menu; the database still enforces');
  assert.equal(launch.isLite({ pricing_mode: 'simple', stock_mode: 'simple' }), true);
  assert.equal(launch.isLite({ pricing_mode: 'simple', stock_mode: 'counted' }), false);
});

test('launch: the dashboard summary names what is off and says nothing when everything is on', () => {
  const sectors = [{ name: 'Restaurants', is_active: false }, { name: 'Army cantonments', is_active: true }];
  assert.deepEqual(launch.launchSummary({ pricing_mode: 'simple', stock_mode: 'simple' }, sectors), [
    'Live for Army cantonments · not yet: Restaurants',
    'Simple pricing: prices are typed on the product form',
    'Simple stock: in stock / out of stock only, no quantities',
  ]);
  assert.deepEqual(launch.launchSummary({ pricing_mode: 'advanced', stock_mode: 'counted' }, [{ name: 'Restaurants', is_active: true }]), []);
});

// ---------- Payments & credit (migration 015) ---------------------------------
const recv = await import('../web/js/core/receivables.js');

test('fifoAllocate: oldest due first, each item up to its balance, the rest on account (mirrors allocate_customer_credits)', () => {
  const items = [
    { id: 'b', kind: 'order', number: 'ORD-2', balance: 100, due_date: '2026-10-20', item_date: '2026-10-13' },
    { id: 'a', kind: 'order', number: 'ORD-1', balance: 239, due_date: '2026-10-19', item_date: '2026-10-12' },
    { id: 'c', kind: 'debit_note', number: 'DN-1', balance: 40, due_date: null, item_date: '2026-10-14' },
    { id: 'paid', kind: 'order', number: 'ORD-0', balance: 0, due_date: '2026-10-01', item_date: '2026-09-24' },
  ];
  assert.deepEqual(recv.fifoAllocate(300, items), { lines: [{ id: 'a', kind: 'order', number: 'ORD-1', amount: 239 }, { id: 'b', kind: 'order', number: 'ORD-2', amount: 61 }], leftover: 0 });
  assert.deepEqual(recv.fifoAllocate(400, items).leftover, 21);
  assert.deepEqual(recv.fifoAllocate(400, items).lines.map((l) => l.id), ['a', 'b', 'c'], 'a null due date sorts last');
  assert.deepEqual(recv.fifoAllocate(0, items), { lines: [], leftover: 0 });
});

test('agingTotals, daysOverdue and agingBucket match the report columns', () => {
  const totals = recv.agingTotals([
    { outstanding: 239, current_due: 0, d1_30: 239, d31_60: 0, d61_90: 0, d90_plus: 0, overdue: 239, unapplied_credit: 0 },
    { outstanding: -61, current_due: 0, d1_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0, overdue: 0, unapplied_credit: 61 },
  ]);
  assert.equal(totals.outstanding, 178); assert.equal(totals.d1_30, 239); assert.equal(totals.unapplied_credit, 61);
  assert.equal(recv.daysOverdue('2026-10-19', '2026-10-20'), 1);
  assert.equal(recv.daysOverdue('2026-10-21', '2026-10-20'), 0);
  assert.equal(recv.daysOverdue(null, '2026-10-20'), 0);
  assert.deepEqual([0, 1, 30, 31, 60, 61, 90, 91].map(recv.agingBucket), ['current', '1–30', '1–30', '31–60', '31–60', '61–90', '61–90', '90+']);
});


// ---------- Customer edit window (migration 017) ------------------------------
const custOrders = await import('../web/js/pages/restaurant/orders.js');

test('canCustomerChange: inside window = true, past window = false, status not placed = false, window 0 = never', () => {
  const terms = { customer_edit_window_minutes: 15 };
  const fresh = { status: 'placed', created_at: new Date(Date.now() - 5 * 60_000).toISOString() };
  const stale = { status: 'placed', created_at: new Date(Date.now() - 20 * 60_000).toISOString() };
  assert.equal(custOrders.canCustomerChange(fresh, terms), true);
  assert.equal(custOrders.canCustomerChange(stale, terms), false);
  assert.equal(custOrders.canCustomerChange({ ...fresh, status: 'confirmed' }, terms), false);
  assert.equal(custOrders.canCustomerChange(fresh, { customer_edit_window_minutes: 0 }), false);
  assert.equal(custOrders.canCustomerChange(fresh, undefined), true, 'default window is 15');
});

test('minutesLeftToChange rounds up and bottoms out at 0', () => {
  const terms = { customer_edit_window_minutes: 15 };
  const t = (minutesAgo) => ({ created_at: new Date(Date.now() - minutesAgo * 60_000).toISOString() });
  assert.ok([3, 4].includes(custOrders.minutesLeftToChange(t(11), terms)), 'about 4 min left');
  assert.equal(custOrders.minutesLeftToChange(t(20), terms), 0);
  assert.ok([14, 15].includes(custOrders.minutesLeftToChange(t(0.5), terms)), 'nearly a full window');
});


// ---------- Notifications & support (migration 018) ---------------------------
const notify = await import('../web/js/core/notify.js');

test('renderTemplate fills known placeholders and leaves unknown ones visible (mirrors render_template in SQL)', () => {
  assert.equal(notify.renderTemplate('Hi {customer}, order {order} total {total} {unknown} {', { customer: 'Spice Hut', order: 'ORD-1', total: '₹10' }),
    'Hi Spice Hut, order ORD-1 total ₹10 {unknown} {');
  assert.equal(notify.renderTemplate(null, {}), '');
  assert.equal(notify.renderTemplate('{a}{a}', { a: 'x' }), 'xx');
  assert.deepEqual(notify.templatePlaceholders('{order} and {total} and {order}'), ['order', 'total']);
  assert.deepEqual(notify.unknownPlaceholders('{order} {totl}', ['order', 'total']), ['totl']);
});

test('phoneDigits normalises Indian numbers like phone_for_sms; tel / WhatsApp / map hrefs follow', () => {
  assert.equal(notify.phoneDigits('+91 99000 11111'), '919900011111');
  assert.equal(notify.phoneDigits('09900011111'), '919900011111');
  assert.equal(notify.phoneDigits('9900011111'), '919900011111');
  assert.equal(notify.phoneDigits('12345'), null);
  assert.equal(notify.telHref('99000 11111'), 'tel:+919900011111');
  assert.equal(notify.whatsappHref('9900011111', 'Hi there'), 'https://wa.me/919900011111?text=Hi%20there');
  assert.equal(notify.whatsappHref('123'), null);
  assert.equal(notify.mapHref(17.6868, 83.2185), 'https://www.google.com/maps?q=17.6868,83.2185');
  assert.equal(notify.mapHref(null, null, '12 MG Road'), 'https://www.google.com/maps/search/12%20MG%20Road');
  assert.equal(notify.mapHref(null, null, ''), null);
  assert.equal(notify.contactLinks('12'), '', 'no usable number → nothing rendered');
  assert.match(notify.contactLinks('9900011111', 'x').toString(), /tel:\+919900011111.*wa\.me\/919900011111\?text=x/);
});


// ---------- Reports & dashboard (migration 019) ------------------------------
const reports = await import('../web/js/core/reports.js');
const pageMod = await import('../web/js/pages/page.js');

test('reportTotals sums the money and count columns; reportColumns differ for product groupings', () => {
  const rows = [{ orders: 2, subtotal: 100, tax: 5, delivery_fee: 0, total: 105, cancelled: 1 }, { orders: 1, subtotal: 50.5, tax: 0, delivery_fee: 49, total: 99.5, cancelled: 0 }];
  assert.deepEqual(reports.reportTotals(rows), { orders: 3, quantity: 0, subtotal: 150.5, tax: 5, delivery_fee: 49, total: 204.5, cancelled: 1 });
  assert.deepEqual(reports.reportColumns('day').map((c) => c.key), ['label', 'orders', 'subtotal', 'tax', 'delivery_fee', 'total', 'cancelled']);
  assert.deepEqual(reports.reportColumns('product').map((c) => c.key), ['label', 'orders', 'quantity', 'total', 'cancelled']);
  assert.equal(reports.reportColumns('customer')[0].label, 'Customer');
});

test('barHeights scales to the peak and handles an all-zero series; date helpers', () => {
  assert.deepEqual(reports.barHeights([0, 50, 100, 25]), [0, 50, 100, 25]);
  assert.deepEqual(reports.barHeights([0, 0]), [0, 0]);
  assert.deepEqual(reports.barHeights(['3', null], 60), [60, 0]);
  const r = reports.lastNDays(7);
  assert.match(r.from, /^\d{4}-\d{2}-\d{2}$/); assert.ok(r.from < r.to);
  assert.equal(reports.shortDate('2026-10-26'), '26 Oct');
});

test('renderBody turns "## " lines into headings and blank lines into paragraphs, escaping HTML', () => {
  const out = pageMod.renderBody('Intro <b>x</b>\n\n## Heading\n\nPara one.\nStill one.').map((h) => h.toString());
  assert.equal(out.length, 3);
  assert.match(out[0], /^<p>Intro &lt;b&gt;x&lt;\/b&gt;<\/p>$/);
  assert.equal(out[1], '<h2>Heading</h2>');
  assert.match(out[2], /^<p>Para one\.\nStill one\.<\/p>$/);
});

test('renderBody reads a page saved with the two characters "\\n" as if it had real line breaks (the nine seeded pages)', () => {
  // The seed wrote backslash-n as text, so About, Terms, Privacy and the rest each showed as one block; Terms, which
  // starts with "## ", showed as one giant heading. Migration 041 repairs the rows; this keeps them readable before it.
  const seeded = '## Terms of use\\n\\nBy ordering you agree to these terms.\\n\\n## Payment\\n\\nCheque or bank transfer.';
  assert.equal(seeded.includes('\n'), false, 'the fixture really has no line break in it');
  const out = pageMod.renderBody(seeded).map((h) => h.toString());
  assert.deepEqual(out, ['<h2>Terms of use</h2>', '<p>By ordering you agree to these terms.</p>', '<h2>Payment</h2>', '<p>Cheque or bank transfer.</p>']);
});


// ---------- Ordering + (migration 021) --------------------------------------
const bulk = await import('../web/js/core/bulk-order.js');
const calc = await import('../web/js/core/calculators.js');
const { parseCsv: parseCsvForBulk } = await import('../web/js/core/csv.js');

test('csvToCartLines matches by sku or product name, raises to the minimum, merges duplicates and reports problems', () => {
  const products = [{ id: 'p1', sku: 'VEG-001', name: 'Tomato', min_order_qty: 5, in_stock: true, is_active: true },
                    { id: 'p2', sku: 'DAI-002', name: 'Paneer', min_order_qty: 1, in_stock: false, is_active: true }];
  const parsed = parseCsvForBulk('sku,product,quantity\nveg-001,,2\n,tomato,10\n,Paneer,3\nXXX,,4\nVEG-001,,abc\n');
  const r = bulk.csvToCartLines(parsed, products);
  assert.deepEqual(r.lines, [{ product_id: 'p1', quantity: 15, name: 'Tomato' }]);   // 2 → raised to 5, + 10
  assert.equal(r.problems.length, 4);
  assert.match(r.problems[0], /raised to its minimum of 5/);
  assert.match(r.problems[1], /Paneer is not available/);
  assert.match(r.problems[2], /"XXX" is not in the catalogue/);
  assert.match(r.problems[3], /must be a number/);
  assert.deepEqual(bulk.csvToCartLines(parseCsvForBulk('foo,bar\n1,2'), products).problems, ['The file needs a "sku" (or "product") column and a "quantity" column.']);
  assert.equal(bulk.bulkOrderTemplate(products).split('\r\n')[1], 'VEG-001,Tomato,5');
});

test('deliveryFeeEstimate mirrors the minimum-order rule; creditCostEstimate values the float', () => {
  const sector = { min_order_value: 2000, delivery_fee_below_mov: 99 };
  assert.deepEqual(calc.deliveryFeeEstimate(sector, 2500), { mov: 2000, shortfall: 0, fee: 0, canOrder: true, total: 2500 });
  assert.deepEqual(calc.deliveryFeeEstimate(sector, 1500), { mov: 2000, shortfall: 500, fee: 99, canOrder: true, total: 1599 });
  assert.equal(calc.deliveryFeeEstimate({ min_order_value: 2000, delivery_fee_below_mov: 0 }, 1500).canOrder, false);
  assert.deepEqual(calc.creditCostEstimate(150000, 30, 18), { cashInHand: 150000, yearlyValue: 27000, monthlyValue: 2250 });
  assert.deepEqual(calc.creditCostEstimate(0, 7), { cashInHand: 0, yearlyValue: 0, monthlyValue: 0 });
});

// ---------- 23 Dec 2026: monitoring, order safeguards, privacy tools ----------

test('toCsv: text that Excel would run as a formula is neutralised; real numbers are left alone', () => {
  const csv = toCsv([{ a: '=HYPERLINK("http://evil.test","Click")', b: '+SUM(1,2)', c: '@cmd', d: -5, e: '-12.5', f: '-not a number', g: 'plain' }],
    ['a', 'b', 'c', 'd', 'e', 'f', 'g'].map((k) => ({ key: k, label: k.toUpperCase() })));
  const [, row] = csv.split('\r\n');
  assert.equal(row, `"'=HYPERLINK(""http://evil.test"",""Click"")","'+SUM(1,2)",'@cmd,-5,-12.5,'-not a number,plain`);
});

const apiModule = await import('../web/js/core/api.js');
const bytesFile = (bytes, name, type) => new window.File([new Uint8Array(bytes)], name, { type });

test('uploads: a file is judged by its first bytes, not by its name or declared type', async () => {
  const { assertFileContent } = apiModule;
  await assertFileContent(bytesFile([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10, 0x4A, 0x46, 0x49, 0x46, 0, 1], 'a.jpg', 'image/jpeg'));
  await assertFileContent(bytesFile([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D], 'a.png', 'image/png'));
  await assertFileContent(bytesFile([0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4, 0x57, 0x45, 0x42, 0x50], 'a.webp', 'image/webp'));
  await assertFileContent(bytesFile([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34], 'a.pdf', 'application/pdf'));
  // A script renamed photo.jpg and sent as image/jpeg:
  await assert.rejects(() => assertFileContent(new window.File(['<script>alert(1)</script>'], 'photo.jpg', { type: 'image/jpeg' })), /contents are something else/);
  // A PNG sent as a PDF, an HTML page sent as a PDF, a type that is not allowed at all:
  await assert.rejects(() => assertFileContent(bytesFile([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], 'a.pdf', 'application/pdf')), /named as a PDF/);
  await assert.rejects(() => assertFileContent(new window.File(['<html>'], 'a.html', { type: 'text/html' })), /cannot be uploaded/);
  await assert.rejects(() => assertFileContent(bytesFile([0xFF], 'tiny.jpg', 'image/jpeg')), /contents are something else/);
});

test('placeOrder sends the submission key only when there is one; editOrder sends the version only when given', async () => {
  const fake = createFake({ rpc: { place_order: () => ({ id: 'o1' }), edit_order: () => ({}) } });
  useFake(fake);
  await apiModule.placeOrder([{ product_id: 'p1', quantity: 1 }], {});
  await apiModule.placeOrder([{ product_id: 'p1', quantity: 1 }], { idempotencyKey: 'key-12345678' });
  await apiModule.editOrder('o1', [], {});
  await apiModule.editOrder('o1', [], { expectedUpdatedAt: '2026-12-23T01:02:03.456789+00:00' });
  const [a, b, c, d] = fake.calls.map((x) => x.args);
  assert.equal('p_idempotency_key' in a, false);
  assert.equal(b.p_idempotency_key, 'key-12345678');
  assert.equal('p_expected_updated_at' in c, false);
  assert.equal(d.p_expected_updated_at, '2026-12-23T01:02:03.456789+00:00', 'the microseconds must survive: the database compares exactly');
  assert.match(apiModule.newSubmissionKey(), /^[0-9a-f-]{36}$/);
  useFake(createFake());
});

const { idleState, startIdleSignOut } = await import('../web/js/core/idle.js');

test('idle sign-out: active, then a warning in the last minute, then expired', () => {
  const min = 60_000;
  assert.equal(idleState(0, 10 * min, 30), 'active');
  assert.equal(idleState(0, 29 * min + 30_000, 30), 'warn');
  assert.equal(idleState(0, 30 * min, 30), 'expired');
});

test('idle sign-out: activity resets the clock, another tab keeps this one alive, and it fires once', () => {
  let clock = 1_000_000;
  const store = new Map();
  const storage = { getItem: (k) => store.get(k) ?? null, setItem: (k, v) => store.set(k, v) };
  const handlers = {};
  const win = { addEventListener: (t, h) => { handlers[t] = h; }, removeEventListener: () => {}, setInterval: () => 1, clearInterval: () => {}, document: { hidden: false, addEventListener: () => {}, removeEventListener: () => {} } };
  const events = [];
  const idle = startIdleSignOut({ minutes: 30, win, storage, now: () => clock, onWarn: () => events.push('warn'), onExpire: () => events.push('expired') });
  clock += 29.5 * 60_000; assert.equal(idle.check(), 'warn');
  handlers.keydown();                                           // someone pressed a key
  clock += 20 * 60_000; assert.equal(idle.check(), 'active');
  clock += 15 * 60_000;                                         // 35 minutes since the key press here…
  store.set('fs:last-activity', String(clock - 60_000));        // …but another admin tab was used a minute ago
  assert.equal(idle.check(), 'active');
  clock += 31 * 60_000; assert.equal(idle.check(), 'expired');
  assert.equal(idle.check(), 'stopped');
  assert.deepEqual(events, ['warn', 'expired']);
  // 0 minutes = switched off
  assert.equal(startIdleSignOut({ minutes: 0, win, storage, onExpire: () => events.push('never') }).check(), undefined);
});

const { deviceLabel, exportFile } = await import('../web/js/core/account-dialog.js');

test('deviceLabel turns a user-agent string into something a person recognises', () => {
  assert.equal(deviceLabel('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'), 'Chrome on Windows');
  assert.equal(deviceLabel('Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1'), 'Safari on iPhone');
  assert.equal(deviceLabel('Mozilla/5.0 (Linux; Android 14; SM-A546E) AppleWebKit/537.36 (KHTML, like Gecko) SamsungBrowser/26.0 Chrome/122.0.0.0 Mobile Safari/537.36'), 'Samsung Internet on Android');
  assert.equal(deviceLabel('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0'), 'Edge on Windows');
  assert.equal(deviceLabel('Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0'), 'Firefox on Linux');
  assert.equal(deviceLabel(''), 'Unknown device');
  assert.equal(deviceLabel(null), 'Unknown device');
});

test('exportFile names the download by date and writes readable JSON', () => {
  const file = exportFile({ account: { name: 'Ravi' } }, new Date('2026-12-23T10:00:00Z'));
  assert.equal(file.name, 'my-data-2026-12-23.json');
  assert.deepEqual(JSON.parse(file.text), { account: { name: 'Ravi' } });
  assert.match(file.text, /\n {2}"account"/);
});

const { sellerDetails, buyerGstin } = await import('../web/js/core/invoice-details.js');

test('invoice: the copy taken at delivery wins; a blank field falls back to today\'s setting; no copy means today\'s settings', () => {
  const live = { name: 'New Name Pvt Ltd', address: '2 New Road', phone: '040', email: 'n@x.in', gstin: '36NEW', fssai: '999', invoice_note: 'Thanks' };
  assert.deepEqual(sellerDetails({}, live), live);
  const delivered = { invoice_snapshot: { seller: { name: 'Old Name', address: '1 Old Road', phone: '', email: '', gstin: '36OLD', fssai: '', invoice_note: '' }, buyer: { gstin: '36BUYEROLD' } } };
  assert.deepEqual(sellerDetails(delivered, live), { name: 'Old Name', address: '1 Old Road', phone: '040', email: 'n@x.in', gstin: '36OLD', fssai: '999', invoice_note: 'Thanks' });
  assert.equal(buyerGstin(delivered, '36BUYERNEW'), '36BUYEROLD');
  assert.equal(buyerGstin({ invoice_snapshot: { buyer: { gstin: ' ' } } }, undefined, '', '36STAFFLOOKUP'), '36STAFFLOOKUP');
  assert.equal(buyerGstin({}, null, undefined), '');
});

const errorsModule = await import('../web/js/core/errors.js');

test('error reporter: sends each fault once, at most five a page, never extension noise, and no query string', () => {
  const fake = createFake({ rpc: { log_client_error: () => null } });
  useFake(fake);
  errorsModule.resetErrorReporting();
  assert.equal(errorsModule.report('error', 'x is not defined', 'https://site.test/js/pages/a.js:10:2'), true);
  assert.equal(errorsModule.report('error', 'x is not defined', 'https://site.test/js/pages/a.js:10:2'), false, 'the same fault is not sent twice');
  assert.equal(errorsModule.report('error', 'Script error.', null), false);
  assert.equal(errorsModule.report('error', 'boom', 'chrome-extension://abc/content.js:1:1'), false);
  assert.equal(errorsModule.report('error', '   ', null), false);
  for (let i = 0; i < 10; i += 1) errorsModule.report('rejection', `fault ${i}`, null);
  const sent = fake.calls.filter((c) => c.name === 'log_client_error');
  assert.equal(sent.length, 5);
  assert.deepEqual(Object.keys(sent[0].args).sort(), ['p_kind', 'p_message', 'p_page', 'p_source']);
  assert.equal(errorsModule.pageLabel({ pathname: '/admin/index.html', hash: '#orders?secret=1', search: '?token=abc' }), '/admin/index.html#orders');
  assert.ok(errorsModule.ignorable('ResizeObserver loop limit exceeded', null));
  useFake(createFake());
});

test('error reporter: listens for script errors, unhandled rejections and policy violations', () => {
  const fake = createFake({ rpc: { log_client_error: () => null } });
  useFake(fake);
  errorsModule.resetErrorReporting();
  const heard = {};
  const target = { addEventListener: (t, h) => { heard[t] = h; }, document: { addEventListener: (t, h) => { heard[t] = h; } } };
  errorsModule.startErrorReporting(target);
  errorsModule.startErrorReporting(target);                      // a second call must not double up
  heard.error({ message: 'boom', filename: 'https://site.test/js/a.js', lineno: 3, colno: 9 });
  heard.error({});                                               // an image that failed to load: not a fault in the app
  heard.unhandledrejection({ reason: new Error('could not save') });
  heard.securitypolicyviolation({ effectiveDirective: 'script-src-elem', blockedURI: 'https://evil.test/x.js', sourceFile: 'https://site.test/admin/index.html', lineNumber: 1 });
  const sent = fake.calls.filter((c) => c.name === 'log_client_error').map((c) => `${c.args.p_kind}: ${c.args.p_message}`);
  assert.deepEqual(sent, ['error: boom', 'rejection: could not save', 'csp: Blocked script-src-elem: https://evil.test/x.js']);
  useFake(createFake());
});

const authModule = await import('../web/js/core/auth.js');

test('sign-in: a locked address is told to wait and the password is never sent; attempts are recorded', async () => {
  let gate = { allowed: false, wait_seconds: 240 };
  const fake = createFake({ rpc: { login_gate: () => gate, record_login_attempt: () => null } });
  useFake(fake);
  await assert.rejects(() => authModule.signIn('ok@example.com', 'pw', 'admin'), /Try again in 4 minutes/);
  assert.equal(fake.state.session, null, 'no sign-in was attempted');
  gate = { allowed: true, wait_seconds: 0 };
  await assert.rejects(() => authModule.signIn(' bad@example.com ', 'pw', 'restaurant'), /Invalid login credentials/);
  await assert.rejects(() => authModule.signIn('unconfirmed@example.com', 'pw', 'restaurant'), /Email not confirmed/);
  await authModule.signIn('ok@example.com', 'pw', 'admin');
  const recorded = fake.calls.filter((c) => c.name === 'record_login_attempt').map((c) => `${c.args.p_email}/${c.args.p_succeeded}/${c.args.p_app}`);
  assert.deepEqual(recorded, ['bad@example.com/false/restaurant', 'ok@example.com/true/admin'], 'an unconfirmed email is not a wrong password');
  assert.equal(authModule.waitMessage(30), 'Too many wrong passwords. Try again in 1 minute, or use "Forgot password".');
  useFake(createFake());
});

test('sign-in: if the gate cannot be asked, sign-in still works', async () => {
  const fake = createFake();                                     // no login_gate, no record_login_attempt: an older database
  useFake(fake);
  const session = await authModule.signIn('ok@example.com', 'pw', 'admin');
  assert.equal(session.user.email, 'ok@example.com');
  assert.deepEqual(await authModule.loginGate('x@y.z'), { allowed: true, wait_seconds: 0 });
  useFake(createFake());
});

const { hourLabel } = await import('../web/js/pages/admin/security.js');
const { TABLE_LABELS } = await import('../web/js/pages/admin/audit.js');

test('hourLabel reads like a clock; every logged table has a plain name', () => {
  assert.deepEqual([0, 6, 12, 13, 23, 24].map(hourLabel), ['12 midnight', '6 am', '12 noon', '1 pm', '11 pm', '12 midnight (end of day)']);
  for (const name of ['order_items', 'team_roles', 'driver_cash', 'two_step', 'auth.users', 'sessions', 'alerts', 'privacy', 'payments', 'outlets']) {
    assert.ok(TABLE_LABELS[name], `no label for ${name}`);
  }
});

test('an older database (before migration 034) still takes and edits orders: the new argument is dropped and the call repeated', async () => {
  const seen = [];
  const older = (name) => async (fn, args) => {
    seen.push([fn, Object.keys(args).filter((k) => k === 'p_idempotency_key' || k === 'p_expected_updated_at')]);
    if ('p_idempotency_key' in args || 'p_expected_updated_at' in args) {
      return { data: null, error: { code: 'PGRST202', message: `Could not find the function public.${name}(...) in the schema cache` } };
    }
    return { data: { id: 'o1', order_number: 'ORD-1' }, error: null };
  };
  const fake = createFake();
  fake.client.rpc = older('place_order');
  useFake(fake);
  assert.equal((await apiModule.placeOrder([{ product_id: 'p1', quantity: 1 }], { idempotencyKey: 'key-12345678' })).order_number, 'ORD-1');
  fake.client.rpc = older('edit_order');
  assert.equal((await apiModule.editOrder('o1', [], { expectedUpdatedAt: '2026-12-23T01:02:03.456789+00:00' })).order_number, 'ORD-1');
  assert.deepEqual(seen, [['place_order', ['p_idempotency_key']], ['place_order', []], ['edit_order', ['p_expected_updated_at']], ['edit_order', []]]);
  // Any other refusal (credit limit, cut-off passed…) is NOT retried: it is a real answer.
  fake.client.rpc = async () => ({ data: null, error: { code: 'P0001', message: 'Credit limit reached' } });
  await assert.rejects(() => apiModule.placeOrder([], { idempotencyKey: 'key-12345678' }), /Credit limit reached/);
  useFake(createFake());
});

// ---------- Views & exports, alert emails, staging, the files backup (migrations 036-038) ----------
const accessLog = await import('../web/js/core/access-log.js');
const { describeAccess } = await import('../web/js/pages/admin/audit.js');
const { alertEmailNotes } = await import('../web/js/pages/admin/security.js');
const { environmentFor, BACKENDS } = await import('../web/js/core/config.js');
const { environmentBanner } = await import('../web/js/core/environment.js');
const { safePath } = await import('../scripts/storage-files.js');

test('an export is recorded under its file name without the dates, so the same report on two days is one subject', () => {
  const { exportSubject } = accessLog;
  assert.equal(exportSubject('customers.csv'), 'customers');
  assert.equal(exportSubject('sales-city-2026-12-01-to-2026-12-23.csv'), 'sales-city');
  assert.equal(exportSubject('pick-list-2026-12-23.csv'), 'pick-list');
  assert.equal(exportSubject('receivables-trend-8w.csv'), 'receivables-trend-8w');
  assert.equal(exportSubject('My Data (final).JSON'), 'my-data-final');
  assert.equal(exportSubject(''), 'file');
  assert.equal(exportSubject(null), 'file');
  assert.ok(exportSubject('x'.repeat(200) + '.csv').length <= 60);
  assert.match(exportSubject("'; drop table x;--.csv"), /^[a-z0-9][a-z0-9:_.-]*$/, 'always something log_access() accepts');
});

test('no admin screen is in both lists of the views record', () => {
  const personal = Object.keys(accessLog.PERSONAL_SCREENS);
  assert.deepEqual(personal.filter((route) => accessLog.OTHER_SCREENS.includes(route)), []);
  for (const name of Object.values(accessLog.PERSONAL_SCREENS)) assert.match(name, /^[a-z0-9][a-z0-9:_.-]*$/);
});

test('a line of the views record reads as a sentence', () => {
  assert.equal(describeAccess({ kind: 'view', subject: 'customers', subject_id: null }), 'Opened the Customers screen');
  assert.equal(describeAccess({ kind: 'view', subject: 'order', subject_id: 'ORD-1042' }), 'Opened order ORD-1042');
  assert.equal(describeAccess({ kind: 'view', subject: 'file:delivery-pod', subject_id: 'o1/pod.jpg' }), 'Opened a delivery photo');
  assert.equal(describeAccess({ kind: 'export', subject: 'customers', row_count: 132 }), 'Exported customers (132 rows)');
  assert.equal(describeAccess({ kind: 'export', subject: 'orders', row_count: 1 }), 'Exported orders (1 row)');
  assert.equal(describeAccess({ kind: 'export', subject: 'my-data', row_count: null }), 'Exported my-data');
  assert.equal(describeAccess({ kind: 'print', subject: 'pick-list', subject_id: null }), 'Printed Pick list');
  assert.equal(describeAccess({ kind: 'view', subject: 'something-new', subject_id: null }), 'Opened the something-new screen');
});

test('the alert-email card says the worst thing first, and says how to fix it', () => {
  const base = { enabled: true, level: 'high', scheduler_ready: true, recipients: ['Asha'], waiting: 0, last: null, jobs: [] };
  assert.match(alertEmailNotes(base)[0].text, /No alert email has been sent yet/);
  const skipped = alertEmailNotes({ ...base, last: { status: 'skipped', error: 'EMAIL_PROVIDER is not set (none): message skipped' } });
  assert.equal(skipped[0].tone, 'warn');
  assert.match(skipped[0].text, /no email service is connected yet \(EMAIL_PROVIDER is not set/);
  assert.match(skipped[0].text, /docs\/deployment\.md/);
  assert.match(alertEmailNotes({ ...base, last: { status: 'failed', error: '401 Invalid API key' } })[0].text, /refused the last alert email: 401 Invalid API key/);
  const notReady = alertEmailNotes({ ...base, scheduler_ready: false, waiting: 2 });
  assert.match(notReady[0].text, /automatic sender is not set up/);
  assert.match(notReady[1].text, /2 alert emails are waiting/);
  const jobs = alertEmailNotes({ ...base, jobs: [{ job: 'tidy_files', status: 500, error: 'delivery-pod: boom' }, { job: 'alerts', status: 200, error: null }, { job: 'send', status: null }] });
  assert.equal(jobs.filter((n) => n.tone === 'warn').length, 1, 'a job that answered 200, or has not answered yet, is not a problem');
  assert.match(jobs[0].text, /Removing old photos and documents failed on its last run: delivery-pod: boom/);
  const sent = alertEmailNotes({ ...base, last: { status: 'sent', provider: 'brevo', at: '2026-12-23T06:00:00Z' } });
  assert.equal(sent.length, 1);
  assert.equal(sent[0].tone, 'ok');
  assert.match(sent[0].text, /sent .* through brevo/);
});

test('the backend is chosen by the address: only an address that starts with "staging." or "staging-" is staging', () => {
  assert.equal(environmentFor('www.freshsupply.dpdns.org'), 'production');
  assert.equal(environmentFor('fresh-supply.pages.dev'), 'production');
  assert.equal(environmentFor('localhost'), 'production');
  assert.equal(environmentFor(undefined), 'production');
  assert.equal(environmentFor('staging.fresh-supply.pages.dev'), 'staging');
  assert.equal(environmentFor('STAGING.freshsupply.dpdns.org'), 'staging');
  assert.equal(environmentFor('staging-2.fresh-supply.pages.dev'), 'staging');
  assert.equal(environmentFor('staging.localhost'), 'staging');
  assert.equal(environmentFor('stagingfood.example'), 'production', 'a name that merely begins with the letters is not staging');
  assert.equal(environmentFor('not-staging.example'), 'production');
  assert.match(BACKENDS.production.supabaseUrl, /^https:\/\/[a-z0-9]+\.supabase\.co$/);
  assert.notEqual(BACKENDS.staging.supabaseUrl, BACKENDS.production.supabaseUrl, 'staging must never be the production project');
  assert.equal(Boolean(BACKENDS.staging.supabaseUrl), Boolean(BACKENDS.staging.supabaseKey), 'fill in both staging values or neither');
});

test('a staging copy wears a strip across the top; production wears nothing', () => {
  assert.equal(environmentBanner('production'), null);
  const bar = environmentBanner('staging');
  assert.equal(bar.id, 'env-banner');
  assert.match(bar.textContent, /^STAGING COPY — test data only/);
});

test('the files backup refuses a file name that could write outside its folder', () => {
  for (const good of ['a.jpg', 'orders/123/pod.jpg', 'r-1/fssai.pdf', 'name with spaces.png']) assert.equal(safePath(good), true, good);
  for (const bad of ['../x', 'a/../../etc/passwd', '/etc/passwd', 'a//b', '', 'a/./b', 'a\\..\\b', null]) assert.equal(safePath(bad), false, String(bad));
});

// ---------- Migrations 039-042: code look-ups and calls, the delete tool, addresses and tripwires, the daily summary ----------

const toolsModule = await import('../web/js/pages/admin/security-tools.js');
const auditModule = await import('../web/js/pages/admin/audit.js');
const pageModule = await import('../web/js/pages/page.js');
const robotsModule = await import('../scripts/update-ai-robots.js');
const { RETENTION_KINDS } = await import('../web/js/core/config.js');

test('the script Cloudflare adds to a free domain is blocked on purpose, so it is not reported as a fault; anything else blocked still is', () => {
  assert.equal(errorsModule.expectedBlock('https://static.cloudflareinsights.com/beacon.min.js'), true);
  assert.equal(errorsModule.expectedBlock('https://static.cloudflareinsights.com.evil.test/beacon.min.js'), false, 'a look-alike host is not excused');
  assert.equal(errorsModule.expectedBlock('https://evil.test/x.js'), false);
  assert.equal(errorsModule.expectedBlock('inline'), false);
  assert.equal(errorsModule.expectedBlock(undefined), false);
  const fake = createFake({ rpc: { log_client_error: () => null } });
  useFake(fake);
  errorsModule.resetErrorReporting();
  const heard = {};
  errorsModule.startErrorReporting({ addEventListener: () => {}, document: { addEventListener: (t, h) => { heard[t] = h; } } });
  heard.securitypolicyviolation({ effectiveDirective: 'script-src-elem', blockedURI: 'https://static.cloudflareinsights.com/beacon.min.js/vcd15cbe7772f49c399c6a5babf22c1241717689176015' });
  heard.securitypolicyviolation({ effectiveDirective: 'script-src-elem', blockedURI: 'inline' });
  assert.deepEqual(fake.calls.filter((c) => c.name === 'log_client_error').map((c) => c.args.p_message), ['Blocked script-src-elem: inline']);
  useFake(createFake());
});

test('every page tells the database its address once per tab, without waiting and without ever failing', async () => {
  const fake = createFake({ rpc: { note_site_address: () => null } });
  useFake(fake);
  sessionStorage.removeItem('fs-address-noted');
  apiModule.noteSiteAddress();
  apiModule.noteSiteAddress();                                          // the next page in the same tab
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(fake.calls.filter((c) => c.name === 'note_site_address').length, 1);
  assert.deepEqual(fake.calls.find((c) => c.name === 'note_site_address').args, undefined, 'nothing is sent: the database reads the address the browser itself reports');
  sessionStorage.removeItem('fs-address-noted');
  useFake(createFake());                                                // an older database without the function
  assert.doesNotThrow(() => apiModule.noteSiteAddress());
  await new Promise((r) => setTimeout(r, 5));
  sessionStorage.removeItem('fs-address-noted');
});

test('when the database refuses, its own explanation reaches the person; PostgreSQL\'s wording about tables and policies does not', async () => {
  let refusal = { code: '42501', message: 'Deleting old records needs two-step login. Set it up under Settings, sign in again and enter the 6-digit code from your authenticator app.' };
  useFake(createFake({ rpc: { retention_delete: () => { throw { pgError: refusal }; } } }));
  await assert.rejects(() => apiModule.retentionDelete('tickets', '2026-01-01', 3), /needs two-step login.*6-digit code/);
  refusal = { code: '42501', message: 'permission denied for table service_credentials' };
  await assert.rejects(() => apiModule.retentionDelete('tickets', '2026-01-01', 3), /^Error: You do not have permission to do that\.$/);
  refusal = { code: '42501', message: 'new row violates row-level security policy for table "orders"' };
  await assert.rejects(() => apiModule.retentionDelete('tickets', '2026-01-01', 3), /^Error: You do not have permission to do that\.$/);
  refusal = { code: '42501', message: '' };
  await assert.rejects(() => apiModule.retentionDelete('tickets', '2026-01-01', 3), /^Error: You do not have permission to do that\.$/);
  useFake(createFake());
});

test('your addresses: whole links are tidied into names, nonsense is refused, and "*." covers sub-addresses only', () => {
  assert.deepEqual(toolsModule.parseHosts(' https://WWW.Example.com/path?q=1 \n*.example.com, localhost:8080\nwww.example.com'), { hosts: ['www.example.com', '*.example.com', 'localhost'] });
  assert.match(toolsModule.parseHosts('  \n ').error, /at least one/);
  assert.match(toolsModule.parseHosts('exa mple .com*').error, /is not an address/);
  assert.match(toolsModule.parseHosts('-bad.example.com').error, /is not an address/);
  assert.match(toolsModule.parseHosts(Array.from({ length: 21 }, (_, i) => `h${i}.example.com`).join('\n')).error, /Twenty/);
  const ours = ['www.freshsupply.dpdns.org', '*.fresh-supply.pages.dev', 'localhost'];
  assert.equal(toolsModule.hostIsOurs('WWW.freshsupply.dpdns.org', ours), true);
  assert.equal(toolsModule.hostIsOurs('abc123.fresh-supply.pages.dev', ours), true);
  assert.equal(toolsModule.hostIsOurs('fresh-supply.pages.dev', ours), false, '"*.x" does not cover x itself; it is listed separately');
  assert.equal(toolsModule.hostIsOurs('fresh-supply.pages.dev.evil.example', ours), false);
  assert.equal(toolsModule.hostIsOurs('evilfresh-supply.pages.dev', ours), false);
  assert.equal(toolsModule.hostIsOurs('freshsupply.dpdns.org.evil.example', ours), false);
});

test('the delete tool: the latest date allowed follows India\'s calendar, and a count is said in a sentence', () => {
  // 23 Dec 2026, 20:00 UTC is already 24 Dec in India.
  const now = new Date('2026-12-23T20:00:00Z');
  // Nothing younger than a year, whatever the kind (the privacy rules' floor for records and logs; ADR 0039).
  for (const kind of ['tickets', 'messages', 'documents', 'logs']) {
    assert.equal(RETENTION_KINDS[kind].minDays, 365, kind);
    assert.equal(toolsModule.latestAllowed(kind, now), '2025-12-24', kind);
  }
  assert.equal(toolsModule.latestAllowed('logs', new Date('2026-12-23T18:00:00Z')), '2025-12-23', 'before midnight in India it is still the 23rd');
  assert.deepEqual(Object.keys(RETENTION_KINDS), ['tickets', 'messages', 'documents', 'logs']);
  assert.match(toolsModule.retentionSentence('tickets', { before: '2026-09-25', records: 3, ticket_messages: 12 }), /^3 closed support tickets, with 12 messages, quiet since before 25 Sept? 2026\.$/);
  assert.match(toolsModule.retentionSentence('tickets', { before: '2026-09-25', records: 1, ticket_messages: 1 }), /^1 closed support ticket, with 1 message,/);
  assert.match(toolsModule.retentionSentence('tickets', { before: '2026-09-25', records: 0 }), /^Nothing to delete/);
  assert.match(toolsModule.retentionSentence('messages', { before: '2026-09-25', records: 40 }), /^40 messages sent, failed or skipped before 25 Sept? 2026\.$/);
  assert.match(toolsModule.retentionSentence('documents', { before: '2026-06-27', records: 2, customers: 1 }), /^2 document files of 1 customer who has not ordered since 27 Jun 2026\.$/);
  assert.match(toolsModule.retentionSentence('documents', { before: '2026-06-27', records: 3, customers: 2 }), /of 2 customers who have not ordered/);
  assert.match(toolsModule.retentionSentence('logs', { before: '2025-12-24', records: 120, sign_ins: 80, app_errors: 10, views_and_exports: 30 }), /^120 log lines from before 24 Dec 2025: 80 sign-ins, 10 app error reports and 30 views and exports\.$/);
  assert.equal(toolsModule.retentionRunLine({ changes: { kind: 'tickets', before: '2026-06-27', count: 3 } }), '3 × closed support tickets, from before 27 Jun 2026');
  assert.equal(toolsModule.retentionRunLine({ changes: {} }), '? × records, from before ?');
});

test('the record of views names a code look-up and a driver\'s call for what they are; the change log names a deletion and a tripwire', () => {
  assert.equal(auditModule.describeAccess({ kind: 'view', subject: 'delivery-code', subject_id: 'ORD-1042' }), 'Looked up the delivery code of ORD-1042');
  assert.equal(auditModule.describeAccess({ kind: 'view', subject: 'contact-call', subject_id: 'ORD-1042' }), 'Opened the customer\'s number to call, for ORD-1042');
  assert.equal(auditModule.describeAccess({ kind: 'view', subject: 'contact-whatsapp', subject_id: 'ORD-1042' }), 'Opened the customer\'s number for WhatsApp, for ORD-1042');
  assert.deepEqual(auditModule.describeChanges({ table_name: 'retention', action: 'delete', changes: { event: 'purged', kind: 'messages', before: '2026-09-25', count: 40 } }),
    [{ key: 'deleted 40 × sent messages, from before 2026-09-25', old: null, new: null }]);
  assert.deepEqual(auditModule.describeChanges({ table_name: 'service_credentials', action: 'delete', changes: { name: 'Backup key' } }), [{ key: 'removed: Backup key', old: null, new: null }]);
  assert.deepEqual(auditModule.describeChanges({ table_name: 'service_credentials', action: 'insert', changes: { name: 'Backup key' } }), [{ key: 'stored: Backup key', old: null, new: null }]);
  assert.equal(auditModule.TABLE_LABELS.retention, 'Old records deleted');
  assert.equal(auditModule.TABLE_LABELS.service_credentials, 'Tripwires');
});

test('the footer\'s rights line uses the company\'s own name and never invents one', () => {
  assert.equal(pageModule.rightsLine('Fresh Supply Pvt Ltd', 2027), '© 2027 Fresh Supply Pvt Ltd. All rights reserved.');
  assert.equal(pageModule.rightsLine('  ', 2026), '© 2026 Fresh Supply. All rights reserved.');
  assert.equal(pageModule.rightsLine(undefined, 2026), '© 2026 Fresh Supply. All rights reserved.');
});

test('the daily summary shows on the alert-email card: when it last went, or when the first one will', () => {
  const base = { enabled: true, level: 'high', scheduler_ready: true, recipients: ['Asha'], waiting: 0, last: { status: 'sent', provider: 'brevo', at: '2026-12-24T02:30:00Z' }, jobs: [] };
  assert.equal(alertEmailNotes({ ...base, summary_enabled: false }).length, 1);
  assert.match(alertEmailNotes({ ...base, summary_enabled: true, summary_hour: 8, summary_last: null }).at(-1).text, /The first daily summary goes out at the next 8 am\./);
  assert.match(alertEmailNotes({ ...base, summary_enabled: true, summary_hour: 8, summary_last: '2026-12-24T02:30:00Z' }).at(-1).text, /The last daily summary was queued /);
});

test('the AI-crawler list: names are read from the open list, two are left out on purpose, and the block cannot vanish silently', () => {
  const upstream = 'User-agent: GPTBot\nUser-agent: Applebot\nuser-agent:  ClaudeBot \nUser-agent: facebookexternalhit\nUser-agent: GPTBot\nUser-agent: *\nDisallow: /\n';
  assert.deepEqual(robotsModule.crawlerNames(upstream), ['GPTBot', 'Applebot', 'ClaudeBot', 'facebookexternalhit']);
  const block = robotsModule.buildBlock(robotsModule.crawlerNames(upstream), '2026-12-24');
  assert.equal(block, '# BEGIN AI CRAWLERS (2 names, list of 2026-12-24)\nUser-agent: GPTBot\nUser-agent: ClaudeBot\nDisallow: /\n# END AI CRAWLERS');
  const file = '# top\n# BEGIN AI CRAWLERS (old)\nUser-agent: OldBot\nDisallow: /\n# END AI CRAWLERS\n\nUser-agent: *\nAllow: /\n';
  assert.equal(robotsModule.replaceBlock(file, block), `# top\n${block}\n\nUser-agent: *\nAllow: /\n`);
  assert.throws(() => robotsModule.replaceBlock('User-agent: *\nAllow: /\n', block), /lost its/);
  assert.deepEqual([...robotsModule.KEEP_OUT], ['Applebot', 'facebookexternalhit']);
});
