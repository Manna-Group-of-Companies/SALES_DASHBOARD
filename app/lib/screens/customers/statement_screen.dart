// A customer's statement: what is owed, what is overdue, and every bill
// behind it, each one a PDF to share or download (the user, 14 Dec 2026:
// "show a statement and statement clicking time show the overdue invoice and
// share the invoice and download the pdf"; every invoice, not only the
// overdue ones, since 15 Dec 2026).
//
// Figures are SAP's, from the `SAP Invoice` mirror (core/sap_invoices.dart);
// the PDFs are built on the phone (pdf/invoice_pdf.dart). Who may open it
// needs no rule of its own: it is reached only from the rep's own customer
// (shared/fixtures/visibility.json), and ERPNext limits `SAP Invoice`
// through the customer link besides.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/credit.dart';
import 'package:manna_field_sales/core/sap_invoices.dart';
import 'package:manna_field_sales/core/utils.dart' show today;
import 'package:manna_field_sales/pdf/invoice_pdf.dart';

const _red = Color(0xFFC62828);
const _green = Color(0xFF2E7D32);
const _muted = Colors.black54;

class StatementScreen extends StatefulWidget {
  final Map<String, dynamic> customer;

  /// Already read by the card that opened this page, so the page shows the
  /// same figures the card did and opens with no wait.
  final List<Map<String, dynamic>> invoices;

  const StatementScreen({
    super.key,
    required this.customer,
    required this.invoices,
  });
  @override
  State<StatementScreen> createState() => _StatementScreenState();
}

class _StatementScreenState extends State<StatementScreen> {
  bool _busy = false;
  bool _showPaid = false;

  Map<String, dynamic> get c => widget.customer;

  Future<void> _deliver(
    Future<Uint8List> Function() build,
    String fileName,
    PdfAction action,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? err;
    try {
      err = await deliverPdf(await build(), fileName, action: action);
    } catch (e) {
      err = '$e';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not make the PDF: $err')));
    }
  }

  void _statement(PdfAction action) => _deliver(
    () => buildStatementPdf(
      customer: c,
      invoices: widget.invoices,
      today: today(),
    ),
    statementPdfFileName('${c['name'] ?? ''}'),
    action,
  );

  void _invoice(Map<String, dynamic> inv, PdfAction action) => _deliver(
    () => buildInvoicePdf(invoice: inv, customer: c, today: today()),
    invoicePdfFileName(inv),
    action,
  );

  Widget _figure(String label, String value, {Color? color, Color? bg}) =>
      Expanded(
        child: Card(
          color: bg,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(fontSize: 11, color: _muted),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _heading(String text, {Color? color}) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
    child: Text(
      text,
      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: color),
    ),
  );

  Widget _invoiceCard(Map<String, dynamic> inv, String now) {
    final open = invoiceOpen(inv);
    final late = daysOverdue(inv, now);
    final due = dmy(inv['due_date']);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: late > 0
          ? RoundedRectangleBorder(
              side: const BorderSide(color: Color(0xFFFFCDD2)),
              borderRadius: BorderRadius.circular(12),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Invoice ${inv['invoice_no'] ?? ''}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: open
                      ? Text(
                          inr((inv['balance'] as num?) ?? 0),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: late > 0 ? _red : null,
                          ),
                        )
                      : const Text(
                          'Paid',
                          style: TextStyle(
                            color: _green,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              [
                dmy(inv['posting_date']),
                'total ${inr((inv['total'] as num?) ?? 0)}',
                if (((inv['paid'] as num?) ?? 0) > 0)
                  'paid ${inr((inv['paid'] as num?) ?? 0)}',
              ].join(' · '),
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
            if (late > 0)
              Text(
                'Due $due · $late day${late == 1 ? '' : 's'} overdue',
                style: const TextStyle(
                  fontSize: 12,
                  color: _red,
                  fontWeight: FontWeight.w600,
                ),
              )
            else if (open && due.isNotEmpty)
              Text(
                'Due $due',
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
            // Every bill is offered as a PDF of its own, overdue, not yet due
            // or paid (the user, 15 Dec 2026: not just the statement - each
            // invoice downloadable from inside it). This replaces 14 Dec's
            // "only download the overdue invoice".
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _invoice(inv, PdfAction.download),
                  icon: const Icon(Icons.download, size: 18),
                  label: const Text('Download'),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: _green),
                  onPressed: _busy
                      ? null
                      : () => _invoice(inv, PdfAction.share),
                  icon: const Icon(Icons.share, size: 18),
                  label: const Text('Share'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = today();
    final rows = widget.invoices;
    final overdue = overdueInvoices(rows, now);
    final notDue = openNotYetDue(rows, now);
    final paid = invoicesForCustomerScreen(
      rows,
    ).where((r) => !invoiceOpen(r)).toList();
    final owed = toCollect(rows);
    final overdueSum = overdueOf(rows, now);
    final limit = agingOf(c).creditLimit;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Statement'),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(minHeight: 3),
              )
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
        children: [
          Text(
            '${c['customer_name'] ?? c['name']}',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          if (paymentTermsOf(c).isNotEmpty)
            Text(
              'Terms: ${paymentTermsOf(c)}',
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              _figure(
                'Outstanding',
                inr(owed),
                bg: owed > 0 ? const Color(0xFFFFF3E0) : null,
              ),
              _figure(
                'Overdue',
                inr(overdueSum),
                color: overdueSum > 0 ? _red : null,
                bg: overdueSum > 0 ? const Color(0xFFFFEBEE) : null,
              ),
              _figure('Credit Limit', limit > 0 ? inr(limit) : '—'),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _statement(PdfAction.download),
                  icon: const Icon(Icons.download),
                  label: const Text('Download statement'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: _green),
                  onPressed: _busy ? null : () => _statement(PdfAction.share),
                  icon: const Icon(Icons.share),
                  label: const Text('Share statement'),
                ),
              ),
            ],
          ),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 24),
              // What SAP sent, not "nothing owed": a customer the sync has
              // not matched has no rows either.
              child: Text(
                'No invoice from SAP for this customer.',
                textAlign: TextAlign.center,
                style: TextStyle(color: _muted),
              ),
            ),
          if (overdue.isNotEmpty) ...[
            _heading('Overdue invoices (${overdue.length})', color: _red),
            for (final r in overdue) _invoiceCard(r, now),
          ] else if (rows.isNotEmpty)
            _heading('Nothing overdue', color: _green),
          if (notDue.isNotEmpty) ...[
            _heading('Open, not yet due (${notDue.length})'),
            for (final r in notDue) _invoiceCard(r, now),
          ],
          if (paid.isNotEmpty) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => setState(() => _showPaid = !_showPaid),
              child: Text(
                _showPaid
                    ? 'Hide paid invoices'
                    : 'Show ${paid.length} paid invoice${paid.length == 1 ? '' : 's'}',
              ),
            ),
            if (_showPaid)
              for (final r in paid) _invoiceCard(r, now),
          ],
        ],
      ),
    );
  }
}
