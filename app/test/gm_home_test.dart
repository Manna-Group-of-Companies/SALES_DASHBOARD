// The GM's home offers the dashboard's OVERVIEW sidebar (2 Dec 2026).

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/gm_home.dart';
import 'package:manna_field_sales/core/sales_target.dart';

void main() {
  test('a GM who is not a manager sees all seven sections, in the sidebar order',
      () {
    expect(gmHomeEntries(isGM: true, isManager: false), [
      GmEntry.escalated,
      GmEntry.followUp,
      GmEntry.itemRequests,
      GmEntry.creditPeriods,
      GmEntry.paymentCommitments,
      GmEntry.teamTargets,
      GmEntry.productSales,
    ]);
  });

  // The Manager bar shows Credit Period Requests and Team Targets only to a
  // manager of their own team, which a GM never is (manager_scope), so this
  // list once left such a GM no way to either (found in review, 2 Dec 2026).
  test(
      'a GM who also manages a team finds behind the Manager bar only what '
      'every manager has there; credit periods and targets stay on the home',
      () {
    expect(gmHomeEntries(isGM: true, isManager: true), [
      GmEntry.escalated,
      GmEntry.followUp,
      GmEntry.creditPeriods,
      GmEntry.teamTargets,
      GmEntry.productSales,
    ]);
  });

  test("the GM's Team Targets know each rep's team, and an unset team is none",
      () {
    expect(TargetRow.fromJson({'sales_person': 'A', 'team': 'Kerala'}).team,
        'Kerala');
    expect(TargetRow.fromJson({'sales_person': 'B', 'team': null}).team, '');
    expect(TargetRow.fromJson({'sales_person': 'C', 'team': 'null'}).team, '');
  });

  test('nobody but the GM gets the GM sections', () {
    expect(gmHomeEntries(isGM: false, isManager: true), isEmpty);
    expect(gmHomeEntries(isGM: false, isManager: false), isEmpty);
  });
}
