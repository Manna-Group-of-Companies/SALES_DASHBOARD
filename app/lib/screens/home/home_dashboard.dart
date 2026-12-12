import 'dart:async';

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/app_bus.dart';
import 'package:manna_field_sales/core/attendance_rules.dart';
import 'package:manna_field_sales/core/constants.dart';
import 'package:manna_field_sales/core/credit_commitment.dart' show orderRoleOf;
import 'package:manna_field_sales/core/gm_home.dart';
import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/item_request.dart'
    show itemRequestsWaitingOn;
import 'package:manna_field_sales/core/responsive.dart';
import 'package:manna_field_sales/core/sales_target.dart';
import 'package:manna_field_sales/core/server_clock.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/core/trip_rules.dart';
import 'package:manna_field_sales/core/utils.dart';
import 'package:manna_field_sales/screens/attendance/attendance_calendar_screen.dart';
import 'package:manna_field_sales/screens/attendance/regularization_approvals_screen.dart';
import 'package:manna_field_sales/screens/auth/login_screen.dart';
import 'package:manna_field_sales/screens/customers/customer_list_screen.dart';
import 'package:manna_field_sales/screens/customers/routes_screen.dart';
import 'package:manna_field_sales/screens/history/my_collections_screen.dart';
import 'package:manna_field_sales/screens/history/my_orders_screen.dart';
import 'package:manna_field_sales/screens/history/my_visits_screen.dart';
import 'package:manna_field_sales/screens/leads/leads_screen.dart';
import 'package:manna_field_sales/screens/leave/hr_add_leave_screen.dart';
import 'package:manna_field_sales/screens/leave/leave_approvals_screen.dart';
import 'package:manna_field_sales/screens/leave/leave_screen.dart';
import 'package:manna_field_sales/screens/manager/gm_approvals_screen.dart';
import 'package:manna_field_sales/screens/manager/gm_follow_up_screen.dart';
import 'package:manna_field_sales/screens/manager/gm_product_sales_screen.dart';
import 'package:manna_field_sales/screens/home/update_sheet.dart';
import 'package:manna_field_sales/screens/manager/manager_dashboard_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_targets_screen.dart';
import 'package:manna_field_sales/screens/map/day_map_screen.dart';
import 'package:manna_field_sales/screens/map/map_screen.dart';
import 'package:manna_field_sales/screens/orders/min_stock_screen.dart';
import 'package:manna_field_sales/core/credit.dart' show inr, overduePastTerms, paymentDueCustomers;
import 'package:manna_field_sales/core/pick_list.dart' show kPickListsReleased;
import 'package:manna_field_sales/screens/customers/payment_due_screen.dart';
import 'package:manna_field_sales/screens/orders/pick_list_page.dart';
import 'package:manna_field_sales/screens/requests/payment_commitments_screen.dart';
import 'package:manna_field_sales/screens/requests/credit_period_screen.dart';
import 'package:manna_field_sales/screens/requests/item_request_screen.dart';
import 'package:manna_field_sales/screens/production/production_dashboard_screen.dart';
import 'package:manna_field_sales/screens/retread/retread_orders_screen.dart';
import 'package:manna_field_sales/screens/retread/retread_proforma_list_screen.dart';
import 'package:manna_field_sales/screens/retread/retread_ready_tyres_screen.dart';
import 'package:manna_field_sales/screens/trips/expense_summary_screen.dart';
import 'package:manna_field_sales/screens/trips/hr_trip_expenses_screen.dart';
import 'package:manna_field_sales/screens/trips/trip_detail_screen.dart';
import 'package:manna_field_sales/screens/trips/trip_rates_screen.dart';
import 'package:manna_field_sales/screens/trips/trips_screen.dart';
import 'package:manna_field_sales/screens/orders/unsent_orders_screen.dart';
import 'package:manna_field_sales/screens/manager/manager_order_review_screen.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/services/push_service.dart';
import 'package:manna_field_sales/screens/conditions/my_conditions_screen.dart';
import 'package:manna_field_sales/services/update_service.dart';
import 'package:manna_field_sales/services/outbox.dart';
import 'package:manna_field_sales/services/pending_orders.dart';
import 'package:manna_field_sales/screens/home/unsent_items_screen.dart';
import 'package:manna_field_sales/services/pending_punches.dart';
import 'package:manna_field_sales/services/sync_engine.dart';
import 'package:manna_field_sales/screens/home/unsent_punches_screen.dart';
import 'package:manna_field_sales/services/location_service.dart';
import 'package:manna_field_sales/services/trip_tracker.dart';
import 'package:manna_field_sales/widgets/home_tile.dart';
import 'package:manna_field_sales/widgets/on_screen.dart';
import 'package:manna_field_sales/widgets/trip_recording_indicator.dart';
import 'package:manna_field_sales/widgets/sap_sent_news_card.dart';

