// A customer's invoices on the customer screen, and the PDFs made from them
// (14 Dec 2026).

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/sap_invoices.dart';
import 'package:manna_field_sales/pdf/invoice_pdf.dart';

Map<String, dynamic> inv(String no, String status, num balance,
        {String due = '2026-12-01',
        String posted = '2026-11-01',
        num? total}) =>
    {
      'name': 'Manna Treads-$no',
      'customer': 'Pioneer Tyres - Aluva',
      'invoice_no': no,
      'status': status,
      'balance': balance,
      'total': total ?? balance,
      'paid': (total ?? balance) - balance,
      'due_date': due,
      'posting_date': posted,
    };

const today = '2026-12-14';

void main() {
  statementGroups();
  test('days overdue count from the due date to today', () {
    expect(daysOverdue(inv('1', 'Open', 500, due: '2026-12-04'), today), 10);
  });

  test('an invoice due today or later is not overdue by any days', () {
    expect(daysOverdue(inv('1', 'Open', 500, due: today), today), 0);
    expect(daysOverdue(inv('1', 'Open', 500, due: '2026-12-30'), today), 0);
  });

  test('a paid invoice is never overdue, however old its due date', () {
    expect(daysOverdue(inv('1', 'Closed', 0, due: '2023-01-01'), today), 0);
  });

  test('an invoice with no due date is not called overdue', () {
    expect(daysOverdue(inv('1', 'Open', 500, due: ''), today), 0);
  });

  test('the overdue figure is only the overdue open balances', () {
    final rows = [
      inv('1', 'Open', 1000, due: '2026-11-01'),
      inv('2', 'Open', 300, due: '2026-12-30'),
      inv('3', 'Closed', 0, due: '2026-10-01'),
      inv('4', 'Open', 250.5, due: '2026-12-13'),
    ];
    expect(overdueOf(rows, today), 1250.5);
  });

  test('rupee rounding left on an invoice is not overdue money', () {
    expect(overdueOf([inv('1', 'Open', 0.4, due: '2026-01-01')], today), 0);
  });

  test('the customer screen lists what is owed first, oldest due at the top, '
      'then paid invoices newest first', () {
    final rows = invoicesForCustomerScreen([
      inv('paid-old', 'Closed', 0, posted: '2026-09-01'),
      inv('open-late', 'Open', 100, due: '2026-12-10'),
      inv('paid-new', 'Closed', 0, posted: '2026-11-20'),
      inv('open-early', 'Open', 100, due: '2023-06-22'),
    ]);
    expect(rows.map((r) => r['invoice_no']),
        ['open-early', 'open-late', 'paid-new', 'paid-old']);
  });

  test('a shared PDF is named for the invoice and the customer, '
      'with nothing WhatsApp could choke on', () {
    expect(invoicePdfFileName(inv('624', 'Open', 1)),
        'Invoice_624_Pioneer_Tyres_-_Aluva.pdf');
    expect(statementPdfFileName('Super Tyres/Yacob (Pkdy)'),
        'Statement_Super_Tyres_Yacob_Pkdy.pdf');
  });

  test('an invoice with no number still gets a usable file name', () {
    expect(invoicePdfFileName({'customer': 'A'}), 'Invoice_unknown_A.pdf');
    expect(statementPdfFileName('null'), 'Statement.pdf');
  });

  test('every invoice PDF says it is not the tax invoice', () {
    // The mirror holds no item lines; the GST invoice comes from SAP only.
    expect(kNotTaxInvoice, contains('not a tax invoice'));
  });

  test('an invoice PDF builds, open or paid, with non-Latin text in it',
      () async {
    final cust = {'name': 'C1', 'customer_name': 'Pioneer ടയേഴ്സ് ₹'};
    for (final i in [
      inv('624', 'Open', 7405, due: '2023-06-22'),
      inv('625', 'Closed', 0, total: 900),
    ]) {
      final bytes =
          await buildInvoicePdf(invoice: i, customer: cust, today: today);
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    }
  });

  test('a statement PDF builds with or without open invoices', () async {
    final cust = {
      'name': 'C1',
      'customer_name': 'Pioneer',
      'custom_credit_limit': 50000,
      'custom_outstanding_balance': 7405,
      'custom_outstanding_90_plus': 7405,
    };
    for (final rows in [
      [inv('624', 'Open', 7405, due: '2023-06-22')],
      <Map<String, dynamic>>[],
    ]) {
      final bytes =
          await buildStatementPdf(customer: cust, invoices: rows, today: today);
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    }
  });
}

void statementGroups() {
  test('the statement lists overdue invoices apart, longest overdue first',
      () {
    final rows = [
      inv('a', 'Open', 100, due: '2026-12-10'),
      inv('b', 'Open', 100, due: '2026-12-30'),
      inv('c', 'Open', 100, due: '2023-06-22'),
      inv('d', 'Closed', 0, due: '2023-01-01'),
    ];
    expect(overdueInvoices(rows, today).map((r) => r['invoice_no']), ['c', 'a']);
    expect(openNotYetDue(rows, today).map((r) => r['invoice_no']), ['b']);
  });

  test('an open invoice with no due date is open, never overdue', () {
    final rows = [inv('x', 'Open', 100, due: '')];
    expect(overdueInvoices(rows, today), isEmpty);
    expect(openNotYetDue(rows, today).length, 1);
  });
}
