import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/services/push_service.dart';

void main() {
  group('wantsPush', () {
    test('a sales manager and the GM are rung', () {
      expect(wantsPush(isGM: false, isManager: true, asksForItems: false), isTrue);
      expect(wantsPush(isGM: true, isManager: false, asksForItems: false), isTrue);
    });
    // 12 Dec 2026: the rep is told when their item request is made or
    // rejected.
    test('a rep who can ask for items is rung for the answer', () {
      expect(wantsPush(isGM: false, isManager: false, asksForItems: true), isTrue);
    });
    test('a login that is none of these is not', () {
      expect(wantsPush(isGM: false, isManager: false, asksForItems: false), isFalse);
    });
  });

  group('orderFromPush', () {
    test('reads the order of a new-order push', () {
      expect(orderFromPush({'kind': 'new_order', 'order': ' SAL-ORD-2026-00612 '}),
          'SAL-ORD-2026-00612');
    });
    test('ignores any other push, and one with no order', () {
      expect(orderFromPush({'kind': 'something_else', 'order': 'X'}), isNull);
      expect(orderFromPush({'kind': 'new_order', 'order': ''}), isNull);
      expect(orderFromPush({'kind': 'new_order'}), isNull);
      expect(orderFromPush(const {}), isNull);
    });
  });

  group('tapFromPush', () {
    test('a new order opens its review', () {
      final t = tapFromPush({'kind': 'new_order', 'order': 'SO-1'});
      expect(t, isA<OrderTap>().having((t) => t.order, 'order', 'SO-1'));
    });
    test('an item request to approve opens the approvals', () {
      final t = tapFromPush({'kind': 'item_request', 'request': 'IR-1', 'screen': 'approve'});
      expect(t, isA<ItemRequestTap>().having((t) => t.toApprove, 'toApprove', isTrue));
    });
    test("an answered item request opens the rep's own requests", () {
      final t = tapFromPush({'kind': 'item_request', 'request': 'IR-1', 'screen': 'mine'});
      expect(t, isA<ItemRequestTap>().having((t) => t.toApprove, 'toApprove', isFalse));
    });
    test("the accounts staff's push, or one with no request, opens nothing here", () {
      expect(tapFromPush({'kind': 'item_request', 'request': 'IR-1', 'screen': 'accounts'}), isNull);
      expect(tapFromPush({'kind': 'item_request', 'screen': 'mine'}), isNull);
      expect(tapFromPush({'kind': 'other'}), isNull);
    });
  });

  group('pushPayload', () {
    test('reads the data a foreground notification kept', () {
      expect(pushPayload('{"kind":"item_request","request":"IR-1","screen":"mine"}'),
          {'kind': 'item_request', 'request': 'IR-1', 'screen': 'mine'});
    });
    test('reads an older build\'s bare order name as a new order', () {
      expect(pushPayload('SO-9'), {'kind': 'new_order', 'order': 'SO-9'});
      expect(pushPayload(null), {'kind': 'new_order', 'order': ''});
    });
  });
}
