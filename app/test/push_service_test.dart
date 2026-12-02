import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/services/push_service.dart';

void main() {
  group('wantsOrderPush', () {
    test('a sales manager and the GM are rung', () {
      expect(wantsOrderPush(isGM: false, isManager: true), isTrue);
      expect(wantsOrderPush(isGM: true, isManager: false), isTrue);
    });
    test('a rep is not', () {
      expect(wantsOrderPush(isGM: false, isManager: false), isFalse);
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
}
