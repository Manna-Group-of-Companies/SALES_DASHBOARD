// Where an order stands, from first approval to the customer's invoice — read
// only from fields the apps, the SAP order sync and B1if already write.
//
//     Manager Approval → GM Approval → SAP Order Creation
//                         (escalated     → Pick List Generation → Order Processing
//                          orders only)
//
// The managers asked for this on 21 Nov 2026 and it went on the dashboard;
// the GM and the sales managers asked for it on their phones on 2 Dec 2026.
// The TypeScript twin is `client/src/domain/orderTrack.ts`. Both are held to
// `shared/fixtures/order_track.json`, the wording included, so a GM reading
// an order on the phone and on the dashboard reads the same words.
//
// **Nothing is inferred.** A stage is done only when a field says so; a field
// that is empty, missing on this site, or could not be read gives unknown or
// waiting, never done. A guessed status is worse than none. Read-only: nothing
// here writes anywhere.
//
// Which SAP: `custom_mt_sales_order` is Manna Treads SAP (the sales order to
// the end customer, PASS M); `custom_sap_sales_order` is Hi-Tech SAP (the
// factory's order, PASS A or PASS H). Neither is derived from the other.
// Done means invoiced: an invoice covering the whole order, or B1iF's
// `custom_sap_order_status = Dispatched` — a delivery is not dispatch.

import 'package:manna_field_sales/core/pick_list.dart';
import 'package:manna_field_sales/core/sap_order_state.dart';

enum StageKey { manager, gm, sap, pick, processing }

enum StageState { done, current, waiting, na, unknown }

/// Who the next step waits on. `office` is the office and SAP (the sync,
/// B1if, Hi-Tech's store).
enum Responsible { rep, salesManager, gm, office }

enum TrackOutcome { open, complete, cancelled, rejected }

const Map<StageKey, String> kStageLabel = {
  StageKey.manager: 'Manager Approval',
  StageKey.gm: 'GM Approval',
  StageKey.sap: 'SAP Order Creation',
  StageKey.pick: 'Pick List Generation',
  StageKey.processing: 'Order Processing',
};

/// The short names on the one-line track under an order card.
const Map<StageKey, String> kStageShort = {
  StageKey.manager: 'Manager',
  StageKey.gm: 'GM',
  StageKey.sap: 'SAP',
  StageKey.pick: 'Pick list',
  StageKey.processing: 'Processing',
};

const Map<StageState, String> kStateLabel = {
  StageState.done: 'Done',
  StageState.current: 'Current',
  StageState.waiting: 'Waiting',
  StageState.na: 'Not applicable',
  StageState.unknown: 'Not known',
};

const Map<Responsible, String> kResponsibleLabel = {
  Responsible.rep: 'Rep',
  Responsible.salesManager: 'Sales manager',
  Responsible.gm: 'GM',
  Responsible.office: 'Office / SAP',
};

/// The fixture's names for [Responsible].
String responsibleKey(Responsible? r) => switch (r) {
      Responsible.rep => 'rep',
      Responsible.salesManager => 'sales_manager',
      Responsible.gm => 'gm',
      Responsible.office => 'office',
      null => '',
    };

/// One Manna Pick List, as `manna_pick_lists` returns it.
class TrackPick {
  final String name;

  /// `Submitted` or `Cancelled`.
  final String status;

  /// `Pending` or `Approved`. Shown, never a step: since 9 Nov 2026 the sync
  /// no longer reads it, and Hi-Tech's store confirms the list in SAP.
  final String approvalStatus;
  final String sapPickList;
  final String hitechInvoice;
  final String mtGoodsReceipt;
  final String mtDelivery;
  final String sapError;

  const TrackPick({
    required this.name,
    this.status = '',
    this.approvalStatus = '',
    this.sapPickList = '',
    this.hitechInvoice = '',
    this.mtGoodsReceipt = '',
    this.mtDelivery = '',
    this.sapError = '',
  });

