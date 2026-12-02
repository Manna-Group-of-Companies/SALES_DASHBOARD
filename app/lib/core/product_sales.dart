// Totals for the GM's Product Sales report: per product and per day.
//
// On the dashboard since 5 Nov 2026; on the GM's phone from 2 Dec 2026. The
// TypeScript twin is `client/src/features/products/productSales.ts`; both are
// held to `shared/fixtures/product_sales.json`.
//
// "Sold" means ordered: Sales Orders raised in the month, less cancelled and
// rejected (Api.getSoldLines). Money is before GST. India and the UAE are
// never added together — each scope carries one currency.

/// One order line, as Api.getSoldLines reads it.
class SoldLine {
  final String order;
  final String date;
  final String company;
  final String rep;
  final String itemCode;
  final String itemName;

  /// Before GST.
  final double amount;
  final double kg;
  final double rolls;
  final double qty;

  /// The line's selling unit (`uom`), e.g. Nos, Kg.
  final String uom;

  /// Price per unit of [uom], before GST.
  final double rate;

  /// What the rep quoted per kg (`custom_rate_per_kg`); 0 when not per kg.
  final double ratePerKg;

  const SoldLine({
    required this.order,
    required this.date,
    required this.company,
    this.rep = '',
    required this.itemCode,
    required this.itemName,
    this.amount = 0,
    this.kg = 0,
    this.rolls = 0,
    this.qty = 0,
    this.uom = '',
    this.rate = 0,
    this.ratePerKg = 0,
  });

  static double _n(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? ''}') ?? 0;
  }

  static String _t(dynamic v) {
    final s = '${v ?? ''}';
    return s == 'null' ? '' : s;
  }

  /// A row of the joined Sales Order + Sales Order Item read, or a fixture row.
  factory SoldLine.fromRow(Map row) {
    final code = _t(row['item_code']);
    final date = _t(row['transaction_date'] ?? row['date']);
    return SoldLine(
      order: _t(row['name'] ?? row['order']),
      date: date.length >= 10 ? date.substring(0, 10) : date,
      company: _t(row['custom_company'] ?? row['company']),
      rep: _t(row['custom_sales_person'] ?? row['rep']),
      itemCode: code,
      itemName: _t(row['item_name']).isEmpty ? code : _t(row['item_name']),
      amount: _n(row['amount']),
      kg: _n(row['custom_total_weight'] ?? row['kg']),
      rolls: _n(row['custom_rolls'] ?? row['rolls']),
      qty: _n(row['qty']),
      uom: _t(row['uom']),
      rate: _n(row['rate']),
      ratePerKg: _n(row['custom_rate_per_kg'] ?? row['rate_per_kg']),
    );
  }
}

/// What the unit picker offers; India and the UAE are never added together.
class SalesScope {
  final String key;
  final String label;
  final List<String> companies;
  final String currency;
  const SalesScope(this.key, this.label, this.companies, this.currency);
}

const List<SalesScope> kSalesScopes = [
  SalesScope('india', 'India — both units',
      ['Manna Treads', 'Manna Tyre Retreads'], 'INR'),
  SalesScope('mt', 'Manna Treads', ['Manna Treads'], 'INR'),
  SalesScope('mtr', 'Manna Tyre Retreads', ['Manna Tyre Retreads'], 'INR'),
  SalesScope('uae', 'Manna Tyres UAE', ['Manna Tyres UAE'], 'AED'),
];

List<SoldLine> linesInScope(List<SoldLine> lines, SalesScope s) =>
    lines.where((l) => s.companies.contains(l.company)).toList();

/// What the report ranks by.
enum SalesMeasure { amount, kg }

double _m(dynamic x, SalesMeasure m) =>
    m == SalesMeasure.kg ? (x.kg as double) : (x.amount as double);

class ProductTotal {
  final String itemCode;
  final String itemName;
  double amount = 0;
  double kg = 0;
  double rolls = 0;
  final Set<String> _orders = {};
  final Set<String> _reps = {};
  ProductTotal(this.itemCode, this.itemName);

  /// Distinct orders it was on.
  int get orders => _orders.length;

  /// Distinct reps who sold it.
  int get reps => _reps.length;
}

/// Products sold, best first by [measure]; ties by name.
List<ProductTotal> byProduct(List<SoldLine> lines, SalesMeasure measure) {
  final by = <String, ProductTotal>{};
  for (final l in lines) {
    final p = by.putIfAbsent(l.itemCode, () => ProductTotal(l.itemCode, l.itemName));
    p.amount += l.amount;
    p.kg += l.kg;
    p.rolls += l.rolls;
    p._orders.add(l.order);
    if (l.rep.isNotEmpty) p._reps.add(l.rep);
  }
  final out = by.values.where((p) => _m(p, measure) > 0).toList()
    ..sort((a, b) {
      final c = _m(b, measure).compareTo(_m(a, measure));
      return c != 0 ? c : a.itemName.compareTo(b.itemName);
    });
  return out;
}

