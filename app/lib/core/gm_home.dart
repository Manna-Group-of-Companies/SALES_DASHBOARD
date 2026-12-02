// What the GM's home offers: the dashboard's OVERVIEW sidebar, on the phone
// (2 Dec 2026). The GM asked to see on the phone every section they have on
// the dashboard: Escalated to You, Follow-up, Item Requests, Credit Periods,
// Payment Commitments, Team Targets, Product Sales — in that order.
//
// A GM who also manages a team reaches Item Request Approvals and Payment
// Commitments behind the Manager bar (manager_dashboard_screen.dart), which
// shows those two to every manager; a second tile would be clutter. Credit
// Period Requests and Team Targets are gated there by the manager's own
// team, which a GM never passes (manager_scope.dart), so the GM always gets
// them here. Until the 2 Dec 2026 review such a GM had no way to them at all.

enum GmEntry {
  escalated('GM Approvals'),
  followUp('Follow-up'),
  itemRequests('Item Request Approvals'),
  creditPeriods('Credit Period Requests'),
  paymentCommitments('Payment Commitments'),
  teamTargets('Team Targets'),
  productSales('Product Sales');

  final String label;
  const GmEntry(this.label);
}

/// The GM's tiles on the home screen, in the dashboard's sidebar order.
List<GmEntry> gmHomeEntries({required bool isGM, required bool isManager}) {
  if (!isGM) return const [];
  return [
    GmEntry.escalated,
    GmEntry.followUp,
    if (!isManager) GmEntry.itemRequests,
    GmEntry.creditPeriods,
    if (!isManager) GmEntry.paymentCommitments,
    GmEntry.teamTargets,
    GmEntry.productSales,
  ];
}