  /// A raw `manna_pick_lists` row.
  factory TrackPick.fromRow(Map m) => TrackPick(
        name: _clean(m['name']),
        status: _clean(m['status']),
        approvalStatus: _clean(m['approval_status']),
        sapPickList: _clean(m['sap_pick_list']),
        hitechInvoice: _clean(m['hitech_invoice']),
        mtGoodsReceipt: _clean(m['mt_goods_receipt']),
        mtDelivery: _clean(m['mt_delivery']),
        sapError: _clean(m['sap_sync_error']),
      );

  factory TrackPick.fromPickList(PickList l) => TrackPick(
        name: l.name,
        status: l.status,
        approvalStatus: l.approvalStatus,
        sapPickList: l.sapPickList,
        hitechInvoice: l.hitechInvoice,
        mtGoodsReceipt: l.mtGoodsReceipt,
        mtDelivery: l.mtDelivery,
        sapError: l.sapError,
      );
}

class TrackStage {
  final StageKey key;
  final StageState state;
  final String note;
  const TrackStage(this.key, this.state, this.note);
  String get label => kStageLabel[key]!;
}

class OrderTrack {
  final List<TrackStage> stages;

  /// DocNums, '' when that SAP does not have the order.
  final String sapMannaTreads;
  final String sapHitech;

  /// "Manna Treads SAP SO 588 · Hi-Tech SAP SO 551", or "Not in SAP yet".
  final String sapLine;

  /// What the order's pick lists say, in one line.
  final String pickList;
  final String actionText;
  final Responsible? actionWho;
  final TrackOutcome outcome;

  /// SAP has the order but it was never approved: the order sync sent it
  /// early (it did on 18 and 23 Nov 2026, from an old copy on the SAP
  /// server). Nothing may reach SAP before the manager — and the GM, when
  /// escalated — approves. Shown as a warning wherever the track is.
  final bool sentBeforeApproval;

  const OrderTrack({
    required this.stages,
    required this.sapMannaTreads,
    required this.sapHitech,
    required this.sapLine,
    required this.pickList,
    required this.actionText,
    required this.actionWho,
    required this.outcome,
    required this.sentBeforeApproval,
  });

  bool get inSap => sapMannaTreads.isNotEmpty || sapHitech.isNotEmpty;
}

/// Frappe reads an unset field back as null, '' or the string 'null'.
String _clean(dynamic v) {
  final s = '${v ?? ''}'.trim();
  return s == 'null' || s == 'undefined' ? '' : s;
}

const _pending = 'Pending Approval';
const _pendingRate = 'Pending Rate Approval';
const _poUploaded = 'PO Uploaded - Pending Approval';
const _none = 'No PO Yet';
const _pendingGm = 'Pending GM Approval';
const _finalApproval = 'Pending Final Approval';
const _approved = 'PO Approved - Ready for SAP';
const _rejected = 'Rejected';

const _beforeManager = [_pending, _poUploaded, _pendingRate];
const _notSent = [_none, ''];
const _pastManager = [_pendingGm, _finalApproval, _approved];
const _known = [..._beforeManager, ..._notSent, ..._pastManager, _rejected];

/// Pick-list status values B1iF writes before an order is fully invoiced.
const _picking = ['Partially Picked', 'Picked', 'Partially Dispatched'];

/// `2026-11-19 22:06:36` → `19-11-2026`. Anything else as it came.
String _day(String s) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(s);
  return m == null ? s : '${m[3]}-${m[2]}-${m[1]}';
}