class DayTotal {
  final String date;
  double amount = 0;
  double kg = 0;
  final Set<String> _orders = {};
  DayTotal(this.date);
  int get orders => _orders.length;
}

String _iso(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Every day from [from] to [to] (inclusive), zero where nothing was ordered.
List<DayTotal> byDay(List<SoldLine> lines, String from, String to) {
  final by = <String, DayTotal>{};
  final end = DateTime.parse(to);
  for (var d = DateTime.parse(from);
      !d.isAfter(end);
      d = DateTime(d.year, d.month, d.day + 1)) {
    final k = _iso(d);
    by[k] = DayTotal(k);
  }
  for (final l in lines) {
    final t = by[l.date];
    if (t == null) continue;
    t.amount += l.amount;
    t.kg += l.kg;
    t._orders.add(l.order);
  }
  return by.values.toList();
}

/// The best and slowest day by [measure]. Slowest is among days with orders:
/// a Sunday with none tells nobody anything. Null when nothing sold.
({DayTotal best, DayTotal slowest})? bestAndSlowest(
    List<DayTotal> days, SalesMeasure measure) {
  final sold = days.where((d) => _m(d, measure) > 0).toList();
  if (sold.isEmpty) return null;
  var best = sold.first;
  var slowest = sold.first;
  for (final d in sold) {
    if (_m(d, measure) > _m(best, measure)) best = d;
    if (_m(d, measure) < _m(slowest, measure)) slowest = d;
  }
  return (best: best, slowest: slowest);
}

/// A line's price as the rep quoted it: per kg where they quoted per kg, else
/// per unit of the line's UOM. Prices are only compared like with like.
({double value, String per}) priceOf(SoldLine l) {
  if (l.ratePerKg > 0) return (value: l.ratePerKg, per: 'kg');
  return (value: l.rate, per: l.uom.isEmpty ? 'unit' : l.uom);
}

class RepShare {
  final String rep;
  double amount = 0;
  double kg = 0;

  /// Their highest price for this product, in the product's usual unit.
  double topPrice = 0;
  final Set<String> _orders = {};
  RepShare(this.rep);
  int get orders => _orders.length;
}

class ProductDetail {
  final List<SoldLine> lines;

  /// The unit most of its lines are priced in; others are left out of the range.
  final String per;
  final SoldLine? highest;
  final SoldLine? lowest;

  /// Weighted: total value over total quantity in [per].
  final double average;
  final List<RepShare> reps;
  const ProductDetail(
      {required this.lines,
      required this.per,
      this.highest,
      this.lowest,
      required this.average,
      required this.reps});
}

/// One product's sales: every line, its price range, and each rep's share.
ProductDetail productDetail(List<SoldLine> lines, String itemCode) {
  final mine = lines.where((l) => l.itemCode == itemCode).toList()
    ..sort((a, b) => b.date.compareTo(a.date));
  final units = <String, int>{};
  for (final l in mine) {
    units.update(priceOf(l).per, (n) => n + 1, ifAbsent: () => 1);
  }
  // Insertion order breaks a tie, as the dashboard's stable sort does.
  var per = 'kg';
  var most = 0;
  for (final e in units.entries) {
    if (e.value > most) {
      most = e.value;
      per = e.key;
    }
  }
  final priced =
      mine.where((l) => priceOf(l).per == per && priceOf(l).value > 0);

  SoldLine? highest;
  SoldLine? lowest;
  var value = 0.0;
  var measure = 0.0;
  for (final l in priced) {
    final p = priceOf(l).value;
    if (highest == null || p > priceOf(highest).value) highest = l;
    if (lowest == null || p < priceOf(lowest).value) lowest = l;
    final q = per == 'kg' ? l.kg : l.qty;
    value += p * q;
    measure += q;
  }

  final by = <String, RepShare>{};
  for (final l in mine) {
    final k = l.rep.isEmpty ? '—' : l.rep;
    final r = by.putIfAbsent(k, () => RepShare(k));
    r.amount += l.amount;
    r.kg += l.kg;
    r._orders.add(l.order);
    final p = priceOf(l);
    if (p.per == per && p.value > r.topPrice) r.topPrice = p.value;
  }
  final reps = by.values.toList()..sort((a, b) => b.amount.compareTo(a.amount));

  return ProductDetail(
      lines: mine,
      per: per,
      highest: highest,
      lowest: lowest,
      average: measure > 0 ? value / measure : 0,
      reps: reps);
}

/// The highest price anything was sold at — per kg, since that is how tread
/// rubber, most of the trade, is priced. Falls back to the highest per-unit
/// price when nothing was quoted per kg.
SoldLine? mostExpensiveSale(List<SoldLine> lines) {
  final perKg = lines.where((l) => l.ratePerKg > 0).toList();
  final pool = perKg.isNotEmpty ? perKg : lines.where((l) => l.rate > 0);
  SoldLine? best;
  for (final l in pool) {
    if (best == null || priceOf(l).value > priceOf(best).value) best = l;
  }
  return best;
}

/// "INR 1,20,000" in the Indian grouping, "AED 120,000" in the UAE's.
String salesMoney(double v, String currency) {
  final neg = v < 0;
  final digits = v.abs().round().toString();
  String grouped;
  if (currency == 'INR' && digits.length > 3) {
    final last3 = digits.substring(digits.length - 3);
    var rest = digits.substring(0, digits.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    grouped = '${parts.join(',')},$last3';
  } else {
    final b = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) b.write(',');
      b.write(digits[i]);
    }
    grouped = b.toString();
  }
  return '$currency ${neg ? '-' : ''}$grouped';
}

