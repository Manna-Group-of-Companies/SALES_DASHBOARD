// A leg's kilometres from its odometer readings — read from the shared
// fixture the dashboard's suite reads too.
//
// TRP-01152 is why: a leg saved with a blank start reading (0) and ended at
// 3907 was paid as 3,907 km by both apps.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/trip_totals.dart';

void main() {
  final raw = File('../shared/fixtures/leg_distance.json').readAsStringSync();
  final fixture = json.decode(raw) as Map<String, dynamic>;

  group('leg distance, from the readings', () {
    for (final c in (fixture['cases'] as List).cast<Map<String, dynamic>>()) {
      test(c['why'] as String, () {
        final got = legKmFromReadings(
          hasOdometer: (c['has_odometer'] as num) == 1,
          start: (c['start'] as num).toDouble(),
          end: (c['end'] as num).toDouble(),
          storedKm: (c['stored_km'] as num).toDouble(),
        );
        expect(got, (c['expect_km'] as num).toDouble());
      });
    }
  });
}
