// Reading quality and pattern out of an item name the way the dashboard does.
//
// The stock list's pickers have to offer exactly what the dashboard's Stock
// page offers, so the first cases are the page's own, from
// client/src/domain/__tests__/approvals.test.ts. The last group pins the two
// shapes where this reading and the phone's older `parseItemName` disagree —
// on both, the stock list follows the dashboard.

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/item_naming.dart';

void main() {
  group('the dashboard reading', () {
    test('grade, width and pattern are read from the documented shape', () {
      final p = parseItemNameAsDashboard(
          'TREAD RUBBER PRECURED  BLACK PEARL  130  VK  90');
      expect(p.quality, 'BLACK PEARL');
      expect(p.width, 130);
      expect(p.pattern, 'VK');
      expect(p.parsed, isTrue);
    });

    test('BLACK PEARL B is a quality of its own, not BLACK PEARL', () {
      expect(
          parseItemNameAsDashboard(
                  'TREAD RUBBER PRECURED BLACK PEARL B 174 MLG 120')
              .quality,
          'BLACK PEARL B');
    });

    test('mojibake in the master does not break the parse', () {
      expect(
          parseItemNameAsDashboard(
                  'TREAD RUBBER PRECURED BLACK PEARL 93Â€ RTS 99')
              .quality,
          'BLACK PEARL');
    });

    test('the longest prefix is stripped, so PRECURED is never a quality', () {
      expect(
          parseItemNameAsDashboard(
                  'TREAD RUBBER PRECURED BLACK PEARL 102 EA 60')
              .quality,
          'BLACK PEARL');
    });

    test('a name with no pattern keeps its quality but is not fully parsed',
        () {
      final p = parseItemNameAsDashboard('BONDING GUM 5');
      expect(p.quality, 'BONDING GUM');
      expect(p.pattern, '');
      expect(p.parsed, isFalse);
    });

    test('a name with no width gives nothing', () {
      final p = parseItemNameAsDashboard('BONDING GUM (DOMESTIC)');
      expect(p.quality, '');
      expect(p.width, isNull);
      expect(p.pattern, '');
    });

    test('a missing or blank name gives nothing, not a crash', () {
      for (final n in [null, '', '   ']) {
        final p = parseItemNameAsDashboard(n);
        expect(p.quality, '', reason: '$n');
        expect(p.pattern, '', reason: '$n');
      }
    });
  });

  group('the pickers', () {
    test('a name that gives no value adds no option, and never a blank one',
        () {
      expect(
          distinctOf([
            'TREAD RUBBER PRECURED BLACK PEARL 120 AJAX 69',
            'BONDING GUM 5',
          ], (p) => p.pattern),
          ['AJAX']);
    });

    test('each value is offered once, sorted', () {
      expect(
          distinctOf([
            'TREAD RUBBER PRECURED BLACK PEARL 130 VK 90',
            'TREAD RUBBER PRECURED BLACK PEARL 120 AJAX 69',
            'TREAD RUBBER PRECURED BLACK PEARL 124 VK 67',
          ], (p) => p.pattern),
          ['AJAX', 'VK']);
    });

    test('a picker with a single value is not worth offering', () {
      expect(worthOffering(const []), isFalse);
      expect(worthOffering(['BLACK PEARL']), isFalse);
      expect(worthOffering(['BLACK PEARL', 'BLACK PEARL B']), isTrue);
    });
  });

  group('where the dashboard and parseItemName disagree', () {
    test('a name that opens with its width offers no quality and no pattern',
        () {
      // The dashboard does not offer MSP from this name; parseItemName does.
      final p = parseItemNameAsDashboard('PCTR 240 MSP 133 MG');
      expect(p.quality, '');
      expect(p.pattern, '');
      expect(parseItemName('PCTR 240 MSP 133 MG').pattern, 'MSP');
    });

    test('the token after the width is the pattern, even a number', () {
      expect(parseItemNameAsDashboard('BLACK PEARL 130 90').pattern, '90');
      expect(parseItemName('BLACK PEARL 130 90').pattern, '');
    });
  });
}