/// An exact price, "INR 245.50 /kg": paise shown only when there are any,
/// grouped as [salesMoney]. The twin of the dashboard's priceText
/// (products/shared.tsx). Prices are GST-inclusive and rarely whole; rounded
/// to rupees they showed prices nobody sold at and hid a sale a few paise
/// under another (2 Dec 2026 review).
String salesPrice(double v, String per, String currency) {
  if (v == v.truncateToDouble()) return '${salesMoney(v, currency)} /$per';
  final c = _hundredths(v.abs());
  final whole = salesMoney((c ~/ 100).toDouble(), currency)
      .replaceFirst(' ', v < 0 ? ' -' : ' ');
  return '$whole.${(c % 100).toString().padLeft(2, '0')} /$per';
}

/// [a] (not negative) in hundredths, rounded as the dashboard's
/// Intl.NumberFormat rounds: from the shortest decimal that reads back as
/// [a] — Dart's toString, as ICU's — halves away from zero. `(a * 100).round()`
/// turns 1234.565 into 1234.56 where the dashboard shows 1234.57.
int _hundredths(double a) {
  final s = a.toString();
  if (s.contains('e')) return (a * 100).round();
  final dot = s.indexOf('.');
  final whole = int.parse(dot < 0 ? s : s.substring(0, dot));
  final frac = (dot < 0 ? '' : s.substring(dot + 1)).padRight(3, '0');
  var c = whole * 100 + int.parse(frac.substring(0, 2));
  if (frac.codeUnitAt(2) >= 0x35) c += 1; // '5' or more
  return c;
}

/// A product's weighted average as a price, rounded to paise first as the
/// dashboard's product page does, so 302.4999… reads 302.50 on both.
String salesAveragePrice(double average, String per, String currency) =>
    salesPrice((average * 100).round() / 100, per, currency);

/// One line's price on the product page: a dash for a line sold at no price
/// (free or replacement stock), as the dashboard's line table shows it
/// (`pr.value ? priceText(...) : '—'`), where the phone read "INR 0 /Nos"
/// (2 Dec 2026 review). NaN, falsy there too, would throw in [salesPrice].
String salesLinePrice(SoldLine? l, String currency) {
  if (l == null) return '—';
  final p = priceOf(l);
  if (p.value == 0 || p.value.isNaN) return '—';
  return salesPrice(p.value, p.per, currency);
}

/// A line's quantity where it carries no weight, "2 Nos". This follows the
/// dashboard's line table, which falls back to `${l.qty} ${l.uom}`. Before,
/// the phone showed no count at all for a unit-priced line (2 Dec 2026
/// review). Whole numbers print as JavaScript prints them, without ".0".
String salesQty(double qty, String uom) {
  final n = qty.isFinite && qty == qty.truncateToDouble()
      ? qty.toInt().toString()
      : qty.toString();
  return uom.trim().isEmpty ? n : '$n ${uom.trim()}';
}

/// The line under the Slowest day tile when there is no slowest day to name:
/// the dashboard's "Orders on one day only", where the phone showed a bare
/// dash on the 1st of every month (2 Dec 2026 review). Said only when the
/// orders really fall on one day. With orders on several days, the best and
/// slowest can still be the same day: equal totals, or a Kg view in which
/// only one day carried weight. The dashboard's note is wrong in those cases.
String slowestDayNote(List<DayTotal> days) =>
    days.where((d) => d.orders > 0).length == 1 ? 'Orders on one day only' : '';
