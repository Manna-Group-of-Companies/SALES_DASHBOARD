/**
 * Product Sales, held to `shared/fixtures/product_sales.json` — the same cases
 * the GM's phone reads (app/test/product_sales_test.dart).
 */
import { describe, expect, it } from 'vitest';
import fixture from '../../../../shared/fixtures/product_sales.json';
import type { SoldLine } from '@/api/productSales';
import { bestAndSlowest, byDay, byProduct, mostExpensiveSale, priceOf, productDetail, type Measure } from './productSales';
import { SCOPES, priceText, type Currency } from './shared';

type Raw = Record<string, string | number | undefined>;
const toLine = (r: Raw): SoldLine => ({
  order: String(r.order),
  date: String(r.date),
  company: String(r.company),
  rep: String(r.rep ?? ''),
  itemCode: String(r.item_code),
  itemName: String(r.item_name ?? r.item_code),
  amount: Number(r.amount ?? 0),
  kg: Number(r.kg ?? 0),
  rolls: Number(r.rolls ?? 0),
  qty: Number(r.qty ?? 0),
  uom: String(r.uom ?? ''),
  rate: Number(r.rate ?? 0),
  ratePerKg: Number(r.rate_per_kg ?? 0),
});
const LINES = (fixture.lines as Raw[]).map(toLine);
const inScope = (key: string) => {
  const s = SCOPES.find((x) => x.key === key)!;
  return LINES.filter((l) => s.companies.includes(l.company));
};

describe('the units the report offers (product_sales.json)', () => {
  it('India and the UAE are separate scopes, each in its own currency', () => {
    expect(SCOPES).toEqual(fixture.scopes);
  });
});

describe('products, best first (product_sales.json)', () => {
  for (const c of fixture.by_product) {
    it(c.why, () => {
      const p = byProduct(inScope(c.scope), c.measure as Measure);
      expect(p.map((x) => x.itemCode)).toEqual(c.expect_codes);
      const want = (c as { expect_row?: Raw }).expect_row;
      if (want) {
        expect(p.find((x) => x.itemCode === want.item_code)).toMatchObject({
          amount: want.amount,
          kg: want.kg,
          orders: want.orders,
          reps: want.reps,
        });
      }
    });
  }
});

describe('days (product_sales.json)', () => {
  const d = fixture.by_day;
  it(d.why, () => {
    const days = byDay(inScope(d.scope), d.from, d.to);
    expect(days.map((x) => x.date)).toEqual(d.expect_dates);
    expect(days.map((x) => x.amount)).toEqual(d.expect_amounts);
    expect(days.map((x) => x.orders)).toEqual(d.expect_orders);
    const r = bestAndSlowest(days, 'amount')!;
    expect(r.best.date).toBe(d.expect_best);
    expect(r.slowest.date).toBe(d.expect_slowest);
  });
});

describe('prices (product_sales.json)', () => {
  const P = (fixture.prices.lines as Raw[]).map(toLine);
  const d = fixture.prices.detail;
  it(d.why, () => {
    const got = productDetail(P, d.item_code);
    expect(got.per).toBe(d.expect_per);
    expect(got.highest?.order).toBe(d.expect_highest_order);
    expect(got.lowest?.order).toBe(d.expect_lowest_order);
    expect(got.average).toBeCloseTo(d.expect_average);
    expect(got.reps.map((r) => [r.rep, r.orders, r.topPrice])).toEqual(d.expect_reps);
  });
  const u = fixture.prices.per_unit;
  it(u.why, () => {
    expect(priceOf(P.find((l) => l.order === u.order)!)).toEqual({ value: u.expect_value, per: u.expect_per });
  });
  it(fixture.prices.dearest.why, () => {
    expect(mostExpensiveSale(P)?.order).toBe(fixture.prices.dearest.expect_order);
  });
});

describe('a price as the report shows it (product_sales.json -> price_text, as the phone reads it)', () => {
  for (const c of fixture.price_text) {
    it(c.why, () => {
      expect(priceText(c.value, c.per, c.currency as Currency)).toBe(c.expect);
    });
  }
});
