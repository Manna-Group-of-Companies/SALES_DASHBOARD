// When an order can still be changed, and by whom.
//
// An order stays fully open — lines added, lines deleted, quantities changed —
// until the decision that settles it: the sales manager's approval, or their
// sending it to the GM. The status alone decides. There used to be a second
// gate, 1 pm on the delivery date; it was dropped on 11 October 2026 because
// approval, not the calendar, is when the factory takes the order
// (order_locked_after_approval.json, `no_time_cutoff`).

import 'package:manna_field_sales/core/proforma_columns.dart';
import 'package:manna_field_sales/core/session.dart';

/// What the rep and the sales manager are told once an order is with the GM.
const String kEditLockWithGm = 'With the GM. Only they can change it.';

/// What everyone is told once the GM has approved an order.
const String kEditLockGmApproved = 'Approved by the GM. Cannot be changed.';

/// Whether an order at [poStatus] may be changed by [role] — `rep`,
/// `sales_manager` or `general_manager` — as far as its approval goes.
///
/// Decided 26 Sep 2026 (order_locked_after_approval.json, `by_role`). Rates
/// come from SAP, so what is left to change is quantities, items and the
/// delivery date, and those stop at the decision that settles the order:
///  - undecided (and Rejected, which the rep is meant to fix): all three;
///  - escalated to the GM: the GM only — they may trim it before deciding;
///  - approved by the GM, or approved and pushed to SAP: nobody.
/// Any other role is refused, as `orderActions` refuses it. Ownership is
/// [canEditOrder]'s, on top of this.
///
/// The statuses are the stored Select values, spelled out as the rest of this
/// file spells them.
bool statusAllowsEdit(dynamic poStatus, String role) {
  if (role != 'rep' && role != 'sales_manager' && role != 'general_manager') {
    return false;
  }
  switch ('${poStatus ?? ''}'.trim()) {
    case 'PO Approved - Ready for SAP':
    case 'Pending Final Approval':
      return false;
    case 'Pending GM Approval':
      return role == 'general_manager';
    default:
      return true;
  }
}

/// The role this login changes orders as, for [statusAllowsEdit]. A manager
/// editing their own order is locked at exactly the same points as a rep, so
/// the distinction only matters for the GM.
String editRole() => Session.I.isGM
    ? 'general_manager'
    : (Session.I.isManager ? 'sales_manager' : 'rep');

/// What a lead order is told once it is approved.
const String kEditLockLeadApproved = 'Approved and sent to the factory. Cannot be changed.';

/// Whether [order] is a Lead Order, whose approval lives in `status` rather
/// than `custom_po_status`.
bool isLeadOrderDoc(Map<String, dynamic> order) =>
    '${order['doctype'] ?? ''}' == 'Lead Order' ||
    (order['custom_po_status'] == null && order.containsKey('lead'));

/// The approval status the edit rules read, in Sales Order terms.
///
/// A Lead Order keeps its state in `status`, so without this every lead
/// order read as undecided and stayed open after approval (found in review,
/// 26 Sep 2026). Signed off — `Approved` (it has become a Sales Order already
/// with the factory), `PO Uploaded`, `PO Approved - Ready for SAP`,
/// `Converted` — reads as approved; `Pending GM Approval` as itself; the rest
/// as it stands.
String editStatusOf(Map<String, dynamic> order) {
  if (!isLeadOrderDoc(order)) return '${order['custom_po_status'] ?? ''}'.trim();
  final s = '${order['status'] ?? ''}'.trim();
  const signedOff = {
    'Approved',
    'PO Uploaded',
    'PO Approved - Ready for SAP',
    'Converted',
  };
  return signedOff.contains(s) ? 'PO Approved - Ready for SAP' : s;
}