class HomeDashboard extends StatefulWidget {
  const HomeDashboard({super.key});
  @override
  State<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<HomeDashboard>
    with WidgetsBindingObserver {
  late Future<List<int>> _counts;
  late Future<Map<String, dynamic>?> _activeTrip;

  /// This rep's trips still running from an earlier day (24 Nov 2026) — see
  /// `tripsLeftOpen` for the trips this went unnoticed on.
  late Future<List<RunningTrip>> _oldTrips;
  // Held in state, not created in build(). A future made inside build() is a
  // new request on every setState, and its card dropped back to a loading
  // placeholder each time, which is part of what made this screen flicker.
  late Future<TargetMonth> _target;

  /// Customers whose payment is due, for the home card (14 Nov 2026).
  late Future<List<Map<String, dynamic>>> _due;

  /// Today's attendance as shown: the server's row with any punch still on the
  /// phone laid over it (see PendingPunches.attendanceView). [_attServer] is
  /// the server's row alone — the last one read, kept when a read fails.
  Map<String, dynamic>? _att;
  Map<String, dynamic>? _attServer;

  /// Punches taken with no signal and not yet sent. Like [_unsent], the tile
  /// only appears when there are some.
  int _unsentPunches = 0;

  /// Field work kept with no signal (the outbox, 11 Nov 2026). Like the
  /// others, the tile only appears when there is some.
  int _unsentItems = 0;

  /// Tries the punch queue once a minute while anything is waiting. Resume
  /// and refresh try too, but a rep who walks back into coverage with the app
  /// open and the phone in their pocket triggers neither. The same tick
  /// re-reads the GM's Item Requests count, rather than a second timer.
  Timer? _punchTimer;
  static const Duration _punchRetry = Duration(minutes: 1);

  /// True only until today's attendance has been read once. A later refresh
  /// keeps the card and its button as they are and swaps the data in when it
  /// arrives. Hiding them on every refresh is what made Punch Out blink.
  bool _attLoading = true;
  bool _attLoaded = false;
  bool _attInFlight = false;
  bool _attBusy = false;

  /// Resumes, AppBus bumps and pull-to-refresh all ask for a refresh. Those
  /// asks are merged so the screen reloads at most once per [_refreshGap],
  /// however many arrive. A refresh that writes (flushing route points)
  /// bumps AppBus, and nothing else stops that from triggering another.
  Timer? _refreshTimer;
  DateTime _lastRefresh = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _refreshGap = Duration(seconds: 5);

  /// Orders typed with no signal and not yet sent. The tile only appears when
  /// there are some — a permanent "Unsent Orders (0)" would train reps to
  /// ignore the one thing on this screen that means work is outstanding.
  int _unsent = 0;

  /// The dashboard menu's counts beside Follow-up and Item Requests
  /// (AppShell), on the GM's tiles of those names. Absent until read, and
  /// null after a failed read: no badge, never an error.
  final Map<GmEntry, int?> _menuCounts = {};

  /// The latest read of each count. Reads overlap (a refresh, a return to
  /// home, the minute's tick), and one that lands after a later one started
  /// is dropped, as the dashboard drops a superseded read: a count read before
  /// the GM closed an answer must not put it back on the badge.
  final Map<GmEntry, int> _menuReads = {};

  void _requestRefresh() {
    if (!mounted || (_refreshTimer?.isActive ?? false)) return;
    final wait = _refreshGap - DateTime.now().difference(_lastRefresh);
    if (wait <= Duration.zero) {
      _refreshAll();
    } else {
      _refreshTimer = Timer(wait, _refreshAll);
    }
  }

  void _refreshAll() {
    if (!mounted) return;
    _lastRefresh = DateTime.now();
    setState(() {
      _counts = _loadCounts();
      _activeTrip = _loadActiveTrip();
      _oldTrips = _loadOldTrips();
      _target = _loadTarget();
      _due = _loadDue();
    });
    _loadAtt();
    _loadUnsent();
    _loadMenuCounts();
    // Route points recorded without signal are pushed whenever the app is in
    // front of somebody, which in practice is the first moment after a rep
    // gets back into coverage. Waiting for the next five-minute fix would
    // leave a morning's driving sitting on the phone until lunchtime.
    // Sent from _syncPunches, after an app opened with no signal has
    // re-confirmed its sign-in — before that a cookie session has no CSRF
    // token and every write is refused.
    // Recording lives in memory, so an app Android killed comes back not
    // recording even though the trip is still Active. Picked up here rather
    // than waiting for a rep to notice the indicator in the top bar.
    unawaited(TripTracker.I.resumeIfNeeded());
    unawaited(_syncPunches());
  }

  Future<void> _loadUnsent() async {
    final n = await PendingOrders.count();
    final p = await PendingPunches.count();
    final o = await Outbox.count();
    if (!mounted) return;
    if (n != _unsent || p != _unsentPunches || o != _unsentItems) {
      setState(() {
        _unsent = n;
        _unsentPunches = p;
        _unsentItems = o;
      });
    }
  }

  /// Read with every refresh of home and every return to it, where the
  /// dashboard reads them on every change of page. Only for a tile this login
  /// has: a GM who manages a team reaches Item Requests behind the Manager
  /// bar, which counts them itself.
  void _loadMenuCounts() {
    _loadMenuCount(GmEntry.followUp, countRepAnswers);
    _loadItemRequestsWaiting();
  }

  /// Also every minute, from [_punchTimer]'s tick: the dashboard re-reads
  /// this count every minute as well as on every change of page.
  Future<void> _loadItemRequestsWaiting() => _loadMenuCount(
      GmEntry.itemRequests,
      () async => itemRequestsWaitingOn(
          orderRoleOf(isGM: Session.I.isGM, isManager: Session.I.isManager),
          await Api.getItemRequests()));

  bool _hasGmTile(GmEntry tile) =>
      gmHomeEntries(isGM: Session.I.isGM, isManager: Session.I.isManager)
          .contains(tile);

  Future<void> _loadMenuCount(
      GmEntry tile, Future<int> Function() count) async {
    if (!_hasGmTile(tile)) return;
    final read = _menuReads[tile] = (_menuReads[tile] ?? 0) + 1;
    int? n;
    try {
      n = await count();
    } catch (_) {}
    if (!mounted || read != _menuReads[tile] || n == _menuCounts[tile]) return;
    setState(() => _menuCounts[tile] = n);
  }

  /// Sends whatever the phone is holding — punches, route points, orders and
  /// the rest — through the app-wide sender (services/sync_engine.dart), then
  /// re-reads what this screen shows. The sender says nothing unless the
  /// server refuses something (13 Nov 2026: nothing says the network is gone).
  Future<void> _syncPunches() async {
    final wasOfflineStart = Session.I.offlineStart;
    await SyncEngine.I.sendNow();
    if (!mounted) return;
    // Who this login is may just have been re-read.
    if (wasOfflineStart && !Session.I.offlineStart) setState(() {});
    await _loadUnsent();
    await _loadAtt();
  }

  /// Offered once per launch. A rep who says "Later" is not asked again until
  /// they next open the app — the same prompt on every home-screen rebuild is
  /// how a convenience turns into something people learn to dismiss blind.
  static bool _updateOffered = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppBus.I.addListener(_requestRefresh);
    _lastRefresh = DateTime.now();
    _counts = _loadCounts();
    _activeTrip = _loadActiveTrip();
    _oldTrips = _loadOldTrips();
    _target = _loadTarget();
    _due = _loadDue();
    _loadAtt();
    _loadUnsent();
    _loadMenuCounts();
    _offerUpdate();
    // Ring this phone when a rep raises an order (a manager or the GM) or an
    // item request moves (12 Dec 2026), and open what it is about when the
    // notification is tapped (services/push_service.dart).
    unawaited(PushService.registerForThisLogin());
    PushService.setOpener(_openPushed);
    unawaited(_syncPunches());
    _punchTimer = Timer.periodic(_punchRetry, (_) async {
      // So a request raised while home sits open is counted. The tile is
      // checked first: asking whether home is seen makes it rebuild each time
      // a screen opens over it, which no other login needs.
      if (mounted &&
          _hasGmTile(GmEntry.itemRequests) &&
          onScreen(context)) {
        _loadItemRequestsWaiting();
      }
      // Route points as well as punches: a rep who drives back into coverage
      // should not wait for the next five-minute fix to send the morning.
      // Counted afresh, not read off _unsentPunches: a visit punch queued on
      // a customer's screen does not update this one's count, and the rep is
      // usually still on that screen when the signal comes back.
      if (Session.I.offlineStart ||
          await PendingPunches.count() > 0 ||
          await PendingOrders.autoCount() > 0 ||
          await Outbox.autoCount() > 0 ||
          await TripTracker.I.pendingCount() > 0) {
        unawaited(_syncPunches());
      }
    });
  }

