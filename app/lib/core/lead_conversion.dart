// What a lead order becomes when a Manager approves it (3 Dec 2026): the lead
// becomes a customer, and the Sales Order is raised asking for 'PO Approved -
// Ready for SAP' with what the order sync's PASS M needs to take it - the
// unit, without which the order is never PASS M's and PASS A sends it
// straight to Hi-Tech, and each line's per-family breakdown, without which
// every line "has no weight".
//
// Whether it stays approved is the server's to say. manna_sap_ready_on_approval
// (app/server/sap_ready_on_approval.py) saves it at 'Pending Approval' instead
// when PASS M would refuse it, which for a customer this same conversion has
// just made it always does: SAP has no Manna Treads code for them yet. So the
// saved status is read back ([heldByServer]), and SAP is asked for the order
// only when it stayed approved.
//
// Before 3 Dec the phone asked for delivery on the lead order's date even once
// it had passed, which ERPNext refuses - after the customer had been made.
//
// The TypeScript twin is `client/src/domain/leadConversion.ts`. Both are held
// to `shared/fixtures/lead_conversion.json`. Throughout, a text that is null,
// empty, spaces or the word 'null' is blank: an unset field reads back all of
// those ways.

import 'package:manna_field_sales/core/constants.dart';
import 'package:manna_field_sales/core/delivery_mode.dart';
import 'package:manna_field_sales/core/sap_sent.dart' show kPoApprovedForSap;

/// What approving a lead order came to, for the screen to tell the Manager.
typedef LeadApproval = ({
  String? customer,
  String? salesOrder,
  bool held,
  String? heldMessage,
});

/// What the Manager is told about a held order when the server said nothing
/// the phone could read. The dashboard says the same.
const String kLeadOrderHeldFallback =
    'It waits for approval: SAP would not take it as it stands - most often '
    'because the new customer has no Manna Treads code yet. Ask the office to '
    'create the customer in SAP and set the code, then approve the order.';

/// The fields a lead order line carries for PASS M, passed across untouched:
/// the rep entered them, and the order sync reads them as they are.
const List<String> _kBreakdown = [
  'custom_product_category',
  'custom_rolls',
  'custom_loose_belts',
  'custom_boxes',
  'custom_cans',
  'custom_total_weight',
  'custom_rate_per_kg',
  'custom_packing_note',
  'custom_fulfilment_mode',
];

String _text(Object? v) {
  final s = '${v ?? ''}'.trim();
  return s == 'null' ? '' : s;
}

String? _first(List<Object?> values) {
  for (final v in values) {
    final s = _text(v);
    if (s.isNotEmpty) return s;
  }
  return null;
}

num? _num(Object? v) => v is num ? v : num.tryParse(_text(v));

/// Which unit the order is for: the rep's, as on every order the rep raises;
/// else the approving Manager's. Null when neither has one, and then nothing
/// is converted.
String? leadOrderUnit(Object? repUnit, Object? approverUnit) =>
    _first([repUnit, approverUnit]);

/// The lead's GSTIN as SAP and the GST portal write it; '' for none. With
/// none, no customer may be looked up by it: a blank filter matches every
/// unregistered customer and would file the order under a stranger.
String leadGstin(Object? value) {
  final g = _text(value).toUpperCase();
  return g == 'NULL' ? '' : g;
}

/// The Customer a lead becomes, as the body of its insert.
///
/// [leadDoc] is the Lead's own name. Kept as `lead_name`, it is how a second
/// lead order against the same lead finds this customer instead of making
/// another. [customerGroup] is the site's first group: mandatory, and a lead
/// has none.
Map<String, dynamic> customerFromLead(
  String leadDoc,
  Map<String, dynamic> lead, {
  required String? approverRep,
  required String? customerGroup,
}) {
  final shop = _text(lead['company_name']);
  final gstin = leadGstin(lead['custom_gstin']);
  final located = _text(lead['custom_location_status']);
  final territory = _text(lead['territory']);
  final group = _text(customerGroup);
  return {
    'customer_name': shop.isNotEmpty ? shop : _text(lead['lead_name']),
    'customer_type': 'Company',
    'lead_name': leadDoc,
    if (gstin.isNotEmpty) 'custom_gstin': gstin,
    'custom_address': _text(lead['custom_address']),
    'custom_sales_route': _text(lead['custom_sales_route']),
    'custom_phone': _text(lead['mobile_no']),
    // A Link field: the bare Sales Person name, or nothing. Writing the old
    // "|Rep|" form would fail the link check outright.
    'custom_assigned_reps': ?_first([lead['custom_sales_person'], approverRep]),
    // The shop location the rep captured against the lead should not have to
    // be captured again just because the record changed type.
    'custom_latitude': lead['custom_latitude'],
    'custom_longitude': lead['custom_longitude'],
    'custom_verified_latitude': lead['custom_verified_latitude'],
    'custom_verified_longitude': lead['custom_verified_longitude'],
    'custom_location_status': located.isNotEmpty ? located : 'Not Captured',
    if (territory.isNotEmpty) 'territory': territory,
    if (group.isNotEmpty) 'customer_group': group,
  };
}

