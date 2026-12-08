// The GM's follow-up — every order they approved, after the approval.
//
// The dashboard's Follow-up (GmFollowUpPage / GmFollowUpOrderPage), on the
// GM's phone from 2 Dec 2026. Same reads, same piles, same story: the rules
// are core/follow_up.dart, held to shared/fixtures/follow_up.json with the
// dashboard. The GM may close a condition, send it back, and add a note at any
// stage; every one of those goes through writeOrQueue.
//
// Laid out for a phone (the GM, 2 Dec 2026): no count tiles above the list,
// the counts are on the filter chips; the orders sit under the day they were
// placed, newest first. Within a day the most pressing pile comes first.

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/credit_commitment.dart';
import 'package:manna_field_sales/core/credit_condition.dart';
import 'package:manna_field_sales/core/day_groups.dart';
import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/follow_up.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/core/utils.dart' show serverNow;
import 'package:manna_field_sales/screens/manager/manager_order_review_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_ui.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/core/order_track.dart';
import 'package:manna_field_sales/core/pick_list.dart';
import 'package:manna_field_sales/core/sap_sent.dart' show sapNumbersOf;
import 'package:manna_field_sales/widgets/order_track_view.dart';

/// Every order to follow up, each with its SAP track (2 Dec 2026), as the
/// dashboard's Follow-up shows it. Pick lists failing leave them "Not known".
Future<List<Map<String, dynamic>>> _loadFollowUps() async {
  final r = await Future.wait<Object?>(
      [Api.getFollowUps(), Api.pickListsOrNull(), Api.pickListsSince()]);
  final rows = r[0] as List<Map<String, dynamic>>;
  attachTracks([for (final f in rows) f['order'] as Map<String, dynamic>],
      r[1] as List<PickList>?,
      pickListsSince: r[2] as String);
  return rows;
}

/// One order's follow-up, with its track from its own pick lists.
Future<Map<String, dynamic>> _loadFollowUp(String salesOrder) async {
  final r = await Future.wait<Object?>([
    Api.getFollowUp(salesOrder),
    Api.pickListsOrNull(salesOrder: salesOrder),
    Api.pickListsSince(),
  ]);
  final f = r[0] as Map<String, dynamic>;
  final order = f['order'] as Map<String, dynamic>;
  final t = trackForRow(order, r[1] as List<PickList>?,
      pickListsSince: r[2] as String);
  if (t != null) order['_track'] = t;
  return f;
}

Tone _toneOf(String t) => switch (t) {
      'danger' => Tone.bad,
      'warn' => Tone.warn,
      'ok' => Tone.good,
      'info' => Tone.info,
      _ => Tone.neutral,
    };

