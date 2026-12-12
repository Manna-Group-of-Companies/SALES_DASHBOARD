// The stock list's filters, counts and wording, as the dashboard's Stock page
// has them (client/src/features/stock/SalesStockPage.tsx, with
// domain/stockView.ts and domain/itemNaming.ts).
//
// Ported on 3 December 2026, when the user asked that whatever a manager can
// do on the website be doable on the phone. Every rule here is the page's;
// the screen only lays it out for a phone. Change one side, change the other.
//
// The page's "By weight only" filter and tile are not here, on purpose. An
// item with no roll weights is on nobody's phone, a manager's included
// (shared/DIVERGENCES.md, 24 September 2026), so the manager is told how many
// there are and never what they weigh.

import 'package:manna_field_sales/core/item_naming.dart';
import 'package:manna_field_sales/core/product_search.dart';
import 'package:manna_field_sales/models/min_stock.dart';

/// The list's filters. [sellable] is what the page opens on.
enum StockFilter { sellable, noneLeft, all }

/// A filter's label, worded as the page words it.
String stockFilterLabel(StockFilter f) => switch (f) {
      StockFilter.sellable => 'Available',
      StockFilter.noneLeft => 'Out of stock',
      StockFilter.all => 'All',
    };

/// Frappe reads an unset field back as null, '' or the string 'null'.
String _text(dynamic v) {
  final s = '${v ?? ''}'.trim();
  return s == 'null' ? '' : s;
}

double _whole(double v) => v.isFinite && v > 0 ? v : 0;

/// What a row is listed, searched and parsed under: the item name, or the
/// code where the name is unset.
String stockLabel(MinStockDetail d) {
  final name = _text(d.product.doc['item_name']);
  return name.isEmpty ? d.stock.itemCode : name;
}

/// Anything left to promise, in whole rolls or loose belts.
bool hasStock(MinStock s) {
  // Below zero is SAP having committed more than it holds, which the page
  // reads as none. The belt counter is not asked then: Dart's remainder of a
  // negative belt count is positive, so it can read 5 on an empty shelf.
  if (s.availableQty < 0) return false;
  return _whole(s.availableQty) > 0 || s.availableLooseBelts > 0;
}

/// "3 rolls + 5 belts", "7 belts", or "none". Belts are only mentioned when
/// there are some: on CTR the counter is always zero, and saying so on every
/// row is noise.
String describeStock(MinStock s) {
  if (!hasStock(s)) return 'none';
  final rolls = _whole(s.availableQty);
  final belts = s.availableLooseBelts;
  return [
    if (rolls > 0) '${trimQty(rolls)} roll${rolls == 1 ? '' : 's'}',
    if (belts > 0) '$belts belt${belts == 1 ? '' : 's'}',
  ].join(' + ');
}

/// The figures over the list.
class StockCounts {
  final int sellable;
  final int noneLeft;
  final int all;

  /// Whole rolls available to promise, all items together. Loose belts are
  /// not rolls and are not added in, as on the page.
  final double rolls;

  const StockCounts(
      {required this.sellable,
      required this.noneLeft,
      required this.all,
      required this.rolls});

  int of(StockFilter f) => switch (f) {
        StockFilter.sellable => sellable,
        StockFilter.noneLeft => noneLeft,
        StockFilter.all => all,
      };
}

/// Counted over every row the viewer may see, never over the filtered rows: a
/// filter's count says what choosing it would show.
StockCounts countStock(List<MinStockDetail> visible) {
  var sellable = 0;
  var rolls = 0.0;
  for (final d in visible) {
    if (hasStock(d.stock)) sellable++;
    rolls += _whole(d.stock.availableQty);
  }
  return StockCounts(
      sellable: sellable,
      noneLeft: visible.length - sellable,
      all: visible.length,
      rolls: rolls);
}

/// The "Available to promise" tile.
String availableRollsText(double rolls) {
  final n = rolls.round();
  return '${groupedIndian(n)} roll${n == 1 ? '' : 's'}';
}

/// 1,23,456 — a count grouped as the page's `toLocaleString('en-IN')`.
String groupedIndian(int n) {
  final digits = n.abs().toString();
  final sign = n < 0 ? '-' : '';
  if (digits.length <= 3) return '$sign$digits';
  var rest = digits.substring(0, digits.length - 3);
  final groups = <String>[];
  while (rest.length > 2) {
    groups.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }
  if (rest.isNotEmpty) groups.insert(0, rest);
  return '$sign${groups.join(',')},${digits.substring(digits.length - 3)}';
}

