// Item Request is not for the Tyre (Retreads) team (the user, 11 Dec 2026).

import 'package:flutter_test/flutter_test.dart';
import 'package:manna_field_sales/core/constants.dart';
import 'package:manna_field_sales/core/session.dart';

void main() {
  tearDown(() {
    Session.I.company = null;
    Session.I.managedTeamCompany = null;
  });

  test('a Tyre team rep is not offered Item Request', () {
    Session.I.company = kUnitRetreads;
    expect(Session.I.offersItemRequests, isFalse);
  });

  test('Treads and UAE reps are still offered Item Request', () {
    for (final unit in [kUnitTreads, kUnitUae]) {
      Session.I.company = unit;
      expect(Session.I.offersItemRequests, isTrue, reason: unit);
    }
  });

  test('the Tyre team manager has no Item Request approvals', () {
    Session.I.managedTeamCompany = kUnitRetreads;
    expect(Session.I.approvesItemRequests, isFalse);
  });

  test('the Treads team manager still approves item requests', () {
    Session.I.managedTeamCompany = kUnitTreads;
    expect(Session.I.approvesItemRequests, isTrue);
  });
}
