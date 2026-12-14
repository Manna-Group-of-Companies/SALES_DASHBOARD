// What a rep has to collect: Manna Treads' A/R invoices, as SAP holds them.
//
// The user, 27 Nov 2026: once Manna invoices, the Collections page shows the
// amount to collect. The figures are SAP's own: B1iF's invoices package
// mirrors every open invoice (and this year's closed ones) into the
// `SAP Invoice` doctype, and its payments package mirrors incoming payments
// into `SAP Payment` (sap-b1if/erpnext/manna_sap_invoices.py, _payments.py).
// `balance` is SAP's total less SAP's paid, worked out by the sync; this file
// only adds rows up and dates them - it never recomputes a balance.

double _num(dynamic v) {
  if (v is num) return v.toDouble();
  return double.tryParse('${v ?? ''}') ?? 0;
}

String _text(dynamic v) {
  final s = '${v ?? ''}'.trim();
  return s == 'null' ? '' : s;
}

/// An invoice still owing money: SAP says Open and something is left on it.
/// A balance under a rupee is SAP's rounding, not money to chase.
bool invoiceOpen(Map<String, dynamic> inv) =>
    _text(inv['status']) == 'Open' && _num(inv['balance']) >= 1;

/// The amount to collect across [invoices]: the open balances, summed.
double toCollect(Iterable<Map<String, dynamic>> invoices) {
  final sum = invoices
      .where(invoiceOpen)
      .fold<double>(0, (t, inv) => t + _num(inv['balance']));
  return double.parse(sum.toStringAsFixed(2));
}

/// Past its due date with money still on it, on [today] (`YYYY-MM-DD`).
/// An invoice with no due date is not called overdue: there is no date to be
/// past, and a red figure nobody can explain is worse than none.
bool invoiceOverdue(Map<String, dynamic> inv, String today) {
  final due = _text(inv['due_date']);
  if (!invoiceOpen(inv) || due.length < 10) return false;
  return due.substring(0, 10).compareTo(today.substring(0, 10)) < 0;
}

/// Open invoices, the longest overdue first - the order a rep should chase.
List<Map<String, dynamic>> openInvoicesByDue(
        Iterable<Map<String, dynamic>> invoices) =>
    invoices.where(invoiceOpen).toList()
      ..sort((a, b) =>
          _text(a['due_date']).compareTo(_text(b['due_date'])));

/// `2026-11-23` -> `23-11-2026`; anything else as it came.
String dmy(dynamic iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(_text(iso));
  return m == null ? _text(iso) : '${m[3]}-${m[2]}-${m[1]}';
}

/// Whole days [inv] is past its due date on [today]; 0 when it is not overdue.
int daysOverdue(Map<String, dynamic> inv, String today) {
  if (!invoiceOverdue(inv, today)) return 0;
  final due = DateTime.tryParse(_text(inv['due_date']).substring(0, 10));
  final now = DateTime.tryParse(today.substring(0, 10));
  if (due == null || now == null) return 0;
  final d = now.difference(due).inDays;
  return d < 0 ? 0 : d;
}

/// What is overdue across [invoices] on [today]: the overdue open balances,
/// summed. Read from the invoices themselves, so it always agrees with the
/// list it sits above.
double overdueOf(Iterable<Map<String, dynamic>> invoices, String today) {
  final sum = invoices
      .where((inv) => invoiceOverdue(inv, today))
      .fold<double>(0, (t, inv) => t + _num(inv['balance']));
  return double.parse(sum.toStringAsFixed(2));
}

/// A customer's invoices the way the customer screen lists them: what is
/// still owed first, oldest due at the top, then the paid ones newest first.
/// A rep opening the screen to chase money should not scroll past paid bills.
List<Map<String, dynamic>> invoicesForCustomerScreen(
    Iterable<Map<String, dynamic>> invoices) {
  final open = openInvoicesByDue(invoices);
  final rest = invoices.where((inv) => !invoiceOpen(inv)).toList()
    ..sort((a, b) =>
        _text(b['posting_date']).compareTo(_text(a['posting_date'])));
  return [...open, ...rest];
}

String _fileSafe(String s) => s
    .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
    .replaceAll(RegExp(r'_+'), '_')
    .replaceAll(RegExp(r'^_|_$'), '');

/// The file name a bill is shared under: `Invoice_<no>_<customer>.pdf`, with
/// anything a phone's file system or WhatsApp might choke on replaced.
String invoicePdfFileName(Map<String, dynamic> inv) {
  final no = _fileSafe(_text(inv['invoice_no']));
  final cust = _fileSafe(_text(inv['customer']));
  return 'Invoice_${no.isEmpty ? 'unknown' : no}${cust.isEmpty ? '' : '_$cust'}.pdf';
}

/// The file name a customer's statement is shared under.
String statementPdfFileName(String customer) {
  final cust = _fileSafe(customer.trim() == 'null' ? '' : customer);
  return 'Statement${cust.isEmpty ? '' : '_$cust'}.pdf';
}

/// The invoices past their due date with money on them, the longest overdue
/// first - what the Statement page puts at the top for the rep to chase.
List<Map<String, dynamic>> overdueInvoices(
        Iterable<Map<String, dynamic>> invoices, String today) =>
    openInvoicesByDue(invoices)
        .where((inv) => invoiceOverdue(inv, today))
        .toList();

/// Open invoices not yet past their due date (or with none), soonest due
/// first.
List<Map<String, dynamic>> openNotYetDue(
        Iterable<Map<String, dynamic>> invoices, String today) =>
    openInvoicesByDue(invoices)
        .where((inv) => !invoiceOverdue(inv, today))
        .toList();