  /// Ask GitHub whether there is a newer build, and offer it if so.
  ///
  /// Deliberately not awaited by anything: the home screen renders while this
  /// runs, and every failure is silent — see `services/update_service.dart`.
  Future<void> _offerUpdate() async {
    if (_updateOffered) return;
    _updateOffered = true;
    final update = await UpdateService.check();
    if (update == null || !mounted) return;
    await showUpdateSheet(context, update);
  }

  /// A tapped notification. A new order: straight to its review, where the
  /// manager or GM can approve it. An item request: the approvals list when
  /// it waits on this login, the rep's own requests when it was answered.
  void _openPushed(PushTap tap) {
    if (!mounted) return;
    final Widget page = switch (tap) {
      OrderTap(:final order) => ManagerOrderReviewScreen(orderName: order),
      ItemRequestTap(toApprove: true) => const ItemRequestApprovalsScreen(),
      ItemRequestTap() => const ItemRequestScreen(),
    };
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  }

  @override
  void dispose() {
    PushService.setOpener(null);
    WidgetsBinding.instance.removeObserver(this);
    AppBus.I.removeListener(_requestRefresh);
    _refreshTimer?.cancel();
    _punchTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _requestRefresh();
  }

  Future<void> _loadAtt() async {
    final rep = Session.I.salesPerson;
    if (rep == null) {
      if (mounted) setState(() => _attLoading = false);
      return;
    }
    if (_attInFlight) return;
    _attInFlight = true;
    if (!_attLoaded && mounted) setState(() => _attLoading = true);
    try {
      try {
        final list = await Api.getTodayAttendance(rep);
        _attServer = list.isNotEmpty ? list.first : null;
      } catch (_) {
        // No signal and nothing cached for today: keep the last row read.
        // The queue below still says what the rep did since.
      }
      final pending = await PendingPunches.all();
      if (mounted) {
        setState(() {
          _att = PendingPunches.attendanceView(_attServer, pending, today());
          _attLoaded = true;
        });
      }
    } catch (_) {
    } finally {
      _attInFlight = false;
      if (mounted) setState(() => _attLoading = false);
    }
  }