List<Map<String, dynamic>> _rows(dynamic v) =>
    ((v as List?) ?? const []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();

class GMFollowUpScreen extends StatefulWidget {
  const GMFollowUpScreen({super.key});
  @override
  State<GMFollowUpScreen> createState() => _GMFollowUpScreenState();
}

class _GMFollowUpScreenState extends State<GMFollowUpScreen> {
  late Future<List<Map<String, dynamic>>> _future;
  String _filter = 'all';
  String _query = '';

  @override
  void initState() {
    super.initState();
    _future = _loadFollowUps();
  }

  void _reload() => setState(() => _future = _loadFollowUps());

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Follow-up')),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return ErrorState(error: snap.error, onRetry: _reload);
          }
          // Read once per load: re-sorting on every build would move rows
          // under the GM's thumb at midnight.
          final today = serverNow();
          final sorted = [
            for (final f in snap.data!)
              (
                f: f,
                bucket: followUpBucket(
                    poStatus: (f['order'] as Map)['custom_po_status'],
                    conditions: _rows(f['conditions']),
                    today: today),
              ),
          ]..sort((a, b) {
              final r = kFollowUpBuckets.indexOf(a.bucket) -
                  kFollowUpBuckets.indexOf(b.bucket);
              if (r != 0) return r;
              return textOf((b.f['order'] as Map)['custom_gm_approved_on'])
                  .compareTo(textOf((a.f['order'] as Map)['custom_gm_approved_on']));
            });
          int count(String b) => sorted.where((x) => x.bucket == b).length;
          final q = _query.trim().toLowerCase();
          final shown = sorted.where((x) {
            if (_filter != 'all' && x.bucket != _filter) return false;
            if (q.isEmpty) return true;
            final o = x.f['order'] as Map;
            // Either company's SAP number finds the order, as on the dashboard.
            return [
              o['name'],
              o['custom_sap_sales_order'],
              o['custom_mt_sales_order'],
              o['customer_name'],
              o['custom_sales_person'],
            ].any((v) => textOf(v).toLowerCase().contains(q));
          }).toList();

          return RefreshIndicator(
            onRefresh: () async => _reload(),
            child: ListView(padding: const EdgeInsets.all(12), children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (final b in ['all', ...kFollowUpBuckets])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        // The counts the tiles above the list used to carry.
                        // Only Overdue goes red, and only when there is one.
                        label: Text(
                            b == 'all'
                                ? 'All (${sorted.length})'
                                : '${kFollowUpLabel[b]!} (${count(b)})',
                            style: b == 'overdue' && count(b) > 0
                                ? TextStyle(
                                    color: toneColor(Tone.bad),
                                    fontWeight: FontWeight.w600)
                                : null),
                        selected: _filter == b,
                        onSelected: (_) => setState(() => _filter = b),
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 8),
              TextField(
                decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Customer, order, SAP no. or rep',
                    border: OutlineInputBorder(),
                    isDense: true),
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 10),
              if (shown.isEmpty)
                EmptyState(
                    icon: Icons.check_circle_outline,
                    text: sorted.isEmpty
                        ? 'No orders to follow up'
                        : 'No matching orders'),
              for (final g in groupByDay(
                  shown, (x) => (x.f['order'] as Map)['transaction_date'])) ...[
                SectionTitle(dayHeading(g.day, today),
                    trailing: Text(
                        '${g.items.length} order${g.items.length == 1 ? '' : 's'}',
                        style: const TextStyle(fontSize: 12, color: kMuted))),
                for (final x in g.items)
                  _FollowUpCard(
                    f: x.f,
                    bucket: x.bucket,
                    today: today,
                    onTap: () async {
                      await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => GMFollowUpOrderScreen(
                                  salesOrder:
                                      '${(x.f['order'] as Map)['name']}')));
                      _reload();
                    },
                  ),
              ],
            ]),
          );
        },
      ),
    );
  }
}

