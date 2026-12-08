// What the GM approves an over-limit order on.
//
// One dialog for both places the GM approves on the phone — the GM queue and
// the order review — so the rule cannot differ between them. Until
// 24 September 2026 only the queue could approve: the review offered the GM
// "Send to GM" on an order already escalated to them.
//
// With the rep's commitment on the order the condition is required and starts
// as the rep's own words (credit_commitment.json). Without one it is optional,
// as it always was. Cancelling is its own answer: the old dialog read a tap
// outside it as "approve, no condition".

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/credit_commitment.dart';
import 'package:manna_field_sales/core/payment_commitment.dart';
import 'package:manna_field_sales/core/utils.dart';
import 'package:manna_field_sales/core/week.dart';

/// The GM's answer. Null from [askGmCondition] means they backed out.
class GmApproval {
  /// Empty when approving with no condition, which only an order without a
  /// commitment allows.
  final String condition;
  final String dueIso;
  const GmApproval(this.condition, this.dueIso);
}

/// The dates the condition may fall due on, counted from [now]: today to a
/// year out, or to [kPcMaxDays] out when the approval is a payment
/// commitment (payment_commitment.json), which the save refuses beyond that.
/// Pass the server's now: the save judges the date on its clock.
({DateTime first, DateTime last}) gmConditionDueRange(DateTime now,
    {bool paymentCommitment = false}) {
  final first = DateTime(now.year, now.month, now.day);
  return (
    first: first,
    last: DateTime(
        now.year, now.month, now.day + (paymentCommitment ? kPcMaxDays : 365)),
  );
}

DateTime _within(DateTime d, ({DateTime first, DateTime last}) r) =>
    d.isBefore(r.first) ? r.first : (d.isAfter(r.last) ? r.last : d);

/// [push]: the GM approves and sends the order to SAP in one step (17 Nov
/// 2026), so the dialog must not promise a hand-back to the sales manager.
/// Since 7 Dec 2026 that is the GM's only approval, and the default.
///
/// [paymentCommitment]: approving gives a payment commitment, so its terms
/// are required and its date stops [kPcMaxDays] days from today. Without it
/// the dialog offered a year and an empty condition, and the caller refused
/// both after it closed.
Future<GmApproval?> askGmCondition(
  BuildContext context, {
  required String party,
  required String rep,
  required dynamic commitment,
  required dynamic commitmentDue,
  bool push = true,
  bool paymentCommitment = false,
}) {
  final needed = conditionRequiredOnApproval(commitment);
  final ctrl =
      TextEditingController(text: needed ? '$commitment'.trim() : '');
  final now = serverNow();
  var due = _within(DateTime.parse(defaultConditionDue(commitmentDue, now)),
      gmConditionDueRange(now, paymentCommitment: paymentCommitment));
  // Where the order goes next. A GM pushing was told it went back to the
  // sales manager, and waited for a hand-back that never came.
  final next = push
      ? 'sends the order to SAP'
      : 'sends the order back to the sales manager to push to SAP';
  String? problem;

  return showDialog<GmApproval>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text(needed
            ? 'Approve on the rep’s commitment'
            : 'Approve with a condition?'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
                needed
                    ? '$rep committed to this for $party. Approving makes it '
                        'their condition until you close it, and $next. You '
                        'may change the words, not drop them.'
                    : 'This order needs your credit approval for $party and '
                        'came without a commitment. Anything typed here becomes a '
                        'condition owned by $rep until you close it. Approving '
                        '$next.',
                style: const TextStyle(fontSize: 12, color: Colors.black54)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: !needed,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: 'Condition',
                hintText:
                    'e.g. clear the 60-day outstanding before the next order',
                border: const OutlineInputBorder(),
                errorText: problem,
                errorMaxLines: 3,
              ),
              onChanged: (_) {
                if (problem != null) setLocal(() => problem = null);
              },
            ),
            const SizedBox(height: 12),
            Row(children: [
              const Text('Due by', style: TextStyle(fontSize: 13)),
              const Spacer(),
              TextButton(
                onPressed: () async {
                  final now = DateTime.now();
                  final picked = await showDatePicker(
                    context: ctx,
                    initialDate: due.isBefore(now) ? now : due,
                    firstDate: now,
                    lastDate: now.add(const Duration(days: 365)),
                  );
                  if (picked != null) setLocal(() => due = picked);
                },
                child: Text(isoDate(due)),
              ),
            ]),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          // Approving without one is a normal outcome — but only where there
          // was no commitment to begin with.
          if (!needed)
            TextButton(
                onPressed: () =>
                    Navigator.pop(ctx, GmApproval('', isoDate(due))),
                child: const Text('Approve, no condition')),
          FilledButton(
            onPressed: () {
              final text = ctrl.text.trim();
              final p = needed
                  ? approvalConditionProblem(commitment, text)
                  : (text.isEmpty ? 'Type the condition, or approve with none.' : null);
              if (p != null) {
                setLocal(() => problem = p);
                return;
              }
              Navigator.pop(ctx, GmApproval(text, isoDate(due)));
            },
            child: Text(push ? 'Approve & Push to SAP' : 'Approve'),
          ),
        ],
      ),
    ),
  );
}