/// Whether this login may change [order].
///
/// The rep who raised it, and the manager whose team they are on. A manager
/// needs it because a customer who rings the office to change an order should
/// not have to wait for their rep to come back into signal.
///
/// Both only until the order is escalated to the GM, and the GM only until
/// they approve it — see [statusAllowsEdit].
bool canEditOrder(Map<String, dynamic> order) {
  /*
   * APPROVAL IS THE END OF EDITING, FOR EVERYONE. Decided 17 September 2026.
   *
   * An approved order is pushed to SAP, and SAP is where it lives from then
   * on. Changes go through the manufacturing team: they reduce or drop a line
   * that has not been made, and where it has been made they ship what exists
   * and leave the rest of the order open. The app then follows SAP.
   *
   * This is not a new restriction so much as an honest one. `Sync-SapOrders`
   * has only ever CREATED a SAP order — there is no code path anywhere that
   * updates one — so an edit made here after approval never reached the
   * factory. It changed the ERPNext document, showed the rep a new quantity,
   * and left SAP building the old one. Refusing the edit is strictly better
   * than pretending it landed.
   *
   * The GM's licence to trim an escalated order stops here too. It exists
   * because an escalation with no power to act is a rubber stamp — but that
   * is about deciding, not about editing an order the factory is already
   * working to. There is no seniority that makes an app edit reach SAP.
   */
  if (orderApproved(order)) return false;

  // Escalation and the GM's approval (26 Sep 2026), and a lead order's own
  // approval, read off `status` (editStatusOf).
  if (!statusAllowsEdit(editStatusOf(order), editRole())) return false;

  if (Session.I.isGM) return true;

  // A Sales Order names the rep in `custom_sales_person`; a Lead Order, which
  // is our own doctype, uses the plain `sales_person`. Both are the same
  // question — whose order is this.
  final owner =
      '${order['custom_sales_person'] ?? order['sales_person'] ?? ''}';
  if (owner.isEmpty) return false;

  if (Session.I.salesPerson != null && owner == Session.I.salesPerson) {
    return true;
  }
  return Session.I.isManager && Session.I.teamReps.contains(owner);
}

/// How an order's edit count reads, wherever it is shown.
///
/// One phrasing, used by the rep's order screen, the sales manager's review and
/// the production manager's detail, so the same order does not describe its own
/// history three different ways. Added 21 August 2026.
///
/// Zero says nothing at all: "edited 0 times" is noise on the overwhelming
/// majority of orders, which are raised once and left alone.
String editCountLabel(int count) {
  if (count <= 0) return '';
  return count == 1 ? 'Edited once' : 'Edited $count times';
}

/// Whether this order may be deleted, and by whom.
///
/// Deleting destroys the record, so it is allowed only where nothing
/// downstream can have acted on it:
///
///  - the rep who raised it, the sales manager whose team they are on, or the
///    GM — the same people who may edit it (the user, 14 Dec 2026: "order
///    edit and delete in manager or gm approve before only"). Until then a
///    manager could not delete, for fear of an order vanishing while its rep
///    still promised it; the manager now owns that call, as they own the
///    approval;
///  - **still a draft**, `docstatus` 0, so nothing is submitted;
///  - **not PO-approved**, so production has never been told about it;
///  - **not in SAP** — no Manna Treads or Hi-Tech order number. The order
///    sync has sent unapproved orders before (18 and 23 Nov 2026), and an
///    order SAP holds counts as approved (`sap_sent.json`). Deleting it here
///    would leave SAP building an order ERPNext no longer has;
///  - **before the decision that settles it**, as [statusAllowsEdit] says:
///    the manager stops when they approve it or send it to the GM, the GM
///    when they approve it.
///
/// Anything past that is cancelled through Desk with a human deciding, not
/// deleted from a phone. Added 21 August 2026.
/// `order_locked_after_approval.json`, `delete_by_role`, pins it.
bool canDeleteOrder(Map<String, dynamic> order) {
  final n = order['docstatus'];
  final docstatus = n is num ? n.toInt() : int.tryParse('${n ?? 0}') ?? 0;
  if (docstatus != 0) return false;

  // Approved means production has it. Past this point the order is somebody
  // else's work in progress, not just the rep's intention. Trimmed, as
  // editStatusOf trims: a stored value with stray spaces is still approved.
  final po = '${order['custom_po_status'] ?? ''}'.trim();
  if (po == 'PO Approved - Ready for SAP') return false;

  // Either company's number alone means SAP has it (sap_sent.json). An unset
  // field reads back as null, '' or 'null'; all three are no number.
  bool hasNumber(String key) {
    final v = '${order[key] ?? ''}'.trim();
    return v.isNotEmpty && v != 'null';
  }

  if (hasNumber('custom_sap_sales_order') ||
      hasNumber('custom_mt_sales_order')) {
    return false;
  }

  // No narrower than editing on escalation (26 Sep 2026): with the GM it is
  // the GM's to decide, and once the GM has approved it nobody throws it
  // away — the order would vanish from the queue mid-decision.
  if (!statusAllowsEdit(editStatusOf(order), editRole())) return false;

  if (Session.I.isGM) return true;

  final owner =
      '${order['custom_sales_person'] ?? order['sales_person'] ?? ''}';
  if (owner.isEmpty) return false;
  if (Session.I.salesPerson != null && owner == Session.I.salesPerson) {
    return true;
  }
  return Session.I.isManager && Session.I.teamReps.contains(owner);
}

