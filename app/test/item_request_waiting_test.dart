// The count on the way in to item requests: what waits on this login, as the
// dashboard's menu counts it (17 Nov 2026). The first three are the
// dashboard's own cases (client/src/domain/__tests__/itemRequestFlow.test.ts).

import 'package:flutter_test/flutter_test.dart';
import 'package:manna_field_sales/core/item_request.dart';

ItemRequest _row(Object? status, {bool canApprove = false}) =>
    ItemRequest.fromJson({'status': status, 'can_approve': canApprove ? 1 : 0});

void main() {
  final rows = [
    _row('Pending Manager', canApprove: true),
    _row('Pending Manager'),
    _row('Pending'),
    _row('Pending'),
    _row('Done'),
  ];

  test('the accountant is shown what a manager has approved and he has not answered', () {
    expect(itemRequestsWaitingOn('accounts_staff', rows), 2);
  });

  test('a manager is shown only what is waiting for their own approval', () {
    expect(itemRequestsWaitingOn('sales_manager', rows), 1);
    expect(itemRequestsWaitingOn('general_manager', rows), 1);
  });

  test('HR only reads the list, so nothing waits on them', () {
    expect(itemRequestsWaitingOn('hr', rows), 0);
    expect(itemRequestsWaitingOn(null, rows), 0);
  });

  test('a rep follows their own requests, so nothing waits on them', () {
    expect(itemRequestsWaitingOn('rep', rows), 0);
  });

  // The Manager screen's count read can_approve alone until 3 Dec 2026.
  test('a request past the manager never waits on one, whatever the server flags', () {
    final decided = [
      _row('Pending', canApprove: true),
      _row('Done', canApprove: true),
      _row('Rejected', canApprove: true),
    ];
    expect(itemRequestsWaitingOn('sales_manager', decided), 0);
    expect(itemRequestsWaitingOn('general_manager', decided), 0);
  });

  test('a status unset or unknown to this build waits with the manager, as the dashboard reads it', () {
    final odd = [
      _row(null, canApprove: true),
      _row('', canApprove: true),
      _row('null', canApprove: true),
      _row('Something New', canApprove: true),
    ];
    expect(itemRequestsWaitingOn('general_manager', odd), 4);
    expect(itemRequestsWaitingOn('accounts_staff', odd), 0);
  });
}
