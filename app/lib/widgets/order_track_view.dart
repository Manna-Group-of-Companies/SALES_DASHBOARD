// An order's stage track on the GM's and sales managers' phones (2 Dec 2026):
// which SAP holds it, the five stages, and who the next step waits on. The
// twin of the dashboard's OrderTrack.tsx; every word comes from
// core/order_track.dart, held to shared/fixtures/order_track.json.
//
// Two sizes: [OrderTrackLine] under an order card, [OrderTrackPanel] on an
// order's own screen. Read-only.

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/order_track.dart';
import 'package:manna_field_sales/core/pick_list.dart';
import 'package:manna_field_sales/core/utils.dart' show today;

/// The track for one Sales Order row, or null when it must not be drawn: a
/// lead order (no SAP fields), or a row read without the track's fields
/// (`_track_unreadable`, see Api._withTrackFields). [lists] null means the
/// pick lists are not known. Today is the server's day, as the dashboard
/// uses (serverClock).
OrderTrack? trackForRow(Map<String, dynamic> r, List<PickList>? lists,
    {String? pickListsSince}) {
  if (r['is_lead'] == true || r['_track_unreadable'] == true) return null;
  return orderTrack(r,
      pickLists: lists?.map(TrackPick.fromPickList).toList(),
      today: today(),
      pickListsSince: pickListsSince);
}

/// [trackForRow] for every row of a list, from one read of the pick lists,
/// stored on the row as `_track` for the card to draw.
void attachTracks(List<Map<String, dynamic>> rows, List<PickList>? lists,
    {String? pickListsSince}) {
  final ids = [
    for (final r in rows)
      if (r['is_lead'] != true) '${r['name']}'
  ];
  final byOrder = pickListsByOrder<PickList>(lists, ids, (l) => l.salesOrder);
  for (final r in rows) {
    final t = trackForRow(r, byOrder['${r['name']}'],
        pickListsSince: pickListsSince);
    if (t != null) r['_track'] = t;
  }
}

const _muted = Color(0xFF6B7280);
const _good = Color(0xFF1B7F3B);
const _bad = Color(0xFFB3261E);
const _brand = Color(0xFFF46A21);

String _icon(StageState s) => switch (s) {
      StageState.done => '✓',
      StageState.current => '●',
      StageState.waiting => '○',
      StageState.na => '–',
      StageState.unknown => '?',
    };

Color _colour(StageState s) => switch (s) {
      StageState.done => _good,
      StageState.current => _brand,
      StageState.unknown => _bad,
      _ => _muted,
    };

/// The order is in SAP but was never approved. Red, because it must not
/// happen.
class _EarlyWarning extends StatelessWidget {
  final OrderTrack track;
  const _EarlyWarning(this.track);

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
            color: _bad.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8)),
        child: Text(
            '⚠ In SAP before approval (${track.sapLine}). The order sync sent '
            'it early. If it is rejected, cancel it in SAP by hand — rejecting '
            'here does not touch SAP.',
            style: const TextStyle(fontSize: 12, color: _bad)),
      );
}

class _NextStep extends StatelessWidget {
  final OrderTrack track;
  final String? rep;
  const _NextStep(this.track, this.rep);

  @override
  Widget build(BuildContext context) {
    final who = responsibleText(track.actionWho, rep);
    return Text.rich(
      TextSpan(style: const TextStyle(fontSize: 12), children: [
        const TextSpan(
            text: 'Next: ',
            style: TextStyle(fontWeight: FontWeight.w600, color: _muted)),
        TextSpan(text: track.actionText),
        if (who.isNotEmpty) ...[
          const TextSpan(text: ' · '),
          TextSpan(
              text: who, style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      ]),
    );
  }
}

/// Under an order card: which SAP, the five stages, the next step.
class OrderTrackLine extends StatelessWidget {
  final OrderTrack track;
  final String? rep;
  const OrderTrackLine({super.key, required this.track, this.rep});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text.rich(
        TextSpan(style: const TextStyle(fontSize: 12), children: [
          const TextSpan(
              text: 'SAP: ',
              style: TextStyle(fontWeight: FontWeight.w600, color: _muted)),
          TextSpan(
              text: track.sapLine,
              style: TextStyle(
                  color: track.inSap ? _good : _muted,
                  fontWeight: track.inSap ? FontWeight.w600 : null)),
          TextSpan(
              text: ' · Pick list: ${track.pickList}',
              style: const TextStyle(color: _muted)),
        ]),
      ),
      const SizedBox(height: 6),
      Wrap(spacing: 4, runSpacing: 4, children: [
        for (final s in track.stages)
          Tooltip(
            message: '${s.label}: ${kStateLabel[s.state]}'
                '${s.note.isNotEmpty ? ' — ${s.note}' : ''}',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: _colour(s.state).withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10)),
              child: Text('${_icon(s.state)} ${kStageShort[s.key]}',
                  semanticsLabel:
                      '${kStageShort[s.key]}: ${kStateLabel[s.state]}',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _colour(s.state))),
            ),
          ),
      ]),
      if (track.sentBeforeApproval) _EarlyWarning(track),
      const SizedBox(height: 4),
      _NextStep(track, rep),
    ]);
  }
}

/// On an order's own screen: every stage with what its field says.
class OrderTrackPanel extends StatelessWidget {
  final OrderTrack track;
  final String? rep;

  /// `transaction_date`, shown as the order date.
  final String? placedOn;
  const OrderTrackPanel(
      {super.key, required this.track, this.rep, this.placedOn});

  Widget _fact(String k, String v, {Color? colour}) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 112,
              child: Text(k,
                  style: const TextStyle(fontSize: 12, color: _muted))),
          Expanded(
              child: Text(v,
                  style: TextStyle(
                      fontSize: 13,
                      color: colour,
                      fontWeight: colour != null ? FontWeight.w600 : null))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final who = responsibleText(track.actionWho, rep);
    final date = (placedOn ?? '').trim();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Order status',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          _fact('Order date',
              date.isEmpty || date == 'null' ? 'Not known' : date),
          _fact('SAP sales order', track.sapLine,
              colour: track.inSap ? _good : null),
          _fact('Pick list', track.pickList),
          _fact('Pending action',
              who.isEmpty ? track.actionText : '${track.actionText} · $who'),
          if (track.sentBeforeApproval) _EarlyWarning(track),
          const Divider(height: 20),
          for (final s in track.stages)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                        width: 18,
                        child: Text(_icon(s.state),
                            style: TextStyle(
                                color: _colour(s.state),
                                fontWeight: FontWeight.w700))),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Expanded(
                                  child: Text(s.label,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600))),
                              Text(kStateLabel[s.state]!,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: _colour(s.state),
                                      fontWeight: FontWeight.w600)),
                            ]),
                            if (s.note.isNotEmpty)
                              Text(s.note,
                                  style: const TextStyle(
                                      fontSize: 12, color: _muted)),
                          ]),
                    ),
                  ]),
            ),
        ]),
      ),
    );
  }
}
