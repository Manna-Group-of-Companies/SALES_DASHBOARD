// The GM's follow-up: what happens to an order after the GM has approved it.
//
// On the dashboard since 25 Sep 2026; on the GM's phone from 2 Dec 2026. An
// approved order leaves the GM's queue, and the promise it was approved on
// still has to be kept. The follow-up holds every order the GM approved —
// waiting for the sales manager's push, in SAP, invoiced — with its condition
// and the conversation about it.
//
// The TypeScript twin is `client/src/domain/followUp.ts`. Both are held to
// `shared/fixtures/follow_up.json`, so an order sits in the same pile and
// tells the same story on the phone and on the dashboard. Who may add a note
// is `mayAddFollowUpNote` (credit_commitment.dart); who may close or send back
// a condition is `canMoveCondition` (credit_condition.dart).

import 'package:manna_field_sales/core/credit_commitment.dart';
import 'package:manna_field_sales/core/credit_condition.dart';
import 'package:manna_field_sales/core/sap_order_state.dart';

/// The piles, in the order they are shown: what needs the GM first.
const List<String> kFollowUpBuckets = [
  'answered',
  'overdue',
  'awaiting_push',
  'open',
  'done',
];

const Map<String, String> kFollowUpLabel = {
  'answered': 'Rep has answered',
  'overdue': 'Overdue',
  'awaiting_push': 'Waiting for the push',
  'open': 'Condition open',
  'done': 'Closed',
};

String _s(dynamic v) {
  final t = '${v ?? ''}'.trim();
  return t == 'null' ? '' : t;
}

/// Which pile an order sits in.
///
/// An answer outranks everything: the rep has done something and is waiting
/// on the GM. Overdue comes next, because it needs chasing. Waiting for the
/// push outranks a merely open condition — until it is in SAP the order has
/// not happened — and an order with nothing live on it is done.
///
/// [conditions] are `Manna Credit Condition` rows: `status`, `due_date`.
String followUpBucket({
  required dynamic poStatus,
  required List<Map<String, dynamic>> conditions,
  required DateTime today,
}) {
  final live = conditions.where((c) => _s(c['status']) != kCondClosed).toList();
  if (live.any((c) => _s(c['status']) == kCondAwaiting)) return 'answered';
  if (live.any((c) => conditionOverdue(
      status: _s(c['status']),
      dueDateIso: _s(c['due_date']),
      today: today))) {
    return 'overdue';
  }
  if (_s(poStatus) == kPoFinalApproval) return 'awaiting_push';
  if (live.isNotEmpty) return 'open';
  return 'done';
}

/// One line of an order's history.
class TimelineEntry {
  /// Frappe's `YYYY-MM-DD HH:MM:SS`, which sorts as text. Empty sorts first.
  final String at;

  /// commitment, comment, answer, approved, condition, closed.
  final String kind;
  final String who;

  /// 'Sales Rep', 'Sales Manager', 'General Manager'.
  final String? role;
  final String text;

  const TimelineEntry(
      {required this.at,
      required this.kind,
      required this.who,
      this.role,
      required this.text});
}

