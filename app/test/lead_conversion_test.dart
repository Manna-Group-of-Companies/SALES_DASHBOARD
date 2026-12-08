// What a lead order becomes when a Manager approves it (3 Dec 2026). The cases
// are shared with the dashboard: shared/fixtures/lead_conversion.json. Below
// them the approval runs against a stand-in for ERPNext, because whether the
// order stays approved is the server's to say (manna_sap_ready_on_approval),
// and the phone must act on what the server saved, not on what it asked for.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:manna_field_sales/core/constants.dart';
import 'package:manna_field_sales/core/lead_conversion.dart';
import 'package:manna_field_sales/core/sap_sent.dart';
import 'package:manna_field_sales/core/server_clock.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/core/utils.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/services/net_cache.dart';
import 'package:manna_field_sales/services/outbox.dart';

/// A stand-in for ERPNext: [routes] answer by method and decoded path.
class _Erp implements HttpClientAdapter {
  final List<RequestOptions> seen = [];
  final Map<String, Object? Function(RequestOptions o)> routes = {};

  static String keyOf(RequestOptions o) =>
      '${o.method.toUpperCase()} ${Uri.decodeComponent(o.path)}';

  List<String> get writes => [
        for (final o in seen)
          if (o.method.toUpperCase() != 'GET') keyOf(o)
      ];

