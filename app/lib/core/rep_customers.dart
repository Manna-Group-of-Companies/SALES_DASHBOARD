// One rep's customers for a month, as Team Targets shows them when a rep is
// opened, and the per-rep Orders, Paid and Status beside each target.
//
// The dashboard's twin is client/src/features/targets/repCustomers.ts (and
// the Paid and Status columns of TargetsPage.tsx). Put on the phone on
// 3 Dec 2026 so a manager or the GM sees here what the website shows them.
//
// Display only: nothing here decides money, approval or stock. It joins what
// already exists - the customers assigned to the rep, with what SAP says they
// owe today; the orders the rep placed in the month, before GST; the order
// lines SAP invoiced in the month, from `manna_sales_targets`; and SAP's own
// invoices with what was paid against each, once the SAP sync writes
// `SAP Invoice` rows.

import 'dart:math' as math;

import 'package:manna_field_sales/core/credit.dart';
import 'package:manna_field_sales/core/sales_target.dart';
import 'package:manna_field_sales/core/visibility.dart' show kFieldCustomerOwner;

double _num(Object? v) =>
    v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

/// A field as text, with an unset one - null, '' or the string 'null' - all
/// reading as ''.
String _str(Object? v) {
  final s = '${v ?? ''}'.trim();
  return s == 'null' ? '' : s;
}

String _day(Object? v) {
  final s = _str(v);
  return s.length >= 10 ? s.substring(0, 10) : s;
}

/// A rupee left on an invoice is rounding, not money owed (the dashboard's
/// OVERDUE_TOLERANCE, and [kOverdueTolerance] here).
const double _kRounding = 1;

// ------------------------------------------------------------- the list ---

/// A rep's orders in a month: how many, and their value before GST.
class RepMonthTotals {
  int orders = 0;
  double ordered = 0;
}

/// Each rep's orders, from Sales Order rows carrying `custom_sales_person`
/// and `net_total`. An order with no rep on it is nobody's and is not counted.
Map<String, RepMonthTotals> monthTotalsByRep(Iterable<Map> rows) {
  final by = <String, RepMonthTotals>{};
  for (final r in rows) {
    final rep = _str(r['custom_sales_person']);
    if (rep.isEmpty) continue;
    final t = by.putIfAbsent(rep, RepMonthTotals.new);
    t.orders += 1;
    t.ordered += _num(r['net_total']);
  }
  return by;
}

/// What each rep's customers have paid against their SAP invoices, added up
/// as the dashboard's Paid column adds it: every invoice the sync holds for
/// a customer assigned to the rep today.
///
/// Null when there are no SAP invoices at all, so the column reads "—"
/// rather than a row of zeros that nobody counted.
Map<String, double>? paidByRep(
    Iterable<Map> customers, Iterable<SapInvoice> invoices) {
  if (invoices.isEmpty) return null;
  final repOf = {
    for (final c in customers) _str(c['name']): _str(c[kFieldCustomerOwner])
  };
  final by = <String, double>{};
  for (final i in invoices) {
    final rep = repOf[i.customer] ?? '';
    if (rep.isEmpty) continue;
    by[rep] = (by[rep] ?? 0) + i.paid;
  }
  return by;
}

enum RepPayStatus { overdue, notDue, fullyPaid }

/// A rep's payment status, from what their customers owe SAP today.
RepPayStatus repPayStatus(TargetRow r) => r.overdue > _kRounding
    ? RepPayStatus.overdue
    : r.outstanding > _kRounding
        ? RepPayStatus.notDue
        : RepPayStatus.fullyPaid;

String repPayStatusLabel(RepPayStatus s) => switch (s) {
      RepPayStatus.overdue => 'Overdue',
      RepPayStatus.notDue => 'Not due',
      RepPayStatus.fullyPaid => 'Fully paid',
    };

// ------------------------------------------------------- one rep opened ---

/// One order the rep placed in the month.
class RepMonthOrder {
  final String id;
  final String customer;
  final String customerName;
  final String placedOn;
  final double netTotal;
  final String sapInvoice;

  /// The row as read, for `sapNumbersOf`.
  final Map raw;

  const RepMonthOrder({
    required this.id,
    required this.customer,
    required this.customerName,
    required this.placedOn,
    required this.netTotal,
    this.sapInvoice = '',
    this.raw = const {},
  });

