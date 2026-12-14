import 'dart:async';

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/constants.dart';
import 'package:manna_field_sales/core/credit.dart';
import 'package:manna_field_sales/core/credit_commitment.dart';
import 'package:manna_field_sales/core/delivery_mode.dart';
import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/order_copy.dart';
import 'package:manna_field_sales/core/order_rules.dart';
import 'package:manna_field_sales/core/product_search.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/core/sync_scope.dart';
import 'package:manna_field_sales/core/week.dart';
import 'package:manna_field_sales/models/min_stock.dart';
import 'package:manna_field_sales/models/order_ref.dart';
import 'package:manna_field_sales/models/product_category.dart';
import 'package:manna_field_sales/models/sap_rates.dart';
import 'package:manna_field_sales/screens/orders/min_stock_screen.dart';
import 'package:manna_field_sales/screens/orders/order_detail_screen.dart';
import 'package:manna_field_sales/screens/orders/product_picker_screen.dart';
import 'package:manna_field_sales/screens/orders/product_row.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/services/item_order_counts_service.dart';
import 'package:manna_field_sales/services/outbox.dart' show isLocalName;
import 'package:manna_field_sales/services/pending_orders.dart';
import 'package:manna_field_sales/widgets/sync_all_button.dart';

class OrderScreen extends StatefulWidget {
  /// Who the order is for. A lead orders on exactly the same terms as a
  /// customer — same families, same minimum stock, same edit window — so this
  /// screen does both rather than there being a second, thinner one that
  /// drifts out of step.
  final OrderParty party;

  /// An order being changed rather than raised. The same screen does both so
  /// there is only one copy of the rolls-and-belts maths and one set of
  /// product rows to keep right.
  final Map<String, dynamic>? existingOrder;

  /// A previous order to start this NEW one from (19 Nov 2026): its
  /// quantities are put on the screen, and it is otherwise an ordinary new
  /// order — today's prices, a fresh delivery date, sent for approval as
  /// usual. See core/order_copy.dart for what is and is not carried over.
  final Map<String, dynamic>? copyFrom;

  const OrderScreen({
    super.key,
    required this.party,
    this.existingOrder,
    this.copyFrom,
  });
  @override
  State<OrderScreen> createState() => _OrderScreenState();
}

class _OrderScreenState extends State<OrderScreen> {
  late Future<void> _init;

  /// One line per sellable product, created up front and kept for the life of
  /// the screen. Reps scroll back and forth between families while the
  /// customer changes their mind, and rebuilding lines on every filter change
  /// would throw away what they had already typed.
  final List<OrderLine> _lines = [];

  /// Keyed by item code. Absent means the item is not on the minimum-stock
  /// list at all, which the row renders as "No minimum stock" rather than as
  /// zero available.
  Map<String, MinStock> _stock = {};

  /// Manna Treads' SAP rates for this customer or lead (25 Sep 2026). An item
  /// with one is sold at it, in a locked box. Empty when there are none.
  SapRates _sapRates = SapRates.none;

  /// True when SAP's prices could not be read for want of a signal (11 Nov
  /// 2026). The order can then only be kept on the phone, and its Manna
  /// Treads per-kg lines take SAP's price when it is sent.
  bool _ratesOffline = false;

  /// True once a rates fetch for this party returned without an error
  /// (13 Nov 2026). A failed fetch also leaves `_sapRates` at
  /// `SapRates.none`, the same as an empty answer or no attempt, and
  /// `_sapVisible` must not read a failure as "SAP prices nothing here" —
  /// that hid every per-kg product whenever the server stumbled.
  bool _sapRatesAnswered = false;

  String _company = '';
  String _q = '';
  DateTime? _deliveryDate;