/// Why this login may not delete [order], for a delete refused when the kept
/// write reached the server. Empty when it may.
String orderDeleteRefusal(Map<String, dynamic> order) {
  if (canDeleteOrder(order)) return '';
  final why = orderLockReason(order);
  if (why.isNotEmpty) return why;
  final sap = '${order['custom_mt_sales_order'] ?? ''}'.trim();
  final ht = '${order['custom_sap_sales_order'] ?? ''}'.trim();
  if ((sap.isNotEmpty && sap != 'null') || (ht.isNotEmpty && ht != 'null')) {
    return 'SAP already has this order. Ask the manufacturing team to cancel it.';
  }
  return 'This order can no longer be deleted. Refresh to see where it is.';
}

/// Why editing is closed, for the rep who is looking at a locked order. Empty
/// when it is open.
String orderLockReason(Map<String, dynamic> order) {
  // Checked first, because it is the reason that will apply to nearly every
  // locked order and it tells the rep what to actually do about it. The
  // SAP number is named when there is one: it is what the manufacturing team
  // will ask for on the phone.
  if (orderApproved(order)) {
    final sap = '${order['custom_sap_sales_order'] ?? ''}'.trim();
    final ref = (sap.isEmpty || sap == 'null') ? '' : ' SAP order $sap.';
    return 'Approved. Cannot be changed.$ref';
  }
  final po = editStatusOf(order);
  if (isLeadOrderDoc(order) && po == 'PO Approved - Ready for SAP') {
    return kEditLockLeadApproved;
  }
  if (po == 'Pending Final Approval') return kEditLockGmApproved;
  if (po == 'Pending GM Approval' &&
      !statusAllowsEdit(po, editRole())) {
    return kEditLockWithGm;
  }
  // A Sales Order names the rep in `custom_sales_person`; a Lead Order, which
  // is our own doctype, uses the plain `sales_person`. Both are the same
  // question — whose order is this.
  final owner =
      '${order['custom_sales_person'] ?? order['sales_person'] ?? ''}';
  if (owner.isNotEmpty &&
      owner != Session.I.salesPerson &&
      !(Session.I.isManager && Session.I.teamReps.contains(owner))) {
    return 'Only $owner or their manager can change it.';
  }
  return '';
}

/// The approval state in the words a rep uses.
///
/// The stored values still talk about a "PO" because the production dashboard,
/// the monthly sales figures and every existing record key off those exact
/// strings — renaming them would rewrite history to no benefit. Nobody scans a
/// purchase order any more, though, so the rep is not shown a status about one.
String approvalLabel(dynamic rawStatus) {
  switch ('${rawStatus ?? ''}') {
    case 'PO Approved - Ready for SAP':
      return 'Approved';
    case 'Pending Approval':
    case 'PO Uploaded - Pending Approval':
      return 'Waiting for manager approval';
    case 'Pending Rate Approval':
      return 'Waiting for rate approval';
    case 'Pending GM Approval':
      return 'With GM';
    // The GM approved the credit; the sales manager has still to push it to
    // SAP. Not "Approved" — nothing has reached the factory yet.
    case 'Pending Final Approval':
      return 'Approved by GM';
    case 'Rejected':
      return 'Rejected';
    case '':
    case 'null':
    case 'No PO Yet':
      return 'Not sent for approval';
    default:
      return '$rawStatus';
  }
}

/// What a lead is still missing before an order against it can be approved.
///
/// The address is needed for the invoice. The route is needed for a different
/// reason: production is shown a route and nothing else, so an order against a
/// routeless lead reaches the floor with nowhere to deliver.
///
/// The GST number is not asked for (the user, 3 Dec 2026). Plenty of the
/// tyre shops are unregistered and an invoice to an unregistered party (B2C)
/// needs no GSTIN, so demanding one stranded real orders at approval.
///
/// Collected at approval rather than at lead creation on purpose. A rep meeting
/// somebody for the first time should be able to record them in thirty seconds;
/// the paperwork is only owed once there is an order worth invoicing.
List<String> missingLeadDetails(Map<String, dynamic> lead) {
  bool blank(String key) {
    final v = '${lead[key] ?? ''}'.trim();
    return v.isEmpty || v == 'null';
  }

  return [
    if (blank('custom_address')) 'Address',
    if (blank('custom_sales_route')) 'Sales route',
  ];
}

