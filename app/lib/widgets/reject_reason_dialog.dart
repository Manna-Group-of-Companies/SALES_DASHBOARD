// Rejecting an order, with an optional reason.
//
// The dashboard's GM review has asked for one since it was built, and posts
// it to the order's commitment thread as "Rejected: ..." before rejecting, so
// the rep and the sales manager read why rather than guess. The phone only
// asked "Reject this order?" until 3 Dec 2026, and the GM's queue rejected on
// one tap with no question at all. One dialog for both places.

import 'package:flutter/material.dart';

/// The GM's or manager's answer. Null from [askRejectReason] means they
/// backed out; an empty [reason] means rejecting without one.
class RejectDecision {
  final String reason;
  const RejectDecision(this.reason);
}

Future<RejectDecision?> askRejectReason(
  BuildContext context, {
  required String title,
  required String body,
  String action = 'Reject',
}) {
  final ctrl = TextEditingController();
  return showDialog<RejectDecision>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(body, style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 12),
        TextField(
          controller: ctrl,
          maxLines: 3,
          minLines: 2,
          decoration: const InputDecoration(
            labelText: 'Reason (optional)',
            border: OutlineInputBorder(),
          ),
        ),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFB3261E)),
          onPressed: () =>
              Navigator.pop(ctx, RejectDecision(ctrl.text.trim())),
          child: Text(action),
        ),
      ],
    ),
  );
}
