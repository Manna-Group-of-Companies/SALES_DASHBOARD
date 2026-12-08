// The minimum-stock list, as a rep needs to read it: what is on the shelf.
//
// This screen used to be the aging list. It sorted by how long it had been
// since anything sold, highlighted items drifting towards dead stock, and broke
// every pool down into the dated batches it was made up of. All of that was
// removed on 21 August 2026 — the business does not want the floor or the field
// making decisions about stock age, and a rep hunting "things to clear" was
// answering a question nobody had asked them.
//
// **The dated batches still exist**, in ERPNext and in the model: `availableQty`
// is summed from them, so they are the live record of what is on the shelf. They
// are simply never shown. Nothing here should reintroduce a date, an age, or a
// batch breakdown.
//
// **The minimum held back is not shown either.** That figure is what management
// has decided to keep against an item's name, and it is theirs — a rep quoting
// it to a customer describes how the company runs its shelf rather than what
// they can sell. Reps get the available number and nothing else. The production
// and stock screens still show it, because deciding it is their job.
//
// **It works as the dashboard's Stock page does** (3 December 2026), because
// the user asked that a manager can do on the phone whatever the website lets
// them: it opens on what can be promised, with the page's tiles, filters,
// quality and pattern pickers, search and reload from SAP. The rules, and the
// one thing of the page's kept off the phone, are in core/stock_list_view.dart.

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/item_naming.dart';
import 'package:manna_field_sales/core/server_clock.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/core/stock_list_view.dart';
import 'package:manna_field_sales/core/sync_scope.dart';
import 'package:manna_field_sales/models/min_stock.dart';
import 'package:manna_field_sales/screens/manager/manager_ui.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/widgets/info_box.dart';
import 'package:manna_field_sales/widgets/offline_banner.dart';
import 'package:manna_field_sales/widgets/sync_all_button.dart';

class MinimumStockScreen extends StatefulWidget {
  const MinimumStockScreen({super.key});
  @override
  State<MinimumStockScreen> createState() => _MinimumStockScreenState();
}

class _MinimumStockScreenState extends State<MinimumStockScreen> {
  late Future<List<MinStockDetail>> _load;

  // Held here rather than in the field, so a reload that redraws the list
  // does not clear the search while it still narrows the rows.
  final TextEditingController _search = TextEditingController();
  StockFilter _filter = StockFilter.sellable;
  String _quality = '';
  String _pattern = '';
  bool _reloading = false;

  /// When the stock last came from SAP. Null until read, and whenever it
  /// cannot be: the line is then left out, because one that guesses is worse
  /// than none.
  String? _lastSync;

  /// The Sync button's rule (core/sync_scope.dart): the warehouse is Manna
  /// Treads', so another unit's login is not offered a fetch of it.
  bool get _mayReload => syncsForSession(Session.I).contains(SyncKind.stock);

  @override
  void initState() {
    super.initState();
    _load = Api.getMinimumStockDetailed();
    _readLastSync();
    // The Sync button over every screen does not reload what is showing; this
    // list re-reads when that button's sync settles, as the order screen does.
    SapSyncAll.epoch.addListener(_reread);
  }

  @override
  void dispose() {
    SapSyncAll.epoch.removeListener(_reread);
    _search.dispose();
    super.dispose();
  }

  void _reread() {
    if (!mounted) return;
    setState(() => _load = Api.getMinimumStockDetailed());
    _readLastSync();
  }

  Future<void> _refresh() async {
    _reread();
    try {
      await _load;
    } catch (_) {
      // The list says what went wrong; the spinner only needs to stop.
    }
  }

  Future<void> _readLastSync() async {
    if (!_mayReload) return;
    try {
      final s = await Api.stockSyncStatus();
      if (mounted) {
        setState(() => _lastSync = s.isEmpty ? null : textOf(s['last_sync_at']));
      }
    } catch (_) {
      // Silent, as on the credit bar: a note about the figures' age must not
      // shout over the figures.
      if (mounted) setState(() => _lastSync = null);
    }
  }

