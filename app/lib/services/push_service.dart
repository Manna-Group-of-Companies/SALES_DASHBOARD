import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'package:manna_field_sales/core/app_version.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/services/api.dart';

/// Whether this login asks to be rung at all. A sales manager and the GM,
/// for new orders (2 Dec 2026) and item requests to approve; a rep, for the
/// answer to their own item request (12 Dec 2026). ERPNext decides who is
/// rung for what (app/server/push_new_order.py, push_item_request.py); the
/// phone only decides whether to ask.
bool wantsPush(
        {required bool isGM,
        required bool isManager,
        required bool asksForItems}) =>
    isGM || isManager || asksForItems;

/// The order a push is about, or null when it is not a new-order push.
String? orderFromPush(Map<String, dynamic> data) {
  if ('${data['kind'] ?? ''}' != 'new_order') return null;
  final order = '${data['order'] ?? ''}'.trim();
  return order.isEmpty ? null : order;
}

/// What a tapped notification opens.
sealed class PushTap {
  const PushTap();
}

/// A new order: its review, where the manager or GM approves it.
final class OrderTap extends PushTap {
  const OrderTap(this.order);
  final String order;
}

/// An item request: the approvals list for a manager or the GM it waits on,
/// the rep's own requests for an answer.
final class ItemRequestTap extends PushTap {
  const ItemRequestTap(this.request, {required this.toApprove});
  final String request;
  final bool toApprove;
}

/// What a push's data opens, or null for a push this build does not know.
/// The accounts staff answer on the dashboard, so their push opens nothing
/// here.
PushTap? tapFromPush(Map<String, dynamic> data) {
  final order = orderFromPush(data);
  if (order != null) return OrderTap(order);
  if ('${data['kind'] ?? ''}' != 'item_request') return null;
  final request = '${data['request'] ?? ''}'.trim();
  final screen = '${data['screen'] ?? ''}';
  if (request.isEmpty || (screen != 'approve' && screen != 'mine')) {
    return null;
  }
  return ItemRequestTap(request, toApprove: screen == 'approve');
}

/// A foreground notification's payload read back: the push's data as JSON,
/// or - from a build before 12 Dec 2026 - the bare order name.
Map<String, dynamic> pushPayload(String? payload) {
  final p = (payload ?? '').trim();
  if (p.startsWith('{')) {
    try {
      final d = json.decode(p);
      if (d is Map) return d.map((k, v) => MapEntry('$k', v));
    } catch (_) {}
  }
  return {'kind': 'new_order', 'order': p};
}

/// Push notifications through Firebase Cloud Messaging.
///
/// The server sends a notification AND data (client/functions/_push.js). With
/// the app closed or in the background Android draws it by itself on the
/// `new_orders` channel; with the app on screen Android hands it to the app
/// instead, and [_showForeground] draws the same thing. A tap on either opens
/// the order's review.
///
/// Needs `android/app/google-services.json` from the Firebase project
/// (cmms-f172a, the CMMS app's). Without it Firebase refuses to start, this
/// logs once and stays off, and nothing else in the app changes.
abstract final class PushService {
  static final _local = FlutterLocalNotificationsPlugin();

  static const channel = AndroidNotificationChannel(
    'new_orders',
    'New orders',
    description: 'A rep has raised an order that waits for approval.',
    importance: Importance.max,
  );

  static const itemChannel = AndroidNotificationChannel(
    'item_requests',
    'Item requests',
    description: 'An item request waits for you, or has been answered.',
    importance: Importance.max,
  );

  static bool _ready = false;
  static Future<bool>? _starting;
  static String? _registered;
  static StreamSubscription<String>? _refresh;

  /// Opens what a notification is about. Set by the home screen while it is
  /// up; a tap that arrives before then waits in [_pending].
  static void Function(PushTap tap)? _onOpen;
  static PushTap? _pending;

  static bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// One attempt, shared by everyone who asks while it runs.
  static Future<bool> _init() => _starting ??= _initOnce();

  static Future<bool> _initOnce() async {
    if (!_supported) return false;
    try {
      await Firebase.initializeApp();
      await _local.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
        onDidReceiveNotificationResponse: (r) => _open(pushPayload(r.payload)),
      );
      final android = _local.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(channel);
      await android?.createNotificationChannel(itemChannel);
      _ready = true;
    } catch (e) {
      debugPrint('Push notifications are off: $e');
    }
    return _ready;
  }

  /// Once, from main(). Listens for messages and for taps, including the tap
  /// that started the app.
  static Future<void> start() async {
    if (!await _init()) return;
    FirebaseMessaging.onMessage.listen(_showForeground);
    FirebaseMessaging.onMessageOpenedApp.listen((m) => _open(m.data));
    final initial = await FirebaseMessaging.instance.getInitialMessage();
    if (initial != null) _open(initial.data);
    final launch = await _local.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp == true) {
      _open(pushPayload(launch?.notificationResponse?.payload));
    }
  }

  /// The home screen says how to open what a notification is about, and gets
  /// any tap that came in before it was built. Null when it goes away.
  static void setOpener(void Function(PushTap tap)? open) {
    _onOpen = open;
    final waiting = _pending;
    if (open != null && waiting != null) {
      _pending = null;
      open(waiting);
    }
  }

  static void _open(Map<String, dynamic> data) {
    final tap = tapFromPush(data);
    if (tap == null) return;
    final open = _onOpen;
    if (open == null) {
      _pending = tap;
    } else {
      open(tap);
    }
  }

  static Future<void> _showForeground(RemoteMessage m) async {
    final n = m.notification;
    if (n == null) return;
    final ch = '${m.data['kind'] ?? ''}' == 'item_request' ? itemChannel : channel;
    final key = '${m.data['order'] ?? m.data['request'] ?? n.title ?? ''}';
    await _local.show(
      id: key.hashCode & 0x7fffffff,
      title: n.title,
      body: n.body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          ch.id,
          ch.name,
          channelDescription: ch.description,
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.message,
        ),
      ),
      payload: json.encode(m.data),
    );
  }

  /// After sign-in (and on every start): a login [wantsPush] asks for the
  /// Android 13 permission and tells ERPNext where to ring this phone. Never
  /// throws; with no signal it simply tries again next time.
  static Future<void> registerForThisLogin() async {
    final s = Session.I;
    if (!wantsPush(
        isGM: s.isGM,
        isManager: s.isManager,
        asksForItems: (s.salesPerson ?? '').isNotEmpty && s.offersItemRequests)) {
      return;
    }
    if (!await _init()) return;
    try {
      await _local
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      final token = await FirebaseMessaging.instance.getToken();
      if (token == null || token.isEmpty) return;
      await Api.registerPushToken(token, appVersion: kAppVersion);
      _registered = token;
      _refresh ??= FirebaseMessaging.instance.onTokenRefresh.listen((t) async {
        if (_registered == null) return;
        try {
          await Api.registerPushToken(t, appVersion: kAppVersion);
          _registered = t;
        } catch (_) {}
      });
    } catch (e) {
      debugPrint('Push registration failed: $e');
    }
  }

  /// On sign-out, before the session goes: this phone stops ringing for the
  /// login that is leaving. Best effort, and quick - sign-out must not wait
  /// on a dead network.
  static Future<void> forgetThisPhone() async {
    final token = _registered ??
        (_ready ? await FirebaseMessaging.instance.getToken().catchError((_) => null) : null);
    _registered = null;
    if (token == null || token.isEmpty) return;
    try {
      await Api.unregisterPushToken(token).timeout(const Duration(seconds: 5));
    } catch (_) {}
  }
}
