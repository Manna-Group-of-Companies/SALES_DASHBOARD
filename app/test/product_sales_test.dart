// The GM's Product Sales report, read from the shared fixture the dashboard's
// suite reads too (client/src/features/products/productSalesFixture.test.ts).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/product_sales.dart';

void main() {
  final fixture = json.decode(
          File('../shared/fixtures/product_sales.json').readAsStringSync())
      as Map<String, dynamic>;
  List<Map<String, dynamic>> rows(dynamic v) =>
      (v as List).cast<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
  final lines = rows(fixture['lines']).map(SoldLine.fromRow).toList();
  SalesScope scope(String key) => kSalesScopes.firstWhere((s) => s.key == key);
  SalesMeasure measure(String m) =>
      m == 'kg' ? SalesMeasure.kg : SalesMeasure.amount;

  test('India and the UAE are separate scopes, each in its own currency', () {
    expect([
      for (final s in kSalesScopes)
        {
          'key': s.key,
          'label': s.label,
          'companies': s.companies,
          'currency': s.currency,
        }
    ], fixture['scopes']);
  });

  group('products, best first', () {
    for (final c in rows(fixture['by_product'])) {
      test(c['why'] as String, () {
        final p = byProduct(linesInScope(lines, scope(c['scope'] as String)),
            measure(c['measure'] as String));
        expect(p.map((x) => x.itemCode).toList(), c['expect_codes']);
        final want = c['expect_row'] as Map?;
        if (want != null) {
          final got = p.firstWhere((x) => x.itemCode == want['item_code']);
          expect(got.amount, (want['amount'] as num).toDouble());
          expect(got.kg, (want['kg'] as num).toDouble());
          expect(got.orders, want['orders']);
          expect(got.reps, want['reps']);
        }
      });
    }
  });

  group('days', () {
    final d = fixture['by_day'] as Map<String, dynamic>;
    test(d['why'] as String, () {
      final days = byDay(linesInScope(lines, scope(d['scope'] as String)),
          d['from'] as String, d['to'] as String);
      expect(days.map((x) => x.date).toList(), d['expect_dates']);
      expect(
          days.map((x) => x.amount).toList(),
          (d['expect_amounts'] as List)
              .map((n) => (n as num).toDouble())
              .toList());
      expect(days.map((x) => x.orders).toList(), d['expect_orders']);
      final r = bestAndSlowest(days, SalesMeasure.amount)!;
      expect(r.best.date, d['expect_best']);
      expect(r.slowest.date, d['expect_slowest']);
    });
    test('a month with nothing sold has no best or slowest day', () {
      expect(
          bestAndSlowest(byDay(const [], '2026-11-01', '2026-11-02'),
              SalesMeasure.amount),
          isNull);
    });
    test('a range across the end of a month keeps every day', () {
      expect(byDay(const [], '2026-10-30', '2026-11-02').map((d) => d.date),
          ['2026-10-30', '2026-10-31', '2026-11-01', '2026-11-02']);
    });
  });

  group('prices', () {
    final p = fixture['prices'] as Map<String, dynamic>;
    final priced = rows(p['lines']).map(SoldLine.fromRow).toList();
    final d = p['detail'] as Map<String, dynamic>;
    test(d['why'] as String, () {
      final got = productDetail(priced, d['item_code'] as String);
      expect(got.per, d['expect_per']);
      expect(got.highest?.order, d['expect_highest_order']);
      expect(got.lowest?.order, d['expect_lowest_order']);
      expect(got.average,
          closeTo((d['expect_average'] as num).toDouble(), 1e-9));
      expect([
        for (final r in got.reps) [r.rep, r.orders, r.topPrice]
      ], [
        for (final r in d['expect_reps'] as List)
          [r[0], r[1], (r[2] as num).toDouble()]
      ]);
    });
    final u = p['per_unit'] as Map<String, dynamic>;
    test(u['why'] as String, () {
      final got = priceOf(priced.firstWhere((l) => l.order == u['order']));
      expect(got.value, (u['expect_value'] as num).toDouble());
      expect(got.per, u['expect_per']);
    });
    final x = p['dearest'] as Map<String, dynamic>;
    test(x['why'] as String, () {
      expect(mostExpensiveSale(priced)?.order, x['expect_order']);
    });
  });

  group('money on the report', () {
    test('rupees group the Indian way, dirhams in thousands', () {
      expect(salesMoney(1234567, 'INR'), 'INR 12,34,567');
      expect(salesMoney(1234567, 'AED'), 'AED 1,234,567');
      expect(salesMoney(999, 'INR'), 'INR 999');
    });
  });

  // Prices were rounded to whole rupees on the phone while the dashboard
  // showed paise (found in review, 2 Dec 2026): 207.62 read as 208, and a
  // highest of 245.40 beside a lowest of 244.60 both read 245.
  group('a price as the report shows it', () {
    for (final c in (fixture['price_text'] as List).cast<Map>()) {
      test(c['why'] as String, () {
        expect(
            salesPrice((c['value'] as num).toDouble(), c['per'] as String,
                c['currency'] as String),
            c['expect']);
      });
    }

    test("a product's average is rounded to paise before it is shown", () {
      expect(salesAveragePrice(302.5, 'kg', 'INR'), 'INR 302.50 /kg');
      expect(salesAveragePrice(245.004, 'kg', 'INR'), 'INR 245 /kg');
      expect(salesAveragePrice(245.126, 'kg', 'INR'), 'INR 245.13 /kg');
    });

    // A free or replacement line read "INR 0 /Nos" under Orders on the phone
    // where the dashboard's line table shows a dash (found in review, 2 Dec
    // 2026).
    test('a line sold at no price shows a dash, never a price of nothing', () {
      SoldLine line({double rate = 0, double perKg = 0, String uom = 'Nos'}) =>
          SoldLine(
              order: 'SO-1',
              date: '2026-12-02',
              company: 'Manna Treads',
              itemCode: 'P-1',
              itemName: 'Tread',
              uom: uom,
              rate: rate,
              ratePerKg: perKg);
      expect(salesLinePrice(line(), 'INR'), '—');
      expect(salesLinePrice(line(uom: ''), 'AED'), '—');
      expect(salesLinePrice(line(rate: double.nan), 'INR'), '—');
      expect(salesLinePrice(null, 'INR'), '—');
      expect(salesLinePrice(line(rate: 1200), 'INR'), 'INR 1,200 /Nos');
      expect(salesLinePrice(line(rate: 9000, perKg: 245.5), 'INR'),
          'INR 245.50 /kg');
    });
  });

  // A unit-priced line showed no quantity under Orders on the phone, where the
  // dashboard's Qty column reads "2 Nos" (found in review, 2 Dec 2026).
  test('a line with no weight shows its count and unit, as JavaScript prints numbers', () {
    expect(salesQty(2, 'Nos'), '2 Nos');
    expect(salesQty(2.5, 'Kg'), '2.5 Kg');
    expect(salesQty(6, ''), '6');
    expect(salesQty(1234, 'Nos'), '1234 Nos');
  });

  // The Slowest day tile was a bare dash on the 1st of every month, where the
  // dashboard says why (found in review, 2 Dec 2026).
  group('the slowest day when there is none to name', () {
    SoldLine sale(String order, String date, {double amount = 100, double kg = 0}) =>
        SoldLine(
            order: order,
            date: date,
            company: 'Manna Treads',
            itemCode: 'P-1',
            itemName: 'Tread',
            amount: amount,
            kg: kg);

    test('orders on one day only say so', () {
      final days = byDay([sale('A', '2026-12-01'), sale('B', '2026-12-01')],
          '2026-12-01', '2026-12-02');
      final p = bestAndSlowest(days, SalesMeasure.amount)!;
      expect(p.best.date, p.slowest.date);
      expect(slowestDayNote(days), 'Orders on one day only');
    });

    test('orders on two days with equal totals do not claim one day', () {
      final days = byDay([sale('A', '2026-12-01'), sale('B', '2026-12-02')],
          '2026-12-01', '2026-12-02');
      final p = bestAndSlowest(days, SalesMeasure.amount)!;
      expect(p.best.date, p.slowest.date);
      expect(slowestDayNote(days), '');
    });

    test('in kg, a second day of orders with no weight still counts as a day of orders', () {
      final days = byDay([sale('A', '2026-12-01', kg: 50), sale('B', '2026-12-02')],
          '2026-12-01', '2026-12-02');
      final p = bestAndSlowest(days, SalesMeasure.kg)!;
      expect(p.best.date, p.slowest.date);
      expect(slowestDayNote(days), '');
    });
  });
}
