// The sales manager's team, behind the Manager bar on their home screen.
//
// A sales manager works the field as well, so the home screen stays theirs and
// the team is one tap away. A tabbed workspace that opened on sign-in instead
// was tried on 11 Oct 2026 and taken back out the same day for that reason.
//
// Order approval comes first because it is the priority; location checks sit
// near the end. Targets (none set yet) and Outstanding Limits (SAP supplies
// them now) were removed on 11 Oct 2026. Targets came back on 3 Nov 2026,
// measured against SAP invoices rather than approved orders.

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/credit_commitment.dart' show orderRoleOf;
import 'package:manna_field_sales/core/item_request.dart'
    show itemRequestsWaitingOn;
import 'package:manna_field_sales/core/manager_scope.dart';
import 'package:manna_field_sales/core/sap_order_state.dart' show OrderBucket;
import 'package:manna_field_sales/core/sap_sent.dart' show sapNumbersOf;
import 'package:manna_field_sales/core/server_clock.dart' show ServerClock;
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/screens/attendance/regularization_approvals_screen.dart';
import 'package:manna_field_sales/screens/leave/leave_approvals_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_approvals_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_customers_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_orders_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_targets_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_ui.dart'
    show Tone, toneColor, kMuted, moneyShort, numOf, textOf, daysSince;
import 'package:manna_field_sales/core/pick_list.dart' show kPickListsReleased;
import 'package:manna_field_sales/screens/orders/pick_list_screen.dart';
import 'package:manna_field_sales/screens/requests/payment_commitments_screen.dart';
import 'package:manna_field_sales/screens/requests/credit_period_screen.dart';
import 'package:manna_field_sales/screens/requests/item_request_screen.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/widgets/on_screen.dart';

class ManagerDashboardScreen extends StatefulWidget {
  const ManagerDashboardScreen({super.key});
  @override
  State<ManagerDashboardScreen> createState() => _ManagerDashboardScreenState();
}

class _ManagerDashboardScreenState extends State<ManagerDashboardScreen> {
  /// Orders waiting on a decision, whatever week they were raised in — Team
  /// Orders shows one week at a time, and an old one would otherwise hide.
  /// The count, the value awaiting and the oldest's alert all read it.
  late Future<List<Map<String, dynamic>>> _waiting;
  late Future<int> _orders;
  late Future<int> _live;
  late Future<int> _locations;
  late Future<int> _itemRequests;
  late Future<int> _creditPeriods;
  late Future<int> _creditExtensions;

  /// Re-reads the Item Requests count each minute while this screen is seen,
  /// as the dashboard re-reads its menu's count, so a request raised while
  /// the screen sits open is counted without a pull-down.
  Timer? _itemRequestsTick;

  /// What this manager may open — the same rule as the dashboard's sidebar
  /// (shared/fixtures/manager_scope.json).
  bool _can(ManagerScreen s) => canOpenAs(
      isGM: Session.I.isGM, managedTeam: Session.I.managedTeam, screen: s);

