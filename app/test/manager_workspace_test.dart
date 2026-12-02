// The manager workspace's own rules: which filter an order sits under, how
// money reads, and that an order card fits a phone.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/order_track.dart';
import 'package:manna_field_sales/core/payment_commitment.dart';
import 'package:manna_field_sales/core/sap_order_state.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/screens/manager/manager_orders_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_ui.dart';

void main() {
  setUp(() => Session.I.managedTeam = 'Pareeth');

  group('which filter an order sits under (twin of orderBucket in sapOrderState.ts)', () {
    test('cancelled in SAP outranks everything, approval included', () {
      expect(
          orderBucket(
              approved: true,
              poStatus: 'PO Approved - Ready for SAP',
              sap: const SapOrderState(salesOrderStatus: 'bost_Cancelled')),
          OrderBucket.cancelled);
    });

    test('a rejection outranks a stale approval flag', () {
      expect(
          orderBucket(
              approved: true,
              poStatus: 'Rejected',
              sap: const SapOrderState()),
          OrderBucket.rejected);
    });

    test('anything not decided is the manager\'s to approve', () {
      for (final s in ['Pending Approval', 'Pending GM Approval', 'Pending Final Approval', '']) {
        expect(orderBucket(approved: false, poStatus: s, sap: const SapOrderState()),
            OrderBucket.toApprove, reason: s);
      }
    });

    test('a Sales Order edited after approval is back to approve, rate flag or not', () {
      expect(
          bucketOf({
            'custom_po_status': 'Pending Approval',
            'custom_rate_approved': 1,
          }),
          OrderBucket.toApprove);
    });

    test('a lead order converted on the dashboard counts as approved', () {
      expect(
          bucketOf({'is_lead': true, 'status': 'Converted', 'custom_po_status': 'Converted'}),
          OrderBucket.approved);
    });
  });

  group('money', () {
    test('rupees group the Indian way', () {
      expect(money(1234567), '₹12,34,567');
      expect(money(999), '₹999');
      expect(money(-2500), '-₹2,500');
    });

    test('the UAE team reads dirhams in thousands', () {
      Session.I.managedTeam = 'Renjith';
      expect(money(1234567), 'AED 1,234,567');
      expect(moneyShort(85000), 'AED 85K');
    });

    test('tiles shorten to lakh and crore', () {
      expect(moneyShort(425000), '₹4.3L');
      expect(moneyShort(13000000), '₹1.3Cr');
    });
  });

  testWidgets('an order card with a long party name fits a small phone', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          OrderCard(
            order: const {
              'name': 'SAL-ORD-2026-00155',
              'customer': 'Sree Narayana Tyre Retreading Works and Rubber Products Kozhikode',
              'custom_sales_person': 'Amjad Pr',
              'grand_total': 12345678,
              'transaction_date': '2026-10-11',
              'custom_po_status': 'Pending GM Approval',
              'custom_sap_sales_order': '485',
            },
            onTap: () {},
            trailingNote: const Text('12d'),
          ),
        ]),
      ),
    ));
    expect(t.takeException(), isNull);
    expect(find.text('Hi-Tech SO 485 · SAL-ORD-2026-00155 · Amjad Pr · 11 Oct'),
        findsOneWidget);
  });

  // The card said "Not in SAP yet" and "Pending Manager Approval" over a track
  // line naming the Manna Treads SAP order (found in review, 2 Dec 2026), as
  // for the orders the SAP server's sync sent early on 18 and 23 Nov 2026.
  group("what an order card says about SAP (as the dashboard's Team Orders)", () {
    Map<String, dynamic> row(Map<String, dynamic> o, {bool track = true}) => {
          ...o,
          if (track) '_track': orderTrack(o, pickLists: const []),
        };

    test("an order SAP holds before approval reads SAP Pushed, ERPNext's status in the tooltip",
        () {
      final s = orderCardStage(row(
          {'custom_po_status': 'Pending Approval', 'custom_mt_sales_order': '591'}));
      expect(s.stage, kStagePushed);
      expect(s.why, 'In SAP before approval - ERPNext still says Pending Approval');
      final gm = orderCardStage(row(
          {'custom_po_status': 'Pending GM Approval', 'custom_sap_sales_order': '600'}));
      expect(gm.stage, kStagePushed);
      expect(gm.why, 'In SAP before approval - ERPNext still says Pending GM Approval');
    });

    test('a rejected order stays Rejected though SAP still holds it', () {
      final s = orderCardStage(
          row({'custom_po_status': 'Rejected', 'custom_mt_sales_order': '591'}));
      expect(s.stage, kStageRejected);
      expect(s.why, isNull);
    });

    test('a row read without the track fields keeps the stage from its status', () {
      final s = orderCardStage(row(
          {'custom_po_status': 'Pending Approval', 'custom_mt_sales_order': '591'},
          track: false));
      expect(s.stage, kStageManager);
      expect(s.why, isNull);
    });

    test('an approved order in SAP is SAP Pushed with nothing to explain', () {
      final s = orderCardStage(row({
        'custom_po_status': 'PO Approved - Ready for SAP',
        'custom_sap_sales_order': '551',
      }));
      expect(s.stage, kStagePushed);
      expect(s.why, isNull);
    });

    // SAP's numbers lead, both companies' (26 Nov 2026), and the ERPNext name
    // always follows (27 Nov 2026), as on the dashboard's Team Orders, which
    // never says "Not in SAP yet": an order only Manna Treads' SAP held used
    // to read that way.
    testWidgets("an order Hi-Tech's SAP has not got shows the numbers SAP has and its ERPNext name, never 'Not in SAP yet'",
        (t) async {
      Map<String, dynamic> order(String name, {String mt = ''}) => {
            'name': name,
            'customer': 'Rollex',
            'custom_sales_person': 'Amjad Pr',
            'grand_total': 1000,
            'transaction_date': '2026-11-23',
            'custom_po_status': 'Pending Approval',
            'custom_mt_sales_order': mt,
          };
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView(children: [
            OrderCard(order: order('SAL-ORD-2026-00172', mt: '591'), onTap: () {}),
            OrderCard(order: order('SAL-ORD-2026-00173'), onTap: () {}),
          ]),
        ),
      ));
      expect(
          find.text('Manna Treads SO 591 · SAL-ORD-2026-00172 · Amjad Pr · 23 Nov'),
          findsOneWidget);
      expect(find.text('SAL-ORD-2026-00173 · Amjad Pr · 23 Nov'), findsOneWidget);
      expect(find.textContaining('Not in SAP'), findsNothing);
    });
  });
}