/// The order's history, oldest first.
///
/// Built from the commitment on the order, the comments (`Manna Credit
/// Comment` rows), the GM's approval stamp and each condition. A rep's answer
/// arrives as a comment from 25 Sep 2026; an answer given before that exists
/// only on the condition, so it is read from there when no comment carries
/// it — never both.
List<TimelineEntry> followUpTimeline({
  required String rep,
  String? placedAt,
  String? commitment,
  String? commitmentDue,
  String? gmApprovedBy,
  String? gmApprovedOn,
  required List<Map<String, dynamic>> comments,
  required List<Map<String, dynamic>> conditions,
}) {
  final out = <TimelineEntry>[];
  final who = rep.isEmpty ? 'The rep' : rep;

  final promise = _s(commitment);
  if (promise.isNotEmpty) {
    final due = _s(commitmentDue);
    out.add(TimelineEntry(
      at: _s(placedAt),
      kind: 'commitment',
      who: who,
      role: 'Sales Rep',
      text: due.isNotEmpty ? '$promise (to be met by $due)' : promise,
    ));
  }

  final answersInThread = <String>{};
  for (final c in comments) {
    final isAnswer = _s(c['author_role']) == 'Sales Rep';
    final text = '${c['comment'] ?? ''}';
    if (isAnswer) answersInThread.add(text.trim());
    out.add(TimelineEntry(
      at: _s(c['posted_on']),
      kind: isAnswer ? 'answer' : 'comment',
      who: _s(c['author']),
      role: _s(c['author_role']),
      text: text,
    ));
  }

  final approvedOn = _s(gmApprovedOn);
  if (approvedOn.isNotEmpty) {
    final by = _s(gmApprovedBy);
    out.add(TimelineEntry(
      at: approvedOn,
      kind: 'approved',
      who: by.isEmpty ? 'The GM' : by,
      role: 'General Manager',
      // No word on where it went: before 7 Dec 2026 back to the sales
      // manager, since then to SAP - the order's own track says which.
      text: 'Approved the credit.',
    ));
  }

  for (final k in conditions) {
    final setBy = _s(k['set_by']);
    final due = _s(k['due_date']);
    final cond = '${k['condition'] ?? ''}';
    out.add(TimelineEntry(
      at: _s(k['set_on']),
      kind: 'condition',
      who: setBy.isEmpty ? 'The GM' : setBy,
      role: 'General Manager',
      text: due.isNotEmpty ? 'Condition: $cond — due $due' : 'Condition: $cond',
    ));
    final answer = _s(k['response']);
    if (answer.isNotEmpty && !answersInThread.contains(answer)) {
      out.add(TimelineEntry(
        at: _s(k['responded_on']),
        kind: 'answer',
        who: who,
        role: 'Sales Rep',
        text: answer,
      ));
    }
    if (_s(k['status']) == kCondClosed) {
      final by = _s(k['closed_by']);
      final note = _s(k['close_note']);
      out.add(TimelineEntry(
        at: _s(k['closed_on']),
        kind: 'closed',
        who: by.isEmpty ? 'The GM' : by,
        role: 'General Manager',
        text: note.isNotEmpty
            ? 'Closed the condition: $note'
            : 'Closed the condition.',
      ));
    }
  }

  // Stable, so entries stamped in the same second keep the order they were
  // built in — the condition straight after the approval that made it.
  final indexed = [for (var i = 0; i < out.length; i++) (i, out[i])];
  indexed.sort((a, b) {
    final c = a.$2.at.compareTo(b.$2.at);
    return c != 0 ? c : a.$1 - b.$1;
  });
  return [for (final e in indexed) e.$2];
}

/// Where an approved order has got to, in the GM's words, as the dashboard's
/// `ProgressPill` says it: still with the sales manager, in SAP, or invoiced.
/// [tone] is danger, warn, ok, info or neutral.
({String text, String tone}) followUpProgress(Map<String, dynamic> order) {
  final sap = SapOrderState.fromOrder(order);
  if (cancelledInSap(sap)) return (text: 'CANCELLED IN SAP', tone: 'danger');
  final po = _s(order['custom_po_status']);
  if (po == 'Rejected') return (text: 'REJECTED', tone: 'danger');
  if (po == kPoFinalApproval) return (text: 'AWAITING SAP PUSH', tone: 'warn');
  if (_s(order['custom_sap_invoice']).isNotEmpty) {
    return (text: 'INVOICED', tone: 'ok');
  }
  if (_s(order['custom_sap_sales_order']).isNotEmpty) {
    return (text: 'IN SAP', tone: 'info');
  }
  return (text: 'APPROVED', tone: 'neutral');
}
