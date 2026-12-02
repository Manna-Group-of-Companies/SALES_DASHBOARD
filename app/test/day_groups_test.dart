// The GM's Follow-up lists orders under the day they were placed (asked for
// on 2 Dec 2026, "show datewise orders").

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/day_groups.dart';

void main() {
  List<String> daysOf(List<DayGroup<Map<String, String?>>> g) =>
      [for (final x in g) x.day];
  List<List<String?>> namesOf(List<DayGroup<Map<String, String?>>> g) =>
      [for (final x in g) [for (final o in x.items) o['name']]];

  group('orders under the day they were placed', () {
    test('newest day first, each order under its own day', () {
      final g = groupByDay([
        {'name': 'A', 'date': '2026-11-30'},
        {'name': 'B', 'date': '2026-12-02'},
        {'name': 'C', 'date': '2026-12-01'},
        {'name': 'D', 'date': '2026-12-02'},
      ], (o) => o['date']);
      expect(daysOf(g), ['2026-12-02', '2026-12-01', '2026-11-30']);
      expect(namesOf(g), [['B', 'D'], ['C'], ['A']]);
    });

    test('within a day the list keeps the order it came in, most pressing first',
        () {
      final g = groupByDay([
        {'name': 'answered', 'date': '2026-12-02'},
        {'name': 'overdue', 'date': '2026-12-02'},
        {'name': 'open', 'date': '2026-12-02'},
      ], (o) => o['date']);
      expect(namesOf(g), [['answered', 'overdue', 'open']]);
    });

    test('a date with a time groups with the plain date of that day', () {
      final g = groupByDay([
        {'name': 'A', 'date': '2026-12-02 10:15:00'},
        {'name': 'B', 'date': '2026-12-02'},
      ], (o) => o['date']);
      expect(daysOf(g), ['2026-12-02']);
      expect(namesOf(g), [['A', 'B']]);
    });

    test('an order with no date is never dropped; it goes last, under no day',
        () {
      final g = groupByDay([
        {'name': 'A', 'date': null},
        {'name': 'B', 'date': '2026-12-01'},
        {'name': 'C', 'date': ''},
        {'name': 'D', 'date': 'null'},
        {'name': 'E', 'date': 'soon'},
      ], (o) => o['date']);
      expect(daysOf(g), ['2026-12-01', '']);
      expect(namesOf(g), [['B'], ['A', 'C', 'D', 'E']]);
    });

    test('no orders, no days', () {
      expect(groupByDay(<Map<String, String?>>[], (o) => o['date']), isEmpty);
    });
  });

  group("a day's heading", () {
    final today = DateTime(2026, 12, 2, 17, 30);

    test('today and yesterday are named, by the server day, not the hour', () {
      expect(dayHeading('2026-12-02', today), 'Today');
      expect(dayHeading('2026-12-01', today), 'Yesterday');
      expect(dayHeading('2026-12-02', DateTime(2026, 12, 2, 0, 1)), 'Today');
    });

    test('any other day reads in full, year and all, across New Year', () {
      expect(dayHeading('2026-11-30', today), 'Mon, 30 Nov 2026');
      expect(dayHeading('2025-12-31', DateTime(2026, 1, 2)), 'Wed, 31 Dec 2025');
      expect(dayHeading('2026-12-03', today), 'Thu, 3 Dec 2026');
    });

    test('orders with no date sit under "Date not known"', () {
      expect(dayHeading('', today), 'Date not known');
    });
  });
}
