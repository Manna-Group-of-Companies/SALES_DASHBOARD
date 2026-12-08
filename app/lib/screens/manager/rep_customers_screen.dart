// Team Targets -> one rep: every customer of theirs who ordered or was
// invoiced in the month, what each ordered and SAP invoiced, what each has
// paid and still owes today.
//
// The dashboard's RepCustomersView, put on the phone on 3 Dec 2026 so a
// manager or the GM can do here what the website lets them. Read-only. The
// joins, and what each figure is made of, are lib/core/rep_customers.dart.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/rep_customers.dart';
import 'package:manna_field_sales/core/sales_target.dart';
import 'package:manna_field_sales/core/sap_sent.dart' show sapNumbersOf;
import 'package:manna_field_sales/core/utils.dart' show today;
import 'package:manna_field_sales/screens/manager/manager_targets_screen.dart'
    show TargetInvoicesScreen;
import 'package:manna_field_sales/screens/manager/manager_ui.dart';
import 'package:manna_field_sales/services/api.dart';

enum _Filter { all, owes, overdue, clear }

class _Data {
  final List<Map<String, dynamic>> customers;
  final List<RepMonthOrder> orders;

  /// SAP's invoices by customer id; empty until the SAP sync writes them.
  final Map<String, List<SapInvoice>> sap;
  const _Data(this.customers, this.orders, this.sap);
}

class RepCustomersScreen extends StatefulWidget {
  final TargetRow row;
  final int year;

  /// 0-11.
  final int monthIdx;
  const RepCustomersScreen(
      {super.key,
      required this.row,
      required this.year,
      required this.monthIdx});

  @override
  State<RepCustomersScreen> createState() => _RepCustomersScreenState();
}

class _RepCustomersScreenState extends State<RepCustomersScreen> {
  late Future<_Data> _future;
  _Filter _filter = _Filter.all;
  final _search = TextEditingController();
  final Set<String> _open = {};

  TargetRow get _row => widget.row;
  String get _month => kTargetMonths[widget.monthIdx];

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<_Data> _load() async {
    final range = monthRange(widget.year, widget.monthIdx);
    final rep = _row.salesPerson;
    // Future.wait, not a record's `.wait`: that wraps a failure in a
    // ParallelWaitError, which humanError cannot read, and the raw text
    // underneath can say the connection failed.
    final both = await Future.wait<Object>([
      Api.getCustomersOfReps([rep]),
      Api.getRepMonthOrders(rep, range.from, range.to),
    ]);
    final customers = both[0] as List<Map<String, dynamic>>;
    final orders = both[1] as List<RepMonthOrder>;
    // Per-invoice paid and balance, once the SAP sync writes them. Optional:
    // empty until then, and each customer keeps the invoiced-line form.
    final ids = {
      for (final o in orders) o.customer,
      for (final c in customers) '${c['name']}',
    }.where((s) => s.isNotEmpty && s != 'null').toList();
    final by = <String, List<SapInvoice>>{};
    for (final i in await Api.getSapInvoices(ids)) {
      (by[i.customer] ??= []).add(i);
    }
    return _Data(customers, orders, by);
  }

  void _reload() => setState(() {
        _future = _load();
      });

  String _m(num v) => money(v, currency: _row.currency);

  /// Paid against this customer's SAP invoices; null until the sync writes
  /// any, so it reads "—" and not a zero nobody counted.
  double? _paidOf(RepCustomerRow r, _Data d) {
    final inv = r.id.isEmpty ? null : d.sap[r.id];
    if (inv == null || inv.isEmpty) return null;
    return inv.fold<double>(0, (n, i) => n + i.paid);
  }