/// The first `yyyy-mm-dd` in [v], or ''.
String _ymd(dynamic v) =>
    RegExp(r'^\d{4}-\d{2}-\d{2}').firstMatch(_clean(v))?[0] ?? '';

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// How far one submitted list has gone, from its own fields.
String _listProgress(TrackPick l) {
  if (_clean(l.mtDelivery).isNotEmpty) {
    return 'Delivered · Manna Treads DN ${_clean(l.mtDelivery)}';
  }
  if (_clean(l.mtGoodsReceipt).isNotEmpty) {
    return 'Manna Treads goods receipt ${_clean(l.mtGoodsReceipt)}';
  }
  if (_clean(l.hitechInvoice).isNotEmpty) {
    return 'Hi-Tech invoice ${_clean(l.hitechInvoice)}';
  }
  if (_clean(l.sapError).isNotEmpty) {
    return 'SAP refused it: ${_clean(l.sapError)}';
  }
  if (_clean(l.sapPickList).isNotEmpty) {
    return 'In SAP · SAP pick list ${_clean(l.sapPickList)}';
  }
  return _clean(l.approvalStatus) == 'Approved'
      ? 'Made · approved by production'
      : 'Made · not yet in SAP';
}

bool _isSubmitted(TrackPick l) {
  final s = _clean(l.status);
  return (s.isEmpty ? 'Submitted' : s) == 'Submitted';
}