class _FollowUpCard extends StatelessWidget {
  final Map<String, dynamic> f;
  final String bucket;
  final DateTime today;
  final VoidCallback onTap;
  const _FollowUpCard(
      {required this.f,
      required this.bucket,
      required this.today,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final o = Map<String, dynamic>.from(f['order'] as Map);
    final conds = _rows(f['conditions']);
    final live = conds.where((c) => textOf(c['status']) != kCondClosed).toList();
    final c = live.isNotEmpty ? live.first : (conds.isNotEmpty ? conds.first : null);
    final late = c != null &&
        conditionOverdue(
            status: textOf(c['status']),
            dueDateIso: textOf(c['due_date']),
            today: today);
    final answers = _rows(f['comments'])
        .where((m) => textOf(m['author_role']) == 'Sales Rep')
        .toList();
    final reply = answers.isNotEmpty
        ? textOf(answers.last['comment'])
        : (c == null ? '' : textOf(c['response']));
    final p = followUpProgress(o);
    final sap = sapNumbersOf(o);

    return Panel(
      onTap: onTap,
      color: bucket == 'answered' ? const Color(0xFFEFF6FF) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(textOf(o['customer_name']),
                  style: const TextStyle(fontWeight: FontWeight.bold))),
          StatusPill(p.text, tone: _toneOf(p.tone)),
        ]),
        const SizedBox(height: 2),
        Text(
            '${textOf(o['custom_sales_person'])} · ${money(numOf(o['grand_total']))}',
            style: const TextStyle(fontSize: 12, color: kMuted)),
        const SizedBox(height: 4),
        // SAP's numbers once SAP has the order, both companies' and labelled
        // as on every other order list (26 Nov 2026): the ones the factory,
        // the delivery note and the invoice carry.
        Text(
            sap.isNotEmpty
                ? '$sap · ${o['name']}'
                : 'Not in SAP · ${o['name']}',
            style: const TextStyle(fontSize: 12)),
        if (textOf(o['custom_sap_invoice']).isNotEmpty)
          Text(
              'Invoice ${textOf(o['custom_sap_invoice'])}'
              '${textOf(o['custom_sap_invoice_date']).isNotEmpty ? ' · ${shortDate(o['custom_sap_invoice_date'])}' : ''}',
              style: const TextStyle(fontSize: 12)),
        if (o['_track'] is OrderTrack) ...[
          const SizedBox(height: 6),
          OrderTrackLine(
              track: o['_track'] as OrderTrack,
              rep: textOf(o['custom_sales_person'])),
        ],
        const Divider(height: 14),
        if (c == null)
          const Text('No condition',
              style: TextStyle(fontSize: 12, color: kMuted))
        else ...[
          Text(textOf(c['condition']),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          Row(children: [
            // Red means one thing: past its due date, somebody must chase it.
            StatusPill(late ? 'Overdue' : textOf(c['status']),
                tone: late ? Tone.bad : Tone.good),
            const SizedBox(width: 6),
            Text(
                textOf(c['due_date']).isNotEmpty
                    ? 'due ${shortDate(c['due_date'])}'
                    : 'no due date',
                style: const TextStyle(fontSize: 12, color: kMuted)),
          ]),
        ],
        if (reply.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text('“$reply”',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontStyle: FontStyle.italic)),
        ],
        const SizedBox(height: 4),
        Text(kFollowUpLabel[bucket]!,
            style: const TextStyle(fontSize: 11, color: kMuted)),
      ]),
    );
  }
}

/// One order: its history, its conditions with the GM's decisions, and a note.
class GMFollowUpOrderScreen extends StatefulWidget {
  final String salesOrder;
  const GMFollowUpOrderScreen({super.key, required this.salesOrder});
  @override
  State<GMFollowUpOrderScreen> createState() => _GMFollowUpOrderScreenState();
}

class _GMFollowUpOrderScreenState extends State<GMFollowUpOrderScreen> {
  late Future<Map<String, dynamic>> _future;
  final _note = TextEditingController();
  final Map<String, TextEditingController> _decisionNotes = {};
  String? _busy;

  @override
  void initState() {
    super.initState();
    _future = _loadFollowUp(widget.salesOrder);
  }