  /// The page's "Reload from SAP", by the order screen's path: ask, wait for
  /// the office server to fetch, then show what it fetched.
  Future<void> _reloadFromSap() async {
    if (_reloading) return;
    final before = _lastSync;
    setState(() => _reloading = true);
    _snack('Asking SAP for the latest stock…');
    try {
      await Api.syncStockAndWait();
      if (!mounted) return;
      setState(() => _load = Api.getMinimumStockDetailed());
      await _load;
      await _readLastSync();
      // Every good run stamps a new sync time. A request kept on the phone
      // returns at once and reads back the time it already had, so it has
      // fetched nothing to call up to date.
      if (mounted) {
        _snack(_lastSync != null && _lastSync != before
            ? 'Stock is up to date with SAP.'
            : 'Stock sync requested.');
      }
    } catch (e) {
      if (mounted) _snack(humanError(e));
    } finally {
      if (mounted) setState(() => _reloading = false);
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Minimum Stock'),
        actions: [
          if (_mayReload)
            IconButton(
              tooltip: 'Reload from SAP',
              onPressed: _reloading ? null : _reloadFromSap,
              icon: _reloading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync),
            ),
        ],
      ),
      body: FutureBuilder<List<MinStockDetail>>(
        future: _load,
        builder: (context, snap) {
          // A reload keeps the last list on screen until the new one lands.
          if (snap.hasData) return _list(snap.data!);
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          return _scrollable([
            SliverFillRemaining(
                hasScrollBody: false,
                child: ErrorState(error: snap.error, onRetry: _reread)),
          ]);
        },
      ),
    );
  }

  Widget _scrollable(List<Widget> slivers) => RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(), slivers: slivers),
      );

  Widget _list(List<MinStockDetail> all) {
    // Items with no roll weight are left off — see shownAsRollsAndBelts.
    final visible = shownAsRollsAndBelts(all);
    final counts = countStock(visible);
    final qualities = stockQualities(visible);
    final patterns = stockPatterns(visible);
    final quality = stillOffered(_quality, qualities);
    final pattern = stillOffered(_pattern, patterns);
    final rows = filterStock(visible,
        filter: _filter,
        quality: quality,
        pattern: pattern,
        query: _search.text);
    final unweighed = Session.I.isManager ? unweighedCount(all) : 0;

    return Column(children: [
      // Matters more here than anywhere else: these figures are what a
      // rep decides whether to promise stock on, and offline they cannot
      // see bookings other reps have made since. Nothing can actually be
      // taken until the order is sent, but the rep should know that the
      // numbers in front of them are a snapshot.
      OfflineBanner.forKeys(CacheKeys.minimumStock),
      Expanded(
        child: _scrollable([
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_lastSync != null) _syncLine(),
                    // Only a manager is told, because only a manager can get
                    // the weights filled in. Nobody sees these items on the
                    // phone, so without the count nobody would miss them.
                    if (unweighed > 0)
                      InfoBox(
                          icon: Icons.info_outline,
                          color: toneColor(Tone.warn),
                          text: unweighedNotice(unweighed)),
                    _tiles(counts),
                    _filters(counts, qualities, patterns, quality, pattern),
                  ]),
            ),
          ),
          if (rows.isEmpty)
            SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                    icon: Icons.inventory_2_outlined,
                    text: emptyStockText(
                        filter: _filter,
                        query: _search.text,
                        quality: quality,
                        pattern: pattern)))
          else
            SliverList.separated(
              itemCount: rows.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) => _StockRow(detail: rows[i]),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ]),
      ),
    ]);
  }

  Widget _syncLine() => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          const Icon(Icons.sync, size: 14, color: kMuted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
                'SAP stock · last synced '
                '${syncedAgo(_lastSync, ServerClock.I.now())}'
                '${_reloading ? ' · Syncing with SAP…' : ''}',
                style: const TextStyle(fontSize: 12, color: kMuted)),
          ),
        ]),
      );

  Widget _tiles(StockCounts c) => IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: _Tile(
                label: 'Available to promise',
                value: availableRollsText(c.rolls),
                tone: Tone.good),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _Tile(
                label: 'Out of stock',
                value: '${c.noneLeft}',
                foot: 'Items',
                tone: c.noneLeft > 0 ? Tone.warn : null),
          ),
        ]),
      );

  Widget _filters(StockCounts counts, List<String> qualities,
      List<String> patterns, String quality, String pattern) {
    final pickers = [
      if (worthOffering(qualities))
        _picker(
            value: quality,
            options: qualities,
            any: 'All qualities',
            onChanged: (v) => setState(() => _quality = v)),
      if (worthOffering(patterns))
        _picker(
            value: pattern,
            options: patterns,
            any: 'All patterns',
            onChanged: (v) => setState(() => _pattern = v)),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final f in StockFilter.values)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('${stockFilterLabel(f)}  ${counts.of(f)}'),
                selected: _filter == f,
                showCheckmark: false,
                onSelected: (_) => setState(() => _filter = f),
              ),
            ),
        ]),
      ),
      if (pickers.isNotEmpty) ...[
        const SizedBox(height: 8),
        Row(children: [
          for (var i = 0; i < pickers.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: pickers[i]),
          ],
        ]),
      ],
      const SizedBox(height: 8),
      TextField(
        controller: _search,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          isDense: true,
          hintText: 'Search item',
          prefixIcon: const Icon(Icons.search, size: 20),
          filled: true,
          fillColor: const Color(0xFFF3F4F6),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none),
        ),
      ),
      const SizedBox(height: 6),
    ]);
  }

  Widget _picker(
          {required String value,
          required List<String> options,
          required String any,
          required ValueChanged<String> onChanged}) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
            border: Border.all(color: kLine),
            borderRadius: BorderRadius.circular(12)),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: value,
            isExpanded: true,
            style: const TextStyle(fontSize: 13, color: Colors.black87),
            items: [
              DropdownMenuItem(
                  value: '',
                  child: Text(any, overflow: TextOverflow.ellipsis)),
              for (final o in options)
                DropdownMenuItem(
                    value: o, child: Text(o, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => onChanged(v ?? ''),
          ),
        ),
      );
}