/// The track for one order.
///
/// [order] is the raw Sales Order (`custom_po_status`, `custom_gm_approved_by`,
/// `custom_gm_approved_on`, `custom_mt_sales_order`, `custom_mt_sync_error`,
/// `custom_mt_invoice`, `custom_sap_sales_order`,
/// `custom_sap_sales_order_status`, `custom_sap_order_status`,
/// `custom_sap_invoice`, `custom_sap_sync_error`, `transaction_date`,
/// `delivery_date`). [pickLists] null means they could not be read. [today]
/// is the server's day (`yyyy-mm-dd`); without it the pick-list window is not
/// applied. [pickListsSince] is `Manna App Settings.pick_lists_since`.
OrderTrack orderTrack(
  Map<String, dynamic> order, {
  required List<TrackPick>? pickLists,
  String? today,
  String? pickListsSince,
}) {
  final po = _clean(order['custom_po_status']);
  final mt = _clean(order['custom_mt_sales_order']);
  final ht = _clean(order['custom_sap_sales_order']);
  final inSap = mt.isNotEmpty || ht.isNotEmpty;
  final b1ifStatus = _clean(order['custom_sap_order_status']);
  final cancelled = cancelledInSap(SapOrderState(
          salesOrderStatus: _clean(order['custom_sap_sales_order_status']))) ||
      b1ifStatus == 'Cancelled';
  final sapInvoice = _clean(order['custom_sap_invoice']);
  final mtInvoice = _clean(order['custom_mt_invoice']);
  final invoiceBits = [
    if (sapInvoice.isNotEmpty) 'Invoice $sapInvoice',
    if (mtInvoice.isNotEmpty) 'Manna Treads invoice $mtInvoice',
  ];
  final invoiced = invoiceBits.isNotEmpty || b1ifStatus == 'Dispatched';
  final gmBy = _clean(order['custom_gm_approved_by']);
  final gmOn = _clean(order['custom_gm_approved_on']);
  final gmNote =
      'Approved by ${gmBy.isEmpty ? 'the GM' : gmBy}${gmOn.isNotEmpty ? ' · ${_day(gmOn)}' : ''}';
  final lists = pickLists;
  final submitted = lists == null ? <TrackPick>[] : lists.where(_isSubmitted).toList();
  final hasList = submitted.isNotEmpty;
  final mtSyncError = _clean(order['custom_mt_sync_error']);
  final sapError = _clean(order['custom_sap_sync_error']).isNotEmpty
      ? _clean(order['custom_sap_sync_error'])
      : mtSyncError;
  // Hi-Tech picks orders older than pick_lists_since by hand; a list opens
  // two days before delivery. Both only where the field is known.
  final tooOld = !pickListIncludes(order['transaction_date'], pickListsSince);
  final opens = pickOpensOn(_ymd(order['delivery_date']));
  final opensOn = opens == null ? null : _iso(opens);
  final todayYmd = _ymd(today);
  final notOpenYet =
      todayYmd.isNotEmpty && opensOn != null && todayYmd.compareTo(opensOn) < 0;

  final sapLine = [
    if (mt.isNotEmpty) 'Manna Treads SAP SO $mt',
    if (ht.isNotEmpty) 'Hi-Tech SAP SO $ht',
  ].join(' · ');
  final sapText = sapLine.isEmpty ? 'Not in SAP yet' : sapLine;

  // SAP already has an order ERPNext still shows as waiting for approval (the
  // order sync sent it early, 18 and 23 Nov 2026). The user's call, 24 Nov
  // 2026: such an order shows its approval steps as passed — SAP is past
  // them — with the red warning and ERPNext's own status kept in the note.
  final sentBeforeApproval = inSap && po != _approved && !cancelled;
  final early = sentBeforeApproval &&
      (_beforeManager.contains(po) || _notSent.contains(po) || po == _pendingGm);
  final erpSays =
      'ERPNext still says ${po.isEmpty ? 'not sent for approval' : po}';

  // --- Manager -------------------------------------------------------------
  final (StageState, String) manager;
  if (early && po != _pendingGm) {
    manager = (StageState.done, 'Passed in SAP · $erpSays');
  } else if (_pastManager.contains(po)) {
    manager = (
      StageState.done,
      po == _pendingGm || gmBy.isNotEmpty || po == _finalApproval
          ? 'Sent to the GM'
          : 'Approved'
    );
  } else if (po == _rejected) {
    manager = (StageState.current, 'Rejected');
  } else if (_beforeManager.contains(po)) {
    manager = (
      StageState.current,
      po == _pendingRate ? 'Waiting for rate approval' : 'Waiting for the manager'
    );
  } else if (_notSent.contains(po)) {
    manager = (StageState.current, 'Not sent for approval');
  } else {
    manager = (StageState.unknown, 'Status "$po" not known');
  }

  // --- GM ------------------------------------------------------------------
  final (StageState, String) gm;
  if (early && po == _pendingGm) {
    gm = (StageState.done, 'Passed in SAP · $erpSays');
  } else if (po == _pendingGm) {
    gm = (StageState.current, 'Waiting for the GM');
  } else if (po == _finalApproval || gmBy.isNotEmpty) {
    gm = (StageState.done, gmNote);
  } else if (po == _rejected || !_known.contains(po)) {
    gm = (StageState.unknown, 'Not known');
  } else if (po == _approved) {
    gm = (StageState.na, 'No GM approval on record');
  } else {
    gm = (StageState.na, 'Not escalated');
  }

  // --- SAP order creation --------------------------------------------------
  final (StageState, String) sap;
  if (inSap) {
    sap = (
      StageState.done,
      cancelled
          ? '$sapText · Cancelled in SAP'
          : sentBeforeApproval
              ? '$sapText · sent before approval'
              : sapText
    );
  } else if (po == _approved) {
    sap = (
      StageState.current,
      sapError.isNotEmpty ? 'The SAP sync failed' : 'Waiting for the order sync'
    );
  } else if (!_known.contains(po)) {
    sap = (StageState.unknown, 'Not known');
  } else {
    sap = (StageState.waiting, 'After approval');
  }

  // --- Pick list -----------------------------------------------------------
  final String pickText;
  if (lists == null) {
    pickText = 'Not known';
  } else if (hasList) {
    pickText = submitted.map((l) => '${l.name} · ${_listProgress(l)}').join('; ');
  } else if (lists.isNotEmpty) {
    pickText = 'No pick list (${lists.length} cancelled)';
  } else {
    pickText = 'No pick list';
  }

  final (StageState, String) pick;
  if (hasList) {
    pick = (
      StageState.done,
      submitted.length == 1 ? submitted.first.name : '${submitted.length} pick lists'
    );
  } else if (cancelled) {
    pick = (StageState.na, 'Order cancelled in SAP');
  } else if (po != _approved && !invoiced) {
    // A pick list needs an approved order (manna_pick_list_submit refuses
    // anything else), even one SAP was sent early.
    pick = (
      StageState.waiting,
      early ? 'After approval in ERPNext' : 'After approval'
    );
  } else if (lists == null) {
    pick = (StageState.unknown, 'Pick lists could not be read');
  } else if (invoiced) {
    pick = (StageState.na, 'Invoiced without a pick list');
  } else if (_picking.contains(b1ifStatus)) {
    // Hi-Tech picks an older-route order by hand in SAP; B1iF still reports it.
    pick = (StageState.na, 'Picked in SAP without a pick list');
  } else if (ht.isNotEmpty && tooOld) {
    pick = (
      StageState.na,
      'Only orders from ${_day(_ymd(pickListsSince))} get one'
    );
  } else if (ht.isNotEmpty && notOpenYet) {
    pick = (StageState.waiting, 'Opens on ${_day(opensOn)}');
  } else if (ht.isNotEmpty) {
    pick = (StageState.current, 'Not made yet');
  } else if (mt.isNotEmpty) {
    pick = (StageState.waiting, "Needs Hi-Tech's sales order first");
  } else {
    pick = (StageState.waiting, 'After SAP');
  }

  // --- Order processing ----------------------------------------------------
  final (StageState, String) processing;
  if (invoiced) {
    processing = (
      StageState.done,
      invoiceBits.isEmpty ? 'Dispatched (SAP)' : invoiceBits.join(' · ')
    );
  } else if (cancelled) {
    processing = (StageState.na, 'Order cancelled in SAP');
  } else if (hasList || _picking.contains(b1ifStatus)) {
    processing = (
      StageState.current,
      b1ifStatus.isNotEmpty && b1ifStatus != 'In SAP' ? 'SAP: $b1ifStatus' : 'Picking'
    );
  } else {
    processing = (StageState.waiting, 'After the pick list');
  }

  // --- Outcome and the next step -------------------------------------------
  var outcome = TrackOutcome.open;
  Responsible? who;
  String text;
  // The oldest submitted list not yet delivered is the one the next step is
  // about.
  TrackPick? open;
  for (final l in submitted.reversed) {
    if (_clean(l.mtDelivery).isEmpty) {
      open = l;
      break;
    }
  }
  if (invoiced) {
    outcome = TrackOutcome.complete;
    text = 'None — the order is invoiced';
  } else if (cancelled) {
    outcome = TrackOutcome.cancelled;
    text = 'None — cancelled in SAP';
  } else if (po == _rejected) {
    outcome = TrackOutcome.rejected;
    if (inSap) {
      who = Responsible.office;
      text = 'Rejected, but $sapText is still open — cancel it in SAP';
    } else {
      who = Responsible.rep;
      text = 'Rejected — change the order and send it again';
    }
  } else if (!_known.contains(po)) {
    text = 'Not known';
  } else if (early && ht.isEmpty) {
    who = Responsible.office;
    text = mtSyncError.isNotEmpty
        ? "Hi-Tech's sales order not made: $mtSyncError"
        : "Waiting for Hi-Tech's sales order (B1if)";
  } else if (early) {
    // manna_pick_list_submit refuses a list until ERPNext says approved.
    who = po == _pendingGm ? Responsible.gm : Responsible.salesManager;
    text = 'Approve it in ERPNext too — the pick list needs that approval';
  } else if (_notSent.contains(po)) {
    who = Responsible.rep;
    text = 'Send it for approval';
  } else if (po == _pendingRate) {
    who = Responsible.salesManager;
    text = 'Approve the rates';
  } else if (_beforeManager.contains(po)) {
    who = Responsible.salesManager;
    text = 'Approve, reject or send to the GM';
  } else if (po == _pendingGm) {
    who = Responsible.gm;
    text = 'Approve or reject';
  } else if (po == _finalApproval) {
    who = Responsible.salesManager;
    text = 'Push to SAP (the GM may also push it)';
  } else if (!inSap) {
    who = Responsible.office;
    text = sapError.isNotEmpty
        ? 'Fix the SAP sync: $sapError'
        : 'Waiting for the order sync to create it in SAP';
  } else if (ht.isEmpty) {
    who = Responsible.office;
    text = mtSyncError.isNotEmpty
        ? "Hi-Tech's sales order not made: $mtSyncError"
        : "Waiting for Hi-Tech's sales order (B1if)";
  } else if (lists == null) {
    text = 'Not known — pick lists could not be read';
  } else if (!hasList && _picking.contains(b1ifStatus)) {
    who = Responsible.office;
    text = 'SAP: $b1ifStatus — waiting for delivery and the invoice';
  } else if (!hasList && tooOld) {
    who = Responsible.office;
    text = 'Older than pick lists — Hi-Tech picks it in SAP';
  } else if (!hasList && notOpenYet) {
    who = Responsible.rep;
    text = 'Make the pick list from ${_day(opensOn)} (two days before delivery)';
  } else if (!hasList) {
    who = Responsible.rep;
    text = 'Make the pick list';
  } else if (open != null && _clean(open.sapError).isNotEmpty) {
    who = Responsible.office;
    text = 'Pick list ${open.name}: ${_clean(open.sapError)}';
  } else if (open != null && _clean(open.sapPickList).isEmpty) {
    who = Responsible.office;
    text = 'Waiting for SAP to take pick list ${open.name}';
  } else if (open != null && _clean(open.hitechInvoice).isEmpty) {
    who = Responsible.office;
    text = "Hi-Tech's store to confirm SAP pick list ${_clean(open.sapPickList)}";
  } else if (open != null) {
    who = Responsible.office;
    text = "Waiting for Manna Treads' delivery for ${open.name}";
  } else {
    who = Responsible.office;
    text = 'Delivered — waiting for the customer invoice';
  }

  return OrderTrack(
    stages: [
      TrackStage(StageKey.manager, manager.$1, manager.$2),
      TrackStage(StageKey.gm, gm.$1, gm.$2),
      TrackStage(StageKey.sap, sap.$1, sap.$2),
      TrackStage(StageKey.pick, pick.$1, pick.$2),
      TrackStage(StageKey.processing, processing.$1, processing.$2),
    ],
    sapMannaTreads: mt,
    sapHitech: ht,
    sapLine: sapText,
    pickList: pickText,
    actionText: text,
    actionWho: who,
    outcome: outcome,
    sentBeforeApproval: sentBeforeApproval,
  );
}

