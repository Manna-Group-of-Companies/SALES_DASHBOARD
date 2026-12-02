// The GM's follow-up, read from the shared fixture the dashboard's suite reads
// too (client/src/domain/__tests__/followUpFixture.test.ts). The phone got the
// screen on 2 Dec 2026; an order must sit in the same pile, and tell the same
// story, on both.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/credit_commitment.dart';
import 'package:manna_field_sales/core/follow_up.dart';

void main() {
  final fixture = json.decode(
          File('../shared/fixtures/follow_up.json').readAsStringSync())
      as Map<String, dynamic>;
  final today = DateTime.parse('${fixture['today']}T09:00:00');
  List<Map<String, dynamic>> rows(dynamic v) =>
      (v as List).cast<Map>().map((m) => Map<String, dynamic>.from(m)).toList();

  group('which pile an approved order sits in', () {
    final b = fixture['buckets'] as Map<String, dynamic>;
    test('the piles come in the same order, under the same names', () {
      expect(kFollowUpBuckets, b['order']);
      expect(kFollowUpLabel, b['labels']);
    });
    for (final c in rows(b['cases'])) {
      test(c['why'] as String, () {
        expect(
            followUpBucket(
                poStatus: c['po_status'],
                conditions: rows(c['conditions']),
                today: today),
            c['expect']);
      });
    }
  });

  group("the order's history", () {
    final t = fixture['timeline'] as Map<String, dynamic>;
    final base = t['base'] as Map<String, dynamic>;
    for (final c in rows(t['cases'])) {
      test(c['why'] as String, () {
        final got = followUpTimeline(
          rep: base['rep'] as String,
          placedAt: base['placed_at'] as String,
          commitment: base['commitment'] as String,
          gmApprovedBy: base['gm_approved_by'] as String,
          gmApprovedOn: base['gm_approved_on'] as String,
          comments: rows(c['comments']),
          conditions: rows(c['conditions']),
        );
        if (c['expect_kinds'] != null) {
          expect(got.map((e) => e.kind).toList(), c['expect_kinds']);
        }
        final texts = (c['expect_texts'] as Map?) ?? const {};
        texts.forEach((kind, want) {
          expect(got.where((e) => e.kind == kind).map((e) => e.text).toList(),
              want);
        });
        final last = c['expect_last'] as Map?;
        if (last != null) {
          expect(got.last.kind, last['kind']);
          expect(got.last.who, last['who']);
          expect(got.last.text, last['text']);
        }
      });
    }
  });

  group('where an approved order has got to', () {
    test('cancelled in SAP outranks every other state', () {
      expect(
          followUpProgress({
            'custom_po_status': 'Pending Final Approval',
            'custom_sap_sales_order': '401',
            'custom_sap_sales_order_status': 'bost_Cancelled',
          }).text,
          'CANCELLED IN SAP');
    });
    test('approved by the GM and not yet pushed is awaiting the SAP push', () {
      expect(followUpProgress({'custom_po_status': 'Pending Final Approval'}),
          (text: 'AWAITING SAP PUSH', tone: 'warn'));
    });
    test('an invoice outranks the SAP order number', () {
      expect(
          followUpProgress({
            'custom_po_status': 'PO Approved - Ready for SAP',
            'custom_sap_sales_order': '401',
            'custom_sap_invoice': '9001',
          }).text,
          'INVOICED');
    });
    test('an unset SAP number read back as the string null is not in SAP', () {
      expect(
          followUpProgress({
            'custom_po_status': 'PO Approved - Ready for SAP',
            'custom_sap_sales_order': 'null',
          }).text,
          'APPROVED');
    });
  });

  group('who writes follow-up notes', () {
    test('only the GM adds a follow-up note, whatever SAP has done', () {
      expect(mayAddFollowUpNote('general_manager'), isTrue);
      expect(mayAddFollowUpNote('sales_manager'), isFalse);
      expect(mayAddFollowUpNote('rep'), isFalse);
    });
  });
}
