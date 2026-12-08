// Product Sales — which products sell, at what price and by whom.
//
// The dashboard's Product Sales report (ProductSalesPage, ProductsListPage,
// ProductDetailPage), on the GM's phone from 2 Dec 2026. The same read
// (Api.getSoldLines, the dashboard's getSoldLines) and the same totals
// (core/product_sales.dart, held to shared/fixtures/product_sales.json).
// "Sold" means ordered, money is before GST, and India and the UAE are never
// added together. Read-only, like the dashboard's.
//
// Today's stock beside each product from 3 Dec 2026 (core/product_stock.dart),
// read once for the report and its product pages and not again when the month
// changes: it is the shelf now, whichever month is on screen.

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/product_sales.dart';
import 'package:manna_field_sales/core/product_stock.dart';
import 'package:manna_field_sales/core/utils.dart' show serverNow;
import 'package:manna_field_sales/screens/manager/manager_ui.dart';
import 'package:manna_field_sales/services/api.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String _pad(int n) => n.toString().padLeft(2, '0');
String _dm(String iso) =>
    iso.length < 10 ? iso : '${iso.substring(8, 10)} ${_months[int.parse(iso.substring(5, 7)) - 1]}';
String _kg(double v) => '${salesMoney(v, 'INR').substring(4)} kg';

/// Who sold a line, or "No rep", as the dashboard names an unset one.
String _repOf(SoldLine l) => l.rep.trim().isEmpty ? 'No rep' : l.rep;

Tone _stockTone(ProductStockState s) => switch (s.kind) {
      StockStateKind.soldOut => Tone.bad,
      StockStateKind.inStock => Tone.good,
      _ => Tone.neutral,
    };

class GMProductSalesScreen extends StatefulWidget {
  const GMProductSalesScreen({super.key});
  @override
  State<GMProductSalesScreen> createState() => _GMProductSalesScreenState();
}