/// One headline figure over the list, as the page draws its tiles.
class _Tile extends StatelessWidget {
  final String label;
  final String value;
  final String? foot;
  final Tone? tone;
  const _Tile({required this.label, required this.value, this.foot, this.tone});

  @override
  Widget build(BuildContext context) => Panel(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 10, letterSpacing: 0.4, color: kMuted)),
          const SizedBox(height: 2),
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: tone == null ? kInk : toneColor(tone!))),
          if (foot != null)
            Text(foot!, style: const TextStyle(fontSize: 11, color: kMuted)),
        ]),
      );
}

/// One item and what is free to sell of it, with its code and what its name
/// parses to underneath, as the page lists it. Nothing else belongs on this
/// row.
class _StockRow extends StatelessWidget {
  final MinStockDetail detail;
  const _StockRow({required this.detail});

  @override
  Widget build(BuildContext context) {
    // Only items with both weights reach here — the screen drops the rest, so
    // every row has a real roll count and an empty one means "none left".

    // Empty is worth colouring because it changes what the rep can promise.
    // "Below the minimum" is deliberately not a state here any more — the rep
    // is not shown the minimum, so a colour keyed to it would be unreadable.
    final empty = !hasStock(detail.stock);

    return ListTile(
      leading: Icon(Icons.inventory_2_outlined,
          color: toneColor(empty ? Tone.warn : Tone.good)),
      title: Text(stockLabel(detail),
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SizedBox(height: 4),
        if (empty)
          const StatusPill('None', tone: Tone.warn)
        else
          Text(describeStock(detail.stock),
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: toneColor(Tone.good))),
        const SizedBox(height: 3),
        Text(stockCodeLine(detail),
            style: const TextStyle(fontSize: 12, color: kMuted)),
      ]),
    );
  }
}