  @override
  void initState() {
    super.initState();
    _refresh();
    _itemRequestsTick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && onScreen(context)) {
        setState(() => _itemRequests = _countItemRequests());
      }
    });
  }

  @override
  void dispose() {
    _itemRequestsTick?.cancel();
    super.dispose();
  }

  void _refresh() => setState(() {
        _waiting = Api.getTeamWaitingOrders();
        _orders = _waiting.then((l) => l.length);
        // Every week of the team's orders is the heaviest read here, and only
        // its tile needs it.
        _live = _can(ManagerScreen.orders) ? _countLive() : Future.value(0);
        _locations = _countLocations();
        _itemRequests = _countItemRequests();
        _creditPeriods = _countCreditPeriods();
        _creditExtensions = _countCreditExtensions();
      });

  /// Temporary credit extensions waiting on this manager (16 Nov 2026).
  /// The team's commitments still waiting on the customer's payment.
  Future<int> _countCreditExtensions() async => (await Api.getPaymentCommitments())
      .where((r) => r['status'] == 'Running' || r['status'] == 'Unchecked')
      .length;

  /// Credit-period requests waiting on this manager: to decide, escalate or push.
  Future<int> _countCreditPeriods() async =>
      (await Api.getCreditPeriodRequests()).where((r) => r.waitingOnMe).length;

  /// Item requests waiting on this manager's approval, counted as the
  /// dashboard's menu counts them beside Item Requests.
  Future<int> _countItemRequests() async => itemRequestsWaitingOn(
      orderRoleOf(isGM: Session.I.isGM, isManager: Session.I.isManager),
      await Api.getItemRequests());

  /// The team's Sales Orders approved and not yet invoiced in full in SAP —
  /// still being made or delivered — as the dashboard's Live orders counts
  /// them. From every week: an order approved a month ago can still be live.
  Future<int> _countLive() async =>
      (await Api.getTeamOrders(from: '2000-01-01', to: '9999-12-31'))
          .where((r) =>
              r['is_lead'] != true &&
              bucketOf(r) == OrderBucket.approved &&
              textOf(r['custom_sap_invoice']).isEmpty)
          .length;

  Future<int> _countLocations() async =>
      (await countApprovals(const [ApprovalQueue.locations]))[
          ApprovalQueue.locations] ??
      0;

  void _open(Widget screen) => Navigator.push(
          context, MaterialPageRoute(builder: (_) => screen))
      .then((_) => _refresh());

  /// [unknown] is what the card says when its count cannot be read, in place
  /// of [idle]: "No item requests waiting" over a failed read was a confident
  /// zero that hid waiting work (3 Dec 2026).
  Widget _waitingSubtitle(Future<int> count, String idle,
          String Function(int n) waiting, {String? unknown}) =>
      FutureBuilder<int>(
        future: count,
        builder: (_, snap) {
          final n = snap.data;
          final busy = (n ?? 0) > 0;
          return Text(
              snap.hasError
                  ? unknown ?? idle
                  : n == null
                      ? 'Loading…'
                      : busy
                          ? waiting(n)
                          : idle,
              style: TextStyle(
                  color: busy ? Colors.orange.shade800 : null,
                  fontWeight: busy ? FontWeight.w600 : FontWeight.normal));
        },
      );

  Widget _card(IconData icon, String title, Widget subtitle, Widget screen) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Card(
          child: ListTile(
            leading: Icon(icon, color: const Color(0xFFF46A21)),
            title: Text(title,
                style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: subtitle,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(screen),
          ),
        ),
      );

  /// The dashboard's alert (SalesDashboardPage): the longest-waiting order,
  /// once it has waited three days. Oldest by the day it was raised, as the
  /// queue is worked; a row with no date cannot hide an old one.
  Widget _oldestAlert() => FutureBuilder<List<Map<String, dynamic>>>(
        future: _waiting,
        builder: (context, snap) {
          final dated = [
            for (final r in snap.data ?? const <Map<String, dynamic>>[])
              if (textOf(r['transaction_date']).isNotEmpty) r
          ];
          if (dated.isEmpty) return const SizedBox.shrink();
          final oldest = dated.reduce((a, b) => textOf(b['transaction_date'])
                      .compareTo(textOf(a['transaction_date'])) <
                  0
              ? b
              : a);
          final days =
              daysSince(oldest['transaction_date'], ServerClock.I.now());
          if (days < 3) return const SizedBox.shrink();
          final sap = sapNumbersOf(oldest);
          final red = toneColor(Tone.bad);
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              color: red.withValues(alpha: 0.08),
              child: ListTile(
                leading: Icon(Icons.hourglass_bottom, color: red),
                title: Text(
                    '${sap.isEmpty ? textOf(oldest['name']) : sap} has been '
                    'waiting $days days',
                    style: TextStyle(fontWeight: FontWeight.bold, color: red)),
                subtitle: Text(
                    'Raised by ${textOf(oldest['custom_sales_person'])} for '
                    '${textOf(oldest['customer'])}.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await openOrderReview(context, oldest);
                  if (mounted) _refresh();
                },
              ),
            ),
          );
        },
      );

  /// What the waiting orders are worth, and how many approved ones are
  /// still being made or delivered — the dashboard's other two tiles; its
  /// count is already on Team Orders. Two to a row, each opening Team Orders.
  Widget _tiles() => LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - 12) / 2;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Wrap(spacing: 12, runSpacing: 12, children: [
            SizedBox(
              width: w,
              child: _tile<List<Map<String, dynamic>>>(
                  'Value awaiting',
                  _waiting,
                  (l) => moneyShort(l.fold<double>(
                      0, (s, r) => s + numOf(r['grand_total']))),
                  (l) => l.isEmpty
                      ? 'Nothing waiting'
                      : '${l.length} order${l.length == 1 ? '' : 's'}'),
            ),
            SizedBox(
              width: w,
              child: _tile<int>('Live orders', _live, (n) => '$n',
                  (_) => 'Approved, not invoiced'),
            ),
          ]),
        );
      });

  /// One figure, filled in when its read lands; a dash if it fails.
  Widget _tile<T>(String label, Future<T> future, String Function(T v) value,
          String Function(T v) foot) =>
      Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _open(const _TeamOrdersScreen()),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: FutureBuilder<T>(
              future: future,
              builder: (_, snap) {
                final v = snap.data;
                return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              const TextStyle(fontSize: 12, color: kMuted)),
                      const SizedBox(height: 4),
                      Text(
                          snap.hasError
                              ? '—'
                              : v == null
                                  ? '…'
                                  : value(v),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 20, fontWeight: FontWeight.bold)),
                      Text(v == null ? '' : foot(v),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              const TextStyle(fontSize: 12, color: kMuted)),
                    ]);
              },
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final parties = _can(ManagerScreen.customers) || _can(ManagerScreen.leads);
    return Scaffold(
      appBar: AppBar(title: Text('Manager · ${Session.I.managedTeam} Team')),
      body: RefreshIndicator(
        onRefresh: () async => _refresh(),
        child: ListView(padding: const EdgeInsets.all(16), children: [
          if (_can(ManagerScreen.orders)) ...[
            _oldestAlert(),
            _tiles(),
          ],
          if (_can(ManagerScreen.orders))
            _card(
                Icons.receipt_long,
                'Team Orders',
                _waitingSubtitle(_orders, 'All orders decided',
                    (n) => '$n order${n == 1 ? '' : 's'} waiting on you'),
                const _TeamOrdersScreen()),
          // Pick lists come from orders, so they go with the order pipeline.
          if (kPickListsReleased && _can(ManagerScreen.orders))
            _card(
                Icons.playlist_add_check,
                'Pick Lists',
                const Text('View only'),
                const PickListsScreen()),
          // A new product goes to the team's manager before the accountant
          // makes it in SAP (12 Nov 2026). Not for the Tyre team (11 Dec
          // 2026).
          if (Session.I.approvesItemRequests)
            _card(
              Icons.add_box_outlined,
              'Item Request Approvals',
              _waitingSubtitle(_itemRequests, 'No item requests waiting',
                  (n) => '$n request${n == 1 ? '' : 's'} waiting on you',
                  unknown: 'Approve your team\'s item requests'),
              const ItemRequestApprovalsScreen()),
          // A customer's new payment term (16 Nov 2026): up to 30 days the
          // manager decides and pushes it to SAP; 31-40 go on to the GM.
          if (_can(ManagerScreen.credit))
            _card(
                Icons.event_repeat,
                'Credit Period Requests',
                _waitingSubtitle(_creditPeriods, 'No credit periods waiting',
                    (n) => '$n request${n == 1 ? '' : 's'} waiting on you'),
                const CreditPeriodRequestsScreen()),
          // The 10-day payment commitments given on the team's orders (17 Nov
          // 2026; they replaced the temporary credit extensions).
          _card(
              Icons.add_card,
              'Payment Commitments',
              _waitingSubtitle(_creditExtensions, 'No payment pending',
                  (n) => '$n payment${n == 1 ? '' : 's'} pending'),
              const PaymentCommitmentsScreen()),
          if (_can(ManagerScreen.regularizations))
            _card(
                Icons.event_available,
                'Attendance Regularizations',
                const Text('Approve your team\'s punch corrections'),
                const RegularizationApprovalsScreen(forHR: false)),
          if (_can(ManagerScreen.locations))
            _card(
                Icons.place,
                'Location Approvals',
                _waitingSubtitle(_locations, 'Nothing to verify',
                    (n) => '$n location${n == 1 ? '' : 's'} to verify'),
                const LocationApprovalsScreen()),
          _card(
              Icons.beach_access,
              'Leave Approvals',
              const Text('Approve your team\'s leave requests'),
              const LeaveApprovalsScreen(forHR: false)),
          if (_can(ManagerScreen.targets))
            _card(
                Icons.flag,
                'Team Targets',
                const Text('Targets and invoiced sales'),
                const ManagerTargetsScreen()),
          if (parties)
            _card(
                Icons.storefront,
                'Team Customers & Leads',
                const Text('Your team\'s parties'),
                _TeamPartiesScreen(
                    showCustomers: _can(ManagerScreen.customers),
                    showLeads: _can(ManagerScreen.leads))),
          const SizedBox(height: 8),
          const Text('Team', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ...Session.I.teamReps.map((r) => Card(
              child: ListTile(
                  leading: const Icon(Icons.person), title: Text(r)))),
        ]),
      ),
    );
  }
}

class _TeamOrdersScreen extends StatelessWidget {
  const _TeamOrdersScreen();
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Team Orders')),
        body: const TeamOrdersView(),
      );
}

class _TeamPartiesScreen extends StatelessWidget {
  final bool showCustomers;
  final bool showLeads;
  const _TeamPartiesScreen(
      {required this.showCustomers, required this.showLeads});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Team Customers & Leads')),
        body: TeamPartiesView(
            showCustomers: showCustomers, showLeads: showLeads),
      );
}