  @override
  void dispose() {
    _note.dispose();
    for (final c in _decisionNotes.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _reload() =>
      setState(() => _future = _loadFollowUp(widget.salesOrder));

  TextEditingController _noteFor(String id) =>
      _decisionNotes.putIfAbsent(id, TextEditingController.new);

  void _say(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> _decide(Map<String, dynamic> c, bool close,
      Map<String, dynamic> order) async {
    final id = '${c['name']}';
    setState(() => _busy = '$id:$close');
    try {
      await Api.decideCondition(id,
          closed: close,
          note: _noteFor(id).text,
          salesOrder: textOf(order['name']),
          customer: textOf(order['customer']));
      _noteFor(id).clear();
      _say(close ? 'Condition closed as met.' : 'Sent back to the rep.');
      _reload();
    } catch (e) {
      _say(humanError(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _addNote(Map<String, dynamic> order) async {
    final text = _note.text.trim();
    if (text.isEmpty) {
      _say(kCommentEmpty);
      return;
    }
    setState(() => _busy = 'note');
    try {
      await Api.addFollowUpNote(
          salesOrder: textOf(order['name']),
          comment: text,
          customer: textOf(order['customer']));
      _note.clear();
      _say('Note added. The rep reads it under the condition.');
      _reload();
    } catch (e) {
      _say(humanError(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.salesOrder)),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return ErrorState(error: snap.error, onRetry: _reload);
          }
          final order = Map<String, dynamic>.from(snap.data!['order'] as Map);
          final conditions = _rows(snap.data!['conditions']);
          final comments = _rows(snap.data!['comments']);
          final today = serverNow();
          final timeline = followUpTimeline(
            rep: textOf(order['custom_sales_person']),
            placedAt: textOf(order['custom_order_placed_at']),
            commitment: textOf(order['custom_credit_commitment']),
            commitmentDue: textOf(order['custom_credit_commitment_due']),
            gmApprovedBy: textOf(order['custom_gm_approved_by']),
            gmApprovedOn: textOf(order['custom_gm_approved_on']),
            comments: comments,
            conditions: conditions,
          );
          final p = followUpProgress(order);
          final role = orderRoleOf(
              isGM: Session.I.isGM, isManager: Session.I.isManager);

          return RefreshIndicator(
            onRefresh: () async => _reload(),
            child: ListView(padding: const EdgeInsets.all(12), children: [
              Panel(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text(textOf(order['customer_name']),
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16))),
                        StatusPill(p.text, tone: _toneOf(p.tone)),
                      ]),
                      const SizedBox(height: 4),
                      Text(
                          '${textOf(order['custom_sales_person'])} · '
                          '${money(numOf(order['grand_total']))}',
                          style: const TextStyle(color: kMuted)),
                      if (textOf(order['custom_sap_sales_order']).isNotEmpty)
                        Text('SAP ${textOf(order['custom_sap_sales_order'])}'),
                      if (textOf(order['custom_sap_invoice']).isNotEmpty)
                        Text('Invoice ${textOf(order['custom_sap_invoice'])}'),
                      const SizedBox(height: 8),
                      // The order itself: its lines, the credit picture, and
                      // for one the GM approved and nobody has pushed, Push
                      // to SAP and Withdraw (3 Dec 2026). The dashboard links
                      // there from its follow-up; the phone had no way back.
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.receipt_long, size: 18),
                          label: const Text('Open order'),
                          onPressed: () async {
                            await Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) => ManagerOrderReviewScreen(
                                        orderName: widget.salesOrder)));
                            if (mounted) _reload();
                          },
                        ),
                      ),
                    ]),
              ),
              if (order['_track'] is OrderTrack)
                OrderTrackPanel(
                    track: order['_track'] as OrderTrack,
                    rep: textOf(order['custom_sales_person']),
                    placedOn: textOf(order['transaction_date'])),
              const SectionTitle('Conditions'),
              if (conditions.isEmpty)
                const Panel(
                    child: Text('No condition on this order.',
                        style: TextStyle(color: kMuted))),
              for (final c in conditions)
                _conditionCard(c, order, today),
              const SectionTitle('History'),
              Panel(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (timeline.isEmpty)
                        const Text('Nothing recorded yet.',
                            style: TextStyle(color: kMuted)),
                      for (final e in timeline) _TimelineRow(e),
                    ]),
              ),
              if (mayAddFollowUpNote(role)) ...[
                const SectionTitle('Add a note'),
                Panel(
                  child: Column(children: [
                    TextField(
                      controller: _note,
                      minLines: 2,
                      maxLines: 4,
                      enabled: _busy == null,
                      decoration: const InputDecoration(
                          hintText: 'A note to the rep, at any stage',
                          border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton(
                          onPressed:
                              _busy == null ? () => _addNote(order) : null,
                          child: Text(_busy == 'note' ? 'Saving…' : 'Add note')),
                    ),
                  ]),
                ),
              ],
            ]),
          );
        },
      ),
    );
  }

  Widget _conditionCard(
      Map<String, dynamic> c, Map<String, dynamic> order, DateTime today) {
    final status = textOf(c['status']);
    final late = conditionOverdue(
        status: status, dueDateIso: textOf(c['due_date']), today: today);
    final closed = status == kCondClosed;
    final canClose = canMoveCondition(
        status: status, action: CondAction.close, actor: 'gm');
    final canReopen = canMoveCondition(
        status: status, action: CondAction.reopen, actor: 'gm');
    final id = '${c['name']}';
    final due = textOf(c['due_date']);
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(
              child: Text('Condition',
                  style: TextStyle(fontWeight: FontWeight.w600))),
          StatusPill(late ? 'Overdue' : status,
              tone: late ? Tone.bad : Tone.good),
        ]),
        const SizedBox(height: 6),
        Text(textOf(c['condition'])),
        const SizedBox(height: 4),
        Text(
            '${textOf(c['sales_person'])}'
            '${due.isNotEmpty ? ' · due ${shortDate(due)}' : ' · no due date'}'
            '${textOf(c['set_by']).isNotEmpty ? ' · set by ${textOf(c['set_by'])}' : ''}',
            style: const TextStyle(fontSize: 12, color: kMuted)),
        if (status == kCondAwaiting) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
                color: const Color(0xFFEFF6FF),
                borderRadius: BorderRadius.circular(10)),
            child: Text('Rep has answered: “${textOf(c['response'])}”'),
          ),
        ],
        if (closed) ...[
          const SizedBox(height: 8),
          Text(
              'Closed'
              '${textOf(c['closed_by']).isNotEmpty ? ' by ${textOf(c['closed_by'])}' : ''}'
              '${textOf(c['closed_on']).isNotEmpty ? ' on ${shortDate(c['closed_on'])}' : ''}'
              '${textOf(c['close_note']).isNotEmpty ? ' — ${textOf(c['close_note'])}' : ''}.',
              style: const TextStyle(fontSize: 12, color: kMuted)),
        ],
        if (canClose || canReopen) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _noteFor(id),
            minLines: 1,
            maxLines: 3,
            enabled: _busy == null,
            decoration: InputDecoration(
                hintText: closed
                    ? 'Reason for reopening (optional)'
                    : 'Note to the rep (optional)',
                border: const OutlineInputBorder(),
                isDense: true),
          ),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            if (canClose)
              FilledButton(
                  onPressed:
                      _busy == null ? () => _decide(c, true, order) : null,
                  child: Text(
                      _busy == '$id:true' ? 'Saving…' : 'Close as met')),
            if (canReopen)
              OutlinedButton(
                  onPressed:
                      _busy == null ? () => _decide(c, false, order) : null,
                  child: Text(_busy == '$id:false'
                      ? 'Saving…'
                      : closed
                          ? 'Reopen'
                          : 'Send back to rep')),
          ]),
        ],
      ]),
    );
  }
}

class _TimelineRow extends StatelessWidget {
  final TimelineEntry e;
  const _TimelineRow(this.e);

  @override
  Widget build(BuildContext context) {
    final icon = switch (e.kind) {
      'commitment' => Icons.handshake_outlined,
      'answer' => Icons.reply,
      'approved' => Icons.gavel,
      'condition' => Icons.rule,
      'closed' => Icons.check_circle_outline,
      _ => Icons.chat_bubble_outline,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: e.kind == 'answer' ? kBrand : kMuted),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                '${e.who}${(e.role ?? '').isNotEmpty ? ' · ${e.role}' : ''}'
                '${e.at.isNotEmpty ? ' · ${shortDate(e.at)}' : ''}',
                style: const TextStyle(fontSize: 11.5, color: kMuted)),
            Text(e.text),
          ]),
        ),
      ]),
    );
  }
}