  bool _matches(RepCustomerRow r) => switch (_filter) {
        _Filter.all => true,
        _Filter.owes => (r.outstanding ?? 0) > 1,
        _Filter.overdue => statusOf(r) == CustomerPayStatus.overdue,
        _Filter.clear => statusOf(r) == CustomerPayStatus.clear,
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_row.salesPerson),
          Text('$_month ${widget.year}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.normal)),
        ]),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _reload),
        ],
      ),
      body: FutureBuilder<_Data>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return ErrorState(error: snap.error, onRetry: _reload);
          }
          return RefreshIndicator(
            onRefresh: () async => _reload(),
            child: _body(snap.data!),
          );
        },
      ),
    );
  }

  Widget _body(_Data d) {
    // Only customers who ordered or were invoiced in the month, as the
    // dashboard shows them (asked 5 Nov 2026).
    final all = buildRepCustomers(d.customers, d.orders, _row.lines)
        .where((r) => r.orders.isNotEmpty || r.invoices.isNotEmpty)
        .toList();
    final counts = {
      _Filter.all: all.length,
      _Filter.owes: all.where((r) => (r.outstanding ?? 0) > 1).length,
      _Filter.overdue:
          all.where((r) => statusOf(r) == CustomerPayStatus.overdue).length,
      _Filter.clear:
          all.where((r) => statusOf(r) == CustomerPayStatus.clear).length,
    };
    final needle = _search.text.trim().toLowerCase();
    final list = all
        .where(_matches)
        .where((r) =>
            needle.isEmpty || '${r.name} ${r.id}'.toLowerCase().contains(needle))
        .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      children: [
        _header(),
        const SizedBox(height: 10),
        _kpis(d, all),
        if (_row.outstanding > 1) _outstandingBar(),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final (f, label) in const [
              (_Filter.all, 'All'),
              (_Filter.owes, 'Outstanding'),
              (_Filter.overdue, 'Overdue'),
              (_Filter.clear, 'Fully paid'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text('$label  ${counts[f]}'),
                  selected: _filter == f,
                  onSelected: (_) => setState(() => _filter = f),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('rep-customer-search'),
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            isDense: true,
            prefixIcon: Icon(Icons.search),
            hintText: 'Search customer or code',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
                all.isEmpty
                    ? 'No customer ordered from this rep in $_month.'
                    : 'No customers match.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: kMuted)),
          ),
        for (final r in list) _customerCard(r, d),
        if (list.isNotEmpty) _totals(list, d),
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
              'Tap a customer to see each invoice and what was paid against '
              'it. Outstanding = invoiced − paid; orders not yet invoiced are '
              'not counted as outstanding. Ordered and invoiced are before '
              'GST.',
              style: TextStyle(fontSize: 12, color: kMuted)),
        ),
      ],
    );
  }

  Widget _header() {
    final r = _row;
    final pct = (r.fraction * 100).round();
    return Text(
      [
        if (r.team.isNotEmpty) '${r.team} team',
        'Target ${r.hasTarget ? r.format(r.targetAmount) : 'not set'}',
        'Achieved $_month ${widget.year} ${r.format(r.achieved)}'
            '${r.hasTarget ? ' ($pct%)' : ''}',
      ].join(' · '),
      style: const TextStyle(fontSize: 13, color: kInk),
    );
  }

  Widget _kpis(_Data d, List<RepCustomerRow> all) {
    final orders = all.fold<int>(0, (n, r) => n + r.orders.length);
    final ordered = all.fold<double>(0, (n, r) => n + r.ordered);
    final notInvoiced = all.fold<double>(0, (n, r) => n + r.notInvoiced);
    final invoices = {for (final l in _row.lines) l.invoice}.length;
    // The rep's own totals, from the same script as the list, so the two
    // agree.
    final owed = _row.outstanding;
    final overdue = math.min(_row.overdue, owed);
    return LayoutBuilder(builder: (context, c) {
      final w = (c.maxWidth - 8) / 2;
      Widget tile(String label, String value, Widget sub,
              {IconData? icon, Color? color, VoidCallback? onTap}) =>
          SizedBox(
            width: w,
            child: Panel(
              padding: const EdgeInsets.all(12),
              onTap: onTap,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      if (icon != null) ...[
                        Icon(icon, size: 14, color: color ?? kMuted),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                          child: Text(label,
                              style: TextStyle(
                                  fontSize: 12, color: color ?? kMuted))),
                    ]),
                    const SizedBox(height: 4),
                    Text(value,
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: color ?? kInk)),
                    const SizedBox(height: 2),
                    DefaultTextStyle.merge(
                        style: const TextStyle(fontSize: 11.5, color: kMuted),
                        child: sub),
                  ]),
            ),
          );
      return Wrap(spacing: 8, children: [
        tile('Customers ordered', '${all.length}',
            Text('In $_month, of ${d.customers.length} assigned'),
            icon: Icons.people_outline),
        tile('Ordered in $_month', _m(ordered),
            Text('$orders order${orders == 1 ? '' : 's'} · '
                '${_m(notInvoiced)} not invoiced'),
            icon: Icons.assignment_outlined),
        tile(
            'Invoiced in $_month',
            _m(_row.invoicedAmount),
            invoices > 0
                ? Text('$invoices SAP invoice${invoices == 1 ? '' : 's'} ›',
                    style: const TextStyle(color: kBrand))
                : const Text('No invoices yet'),
            icon: Icons.receipt_long_outlined,
            color: toneColor(Tone.good),
            onTap: invoices > 0
                ? () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => TargetInvoicesScreen(
                            row: _row,
                            title: '${_row.salesPerson} · $_month '
                                '${widget.year}')))
                : null),
        tile('Outstanding', _m(owed), const Text('Owed today, from SAP'),
            icon: Icons.currency_rupee),
        tile('Overdue', _m(overdue), const Text('Past payment terms'),
            icon: Icons.schedule,
            color: overdue > 1 ? toneColor(Tone.bad) : null),
      ]);
    });
  }

  Widget _outstandingBar() {
    final owed = _row.outstanding;
    final overdue = math.min(_row.overdue, owed).clamp(0, owed).toDouble();
    final within = owed - overdue;
    // Flex wants whole numbers; a thousandth is finer than the eye.
    final a = (within / owed * 1000).round();
    final b = (overdue / owed * 1000).round();
    final good = toneColor(Tone.warn);
    final bad = toneColor(Tone.bad);
    Widget key(Color c, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, color: c),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(fontSize: 12, color: kInk)),
        ]);
    return Panel(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Outstanding',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 10,
            child: Row(children: [
              if (a > 0) Expanded(flex: a, child: Container(color: good)),
              if (b > 0) Expanded(flex: b, child: Container(color: bad)),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 14, runSpacing: 4, children: [
          key(good, 'Within terms ${_m(within)}'),
          key(bad, 'Overdue ${_m(overdue)}'),
        ]),
      ]),
    );
  }

  Tone _toneOf(RepCustomerRow r) => switch (statusOf(r)) {
        CustomerPayStatus.overdue => Tone.bad,
        CustomerPayStatus.owes => Tone.warn,
        CustomerPayStatus.clear => Tone.good,
        CustomerPayStatus.unknown => Tone.neutral,
      };

  Widget _kv(String label, String value, {String? note, Color? noteColor, Color? valueColor}) =>
      Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 92,
              child: Text(label,
                  style: const TextStyle(fontSize: 12.5, color: kMuted))),
          Expanded(
            child: Text.rich(TextSpan(
                style: const TextStyle(fontSize: 13, color: kInk),
                children: [
                  TextSpan(
                      text: value,
                      style: TextStyle(
                          fontWeight: FontWeight.w600, color: valueColor)),
                  if (note != null)
                    TextSpan(
                        text: '  ·  $note',
                        style: TextStyle(
                            fontSize: 12, color: noteColor ?? kMuted)),
                ])),
          ),
        ]),
      );

  Widget _customerCard(RepCustomerRow r, _Data d) {
    final key = r.id.isNotEmpty ? r.id : 'name:${r.name}';
    final open = _open.contains(key);
    final paid = _paidOf(r, d);
    final sub = [
      if (r.id.isNotEmpty && r.id != r.name) r.id,
      if (r.paymentTerms.isNotEmpty) r.paymentTerms,
      if (!r.assigned) 'not assigned to this rep',
    ].join(' · ');
    final notInvoiced = r.notInvoiced;
    return Panel(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      onTap: () => setState(() => open ? _open.remove(key) : _open.add(key)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.name,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 14.5)),
              if (sub.isNotEmpty)
                Text(sub,
                    style: const TextStyle(fontSize: 12, color: kMuted)),
            ]),
          ),
          const SizedBox(width: 8),
          StatusPill(statusLabelOf(r), tone: _toneOf(r)),
        ]),
        const SizedBox(height: 6),
        _kv('Orders', '${r.orders.length}',
            note: r.lastOrder.isEmpty ? null : 'last ${shortDate(r.lastOrder)}'),
        _kv('Ordered', r.ordered > 0 ? _m(r.ordered) : '—',
            note: notInvoiced > 0 ? '${_m(notInvoiced)} not invoiced' : null),
        _kv('Invoiced', r.invoiced > 0 ? _m(r.invoiced) : '—'),
        _kv('Paid', paid == null ? '—' : _m(paid),
            valueColor: paid == null ? null : toneColor(Tone.good)),
        _kv('Outstanding', r.outstanding == null ? '—' : _m(r.outstanding!),
            note: r.overdue > 1 ? '${_m(r.overdue)} overdue' : null,
            noteColor: toneColor(Tone.bad)),
        Align(
          alignment: Alignment.centerRight,
          child: Icon(open ? Icons.expand_less : Icons.expand_more,
              size: 20, color: kMuted),
        ),
        if (open) _documents(r, d.sap[r.id] ?? const []),
      ]),
    );
  }

  /// A customer's documents in one list: every SAP invoice with its due
  /// date, what was paid and what is left, then any order not invoiced yet.
  /// Before the SAP sync writes `SAP Invoice` rows, the month's invoiced
  /// lines stand in, with paid and balance not known yet.
  Widget _documents(RepCustomerRow r, List<SapInvoice> invoices) {
    final now = today();
    final sap = [...invoices]
      ..sort((a, b) => a.postingDate.compareTo(b.postingDate));
    final lines = [...r.invoices]..sort((a, b) => a.date.compareTo(b.date));
    final pending = r.pendingOrders;
    if (sap.isEmpty && lines.isEmpty && pending.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text('No invoices or orders in $_month.',
            style: const TextStyle(fontSize: 12, color: kMuted)),
      );
    }
    Widget doc(String title, String dates, String figures, Widget pill) =>
        Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: kLine))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13)),
                    Text(dates,
                        style: const TextStyle(fontSize: 12, color: kMuted)),
                    Text(figures,
                        style: const TextStyle(fontSize: 12.5, color: kInk)),
                  ]),
            ),
            const SizedBox(width: 8),
            pill,
          ]),
        );
    return Column(children: [
      if (sap.isNotEmpty)
        for (final i in sap)
          doc(
            'Invoice ${i.invoiceNo}${i.company.isEmpty ? '' : ' · ${i.company}'}',
            '${shortDate(i.postingDate)}'
                '${i.dueDate.isEmpty ? '' : ' · due ${shortDate(i.dueDate)}'}',
            '${_m(i.total)} · paid ${_m(i.paid)} · '
                'balance ${_m(math.max(0, i.balance))}',
            i.isPaid
                ? StatusPill('Paid', tone: Tone.good)
                : i.daysLate(now) > 0
                    ? StatusPill('Overdue · ${i.daysLate(now)}d', tone: Tone.bad)
                    : StatusPill('Not due', tone: Tone.warn),
          )
      else
        for (final i in lines)
          doc('Invoice ${i.invoice}', shortDate(i.date),
              '${_m(i.amount)} · paid not known yet',
              StatusPill('Invoiced', tone: Tone.info)),
      for (final o in pending)
        doc(
            sapNumbersOf(o.raw).isEmpty ? 'Not in SAP yet' : sapNumbersOf(o.raw),
            'Placed ${shortDate(o.placedOn)}',
            _m(o.netTotal),
            StatusPill('Not invoiced')),
    ]);
  }

  Widget _totals(List<RepCustomerRow> list, _Data d) {
    final orders = list.fold<int>(0, (n, r) => n + r.orders.length);
    final ordered = list.fold<double>(0, (n, r) => n + r.ordered);
    final invoiced = list.fold<double>(0, (n, r) => n + r.invoiced);
    final paid = list.fold<double>(0, (n, r) => n + (_paidOf(r, d) ?? 0));
    final out = list.fold<double>(0, (n, r) => n + (r.outstanding ?? 0));
    final od = list.fold<double>(0, (n, r) => n + r.overdue);
    return Panel(
      color: const Color(0xFFF7F7F7),
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Total (${list.length})',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        _kv('Orders', '$orders'),
        _kv('Ordered', _m(ordered)),
        _kv('Invoiced', _m(invoiced)),
        _kv('Paid', _m(paid), valueColor: toneColor(Tone.good)),
        _kv('Outstanding', _m(out),
            note: od > 1 ? '${_m(od)} overdue' : null,
            noteColor: toneColor(Tone.bad)),
      ]),
    );
  }
}
