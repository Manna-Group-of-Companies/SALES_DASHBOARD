// An order's stage track — where it stands in SAP and who acts next — read
// from the shared fixture the dashboard's suite reads too
// (client/src/domain/__tests__/orderTrack.test.ts). The GM and the sales
// managers got it on their phones on 2 Dec 2026; the fixture's `wording`
// holds both apps to the same words, not just the same states.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/order_track.dart';
import 'package:manna_field_sales/core/pick_list.dart';

void main() {
  final fixture = json.decode(
          File('../shared/fixtures/order_track.json').readAsStringSync())
      as Map<String, dynamic>;

  OrderTrack trackOf(Map c) => orderTrack(
        Map<String, dynamic>.from(c['order'] as Map),
        pickLists: c['pick_lists'] == null
            ? null
            : (c['pick_lists'] as List)
                .cast<Map>()
                .map(TrackPick.fromRow)
                .toList(),
        today: c['today'] as String?,
        pickListsSince: c['pick_lists_since'] as String?,
      );

  group('an order track', () {
    for (final c in (fixture['cases'] as List).cast<Map>()) {
      test(c['why'] as String, () {
        final t = trackOf(c);
        final e = c['expect'] as Map;
        expect([for (final s in t.stages) s.state.name], e['stages']);
        expect(t.sapMannaTreads, (e['sap'] as Map)['manna_treads']);
        expect(t.sapHitech, (e['sap'] as Map)['hitech']);
        expect(t.actionWho == null ? null : responsibleKey(t.actionWho),
            e['who']);
        expect(t.outcome.name, e['outcome']);
        if (e.containsKey('early_sap')) {
          expect(t.sentBeforeApproval, e['early_sap']);
        }
      });
    }
  });

  group('what the screens say', () {
    for (final c in (fixture['wording'] as List).cast<Map>()) {
      test(c['why'] as String, () {
        final t = trackOf(c);
        final e = c['expect'] as Map;
        expect([for (final s in t.stages) s.note], e['notes']);
        expect(t.sapLine, e['sap_line']);
        expect(t.pickList, e['pick_list']);
        expect(t.actionText, e['action']);
        expect(t.actionWho == null ? null : responsibleKey(t.actionWho),
            e['who']);
      });
    }

    test('the rep the next step waits on is named, the office is not', () {
      expect(responsibleText(Responsible.rep, 'Amjad Pr'), 'Rep (Amjad Pr)');
      expect(responsibleText(Responsible.rep, 'null'), 'Rep');
      expect(responsibleText(Responsible.office, 'Amjad Pr'), 'Office / SAP');
      expect(responsibleText(null, 'Amjad Pr'), '');
    });

    test('a pick list read through the app model tells the same story', () {
      final l = PickList.fromJson({
        'name': 'PICK-5',
        'sales_order': 'SAL-1',
        'status': 'Submitted',
        'sap_pick_list': '18',
        'hitech_invoice': '500',
      });
      final t = orderTrack(
          {'custom_po_status': 'PO Approved - Ready for SAP', 'custom_sap_sales_order': '551'},
          pickLists: [TrackPick.fromPickList(l)]);
      expect(t.pickList, 'PICK-5 · Hi-Tech invoice 500');
      expect(t.actionText, "Waiting for Manna Treads' delivery for PICK-5");
    });
  });

  group("an order's pick lists from one read", () {
    for (final c in (fixture['pick_lists_by_order'] as List).cast<Map>()) {
      test(c['why'] as String, () {
        final lists =
            c['lists'] == null ? null : (c['lists'] as List).cast<String>();
        final got = pickListsByOrder<String>(
            lists, (c['orders'] as List).cast<String>(), (s) => s,
            limit: c['limit'] as int);
        expect({for (final e in got.entries) e.key: e.value?.length},
            c['expect']);
      });
    }
  });
}
