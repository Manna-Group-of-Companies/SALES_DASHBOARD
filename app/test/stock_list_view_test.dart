// The stock list as the dashboard's Stock page runs it: what counts as stock,
// the tiles, the filters, the pickers, the search, the empty list and the
// manager's line about items without roll weights.
//
// Each rule is the page's (client/src/features/stock/SalesStockPage.tsx and
// client/src/domain/stockView.ts). The one the phone keeps of its own — no
// kilograms, and no item without roll weights, for anyone — is pinned in
// min_stock_test.dart and here only as "the manager gets a count".

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/stock_list_view.dart';
import 'package:manna_field_sales/models/min_stock.dart';
import 'package:manna_field_sales/models/product_category.dart';

const _vk = 'TREAD RUBBER PRECURED BLACK PEARL 130 VK 90';

MinStockDetail item(String code,
        {String? name = _vk,
        num rolls = 0,
        int belts = 0,
        bool weightsKnown = true}) =>
    MinStockDetail(
      stock: MinStock.fromJson({
        'item_code': code,
        'available_qty': rolls,
        'available_loose_belts': belts,
        'weights_known': weightsKnown,
      }),
      product: Product({
        'name': code,
        'item_name': name,
        'item_group': 'Precured',
        'stock_uom': 'Kg',
      }),
    );

List<String> codes(List<MinStockDetail> rows) =>
    rows.map((d) => d.stock.itemCode).toList();

List<MinStockDetail> narrow(List<MinStockDetail> visible,
        {StockFilter filter = StockFilter.sellable,
        String quality = '',
        String pattern = '',
        String query = ''}) =>
    filterStock(visible,
        filter: filter, quality: quality, pattern: pattern, query: query);