/// "Rep (Amjad Pr)", "Sales manager", or '' when nothing waits on anyone.
String responsibleText(Responsible? who, [String? repName]) {
  if (who == null) return '';
  if (who == Responsible.rep && _clean(repName).isNotEmpty) {
    return 'Rep (${_clean(repName)})';
  }
  return kResponsibleLabel[who]!;
}

/// `manna_pick_lists` returns at most this many, newest first.
const int kPickListReadLimit = 200;

/// The orders' pick lists, from one read of `manna_pick_lists`, or null for
/// an order whose lists may not be in it.
///
/// The endpoint returns the newest [limit] lists. When it returned fewer, the
/// read is complete and an order with none really has none. When it returned
/// [limit], an order not in it may have older ones, so it is null — not
/// known — rather than "no pick list".
Map<String, List<T>?> pickListsByOrder<T>(
    List<T>? lists, List<String> orderIds, String Function(T) orderOf,
    {int limit = kPickListReadLimit}) {
  final complete = lists != null && lists.length < limit;
  return {
    for (final id in orderIds)
      id: () {
        final mine = lists == null
            ? <T>[]
            : lists.where((l) => orderOf(l) == id).toList();
        return mine.isNotEmpty ? mine : (complete ? <T>[] : null);
      }(),
  };
}