/// Whether the order currently has a decision on it.
///
/// Read off the status, never off `custom_rate_approved`. The rate flag says
/// "prices were signed off at some point"; the status says "there is nothing
/// left to decide". A rep who edits an approved order sends it back, and it has
/// to look like work to do again even though the rates it already had stay
/// locked.
bool orderApproved(Map<String, dynamic> order) =>
    '${order['custom_po_status'] ?? ''}' == 'PO Approved - Ready for SAP';

/// Whether an order has been signed off, asking the right field for its type.
///
/// A lead order has no `custom_po_status` — approving one sets `status` to
/// `Approved` and converts the lead — so [orderApproved] alone reads every
/// lead order as still open. Anything that must not happen after sign-off has
/// to use this instead, or it silently permits on leads what it forbids on
/// customer orders.
bool orderSignedOff(Map<String, dynamic> order, {required bool isLead}) {
  if ((order['custom_rate_approved'] ?? 0) == 1) return true;
  if (!isLead) return orderApproved(order);
  // `Converted` is what the dashboard writes when it approves a lead order;
  // the phone writes `Approved`. Missing it (until 11 Oct 2026) left a lead
  // order approved on the web open to a second approval here, which raises a
  // second Sales Order. The twin is `leadOrderApproved` in orderStatus.ts.
  const done = {'Approved', 'PO Approved - Ready for SAP', 'Converted'};
  return done.contains('${order['status'] ?? ''}'.trim());
}

/// True once the sales manager has approved the order's rates, which is what
/// locks manual pricing. Adding a line afterwards is still allowed — it just
/// puts the order back in the manager's queue, because a line nobody priced is
/// worse than one nobody re-checked.
/// The general manager is exempt.
///
/// The lock exists so that a price the sales manager signed off cannot be
/// quietly moved afterwards by the rep who quoted it. Somebody still has to be
/// able to move it — a customer negotiates, a costing turns out wrong — and
/// that authority sits with the GM and nowhere else.
bool ratesLocked(Map<String, dynamic> order) =>
    !Session.I.isGM && (order['custom_rate_approved'] ?? 0) == 1;

double _numOf(dynamic v) =>
    v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);

/// Whether a reviewer may move [line]'s rate: any line whose rate nobody has
/// approved yet, and any line at all for the GM. The dashboard's
/// `rateEditable`, which the phone gained on 3 Dec 2026 (the user: the
/// manager and the GM may do on the phone whatever they may on the web).
///
/// SAP's price does not lock a line here. That lock is on the rep's order
/// form (`shared/DIVERGENCES.md`, "the order rate comes from SAP"); the
/// reviewer's correction is a separate decision and both apps allow it.
bool lineRateEditable(Map<String, dynamic> line, {required bool isGm}) =>
    isGm || _numOf(line['custom_rate_approved']) != 1;

/// What [line] comes to at [rate] per kg, or per can for solution, whose
/// `custom_total_weight` is litres (`lineAmountAt` on the dashboard).
double lineAmountAtRate(Map<String, dynamic> line, double rate) =>
    (isSolutionCategory(line[kFieldCategory])
        ? _numOf(line['qty'])
        : _numOf(line[kFieldWeight])) *
    rate;

/// The order's lines with the reviewer's rate corrections written in, as the
/// dashboard's `decideSalesOrder` writes them. [edits] is per kg (per can for
/// solution), keyed by the line's row name.
///
/// Asked of each line AS STORED: a correction to a line somebody approved
/// meanwhile is dropped unless the GM made it. An edited line keeps
/// `qty x rate == weight x rate per kg`, which is what makes the order total
/// agree with the proforma. Lines nobody edited go back exactly as they came.
/// [lock] stamps every line approved, which only the push to SAP does.
List<Map<String, dynamic>> applyRateEdits(
  List<dynamic> items,
  Map<String, double> edits, {
  required bool isGm,
  bool lock = false,
}) {
  return [
    for (final raw in items.whereType<Map>())
      () {
        final l = raw.cast<String, dynamic>();
        final next = {...l};
        final edited = edits['${l['name']}'];
        final current = _numOf(l[kFieldRatePerKg]);
        if (edited != null &&
            edited > 0 &&
            edited != current &&
            lineRateEditable(l, isGm: isGm)) {
          final qty = _numOf(l['qty']);
          final weight = _numOf(l[kFieldWeight]);
          final fallback = _numOf(l['price_list_rate']) > 0
              ? _numOf(l['price_list_rate'])
              : _numOf(l['rate']);
          final unit = isSolutionCategory(l[kFieldCategory])
              ? edited
              : (qty > 0 && weight > 0 ? edited * weight / qty : fallback);
          next.addAll({
            kFieldRatePerKg: edited,
            'price_list_rate': unit,
            'discount_percentage': 0,
            'discount_amount': 0,
            'rate': unit,
            'amount': (qty * unit * 100).roundToDouble() / 100,
          });
        }
        if (lock) next['custom_rate_approved'] = 1;
        return next;
      }(),
  ];
}

