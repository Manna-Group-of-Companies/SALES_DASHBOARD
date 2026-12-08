// What My Orders lists besides what the server returns.
//
// An order kept on the phone (typed where the signal dropped, or sent later
// and refused) told the rep "Order saved — sending for approval ✓" and then
// appeared nowhere but the Unsent orders tile. A rep looking for it under My
// Orders found nothing and took it for lost (4 Dec 2026, a lead order). So
// the phone's own orders head the list, saying plainly that they have not
// reached the office.

import 'package:manna_field_sales/services/pending_orders.dart';

/// Said at the top of My Orders when the rep's lead orders could not be read
/// although their customer orders could. Without it the lead orders simply
/// vanished from the list, which reads as "they were never placed".
const String kLeadOrdersUnread =
    'Your lead orders could not be loaded just now. Press ⟳ to try again.';

/// One unsent order, in the shape the My Orders list draws.
Map<String, dynamic> unsentOrderRow(PendingOrder d) {
  final saved = d.savedAt;
  return {
    'is_unsent': true,
    'is_lead': d.isLead,
    'name': d.id,
    'customer': d.customerName.isNotEmpty ? d.customerName : d.customer,
    'transaction_date': '${saved.year}-${saved.month.toString().padLeft(2, '0')}-'
        '${saved.day.toString().padLeft(2, '0')}',
    'delivery_date': d.deliveryDate,
    'grand_total': d.total,
    'refused': d.refused,
    'last_error': d.lastError,
  };
}

/// The list as drawn: a notice if the lead orders were not read, then the
/// orders still on this phone newest first, then the server's rows untouched.
///
/// The phone's orders go first rather than by date because they are the ones
/// needing the rep: nothing on the server can move until they are sent.
List<Map<String, dynamic>> withPhoneRows(
  List<Map<String, dynamic>> server,
  List<PendingOrder> drafts, {
  bool leadOrdersUnread = false,
}) =>
    [
      if (leadOrdersUnread) {'is_notice': true, 'notice': kLeadOrdersUnread},
      for (final d in drafts.reversed) unsentOrderRow(d),
      ...server,
    ];