  /// Who pays the courier, Paid or To Pay (14 Nov 2026). Asked on every
  /// order; an order being edited starts from what it already says.
  String? _deliveryMode;
  String? _transportMode;
  bool _submitting = false;
  bool _reloading = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    // So a search lists the most ordered first; the list is usable before.
    ItemOrderCountsService.load().then((_) {
      if (mounted) setState(() {});
    });
    // The delivery date comes straight off the order that was passed in, so it
    // is set here rather than after the product list finishes loading. The
    // footer is built outside the FutureBuilder and would otherwise render
    // "Tap to pick a date" for a second on an order that already has one.
    final existing = widget.existingOrder;
    if (existing != null) {
      final d = existing['delivery_date'];
      if (d != null) _deliveryDate = DateTime.tryParse('$d');
      _deliveryMode = deliveryModeOf(existing[kFieldDeliveryMode]);
      _transportMode = transportModeOf(existing[kFieldTransportMode]);
    }
    _init = _load();
    // The Sync button over every screen does not reload what is showing; this
    // screen re-reads its stock when that button's sync settles.
    SapSyncAll.epoch.addListener(_onSynced);
  }

  @override
  void dispose() {
    SapSyncAll.epoch.removeListener(_onSynced);
    _poll?.cancel();
    super.dispose();
  }

  void _onSynced() {
    if (!_usesMinimumStock || _reloading) return;
    unawaited(_rereadStock().catchError((Object _) {}));
  }

  /// Whether this login may ask SAP for stock — the same rule as the Sync
  /// button (core/sync_scope.dart).
  bool get _mayReloadStock =>
      _usesMinimumStock && syncsForSession(Session.I).contains(SyncKind.stock);

  /// Brings the stock on this screen up to date with SAP, then shows it
  /// (11 Oct 2026, the user's request: the order screen is where reps read
  /// stock, and until now it re-read only ERPNext's copy, which moves only
  /// when somebody presses Sync).
  ///
  /// The same press writes any packing figure typed on this screen into
  /// SAP's two UDFs where SAP had none (`Api.syncStockAndWait`).
  Future<void> _reloadStock() async {
    if (_reloading) return;
    setState(() => _reloading = true);
    _snack('Asking SAP for the latest stock…');
    try {
      await Api.syncStockAndWait();
      await _rereadStock();
      if (mounted) _snack('Stock is up to date with SAP.');
    } catch (e) {
      if (mounted) _snack(humanError(e));
    } finally {
      if (mounted) setState(() => _reloading = false);
    }
  }

  /// Re-reads stock and each product's packing from ERPNext without
  /// rebuilding the lines, so nothing the rep has typed is lost. Packing is
  /// re-read because stock in rolls is worked out from it, and the sync may
  /// have brought a figure SAP has and ERPNext did not.
  Future<void> _rereadStock() async {
    final results = await Future.wait([Api.getItems(), Api.getMinimumStock()]);
    if (!mounted) return;
    final byCode = {
      for (final d in results[0] as List<Map<String, dynamic>>) '${d['name']}': d
    };
    setState(() {
      for (final line in _lines) {
        final fresh = byCode[line.product.code];
        if (fresh == null) continue;
        for (final f in const [
          'custom_weight_per_roll',
          'custom_belts_per_roll',
          'custom_pack_litres',
          'custom_old_packing',
        ]) {
          if (fresh[f] != null) line.product.doc[f] = fresh[f];
        }
      }
      _stock = results[1] as Map<String, MinStock>;
    });
  }

  /// Minimum stock is a Treads process. For the other units the pool is never
  /// read and never shown, so their rows carry no stock line at all rather
  /// than a row of "No minimum stock" that means nothing to them.
  bool get _usesMinimumStock => Session.I.isTreadsUnit;

  bool get _isEdit => widget.existingOrder != null;

  /// A new order started from a previous one.
  bool get _isCopy => widget.copyFrom != null && !_isEdit;

  /// Items on the order being copied that could not be put back (no longer
  /// sold, or loose belts only). Said in a banner, not silently dropped.
  List<String> _copyLeftOut = const [];

  /// What a lead is still missing before the manager can approve an order
  /// against it. Empty for a customer, and for a complete lead.
  List<String> get _leadMissing =>
      widget.party.isLead ? missingLeadDetails(widget.party.doc) : const [];

  /// Whether the order as a whole has been approved. Before that a rep changes
  /// whatever they like — the manager has not looked at it yet, so there is
  /// nothing to protect. Afterwards, every change goes back to them.
  bool get _wasApproved => _isEdit && ratesLocked(widget.existingOrder!);

  /// Item codes whose price the manager has actually signed off, taken from
  /// each line's own flag rather than from "it was on the order when I opened
  /// it" — otherwise a line the rep added last night would come back locked
  /// this morning without anyone having approved it.
  final Set<String> _approvedLines = <String>{};

  /// Copies an existing order's quantities onto the freshly built line list.
  /// Matching is by item code, so a product that has since been disabled
  /// simply drops off rather than breaking the screen.
  void _applyExistingOrder() {
    final byCode = {for (final l in _lines) l.product.code: l};
    for (final raw in (widget.existingOrder!['items'] as List? ?? [])) {
      final it = (raw as Map).cast<String, dynamic>();
      final line = byCode['${it['item_code']}'];
      if (line == null) continue;
      int asInt(dynamic v) =>
          v is num ? v.toInt() : (int.tryParse('${v ?? ''}') ?? 0);
      line.rolls = asInt(it['custom_rolls']);
      line.looseBelts = asInt(it['custom_loose_belts']);
      line.boxes = asInt(it['custom_boxes']);
      line.cans = asInt(it['custom_cans']);
      // Hot rubber by the kilo: the kilos ordered are the line's weight.
      if (line.product.soldByKg) {
        final kg = it['custom_total_weight'] ?? it['qty'];
        line.kilos =
            kg is num ? kg.toDouble() : (double.tryParse('${kg ?? ''}') ?? 0);
      } else if (line.product.category == ProductCategory.ctr && line.rolls == 0) {
        // Ordered in kilos before the item was given a roll weight (the row's
        // Add roll weight, 18 Nov 2026): counted in rolls now, the nearest
        // whole number, rather than opening as an empty line that a save
        // would drop.
        final kg = it['custom_total_weight'];
        line.rolls = rollsForKilos(
            kg is num ? kg.toDouble() : (double.tryParse('${kg ?? ''}') ?? 0),
            line.product.weightPerRoll);
      }
      final perKg = it['custom_rate_per_kg'];
      line.rate = perKg is num
          ? perKg.toDouble()
          : (double.tryParse('${perKg ?? ''}') ?? 0);
      final batch = it['custom_aged_batch'];
      if (batch is String && batch.isNotEmpty) line.agedBatch = batch;
      // Whether the manager has already signed off *this* line's price. A line
      // added since is not approved just because it is now on the order.
      if ((it['custom_rate_approved'] ?? 0) == 1) {
        _approvedLines.add(line.product.code);
      }
      _openedWith.add(line.product.code);
    }
  }

  Future<void> _load() async {
    // Manna Treads' SAP rates for this customer or lead (the user, 25-26 Sep
    // 2026): the price an item with one is sold at — a customer's special
    // price or the list price, a lead's list price. Started with the rest but
    // kept out of the Future.wait below, so a failure here — no signal, not a
    // Treads party, no copy of SAP yet — cannot fail the whole screen; it just
    // means no rates are shown, and the rep types the rate as before.
    var ratesFailed = false;
    final Future<SapRates>? sapRates =
        (Session.I.isTreadsUnit && widget.party.name.isNotEmpty)
            ? Api.getSapRates(widget.party.name, lead: widget.party.isLead)
                .catchError((Object e) {
                ratesFailed = true;
                if (isNetworkFailure(e)) _ratesOffline = true;
                return SapRates.none;
              })
            : null;
    final results = await Future.wait([
      Api.getItems(),
      Api.getCompany(),
      if (_usesMinimumStock) Api.getMinimumStock(),
    ]);
    _lines
      ..clear()
      ..addAll((results[0] as List<Map<String, dynamic>>)
          .map((doc) => OrderLine(product: Product(doc))));
    _company = results[1] as String;
    if (_usesMinimumStock) {
      _stock = results[2] as Map<String, MinStock>;
      _startPolling();
    }
    if (_isEdit) _applyExistingOrder();
    if (sapRates != null) {
      _sapRates = await sapRates;
      _sapRatesAnswered = !ratesFailed;
    }
    // Copied once today's SAP prices are known, so an old item SAP no longer
    // prices can be moved onto today's item for the same product.
    if (widget.copyFrom != null) {
      final copy = copyOrderQuantities(_lines, widget.copyFrom!,
          sellable: _sellableNew);
      // Shown at the top, as an edit's lines are, so the rep reviews what was
      // copied before scrolling the catalogue.
      _openedWith.addAll(copy.copied);
      _copyLeftOut = copy.leftOut;
    }
    _applySapRates();
  }

  /// Whether [line] can go on a NEW order today: the catalogue rule without
  /// the "already on the order" exception, which is for a manager editing an
  /// order raised before a price was pulled. For a new Manna Treads order a
  /// per-kg item is SAP's price or nothing.
  bool _sellableNew(OrderLine line) => sapCatalogueVisible(
        isTreadsUnit: Session.I.isTreadsUnit,
        rateUnit: line.product.category.rateUnit,
        ratesAnswered: _sapRatesAnswered,
        ratesOffline: _ratesOffline,
        anySapRates: _sapRates.rates.isNotEmpty,
        alreadyOnOrder: false,
        hasSapRate: _sapRates[line.product.code] != null,
      );

  /// What SAP's rate for [line] is multiplied by for its rate box, or null when
  /// SAP does not price it - see [sapRateFactor].
  double? _sapFactor(OrderLine line) => sapRateFactor(
      rateUnit: line.product.category.rateUnit,
      packLitres: line.product.packLitres);

  /// The SAP rate for a line, in its rate box's unit: per kg as SAP holds it,
  /// or per can for solution, which SAP holds per litre (20 Nov 2026; solution
  /// was typed by hand before).
  SapRate? _sapRateFor(OrderLine line) {
    final f = _sapFactor(line);
    final r = _sapRates[line.product.code];
    return f == null || r == null ? null : r.scaled(f);
  }

  /// Where the phone has no SAP price to offer, the rep types the rate (the
  /// user, 11 Nov 2026): reps of another unit, whose parties have no Manna
  /// Treads price, and items SAP does not price. A Manna Treads item SAP
  /// prices - per kg, or solution per can since 20 Nov 2026 - is SAP's price
  /// or nothing.
  bool _typesRate(OrderLine line) =>
      !Session.I.isTreadsUnit || _sapFactor(line) == null;

  /// A line priced by SAP, whatever the phone had to show for it. A kept
  /// order takes SAP's price on the day it is sent, not the copy on the phone
  /// (the user, 13 Nov 2026), so every such line is re-priced then.
  bool _takesSapPrice(OrderLine line) =>
      !_typesRate(line) &&
      !_approvedLines.contains(line.product.code) &&
      (_sapRateFor(line) != null || _sapPriceLater(line));

  /// A line whose SAP price could not be read for want of a signal: kept on
  /// the phone with no price, and priced from SAP when the draft is sent.
  bool _sapPriceLater(OrderLine line) =>
      _ratesOffline &&
      !_typesRate(line) &&
      _sapRateFor(line) == null &&
      !_approvedLines.contains(line.product.code);

  /// An item with a Manna Treads SAP rate is sold at that rate and nothing
  /// else (the user, 26 Sep 2026: the rep must not edit "the rates that are
  /// there in the list or are there from special rate of the business
  /// partner"). A lead gets the list price, a customer their special price or
  /// the list price, as the server decided. So every such item carries it —
  /// on an edit too, which moves an old line to today's SAP rate — and its box
  /// is locked. A line the manager already approved keeps what was approved.
  /// Lines with no quantity count for nothing, so filling every row is
  /// harmless.
  void _applySapRates() {
    for (final line in _lines) {
      final sap = _sapRateFor(line);
      if (sap == null || _approvedLines.contains(line.product.code)) continue;
      line.rate = sap.rate;
    }
  }

  /// Minimum stock is shared with every other rep in the field, so what this
  /// screen showed when it opened goes stale the moment someone else commits.
  /// Re-reading on a timer is what keeps a row from offering rolls that are
  /// already gone. The server still has the final say at submit time.
  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(kStockRefreshInterval, (_) async {
      if (!mounted || _submitting) return;
      try {
        final fresh = await Api.getMinimumStock();
        if (mounted) setState(() => _stock = fresh);
      } catch (_) {
        // A rep in a basement should not get an error banner every ten
        // seconds. The next tick tries again.
      }
    });
  }

  // ------------------------------------------------------------ filter ---

  /// Narrows the catalogue to one product family. Null means all of them.
  ///
  /// A rep walking into a shop is usually selling one family — a tread rubber
  /// call is not a bonding gum call — and scrolling past two hundred products
  /// of the wrong kind to reach them is the slowest part of taking an order.
  ProductCategory? _categoryFilter;

  /// Whether to show only items on the minimum-stock list, only items off it,
  /// or everything. Null means everything.
  ///
  /// Minimum stock is what a rep can promise today; everything else is made to
  /// order. Being able to see just the first is how a rep answers "what can you
  /// give me this week" without reading every row.
  bool? _stockFilter;

  /// The families offered in the picker.
  ///
  /// Fixed, not derived from the loaded catalogue. Deriving it meant the
  /// dropdown appeared blank and then popped into existence a second later when
  /// the products arrived, which read as the screen still loading. A family
  /// with nothing in it simply filters to an empty list, and the empty state
  /// says so.
  static const List<ProductCategory> _categories = [
    ProductCategory.pctr,
    ProductCategory.ctr,
    ProductCategory.bondingGum,
    ProductCategory.vulcanizingSolution,
  ];

  /// Whether [line] belongs in the catalogue at all — see
  /// [sapCatalogueVisible] for the rule and why each exception exists.
  bool _sapVisible(OrderLine line) => sapCatalogueVisible(
        isTreadsUnit: Session.I.isTreadsUnit,
        rateUnit: line.product.category.rateUnit,
        ratesAnswered: _sapRatesAnswered,
        ratesOffline: _ratesOffline,
        anySapRates: _sapRates.rates.isNotEmpty,
        alreadyOnOrder: _openedWith.contains(line.product.code),
        hasSapRate: _sapRates[line.product.code] != null,
      );

  List<OrderLine> get _filtered => _search.lines;

  /// What the search shows, and whether it had to look past the category
  /// and stock pickers to find it.
  ///
  /// Only the products found at the strictest level that found any — see
  /// core/product_search.dart. "bl 34 12" shows the 34*12 item alone, and a
  /// half-typed "13" still shows the 130s rather than nothing.
  ///
  /// 12 Dec 2026, the user: whatever product is searched, it must come up. A
  /// picker left on Bonding Gum from the last order hid the tread rubber the
  /// rep was typing, and "No matching products" read as "we do not make it".
  /// So when the pickers leave the search nothing, it searches the whole
  /// catalogue instead and the screen says so. Never past [_sapVisible]: an
  /// item that rule hides cannot be ordered at all.
  ({List<OrderLine> lines, bool pastPickers}) get _search {
    final visible = _lines.where(_sapVisible).toList();
    final picked = visible.where((l) {
      if (_categoryFilter != null && l.product.category != _categoryFilter) {
        return false;
      }
      if (_stockFilter != null) {
        final onList = _stock.containsKey(l.product.code);
        if (onList != _stockFilter) return false;
      }
      return true;
    }).toList();
    // Most ordered first among what the search finds (14 Dec 2026).
    List<OrderLine> find(List<OrderLine> from) => bestSearchMatches(_q, from,
        name: (l) => l.product.name,
        code: (l) => l.product.code,
        ordered: (l) => ItemOrderCounts.of(l.product.code));
    final found = find(picked);
    final narrowed = _categoryFilter != null || _stockFilter != null;
    if (found.isNotEmpty || !narrowed || _q.trim().isEmpty) {
      return (lines: found, pastPickers: false);
    }
    final everywhere = find(visible);
    return (lines: everywhere, pastPickers: everywhere.isNotEmpty);
  }

  /// Item codes that were on the order when this edit began.
  ///
  /// Fixed at open rather than recomputed as the user types: a manager who
  /// zeroes a line should see it stay where it is so they can put it back,
  /// not watch it jump down into the catalogue mid-edit.
  final Set<String> _openedWith = <String>{};

  /// The lines already on the order, so a manager opening an edit sees what
  /// they came to change before several hundred products they did not.
  List<OrderLine> get _onOrder => _filtered
      .where((l) => _openedWith.contains(l.product.code))
      .toList();

  /// Grouped for display, in the order the families are normally sold. Lines
  /// already on the order are pulled out into their own section above.
  Map<ProductCategory, List<OrderLine>> get _grouped {
    const order = [
      ProductCategory.pctr,
      ProductCategory.ctr,
      ProductCategory.bondingGum,
      ProductCategory.vulcanizingSolution,
      ProductCategory.other,
    ];
    final out = <ProductCategory, List<OrderLine>>{};
    final filtered = _filtered;
    for (final c in order) {
      final rows = filtered
          .where((l) =>
              l.product.category == c && !_openedWith.contains(l.product.code))
          .toList();
      if (rows.isNotEmpty) out[c] = rows;
    }
    return out;
  }

  List<OrderLine> get _picked => _lines.where((l) => !l.isEmpty).toList();

  double get _total => _picked.fold<double>(0, (t, l) => t + l.amount);

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m), duration: const Duration(seconds: 4)));

  // ------------------------------------------------------------ submit ---

  /// Everything that has to be true before an order can leave the phone.
  /// Returned as a message rather than a bool so the rep is told which one
  /// they tripped.
  String? _validate() {
    if (_picked.isEmpty) return 'Add at least one product.';
    if (_deliveryDate == null) return 'Pick a required delivery date.';
    // Mode of delivery is no longer asked (27 Nov 2026, the user). An old
    // order being edited keeps whatever it had: _transportMode is still
    // loaded from it and sent back unchanged.
    // Freight (Paid / To Pay) is no longer asked either (27 Nov 2026, the
    // user); an old order being edited keeps what it had, as above.
    final unpriced =
        _picked.where((l) => l.needsRate && !_sapPriceLater(l)).toList();
    if (unpriced.isNotEmpty) {
      final l = unpriced.first;
      return _typesRate(l)
          ? 'Enter a rate for ${l.product.name}.'
          : 'No price in SAP for ${l.product.name}.';
    }
    final broken = _picked.where((l) => l.product.isMisconfigured).toList();
    if (broken.isNotEmpty) {
      return '${broken.first.product.name} is missing its packing details.';
    }
    // Wanting more than the shelf holds is not an error, and refusing it here
    // would be wrong. Fifteen rolls against eight available is an order for
    // fifteen: eight come off the shelf and seven are made. The order is
    // placed in full and SAP decides what it can ship.
    return null;
  }

  /// Whether this order needs the customer's commitment before it may go.
  ///
  /// Exactly when it will escalate to the GM — the same test the manager's
  /// review uses (credit_commitment.json). An edit to an order that already
  /// carries one keeps it. A manager editing from their review is not the
  /// person who heard the customer's promise, so they are not asked to invent
  /// one; the GM sees "no commitment" and asks the rep.
  bool get _needsCommitment {
    if (widget.party.isLead) return false;
    if (!commitmentRequired(widget.party.doc, _total)) return false;
    if (_isEdit) {
      if (hasCommitment(widget.existingOrder!['custom_credit_commitment'])) {
        return false;
      }
      if (Session.I.isManager || Session.I.isGM) return false;
    }
    return true;
  }

  /// Asks the rep what the customer has committed to.
  ///
  /// Asked at the moment of sending, with the credit figures in front of
  /// them, because that is when the customer is still at the counter and the
  /// promise is still fresh. The date is optional: plenty of promises are
  /// "with the next order", and the GM sets one on approval anyway.
  Future<({String text, String? due})?> _askCommitment() async {
    final ctrl = TextEditingController();
    DateTime? due;
    String? problem;
    final a = agingOf(widget.party.doc);
    final why = escalationOf(widget.party.doc, _total);
    String rs(double v) => 'Rs ${v.toStringAsFixed(0)}';

    const orange = Color(0xFFF46A21);
    Widget figure(String label, String value, {bool red = false}) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
            decoration: BoxDecoration(
              color: red ? const Color(0xFFFFEBEE) : const Color(0xFFF7F7F8),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(children: [
              Text(label,
                  style: const TextStyle(fontSize: 11.5, color: Colors.black54)),
              const SizedBox(height: 2),
              Text(value,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: red ? Colors.red.shade700 : Colors.black87)),
            ]),
          ),
        );

    return showModalBottomSheet<({String text, String? due})?>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.fromLTRB(
              20, 0, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Over the limit, overdue past the payment terms (11 Oct
                // 2026), or both — the rep is told which.
                Text(
                    why.overLimit && why.pastTerms
                        ? 'Over limit and overdue'
                        : why.overLimit
                            ? 'Over credit limit'
                            : 'Overdue',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                if (why.overLimit)
                  Row(children: [
                    figure('Owes', rs(a.total)),
                    const SizedBox(width: 8),
                    figure('This order', rs(_total)),
                    const SizedBox(width: 8),
                    figure('Limit', rs(a.creditLimit), red: true),
                  ]),
                if (why.pastTerms) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                        color: const Color(0xFFFFEBEE),
                        borderRadius: BorderRadius.circular(12)),
                    child: Text('${pastTermsPhrase(widget.party.doc)}.',
                        style: TextStyle(
                            fontSize: 13, color: Colors.red.shade700)),
                  ),
                ],
                const SizedBox(height: 16),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    labelText: "Customer's promise",
                    filled: true,
                    fillColor: const Color(0xFFF7F7F8),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide:
                            const BorderSide(color: orange, width: 1.5)),
                    errorText: problem,
                    errorMaxLines: 3,
                  ),
                  onChanged: (_) {
                    if (problem != null) setLocal(() => problem = null);
                  },
                ),
                const SizedBox(height: 10),
                Row(children: [
                  ActionChip(
                    avatar: const Icon(Icons.event, size: 18, color: orange),
                    label: Text(due == null ? 'By when (optional)' : isoDate(due!)),
                    onPressed: () async {
                      final now = DateTime.now();
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: due ?? now.add(const Duration(days: 7)),
                        firstDate: now,
                        lastDate: now.add(const Duration(days: 365)),
                      );
                      if (picked != null) setLocal(() => due = picked);
                    },
                  ),
                  if (due != null)
                    IconButton(
                      tooltip: 'No date',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setLocal(() => due = null),
                    ),
                ]),
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: orange,
                    minimumSize: const Size.fromHeight(50),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: const Text('Send for approval',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  onPressed: () {
                    final p = commitmentProblem(ctrl.text);
                    if (p != null) {
                      setLocal(() => problem = p);
                      return;
                    }
                    Navigator.pop(ctx, (
                      text: ctrl.text.trim(),
                      due: due == null ? null : isoDate(due!),
                    ));
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The order as it will be sent: each selected product with what was
  /// counted, the rate and the amount, then the total and delivery date. The
  /// rep confirms or goes back to change it.
  Future<bool?> _confirmLines(DateTime delivery) {
    final lines = _picked;
    final primary = Theme.of(context).colorScheme.primary;
    String rs(double v) => 'Rs ${v.toStringAsFixed(2)}';
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        _isEdit
                            ? 'Save these changes?'
                            : 'Send this order for approval?',
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(
                        '${widget.party.label}  ·  '
                        '${lines.length} item${lines.length == 1 ? '' : 's'}',
                        style: const TextStyle(
                            fontSize: 13.5, color: Colors.black54)),
                  ]),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: lines.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final l = lines[i];
                  final unit = l.product.category.rateUnit;
                  final rate = l.rate > 0
                      ? 'Rs ${trimQty(l.rate)}/$unit'
                      : 'SAP price when sent';
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(l.product.name,
                                      style: const TextStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 2),
                                  Text('${l.packingNote}  ·  $rate',
                                      style: const TextStyle(
                                          fontSize: 12.5,
                                          color: Colors.black54)),
                                ]),
                          ),
                          const SizedBox(width: 8),
                          Text(rs(l.amount),
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w700)),
                        ]),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Row(children: [
                Expanded(
                  child: Text(
                      'Delivery ${delivery.day}/${delivery.month}/${delivery.year}',
                      style: const TextStyle(
                          fontSize: 14, color: Colors.black54)),
                ),
                Text('Total ${rs(_total)}',
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.bold)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
              child: Row(children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(50)),
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Back'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: primary,
                        minimumSize: const Size.fromHeight(50)),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(_isEdit ? 'Save' : 'Confirm & send',
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  /// Keeps an order that could not be sent for want of signal, and carries
  /// on exactly as if it had gone (the user, 13 Nov 2026: the app must not
  /// show that the net is gone). It is sent by itself when it can be.
  ///
  /// No stock is held by it — stock is committed in SAP, which this order has
  /// not reached — but that is as true of a sent order until SAP has it. What
  /// is checked again when it is sent: SAP's price on every line that takes
  /// one, and the customer's credit as they stand then.
  Future<void> _offerDraft(String deliveryDate,
      {({String text, String? due})? commitment}) async {
    if (!mounted) return;
    setState(() => _submitting = false);

    await PendingOrders.save(
      customer: widget.party.name,
      customerName: widget.party.label,
      deliveryDate: deliveryDate,
      items: [for (final l in _picked) l.toSalesOrderItem()],
      isLead: widget.party.isLead,
      commitment: commitment?.text,
      commitmentDue: commitment?.due,
      deliveryMode: _deliveryMode,
      transportMode: _transportMode,
      sapPending: {
        for (final l in _picked)
          if (_takesSapPrice(l))
            l.product.code: {
              // Rate per kg -> line rate, as OrderLine.lineRate works it.
              'f': l.product.rollWeight > 0 ? l.product.rollWeight : 1.0,
              // SAP's rate -> the rate box (sapRateFactor): the tin size for
              // solution, which SAP holds per litre. Absent on drafts kept
              // before 20 Nov 2026, which read it as 1.
              'k': _sapFactor(l) ?? 1.0,
              'n': l.product.name,
            },
      },
    );
    if (!mounted) return;
    _snack(commitment != null
        ? 'Order saved with your commitment ✓'
        : 'Order saved — sending for approval ✓');
    await Future.delayed(const Duration(milliseconds: 600));
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _submit() async {
    final problem = _validate();
    if (problem != null) return _snack(problem);

    final d = _deliveryDate!;
    final dd = '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';

    // Lines waiting for SAP's price: try SAP again first, the signal may be
    // back. Still none, and the order can only be kept on the phone — never
    // sent at no price. Done before the customer's promise is asked, so the
    // credit limit is judged on the priced total, not one missing lines.
    var keepOnPhone = false;
    if (_picked.any(_sapPriceLater)) {
      setState(() => _submitting = true);
      try {
        final rates = await Api.getSapRates(widget.party.name,
            lead: widget.party.isLead);
        _sapRates = rates;
        _ratesOffline = false;
        _applySapRates();
      } catch (e) {
        if (!isNetworkFailure(e) || _isEdit) {
          if (mounted) setState(() => _submitting = false);
          return _snack(humanError(e));
        }
        keepOnPhone = true;
      }
      if (!mounted) return;
      setState(() => _submitting = false);
      if (!keepOnPhone) {
        final again = _validate();
        if (again != null) return _snack(again);
      }
    }

    // Every selected line, read back before it goes (19 Nov 2026, the user's
    // request). Asked after the prices are settled, so what is shown is what
    // is sent; backing out leaves the order on screen untouched.
    if (await _confirmLines(d) != true || !mounted) return;

    // Before anything is sent, so backing out of the dialog leaves the order
    // on screen exactly as the rep built it.
    ({String text, String? due})? commitment;
    if (_needsCommitment) {
      commitment = await _askCommitment();
      if (commitment == null || !mounted) return;
    }

    if (keepOnPhone) {
      await _offerDraft(dd, commitment: commitment);
      return;
    }

    setState(() => _submitting = true);

    try {
      final String name;
      if (_isEdit) {
        name = '${widget.existingOrder!['name']}';
        await Api.updateOrderLines(
          orderName: name,
          items: [
            for (final l in _picked)
              l.toSalesOrderItem()
                ..['custom_rate_approved'] =
                    _approvedLines.contains(l.product.code) ? 1 : 0
          ],
          deliveryDate: dd,
          // Nothing has been signed off yet on an unapproved order, so the rep
          // simply saves. Once it has been approved, any change at all — a
          // quantity, a new product, even the delivery date — goes back to the
          // manager, because what they approved is no longer what will ship.
          returnForApproval: _wasApproved,
          isLead: widget.party.isLead,
          commitment: commitment?.text,
          commitmentDue: commitment?.due,
          deliveryMode: _deliveryMode,
          transportMode: _transportMode,
        );
        _snack(_wasApproved
            ? 'Order updated ✓ — sent back to your manager'
            : 'Order updated ✓  $name');
        // Back where the edit started, rather than onward into the rep's order
        // screen. A manager who edits from the review is not being sent to a
        // page offering to print a proforma.
        await Future.delayed(const Duration(milliseconds: 400));
        if (mounted) Navigator.pop(context, true);
        return;
      } else if (isLocalName(widget.party.name)) {
        // A lead or customer made with no signal and not on the server yet:
        // the order waits behind it on the phone and goes with its real name.
        await _offerDraft(dd, commitment: commitment);
        return;
      } else if (widget.party.isLead) {
        name = await Api.placeLeadOrder(
          lead: widget.party.name,
          items: [for (final l in _picked) l.toSalesOrderItem()],
          deliveryDate: dd,
          total: _total,
          deliveryMode: _deliveryMode,
          transportMode: _transportMode,
        );
        _snack('Order sent for approval ✓  $name');
        // A lead order has no proforma screen to go on to — it becomes a real
        // Sales Order only once the manager approves and the lead converts.
        await Future.delayed(const Duration(milliseconds: 400));
        if (mounted) Navigator.pop(context, true);
        return;
      } else {
        name = await Api.placeOrder(
          customer: widget.party.name,
          company: _company,
          items: [for (final l in _picked) l.toSalesOrderItem()],
          deliveryDate: dd,
          commitment: commitment?.text,
          commitmentDue: commitment?.due,
          deliveryMode: _deliveryMode,
          transportMode: _transportMode,
        );
        _snack(commitment != null
            ? 'Order sent with your commitment ✓  $name'
            : 'Order sent for approval ✓  $name');
      }

      await Future.delayed(const Duration(milliseconds: 400));
      if (mounted) {
        Navigator.pushReplacement(
            context,
            MaterialPageRoute(
                builder: (_) => OrderDetailScreen(orderName: name)));
      }
    } catch (e) {
      // No signal is the one failure worth offering a way out of: the rep is
      // standing in front of the customer and the order is already typed.
      // Every other failure means the server considered this order and said no,
      // so a draft would only defer the same answer. A timeout counts as no
      // signal (11 Nov 2026), as it does for every other queue: an order lost
      // to one bar of signal is worse than one the duplicate check flags.
      if (isNetworkFailure(e) && !_isEdit) {
        await _offerDraft(dd, commitment: commitment);
        return;
      }
      // The most likely failure is someone else getting there first, so the
      // screen refreshes before the rep looks at it again.
      _snack(humanError(e));
      try {
        final fresh = await Api.getMinimumStock();
        if (mounted) setState(() => _stock = fresh);
      } catch (_) {}
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// The family filter. Built from a fixed list so it is on screen from the
  /// first frame rather than arriving with the catalogue.
  Widget _categoryPicker() => DropdownButtonHideUnderline(
        child: DropdownButton<ProductCategory?>(
          value: _categoryFilter,
          isDense: true,
          isExpanded: true,
          icon: const Icon(Icons.keyboard_arrow_down),
          borderRadius: BorderRadius.circular(12),
          // The collapsed label stays short so it fits its half of the row;
          // the full family name is on each menu entry.
          selectedItemBuilder: (_) => [
            _pickerLabel('All Categories'),
            for (final c in _categories) _pickerLabel(c.shortLabel),
          ],
          items: [
            const DropdownMenuItem<ProductCategory?>(
                value: null, child: Text('All products')),
            for (final c in _categories)
              DropdownMenuItem<ProductCategory?>(
                  value: c, child: Text(c.label)),
          ],
          onChanged: (v) => setState(() => _categoryFilter = v),
        ),
      );

  /// The minimum-stock filter. Only offered to units that keep a pool at all —
  /// for the others every product would be "no minimum stock" and the control
  /// would sort nothing.
  Widget _stockPicker() {
    if (!_usesMinimumStock) return const SizedBox.shrink();
    return DropdownButtonHideUnderline(
      child: DropdownButton<bool?>(
        value: _stockFilter,
        isDense: true,
        isExpanded: true,
        icon: const Icon(Icons.keyboard_arrow_down),
        borderRadius: BorderRadius.circular(12),
        selectedItemBuilder: (_) => [
          _pickerLabel('Any stock'),
          _pickerLabel('Min stock'),
          _pickerLabel('Made to order'),
        ],
        items: const [
          DropdownMenuItem<bool?>(value: null, child: Text('Any stock')),
          DropdownMenuItem<bool?>(
              value: true, child: Text('On minimum stock')),
          DropdownMenuItem<bool?>(
              value: false, child: Text('Made to order only')),
        ],
        onChanged: (v) => setState(() => _stockFilter = v),
      ),
    );
  }

  Widget _pickerLabel(String text) => Align(
        alignment: Alignment.centerLeft,
        child: Text(text,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      );

  /// The rounded grey-edged pill each filter sits in.
  Widget _pill(Widget child) => Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: const Color(0xFFECECEC)),
        ),
        child: child,
      );

  // ------------------------------------------------------------- build ---

  @override
  Widget build(BuildContext context) {
    final name = widget.party.label;
    return Scaffold(
      appBar: AppBar(
        // Orange on this screen only (19 Nov 2026, the user's drawing), so
        // taking an order looks different from browsing.
        backgroundColor: Theme.of(context).colorScheme.primary,
        // The rep is told which kind of party this is up front. A lead order
        // follows the same path but has to be complete enough to invoice
        // before the manager can approve it, and finding that out at the
        // counter is better than finding out at approval.
        titleTextStyle: const TextStyle(
            fontSize: 20, fontWeight: FontWeight.w600, color: Colors.white),
        title: Text(_isEdit
            ? 'Edit ${widget.existingOrder!['name']}'
            : widget.party.isLead
                ? 'Lead order — $name'
                : 'Order — $name'),
        actions: [
          if (_mayReloadStock)
            IconButton(
              tooltip: 'Reload stock from SAP',
              onPressed: _reloading || _submitting ? null : _reloadStock,
              icon: _reloading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync),
            ),
          if (_usesMinimumStock)
            IconButton(
              tooltip: 'Slow movers',
              icon: const Icon(Icons.trending_down),
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const MinimumStockScreen())),
            ),
        ],
      ),
      body: Column(children: [
        // Said before the rep starts typing, not after they have built the
        // order. It does not block: the order is still worth taking, and the
        // rep may well be standing in front of the person who can supply the
        // address.
        if (_leadMissing.isNotEmpty)
          Container(
            width: double.infinity,
            color: const Color(0xFFFFF1F0),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.report_problem_outlined,
                  size: 16, color: Color(0xFFB3261E)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'This lead is missing its ${_leadMissing.join(', ').toLowerCase()}. '
                  'You can take the order, but your manager cannot approve it '
                  'until that is filled in.',
                  style: const TextStyle(fontSize: 12.5, height: 1.35),
                ),
              ),
            ]),
          ),
        // A copied order is built from what was copied plus the Add product
        // page (20 Nov 2026), so it has no catalogue to search or filter.
        if (!_isCopy)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
          child: Column(children: [
            TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, size: 26),
                hintText: 'Search products…',
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: Color(0xFFECECEC))),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                        color: Theme.of(context).colorScheme.primary,
                        width: 1.5)),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              onChanged: (v) => setState(() => _q = v),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: _pill(_categoryPicker())),
              if (_usesMinimumStock) ...[
                const SizedBox(width: 10),
                Expanded(child: _pill(_stockPicker())),
              ],
            ]),
          ]),
        ),
        Expanded(
          child: FutureBuilder<void>(
            future: _init,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snap.hasError) {
                return Center(child: Text(humanError(snap.error)));
              }
              if (_lines.isEmpty) {
                return const Center(child: Text('No sellable items found.'));
              }
              // A copied order shows only what is on it (19 Nov 2026, the
              // user's request): the catalogue under it was hundreds of rows
              // nobody had asked for. More are added on the Add product page.
              final catalogueHidden = _isCopy;
              final groups = catalogueHidden
                  ? const <ProductCategory, List<OrderLine>>{}
                  : _grouped;
              final onOrder = _onOrder;
              // A copy whose every line was dropped still shows why, and how
              // to add something.
              if (groups.isEmpty && onOrder.isEmpty && !catalogueHidden) {
                return const Center(child: Text('No matching products.'));
              }
              return ListView(
                children: [
                  if (!catalogueHidden && _search.pastPickers)
                    Container(
                      width: double.infinity,
                      color: const Color(0xFFFFF8E1),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: const Text(
                          'Nothing under the chosen filters, so these are '
                          'from all products.',
                          style: TextStyle(fontSize: 13)),
                    ),
                  // The blue note on SAP-priced items ("priced from SAP and
                  // locked", the read time, a customer-code mismatch) was
                  // removed on 12 Nov 2026 at the user's request: the locked
                  // rate on each row already says it.
                  if (_copyLeftOut.isNotEmpty)
                    Container(
                      width: double.infinity,
                      color: const Color(0xFFFFF1F0),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: Text(
                          'Could not be copied: '
                          '${_copyLeftOut.join(', ')}',
                          style: const TextStyle(
                              fontSize: 13, color: Color(0xFFB3261E))),
                    ),
                  if (onOrder.isNotEmpty) ...[
                    Container(
                      width: double.infinity,
                      color: const Color(0xFFFFF3E0),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Text(
                          _isEdit
                              ? 'ALREADY ON THIS ORDER  (${onOrder.length})'
                              : 'THIS ORDER  (${onOrder.length})  ·  COPIED FROM ${widget.copyFrom?['name'] ?? 'A PREVIOUS ORDER'}',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.4,
                              color: Colors.orange.shade900)),
                    ),
                    for (final line in onOrder)
                      _row(line, () => setState(() {})),
                  ],
                  if (catalogueHidden)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                          foregroundColor:
                              Theme.of(context).colorScheme.primary,
                          side: BorderSide(
                              color: Theme.of(context).colorScheme.primary,
                              width: 1.4),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                        ),
                        onPressed: _submitting ? null : _openPicker,
                        icon: const Icon(Icons.add),
                        label: const Text('Add product',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  for (final entry in groups.entries) ...[
                    _sectionHeader(entry.key, entry.value.length),
                    for (final line in entry.value)
                      ProductRow(
                        // Keyed by item so a filter change re-uses the same
                        // row state instead of resetting the typed rate.
                        key: ValueKey(line.product.code),
                        line: line,
                        stock: _stock[line.product.code],
                        showMinimumStock: _usesMinimumStock,
                        // Only the lines the manager actually signed off are
                        // frozen. A product added since still needs pricing.
                        rateLocked: _approvedLines.contains(line.product.code),
                        sapRate: _sapRateFor(line),
                        leadOrder: _sapRates.listOnly,
                        typedRate: _typesRate(line),
                        sapPriceLater: _sapPriceLater(line),
                        onChanged: () => setState(() {}),
                      ),
                  ],
                  const SizedBox(height: 12),
                ],
              );
            },
          ),
        ),
      ]),
      bottomNavigationBar: _footer(),
    );
  }

  /// One product row as this order shows it — used by the list here and by
  /// the Add product page, so both price and check a line the same way.
  Widget _row(OrderLine line, VoidCallback onChanged) => ProductRow(
        key: ValueKey(line.product.code),
        line: line,
        stock: _stock[line.product.code],
        showMinimumStock: _usesMinimumStock,
        rateLocked: _approvedLines.contains(line.product.code),
        sapRate: _sapRateFor(line),
        leadOrder: _sapRates.listOnly,
        typedRate: _typesRate(line),
        sapPriceLater: _sapPriceLater(line),
        onChanged: onChanged,
      );

  /// Opens the Add product page for a copied order. What is picked there
  /// comes back onto this order, with the copied lines; backing out of the
  /// page without Done puts back everything picked on it.
  Future<void> _openPicker() async {
    final candidates = _lines
        .where((l) => !_openedWith.contains(l.product.code) && _sapVisible(l))
        .toList();
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => ProductPickerScreen(
              candidates: candidates,
              rowBuilder: (line, changed) => _row(line, () {
                changed();
                if (mounted) setState(() {});
              }),
            )));
    if (!mounted) return;
    setState(() {
      for (final l in candidates) {
        if (l.isEmpty) continue;
        if (done == true) {
          _openedWith.add(l.product.code);
        } else {
          l
            ..rolls = 0
            ..looseBelts = 0
            ..boxes = 0
            ..cans = 0;
        }
      }
    });
  }

  Widget _sectionHeader(ProductCategory c, int count) => Container(
        width: double.infinity,
        color: const Color(0xFFF0F0F0),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Text.rich(TextSpan(children: [
          TextSpan(
              text: c.label,
              style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Colors.black54)),
          TextSpan(
              text: '  ($count)',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.primary)),
        ])),
      );

  /// The item count and total on a strip of their own, then the delivery
  /// date and the send button side by side — the billing-app layout the reps
  /// asked for (19 Nov 2026). The date is still required; it just no longer
  /// takes a whole outlined box.
  Widget _footer() {
    final primary = Theme.of(context).colorScheme.primary;
    final n = _picked.length;
    final d = _deliveryDate;
    return SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // Mode of delivery and Freight (Paid / To Pay) were asked here from
        // 14 Nov 2026 until the user had both removed on 27 Nov 2026.
        Container(
          width: double.infinity,
          color: const Color(0xFFF0F0F0),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(children: [
            Expanded(
              child: Text('$n item${n == 1 ? '' : 's'}',
                  style: const TextStyle(fontSize: 16)),
            ),
            Container(width: 1, height: 22, color: const Color(0xFFBDBDBD)),
            Expanded(
              child: Text('Rs ${_total.toStringAsFixed(2)}',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold)),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Row(children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _submitting
                    ? null
                    : () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: context,
                          initialDate:
                              _deliveryDate ?? now.add(const Duration(days: 7)),
                          firstDate: now,
                          lastDate: now.add(const Duration(days: 365)),
                        );
                        if (picked != null) {
                          setState(() => _deliveryDate = picked);
                        }
                      },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.event, size: 18, color: primary),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                                d == null
                                    ? 'Pick delivery date'
                                    : '${d.day}/${d.month}/${d.year}',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: primary)),
                          ),
                        ]),
                        const SizedBox(height: 2),
                        Text(
                            d == null
                                ? 'Required delivery date'
                                : 'Required delivery date · tap to change',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 12, color: Colors.black54)),
                      ]),
                ),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 52),
                padding: const EdgeInsets.symmetric(horizontal: 22),
              ),
              onPressed: _submitting ? null : _submit,
              child: _submitting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : Text(_isEdit ? 'Save Changes' : 'Send for Approval',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
      ]),
    );
  }
}

// -------------------- COLLECTION --------------------
