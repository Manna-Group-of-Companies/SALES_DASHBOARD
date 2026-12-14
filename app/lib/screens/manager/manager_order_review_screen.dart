// What the sales manager sees before an order is allowed anywhere near
// production.
//
// Approving used to be a yes/no on a card in a list, which is a thin basis for
// a decision that fixes the price permanently and commits stock. This screen
// puts the three things that decision actually depends on in front of them:
//
//   - what the customer already owes, against their limit;
//   - what each line is drawing from minimum stock, who is holding it, and
//     whether there is older stock of the same product that should go out
//     instead;
//   - whether *each line* deserves the held-back stock, or should wait for a
//     production run.
//
// That last decision is per line and not per order. An order can carry six
// products that are all on the minimum-stock list, and the manager may want two
// of them out of the pool today and the rest made to order.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:manna_field_sales/core/app_bus.dart';
import 'package:manna_field_sales/core/credit.dart';
import 'package:manna_field_sales/core/credit_commitment.dart';
import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/payment_commitment.dart';
import 'package:manna_field_sales/core/proforma_columns.dart';
import 'package:manna_field_sales/core/proforma_release.dart';
import 'package:manna_field_sales/core/utils.dart';
import 'package:manna_field_sales/core/week.dart';
import 'package:manna_field_sales/core/order_rules.dart';
import 'package:manna_field_sales/core/order_track.dart';
import 'package:manna_field_sales/core/pick_list.dart';
import 'package:manna_field_sales/core/sap_order_state.dart';
import 'package:manna_field_sales/widgets/order_track_view.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/widgets/commitment_thread.dart';
import 'package:manna_field_sales/widgets/gm_condition_dialog.dart';
import 'package:manna_field_sales/widgets/reject_reason_dialog.dart';
import 'package:manna_field_sales/models/min_stock.dart';
import 'package:manna_field_sales/models/product_category.dart';
import 'package:manna_field_sales/screens/orders/order_screen.dart';
import 'package:manna_field_sales/screens/requests/payment_commitments_screen.dart'
    show CommitmentRecordCard;
import 'package:manna_field_sales/models/order_ref.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/widgets/sap_sent_chips.dart';
import 'package:manna_field_sales/widgets/sync_all_button.dart';
import 'package:manna_field_sales/core/sap_sent.dart';

/// What the review's rate box lets through: a figure with at most two
/// decimals, as the rep's own rate box allows. Commas and spaces are dropped
/// first rather than ending the figure, because the second filter keeps only
/// its first match: a pasted "5,430" would otherwise become "5" (solution is
/// priced per can, in the thousands).
final List<TextInputFormatter> reviewRateFormatters = [
  FilteringTextInputFormatter.deny(RegExp(r'[,\s]')),
  FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
];

/// The rate a review box's text stands for, or null when it stands for none:
/// blank, zero or a bare dot. Such a box holds the decision back rather than
/// letting the line go at the stored rate while the box shows something else.
double? reviewRateOf(String text) {
  final n = double.tryParse(text.trim());
  return n == null || n <= 0 ? null : n;
}

class ManagerOrderReviewScreen extends StatefulWidget {
  final String orderName;

  /// True for an order taken against a lead. The review is the same — same
  /// lines, same minimum stock, same per-line fulfilment decision — but
  /// approving one also converts the lead and raises the Sales Order, and it
  /// is refused until the lead is complete enough to invoice.
  final bool isLead;

  const ManagerOrderReviewScreen({
    super.key,
    required this.orderName,
    this.isLead = false,
  });

  @override
  State<ManagerOrderReviewScreen> createState() =>
      _ManagerOrderReviewScreenState();
}

class _ManagerOrderReviewScreenState extends State<ManagerOrderReviewScreen> {
  late Future<void> _init;
  Map<String, dynamic> _order = {};
  Map<String, dynamic> _customer = {};

  /// The server's word on where this order goes (the 10-day payment
  /// commitment ladder, 17 Nov 2026); null until read, or for a lead.
  Map<String, dynamic>? _route;

  /// Where the order stands in SAP and who acts next (2 Dec 2026), as the
  /// dashboard's order page shows it. Null for a lead order.
  OrderTrack? _track;
  Map<String, MinStock> _stock = {};
  Map<String, Product> _products = {};
  bool _busy = false;

  /// The GM's decision, on the page as the dashboard has it (3 Dec 2026, the
  /// user) rather than in a dialog behind the button. Seeded once from the
  /// rep's commitment; a reload after a sync must not wipe what the GM typed.
  final _gmTerms = TextEditingController();
  final _gmNote = TextEditingController();
  DateTime? _gmDue;
  bool _gmSeeded = false;
  String? _gmTermsError;

  @override
  void initState() {
    super.initState();
    _init = _load();
    SapSyncAll.epoch.addListener(_reload);
  }

  @override
  void dispose() {
    SapSyncAll.epoch.removeListener(_reload);
    _gmTerms.dispose();
    _gmNote.dispose();
    super.dispose();
  }

  /// Fresh figures after a sync, so the credit picture the decision rests on
  /// is SAP's latest rather than what the screen opened with.
  void _reload() {
    if (mounted && !_busy) setState(() => _init = _load());
  }

  /// What a lead order is still missing before it can be approved. Empty for a
  /// customer order, and for a lead that is already complete.
  List<String> _missing = const [];

  bool get _isLead => widget.isLead;

  Future<void> _load() async {
    // Every load starts from the stored rates, as the dashboard's does. Typed
    // corrections carried past a reload kept counting after their boxes had
    // gone: an order the GM approved meanwhile showed the corrected amounts
    // while the push went at the GM's figures.
    _rateEdits.clear();
    _badRateText.clear();
    _order = _isLead
        ? await Api.getLeadOrder(widget.orderName)
        : await Api.getOrder(widget.orderName);
    // The rep sees a double tick once a manager has opened it.
    if (!_isLead && Session.I.isManager) {
      Api.markOrderSeen(widget.orderName, '${_order['custom_po_status'] ?? ''}');
    }

    final party = _isLead ? '${_order['lead']}' : '${_order['customer']}';
    final results = await Future.wait([
      _isLead ? Api.getLeadDoc(party) : Api.getCustomerDoc(party),
      Api.getMinimumStock(),
      Api.getItems(),
    ]);
    _customer = results[0] as Map<String, dynamic>;
    _stock = results[1] as Map<String, MinStock>;
    _products = {
      for (final d in results[2] as List<Map<String, dynamic>>)
        '${d['name']}': Product(d)
    };
    // A lead becomes a customer at approval and is invoiced straight after, so
    // it has to carry what an invoice needs before the manager can say yes.
    _missing = _isLead ? missingLeadDetails(_customer) : const [];
    if (!_isLead) {
      try {
        _route = await Api.getOrderRoute(widget.orderName);
      } catch (_) {
        // Unreadable: the old reading below holds (needs the GM), never Approve.
        _route = null;
      }
      // This order's own pick lists, read by order (no 200-list ceiling).
      // Read-only; a failure leaves them "Not known".
      final extras = await Future.wait<Object?>([
        Api.pickListsOrNull(salesOrder: widget.orderName),
        Api.pickListsSince(),
      ]);
      _track = trackForRow(_order, extras[0] as List<PickList>?,
          pickListsSince: extras[1] as String);
      if (!_gmSeeded) {
        _gmSeeded = true;
        // The rep's words are the GM's starting point: approving as-is is the
        // common case, and retyping them is how they get changed by accident.
        _gmTerms.text = _s(_order['custom_credit_commitment']);
        _gmDue = DateTime.parse(defaultConditionDue(
            _order['custom_credit_commitment_due'], serverNow()));
      }
      // Held to 10 days when the approval is a payment commitment, so the
      // default is never a date the save refuses. On every load, as the
      // dashboard does: the route that sets the cap may have been unreadable
      // on the first.
      final cap = _gmDueCap;
      if (cap != null && _gmDue != null && _gmDue!.isAfter(cap)) _gmDue = cap;
    }
  }

