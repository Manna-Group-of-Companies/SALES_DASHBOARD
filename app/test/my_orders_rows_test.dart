import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/my_orders_rows.dart';
import 'package:manna_field_sales/services/pending_orders.dart';

PendingOrder _draft(String id, DateTime at,
        {bool lead = false, bool refused = false, String? error}) =>
    PendingOrder(
      id: id,
      customer: lead ? 'CRM-LEAD-2026-01921' : 'Calicut Tyres',
      customerName: lead ? 'M.r.j.tyres,payyavoor' : 'Calicut Tyres',
      deliveryDate: '2026-12-05',
      items: const [
        {'item_code': 'X', 'qty': 2, 'rate': 1500},
      ],
      salesPerson: 'Prashanth',
      savedAt: at,
      isLead: lead,
      refused: refused,
      lastError: error,
    );

void main() {
  final server = [
    {'name': 'LO-00013', 'is_lead': true, 'transaction_date': '2026-12-03'},
    {'name': 'SAL-ORD-2026-00190', 'transaction_date': '2026-12-03'},
  ];

  // 4 Dec 2026: a lead order kept on the phone said "saved — sending for
  // approval" and then appeared only under Unsent orders; the rep looked in
  // My Orders, found nothing and took it for lost.
  test('an order still on the phone is listed in My Orders', () {
    final rows = withPhoneRows(
        server, [_draft('local-1', DateTime(2026, 12, 4, 10), lead: true)]);
    expect(rows.length, 3);
    final mine = rows.first;
    expect(mine['is_unsent'], true);
    expect(mine['is_lead'], true);
    expect(mine['customer'], 'M.r.j.tyres,payyavoor');
    expect(mine['transaction_date'], '2026-12-04');
    expect(mine['grand_total'], 3000);
  });

  test('the phone\'s orders come first, newest first, before the server\'s',
      () {
    final rows = withPhoneRows(server, [
      _draft('old', DateTime(2026, 12, 1)),
      _draft('new', DateTime(2026, 12, 4)),
    ]);
    expect([for (final r in rows) r['name']],
        ['new', 'old', 'LO-00013', 'SAL-ORD-2026-00190']);
  });

  test('a refused order says so, with the reason it was given', () {
    final row = unsentOrderRow(_draft('x', DateTime(2026, 12, 4),
        lead: true, refused: true, error: 'No delivery route is set'));
    expect(row['refused'], true);
    expect(row['last_error'], 'No delivery route is set');
  });

  test('lead orders that could not be read are said to be missing, on top',
      () {
    final rows = withPhoneRows(server, const [], leadOrdersUnread: true);
    expect(rows.first['is_notice'], true);
    expect(rows.first['notice'], kLeadOrdersUnread);
    expect(rows.length, 3);
  });

  test('with nothing on the phone the server\'s list is untouched', () {
    expect(withPhoneRows(server, const []), server);
  });
}