  /// This month's target and what SAP has invoiced against it.
  Future<TargetMonth> _loadTarget() {
    final now = ServerClock.I.now();
    return Api.getTargetMonth(kTargetMonths[now.month - 1], now.year);
  }

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  /// The words for a punch kept on the phone: kept, not sent, goes by itself.
  /// The time is in it because it is the time that will be recorded.
  void _snackSaved(String at) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 6),
      content: Text('Punch saved at ${hhmm(at)} ✓'),
    ));
  }

  /// A location refusal the rep can only undo in Android's settings. Once
  /// "Don't allow" has been chosen twice, Android stops showing the dialog, so
  /// the message points at the one place that still works.
  void _snackError(Object e) {
    if (!mounted) return;
    final msg = humanError(e);
    if (!msg.toLowerCase().contains('location permission')) return _snack(msg);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: const Text('Allow location in Settings.'),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
          label: 'Settings', onPressed: TripTracker.I.openLocationSettings),
    ));
  }

  Future<void> _punchIn() async {
    final rep = Session.I.salesPerson;
    if (rep == null) return _snack('No rep linked to this login.');
    if (_attBusy) return;
    setState(() => _attBusy = true);
    _snack('Getting GPS…');
    try {
      final pos = await getCurrentLocation();
      // The moment of the punch, kept whether it is sent now or later.
      final at = nowStamp();
      try {
        await Api.punchIn(
            salesPerson: rep, lat: pos.latitude, lng: pos.longitude, at: at);
        _snack('Punched in ✓');
      } catch (e) {
        // The window was checked before the network was touched, so a
        // refusal for the hour never lands here — only a missing signal does.
        if (!isNetworkFailure(e)) rethrow;
        await PendingPunches.add(
            kind: PunchKind.attendanceIn,
            at: at,
            lat: pos.latitude,
            lng: pos.longitude,
            accuracy: pos.accuracy);
        _snackSaved(at);
      }
      await _loadAtt();
      await _loadUnsent();
    } on AttendanceWindowError catch (e) {
      await _outsidePunchHours(e);
    } catch (e) {
      _snackError(e);
    } finally {
      if (mounted) setState(() => _attBusy = false);
    }
  }

  /// The trips that must be ended before this rep punches out (24 Nov 2026),
  /// read with what the phone is holding laid over it, so a trip ended with
  /// no signal no longer counts.
  ///
  /// Null when they cannot be read at all, not even a kept copy, and this
  /// phone is recording none: the punch-out is then held, not let through
  /// (the user, 27 Nov 2026 - punch out only after End Trip, no way round
  /// it). See `tripsWhenUnreadable`.
  Future<List<RunningTrip>?> _tripsBlockingPunchOut() async {
    if (Session.I.salesPerson == null) return const [];
    try {
      return await Api.getActiveTrips();
    } catch (_) {
      return tripsWhenUnreadable(TripTracker.I.activeTrip.value);
    }
  }

  /// Says which trip is in the way and opens it, because End Trip is on the
  /// trip's own screen and a rep told only "end your trip" has to go looking.
  Future<void> _refusePunchOut(List<RunningTrip> running) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('End your trip first'),
        content: Text(punchOutRefusal(running)!),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Close')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(running.length == 1 ? 'Open trip' : 'Open trips')),
        ],
      ),
    );
    if (open != true || !mounted) return;
    final screen = running.length == 1
        ? TripDetailScreen(tripName: running.first.name)
        : const TripsScreen();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    setState(() {
      _oldTrips = _loadOldTrips();
      _activeTrip = _loadActiveTrip();
    });
  }

  Future<void> _punchOut() async {
    final att = _att;
    if (att == null || _attBusy) return;
    // End Trip, then punch out (the user, 24 Nov 2026). Checked before the
    // "Punch out?" question, so the rep is not asked to confirm something
    // that is then refused. Not checked again when a kept punch-out is sent
    // later: by then the rep has punched out, and dropping the punch would
    // cost them the day's hours.
    setState(() => _attBusy = true);
    final running = await _tripsBlockingPunchOut();
    if (!mounted) return;
    setState(() => _attBusy = false);
    if (running == null) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Punch out not done'),
          content: const Text(kPunchOutTripsUnknown),
          actions: [
            FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK')),
          ],
        ),
      );
      return;
    }
    if (running.isNotEmpty) return _refusePunchOut(running);
    final again = att['punch_out_time'] != null;
    // Never on one tap (13 Nov 2026): see punchOutQuestion. Asked before
    // anything else, so a stray tap costs the rep a "Not yet" and nothing more.
    final sure = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(again ? 'Punch out again?' : 'Punch out?'),
        content: Text(punchOutQuestion(
            '${att['punch_in_time'] ?? ''}', ServerClock.I.now())),
        actions: [
          FilledButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Not yet')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Punch out')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _attBusy = true);
    _snack('Getting GPS…');
    try {
      final pos = await getCurrentLocation();
      final at = nowStamp();
      final punchInAt = (att['punch_in_time'] ?? '').toString();
      final name = att['name'];

      Future<void> queue({String? docName, String? dependsOn}) async {
        await PendingPunches.add(
            kind: PunchKind.attendanceOut,
            at: at,
            lat: pos.latitude,
            lng: pos.longitude,
            accuracy: pos.accuracy,
            docName: docName,
            dependsOn: dependsOn,
            punchInAt: punchInAt);
        _snackSaved(at);
      }

      if (name is String && name.isNotEmpty) {
        try {
          final hours = await Api.punchOut(
            name: name,
            punchInTime: punchInAt,
            lat: pos.latitude,
            lng: pos.longitude,
            at: at,
          );
          _snack(again
              ? 'Punch-out updated ✓  ${hours.toStringAsFixed(2)} h'
              : 'Punched out ✓  ${hours.toStringAsFixed(2)} h');
        } catch (e) {
          if (!isNetworkFailure(e)) rethrow;
          await queue(docName: name);
        }
      } else {
        // The punch-in is still on the phone, so there is no record on the
        // server to close yet. Checked for the hour here, because nothing
        // else will check it before it waits in the queue.
        Api.checkPunchOutWindow(ServerClock.I.now());
        await queue(dependsOn: '${att['pending_in']}');
      }
      await _loadAtt();
      await _loadUnsent();
    } on AttendanceWindowError catch (e) {
      await _outsidePunchHours(e);
    } catch (e) {
      _snackError(e);
    } finally {
      if (mounted) setState(() => _attBusy = false);
    }
  }

  /// The punch was refused for the hour it is, not because anything broke —
  /// so say which window closed and, where regularization is the way out,
  /// hand the rep straight to it.
  Future<void> _outsidePunchHours(AttendanceWindowError e) async {
    if (!mounted) return;
    final day = e.regularizeDate;
    final regularize = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Outside punch hours'),
        content: Text(e.message),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Close')),
          if (day != null)
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Regularize')),
        ],
      ),
    );
    if (regularize == true && mounted) {
      _go(AttendanceCalendarScreen(regularizeDate: day));
    }
  }

  Future<Map<String, dynamic>?> _loadActiveTrip() async {
    if (Session.I.salesPerson == null) return null;
    try {
      return await Api.getActiveTrip();
    } catch (_) {
      return null;
    }
  }

  /// Rounded towards silence: a failed read shows no warning rather than a
  /// wrong one. The one-trip rule still refuses a second trip, and the next
  /// refresh asks again.
  Future<List<RunningTrip>> _loadOldTrips() async {
    if (Session.I.salesPerson == null) return const [];
    try {
      return tripsLeftOpen(await Api.getActiveTrips(), today());
    } catch (_) {
      return const [];
    }
  }

  /// Red, above attendance, while a trip from an earlier day is still running.
  /// Tapping opens that trip (or the Trips list, when there are several),
  /// where End Trip is.
  Widget _oldTripCard() => FutureBuilder<List<RunningTrip>>(
        future: _oldTrips,
        builder: (_, snap) {
          final old = snap.data ?? const <RunningTrip>[];
          final warning = tripLeftOpenWarning(old, today());
          if (warning == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              color: const Color(0xFFFEE2E2),
              child: ListTile(
                leading: const Icon(Icons.warning_amber_rounded,
                    color: Color(0xFFB91C1C)),
                title: Text(
                    old.length == 1
                        ? 'Trip from ${old.first.date} not ended'
                        : '${old.length} old trips not ended',
                    style: const TextStyle(
                        color: Color(0xFF991B1B),
                        fontWeight: FontWeight.bold)),
                subtitle: Text(warning,
                    style: const TextStyle(color: Color(0xFF7F1D1D))),
                trailing: const Icon(Icons.chevron_right,
                    color: Color(0xFF991B1B)),
                onTap: () {
                  final screen = old.length == 1
                      ? TripDetailScreen(tripName: old.first.name)
                      : const TripsScreen();
                  Navigator.of(context)
                      .push(MaterialPageRoute(builder: (_) => screen))
                      .then((_) {
                    if (!mounted) return;
                    setState(() {
                      _oldTrips = _loadOldTrips();
                      _activeTrip = _loadActiveTrip();
                    });
                  });
                },
              ),
            ),
          );
        },
      );

  Widget _attendanceCard() {
    final status = (_att?['status'] ?? '').toString();
    final isIn = status == 'Punched In';
    final isOut = status == 'Punched Out';
    String line;
    if (_attLoading) {
      line = 'Loading attendance…';
    } else if (isIn) {
      line = 'Punched in at ${(_att?['punch_in_time'] ?? '').toString().padRight(16).substring(11, 16)}';
    } else if (isOut) {
      line =
      'Done for today · ${(_att?['working_hours'] ?? 0)} h · out at ${hhmm(_att?['punch_out_time'])}';
    } else {
      line = 'Not punched in yet';
    }
    // A rep who punched out early, then kept working, punches out again — the
    // later stamp becomes the official one. Only offered while the window is
    // still open; after that the day needs regularizing.
    final canRepunch = isOut &&
        !_attLoading &&
        minuteOfDay(ServerClock.I.now()) <= kPunchOutUntilMinute;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Icon(isIn ? Icons.timer : (isOut ? Icons.check_circle : Icons.how_to_reg),
              size: 36,
              color: isIn
                  ? Colors.orange
                  : (isOut ? Colors.green : const Color(0xFFF46A21))),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Attendance',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 2),
                Text(line, style: const TextStyle(color: Colors.black54)),
                // A punch kept on the phone. Said, so the rep knows the office
                // cannot see it yet — and does not punch again to make sure.
                if (!_attLoading &&
                    (_att?['pending_in'] != null ||
                        _att?['pending_out'] != null)) ...[
                  const SizedBox(height: 4),
                  const Row(children: [
                    Icon(Icons.cloud_off, size: 14, color: Color(0xFFB35309)),
                    SizedBox(width: 4),
                    Expanded(
                      child: Text('Saved on your phone, not sent yet',
                          style: TextStyle(
                              fontSize: 12, color: Color(0xFFB35309))),
                    ),
                  ]),
                ],
              ],
            ),
          ),
          if (!_attLoading && !isOut)
            FilledButton.icon(
              onPressed: _attBusy
                  ? null
                  : (isIn ? _punchOut : _punchIn),
              icon: Icon(isIn ? Icons.logout : Icons.login, size: 18),
              label: Text(isIn ? 'Punch Out' : 'Punch In'),
              style: FilledButton.styleFrom(
                  backgroundColor: isIn ? Colors.orange : const Color(0xFFF46A21)),
            )
          else if (canRepunch)
            OutlinedButton.icon(
              onPressed: _attBusy ? null : _punchOut,
              icon: const Icon(Icons.update, size: 18),
              label: const Text('Punch Out Again'),
            ),
        ]),
      ),
    );
  }

  Widget _myTargetCard() {
    return FutureBuilder<TargetMonth>(
      future: _target,
      builder: (context, snap) {
        if (snap.hasError) {
          return const Card(
            child: ListTile(
              leading: Icon(Icons.flag, color: Colors.grey),
              title: Text('My Sales Target'),
              subtitle: Text('Could not load the target. Pull down to retry.'),
            ),
          );
        }
        if (!snap.hasData) {
          return const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Row(children: [
                Icon(Icons.flag, color: Color(0xFFF46A21)),
                SizedBox(width: 12),
                Text('Loading target…'),
              ]),
            ),
          );
        }
        final m = snap.data!;
        final row = m.rowFor(Session.I.salesPerson);
        if (row == null || (!row.hasTarget && !row.hasInvoices)) {
          return const Card(
            child: ListTile(
              leading: Icon(Icons.flag, color: Colors.grey),
              title: Text('My Sales Target'),
              subtitle: Text('No target set for this month yet'),
            ),
          );
        }
        return TargetCard(
          row: row,
          title: 'My Sales Target · ${m.month}',
          onOpen: row.hasInvoices
              ? () => _go(TargetInvoicesScreen(
                  row: row, title: 'My invoices · ${m.month} ${m.year}'))
              : null,
        );
      },
    );
  }

  Future<List<Map<String, dynamic>>> _loadDue() async =>
      paymentDueCustomers(await Api.getCustomers());

  /// Payment due (14 Nov 2026, the user): how many of this login's customers
  /// are overdue past their terms and by how much; tap for the list and
  /// their orders. Says nothing at all while it loads or when it cannot, so
  /// a slow customer list never holds the home screen up.
  Widget _paymentDueCard() => FutureBuilder<List<Map<String, dynamic>>>(
        future: _due,
        builder: (context, snap) {
          final due = snap.data;
          if (due == null) return const SizedBox.shrink();
          final total = due.fold(0.0, (s, c) => s + overduePastTerms(c));
          return Card(
            child: ListTile(
              leading: Icon(Icons.request_quote,
                  color: due.isEmpty ? Colors.grey : Colors.red.shade700),
              title: const Text('Payment Due'),
              subtitle: Text(due.isEmpty
                  ? 'No customer is overdue past their terms'
                  : '${due.length} customer${due.length == 1 ? '' : 's'}  ·  ${inr(total)} overdue'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _go(const PaymentDueScreen()),
            ),
          );
        },
      );

  Future<List<int>> _loadCounts() async {
    final t = today();
    final me = Session.I.salesPerson ?? '__none__';
    return Future.wait([
      Api.getCount('Sales Visit',
          '[["sales_person","=","$me"],["visit_date","=","$t"]]'),
      Api.getCount('Sales Order',
          '[["custom_sales_person","=","$me"],["transaction_date","=","$t"]]'),
      Api.getCount('Collection Entry',
          '[["sales_person","=","$me"],["collection_date","=","$t"]]'),
    ]);
  }

  Future<void> _logout() async {
    // Punches still on the phone go with the sign-out — sent under the next
    // login they would be filed against the wrong person. So the rep is told
    // how many first, and can stay signed in until they have gone.
    // The same for orders and the rest of the field work kept on the phone
    // (11 Nov 2026). Orders were wiped on sign-out without a word.
    final waiting = await PendingPunches.count();
    final orders = await PendingOrders.count();
    final items = await Outbox.count();
    if ((waiting > 0 || orders > 0 || items > 0) && mounted) {
      final parts = [
        if (waiting > 0) '$waiting punch${waiting == 1 ? '' : 'es'}',
        if (orders > 0) '$orders order${orders == 1 ? '' : 's'}',
        if (items > 0) '$items other saved item${items == 1 ? '' : 's'}',
      ];
      final what = parts.length < 2
          ? parts.join()
          : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
      final one = waiting + orders + items == 1;
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Not sent yet'),
          content: Text(
              '$what ${one ? 'has' : 'have'} not reached the office. Signing '
              'out deletes ${one ? 'it' : 'them'} from this phone.\n\nStay '
              'signed in until ${one ? 'it has' : 'they have'} been sent.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Sign out anyway',
                    style: TextStyle(color: Colors.redAccent))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Stay signed in')),
          ],
        ),
      );
      if (go != true) return;
    }
    // Api.logout clears the stored token, cookie and password.
    await Api.logout();
    if (mounted) {
      Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
              (r) => false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isRep = Session.I.salesPerson != null;
    final tiles = <_Tile>[
      // A Manager tile sat here too until 11 Oct 2026. The black bar at the
      // top is the one way in; two was clutter.
      // The dashboard's OVERVIEW sidebar, in its order (core/gm_home.dart).
      // Item requests: the GM approves for reps with no team. Credit periods:
      // 31-40 days come to the GM (16 Nov 2026). Payment commitments: missed
      // ones send orders to the GM (17 Nov 2026). Team Targets: every team,
      // read-only. Follow-up and Product Sales: 2 Dec 2026.
      for (final e in gmHomeEntries(
          isGM: Session.I.isGM, isManager: Session.I.isManager))
        switch (e) {
          GmEntry.escalated => _Tile(e.label, Icons.gavel,
              () => _go(const GMApprovalsScreen())),
          GmEntry.followUp => _Tile(e.label, Icons.checklist_rtl,
              () => _go(const GMFollowUpScreen()),
              count: _menuCounts[e]),
          GmEntry.itemRequests => _Tile(e.label, Icons.add_box_outlined,
              () => _go(const ItemRequestApprovalsScreen()),
              count: _menuCounts[e]),
          GmEntry.creditPeriods => _Tile(e.label, Icons.event_repeat,
              () => _go(const CreditPeriodRequestsScreen())),
          GmEntry.paymentCommitments => _Tile(e.label, Icons.add_card,
              () => _go(const PaymentCommitmentsScreen())),
          GmEntry.teamTargets => _Tile(e.label, Icons.bar_chart,
              () => _go(const ManagerTargetsScreen())),
          GmEntry.productSales => _Tile(e.label, Icons.inventory_2_outlined,
              () => _go(const GMProductSalesScreen())),
        },
      if (isRep || Session.I.isManager || Session.I.isGM || Session.I.isHR)
        _Tile('Day Map', Icons.pin_drop, () => _go(const DayMapScreen())),
      // Sits above everything else a rep does: an order nobody has received is
      // the most urgent thing on this screen.
      if (isRep && _unsent > 0)
        _Tile('Unsent Orders ($_unsent)', Icons.cloud_off,
            () => _go(const UnsentOrdersScreen())),
      if (isRep && _unsentPunches > 0)
        _Tile('Unsent Punches ($_unsentPunches)', Icons.cloud_upload_outlined,
            () => _go(const UnsentPunchesScreen())),
      if (isRep && _unsentItems > 0)
        _Tile('Waiting to Send ($_unsentItems)', Icons.cloud_queue,
            () => _go(const UnsentItemsScreen())),
      if (isRep) ...[
        _Tile('Customers', Icons.store, () => _go(const CustomerListScreen())),
        // Reachable from the route filters too, but a rep setting up their
        // patch for the first time is not filtering anything yet.
        _Tile('My Routes', Icons.alt_route, () => _go(const RoutesScreen())),
        _Tile('Leads', Icons.emoji_objects, () => _go(const LeadsScreen())),
        _Tile('My Visits', Icons.location_on, () => _go(const MyVisitsScreen())),
        _Tile('My Orders', Icons.shopping_cart,
                () => _go(Session.I.company == kUnitRetreads
                ? const RetreadOrdersScreen()
                : const MyOrdersScreen())),
        // Reps make pick lists; a manager only views them (manager screens).
        if (kPickListsReleased && Session.I.company != kUnitRetreads && !Session.I.isManager)
          _Tile('Pick List', Icons.playlist_add_check,
              () => _go(const PickListPage())),
        if (Session.I.offersItemRequests)
          _Tile('Item Request', Icons.add_box_outlined,
              () => _go(const ItemRequestScreen())),
        // Asked from the customer's screen; this is where the rep follows
        // them (16 Nov 2026).
        _Tile('Credit Periods', Icons.event_repeat,
            () => _go(const CreditPeriodRequestsScreen())),
        // The commitments given on this rep's orders, and whether they were
        // kept (17 Nov 2026).
        _Tile('Payment Commitments', Icons.add_card,
            () => _go(const PaymentCommitmentsScreen())),
        // Beside Collections on purpose: both are money the rep owes somebody
        // an answer about, and a condition is usually discharged by collecting.
        _Tile('My Conditions', Icons.rule,
                () => _go(const MyConditionsScreen())),
        _Tile('Collections', Icons.payments,
                () => _go(const MyCollectionsScreen())),
        _Tile('Map', Icons.map, () => _go(const MapScreen())),
        _Tile('Trips', Icons.directions_car, () => _go(const TripsScreen())),
        // Separate from Trips: that screen is one day's work, this is the
        // month's claim, and a rep looking for what they are owed was
        // otherwise adding trips up on paper.
        _Tile('My Expenses', Icons.receipt_long,
                () => _go(const ExpenseSummaryScreen())),
        _Tile('Leave', Icons.beach_access, () => _go(const LeaveScreen())),
      ],
      // Minimum stock is how Treads sells; Retreads and UAE run a different
      // process. The tile is absent for them rather than opening an empty list
      // they would have to ask about. Managers get it too, so the Treads
      // manager can see what their team is being told to clear.
      if ((isRep || Session.I.isManager) && Session.I.isTreadsUnit)
        _Tile('Min Stock', Icons.inventory_2,
                () => _go(const MinimumStockScreen())),
      if (isRep && Session.I.company == kUnitRetreads)
        _Tile('Retread Rates', Icons.request_quote,
                () => _go(const RetreadProformaListScreen())),
      if (isRep && Session.I.company == kUnitRetreads)
        _Tile('Ready Tyres', Icons.checklist,
                () => _go(const RetreadReadyTyresScreen())),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(Session.I.salesPersonLabel == null
            ? 'Manna Field Sales'
            : 'Manna · ${Session.I.salesPersonLabel}'),
        actions: [
          if (isRep)
            FutureBuilder<Map<String, dynamic>?>(
              future: _activeTrip,
              builder: (_, snap) => TripRecordingIndicator(trip: snap.data),
            ),
          IconButton(
              icon: const Icon(Icons.logout),
              tooltip: 'Logout',
              onPressed: _logout),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          _refreshTimer?.cancel();
          _refreshAll();
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (Session.I.isManager)
              Card(
                color: const Color(0xFF3F3F3F),
                child: ListTile(
                  leading:
                  const Icon(Icons.verified_user, color: Colors.white),
                  title: Text('Manager · ${Session.I.managedTeam} Team',
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
                  subtitle: const Text('Team orders & approvals',
                      style: TextStyle(color: Colors.white70)),
                  trailing:
                  const Icon(Icons.chevron_right, color: Colors.white),
                  onTap: () => _go(const ManagerDashboardScreen()),
                ),
              ),
            if (Session.I.isManager) const SizedBox(height: 16),
            if (Session.I.isGM)
              Card(
                color: const Color(0xFFF46A21),
                child: ListTile(
                  leading: const Icon(Icons.gavel, color: Colors.white),
                  title: const Text('General Manager',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
                  subtitle: const Text('Final approval for over-limit POs',
                      style: TextStyle(color: Colors.white70)),
                  trailing:
                  const Icon(Icons.chevron_right, color: Colors.white),
                  onTap: () => _go(const GMApprovalsScreen()),
                ),
              ),
            if (Session.I.isGM) const SizedBox(height: 16),
            // Orders that reached SAP since the last look - the sales managers
            // and the GM only, not reps (26 Nov 2026). Keyed on the refresh so
            // every refresh of home looks again.
            if (Session.I.isManager || Session.I.isGM)
              SapSentNewsCard(key: ValueKey(_lastRefresh)),
            if (Session.I.isProductionManager)
              Card(
                color: const Color(0xFF7C3AED),
                child: ListTile(
                  leading: const Icon(Icons.factory, color: Colors.white),
                  title: const Text('Production Manager',
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  subtitle: Text('Approved POs · ${Session.I.productionCompany ?? ''}',
                      style: const TextStyle(color: Colors.white70)),
                  trailing: const Icon(Icons.chevron_right, color: Colors.white),
                  onTap: () => _go(const ProductionDashboardScreen()),
                ),
              ),
            if (Session.I.isProductionManager) const SizedBox(height: 16),
            if (Session.I.isHR)
              Card(
                color: const Color(0xFF0F766E),
                child: ListTile(
                  leading: const Icon(Icons.badge, color: Colors.white),
                  title: const Text('HR Manager',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
                  subtitle: const Text('Attendance corrections',
                      style: TextStyle(color: Colors.white70)),
                  trailing:
                  const Icon(Icons.chevron_right, color: Colors.white),
                  onTap: () => _go(
                      const RegularizationApprovalsScreen(forHR: true)),
                ),
              ),
            if (Session.I.isHR)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.beach_access, color: Color(0xFFF46A21)),
                  title: const Text('Leave Approvals'),
                  subtitle: const Text('Approve managers\' leave requests'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _go(const LeaveApprovalsScreen(forHR: true)),
                ),
              ),
            if (Session.I.isHR)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.event_note, color: Color(0xFFF46A21)),
                  title: const Text('Add Leave (backdated)'),
                  subtitle: const Text('Mark leave for any date on request'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _go(const HRAddLeaveScreen()),
                ),
              ),
            if (Session.I.isHR) const SizedBox(height: 16),
            if (Session.I.isHR)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.payments_outlined,
                      color: Color(0xFFF46A21)),
                  title: const Text('Trip Rates'),
                  subtitle: const Text('Set ₹/km reimbursement rates'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _go(const TripRatesScreen()),
                ),
              ),
            if (Session.I.isHR)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.receipt_long,
                      color: Color(0xFFF46A21)),
                  title: const Text('Trip Expenses'),
                  subtitle:
                  const Text('All trips, costs & tagged members'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _go(const HRTripExpensesScreen()),
                ),
              ),
            if (Session.I.isHR) const SizedBox(height: 16),
            if (isRep) _oldTripCard(),
            if (isRep) _attendanceCard(),
            if (isRep) const SizedBox(height: 12),
            if (isRep)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.calendar_month,
                      color: Color(0xFFF46A21)),
                  title: const Text('Attendance Calendar'),
                  subtitle:
                  const Text('View your month & request regularization'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _go(const AttendanceCalendarScreen()),
                ),
              ),
            if (isRep) const SizedBox(height: 16),
            if (isRep)
              Card(
                color: const Color(0xFF3F3F3F),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: FutureBuilder<List<int>>(
                    future: _counts,
                    builder: (context, snap) {
                      final v = snap.data;
                      // Each figure opens the screen of the tile below that
                      // shares its name. Until 14 Nov 2026 a tap on the
                      // number did nothing, though it looks like a way in.
                      Widget metric(String label, String value,
                          VoidCallback onTap) => InkWell(
                        onTap: onTap,
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 4),
                          child: Column(
                            children: [
                              Text(value,
                                  style: const TextStyle(
                                      color: Color(0xFFF7943E),
                                      fontSize: 28,
                                      fontWeight: FontWeight.bold)),
                              Text(label,
                                  style: const TextStyle(
                                      color: Colors.white70)),
                            ],
                          ),
                        ),
                      );
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text("Today",
                              style: TextStyle(
                                  color: Colors.white70, fontSize: 14)),
                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              metric('Visits', v == null ? '—' : '${v[0]}',
                                  () => _go(const MyVisitsScreen())),
                              metric('Orders', v == null ? '—' : '${v[1]}',
                                  () => _go(Session.I.company == kUnitRetreads
                                      ? const RetreadOrdersScreen()
                                      : const MyOrdersScreen())),
                              metric('Collections',
                                  v == null ? '—' : '${v[2]}',
                                  () => _go(const MyCollectionsScreen())),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            if (isRep) const SizedBox(height: 16),
            if (isRep) _myTargetCard(),
            if (isRep) const SizedBox(height: 12),
            if (isRep) _paymentDueCard(),
            const SizedBox(height: 16),
            // Two tiles a row on a phone, three or four on a tablet
            // (core/responsive.dart), from the width the app really has.
            GridView.count(
              crossAxisCount: gridColumns(MediaQuery.of(context).size.width - 32),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              children: tiles
                  .map((t) => HomeTile(
                      label: t.label,
                      icon: t.icon,
                      onTap: t.onTap,
                      count: t.count))
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }

  void _go(Widget screen) {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => screen))
        .then((_) {
      setState(() { _counts = _loadCounts(); });
      // An order taken — or sent — while that screen was open changes whether
      // the Unsent tile belongs here at all.
      _loadUnsent();
      _loadMenuCounts();
    });
  }
}

class _Tile {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final int? count;
  _Tile(this.label, this.icon, this.onTap, {this.count});
}

// -------------------- CUSTOMERS --------------------