/// Every quality the names on the list parse to, for the picker.
List<String> stockQualities(List<MinStockDetail> visible) =>
    distinctOf(visible.map(stockLabel), (p) => p.quality);

/// Every pattern the names on the list parse to, for the picker.
List<String> stockPatterns(List<MinStockDetail> visible) =>
    distinctOf(visible.map(stockLabel), (p) => p.pattern);

/// [picked] while its picker still offers it, otherwise no narrowing at all.
///
/// A reload can take a quality off the list, or leave one quality and so hide
/// the picker. Left applied, the choice would empty the list behind a control
/// that no longer shows it.
String stillOffered(String picked, List<String> offered) =>
    worthOffering(offered) && offered.contains(picked) ? picked : '';

/// The rows the list shows, narrowed in the page's order and sorted by name,
/// because the reader is looking something up.
List<MinStockDetail> filterStock(
  List<MinStockDetail> visible, {
  required StockFilter filter,
  required String quality,
  required String pattern,
  required String query,
}) {
  final narrowed = visible.where((d) {
    final stocked = hasStock(d.stock);
    if (filter == StockFilter.sellable && !stocked) return false;
    if (filter == StockFilter.noneLeft && stocked) return false;
    final label = stockLabel(d);
    if (quality.isNotEmpty || pattern.isNotEmpty) {
      final p = parseItemNameAsDashboard(label);
      if (quality.isNotEmpty && p.quality != quality) return false;
      if (pattern.isNotEmpty && p.pattern != pattern) return false;
    }
    return true;
  }).toList();
  // The search every product box uses (core/product_search.dart), as the
  // dashboard's Stock page does. Until 12 Dec 2026 both matched what was
  // typed as one piece, so "silver ajax", "bp" or "platnum" found nothing.
  final out = bestSearchMatches(query, narrowed,
      name: stockLabel, code: (d) => d.stock.itemCode);
  out.sort((a, b) {
    final byName =
        stockLabel(a).toLowerCase().compareTo(stockLabel(b).toLowerCase());
    return byName != 0 ? byName : a.stock.itemCode.compareTo(b.stock.itemCode);
  });
  return out;
}

/// What an empty list says. "No stock available" is news only on the view
/// the list opens on; anywhere else it is the narrowing that emptied it. The
/// search is taken as typed, as the page takes it.
String emptyStockText({
  required StockFilter filter,
  required String query,
  required String quality,
  required String pattern,
}) =>
    filter == StockFilter.sellable &&
            query.isEmpty &&
            quality.isEmpty &&
            pattern.isEmpty
        ? 'No stock available'
        : 'No items';

/// How many items SAP cannot count in rolls, run out or not, as the page
/// counts them for the manager.
int unweighedCount(Iterable<MinStockDetail> all) =>
    all.where((d) => !d.stock.weightsKnown).length;

/// The manager's line about them: a count, never a weight.
String unweighedNotice(int n) =>
    '$n item${n == 1 ? ' is' : 's are'} not on this list. Belts per roll and '
    'weight per roll are missing in SAP. Reps cannot see these items.';

/// The code and what the name parses to, for the line under a row's name.
String stockCodeLine(MinStockDetail d) {
  final p = parseItemNameAsDashboard(stockLabel(d));
  return [
    d.stock.itemCode,
    if (p.quality.isNotEmpty) p.quality,
    if (p.width != null && p.width != 0) '${p.width}',
    if (p.pattern.isNotEmpty) p.pattern,
  ].join(' · ');
}

/// "12 minutes ago", as the page's "Last synced" line reads; "never" when the
/// time is unset or unreadable.
String syncedAgo(dynamic raw, DateTime now) {
  final at = DateTime.tryParse(_text(raw));
  if (at == null) return 'never';
  final mins = now.difference(at).inMinutes;
  if (mins < 1) return 'just now';
  if (mins < 60) return '$mins minute${mins == 1 ? '' : 's'} ago';
  final hrs = mins ~/ 60;
  if (hrs < 24) return '$hrs hour${hrs == 1 ? '' : 's'} ago';
  final days = hrs ~/ 24;
  return '$days day${days == 1 ? '' : 's'} ago';
}