void main() {
  group('what counts as stock', () {
    test('whole rolls are stock', () {
      expect(hasStock(item('I-1', rolls: 3).stock), isTrue);
    });

    test('loose belts alone are stock', () {
      expect(hasStock(item('I-1', belts: 4).stock), isTrue);
    });

    test('nothing in either is out of stock', () {
      expect(hasStock(item('I-1').stock), isFalse);
    });

    test('an over-committed item is out of stock whatever its belt counter reads',
        () {
      // SAP's available-to-promise goes below zero when more is committed than
      // is on hand. The dashboard reads that as none; a positive belt
      // remainder beside a negative roll count must not make it promisable.
      expect(hasStock(item('I-1', rolls: -2, belts: 5).stock), isFalse);
    });

    test('an item without roll weights is never stock, whatever SAP holds', () {
      expect(
          hasStock(item('I-1', rolls: 756, belts: 3, weightsKnown: false).stock),
          isFalse);
    });
  });

  group('how availability reads', () {
    test('rolls and belts read as the dashboard writes them', () {
      expect(describeStock(item('I-1', rolls: 3, belts: 5).stock),
          '3 rolls + 5 belts');
      expect(describeStock(item('I-1', rolls: 1, belts: 1).stock),
          '1 roll + 1 belt');
      expect(describeStock(item('I-1', rolls: 2).stock), '2 rolls');
    });

    test('belts are only mentioned when there are some, rolls likewise', () {
      expect(describeStock(item('I-1', belts: 7).stock), '7 belts');
      expect(describeStock(item('I-1', rolls: 4).stock), isNot(contains('belt')));
    });

    test('an item with nothing to promise reads none', () {
      expect(describeStock(item('I-1').stock), 'none');
      expect(describeStock(item('I-1', rolls: -2, belts: 5).stock), 'none');
    });
  });

  group('the tiles', () {
    final visible = [
      item('I-1', rolls: 3, belts: 5),
      item('I-2', belts: 4),
      item('I-3', rolls: -2, belts: 5),
      item('I-4'),
      item('I-5', rolls: 10),
    ];

    test('available to promise adds whole rolls, never belts or a deficit', () {
      final c = countStock(visible);
      expect(c.rolls, 13);
      expect(availableRollsText(c.rolls), '13 rolls');
    });

    test('out of stock counts the items with nothing to promise', () {
      expect(countStock(visible).noneLeft, 2);
    });

    test("each filter's count is what choosing it would show", () {
      final c = countStock(visible);
      for (final f in StockFilter.values) {
        expect(c.of(f), narrow(visible, filter: f).length, reason: '$f');
      }
    });

    test('a roll total is grouped the Indian way', () {
      expect(groupedIndian(0), '0');
      expect(groupedIndian(999), '999');
      expect(groupedIndian(1234), '1,234');
      expect(groupedIndian(123456), '1,23,456');
      expect(groupedIndian(12345678), '1,23,45,678');
      expect(availableRollsText(1), '1 roll');
      expect(availableRollsText(123456), '1,23,456 rolls');
    });
  });

  group('the filters', () {
    final visible = [
      item('I-1', rolls: 3),
      item('I-2'),
      item('I-3', belts: 2),
    ];

    test('the filters are worded as the dashboard, with no by-weight filter',
        () {
      expect(StockFilter.values.map(stockFilterLabel),
          ['Available', 'Out of stock', 'All']);
    });

    test('the list opens on what can be promised', () {
      expect(codes(narrow(visible)), ['I-1', 'I-3']);
    });

    test('out of stock lists only what has nothing left', () {
      expect(codes(narrow(visible, filter: StockFilter.noneLeft)), ['I-2']);
    });

    test('all lists every item the phone shows', () {
      expect(codes(narrow(visible, filter: StockFilter.all)),
          ['I-1', 'I-2', 'I-3']);
    });

    test('rows are sorted by name, whatever order they arrived in', () {
      final rows = narrow([
        item('I-9', name: 'TREAD RUBBER PRECURED SILVER 130 VK 90', rolls: 1),
        item('I-8', name: 'tread rubber precured black pearl 130 VK 90', rolls: 1),
        item('I-7', name: 'BONDING GUM (DOMESTIC)', rolls: 1),
      ], filter: StockFilter.all);
      expect(codes(rows), ['I-7', 'I-8', 'I-9']);
    });
  });

  group('the search', () {
    final visible = [
      item('I-11672', rolls: 3),
      item('I-20001',
          name: 'TREAD RUBBER PRECURED SILVER 120 AJAX 69', rolls: 2),
    ];

    test('an item is found by its code as well as its name, ignoring case', () {
      expect(codes(narrow(visible, query: 'i-116')), ['I-11672']);
      expect(codes(narrow(visible, query: 'silver 120')), ['I-20001']);
    });

    // 12 Dec 2026: "silver ajax" found nothing, because what was typed was
    // matched as one piece. The search is now the order screen's.
    test('words are found wherever they are in the name, as on the order screen',
        () {
      expect(codes(narrow(visible, query: 'silver ajax')), ['I-20001']);
      expect(codes(narrow(visible, query: 'si 120')), ['I-20001']);
      expect(codes(narrow(visible, query: 'silvr ajax')), ['I-20001']);
    });

    test('spaces around what was typed are ignored', () {
      expect(codes(narrow(visible, query: '  ajax  ')), ['I-20001']);
    });

    test('an item with an unset name is listed, searched and parsed by its code',
        () {
      // Frappe reads an unset field back three ways.
      for (final unset in [null, '', 'null']) {
        final d = item('I-30003', name: unset, rolls: 1);
        expect(stockLabel(d), 'I-30003', reason: '$unset');
        expect(codes(narrow([d], query: 'i-300')), ['I-30003']);
        expect(stockCodeLine(d), 'I-30003');
      }
    });
  });

  group('quality and pattern', () {
    final visible = [
      item('I-1', rolls: 1),
      item('I-2', name: 'TREAD RUBBER PRECURED BLACK PEARL B 124 SR 67', rolls: 1),
      item('I-3', name: 'TREAD RUBBER PRECURED SILVER 120 AJAX 69', rolls: 1),
      item('I-4', name: 'BONDING GUM (DOMESTIC)', rolls: 1),
    ];

    test('the pickers offer what the names on the list parse to', () {
      expect(stockQualities(visible), ['BLACK PEARL', 'BLACK PEARL B', 'SILVER']);
      expect(stockPatterns(visible), ['AJAX', 'SR', 'VK']);
    });

    test('a quality narrows the list to names that parse to it exactly', () {
      expect(codes(narrow(visible, quality: 'BLACK PEARL')), ['I-1']);
    });

    test('a pattern narrows the list to names that parse to it', () {
      expect(codes(narrow(visible, pattern: 'AJAX')), ['I-3']);
    });

    test('a name that does not parse keeps its row while nothing is picked', () {
      expect(codes(narrow(visible)), contains('I-4'));
    });

    test('a choice the picker no longer offers stops narrowing the list', () {
      expect(stillOffered('SILVER', ['BLACK PEARL', 'SILVER']), 'SILVER');
      expect(stillOffered('BLACK PEARL B', ['BLACK PEARL', 'SILVER']), '');
      // One value left hides the picker, and with it the way to clear it.
      expect(stillOffered('BLACK PEARL', ['BLACK PEARL']), '');
    });
  });

  group('an empty list', () {
    String says(
            {StockFilter filter = StockFilter.sellable,
            String query = '',
            String quality = '',
            String pattern = ''}) =>
        emptyStockText(
            filter: filter, query: query, quality: quality, pattern: pattern);

    test('says "No stock available" only on the view the list opens on', () {
      expect(says(), 'No stock available');
    });

    test('says "No items" once anything has narrowed it', () {
      expect(says(query: 'vk'), 'No items');
      expect(says(quality: 'SILVER'), 'No items');
      expect(says(pattern: 'AJAX'), 'No items');
      expect(says(filter: StockFilter.noneLeft), 'No items');
      expect(says(filter: StockFilter.all), 'No items');
    });

    test('takes the search as typed, as the dashboard does', () {
      expect(says(query: '  '), 'No items');
    });
  });

  group("the manager's line", () {
    test('counts every item without roll weights, run out or not', () {
      expect(
          unweighedCount([
            item('I-1', rolls: 3),
            item('I-2', weightsKnown: false),
            item('I-3', rolls: 756, weightsKnown: false),
          ]),
          2);
    });

    test('gives a count and says reps cannot see them, never a weight', () {
      expect(
          unweighedNotice(12),
          '12 items are not on this list. Belts per roll and weight per roll '
          'are missing in SAP. Reps cannot see these items.');
      expect(unweighedNotice(1), startsWith('1 item is not on this list.'));
      expect(unweighedNotice(12), isNot(contains('kg')));
    });
  });

  group('a row', () {
    test('carries the code, then the quality, width and pattern', () {
      expect(stockCodeLine(item('I-11672')), 'I-11672 · BLACK PEARL · 130 · VK');
    });

    test('a name that does not parse leaves only the code', () {
      expect(stockCodeLine(item('I-4', name: 'BONDING GUM (DOMESTIC)')), 'I-4');
    });
  });

  group('last synced', () {
    final now = DateTime(2026, 12, 3, 12, 0);

    test("reads in words from the stock script's own timestamp", () {
      // The stock scripts send Python's str(): a space and microseconds.
      expect(syncedAgo('2026-12-03 11:47:30.747115', now), '12 minutes ago');
      expect(syncedAgo('2026-12-03 11:59:00', now), '1 minute ago');
      expect(syncedAgo('2026-12-03 11:59:30', now), 'just now');
      expect(syncedAgo('2026-12-03 09:00:00', now), '3 hours ago');
      expect(syncedAgo('2026-11-30 12:00:00', now), '3 days ago');
    });

    test('a sync time ahead of the clock reads just now, not a negative age',
        () {
      expect(syncedAgo('2026-12-03 12:05:00', now), 'just now');
    });

    test('an unset or unreadable sync time reads never', () {
      for (final raw in [null, '', 'null', 'yesterday']) {
        expect(syncedAgo(raw, now), 'never', reason: '$raw');
      }
    });
  });
}