class _GMProductSalesScreenState extends State<GMProductSalesScreen> {
  late int _ym; // months counted from year 0
  late final int _maxYm;
  SalesScope _scope = kSalesScopes.first;
  SalesMeasure _measure = SalesMeasure.amount;
  late Future<List<SoldLine>> _future;
  final _stock = ValueNotifier<StockToday>(StockToday.reading);
  int _stockReads = 0;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    final now = serverNow();
    _maxYm = now.year * 12 + now.month - 1;
    _ym = _maxYm;
    _future = _load();
    _readStock();
  }

  @override
  void dispose() {
    _stock.dispose();
    _search.dispose();
    super.dispose();
  }

  int get _year => _ym ~/ 12;
  int get _mi => _ym % 12;
  String get _from => '$_year-${_pad(_mi + 1)}-01';

  /// This month runs to today, not to its last day.
  String get _to {
    final last = '$_year-${_pad(_mi + 1)}-${_pad(DateTime(_year, _mi + 2, 0).day)}';
    final t = serverNow();
    final today = '${t.year}-${_pad(t.month)}-${_pad(t.day)}';
    return last.compareTo(today) > 0 ? today : last;
  }

  Future<List<SoldLine>> _load() => Api.getSoldLines(_from, _to);

  /// Best-effort, as on the dashboard: a read that fails leaves the stock off
  /// the report, never an error over it.
  Future<void> _readStock() async {
    final n = ++_stockReads;
    _stock.value = StockToday.reading;
    StockToday got;
    try {
      got = StockToday.read(await Api.getMinimumStock());
    } catch (_) {
      got = StockToday.unreadable;
    }
    // A slow earlier read must not land over the one a refresh started.
    if (mounted && n == _stockReads) _stock.value = got;
  }

  void _refresh() {
    setState(() => _future = _load());
    _readStock();
  }

  void _shift(int by) => setState(() {
        _ym += by;
        _future = _load();
      });

  String _fmt(double v) =>
      _measure == SalesMeasure.kg ? _kg(v) : salesMoney(v, _scope.currency);
  double _of(dynamic x) =>
      _measure == SalesMeasure.kg ? (x.kg as double) : (x.amount as double);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Product Sales')),
      body: Column(children: [
        Material(
          color: Colors.grey.shade100,
          child: Column(children: [
            Row(children: [
              IconButton(
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () => _shift(-1)),
              Expanded(
                  child: Text('${_months[_mi]} $_year',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 16))),
              IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed: _ym < _maxYm ? () => _shift(1) : null),
            ]),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Row(children: [
                for (final s in kSalesScopes)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(s.label),
                      selected: _scope.key == s.key,
                      onSelected: (_) => setState(() => _scope = s),
                    ),
                  ),
                const SizedBox(width: 6),
                SegmentedButton<SalesMeasure>(
                  segments: const [
                    ButtonSegment(value: SalesMeasure.amount, label: Text('Value')),
                    ButtonSegment(value: SalesMeasure.kg, label: Text('Kg')),
                  ],
                  selected: {_measure},
                  onSelectionChanged: (s) => setState(() => _measure = s.first),
                ),
              ]),
            ),
          ]),
        ),
        Expanded(
          child: FutureBuilder<List<SoldLine>>(
            future: _future,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _refresh);
              }
              final lines = linesInScope(snap.data!, _scope);
              return RefreshIndicator(
                onRefresh: () async => _refresh(),
                child: ValueListenableBuilder<StockToday>(
                  valueListenable: _stock,
                  builder: (context, stock, _) => _overview(lines, stock),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }

  Widget _overview(List<SoldLine> lines, StockToday stock) {
    final products = byProduct(lines, _measure);
    final month = '${_months[_mi]} $_year';
    final shown = [
      for (final p in products)
        if (soldProductMatches(_search.text, p.itemName, p.itemCode)) p
    ];
    final soldOut = stock.soldOut(products.map((p) => p.itemCode));
    final days = byDay(lines, _from, _to);
    final picks = bestAndSlowest(days, _measure);
    final dearest = mostExpensiveSale(lines);
    final orders = {for (final l in lines) l.order}.length;
    final sum = lines.fold<double>(0, (n, l) => n + _of(l));
    String pct(double v) {
      if (sum <= 0) return '0%';
      final p = v / sum * 100;
      return v > 0 && p.round() == 0 ? '<1%' : '${p.round()}%';
    }

    if (lines.isEmpty) {
      return ListView(children: const [
        EmptyState(
            icon: Icons.inventory_2_outlined,
            text: 'Nothing ordered in this month for this unit.'),
      ]);
    }
    final top = products.isNotEmpty ? products.first : null;
    final low = products.length > 1 ? products.last : null;
    final maxDay = days.fold<double>(0, (m, d) => _of(d) > m ? _of(d) : m);

    return ListView(padding: const EdgeInsets.all(12), children: [
      if (top != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
              '${top.itemName} sold most in ${_months[_mi]}: '
              '${pct(_of(top))} of ${_fmt(sum)}.',
              style: const TextStyle(color: kMuted)),
        ),
      const Text('Orders raised in the month, before GST.',
          style: TextStyle(fontSize: 12, color: kMuted)),
      const SizedBox(height: 8),
      GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        childAspectRatio: 1.9,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        children: [
          _Stat('Total', _fmt(sum), '$orders order${orders == 1 ? '' : 's'}'),
          _Stat('Best product', top?.itemName ?? '—',
              top == null ? '' : '${_fmt(_of(top))} · ${pct(_of(top))}'),
          _Stat('Lowest product', low?.itemName ?? '—',
              low == null ? '' : _fmt(_of(low))),
          _Stat(
              'Highest price',
              dearest == null
                  ? '—'
                  : salesPrice(priceOf(dearest).value, priceOf(dearest).per,
                      _scope.currency),
              // Who first, as the dashboard: a long product name cut the
              // rep off the end of the line.
              dearest == null ? '' : '${_repOf(dearest)} · ${dearest.itemName}'),
          _Stat('Best day', picks == null ? '—' : _dm(picks.best.date),
              picks == null ? '' : _fmt(_of(picks.best))),
          _Stat(
              'Slowest day',
              picks == null || picks.best.date == picks.slowest.date
                  ? '—'
                  : _dm(picks.slowest.date),
              picks == null
                  ? ''
                  : picks.best.date == picks.slowest.date
                      ? slowestDayNote(days)
                      : _fmt(_of(picks.slowest))),
        ],
      ),
      const SectionTitle('By day'),
      Panel(
        child: SizedBox(
          height: 120,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final d in days)
              Expanded(
                child: Tooltip(
                  message: '${_dm(d.date)}: ${_fmt(_of(d))}',
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1),
                    height: maxDay > 0 ? 4 + 112 * _of(d) / maxDay : 4,
                    decoration: BoxDecoration(
                        color: _of(d) > 0 ? kBrand : kLine,
                        borderRadius: BorderRadius.circular(2)),
                  ),
                ),
              ),
          ]),
        ),
      ),
      const SectionTitle('Products'),
      Text(
          '${productsSoldLine(products.length, month, soldOut)}'
          '${products.isEmpty ? '' : ' Tap one to see its prices and who sold it.'}',
          style: const TextStyle(color: kMuted)),
      const SizedBox(height: 8),
      TextField(
        controller: _search,
        decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: 'Search product or code',
            border: OutlineInputBorder(),
            isDense: true),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 10),
      if (shown.isEmpty)
        EmptyState(
            icon: products.isEmpty ? Icons.inventory_2_outlined : Icons.search_off,
            text: products.isEmpty
                ? 'Nothing sold in ${_scope.label}, $month.'
                : 'No products match.'),
      for (final p in shown)
        _ProductRow(
          name: p.itemName,
          code: p.itemCode,
          value: _fmt(_of(p)),
          stock: stock.of(p.itemCode),
          share: sum > 0 ? _of(p) / sum : 0,
          sub: '${pct(_of(p))} · ${p.orders} order${p.orders == 1 ? '' : 's'}'
              ' · ${p.reps} rep${p.reps == 1 ? '' : 's'}',
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => GMProductDetailScreen(
                      lines: lines,
                      itemCode: p.itemCode,
                      itemName: p.itemName,
                      currency: _scope.currency,
                      period: '$month · ${_scope.label}',
                      stock: _stock))),
        ),
    ]);
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  const _Stat(this.label, this.value, this.sub);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: kLine),
            borderRadius: BorderRadius.circular(12)),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(label.toUpperCase(),
                  style: const TextStyle(
                      fontSize: 10, letterSpacing: 0.4, color: kMuted)),
              Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 15)),
              if (sub.isNotEmpty)
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: kMuted)),
            ]),
      );
}