  /// The body of the last [key] that reached it.
  Map<String, dynamic> sent(String key) =>
      _body(seen.lastWhere((o) => keyOf(o) == key));

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body,
      Future<void>? cancelFuture) async {
    seen.add(o);
    final route = routes[keyOf(o)];
    return ResponseBody.fromString(
        jsonEncode(route == null ? {'message': 'ok'} : route(o)),
        route == null ? 404 : 200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _body(RequestOptions o) {
  final d = o.data;
  if (d is Map) return Map<String, dynamic>.from(d);
  if (d is String) return Map<String, dynamic>.from(jsonDecode(d) as Map);
  return {};
}

void main() {
  final fx = json.decode(
          File('../shared/fixtures/lead_conversion.json').readAsStringSync())
      as Map<String, dynamic>;
  List<Map<String, dynamic>> cases(String section) =>
      ((fx[section] as Map)['cases'] as List).cast<Map<String, dynamic>>();
  Map<String, dynamic> map(Object? v) => (v as Map).cast<String, dynamic>();

  group('which unit the order is for', () {
    for (final c in cases('unit')) {
      test(
          c['why'] as String,
          () => expect(
              leadOrderUnit(c['rep_unit'], c['approver_unit']), c['expect']));
    }
  });

  group('which company a unit books into', () {
    for (final c in cases('company')) {
      test(c['why'] as String,
          () => expect(companyForUnit(c['unit'] as String?), c['expect']));
    }
  });

  group('the GSTIN a lead is converted with', () {
    for (final c in cases('gstin')) {
      test(c['why'] as String,
          () => expect(leadGstin(c['value']), c['expect']));
    }
  });

  group('the customer a lead becomes', () {
    for (final c in cases('customer')) {
      test(
          c['why'] as String,
          () => expect(
              customerFromLead(c['lead_doc'] as String, map(c['lead']),
                  approverRep: c['approver_rep'] as String?,
                  customerGroup: c['customer_group'] as String?),
              equals(c['expect'])));
    }
  });

  group('when the order is due', () {
    for (final c in cases('delivery_date')) {
      test(
          c['why'] as String,
          () => expect(
              leadOrderDeliveryDate(c['lead_order'], c['today'] as String),
              c['expect']));
    }
  });

  group('the Sales Order a lead order raises', () {
    for (final c in cases('orders')) {
      test(
          c['why'] as String,
          () => expect(
              salesOrderFromLeadOrder(map(c['lead_order']),
                  customer: c['customer'] as String,
                  unit: c['unit'] as String,
                  approverRep: c['approver_rep'] as String?,
                  today: c['today'] as String,
                  now: c['now'] as String),
              c['expect'] == null ? isNull : equals(c['expect'])));
    }
  });

  group('whether the server held the order', () {
    for (final c in cases('held')) {
      test(c['why'] as String,
          () => expect(heldByServer(c['saved_status']), c['expect']));
    }
  });

  group('Approving a lead order on the phone', () {
    late _Erp erp;
    late Directory dir;

    const askSap = 'POST /api/method/manna_sap_order_request_sync';
    const heldText = 'Raised, but not approved - this order would not go to '
        'SAP: the customer has no Manna Treads SAP code (the office sets it on '
        'the customer). It waits for approval; approve it once that is fixed.';

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('lead_conversion');
      NetCache.debugRoot = dir;
      NetState.debugSet(false);
      erp = _Erp();
      // A Retreads manager approving a Treads rep's lead order.
      Session.I
        ..email = ''
        ..salesPerson = 'Pareeth'
        ..company = kUnitRetreads
        ..managedTeam = 'Pareeth'
        ..managedTeamCompany = null
        ..offlineStart = false
        ..isGM = false
        ..init();
      Session.I.dio.httpClientAdapter = erp;
    });

    tearDown(() async {
      Session.I
        ..salesPerson = null
        ..company = null
        ..managedTeam = null;
      NetCache.debugRoot = null;
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    /// LO-1, Prashanth's lead order against CRM-LEAD-1, as the site answers
    /// it. [saved] is the status the server saves the Sales Order at, and
    /// [said] what it says about it.
    void site({
      String status = 'Pending Approval',
      String lead = 'CRM-LEAD-1',
      String? repUnit = kUnitTreads,
      String? customerOfLead,
      String saved = kPoApprovedForSap,
      String? said,
      double qty = 25,
    }) {
      erp.routes['GET /api/resource/Lead Order/LO-1'] = (_) => {
            'data': {
              'name': 'LO-1',
              'lead': lead,
              'sales_person': 'Prashanth',
              'status': status,
              'delivery_date': '2026-11-20',
              'items': [
                {
                  'item_code': 'HMD001100',
                  'custom_product_category': 'CTR',
                  'custom_rolls': 0,
                  'custom_total_weight': qty,
                  'custom_rate_per_kg': 313,
                  'custom_packing_note': '25 kg',
                  'qty': qty,
                  'rate': 313,
                },
              ],
            }
          };
      erp.routes['GET /api/resource/Sales Person'] = (_) => {
            'data': [
              {'custom_company': repUnit}
            ]
          };
      erp.routes['GET /api/resource/Lead/CRM-LEAD-1'] = (_) => {
            'data': {
              'name': 'CRM-LEAD-1',
              'lead_name': 'Royal Tyres',
              'custom_address': 'Alakode',
              'custom_sales_route': 'Prashanth - Kannur - Kasargodu',
              'custom_sales_person': 'Prashanth',
            }
          };
      erp.routes['GET /api/resource/Customer'] = (o) => {
            'data': [
              if (customerOfLead != null &&
                  '${o.queryParameters['filters']}'.contains('lead_name'))
                {'name': customerOfLead}
            ]
          };
      erp.routes['GET /api/resource/Customer Group'] = (_) => {
            'data': [
              {'name': 'Commercial'}
            ]
          };
      erp.routes['POST /api/resource/Customer'] = (o) => {
            'data': {..._body(o), 'name': 'Royal Tyres'}
          };
      erp.routes['PUT /api/resource/Lead/CRM-LEAD-1'] = (o) => {
            'data': {..._body(o), 'name': 'CRM-LEAD-1'}
          };
      erp.routes['POST /api/resource/Sales Order'] = (o) => {
            'data': {..._body(o), 'name': 'SO-1', 'custom_po_status': saved},
            if (said != null)
              '_server_messages': jsonEncode([
                jsonEncode({'message': said})
              ]),
          };
      erp.routes['PUT /api/resource/Lead Order/LO-1'] = (o) => {
            'data': {..._body(o), 'name': 'LO-1'}
          };
      erp.routes[askSap] = (_) => {'message': {}};
    }

    /// Gives the request for SAP's pick-up, which nothing waits for, up to a
    /// second to land.
    Future<void> settle() async {
      for (var i = 0; i < 40 && !erp.writes.contains(askSap); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }

    test('an order the server held is not sent to SAP, and the Manager is '
        'told why in its words', () async {
      site(saved: 'Pending Approval', said: heldText);
      final r = await Api.approveLeadOrder('LO-1', true);
      await settle();

      expect(r.held, isTrue);
      expect(r.heldMessage, heldText);
      expect(r.customer, 'Royal Tyres');
      expect(r.salesOrder, 'SO-1');
      expect(erp.writes, isNot(contains(askSap)));
      final lo = erp.sent('PUT /api/resource/Lead Order/LO-1');
      expect(lo['sales_order'], 'SO-1');
      expect(lo['approval_remarks'], contains('waits for approval'));
    });

    test('an order held with nothing said still tells the Manager why',
        () async {
      site(saved: 'Pending Approval');
      final r = await Api.approveLeadOrder('LO-1', true);

      expect(r.held, isTrue);
      expect(r.heldMessage, kLeadOrderHeldFallback);
    });

    test('an order that stayed approved is sent to SAP at once', () async {
      site();
      final r = await Api.approveLeadOrder('LO-1', true);
      await settle();

      expect(r.held, isFalse);
      expect(r.heldMessage, isNull);
      expect(erp.writes, contains(askSap));
    });

    test("the order goes in the rep's unit with its kilos, due no earlier "
        'than the day it is raised', () async {
      site();
      await Api.approveLeadOrder('LO-1', true);

      final so = erp.sent('POST /api/resource/Sales Order');
      expect(so['custom_company'], kUnitTreads);
      expect(so['company'], kCompanyIndia);
      expect(so['delivery_date'], today());
      expect(so.containsKey('transaction_date'), isFalse);
      expect((so['items'] as List).single['custom_total_weight'], 25);
    });

    test('with no unit anywhere nothing is made', () async {
      Session.I.company = null;
      site(repUnit: null);

      await expectLater(
          Api.approveLeadOrder('LO-1', true), throwsA(isA<Exception>()));
      expect(erp.writes, isEmpty);
      expect(await Outbox.all(), isEmpty);
    });

    test('the customer this lead already became is used again, not made twice',
        () async {
      site(customerOfLead: 'Royal Tyres-1');
      final r = await Api.approveLeadOrder('LO-1', true);

      expect(r.customer, 'Royal Tyres-1');
      expect(erp.writes, isNot(contains('POST /api/resource/Customer')));
      expect(erp.sent('POST /api/resource/Sales Order')['customer'],
          'Royal Tyres-1');
      expect(erp.sent('PUT /api/resource/Lead/CRM-LEAD-1')['status'],
          'Converted');
    });

    test('a lead order approved already raises no second order', () async {
      site(status: 'Approved');

      await expectLater(
          Api.approveLeadOrder('LO-1', true), throwsA(isA<Exception>()));
      expect(erp.writes, isEmpty);
    });

    // Until 3 Dec 2026 the phone made the customer and marked the lead order
    // approved with no Sales Order behind it; the dashboard refused first.
    test('a lead order with no line to raise makes nothing, not even the '
        'customer', () async {
      site(qty: 0);

      await expectLater(
          Api.approveLeadOrder('LO-1', true), throwsA(isA<Exception>()));
      expect(erp.writes, isEmpty);
    });

    test('a lead order that names no lead makes nothing', () async {
      site(lead: '');

      await expectLater(
          Api.approveLeadOrder('LO-1', true), throwsA(isA<Exception>()));
      expect(erp.writes, isEmpty);
    });

    // A kept write runs as of the moment it was made (ServerClock.at), but
    // ERPNext dates the order the day it lands and refuses a delivery before
    // that - after the customer has been made.
    test('an approval sent days after it was made is due no earlier than the '
        'day it lands', () async {
      site();
      await ServerClock.at(DateTime.now().subtract(const Duration(days: 2)),
          () => Api.approveLeadOrder('LO-1', true));

      expect(erp.sent('POST /api/resource/Sales Order')['delivery_date'],
          today());
    });
  });
}