  /// The latest payment date the GM may give, or null when there is no cap.
  DateTime? get _gmDueCap {
    if (!_gmNeedsCommitment) return null;
    final t = serverNow();
    return DateTime(t.year, t.month, t.day).add(const Duration(days: 10));
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m), duration: const Duration(seconds: 4)));

  List<Map<String, dynamic>> get _items =>
      ((_order['items'] as List?) ?? []).cast<Map<String, dynamic>>();

  /// What the customer owes and may owe, read the way [creditEscalates] reads
  /// them: the stored total, or the buckets when SAP left the total at zero.
  /// Reading the stored total alone (until 26 Sep 2026) offered Approve on an
  /// order the save then refused as over the limit — and never Send to GM — so
  /// such an order could not move at all.
  double get _outstanding => agingOf(_customer).total;
  double get _limit => agingOf(_customer).creditLimit;
  /// What a line is worth.
  ///
  /// It went through `lineAfterDiscount` until 17 September 2026, which
  /// preferred the stored `amount` and fell back to qty x rate. The same
  /// fallback applies, and for the same reason — `amount` is not always
  /// written on a custom child table — but there is no discount to apply.
  ///
  /// A rate the reviewer has typed but not yet saved counts at its new figure,
  /// so the total and the credit picture show its effect before the decision
  /// (as the dashboard's review does).
  double _lineAmount(Map<String, dynamic> it) {
    final moved = _movedRate(it);
    if (moved != null) return lineAmountAtRate(it, moved);
    final amount = _num(it['amount']);
    if (amount > 0) return amount;
    return _num(it['qty']) * _num(it['rate']);
  }

  /// The reviewer's corrections to line rates, per kg (per can for solution),
  /// by line row name. They save with the decision and nowhere else, as on
  /// the dashboard (3 Dec 2026).
  final Map<String, double> _rateEdits = {};

  /// Boxes holding text that is not a rate above zero, by line row name, with
  /// that text. Such a box saves nothing, so the decisions that save rates
  /// wait until it is put right: "5,430" used to be dropped without a word,
  /// and Approve & Push locked the rep's rate. The text is kept so a box
  /// rebuilt after scrolling away shows what was typed, not the stored rate.
  final Map<String, String> _badRateText = {};

  /// The corrected rate for [it], or null when it has none that would save.
  double? _movedRate(Map<String, dynamic> it) {
    final e = _rateEdits['${it['name']}'];
    if (e == null || e <= 0 || e == _num(it['custom_rate_per_kg'])) return null;
    if (!_ratesStatusOpen) return null;
    return lineRateEditable(it, isGm: Session.I.isGM) ? e : null;
  }

  bool get _ratesMoved => _items.any((it) => _movedRate(it) != null);

  /// The status half of [_ratesOpen]: a customer order still undecided by
  /// this login's lights, before the GM's approval (the push goes at the GM's
  /// figures) - the dashboard's `statusAllowsEdit`. Apart from [_ratesOpen]
  /// because [_movedRate] asks it, and [_acts] reaches [_movedRate] through
  /// [_escalates] and the order total, so asking [_ratesOpen] there would
  /// recurse for ever whenever the route is unread.
  bool get _ratesStatusOpen {
    if (_isLead || _approved || _gmApproved || _rejected || _cancelled) {
      return false;
    }
    final role =
        orderRoleOf(isGM: Session.I.isGM, isManager: Session.I.isManager);
    return statusAllowsEdit(_order['custom_po_status'], role);
  }

  /// Whether this login may correct rates here now: [_ratesStatusOpen] plus
  /// a decision that would carry the rates, since nothing else saves them.
  bool get _ratesOpen {
    if (!_ratesStatusOpen) return false;
    final a = _acts;
    return a.approve || a.escalate || a.gmApprove || a.gmPush;
  }

  /// A box holds something that is not a rate: the decisions that would save
  /// the rates wait (a rejection saves none, so it does not).
  bool get _ratesUnreadable => _badRateText.isNotEmpty;

  /// Only what would actually save, so a box typed back to its old figure
  /// sends nothing.
  Map<String, double> get _rateEditsToSave => {
        for (final it in _items)
          if (_movedRate(it) != null) '${it['name']}': _movedRate(it)!,
      };

  /// What the customer will be invoiced. The credit limit is checked against
  /// this, and the rep's rate is already the rate after discount.
  double get _orderTotal =>
      _items.fold<double>(0, (sum, it) => sum + _lineAmount(it));

  /// What the customer would owe if this order shipped. The limit question is
  /// not "do they owe too much now" but "will they after this".
  double get _projected => _outstanding + _orderTotal;
  bool get _overLimit => _limit > 0 && _projected > _limit;

  /// A decision is outstanding unless the order is actually approved. Read off
  /// the status rather than the rate flag: a rep who edits an approved order
  /// sends it back here, and it has to look like work to do again.
  ///
  /// A lead order keeps its decision in `status`, so it is asked through
  /// [orderSignedOff]; read as a Sales Order it looked undecided for ever and
  /// offered Approve again, which raises a second Sales Order.
  bool get _approved =>
      _isLead ? orderSignedOff(_order, isLead: true) : orderApproved(_order);

  bool get _rejected =>
      '${_isLead ? _order['status'] : _order['custom_po_status']}'.trim() ==
      'Rejected';

  /// True when the sales manager cannot finish this alone.
  ///
  /// Over the customer's credit limit is a decision about how much this
  /// business is willing to be owed, which is above a sales manager. A lead has
  /// no limit and no trading history, so there is nothing to be over — and a
  /// GM asked to approve credit for a party nobody has ever invoiced would be
  /// deciding on no information at all.
  ///
  /// Since 11 Oct 2026 also when the customer has invoices overdue past their
  /// payment terms (credit.json `past_terms`), limit or no limit.
  ///
  /// Since 17 Nov 2026 the server's route decides (payment_commitment.json):
  /// only 'gm' needs the GM; an order that needs a commitment the manager
  /// approves with one. Until the route is read, the old reading holds.
  /// An order already with the GM stays the GM's until the server says the
  /// reason has gone - never handed back on the phone's own reading.
  bool get _escalates =>
      !_isLead &&
      (_route != null
          ? '${_route!['route']}' == 'gm'
          : ('${_order['custom_po_status'] ?? ''}'.trim() == 'Pending GM Approval' ||
              _overLimit ||
              _pastTerms));

  /// The manager may approve, but only with a payment commitment of at most
  /// 10 days.
  bool get _needsCommitment =>
      !_isLead && !_gmApproved && _route != null && '${_route!['route']}' == 'manager_commitment';

  /// The GM's approval of an order needing a credit decision is another
  /// 10-day commitment: their condition's words and date are it.
  bool get _gmNeedsCommitment {
    if (_isLead || _route == null) return false;
    final needs = (_route!['needs'] as Map?) ?? const {};
    return needs['needs'] == true || _route!['gm_lock'] == true;
  }

  /// Overdue past the customer's SAP payment terms — the second reason an
  /// order goes to the GM. Read through core/credit.dart, like the limit.
  bool get _pastTerms => escalationOf(_customer, _orderTotal).pastTerms;

  /// The GM has approved the credit and handed the order back: the sales
  /// manager's one move is Push to SAP, and the credit figures no longer send
  /// it anywhere else.
  bool get _gmApproved =>
      !_isLead && '${_order['custom_po_status']}' == kPoFinalApproval;

  /// What this login may do to the order, by the rule the dashboard and
  /// `Api.approveSalesOrderPO` also apply (credit_commitment.json). The GM
  /// approves what reaches them rather than being offered "Send to GM" on an
  /// order already escalated to them; a sales manager never approves an
  /// over-limit order, and once it is with the GM does not decide it at all.
  OrderActions get _acts => orderActions(
      role: orderRoleOf(isGM: Session.I.isGM, isManager: Session.I.isManager),
      poStatus: _order['custom_po_status'],
      overLimit: _escalates);

  bool get _cancelled =>
      !_isLead && cancelledInSap(SapOrderState.fromOrder(_order));

  /// Cancelled outranks approved: an order SAP cancelled after approval was
  /// shown in approval green until 11 Oct 2026, and read as good news.
  Color get _statusColour => _cancelled || _rejected
      ? Colors.red.shade700
      : _approved
          ? Colors.green.shade700
          : Colors.orange.shade800;

  static double _num(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);

  /// Frappe reads an unset field back as null, '' or the string 'null'.
  static String _s(dynamic v) {
    final s = '${v ?? ''}'.trim();
    return s == 'null' ? '' : s;
  }
  static int _int(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse('${v ?? ''}') ?? 0);

  // ------------------------------------------------------------ actions ---

  Future<void> _edit() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => OrderScreen(
                party: _isLead
                    ? OrderParty.lead(_customer.isNotEmpty
                        ? _customer
                        : {'name': _order['lead']})
                    : OrderParty.customer(_customer.isNotEmpty
                        ? _customer
                        : {'name': _order['customer']}),
                existingOrder: _order,
              )),
    );
    if (mounted) setState(() => _init = _load());
  }

  /// Throw the order away, for the sales manager or the GM while it still
  /// waits on their decision (the user, 14 Dec 2026) — see [canDeleteOrder].
  /// `Api.deleteOrder` asks again of the order as stored when it is sent, so
  /// one approved meanwhile, or while the phone had no signal, is refused.
  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this order?'),
        content: Text(
            'Delete ${widget.orderName}${_s(_order['custom_sales_person']).isEmpty ? '' : ', raised by ${_s(_order['custom_sales_person'])}'}? This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep it')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await Api.deleteOrder(widget.orderName);
      if (!mounted) return;
      AppBus.I.bump();
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack(humanError(e));
    }
  }

  // Switching a line between minimum stock and new production was removed:
  // the pool goes to whoever booked it first, so there was never really a
  // choice to make here. `Api.setLineFulfilmentMode` is left in place — it is
  // still the only correct way to move a line between the two pools, should a
  // reason to do that deliberately ever appear.

  /*
   * `_editDiscount` stood here until 17 September 2026.
   *
   * It asked for a percentage rather than a rate — a manager negotiating says
   * "give them five percent", and making them work out 6,976.80 from 7,344 by
   * hand is how the wrong number gets typed — and wrote it straight away.
   *
   * The feature is gone from both apps. The rep types the rate AFTER discount,
   * so the rate on the line is the whole price and a manager who wants to move
   * it edits the rate.
   */

  /// The GM's approval of a customer order: on the rep's commitment, which
  /// becomes their condition. The dialog is the confirmation. Since 7 Dec
  /// 2026 it is always the push to SAP: the approval that handed the order
  /// back to the sales manager is gone.
  Future<void> _gmApprove({bool push = true}) async {
    // Taken before the dialog: a sync settling while it is open reloads the
    // order and clears the boxes, and the approval must still carry the
    // rates that were on screen when it was pressed.
    final rates = _rateEditsToSave;
    final terms = await askGmCondition(context,
        party: '${_customer['customer_name'] ?? _order['customer'] ?? ''}',
        rep: '${_order['custom_sales_person'] ?? 'the rep'}',
        commitment: _order['custom_credit_commitment'],
        commitmentDue: _order['custom_credit_commitment_due'],
        push: push,
        // As [_gmCommit] checks it, so the dialog offers no date it refuses.
        paymentCommitment: _gmNeedsCommitment && !_gmApproved);
    if (terms == null || !mounted) return;
    return _gmCommit(terms, push: push, rateEdits: rates);
  }

  /// The GM's approval from the form on the page: the same save as the
  /// dialog's, plus the comment to the sales manager, posted first so it sits
  /// in the thread beside the commitment (as the dashboard does).
  Future<void> _gmApproveFromForm({required bool push}) async {
    final text = _gmTerms.text.trim();
    final problem =
        approvalConditionProblem(_order['custom_credit_commitment'], text);
    if (problem != null) {
      setState(() => _gmTermsError = problem);
      return;
    }
    final due = _gmDue ?? serverNow();
    return _gmCommit(GmApproval(text, isoDate(due)),
        push: push, note: _gmNote.text.trim(), rateEdits: _rateEditsToSave);
  }

  Future<void> _gmCommit(GmApproval terms,
      {bool push = true,
      String note = '',
      required Map<String, double> rateEdits}) async {
    if (_gmNeedsCommitment && !_gmApproved) {
      // Server time, as the date was offered and as the save judges it: on
      // the phone's clock a day out, the capped default read as too long.
      final problem = pcCheckApproval(
          approvedOn: _isoDay(serverNow()), commitment: terms.dueIso, remarks: terms.condition);
      if (problem != null) {
        _snack(problem == 'remarks'
            ? 'Write the condition: it is the payment commitment for this order.'
            : '${kPcMessages[problem]} The due date is the payment commitment date.');
        return;
      }
    }

    setState(() => _busy = true);
    try {
      if (_gmNeedsCommitment && !_gmApproved) {
        await Api.givePaymentCommitment(widget.orderName, terms.dueIso, terms.condition,
            customerName: '${_customer['customer_name'] ?? ''}');
      }
      if (note.isNotEmpty) {
        await Api.addCreditComment(salesOrder: widget.orderName, comment: note);
        _gmNote.clear();
      }
      final saved = await Api.approveEscalatedOrder(widget.orderName,
          condition: terms.condition,
          dueDateIso: terms.dueIso,
          push: push,
          rateEdits: _gmApproved ? const {} : rateEdits);
      if (!mounted) return;
      if (saved == false) {
        // The approval stands, so the order will not come back to be approved
        // again. The retry writes the condition alone, and outlives this
        // screen because the messenger belongs to the app.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 12),
          content: const Text('Approved. Condition not saved.'),
          action: SnackBarAction(
            label: 'Retry',
            onPressed: () => Api.addCreditCondition(
              customer: '${_order['customer']}',
              salesPerson: '${_order['custom_sales_person']}',
              condition: terms.condition,
              dueDateIso: terms.dueIso,
              salesOrder: widget.orderName,
            ),
          ),
        ));
      } else {
        _snack(push
            ? (saved == true
                ? 'Approved and sent to SAP. The condition is on the rep’s phone.'
                : 'Approved and sent to SAP.')
            : saved == true
                ? 'Approved — back with the sales manager to push to SAP. The '
                    'condition is on the rep’s phone.'
                : 'Approved — back with the sales manager to push to SAP.');
      }
      Navigator.pop(context, true);
    } catch (e) {
      _snack(humanError(e));
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _decide(bool approve) async {
    // A lead that cannot be invoiced cannot be approved. Refused here rather
    // than left to fail deep inside the conversion, so the manager is told
    // exactly what to chase the rep for.
    if (approve && _isLead && _missing.isNotEmpty) {
      _snack('Cannot approve — the lead still needs its '
          '${_missing.join(', ').toLowerCase()}.');
      return;
    }

    if (approve && !_isLead && Session.I.isGM) return _gmApprove(push: true);

    // Over the limit escalates — unless the GM has already approved it, when
    // the only thing left is the push.
    final escalating = approve && _escalates && !_gmApproved;

    // Taken before the questions below: a sync settling while one is open
    // reloads the order and clears the boxes, and the decision must still
    // carry the rates that were on screen when it was pressed.
    final rates = _rateEditsToSave;

    // Asked before anything is written. Kept to a line each: the screen
    // above already shows what the decision rests on.
    String gmNote = '';
    String rejectReason = '';
    ({String date, String remarks})? commitment;
    if (approve && _gmApproved) {
      final by = _s(_order['custom_gm_approved_by']);
      final ok = await _confirm('Push to SAP?',
          '${by.isEmpty ? 'The GM' : by} approved the credit. Rates become final.');
      if (ok != true) return;
    } else if (escalating) {
      final note = await _askGmNote();
      if (note == null) return;
      gmNote = note;
    } else if (approve && _needsCommitment) {
      final pc = await _askCommitment();
      if (pc == null) return;
      commitment = pc;
    } else if (approve) {
      final ok = await _confirm(
        _isLead ? 'Approve and convert?' : 'Approve this order?',
        [
          if (_isLead) 'The lead becomes a customer.',
          if (_overLimit) 'This takes the customer past their credit limit.',
          'Rates become final.',
        ].join(' '),
      );
      if (ok != true) return;
    } else if (_isLead) {
      final ok = await _confirm('Reject this order?', 'It goes back to the rep.',
          action: 'Reject', destructive: true);
      if (ok != true) return;
    } else {
      final withdrawing = Session.I.isGM && _gmApproved;
      final d = await askRejectReason(context,
          title: withdrawing ? 'Withdraw your approval?' : 'Reject this order?',
          body: withdrawing
              ? 'The order is rejected and its condition closed. It goes back '
                  'to the rep.'
              : 'It goes back to the rep.',
          action: withdrawing ? 'Withdraw' : 'Reject');
      if (d == null) return;
      rejectReason = d.reason;
    }

    setState(() => _busy = true);
    try {
      if (_isLead) {
        final done = await Api.approveLeadOrder(widget.orderName, approve);
        if (!mounted) return;
        if (done.held) {
          // Raised, but the server held it from SAP (3 Dec 2026): it is back
          // in the Manager's own queue, so "approved" would send them away
          // from it. Long enough to read the reason; the messenger is the
          // app's, so it outlives this screen.
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            duration: const Duration(seconds: 12),
            content: Text('Converted to customer ${done.customer}. Sales Order '
                '${done.salesOrder} waits for approval. '
                '${done.heldMessage ?? ''}'),
          ));
        } else {
          _snack(approve
              ? (done.customer == null
                  ? 'Approved.'
                  : 'Approved — converted to customer ${done.customer}.')
              : 'Rejected.');
        }
        Navigator.pop(context, true);
        return;
      }
      if (escalating) {
        // The note first, as the dashboard does: the GM reads the thread when
        // the order lands, so it has to be there before it does.
        if (gmNote.isNotEmpty) {
          await Api.addCreditComment(
              salesOrder: widget.orderName, comment: gmNote);
        }
        // A corrected rate travels to the GM with the order rather than being
        // dropped on the way. Only an approval locks it.
        await Api.escalateSalesOrderPOToGM(widget.orderName,
            rateEdits: rates);
        _snack('Sent to the GM.');
      } else {
        // The reason first, so it is on the record even if the rejection has
        // to be pressed again (the dashboard's order).
        if (!approve && rejectReason.isNotEmpty) {
          await Api.addCreditComment(
              salesOrder: widget.orderName, comment: 'Rejected: $rejectReason');
        }
        if (commitment != null) {
          // First, so the approval's save finds it (the server refuses an
          // approval that needs one without it).
          await Api.givePaymentCommitment(widget.orderName, commitment.date, commitment.remarks,
              customerName: '${_customer['customer_name'] ?? ''}');
        }
        await Api.approveSalesOrderPO(widget.orderName, approve,
            rateEdits: approve ? rates : const {});
        _snack(approve
            ? (_gmApproved ? 'Pushed to SAP.' : 'Approved.')
            : 'Rejected.');
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      _snack(humanError(e));
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _isoDay(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The payment commitment the manager approves this order with: a date at
  /// most 10 days away and remarks, both required (payment_commitment.json).
  Future<({String date, String remarks})?> _askCommitment() async {
    final needs = (_route?['needs'] as Map?) ?? const {};
    final why = [
      if (needs['overdue30'] == true) 'Overdue more than 30 days past the payment terms',
      if (needs['over_limit'] == true) 'Over the credit limit by Rs ${(needs['excess'] as num? ?? 0).round()}',
    ].join('; ');
    final remarks = TextEditingController();
    // The server's today, which the save counts the 10 days from: on the
    // phone's, a phone a day fast refused today itself as already past.
    final today = serverNow();
    final first = DateTime(today.year, today.month, today.day);
    DateTime? picked;
    String? error;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Approve with a payment commitment'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (why.isNotEmpty) Text('$why.', style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              icon: const Icon(Icons.event),
              label: Text(picked == null ? 'Payment date (up to 10 days)' : 'Pays by ${_isoDay(picked!)}'),
              onPressed: () async {
                final d = await showDatePicker(
                    context: ctx,
                    firstDate: first,
                    lastDate: first.add(const Duration(days: kPcMaxDays)),
                    initialDate: picked ?? first);
                if (d != null) setD(() => picked = d);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: remarks,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Remarks (required)', border: OutlineInputBorder()),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(error!, style: TextStyle(color: Colors.red.shade700, fontSize: 12.5)),
              ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final problem = pcCheckApproval(
                    approvedOn: _isoDay(today), commitment: picked == null ? '' : _isoDay(picked!), remarks: remarks.text);
                if (problem != null) {
                  setD(() => error = kPcMessages[problem]);
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Approve & Push to SAP'),
            ),
          ],
        ),
      ),
    );
    final text = remarks.text.trim();
    remarks.dispose();
    if (ok != true || picked == null) return null;
    return (date: _isoDay(picked!), remarks: text);
  }

  Future<bool?> _confirm(String title, String body,
          {String action = 'Continue', bool destructive = false}) =>
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                style: destructive
                    ? FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFB3261E))
                    : null,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action)),
          ],
        ),
      );

  /// Send to GM, with an optional note for them. Null when cancelled; blank
  /// when sent without one.
  Future<String?> _askGmNote() {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send to GM?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(escalationReason(_customer, _orderTotal)),
          const SizedBox(height: 12),
          TextField(
            controller: ctrl,
            maxLines: 3,
            minLines: 2,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
                hintText: 'Note for the GM (optional)',
                border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('Send to GM')),
        ],
      ),
    );
  }

  /// Takes back a rejection — the dashboard's Undo rejection. The order goes
  /// back to waiting on the manager.
  Future<void> _undoReject() async {
    setState(() => _busy = true);
    try {
      await Api.undoOrderRejection(widget.orderName);
      _snack('Rejection undone.');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      _snack(humanError(e));
      if (mounted) setState(() => _busy = false);
    }
  }

  // -------------------------------------------------------------- build ---

  String _title() {
    if (_isLead) return 'Lead Order';
    final s = '${_order['custom_sap_sales_order'] ?? ''}'.trim();
    return s.isEmpty || s == 'null' ? 'Order' : 'Order $s';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: FutureBuilder<void>(
            future: _init,
            builder: (_, __) => _isLead
                ? Text(_title())
                : SapOrderTitle(order: _order)),
        actions: const [SyncAppBarButton(), SizedBox(width: 4)],
      ),
      body: FutureBuilder<void>(
        future: _init,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(
                child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(humanError(snap.error))));
          }
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              Expanded(
                child: Text(
                    _isLead
                        ? '${_customer['company_name'] ?? _customer['lead_name'] ?? _order['lead'] ?? ''}'
                        : '${_customer['customer_name'] ?? _order['customer'] ?? ''}',
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.bold)),
              ),
              if (_isLead)
                const Chip(
                    label: Text('Lead', style: TextStyle(fontSize: 11)),
                    backgroundColor: Color(0xFFE0E7FF),
                    visualDensity: VisualDensity.compact),
            ]),
            const SizedBox(height: 2),
            Text(
                [
                  if (sapNumbersOf(_order).isNotEmpty) sapNumbersOf(_order),
                  '${_order['custom_sales_person'] ?? _order['sales_person'] ?? '—'}',
                  if (_s(_order['delivery_date']).isNotEmpty)
                    'Delivery ${_s(_order['delivery_date'])}',
                ].join('  ·  '),
                style: const TextStyle(fontSize: 12, color: Colors.black54)),
            Text(
                _isLead
                    ? '${_order['status'] ?? ''}'
                    : orderApprovalLabel(_order['custom_po_status'],
                        SapOrderState.fromOrder(_order)),
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _statusColour)),
            // Sent to SAP, who approved it, SAP's numbers (26 Nov 2026).
            if (!_isLead) SapSentChips(order: _order, showNumbers: false),
            // How much this order has been churned before it reached approval.
            // An order rewritten five times is worth a second look at, and the
            // manager had no way to tell one from an order raised once.
            if (editCountLabel(_int(_order['custom_edit_count'])).isNotEmpty)
              Text(editCountLabel(_int(_order['custom_edit_count'])),
                  style: const TextStyle(
                      fontSize: 12, color: Colors.black54)),
            if (_track != null) ...[
              const SizedBox(height: 12),
              OrderTrackPanel(
                  track: _track!,
                  rep: _s(_order['custom_sales_person']),
                  placedOn: _s(_order['transaction_date'])),
            ],
            if (_missing.isNotEmpty) ...[
              const SizedBox(height: 12),
              _missingCard(),
            ],
            // The dashboard's two warnings (3 Dec 2026 on the phone).
            if (!_isLead && _num(_order['custom_changed_after_approval']) == 1) ...[
              const SizedBox(height: 12),
              _note(const Color(0xFFFFEBEE), Icons.warning_amber, Colors.red.shade800,
                  'Changed after approval. Production may be working to the old quantities.'),
            ],
            // Sent to SAP before the decision (the order sync did that until
            // 19 Nov 2026). Rejecting does not touch SAP: the sync never cancels.
            if (!_isLead && !_approved && _s(_order['custom_mt_sales_order']).isNotEmpty) ...[
              const SizedBox(height: 12),
              _note(const Color(0xFFFFF3E0), Icons.info_outline, Colors.orange.shade900,
                  'Already in SAP as Manna Treads SO ${_s(_order['custom_mt_sales_order'])}. '
                  'If you reject it, that SAP order has to be cancelled in SAP by hand.'),
            ],
            const SizedBox(height: 12),
            _creditCard(),
            // Straight under the credit picture it answers. Keyed on the
            // order's `modified`, so a reload after an edit re-reads the thread.
            if (!_isLead) ...[
              const SizedBox(height: 12),
              CommitmentThread(
                  key: ValueKey('${_order['modified']}'),
                  order: _order,
                  overLimit: _escalates),
              // The customer's record of payment commitments: kept and missed
              // promises are what the credit call rests on (the dashboard's
              // TemporaryCreditNote and queue card, 3 Dec 2026).
              if (_s(_order['customer']).isNotEmpty) ...[
                const SizedBox(height: 12),
                CommitmentRecordCard(customer: _s(_order['customer'])),
              ],
            ],
            const SizedBox(height: 16),
            const Text('Lines', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            for (final it in _items) _lineCard(it),
            const SizedBox(height: 8),
            _totalsBlock(),
            const SizedBox(height: 8),
            // Why a locked order is locked was spelled out here. The status
            // line at the top already says it — approved, with the GM,
            // cancelled — and the paragraph was clutter on a phone.
            // Not while a corrected rate waits to be saved: the edit screen
            // saves the lines as stored and the correction would be lost
            // (the dashboard locks its line editor the same way).
            if (canEditOrder(_order)) ...[
              OutlinedButton.icon(
                onPressed: _busy || _ratesMoved ? null : _edit,
                icon: const Icon(Icons.edit),
                label: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('Add / Remove / Requantify')),
              ),
              if (_ratesMoved)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                      'Decide first, or put the rates back, to change the lines.',
                      style: TextStyle(fontSize: 11.5, color: Colors.black54)),
                ),
            ],
            // A lead order is not a Sales Order and has no delete of its own.
            if (!_isLead && canDeleteOrder(_order)) ...[
              const SizedBox(height: 8),
              Center(
                child: TextButton.icon(
                  onPressed: _busy ? null : _delete,
                  icon: Icon(Icons.delete_outline,
                      size: 18, color: Colors.red.shade700),
                  label: Text('Delete this order',
                      style: TextStyle(color: Colors.red.shade700)),
                ),
              ),
            ],
            const Divider(height: 28),
            _decisionSection(),
            // Beside the buttons it holds back, because the box itself may be
            // scrolled out of sight by now.
            if (_ratesUnreadable)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                    'Enter the rate marked in red, or put it back, to decide.',
                    style: TextStyle(fontSize: 11.5, color: Colors.black54)),
              ),
            if (_busy)
              const Padding(
                  padding: EdgeInsets.only(top: 20),
                  child: Center(child: CircularProgressIndicator())),
          ]);
        },
      ),
    );
  }

  /// Outstanding against limit, projected forward. A manager approving an order
  /// is extending credit, so the number that matters is what the customer will
  /// owe once it ships, not what they owe today.
  /// What the lead still owes the office before this can be approved.
  ///
  /// Named plainly and placed above everything else, because it is the one
  /// thing that will stop the approval and the manager should see it before
  /// they have read the lines and made up their mind.
  Widget _missingCard() => Card(
        color: const Color(0xFFFFF1F0),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Row(children: [
              Icon(Icons.report_problem_outlined,
                  size: 18, color: Color(0xFFB3261E)),
              SizedBox(width: 8),
              Text('Cannot approve yet',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ]),
            const SizedBox(height: 8),
            Text('Missing on the lead: ${_missing.join(', ')}.',
                style: const TextStyle(fontSize: 13, height: 1.4)),
          ]),
        ),
      );

  Widget _creditCard() {
    // A lead has no trading history and no limit, so there is nothing to be
    // within. A green "Within credit limit" against a party who has never been
    // invoiced is a reassurance nobody earned, and the manager might read it as
    // a check that passed rather than one that was never run.
    if (_isLead) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: const Color(0xFFF1F3F4),
            borderRadius: BorderRadius.circular(8)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.receipt_long, size: 18, color: Colors.black54),
            const SizedBox(width: 6),
            Text('Rs ${_orderTotal.toStringAsFixed(0)}',
                style: const TextStyle(
                    fontWeight: FontWeight.bold, fontSize: 16)),
          ]),
          const SizedBox(height: 4),
          const Text('New party — no history.',
              style: TextStyle(fontSize: 12, color: Colors.black54)),
        ]),
      );
    }

    final flagged = _overLimit || _pastTerms;
    final colour = flagged ? Colors.red : Colors.green;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: flagged ? const Color(0xFFFFEBEE) : const Color(0xFFE8F5E9),
          borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(flagged ? Icons.warning_amber_rounded : Icons.check_circle,
              size: 18, color: colour),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
                _overLimit && _pastTerms
                    ? 'Over credit limit and overdue past terms'
                    : _overLimit
                        ? 'Over credit limit'
                        : _pastTerms
                            ? 'Overdue past payment terms'
                            : 'Within credit limit',
                style: TextStyle(fontWeight: FontWeight.bold, color: colour)),
          ),
        ]),
        // The second reason an order goes to the GM (11 Oct 2026), in words.
        if (_pastTerms)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('${pastTermsPhrase(_customer)}.',
                style: const TextStyle(fontSize: 12.5, color: Colors.red)),
          ),
        const SizedBox(height: 6),
        _kv('Owes now', 'Rs ${_outstanding.toStringAsFixed(0)}'),
        // One figure. It was a before-and-after pair where the order carried a
        // discount, because the manager was deciding two things at once —
        // whether the customer could carry it, and what was being given away
        // to win it. The discount feature went on 17 September 2026 and the
        // rep's rate is already net, so there is only the first question.
        _kv('This order', 'Rs ${_orderTotal.toStringAsFixed(0)}'),
        _kv('Would owe', 'Rs ${_projected.toStringAsFixed(0)}'),
        _kv('Credit limit',
            _limit > 0 ? 'Rs ${_limit.toStringAsFixed(0)}' : 'none set'),

        /*
         * How old the debt is, added 21 August 2026. "Owes now" alone answers
         * only half the question a manager is actually asking: forty thousand
         * owed for three weeks and forty thousand owed for six months are the
         * same figure and not remotely the same decision.
         *
         * Shown, never enforced — the credit rule is still the total against
         * the limit, exactly as core/credit.dart has it, and nothing here
         * blocks an order.
         */
        const SizedBox(height: 10),
        const Text('How old it is',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        _agingRow(),
      ]),
    );
  }

  /// The four SAP buckets, oldest last and only the oldest coloured.
  ///
  /// Reads through core/credit.dart so the phone and the dashboard cannot
  /// disagree about what "not synced" means — pinned by
  /// shared/fixtures/credit.json.
  Widget _agingRow() {
    final a = agingOf(_customer);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(
        children: a.buckets
            .map((b) => Expanded(
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 8),
                    decoration: BoxDecoration(
                      color: (b.overdue && a.bucketsKnown)
                          ? const Color(0xFFFFEBEE)
                          : const Color(0xFFF7F7F8),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(b.label,
                              style: const TextStyle(
                                  fontSize: 10, color: Colors.black54)),
                          const SizedBox(height: 3),
                          // A dash, not a zero, when nothing has synced.
                          Text(
                              a.bucketsKnown
                                  ? 'Rs ${b.amount.toStringAsFixed(0)}'
                                  : kAgingNoData,
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.bold,
                                  color: (b.overdue && a.bucketsKnown)
                                      ? Colors.red.shade700
                                      : null)),
                        ]),
                  ),
                ))
            .toList(),
      ),
      if (!a.bucketsKnown)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(kAgingNotSynced,
              style: const TextStyle(fontSize: 11, color: Colors.black45)),
        ),
      if (a.mismatch)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(kAgingMismatch,
              style: TextStyle(fontSize: 11, color: Colors.orange.shade900)),
        ),
    ]);
  }

  Widget _lineCard(Map<String, dynamic> it) {
    final code = '${it['item_code']}';
    final s = _stock[code];
    final p = _products[code];
    final unit = p?.category.stockUnit ?? 'units';

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: Text('${it['item_name'] ?? code}',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600))),
            // One figure. The full price used to sit struck through above the
            // discounted one, so a manager could see what was given away — but
            // the rate the rep types is already the rate after discount.
            Text('Rs ${_lineAmount(it).toStringAsFixed(2)}',
                style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: _movedRate(it) != null
                        ? Colors.deepOrange.shade800
                        : null)),
          ]),
          const SizedBox(height: 2),
          if (_ratesOpen && lineRateEditable(it, isGm: Session.I.isGM))
            _rateEditRow(it)
          else
            Text(
                '${it['custom_packing_note'] ?? ''}'
                '${_num(it['custom_rate_per_kg']) > 0 ? '  ·  Rs ${trimQty(_num(it['custom_rate_per_kg']))}/${isSolutionCategory(it[kFieldCategory]) ? 'can' : 'kg'}' : ''}',
                style: const TextStyle(fontSize: 11, color: Colors.black54)),
          // "Rate final", "made to order" and where the line is served from
          // were each a line here until 11 Oct 2026. SAP commits stock when
          // the order reaches it, so none of them was a decision for the
          // manager, and on a phone they buried the figures that are.
          if (s != null) ...[
            const Divider(height: 14),
            _stockBreakdown(s, unit, it),
          ],
        ]),
      ),
    );
  }

  /// The packing note and a box for the line's rate, which the reviewer may
  /// correct before deciding. A reload rebuilds it at the stored figure
  /// ([_load] clears the corrections), so it never shows a rate that would
  /// not save.
  Widget _rateEditRow(Map<String, dynamic> it) {
    final row = '${it['name']}';
    final perCan = isSolutionCategory(it[kFieldCategory]);
    final stored = _num(it['custom_rate_per_kg']);
    return Row(children: [
      Expanded(
        child: Text('${it['custom_packing_note'] ?? ''}',
            style: const TextStyle(fontSize: 11, color: Colors.black54)),
      ),
      SizedBox(
        width: 120,
        child: TextFormField(
          key: ValueKey('rate-$row-${_order['modified']}'),
          initialValue:
              _badRateText[row] ?? trimQty(_rateEdits[row] ?? stored),
          enabled: !_busy,
          // The keyboard type alone still sends commas, a second dot or a
          // minus; only a formatter keeps them out.
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: reviewRateFormatters,
          textAlign: TextAlign.right,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            isDense: true,
            prefixText: 'Rs ',
            suffixText: perCan ? '/can' : '/kg',
            border: const OutlineInputBorder(),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            errorText: _badRateText.containsKey(row) ? 'Enter a rate' : null,
          ),
          onChanged: (v) => setState(() {
            final n = reviewRateOf(v);
            if (n == null) {
              _rateEdits.remove(row);
              _badRateText[row] = v;
            } else {
              _rateEdits[row] = n;
              _badRateText.remove(row);
            }
          }),
        ),
      ),
    ]);
  }

  /// The order total.
  ///
  /// It was a green panel with a before/after/percentage breakdown whenever
  /// any line carried a discount — "3 of 5 lines discounted" and all. The
  /// discount feature went on 17 September 2026 and the rep's rate is already
  /// net, so there is one figure.
  Widget _totalsBlock() =>
      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          const Text('Order total',
              style: TextStyle(fontWeight: FontWeight.bold)),
          Text('Rs ${_orderTotal.toStringAsFixed(2)}',
              style: const TextStyle(fontWeight: FontWeight.bold)),
        ]),
        if (_ratesMoved)
          Text(
              'Was Rs ${_num(_order['grand_total'] ?? _order['total']).toStringAsFixed(2)}'
              ' · new rates save with your decision',
              style: const TextStyle(fontSize: 11.5, color: Colors.black54)),
      ]);

  /*
   * `_totalRow` and `_discountRow` stood here.
   *
   * `_discountRow` showed the concession on a line and the way to change it,
   * becoming a plain "10% off — Rs 875 to Rs 787.50. Final." once the order
   * was approved. Both went with the feature on 17 September 2026.
   */


  /// What was asked for against what SAP has.
  ///
  /// This used to attribute bookings — how much of the pool this very order
  /// was holding, and how much every other order was. There are no bookings
  /// left to attribute: SAP commits stock against its own sales orders, and
  /// the figure below already has every one of them taken off it. The manager
  /// is shown the two numbers the decision actually turns on.
  Widget _stockBreakdown(MinStock s, String unit,
      [Map<String, dynamic>? item]) {
    final orderedRolls = item == null ? 0.0 : _num(item['custom_rolls']);
    final orderedBelts = item == null ? 0 : _int(item['custom_loose_belts']);
    final short = orderedRolls - s.availableQty;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (item != null)
        _dot('Ordered', s.describe(orderedRolls, orderedBelts, unit),
            Colors.black87,
            bold: true),
      if (!s.weightsKnown)
        _dot('In stock', 'not set up for this item', Colors.black45)
      else
        _dot('Available in SAP',
            s.describe(s.availableQty, s.availableLooseBelts, unit),
            s.availableQty <= 0 ? Colors.red : Colors.green),
      // Only when the order is bigger than the shelf. Below that the manager
      // needs no prompting, and a "0 to be made" row on every covered line is
      // noise on a screen that is already dense.
      if (item != null && s.weightsKnown && short > 0.0001)
        _dot('Short by', s.describe(short, 0, unit), Colors.deepPurple,
            bold: true),
      // A "last sold" line, reddened when the item was drifting towards dead
      // stock, stood here until 21 August 2026. Removed with the rest of the
      // dead-stock feature; approving an order is not the moment to weigh how
      // long something has been on a shelf.
    ]);
  }

  Widget _dot(String label, String value, Color colour, {bool bold = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: TextStyle(fontSize: 11, color: colour)),
              Text(value,
                  style: TextStyle(
                      fontSize: 11,
                      color: colour,
                      fontWeight: bold ? FontWeight.bold : FontWeight.w600)),
            ]),
      );

  Widget _decisionSection() {
    // Cancelled in SAP is the last word on an order; nothing here moves it.
    if (!_isLead && cancelledInSap(SapOrderState.fromOrder(_order))) {
      return _note(const Color(0xFFFFEBEE), Icons.block, Colors.red,
          'Cancelled in SAP.');
    }
    // A rejection is undone rather than re-decided, as on the dashboard: the
    // order goes back to waiting, and the rep may change it first.
    if (_rejected) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _note(const Color(0xFFFFEBEE), Icons.cancel, Colors.red,
            'Rejected and returned to the rep.'),
        // The sales manager's alone, as on the dashboard. A rep reaches this
        // screen from their commitment history, and "not the GM" offered them
        // the manager's undo.
        if (!_isLead && Session.I.isManager && !Session.I.isGM) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _busy ? null : _undoReject,
            icon: const Icon(Icons.undo),
            label: const Padding(
                padding: EdgeInsets.all(8), child: Text('Undo rejection')),
          ),
        ],
      ]);
    }
    if (_approved) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: const Color(0xFFE8F5E9),
            borderRadius: BorderRadius.circular(8)),
        child: Row(children: const [
          Icon(Icons.check_circle, color: Colors.green),
          SizedBox(width: 8),
          Expanded(
              child: Text('Approved. Rates are final.',
                  style: TextStyle(color: Colors.green))),
        ]),
      );
    }
    // A lead never escalates and has its own statuses, so it keeps the plain
    // pair. Everything below is for customer orders.
    final acts = _isLead
        ? const OrderActions(approve: true, reject: true)
        : _acts;
    final isGm = Session.I.isGM && !_isLead;
    // The single forward move, whoever holds it: the sales manager's approve
    // (a push to SAP), their escalation, or the GM's approval of the credit.
    final forward = acts.approve || acts.escalate || acts.gmApprove;
    final by = _s(_order['custom_gm_approved_by']);
    final on = _s(_order['custom_gm_approved_on']);
    final approvedLine = [
      if (by.isNotEmpty) by else 'The general manager',
      'approved the credit',
      if (on.length >= 10) 'on ${on.substring(0, 10)}',
    ].join(' ');

    if (!forward && !acts.reject) {
      // With the GM, the sales manager no longer decides it. Offering "Send to
      // GM" here used to re-escalate an order already escalated.
      final withGm = '${_order['custom_po_status']}' == 'Pending GM Approval';
      // Why only the GM may decide it (it goes there straight when raised,
      // 17 Nov 2026), and where the Manager's Note for GM goes.
      final why = <String>[];
      final r = _route;
      if (withGm && r != null && '${r['route']}' == 'gm') {
        final needs = (r['needs'] as Map?) ?? const {};
        final excess = (needs['excess'] as num? ?? 0).toDouble();
        final authority = (r['authority'] as num? ?? 0).toDouble();
        if (r['gm_lock'] == true) {
          why.add('The customer missed a payment commitment that is not cleared');
        } else {
          if (needs['over_limit'] == true && !(authority > 0 && excess <= authority)) {
            why.add('Over the credit limit by Rs ${excess.round()}, more than '
                'your authority of Rs ${authority.round()}');
          }
          if (needs['overdue30'] == true) {
            why.add('overdue more than 30 days past the payment terms');
          }
          if (((r['cap'] as Map?) ?? const {})['reached'] == true) {
            why.add('your limit of payment commitments for this customer is reached');
          }
        }
      }
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: const Color(0xFFE3F2FD),
            borderRadius: BorderRadius.circular(8)),
        child: Text(
            withGm
                ? [
                    'With the General Manager for credit approval.',
                    if (why.isNotEmpty)
                      '${why.join('; ')[0].toUpperCase()}${why.join('; ').substring(1)}. '
                          'Only the GM may decide it.',
                    if (acts.comment) 'Write a Note for GM above.',
                  ].join('\n')
                : 'Nothing on this order is yours to decide.',
            style: const TextStyle(fontSize: 12.5)),
      );
    }

    if (isGm && !_gmApproved && (acts.gmApprove || acts.gmPush)) {
      return _gmDecisionForm(acts);
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (acts.escalate)
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
              color: const Color(0xFFFFF3E0),
              borderRadius: BorderRadius.circular(6)),
          child: const Text('Needs GM approval for credit.',
              style: TextStyle(fontSize: 12.5, color: Colors.deepOrange)),
        ),
      // Sent to the GM, but the server's route no longer needs the GM: SAP's
      // figures cleared since, or an old build escalated it on an old rule.
      if (acts.approve &&
          '${_order['custom_po_status'] ?? ''}'.trim() == 'Pending GM Approval')
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
              color: const Color(0xFFE3F2FD),
              borderRadius: BorderRadius.circular(6)),
          child: const Text(
              "Sent to the GM, but on SAP's latest figures this order is within "
              'your authority. You may approve it yourself; the GM can still '
              'decide it too.',
              style: TextStyle(fontSize: 12.5)),
        ),
      // Back from the GM, approved: said plainly, because the push is now the
      // sales manager's and the GM's name is what they are acting on.
      if (_gmApproved)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
              color: const Color(0xFFE8F5E9),
              borderRadius: BorderRadius.circular(6)),
          child: Text(
              isGm
                  ? 'You approved the credit. It has not gone to SAP yet: push it.'
                  : '$approvedLine.',
              style: const TextStyle(fontSize: 12.5)),
        ),
      const SizedBox(height: 4),
      // The GM approves and pushes in one step (17 Nov 2026, the user).
      if (isGm && !_isLead && acts.gmPush) ...[
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
              onPressed: _busy || _ratesUnreadable
                  ? null
                  : () => _gmApprove(push: true),
              icon: const Icon(Icons.cloud_upload),
              label: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(_gmApproved ? 'Push to SAP' : 'Approve & Push to SAP'))),
        ),
        const SizedBox(height: 8),
      ],
      Row(children: [
        if (forward)
          Expanded(
              child: FilledButton.icon(
                  onPressed:
                      _busy || _ratesUnreadable ? null : () => _decide(true),
                  icon: Icon(_gmApproved && !isGm
                      ? Icons.cloud_upload
                      : Icons.check),
                  label: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(acts.gmApprove
                          ? 'Approve'
                          : acts.escalate
                              ? 'Send to GM'
                              : _gmApproved
                                  ? 'Push to SAP'
                                  // The approval asks SAP for the order at
                                  // once (_askSapForApprovedOrder).
                                  : 'Approve & Push to SAP')))),
        if (forward && acts.reject) const SizedBox(width: 8),
        if (acts.reject)
          Expanded(
              child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                  onPressed: _busy ? null : () => _decide(false),
                  icon: const Icon(Icons.close),
                  label: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(isGm && _gmApproved
                          ? 'Withdraw approval'
                          : 'Reject')))),
      ]),
    ]);
  }

  /// The GM's decision on an order waiting for them, laid out as the
  /// dashboard's GmOrderPage lays it out: condition, payment date, a comment
  /// to the sales manager, then approve-and-push and reject (the approval
  /// that went back to the manager is never offered since 7 Dec 2026). The rules are the ones the dialog applied; only where they
  /// are asked changed.
  Widget _gmDecisionForm(OrderActions acts) {
    final needsPc = _gmNeedsCommitment;
    final required =
        conditionRequiredOnApproval(_order['custom_credit_commitment']) ||
            needsPc;
    final withTerms = _gmTerms.text.trim().isNotEmpty;
    final cap = _gmDueCap;
    final due = _gmDue ?? serverNow();
    final holdsProforma = proformaHeld(
        customer: _customer,
        orderTotal: _orderTotal,
        poStatus: _order['custom_po_status'],
        proformaStatus: _order['custom_proforma_status']);
    const label = TextStyle(fontSize: 12.5, color: Colors.black54);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Your decision',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
      const SizedBox(height: 10),
      if (needsPc)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
              color: const Color(0xFFFFF8E1),
              border: Border.all(color: const Color(0xFFFFE082)),
              borderRadius: BorderRadius.circular(8)),
          child: Text(
              '${_route?['gm_lock'] == true ? 'The customer missed a payment commitment that is not cleared. ' : ''}'
              'Approving gives another payment commitment: the condition is '
              'its terms and the date its payment date, at most 10 days '
              'from today.',
              style: const TextStyle(fontSize: 12.5)),
        ),
      Text(required ? 'Condition' : 'Condition (optional)', style: label),
      const SizedBox(height: 4),
      TextField(
        controller: _gmTerms,
        enabled: !_busy,
        minLines: 2,
        maxLines: 4,
        decoration: InputDecoration(
          hintText: 'Clear the 60-day outstanding before the next delivery',
          border: const OutlineInputBorder(),
          isDense: true,
          errorText: _gmTermsError,
          errorMaxLines: 3,
        ),
        // Rebuilt on each change so the button names follow the text.
        onChanged: (_) => setState(() => _gmTermsError = null),
      ),
      const SizedBox(height: 12),
      Text(needsPc ? 'Payment commitment date (up to 10 days)' : 'Due date',
          style: label),
      const SizedBox(height: 4),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () async {
                  final t = serverNow();
                  final today = DateTime(t.year, t.month, t.day);
                  final last = cap ?? today.add(const Duration(days: 365));
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: due.isBefore(today)
                        ? today
                        : (due.isAfter(last) ? last : due),
                    firstDate: today,
                    lastDate: last,
                  );
                  if (picked != null) setState(() => _gmDue = picked);
                },
          icon: const Icon(Icons.calendar_today, size: 16),
          label: Text(
              '${due.day.toString().padLeft(2, '0')}-${due.month.toString().padLeft(2, '0')}-${due.year}'),
        ),
      ),
      const SizedBox(height: 12),
      const Text('Comment to sales manager (optional)', style: label),
      const SizedBox(height: 4),
      TextField(
        controller: _gmNote,
        enabled: !_busy,
        minLines: 2,
        maxLines: 3,
        decoration: const InputDecoration(
          hintText: 'Anything the sales manager should know',
          border: OutlineInputBorder(),
          isDense: true,
        ),
      ),
      const SizedBox(height: 14),
      if (acts.gmPush)
        FilledButton(
          onPressed: _busy || _ratesUnreadable
              ? null
              : () => _gmApproveFromForm(push: true),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Text(withTerms
                ? 'Approve with condition & Push to SAP'
                : 'Approve & Push to SAP'),
          ),
        ),
      if (acts.gmApprove) ...[
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: _busy || _ratesUnreadable
              ? null
              : () => _gmApproveFromForm(push: false),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Text(withTerms
                ? 'Approve with condition (back to the manager)'
                : 'Approve (back to the manager)'),
          ),
        ),
      ],
      if (acts.reject) ...[
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            onPressed: _busy ? null : () => _decide(false),
            child: const Text('Reject…'),
          ),
        ),
      ],
      if (holdsProforma)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text("Approving releases the rep's held proforma.",
              style: TextStyle(fontSize: 12, color: Colors.black54)),
        ),
    ]);
  }

  Widget _note(Color bg, IconData icon, Color fg, String text) => Container(
        padding: const EdgeInsets.all(12),
        decoration:
            BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          Icon(icon, color: fg),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: fg))),
        ]),
      );

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child:
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(k, style: const TextStyle(fontSize: 12)),
          Text(v,
              style: const TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600)),
        ]),
      );
}
