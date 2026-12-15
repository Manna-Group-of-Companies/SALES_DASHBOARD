// Every invoice on the Statement page can be downloaded or shared as a PDF of
// its own - overdue, not yet due and paid alike (the user, 15 Dec 2026: not
// just the statement; until then only an overdue bill had the buttons).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/screens/customers/statement_screen.dart';

Map<String, dynamic> _inv(String no, String status, num balance, String due) =>
    {
      'name': 'Manna Treads-$no',
      'customer': 'Pioneer Tyres - Aluva',
      'invoice_no': no,
      'status': status,
      'balance': balance,
      'total': 1000,
      'paid': 1000 - balance,
      'due_date': due,
      'posting_date': '2023-01-01',
    };

void main() {
  testWidgets('every invoice, paid or not, offers its own download and share', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: StatementScreen(
          customer: const {'name': 'Pioneer Tyres - Aluva'},
          invoices: [
            _inv('101', 'Open', 1000, '2023-02-01'), // overdue
            _inv('102', 'Open', 1000, '2099-12-31'), // open, not yet due
            _inv('103', 'Closed', 0, '2023-02-01'), // paid
          ],
        ),
      ),
    );

    // The paid ones are folded away until asked for.
    await tester.tap(find.text('Show 1 paid invoice'));
    await tester.pump();

    for (final no in ['101', '102', '103']) {
      expect(find.text('Invoice $no'), findsOneWidget);
    }
    expect(find.text('Download'), findsNWidgets(3));
    expect(find.text('Share'), findsNWidgets(3));
    // The whole statement is still offered too.
    expect(find.text('Download statement'), findsOneWidget);
  });
}