class _ProductRow extends StatelessWidget {
  final String name;
  final String code;
  final String value;

  /// Null when the stock could not be read. No pill then, where the
  /// dashboard's column shows a bare dash: the report stands without it.
  final ProductStockState? stock;
  final double share;
  final String sub;
  final VoidCallback onTap;
  const _ProductRow(
      {required this.name,
      required this.code,
      required this.value,
      required this.stock,
      required this.share,
      required this.sub,
      required this.onTap});

  @override
  Widget build(BuildContext context) => Panel(
        onTap: onTap,
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
                child: Text(name,
                    style: const TextStyle(fontWeight: FontWeight.w600))),
            Text(value, style: const TextStyle(fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 2),
          Row(children: [
            Expanded(
                child: Text(code,
                    style: const TextStyle(fontSize: 11.5, color: kMuted))),
            if (stock case final s?) StatusPill(s.label, tone: _stockTone(s)),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
                value: share.clamp(0, 1).toDouble(),
                minHeight: 6,
                backgroundColor: kLine,
                color: kBrand),
          ),
          const SizedBox(height: 4),
          Text(sub, style: const TextStyle(fontSize: 11.5, color: kMuted)),
        ]),
      );
}

/// One product: whether Hi-Tech still has it, its price range, each rep's
/// share, and every line.
class GMProductDetailScreen extends StatelessWidget {
  final List<SoldLine> lines;
  final String itemCode;
  final String itemName;
  final String currency;
  final String period;

  /// The report's own read, so a product page opened before it lands still
  /// fills in when it does.
  final ValueListenable<StockToday> stock;
  const GMProductDetailScreen(
      {super.key,
      required this.lines,
      required this.itemCode,
      required this.itemName,
      required this.currency,
      required this.period,
      required this.stock});

  @override
  Widget build(BuildContext context) {
    final d = productDetail(lines, itemCode);
    String price(SoldLine? l) => salesLinePrice(l, currency);
    final amount = d.lines.fold<double>(0, (n, l) => n + l.amount);
    final kg = d.lines.fold<double>(0, (n, l) => n + l.kg);
    return Scaffold(
      appBar: AppBar(title: Text(itemName)),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        Text('$itemCode · $period',
            style: const TextStyle(fontSize: 12, color: kMuted)),
        const SizedBox(height: 8),
        ValueListenableBuilder<StockToday>(
          valueListenable: stock,
          builder: (context, today, _) {
            final st = today.of(itemCode);
            if (st == null) return const SizedBox.shrink();
            return Panel(
              color: st.kind == StockStateKind.soldOut
                  ? Color.alphaBlend(
                      toneColor(Tone.bad).withValues(alpha: 0.08), Colors.white)
                  : null,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(children: [
                StatusPill(st.label, tone: _stockTone(st)),
                const SizedBox(width: 10),
                Expanded(
                    child: Text('${st.detail} at Hi-Tech today',
                        style: const TextStyle(fontSize: 12.5))),
              ]),
            );
          },
        ),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 1.9,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          children: [
            _Stat('Sold', salesMoney(amount, currency),
                kg > 0 ? _kg(kg) : ''),
            _Stat('Average price',
                d.average > 0
                    ? salesAveragePrice(d.average, d.per, currency)
                    : '—',
                'weighted'),
            _Stat('Highest price', price(d.highest),
                d.highest == null ? '' : '${_repOf(d.highest!)} · ${_dm(d.highest!.date)}'),
            _Stat('Lowest price', price(d.lowest),
                d.lowest == null ? '' : '${_repOf(d.lowest!)} · ${_dm(d.lowest!.date)}'),
          ],
        ),
        const SectionTitle('By rep'),
        for (final r in d.reps)
          Panel(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r.rep,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                          '${r.orders} order${r.orders == 1 ? '' : 's'}'
                          '${r.topPrice > 0 ? ' · top ${salesPrice(r.topPrice, d.per, currency)}' : ''}',
                          style:
                              const TextStyle(fontSize: 12, color: kMuted)),
                    ]),
              ),
              Text(salesMoney(r.amount, currency),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ]),
          ),
        SectionTitle('Orders (${d.lines.length})'),
        for (final l in d.lines)
          Panel(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${_dm(l.date)} · ${l.order}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                          '${l.rep.isEmpty ? '—' : l.rep} · ${price(l)}'
                          '${l.kg > 0 ? ' · ${_kg(l.kg)}' : l.qty > 0 ? ' · ${salesQty(l.qty, l.uom)}' : ''}',
                          style:
                              const TextStyle(fontSize: 12, color: kMuted)),
                    ]),
              ),
              Text(salesMoney(l.amount, currency)),
            ]),
          ),
      ]),
    );
  }
}
