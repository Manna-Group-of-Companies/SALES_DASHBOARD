// Today's stock beside the GM's Product Sales report: whether Hi-Tech still
// has each product the month sold.
//
// The dashboard's stockState and useStock (client/src/features/products/
// shared.tsx), on the GM's phone from 3 Dec 2026: the same five states in the
// same words. The dashboard reads the stock as the GM may read it
// (domain/stockView.ts); the phone reads it as its own stock list does
// (StockService.load, MinStock), and takes sold out and the rolls-and-belts
// wording from that list too (core/stock_list_view.dart), so the phone holds
// one copy of the dashboard's hasStock and describeReading, not two. For the
// GM the dashboard and the phone read alike: rolls and belts, never
// kilograms, and an item missing either roll weight is "Stock not set up"
// (shared/DIVERGENCES.md, 24 Sep 2026).
//
// Best-effort, as on the dashboard: the report stands without it.

import 'package:manna_field_sales/core/stock_list_view.dart'
    show describeStock, hasStock;
import 'package:manna_field_sales/models/min_stock.dart';

/// Which of the dashboard's five answers the stock gives for a product.
enum StockStateKind { reading, noRecord, notSetUp, soldOut, inStock }

/// A product's stock as the report shows it: a label for its pill, and a
/// sentence for its own page.
class ProductStockState {
  final StockStateKind kind;
  final String label;
  final String detail;
  const ProductStockState(this.kind, this.label, this.detail);
}

/// Whether Hi-Tech still has an item today. [loaded] is false while the stock
/// is still being read; [s] is null when SAP's stock list has no row for it.
ProductStockState productStockState(MinStock? s, {required bool loaded}) {
  if (!loaded) {
    return const ProductStockState(
        StockStateKind.reading, '…', 'Reading stock');
  }
  if (s == null) {
    return const ProductStockState(StockStateKind.noRecord, 'No stock record',
        'Not in the SAP stock list');
  }
  if (!s.weightsKnown) {
    return const ProductStockState(StockStateKind.notSetUp,
        'Stock not set up', 'Roll weights not filled in for this item');
  }
  if (!hasStock(s)) {
    return const ProductStockState(
        StockStateKind.soldOut, 'Sold out', 'Nothing left to promise');
  }
  return ProductStockState(
      StockStateKind.inStock, 'In stock', '${describeStock(s)} available');
}

/// Today's stock as the report holds it: still being read, read, or not
/// readable.
class StockToday {
  final Map<String, MinStock> byCode;
  final bool loaded;

  /// The read failed. Every product's stock is then left off, as on the
  /// dashboard, rather than an error put over the report.
  final bool failed;

  const StockToday._(this.byCode, {required this.loaded, required this.failed});

  static const StockToday reading =
      StockToday._({}, loaded: false, failed: false);
  static const StockToday unreadable =
      StockToday._({}, loaded: true, failed: true);

  /// What a read brought back. No rows at all is a read that failed, where
  /// the dashboard would call every product "No stock record": StockService
  /// reads a refused list as no rows, which the dashboard's own read throws
  /// on, and its stock page said "nothing available" over 384 items when one
  /// was taken for an empty shelf on 18 Sep 2026.
  factory StockToday.read(Map<String, MinStock> byCode) => byCode.isEmpty
      ? unreadable
      : StockToday._(byCode, loaded: true, failed: false);

  /// One product's stock, or null when it is left off.
  ProductStockState? of(String itemCode) =>
      failed ? null : productStockState(byCode[itemCode], loaded: loaded);

  /// How many of [itemCodes] Hi-Tech has nothing left of today: none until
  /// the stock has been read, and none from a read that failed.
  int soldOut(Iterable<String> itemCodes) => itemCodes
      .where((c) => of(c)?.kind == StockStateKind.soldOut)
      .length;
}

/// The products list's opening line, as the dashboard's.
String productsSoldLine(int products, String month, int soldOut) =>
    '$products product${products == 1 ? '' : 's'} sold in $month'
    '${soldOut > 0 ? '; $soldOut of them sold out today' : ''}.';

/// Whether the products list's search finds a product: anywhere in its name
/// or code, ignoring case, as on the dashboard. Not the order screen's search
/// (core/product_search.dart), whose short forms the dashboard's list lacks.
bool soldProductMatches(String query, String itemName, String itemCode) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return true;
  return '${_text(itemName)} ${_text(itemCode)}'.toLowerCase().contains(needle);
}

/// Frappe reads an unset field back as null, '' or the string 'null'.
String _text(String s) => s.trim() == 'null' ? '' : s;