  factory RepMonthOrder.fromJson(Map r) {
    final customer = _str(r['customer']);
    final name = _str(r['customer_name']);
    return RepMonthOrder(
      id: _str(r['name']),
      customer: customer,
      customerName: name.isEmpty ? customer : name,
      placedOn: _day(r['transaction_date']),
      netTotal: _num(r['net_total']),
      sapInvoice: _str(r['custom_sap_invoice']),
      raw: r,
    );
  }

  bool get invoiced => sapInvoice.isNotEmpty;
}

/// The `SAP Invoice` fields read. If the sync ends up using other names,
/// change these and [SapInvoice.fromJson] only.
const List<String> kSapInvoiceFields = [
  'customer',
  'company',
  'invoice_no',
  'posting_date',
  'due_date',
  'total',
  'paid',
  'balance',
  'status',
];

/// One SAP A/R invoice, with what has been paid against it.
class SapInvoice {
  final String customer;
  final String company;
  final String invoiceNo;
  final String postingDate;
  final String dueDate;
  final double total;
  final double paid;
  final double balance;

  /// SAP's DocumentStatus as the sync wrote it: Open / Closed.
  final String status;

  const SapInvoice({
    required this.customer,
    this.company = '',
    required this.invoiceNo,
    required this.postingDate,
    this.dueDate = '',
    required this.total,
    required this.paid,
    required this.balance,
    this.status = '',
  });

  factory SapInvoice.fromJson(Map r) {
    final total = _num(r['total']);
    final paid = _num(r['paid']);
    return SapInvoice(
      customer: _str(r['customer']),
      company: _str(r['company']),
      invoiceNo: _str(r['invoice_no']),
      postingDate: _day(r['posting_date']),
      dueDate: _day(r['due_date']),
      total: total,
      paid: paid,
      // A sync that leaves balance out still gives one.
      balance: r['balance'] != null ? _num(r['balance']) : total - paid,
      status: _str(r['status']),
    );
  }

  /// Settled, give or take a rupee of rounding.
  bool get isPaid => balance <= _kRounding;

  /// Whole days past the due date on [today] (`yyyy-MM-dd`); 0 when paid,
  /// not due, or no due date is known.
  int daysLate(String today) {
    if (isPaid || dueDate.isEmpty || dueDate.compareTo(today) >= 0) return 0;
    final due = DateTime.tryParse(dueDate);
    final now = DateTime.tryParse(today);
    if (due == null || now == null) return 0;
    return math.max(0, now.difference(due).inDays);
  }
}

/// One SAP invoice in the month, its invoiced lines added up.
class InvoiceDoc {
  final String invoice;
  final String date;
  final List<String> orders = [];
  double amount = 0;
  InvoiceDoc(this.invoice, this.date);
}

class RepCustomerRow {
  /// The Customer's name (id); '' for one only known from an invoice line.
  final String id;
  final String name;

  /// Assigned to the rep today. False for one that came in only through an
  /// order or an invoice line, whose credit figures were therefore not read.
  final bool assigned;
  final String paymentTerms;
  final List<RepMonthOrder> orders = [];
  double ordered = 0;
  String lastOrder = '';
  final List<InvoiceDoc> invoices = [];
  double invoiced = 0;

  /// Null when the customer is not assigned to the rep, so not loaded.
  final double? outstanding;
  final double overdue;
  final int overdueDays;

  RepCustomerRow({
    required this.id,
    required this.name,
    required this.assigned,
    this.paymentTerms = '',
    required this.outstanding,
    this.overdue = 0,
    this.overdueDays = 0,
  });

  /// Ordered in the month and not invoiced yet, before GST.
  double get notInvoiced =>
      orders.where((o) => !o.invoiced).fold(0.0, (n, o) => n + o.netTotal);

  /// Orders in the month that no SAP invoice covers yet.
  List<RepMonthOrder> get pendingOrders {
    final invoicedOrders = {for (final i in invoices) ...i.orders};
    return orders
        .where((o) => !o.invoiced && !invoicedOrders.contains(o.id))
        .toList();
  }
}

enum CustomerPayStatus { overdue, owes, clear, unknown }

CustomerPayStatus statusOf(RepCustomerRow r) {
  final out = r.outstanding;
  if (out == null) return CustomerPayStatus.unknown;
  if (r.overdue > _kRounding) return CustomerPayStatus.overdue;
  if (out > _kRounding) return CustomerPayStatus.owes;
  return CustomerPayStatus.clear;
}

