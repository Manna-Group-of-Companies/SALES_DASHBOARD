// Today's stock beside the GM's Product Sales report, in the dashboard's words
// (client/src/features/products/shared.tsx, stockState and the products
// list), read from the phone's own stock figures (MinStock).

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/product_stock.dart';
import 'package:manna_field_sales/core/stock_from_kg.dart';
import 'package:manna_field_sales/models/min_stock.dart';

void main() {
  MinStock shelf(num rolls, {int belts = 0, bool weightsKnown = true}) =>
      MinStock.fromJson({
        'item_code': 'I-11672',
        'available_qty': rolls,
        'available_loose_belts': belts,
        'belts_per_roll': 10,
        'weights_known': weightsKnown,
      });

  group("one product's stock", () {
    test('while the stock is still being read it says only that', () {
      final s = productStockState(shelf(3), loaded: false);
      expect(s.kind, StockStateKind.reading);
      expect([s.label, s.detail], ['…', 'Reading stock']);
    });

    test("an item SAP's stock list has no row for has no stock record", () {
      final s = productStockState(null, loaded: true);
      expect(s.kind, StockStateKind.noRecord);
      expect([s.label, s.detail],
          ['No stock record', 'Not in the SAP stock list']);
    });

    // Decided 24 Sep 2026 (shared/DIVERGENCES.md): the phone never shows
    // kilograms for an item missing belts-per-roll or weight-per-roll.
    test('an item missing a roll weight is not set up, and shows no figure', () {
      final s = productStockState(shelf(756, weightsKnown: false), loaded: true);
      expect(s.kind, StockStateKind.notSetUp);
      expect([s.label, s.detail],
          ['Stock not set up', 'Roll weights not filled in for this item']);
      expect(RegExp(r'\d').hasMatch('${s.label} ${s.detail}'), isFalse);
    });

    test('nothing left to promise is sold out', () {
      final s = productStockState(shelf(0), loaded: true);
      expect(s.kind, StockStateKind.soldOut);
      expect([s.label, s.detail], ['Sold out', 'Nothing left to promise']);
    });

    test('loose belts with no whole roll are still in stock', () {
      final s = productStockState(shelf(0, belts: 7), loaded: true);
      expect(s.kind, StockStateKind.inStock);
      expect([s.label, s.detail], ['In stock', '7 belts available']);
    });

    test('stock reads as rolls and belts, worded as the dashboard words it', () {
      String detail(num rolls, [int belts = 0]) =>
          productStockState(shelf(rolls, belts: belts), loaded: true).detail;
      expect(detail(3, 5), '3 rolls + 5 belts available');
      expect(detail(1), '1 roll available');
      expect(detail(2, 1), '2 rolls + 1 belt available');
      expect(detail(12), '12 rolls available');
    });

    // Not SAP's figure: the stock sync writes a negative one as 0
    // (sap-b1if/erpnext/manna_sap_stock.py). Converted on the phone, -23 belts
    // are -2 rolls and 7 loose belts (Dart's ~/ and %), and clamping each
    // would have offered the 7. Under one roll short it still reads as stock:
    // -3 belts are 0 rolls and 7, which only stock_from_kg.dart can tell apart.
    test("a negative roll count is sold out, not the belts Dart's remainder leaves beside it",
        () {
      final c = stockFromKg(kg: -147.2, weightPerRoll: 64, beltsPerRoll: 10);
      final s = MinStock.fromJson({
        'item_code': 'I-11672',
        'available_qty': c.rolls,
        'available_loose_belts': c.looseBelts,
        'belts_per_roll': 10,
        'weights_known': c.known,
      });
      expect(productStockState(s, loaded: true).kind, StockStateKind.soldOut);
    });
  });

  group('the stock the report holds', () {
    final today = StockToday.read({
      'I-1': const MinStock(itemCode: 'I-1', availableQty: 0),
      'I-2': const MinStock(itemCode: 'I-2', availableQty: 4),
      'I-3': const MinStock(
          itemCode: 'I-3', availableQty: 0, weightsKnown: false),
      'I-4': const MinStock(itemCode: 'I-4', availableQty: 0),
    });
    const codes = ['I-1', 'I-2', 'I-3', 'I-4', 'I-5'];

    test('sold out counts only items with weights and nothing left', () {
      // I-3 is not set up and I-5 has no stock record: neither is sold out.
      expect(today.soldOut(codes), 2);
    });

    test('nothing is counted sold out before the stock has been read', () {
      expect(StockToday.reading.soldOut(codes), 0);
      expect(StockToday.reading.of('I-1')?.label, '…');
    });

    test('a failed stock read leaves every product without a stock state', () {
      expect(StockToday.unreadable.of('I-1'), isNull);
      expect(StockToday.unreadable.soldOut(codes), 0);
    });

    // StockService reads a list Frappe refused as no rows; on 18 Sep 2026 the
    // dashboard turned the same into "nothing available" over 384 items.
    test('a stock read that came back empty is a failed read, not an empty shelf',
        () {
      final empty = StockToday.read(const {});
      expect(empty.failed, isTrue);
      expect(empty.of('I-1'), isNull);
    });
  });

  group('the products list', () {
    test('its line counts the products sold and how many are sold out today',
        () {
      expect(productsSoldLine(12, 'Dec 2026', 2),
          '12 products sold in Dec 2026; 2 of them sold out today.');
      expect(productsSoldLine(1, 'Nov 2026', 1),
          '1 product sold in Nov 2026; 1 of them sold out today.');
    });

    test('with nothing sold out it says nothing about stock', () {
      expect(productsSoldLine(12, 'Dec 2026', 0), '12 products sold in Dec 2026.');
      expect(productsSoldLine(0, 'Dec 2026', 0), '0 products sold in Dec 2026.');
    });

    List<String> found(String q, List<(String, String)> products) => [
          for (final p in soldProductsFound(q, products,
              name: (p) => p.$1, code: (p) => p.$2))
            p.$2
        ];
    const pearl = ('Tread Rubber Precured Black Pearl 156', 'I-11672');
    const plat = ('Tread Rubber Precured Platinum 156', 'I-11673');

    test('the search finds a product by its name or its code, ignoring case', () {
      expect(found('black PEARL', [pearl, plat]), ['I-11672']);
      expect(found('i-1167', [pearl, plat]), ['I-11672', 'I-11673']);
      expect(found('  156  ', [pearl, plat]), ['I-11672', 'I-11673']);
      expect(found('silver', [pearl, plat]), isEmpty);
    });

    test('an empty search finds every product', () {
      expect(found('', [pearl, plat]), ['I-11672', 'I-11673']);
      expect(found('   ', [pearl, plat]), ['I-11672', 'I-11673']);
    });

    // 12 Dec 2026: this list matched the search as typed, so the short forms
    // and a misspelt grade found nothing here while the order screen found
    // them.
    test("the search is the order screen's: short forms and spelling mistakes",
        () {
      expect(found('bp', [pearl, plat]), ['I-11672']);
      expect(found('platnum', [pearl, plat]), ['I-11673']);
    });

    test('a code Frappe read back as the string null is not searched as one',
        () {
      expect(found('null', [('Tread', 'null')]), isEmpty);
      expect(found('null', [('Tread', '')]), isEmpty);
    });
  });
}
