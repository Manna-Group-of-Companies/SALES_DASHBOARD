// A customer's SAP invoices as PDFs a rep can open or share on WhatsApp
// (the user, 12-14 Dec 2026: "show the outstanding, overdue, invoices bills
// download in pdf").
//
// Built on the phone from the `SAP Invoice` mirror, never from SAP itself:
// the app does not reach SAP. That mirror holds each invoice's header only -
// number, dates, total, paid, balance, status - and no item lines, so these
// are statements of what is owed, NOT the GST tax invoice. Every page says
// so: a document a customer might file as a tax invoice must come from SAP.

import 'dart:io';
import 'dart:typed_data';

import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'package:manna_field_sales/core/constants.dart';
import 'package:manna_field_sales/core/credit.dart';
import 'package:manna_field_sales/core/sap_invoices.dart';

const String kNotTaxInvoice =
    'Account statement from Manna Treads SAP records. This is not a tax '
    'invoice; the GST invoice is issued separately.';

// The built-in font is Latin-1 only; anything else throws during layout.
String _safe(dynamic v) {
  final t = '${v ?? ''}'.replaceAll('₹', 'Rs ').trim();
  return (t == 'null' ? '' : t).replaceAll(RegExp(r'[^\x20-\x7E\n]'), '');
}

double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

String _rs(num v) => 'Rs ${inr(v).replaceAll('₹', '')}';

pw.TextStyle _s(double size, {bool b = false, PdfColor? c}) => pw.TextStyle(
    fontSize: size,
    fontWeight: b ? pw.FontWeight.bold : pw.FontWeight.normal,
    color: c);

const _red = PdfColor.fromInt(0xFFC62828);
const _grey = PdfColor.fromInt(0xFF666666);

pw.Widget _letterhead(String title) => pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(kCoName, style: _s(16, b: true)),
        pw.Text(_safe(kCoAddress), style: _s(9)),
        pw.Text('GSTIN: $kCoGST', style: _s(9)),
        pw.SizedBox(height: 10),
        pw.Text(title, style: _s(13, b: true)),
        pw.Divider(),
      ],
    );

pw.Widget _customerBlock(Map<String, dynamic> customer, String today) =>
    pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Expanded(
          child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('To', style: _s(9, c: _grey)),
                pw.Text(_safe(customer['customer_name'] ?? customer['name']),
                    style: _s(11, b: true)),
              ]),
        ),
        pw.Text('Date: ${dmy(today)}', style: _s(9)),
      ],
    );

pw.Widget _footer() => pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.SizedBox(height: 14),
        pw.Text('Pay to', style: _s(10, b: true)),
        pw.Text('Bank: $kBankName, $kBankBranch', style: _s(9)),
        pw.Text('A/C No: $kBankAcc   IFSC: $kBankIFSC', style: _s(9)),
        pw.Text('UPI: $kUpiVpa', style: _s(9)),
        pw.SizedBox(height: 10),
        pw.Text(kNotTaxInvoice, style: _s(8, c: _grey)),
      ],
    );

pw.Widget _kv(String k, String v, {bool bold = false, PdfColor? c}) =>
    pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 3),
      child: pw.Row(children: [
        pw.SizedBox(width: 130, child: pw.Text(k, style: _s(10, c: _grey))),
        pw.Text(v, style: _s(10, b: bold, c: c)),
      ]),
    );

/// One bill: what this invoice was for, what was paid and what is left.
Future<Uint8List> buildInvoicePdf({
  required Map<String, dynamic> invoice,
  required Map<String, dynamic> customer,
  required String today,
}) {
  final late = daysOverdue(invoice, today);
  final open = invoiceOpen(invoice);
  final doc = pw.Document();
  doc.addPage(pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(32),
    build: (_) => pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        _letterhead('INVOICE ${_safe(invoice['invoice_no'])} - PAYMENT STATUS'),
        _customerBlock(customer, today),
        pw.SizedBox(height: 14),
        _kv('Invoice No', _safe(invoice['invoice_no']), bold: true),
        _kv('Invoice Date', dmy(invoice['posting_date'])),
        _kv('Due Date', dmy(invoice['due_date']).isEmpty ? '-' : dmy(invoice['due_date'])),
        _kv('Invoice Total', _rs(_n(invoice['total']))),
        _kv('Paid', _rs(_n(invoice['paid']))),
        _kv('Balance Due', open ? _rs(_n(invoice['balance'])) : 'Nil - paid',
            bold: true, c: late > 0 ? _red : null),
        if (late > 0)
          _kv('Overdue', '$late day${late == 1 ? '' : 's'} past due date',
              bold: true, c: _red),
        _footer(),
      ],
    ),
  ));
  return doc.save();
}