String statusLabelOf(RepCustomerRow r) => switch (statusOf(r)) {
      CustomerPayStatus.overdue =>
        r.overdueDays > 0 ? 'Overdue ${r.overdueDays}d' : 'Overdue',
      CustomerPayStatus.owes => 'Not due',
      CustomerPayStatus.clear => 'Fully paid',
      CustomerPayStatus.unknown => 'Not assigned',
    };

String _key(String s) => s.trim().toLowerCase();

/// The rep's customers with the month's orders and invoiced lines put under
/// each, most active first.
///
/// [customers] are Customer rows with the credit fields ([kOutstandingFields])
/// and `custom_payment_terms`.
List<RepCustomerRow> buildRepCustomers(
  Iterable<Map<String, dynamic>> customers,
  Iterable<RepMonthOrder> orders,
  Iterable<InvoicedLine> lines,
) {
  final rows = <RepCustomerRow>[];
  final byId = <String, RepCustomerRow>{};
  // For invoice lines only, which carry a name and no id. The first customer
  // of a name keeps it: two customers of one name are still two rows.
  final byName = <String, RepCustomerRow>{};

  RepCustomerRow add(RepCustomerRow row) {
    rows.add(row);
    if (row.id.isNotEmpty) byId[row.id] = row;
    byName.putIfAbsent(_key(row.name), () => row);
    return row;
  }

  for (final c in customers) {
    final id = _str(c['name']);
    final name = _str(c['customer_name']);
    add(RepCustomerRow(
      id: id,
      name: name.isEmpty ? id : name,
      assigned: true,
      paymentTerms: _str(c[kFieldPaymentTerms]),
      // Through credit.dart, which knows the stored total wins over the
      // buckets - the same figure the customer's own page shows.
      outstanding: agingOf(c).total,
      overdue: _num(c[kFieldOverduePastTerms]),
      overdueDays: math.max(0, _num(c[kFieldOverdueDays]).round()),
    ));
  }

  RepCustomerRow blank(String id, String name) => add(
      RepCustomerRow(id: id, name: name, assigned: false, outstanding: null));

  final orderCustomer = <String, RepCustomerRow>{};
  for (final o in orders) {
    // An order names its customer exactly: matched by name it landed under a
    // different customer of the same name (11 Nov 2026, Drona Tyres and its
    // demo copy). Only an order with no customer id falls back to the name.
    final row = byId[o.customer] ??
        (o.customer.isNotEmpty
            ? blank(o.customer, o.customerName)
            : (byName[_key(o.customerName)] ?? blank('', o.customerName)));
    row.orders.add(o);
    row.ordered += o.netTotal;
    if (row.lastOrder.isEmpty || o.placedOn.compareTo(row.lastOrder) > 0) {
      row.lastOrder = o.placedOn;
    }
    orderCustomer[o.id] = row;
  }

  for (final l in lines) {
    // Lines name the customer only; the order, when it was placed this
    // month, pins the exact one.
    final row = orderCustomer[l.order] ??
        byName[_key(l.customerName)] ??
        blank('', l.customerName);
    var inv = row.invoices.where((d) => d.invoice == l.invoice).firstOrNull;
    if (inv == null) {
      inv = InvoiceDoc(l.invoice, l.invoiceDate);
      row.invoices.add(inv);
    }
    if (!inv.orders.contains(l.order)) inv.orders.add(l.order);
    inv.amount += l.amount;
    row.invoiced += l.amount;
  }

  // Most active first: invoiced, then ordered, then what they owe.
  rows.sort((a, b) {
    var c = b.invoiced.compareTo(a.invoiced);
    if (c != 0) return c;
    c = b.ordered.compareTo(a.ordered);
    if (c != 0) return c;
    c = (b.outstanding ?? 0).compareTo(a.outstanding ?? 0);
    if (c != 0) return c;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return rows;
}

/// The first and last day of a target month, `yyyy-MM-dd`; [monthIdx] 0-11.
({String from, String to}) monthRange(int year, int monthIdx) {
  String two(int v) => v.toString().padLeft(2, '0');
  final last = DateTime(year, monthIdx + 2, 0).day;
  return (
    from: '$year-${two(monthIdx + 1)}-01',
    to: '$year-${two(monthIdx + 1)}-${two(last)}',
  );
}
