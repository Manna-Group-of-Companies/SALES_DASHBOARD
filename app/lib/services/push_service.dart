import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'package:manna_field_sales/core/app_version.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/services/api.dart';

/// Who is rung when a rep raises an order (2 Dec 2026): a sales manager and
/// the GM. ERPNext decides which manager (the rep's own team's) in
/// app/server/push_new_order.py; the phone only decides whether to ask.
bool wantsOrderPush({required bool isGM, required bool isManager}) =>
    isGM || isManager;

/// The order a push is about, or null when it is not a new-order push.
String? orderFromPush(Map<String, dynamic> data) {
  if ('${data['kind'] ?? ''}' != 'new_order') return null;
  final order = '${data['order'] ?? ''}'.trim();
  return order.isEmpty ? null : order;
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

  static bool _ready = false;
  static Future<bool>? _starting;
  static String? _registered;
  static StreamSubscription<String>? _refresh;

  /// Opens an order's review. Set by the home screen while it is up; a tap
  /// that arrives before then waits in [_pending].
  static void Function(String order)? _onOpen;
  static String? _pending;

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
        onDidReceiveNotificationResponse: (r) =>
            _open({'kind': 'new_order', 'order': r.payload ?? ''}),
      );
      await _local
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(channel);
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
      _open({'kind': 'new_order', 'order': launch?.notificationResponse?.payload ?? ''});
    }
  }

  /// The home screen says where to open an order, and gets any tap that came
  /// in before it was built. Null when it goes away.
  static void setOpener(void Function(String order)? open) {
    _onOpen = open;
    final waiting = _pending;
    if (open != null && waiting != null) {
      _pending = null;
      open(waiting);
    }
  }

  static void _open(Map<String, dynamic> data) {
    final order = orderFromPush(data);
    if (order == null) return;
    final open = _onOpen;
    if (open == null) {
      _pending = order;
    } else {
      open(order);
    }
  }

  static Future<void> _showForeground(RemoteMessage m) async {
    final n = m.notification;
    if (n == null) return;
    final order = orderFromPush(m.data);
    await _local.show(
      id: (order ?? n.title ?? '').hashCode & 0x7fffffff,
      title: n.title,
      body: n.body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channel.id,
          channel.name,
          channelDescription: channel.description,
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.message,
        ),
      ),
      payload: order,
    );
  }

  /// After sign-in (and on every start): a manager or the GM asks for the
  /// Android 13 permission and tells ERPNext where to ring this phone. Never
  /// throws; with no signal it simply tries again next time.
  static Future<void> registerForThisLogin() async {
    if (!wantsOrderPush(isGM: Session.I.isGM, isManager: Session.I.isManager)) {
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