/// The customer's statement: every open invoice, what is overdue, and the
/// ageing and limit as the credit sync wrote them on the customer.
Future<Uint8List> buildStatementPdf({
  required Map<String, dynamic> customer,
  required List<Map<String, dynamic>> invoices,
  required String today,
}) {
  final open = openInvoicesByDue(invoices);
  final a = agingOf(customer);
  final doc = pw.Document();
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(32),
    build: (_) => [
      _letterhead('STATEMENT OF OUTSTANDING'),
      _customerBlock(customer, today),
      pw.SizedBox(height: 12),
      _kv('Outstanding', _rs(toCollect(open)), bold: true),
      _kv('Overdue', _rs(overdueOf(open, today)),
          bold: true, c: overdueOf(open, today) > 0 ? _red : null),
      if (a.creditLimit > 0) _kv('Credit Limit', _rs(a.creditLimit)),
      if (paymentTermsOf(customer).isNotEmpty)
        _kv('Payment Terms', _safe(paymentTermsOf(customer))),
      if (a.bucketsKnown) ...[
        pw.SizedBox(height: 6),
        pw.Text('Ageing', style: _s(10, b: true)),
        pw.Row(children: [
          for (final b in a.buckets)
            pw.Expanded(
              child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(b.label, style: _s(8, c: _grey)),
                    pw.Text(_rs(b.amount),
                        style: _s(10, b: true, c: b.overdue ? _red : null)),
                  ]),
            ),
        ]),
      ],
      pw.SizedBox(height: 12),
      if (open.isEmpty)
        pw.Text('No open invoices.', style: _s(10))
      else
        pw.TableHelper.fromTextArray(
          headerStyle: _s(9, b: true),
          cellStyle: _s(9),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
          cellAlignments: {
            3: pw.Alignment.centerRight,
            4: pw.Alignment.centerRight,
            5: pw.Alignment.centerRight,
          },
          headers: ['Invoice', 'Date', 'Due', 'Total', 'Balance', 'Days overdue'],
          data: [
            for (final inv in open)
              [
                _safe(inv['invoice_no']),
                dmy(inv['posting_date']),
                dmy(inv['due_date']),
                _rs(_n(inv['total'])),
                _rs(_n(inv['balance'])),
                daysOverdue(inv, today) > 0 ? '${daysOverdue(inv, today)}' : '-',
              ],
          ],
        ),
      _footer(),
    ],
  ));
  return doc.save();
}

/// What the rep asked to do with a PDF.
enum PdfAction {
  /// The share sheet: WhatsApp, mail and the rest.
  share,

  /// Android's print screen, whose "Save as PDF" puts the file where the rep
  /// chooses - Downloads by default. The app holds no storage permission and
  /// needs none this way.
  download,
}

/// Hands [bytes] on as [fileName]. A download that the print screen cannot
/// show (no print service on the phone) falls back to opening the file in
/// the phone's own PDF viewer, which can save it too. Returns an error
/// message, or null.
Future<String?> deliverPdf(Uint8List bytes, String fileName,
    {required PdfAction action}) async {
  try {
    if (action == PdfAction.share) {
      await Printing.sharePdf(bytes: bytes, filename: fileName);
      return null;
    }
    // False from layoutPdf is the rep pressing back, not a failure: only an
    // exception falls through to the viewer.
    try {
      await Printing.layoutPdf(name: fileName, onLayout: (_) async => bytes);
      return null;
    } catch (_) {}
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/$fileName';
    await File(path).writeAsBytes(bytes, flush: true);
    final res = await OpenFilex.open(path, type: 'application/pdf');
    if (res.type != ResultType.done) {
      await Printing.sharePdf(bytes: bytes, filename: fileName);
    }
    return null;
  } catch (e) {
    return '$e';
  }
}