/// The order's delivery date: the one the rep agreed with the customer while
/// it is still ahead; [today] once it has passed, because the order is late
/// already and ERPNext refuses one delivered before the day it is raised; a
/// week from [today] when the lead order has none.
String leadOrderDeliveryDate(Object? leadOrderDate, String today) {
  final asked = _day(leadOrderDate);
  final now = _day(today);
  if (now == null) return asked == null ? today : _iso(asked);
  if (asked == null) return _iso(now.add(const Duration(days: 7)));
  return _iso(asked.isBefore(now) ? now : asked);
}

/// The first ten characters of [v] as a calendar day, or null when they are
/// not one. In UTC so no daylight saving moves a day, and strict because
/// DateTime.parse would roll 2026-11-31 over into December.
DateTime? _day(Object? v) {
  final s = _text(v);
  if (s.length < 10) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s.substring(0, 10));
  if (m == null) return null;
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  final t = DateTime.utc(y, mo, d);
  return t.year == y && t.month == mo && t.day == d ? t : null;
}

String _iso(DateTime d) => d.toIso8601String().substring(0, 10);

/// The Sales Order a lead order becomes, as the body of its insert; null
/// when no line is left to raise.
///
/// Asked for approved: approving the lead order is the decision the Manager
/// would make on the Sales Order, and sending it back to their queue would ask
/// for it twice. [today] and [now] are the server's (`today()`, `nowStamp()`).
/// No `transaction_date`: ERPNext dates the order the day it is raised.
Map<String, dynamic>? salesOrderFromLeadOrder(
  Map<String, dynamic> leadOrder, {
  required String customer,
  required String unit,
  required String? approverRep,
  required String today,
  required String now,
}) {
  final items = <Map<String, dynamic>>[];
  for (final r in (leadOrder['items'] as List?) ?? const []) {
    if (r is! Map) continue;
    final code = _text(r['item_code']);
    final qty = _num(r['qty']);
    // A line with no item or nothing in it would reach production as work
    // that cannot be done.
    if (code.isEmpty || qty == null || qty <= 0) continue;
    final rate = _num(r['rate']) ?? 0;
    items.add({
      'item_code': code,
      'qty': qty,
      // The rep's rate is already net (discounts went on 17 Sep 2026), so it
      // is the list price too and there is no discount to carry.
      'rate': rate,
      'price_list_rate': rate,
      'discount_percentage': 0,
      'discount_amount': 0,
      for (final k in _kBreakdown) k: r[k],
      'custom_aged_batch': ?r['custom_aged_batch'],
      // The manager has just approved, so every line's price is final.
      'custom_rate_approved': 1,
    });
  }
  if (items.isEmpty) return null;

  final placed =
      _first([leadOrder['custom_order_placed_at'], leadOrder['creation'], now]) ?? '';
  return {
    'customer': customer,
    'company': companyForUnit(unit),
    'custom_sales_person': ?_first([leadOrder['sales_person'], approverRep]),
    'custom_company': unit,
    // Who pays the courier and how it travels, as the rep agreed them; a
    // value outside the known lists is left off rather than guessed at.
    kFieldDeliveryMode: ?deliveryModeOf(leadOrder[kFieldDeliveryMode]),
    kFieldTransportMode: ?transportModeOf(leadOrder[kFieldTransportMode]),
    'delivery_date': leadOrderDeliveryDate(leadOrder['delivery_date'], today),
    'custom_proforma_required': 1,
    'custom_proforma_status': 'Ready',
    'custom_po_status': kPoApprovedForSap,
    'custom_rate_approved': 1,
    // The moment the rep raised it against the lead, not the moment it was
    // approved: this settles who ordered first when stock is short.
    'custom_order_placed_at': placed.length > 19 ? placed.substring(0, 19) : placed,
    'items': items,
  };
}

/// Whether the server held the order it was asked to approve: anything but
/// approved, read back from the saved Sales Order. Rounded to held, because
/// SAP must never be asked for an order the server did not leave approved.
bool heldByServer(Object? savedStatus) =>
    _text(savedStatus) != kPoApprovedForSap;