/// What a Manna Treads SAP rate is multiplied by to give the figure in the
/// item's rate box, or null when SAP does not price the item at all.
///
/// SAP's rates are per its own unit, GST-inclusive: per kg for tread rubber
/// and gum, whose box is per kg too (1). Solution's box is per CAN and SAP
/// holds it per LITRE, so its rate is SAP's x the tin size: Manna 30 at
/// 181/L is 5,430 a can. Solution was typed by hand until 20 Nov 2026, when
/// SAP first had solution prices (Price List 01, from 14 Nov 2026) and the
/// user asked for them. A solution item with no tin size is not priced: its
/// row already refuses it ([Product.isMisconfigured]).
/// `shared/fixtures/sap_catalogue_visibility.json` pins it (`rate_factor`).
double? sapRateFactor({required String rateUnit, required double packLitres}) {
  if (rateUnit == 'kg') return 1;
  if (rateUnit == 'can' && packLitres > 0) return packLitres;
  return null;
}

/// Whether an item belongs in a Manna Treads order screen's catalogue at all
/// (13 Nov 2026) — the rule `sap-pricing/README.md` already documents and
/// `shared/fixtures/sap_catalogue_visibility.json` pins: Manna Treads' SAP
/// has its quality ticked, it has a Price List 01 price, and Hi-Tech has an
/// active item of the same code and name (the twin). `manna_customer_rates`
/// already enforces all three together before it puts a code in its `rates`
/// answer, so [hasSapRate] stands in for the whole rule — a missing rate for
/// a per-kg Treads item means the rule failed, not just "type it by hand".
///
/// Three things keep an item visible regardless, because hiding it would
/// take away more than the rule means to:
///  - [isTreadsUnit] false, or [rateUnit] one SAP never prices (another unit,
///    or a family sold in a unit other than kg or the can). Solution, by the
///    can, was left alone here until 20 Nov 2026, when it began to take SAP's
///    price ([sapRateFactor]): one SAP has no price for is hidden now, as tread
///    rubber is - which takes the old I-14068/I-14069 off the Treads screen;
///  - [ratesAnswered] false or [ratesOffline] true: the catalogue could not be
///    checked this time (no signal, a server error, or the fetch never ran) —
///    an unpriced item beats a rep unable to order anything;
///  - [anySapRates] false: the answer came back with no prices at all.
///    `manna_customer_rates` answers that way, without an error, when the
///    party has no Manna Treads code or there is no copy of SAP's prices yet.
///    That is the whole price list missing, not one item failing the rule,
///    and hiding on it would empty the screen;
///  - [alreadyOnOrder] true: a manager editing an order must not watch a line
///    vanish because its price or twin was pulled after the order was raised.
///
/// Every doubt falls towards showing the item: the rate box still refuses a
/// per-kg Treads line with no SAP price, so showing too much costs a refusal,
/// while hiding too much leaves the rep with nothing to order.
bool sapCatalogueVisible({
  required bool isTreadsUnit,
  required String rateUnit,
  required bool ratesAnswered,
  required bool ratesOffline,
  required bool anySapRates,
  required bool alreadyOnOrder,
  required bool hasSapRate,
}) {
  if (!isTreadsUnit) return true;
  if (rateUnit != 'kg' && rateUnit != 'can') return true;
  if (!ratesAnswered || ratesOffline) return true;
  if (!anySapRates) return true;
  if (alreadyOnOrder) return true;
  return hasSapRate;
}

// A note on what this does and does not guarantee.
//
// Every check here runs on the phone, and the dashboard repeats it; nothing on
// the server re-runs it. They stop an honest rep from making a change the
// factory cannot act on. They do not stop a determined one. If that
// distinction ever starts to matter, the status gate belongs in a Before Save
// Server Script, which the site's plan has allowed since 7 September 2026.
