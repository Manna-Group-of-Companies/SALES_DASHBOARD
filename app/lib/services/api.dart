import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'package:manna_field_sales/core/app_bus.dart';
import 'package:manna_field_sales/core/app_version.dart';
import 'package:manna_field_sales/core/attendance_rules.dart';
import 'package:manna_field_sales/core/auth_store.dart';
import 'package:manna_field_sales/core/capture_rules.dart';
import 'package:manna_field_sales/core/constants.dart';
import 'package:manna_field_sales/core/credit.dart';
import 'package:manna_field_sales/core/credit_commitment.dart';
import 'package:manna_field_sales/core/expenses.dart';
import 'package:manna_field_sales/core/lead_conversion.dart';
import 'package:manna_field_sales/core/lead_delete.dart';
import 'package:manna_field_sales/core/order_rules.dart';
import 'package:manna_field_sales/core/party_location.dart';
import 'package:manna_field_sales/core/delivery_mode.dart';
import 'package:manna_field_sales/core/duplicate_order.dart';
import 'package:manna_field_sales/core/errors.dart' show isNetworkFailure;
import 'package:manna_field_sales/core/leave_balance.dart';
import 'package:manna_field_sales/core/trip_totals.dart';
import 'package:manna_field_sales/core/production_stages.dart';
import 'package:manna_field_sales/core/item_request.dart';
import 'package:manna_field_sales/core/credit_extension.dart';
import 'package:manna_field_sales/core/credit_period_request.dart';
import 'package:manna_field_sales/core/pick_list.dart';
import 'package:manna_field_sales/core/product_sales.dart';
import 'package:manna_field_sales/core/proximity.dart';
import 'package:manna_field_sales/core/rep_customers.dart'
    show
        RepMonthOrder,
        RepMonthTotals,
        SapInvoice,
        kSapInvoiceFields,
        monthTotalsByRep;
import 'package:manna_field_sales/core/sales_target.dart';
import 'package:manna_field_sales/core/sap_order_state.dart';
import 'package:manna_field_sales/core/server_clock.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/core/trip_rules.dart';
import 'package:manna_field_sales/core/utils.dart';
import 'package:manna_field_sales/core/visibility.dart';
import 'package:manna_field_sales/models/min_stock.dart';
import 'package:manna_field_sales/models/order_ref.dart';
import 'package:manna_field_sales/models/product_category.dart';
import 'package:manna_field_sales/models/sap_rates.dart';
import 'package:manna_field_sales/services/local_captures.dart';
import 'package:manna_field_sales/services/net_cache.dart';
import 'package:manna_field_sales/services/push_service.dart';
import 'package:manna_field_sales/services/offline_cache.dart';
import 'package:manna_field_sales/services/outbox.dart';
import 'package:manna_field_sales/services/pending_orders.dart';
import 'package:manna_field_sales/services/pending_punches.dart';
import 'package:manna_field_sales/services/stock_service.dart';
import 'package:manna_field_sales/services/sync_engine.dart';
import 'package:manna_field_sales/services/trip_points.dart';

/// Builds the REST path for an ERPNext doctype. Private to this library —
/// only [Api] ever needs it.
String _res(String doctype) => '/api/resource/${Uri.encodeComponent(doctype)}';

/// Cache keys for the lists a rep opens in the field.
///
/// Every one of these used to fail with a raw Dio exception the moment the
/// signal went, on screens whose whole job is to show what already happened —
/// visits made, orders placed, leave taken. None of that needs a network to be
/// worth reading, so all of it is served from the last sync when there is no
/// connection. Screens quote [OfflineCache.ageLabel] so nobody mistakes an old
/// figure for a current one.
///
/// Keyed per rep, because handsets get shared.
class CacheKeys {
  static String get _me => Session.I.salesPerson ?? 'all';

  static String get customers => 'customers:$_me';

  // Kept across the cache clear every write makes — see
  // OfflineCache.sessionPrefix.
  static String openVisit(String? rep) =>
      '${OfflineCache.sessionPrefix}openVisit:$rep';
  static String attendance(String rep, String day) =>
      '${OfflineCache.sessionPrefix}attendance:$rep:$day';
  static String get leads => 'leads:$_me';
  static String get visits => 'visits:$_me';
  static String get orders => 'orders:$_me';
  static String get collections => 'collections:$_me';
  static String get trips => 'trips:$_me';
  static String get leaves => 'leaves:$_me';
  static String get leaveBalance => 'leaveBalance:$_me';
  static String get items => 'items';

  /// Stock is composed from the warehouse read, the weights, and the item
  /// list, so it is only as fresh as its stalest part.
  static List<String> get minimumStock =>
      [kStockBinsKey, kStockWeightsKey, items];
}

/// Outcome of a silent authentication attempt.
enum AuthState {
  /// Authenticated — carry on.
  ok,

  /// The server rejected the credentials (password changed, user disabled,
  /// no Sales Person link). The only outcome that justifies the login form.
  rejected,

  /// The server could not be reached. The credentials may well be fine, so
  /// this is a reason to wait and retry — never to sign the rep out.
  unreachable,
}

class Api {
  static Future<bool> testAuth() async {
    final r = await Session.I.dio.get('/api/method/frappe.auth.get_logged_user');
    final u = (r.data is Map) ? r.data['message'] : null;
    return r.statusCode == 200 && u is String && u.isNotEmpty && u != 'Guest';
  }

  // ---------------------------------------------------------------- auth ---
  //
  // Reps used to be logged out whenever Frappe expired the `sid` cookie
  // (6 hours by default). Auth now prefers an API key/secret pair, which
  // Frappe never expires, and falls back to a silent password re-login for
  // accounts that cannot mint one. Either way the login screen only ever
  // reappears if the credentials are genuinely rejected.

  /// Interactive login. Establishes a session, remembers the credentials, then
  /// tries to upgrade to a permanent token.
  static Future<void> login(String email, String password) async {
    _forgetUser();
    await _passwordLogin(email, password);
    await AuthStore.saveLogin(
        baseUrl: Session.I.baseUrl, email: email, password: password);
    await provisionToken(email);
  }

  /// True when we hold something we can authenticate with, so the rep should
  /// not be asked to type anything. False only before the first login and
  /// after an explicit logout.
  static Future<bool> get canResume async {
    final c = await AuthStore.load();
    return c.hasToken || c.canReauth;
  }

  /// Restore the last session at app start without prompting the rep.
  static Future<AuthState> restore() async {
    final c = await AuthStore.load();
    if (!c.hasToken && !c.canReauth) return AuthState.rejected;
    if (c.baseUrl.isNotEmpty) Session.I.baseUrl = c.baseUrl;
    Session.I.email = c.email;
    Session.I.sid = c.sid;
    Session.I.apiKey = c.apiKey;
    Session.I.apiSecret = c.apiSecret;
    Session.I.init();
    attachAutoReauth();
    try {
      if (!Session.I.hasToken && c.sid.isNotEmpty) await fetchCsrf();
      // A stale sid is repaired by the interceptor mid-flight, so this usually
      // succeeds on the first try even after days of idle.
      if (await testAuth()) return AuthState.ok;
    } on DioException {
      return AuthState.unreachable;
    }
    if (!c.canReauth) return AuthState.rejected;
    return _authenticate(c.email, c.password);
  }

  /// Lets the Dio interceptor recover from an expired credential on its own.
  static void attachAutoReauth() {
    Session.I.reauthenticate = _reauthenticate;
  }

  /// Password login that reports *why* it failed, so callers can tell a flat
  /// network apart from a credential the server actually refused.
  static Future<AuthState> _authenticate(String email, String password) async {
    try {
      await _passwordLogin(email, password);
      return AuthState.ok;
    } on DioException {
      return AuthState.unreachable;
    } catch (_) {
      return AuthState.rejected;
    }
  }

  /// Silent re-authentication. Never shows UI, never throws.
  static Future<bool> _reauthenticate() async {
    final email = Session.I.email;
    final password = await AuthStore.password();
    if (email.isEmpty || password.isEmpty) return false;
    return await _authenticate(email, password) == AuthState.ok;
  }

  // Log in with email + password. Captures the session cookie (sid) returned
  // by Frappe, then fetches a CSRF token so writes are allowed.
  static Future<void> _passwordLogin(String email, String password) async {
    // Getting here means any token we held was rejected; drop it so the
    // request below (and everything after) authenticates by cookie.
    Session.I.clearAuth();
    await AuthStore.clearToken();
    final r = await Session.I.dio.post(
      '/api/method/login',
      data: {'usr': email, 'pwd': password},
      options: Options(
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: true,
          maxRedirects: 5,
          validateStatus: (s) => s != null && s < 500),
    );
    if (r.statusCode != 200) {
      throw Exception('Invalid email or password.');
    }
    // Extract sid from the Set-Cookie header(s).
    final setCookies = r.headers.map['set-cookie'] ?? const <String>[];
    String sid = '';
    for (final c in setCookies) {
      final m = RegExp(r'sid=([^;]+)').firstMatch(c);
      if (m != null) sid = m.group(1) ?? '';
    }
    if (sid.isEmpty || sid == 'Guest') {
      throw Exception('Invalid email or password.');
    }
    Session.I.sid = sid;
    Session.I.email = email;
    await AuthStore.saveSid(sid);
    await fetchCsrf();
  }

  /// Best effort upgrade from cookie auth to a permanent API token.
  ///
  /// Frappe's stock `generate_keys` is System Manager only, so managers and
  /// admins get a token while ordinary reps quietly stay on the cookie +
  /// silent-re-login path. To give reps tokens too, expose a whitelisted
  /// server method that calls `generate_keys` on the caller's own user and
  /// point [_tokenMethod] at it.
  static const _tokenMethod =
      '/api/method/frappe.core.doctype.user.user.generate_keys';

  static Future<bool> provisionToken(String email) async {
    if (Session.I.hasToken) return true;
    try {
      final r = await Session.I.dio.post(_tokenMethod,
          data: {'user': email},
          options: Options(contentType: Headers.formUrlEncodedContentType));
      final m = (r.data is Map) ? r.data['message'] : null;
      final secret = (m is Map) ? '${m['api_secret'] ?? ''}' : '';
      if (secret.isEmpty) return false;
      final key = await _fetchApiKey(email);
      if (key.isEmpty) return false;
      Session.I.apiKey = key;
      Session.I.apiSecret = secret;
      await AuthStore.saveToken(key, secret);
      return true;
    } catch (_) {
      return false;
    }
  }

  // generate_keys returns only the secret; the key itself lives on the User.
  static Future<String> _fetchApiKey(String email) async {
    final r = await Session.I.dio.get(
        '${_res('User')}/${Uri.encodeComponent(email)}',
        queryParameters: {'fields': '["api_key"]'});
    final d = (r.data is Map) ? r.data['data'] : null;
    return (d is Map) ? '${d['api_key'] ?? ''}' : '';
  }

  // Best-effort CSRF token retrieval. Frappe embeds it in the desk boot.
  static Future<void> fetchCsrf() async {
    try {
      // noRetry: fetchCsrf runs inside the re-auth flow itself.
      final r = await Session.I.dio.get('/app',
          options: Session.noRetry.copyWith(
              responseType: ResponseType.plain,
              validateStatus: (s) => s != null && s < 500));
      final html = '${r.data}';
      final m = RegExp(r'"csrf_token":\s*"([0-9a-zA-Z]+)"').firstMatch(html) ??
          RegExp(r'csrf_token\s*=\s*"([0-9a-zA-Z]+)"').firstMatch(html);
      Session.I.csrfToken = m?.group(1) ?? '';
    } catch (_) {
      Session.I.csrfToken = '';
    }
  }

  static Future<void> logout() async {
    // While the session still works: this phone stops ringing for this login.
    await PushService.forgetThisPhone();
    _forgetUser();
    Session.I.reauthenticate = null;
    try {
      await Session.I.dio.get('/api/method/logout');
    } catch (_) {}
    Session.I.clearAuth();
    await AuthStore.clear();
    // Handsets get shared and reassigned. Cached customers and unsent orders
    // belong to whoever was signed in, so they go with the session rather than
    // sitting there for the next person.
    await OfflineCache.clear(signOut: true);
    await NetCache.clear();
    await PendingOrders.clear();
    // The home screen has already asked the rep before getting here — see
    // HomeDashboard._logout. Sent under the next login they would be filed
    // against the wrong person, or refused.
    await PendingPunches.clear();
    // And the rest of the field work, for the same reason (11 Nov 2026).
    await Outbox.clear();
    Session.I.offlineStart = false;
  }

  // ------------------------------------------------- opening with no signal --
  //
  // A rep who opens the app in a dead zone used to sit on the splash until a
  // signal came, so the one thing they had come to do — punch in — could not
  // even be reached. Who they are does not change between launches, so the
  // last identity the server confirmed is kept on the phone and an app that
  // cannot reach the server opens on it.
  //
  // Kept with the offline cache, so it inherits that cache's rules: wiped on
  // sign-out, and not used once it is more than a week old. Nothing is
  // widened by it — it is exactly what the server last said this login may
  // see — and the moment a signal returns [recoverAfterOfflineStart] asks the
  // server again before anything queued is sent.

  static String get _identityKey =>
      '${OfflineCache.sessionPrefix}identity:${Session.I.email}';

  /// Remembers who this login resolved to. Called after every successful
  /// sign-in or restore.
  static Future<void> rememberIdentity() => OfflineCache.write(_identityKey, {
        'sales_person': Session.I.salesPerson,
        'sales_person_label': Session.I.salesPersonLabel,
        'company': Session.I.company,
        'team_manager': Session.I.teamManager,
        'unit_peers': Session.I.unitPeers,
        'managed_team': Session.I.managedTeam,
        'managed_team_company': Session.I.managedTeamCompany,
        'team_reps': Session.I.teamReps,
        'is_gm': Session.I.isGM,
        'is_hr': Session.I.isHR,
        'is_production_manager': Session.I.isProductionManager,
        'production_company': Session.I.productionCompany,
        'is_stock_manager': Session.I.isStockManager,
      });

  /// Puts the last confirmed identity back, for an app opened with no signal.
  /// False when there is none to use, and the splash keeps waiting.
  static Future<bool> restoreIdentityOffline() async {
    if (Session.I.email.isEmpty) return false;
    final c = await OfflineCache.peek<Map<String, dynamic>>(
        _identityKey, decodeDoc);
    final d = c?.value;
    if (d == null || d.isEmpty) return false;
    String? s(String k) => d[k] == null ? null : '${d[k]}';
    List<String> l(String k) =>
        (d[k] as List? ?? const []).map((e) => '$e').toList();
    Session.I
      ..salesPerson = s('sales_person')
      ..salesPersonLabel = s('sales_person_label')
      ..company = s('company')
      ..teamManager = s('team_manager')
      ..unitPeers = l('unit_peers')
      ..managedTeam = s('managed_team')
      ..managedTeamCompany = s('managed_team_company')
      ..teamReps = l('team_reps')
      ..isGM = d['is_gm'] == true
      ..isHR = d['is_hr'] == true
      ..isProductionManager = d['is_production_manager'] == true
      ..productionCompany = s('production_company')
      ..isStockManager = d['is_stock_manager'] == true
      ..offlineStart = true;
    return true;
  }

  /// Once a signal returns to an app opened without one: checks the saved
  /// sign-in still works, re-reads who this login is, and only then reports
  /// ready. Nothing queued is sent before this says true.
  ///
  /// The CSRF token is the part that would otherwise bite. A cookie session
  /// needs one for every write and it could not be fetched offline, so the
  /// first queued punch would have been refused by the server for a reason
  /// that has nothing to do with the punch.
  static Future<bool> recoverAfterOfflineStart() async {
    if (!Session.I.offlineStart) return true;
    try {
      // Sign-in first. A sid that expired while offline is repaired by the
      // interceptor's silent re-login, which fetches its own CSRF token;
      // asking for the token first, on the dead sid, could fail and stop
      // here before that re-login was ever given the chance.
      if (!await testAuth()) return false;
      if (!Session.I.hasToken && Session.I.csrfToken.isEmpty) {
        await fetchCsrf();
        if (Session.I.csrfToken.isEmpty) return false;
      }
      await Future.wait([resolveMySalesPerson(), resolveManagerContext()]);
      await rememberIdentity();
      Session.I.offlineStart = false;
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> _list(String doctype,
      {required String fields,
        String? filters,
        String orderBy = 'creation desc',
        int limit = 0}) async {
    final qp = <String, dynamic>{
      'fields': fields,
      'order_by': orderBy,
      'limit_page_length': limit,
    };
    if (filters != null) qp['filters'] = filters;
    final r = await Session.I.dio.get(_res(doctype), queryParameters: qp);
    final data = (r.data is Map) ? r.data['data'] : null;
    if (data is List) return data.cast<Map<String, dynamic>>();
    throw Exception(_frappeError(r));
  }

  /// Asks the backend whether this build is still allowed to write.
  ///
  /// Answers [VersionVerdict.unknown] on any failure — a missing settings row,
  /// no permission, no signal — because a rep in a shop must not be locked out
  /// of the app by a settings lookup. See `app_version.dart` for why the gate
  /// only ever closes on a definite answer.
  static Future<VersionGate> appVersionGate() async {
    try {
      final r = await Session.I.dio
          .get('${_res('Manna App Settings')}/Manna App Settings');
      final d = (r.data is Map) ? r.data['data'] : null;
      if (d is! Map) return const VersionGate(VersionVerdict.unknown);
      return checkVersion(kAppVersion, d['minimum_app_version'],
          messageRaw: d['update_message']);
    } catch (_) {
      return const VersionGate(VersionVerdict.unknown);
    }
  }

  /// `Manna App Settings.pick_lists_since`: the first order date the pick list
  /// shows (13 Nov 2026). '' when it is not set or cannot be read - the page
  /// then shows every order, as before, and manna_pick_list_submit still
  /// refuses an old one.
  static Future<String> pickListsSince() async {
    try {
      final r = await Session.I.dio
          .get('${_res('Manna App Settings')}/Manna App Settings');
      final d = (r.data is Map) ? r.data['data'] : null;
      final v = d is Map ? '${d['pick_lists_since'] ?? ''}'.trim() : '';
      return v == 'null' ? '' : v;
    } catch (_) {
      return '';
    }
  }

  /// A read that falls back to the last sync when the network is down.
  ///
  /// For lists a rep needs to *look at* — what they visited, what they
  /// ordered, what leave they have left. None of it changes the world, so
  /// serving yesterday's copy beats an error screen. Anything that writes goes
  /// straight to the server, always.
  static Future<List<Map<String, dynamic>>> _cachedRows(
          String key, Future<List<Map<String, dynamic>>> Function() fetch) =>
      OfflineCache.read<List<Map<String, dynamic>>>(key, fetch,
              decode: decodeRows)
          .then((c) => c.value);

  static Future<int> getCount(String doctype, String filters) async {
    final r = await Session.I.dio.get('/api/method/frappe.client.get_count',
        queryParameters: {'doctype': doctype, 'filters': filters});
    final m = r.data is Map ? r.data['message'] : null;
    return (m is num) ? m.toInt() : 0;
  }

  static Future<List<Map<String, dynamic>>> getCustomers() async =>
      (await getCustomersCached()).value;

  /// The rep's customers, falling back to the last synced copy when the
  /// network is down.
  ///
  /// A rep standing in a shop needs the phone number, the route and the
  /// outstanding balance whether or not there is signal, and none of those
  /// move much between visits. The result carries when it was fetched so the
  /// list can say so — an outstanding balance quoted to a customer is exactly
  /// the sort of figure nobody should read off a stale screen unknowingly.
  /// The customer list as last synced, straight off the phone, or null when
  /// there is none worth showing.
  ///
  /// For a screen to draw *while* [getCustomersCached] is still fetching. Six
  /// hundred rows over a rural connection take long enough that reps called
  /// the screen "stuck"; the copy from their last visit is on the phone the
  /// whole time and is what they would have been shown had the signal dropped.
  /// Callers must still run the live read and replace this when it lands —
  /// and say the copy is being refreshed, so nobody quotes a balance off it
  /// thinking it is live.
  static Future<Cached<List<Map<String, dynamic>>>?> peekCustomers() async {
    final c = await OfflineCache.peek<List<Map<String, dynamic>>>(
        CacheKeys.customers, decodeRows);
    if (c != null) await LocalCaptures.overlay('Customer', c.value);
    return c;
  }

  static Future<Cached<List<Map<String, dynamic>>>> getCustomersCached() {
    // `custom_assigned_reps` is a Link to Sales Person now, holding a bare
    // name. It used to be free text wrapped in pipes — "|Subhash|" — matched
    // with a LIKE. That match cannot succeed against a Link value, so the
    // customer list came back empty for every rep.
    // In a pooled unit this is every rep in the unit, not just this one — see
    // core/visibility.dart. Ownership is untouched; only the filter widens.
    return OfflineCache.read<List<Map<String, dynamic>>>(
      CacheKeys.customers,
      () => _visibleRows(
          'Customer', kFieldCustomerOwner,
          // The outstanding fields come from `kOutstandingFields` rather than
          // being spelled out here, so a screen cannot end up fetching three
          // of SAP's four aging buckets and quietly showing the fourth as
          // zero — which would read as "nothing is that old".
          fields: jsonEncode([
            'name',
            'customer_name',
            'customer_group',
            'territory',
            'custom_sales_route',
            'custom_latitude',
            'custom_longitude',
            'custom_location_status',
            'custom_verified_latitude',
            'custom_verified_longitude',
            'custom_phone',
            // Lets this phone's own captures stand until the server has
            // them (services/local_captures.dart).
            'modified',
            // Whose it is: a manager's list holds the team's customers too.
            kFieldCustomerOwner,
            ...kOutstandingFields,
          ]),
          orderBy: 'customer_name asc'),
      decode: decodeRows,
    ).then((c) async {
      await LocalCaptures.overlay('Customer', c.value);
      return c;
    });
  }

  /// Sets who a customer belongs to. UAE only (see `core/visibility.dart`) —
  /// callers must check `canAssignOwner` first; this does not re-check it.
  /// Any pool member may assign any pool member, including themselves, which
  /// is what lets a freshly imported, unowned customer be claimed by
  /// whoever gets to it first.
  static Future<void> _assignCustomerOwnerNow(String customerName, String rep) async {
    await _put('Customer', customerName, {kFieldCustomerOwner: rep});
    await OfflineCache.clear();
  }

  /// Who the server says is signed in. Asked once per sign-in and remembered:
  /// it was being fetched again on every screen that needed the rep's own
  /// Sales Person, and on a rural connection each of those is a full round
  /// trip spent learning something that cannot change until the next login.
  ///
  /// The in-flight future is what is memoised, not just the answer, so two
  /// callers starting together share one request. A failure clears it, so
  /// the next caller asks again rather than inheriting a dead answer.
  static Future<String?>? _loggedUserMemo;

  static Future<String?> _loggedUser() {
    return _loggedUserMemo ??= () async {
      try {
        final r =
        await Session.I.dio.get('/api/method/frappe.auth.get_logged_user');
        final m = (r.data is Map) ? r.data['message'] : null;
        final user = (m is String && m.isNotEmpty) ? m : null;
        if (user == null) _loggedUserMemo = null;
        return user;
      } catch (_) {
        _loggedUserMemo = null;
        return null;
      }
    }();
  }

  /// The signed-in rep's own Sales Person rows, remembered for the session for
  /// the same reason as [_loggedUser]. Cleared with it.
  static List<Map<String, dynamic>>? _mySalesPersons;

  /// Forgets who is signed in. Called whenever credentials change hands.
  static void _forgetUser() {
    _loggedUserMemo = null;
    _mySalesPersons = null;
  }

  static Future<List<Map<String, dynamic>>> getSalesPersons() async {
    final memo = _mySalesPersons;
    if (memo != null) return memo;
    final user = await _loggedUser();
    if (user == null) return [];
    final rows = await _list('Sales Person',
        fields: '["name","sales_person_name","custom_company",'
            '"custom_team_manager"]',
        filters: '[["is_group","=",0],["custom_user","=","$user"]]');
    _mySalesPersons = rows;
    return rows;
  }

  static Future<void> resolveMySalesPerson() async {
    final list = await getSalesPersons();
    if (list.isNotEmpty) {
      Session.I.salesPerson = list.first['name'] as String;
      Session.I.salesPersonLabel =
      (list.first['sales_person_name'] ?? list.first['name']) as String;
      Session.I.company = list.first['custom_company'] as String?;
      Session.I.teamManager = list.first['custom_team_manager'] as String?;
    } else {
      Session.I.salesPerson = null;
      Session.I.salesPersonLabel = null;
      Session.I.company = null;
      Session.I.teamManager = null;
    }
    await resolveVisibility();
  }

  /// Works out whose records this rep may see.
  ///
  /// Only a pooled unit needs the roster, so an Indian rep pays for nothing:
  /// they are their own pool and the call returns immediately. On any failure
  /// the pool stays as just this rep — visibility must never widen because a
  /// request did not come back.
  static Future<void> resolveVisibility() async {
    final me = Session.I.salesPerson;
    if (me == null || me.isEmpty) {
      Session.I.unitPeers = [];
      return;
    }
    Session.I.unitPeers = [me];
    if (!isPooledUnit(Session.I.company)) return;
    try {
      final rows = await _list('Sales Person',
          fields: '["name","$kFieldUnit","enabled","is_group"]',
          filters: '[["$kFieldUnit","=","${Session.I.company}"]]',
          orderBy: 'name asc');
      final peers = visibleReps(
          rows.map(VisPerson.fromRow).toList(), me);
      if (peers.isNotEmpty) Session.I.unitPeers = peers;
    } catch (_) {
      // Leave it at [me]. A pooled rep briefly seeing only their own is a
      // smaller problem than a failure that widens the list.
    }
  }

  /// The filter clause for "records this rep may see", by owner field, or
  /// null when there is nothing to scope by. Peers only — no widening for an
  /// unassigned record, because a route is never unassigned in the first
  /// place (it is named `<Rep> - <Place>`, one owner by construction), unlike
  /// a customer or lead. See [_visibleRows] for that case.
  static String? _visibleFilter(String field) {
    final peers = Session.I.visibleOwners;
    if (peers.isEmpty) return null;
    return peers.length == 1
        ? '["$field","=","${peers.first}"]'
        : '["$field","in",${_inList(peers)}]';
  }

  /// The territories this rep's unit covers — its root and everything under
  /// it. Empty when the unit has no configured root, or on any failure, which
  /// callers must read as "widen to nothing" rather than "widen to all".
  static Future<List<String>> _poolTerritories() async {
    final root = kUnitTerritoryRoot[Session.I.company ?? ''];
    if (root == null || root.isEmpty) return const [];
    try {
      final rows = await _list('Territory',
          fields: '["name","parent_territory"]', orderBy: 'name asc');
      return territorySubtree(
          rows.map(TerritoryNode.fromRow).toList(), root);
    } catch (_) {
      return const [];
    }
  }

  /// Records this rep may SEE, by owner field — the pool's own rows plus, in
  /// a pool, the unclaimed records ON THAT POOL'S OWN ROUTES. Empty when
  /// nothing can be scoped by, which callers must treat as "show nothing",
  /// never everyone.
  ///
  /// Two queries, not one: Frappe stores an omitted Link/Data field as SQL
  /// `NULL`, not `''` — verified live on 18 Aug 2026 by inserting a Customer
  /// with the field untouched and reading it back. `field IN (...)` can never
  /// match `NULL`, in any SQL, whatever is in the list — there is no way to
  /// fold "unassigned" into a single `in` filter. `is not set` is what
  /// actually catches it, and empty string too, which Frappe treats the same
  /// way there.
  ///
  /// **The second query is scoped by territory, and that scoping is the
  /// point.** Without it `is not set` answers with every unowned record in
  /// the company, so a UAE rep was shown India's unassigned customers and
  /// leads — exactly the cross-unit leak `visibleReps` exists to prevent,
  /// walked straight around by the widening that was meant to help.
  ///
  /// Territory rather than route, because the UAE parties were imported with
  /// no rep *and* no route: the territory is the only thing on such a record
  /// that says which side of the business it belongs to. A unit with no
  /// configured territory root widens to nothing rather than to everything.
  static Future<List<Map<String, dynamic>>> _visibleRows(
    String doctype,
    String field, {
    required String fields,
    String orderBy = 'creation desc',
  }) async {
    final peers = Session.I.visibleOwners;
    if (peers.isEmpty) return const [];

    final ownedFuture = _list(doctype,
        fields: fields,
        filters: peers.length == 1
            ? '[["$field","=","${peers.first}"]]'
            : '[["$field","in",${_inList(peers)}]]',
        orderBy: orderBy);

    if (!isPooledUnit(Session.I.company)) return ownedFuture;

    // The territory tree does not depend on the owned rows, so the two are
    // fetched together: a UAE rep was waiting three round trips in a row to
    // see their customer list, and this is one of them.
    final territoriesFuture = _poolTerritories();
    final owned = await ownedFuture;
    final territories = await territoriesFuture;
    if (territories.isEmpty) return owned;

    final unclaimed = await _list(doctype,
        fields: fields,
        filters: '[["$field","is","not set"],'
            '["$kFieldPartyTerritory","in",${_inList(territories)}]]',
        orderBy: orderBy);

    final seen = owned.map((r) => '${r['name']}').toSet();
    return [...owned, ...unclaimed.where((r) => !seen.contains('${r['name']}'))];
  }

  // -------- Manager context --------
  static Future<void> resolveManagerContext() async {
    Session.I.managedTeam = null;
    Session.I.managedTeamCompany = null;
    Session.I.teamReps = [];
    Session.I.isGM = false;
    Session.I.isHR = false;
    Session.I.isProductionManager = false;
    Session.I.isStockManager = false;
    Session.I.productionCompany = null;
    final user = await _loggedUser();
    if (user == null) return;
    try {
      final r = await Session.I.dio.get(_res('User') + '/$user',
          queryParameters: {
            'fields': '["custom_managed_team","custom_is_general_manager","custom_is_hr_manager","custom_is_production_manager","custom_is_stock_manager","custom_production_company"]'
          });
      final data = (r.data is Map && r.data['data'] is Map)
          ? r.data['data'] as Map
          : const {};
      final team = data['custom_managed_team'];
      Session.I.isGM = (data['custom_is_general_manager'] ?? 0) == 1;
      Session.I.isHR = (data['custom_is_hr_manager'] ?? 0) == 1;
      Session.I.isProductionManager =
          (data['custom_is_production_manager'] ?? 0) == 1;
      Session.I.isStockManager = (data['custom_is_stock_manager'] ?? 0) == 1;
      final pc = data['custom_production_company'];
      if (pc is String && pc.isNotEmpty) Session.I.productionCompany = pc;
      if (team is String && team.isNotEmpty) {
        Session.I.managedTeam = team;
        final reps = await _list('Sales Person',
            fields: '["name","custom_company"]',
            filters: '[["custom_team_manager","=","$team"]]',
            orderBy: 'name asc');
        Session.I.teamReps = reps.map((e) => e['name'] as String).toList();
        // Which unit this manager belongs to, taken from their own team rather
        // than from a hardcoded list that would go stale the first time a
        // manager moves. A manager who is also a Sales Person already has a
        // company of their own; this covers the ones who are not.
        for (final r in reps) {
          final c = r['custom_company'];
          if (c is String && c.isNotEmpty) {
            Session.I.managedTeamCompany = c;
            break;
          }
        }
      }
    } catch (_) {}
  }

  static String _inList(List<String> xs) =>
      '[${xs.map((e) => '"${e.replaceAll('"', '')}"').join(',')}]';

  // -------- Approvals (team-scoped) --------
  static Future<List<Map<String, dynamic>>> getPendingLeadOrderApprovals() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    return _list('Lead Order',
        fields:
        '["name","lead_name","sales_person","order_date","total_amount","status"]',
        filters:
        '[["status","=","Pending Approval"],["sales_person","in",${_inList(team)}]]',
        orderBy: 'creation desc');
  }

  static Future<List<Map<String, dynamic>>> getPendingLeadOrderPOs() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    return _list('Lead Order',
        fields:
        '["name","lead_name","sales_person","order_date","total_amount","status","po_number"]',
        filters:
        '[["status","=","PO Uploaded"],["sales_person","in",${_inList(team)}]]',
        orderBy: 'creation desc');
  }

  /// Orders waiting on this manager.
  ///
  /// Reps no longer scan a signed purchase order, so an order lands here the
  /// moment it is raised. `PO Uploaded - Pending Approval` is still matched so
  /// that anything raised under the old flow, before the scan step was removed,
  /// does not get stranded in a queue nobody reads.
  static Future<List<Map<String, dynamic>>> getPendingSalesOrderPOs() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    const waiting =
        '["Pending Approval","Pending Rate Approval","PO Uploaded - Pending Approval","Pending Final Approval"]';
    return _list('Sales Order',
        fields:
        '["name","customer","custom_sales_person","grand_total","custom_po_status","custom_po_number"]',
        filters:
        '[["custom_po_status","in",$waiting],["custom_sales_person","in",${_inList(team)}]]',
        orderBy: 'creation desc');
  }

  /// Every order this manager's team raised in a date range, whatever its
  /// state.
  ///
  /// The approvals queue only ever shows work outstanding, so an order used to
  /// vanish the moment it was approved and there was nowhere to see what had
  /// happened to it. This is that view: decided and undecided together, with
  /// the production status the factory has since put on it.
  /// Every order the team raised in a week — against customers and leads.
  ///
  /// Lead orders were missing here, and this is the screen a manager actually
  /// uses to approve: they only appeared in the general approvals inbox, so a
  /// lead order sat waiting where nobody was looking for it.
  ///
  /// Mapped onto the Sales Order shape, because the card and the "waiting on
  /// you" count both read `custom_po_status`. A Lead Order's `status` carries
  /// the same three states under different names.
  static Future<List<Map<String, dynamic>>> getTeamOrders({
    required String from,
    required String to,
  }) async {
    final team = Session.I.teamReps;
    if (team.isEmpty) return [];

    const base = '"name","customer","custom_sales_person","grand_total",'
        '"transaction_date","delivery_date","custom_po_status",'
        '"custom_rate_approved","custom_production_status",'
        '"custom_production_finish_date","custom_proforma_status",'
        '"custom_combined_order","custom_sap_sales_order",'
        '"custom_sap_sales_order_status","custom_sap_invoice",'
        // The SAP chips on every card read these three (core/sap_sent.dart),
        // so they stay in the read that leaves the track's fields out.
        '"custom_mt_sales_order","custom_gm_approved_by",'
        '"custom_sap_order_status"';
    final results = await Future.wait([
      _withTrackFields(
          (extra) => _list('Sales Order',
              fields: '[$base$extra]',
              filters: '[["custom_sales_person","in",${_inList(team)}],'
                  '["transaction_date",">=","$from"],'
                  '["transaction_date","<=","$to"]]',
              orderBy: 'transaction_date desc')),
      // A lead order failing must not cost the manager their Sales Orders.
      _list('Lead Order',
          fields: '["name","lead","lead_name","sales_person","total_amount",'
              '"order_date","delivery_date","status","custom_rate_approved"]',
          filters: '[["sales_person","in",${_inList(team)}],'
              '["order_date",">=","$from"],'
              '["order_date","<=","$to"]]',
          orderBy: 'order_date desc').catchError(
          (_) => <Map<String, dynamic>>[]),
    ]);

    final rows = <Map<String, dynamic>>[...results[0]];
    for (final l in results[1]) {
      final status = '${l['status'] ?? ''}';
      rows.add({
        ...l,
        'is_lead': true,
        'customer': l['lead_name'] ?? l['lead'],
        'custom_sales_person': l['sales_person'],
        'grand_total': l['total_amount'],
        'transaction_date': l['order_date'],
        // `orderApproved` reads this exact string, and it is what decides
        // whether the card counts as still waiting on the manager.
        'custom_po_status': status == 'Approved'
            ? 'PO Approved - Ready for SAP'
            : status,
      });
    }
    rows.sort((a, b) => '${b['transaction_date'] ?? ''}'
        .compareTo('${a['transaction_date'] ?? ''}'));
    return rows;
  }

  /// Orders changed in the last week, for telling a sales manager or the GM
  /// which reached SAP (26 Nov 2026; `sapSentNews`). The team's for a
  /// manager, every one for the GM; a manager whose team is unknown reads
  /// nothing, never everyone. The sync's write-back of the SAP number is a
  /// change, so a week of `modified` holds every order that could be news.
  static Future<List<Map<String, dynamic>>> getSentToSapCandidates() async {
    final gm = Session.I.isGM;
    final team = Session.I.teamReps;
    if (!gm && team.isEmpty) return [];
    final since = DateTime.now().subtract(const Duration(days: 7));
    final day = since.toIso8601String().substring(0, 10);
    return _list('Sales Order',
        fields: '["name","customer","customer_name","custom_sales_person",'
            '"custom_po_status","custom_gm_approved_by",'
            '"custom_mt_sales_order","custom_sap_sales_order"]',
        filters: '[["modified",">=","$day 00:00:00"],["docstatus","<",2]'
            '${gm ? '' : ',["custom_sales_person","in",${_inList(team)}]'}]',
        orderBy: 'modified desc',
        limit: 500);
  }

  /// Every order waiting on this manager, of either kind and from any week.
  ///
  /// The manager workspace's home summarises this. Team Orders shows a week
  /// at a time, so an order left from three weeks ago would otherwise only be
  /// found by somebody scrolling back for it. Shaped like [getTeamOrders].
  static Future<List<Map<String, dynamic>>> getTeamWaitingOrders() async {
    final team = Session.I.teamReps;
    if (team.isEmpty) return [];
    const waiting =
        '["Pending Approval","Pending Rate Approval","PO Uploaded - Pending Approval","Pending Final Approval"]';
    final results = await Future.wait([
      _list('Sales Order',
          fields: '["name","customer","custom_sales_person","grand_total",'
              '"transaction_date","custom_po_status","custom_sap_sales_order",'
              '"custom_sap_sales_order_status","creation",'
              '"custom_mt_sales_order","custom_gm_approved_by"]',
          filters: '[["custom_po_status","in",$waiting],'
              '["custom_sales_person","in",${_inList(team)}],'
              '["docstatus","<",2]]',
          orderBy: 'creation asc'),
      _list('Lead Order',
          fields: '["name","lead","lead_name","sales_person","total_amount",'
              '"order_date","status","creation"]',
          filters: '[["status","=","Pending Approval"],'
              '["sales_person","in",${_inList(team)}]]',
          orderBy: 'creation asc').catchError((_) => <Map<String, dynamic>>[]),
    ]);
    final rows = <Map<String, dynamic>>[
      // Cancelled in SAP is nobody's decision any more, whatever the status.
      for (final r in results[0])
        if (!cancelledInSap(SapOrderState.fromOrder(r))) r,
      for (final l in results[1])
        {
          ...l,
          'is_lead': true,
          'customer': l['lead_name'] ?? l['lead'],
          'custom_sales_person': l['sales_person'],
          'grand_total': l['total_amount'],
          'transaction_date': l['order_date'],
          'custom_po_status': l['status'],
        },
    ];
    rows.sort((a, b) =>
        '${a['creation'] ?? ''}'.compareTo('${b['creation'] ?? ''}'));
    return rows;
  }

  /// Takes back a rejection, returning the order to `Pending Approval`.
  ///
  /// Checked as stored, as the dashboard's `undoOrderRejection` does: an Undo
  /// left on screen after the order moved on — resubmitted, or sent to the
  /// GM — must not pull it back.
  static Future<void> _undoOrderRejectionNow(String name) async {
    final stored = await getOrder(name);
    if ('${stored['custom_po_status'] ?? ''}' != 'Rejected') {
      throw Exception('This order is no longer rejected. Refresh to see '
          'where it is now.');
    }
    await _put('Sales Order', name,
        {'custom_po_status': 'Pending Approval', 'custom_rate_approved': 0});
  }

  /// The team's customers, for the manager's Customers tab.
  static Future<List<Map<String, dynamic>>> getTeamCustomers() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    return _list('Customer',
        fields: jsonEncode([
          'name',
          'customer_name',
          kFieldCustomerOwner,
          'custom_sales_route',
          'custom_gstin',
          'custom_phone',
          'custom_location_status',
          ...kOutstandingFields,
        ]),
        filters: '[["$kFieldCustomerOwner","in",${_inList(team)}],'
            '["disabled","=",0]]',
        orderBy: 'customer_name asc');
  }

  /// The team's leads, for the manager's Customers tab.
  static Future<List<Map<String, dynamic>>> getTeamLeads() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    return _list('Lead',
        fields: '["name","lead_name","company_name","$kFieldLeadOwner",'
            '"custom_sales_route","city","mobile_no","custom_location_status",'
            '"customer","custom_latitude","custom_longitude",'
            '"custom_verified_latitude","custom_verified_longitude"]',
        filters: '[["$kFieldLeadOwner","in",${_inList(team)}]]',
        orderBy: 'modified desc',
        limit: 500);
  }

  /// Puts a customer or a lead on a sales route — the dashboard's
  /// `assignRoute`.
  static Future<void> _assignRouteNow(
      {required bool lead, required String name, required String route}) async {
    await _put(lead ? 'Lead' : 'Customer', name, {'custom_sales_route': route});
    await OfflineCache.clear();
  }

  // `getPendingProformaReleases` went on 26 Sep 2026 with the sales manager's
  // proforma release: a proforma held on credit now unlocks when the GM
  // approves the order (shared/fixtures/proforma_release.json).

  static Future<List<Map<String, dynamic>>> getPendingLocationVerifications() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    return _list('Customer',
        fields:
        '["name","customer_name","custom_location_captured_by","custom_latitude","custom_longitude","custom_banner_photo"]',
        filters:
        '[["custom_location_status","=","Pending Verification"],["custom_location_captured_by","in",${_inList(team)}]]',
        orderBy: 'modified desc');
  }

  static Future<void> _put(String doctype, String name,
      Map<String, dynamic> body) async {
    final r =
    await Session.I.dio.put(_res(doctype) + '/$name', data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  /// Turns a lead into a customer at the moment its first order is approved.
  ///
  /// This is the point the business already treats as conversion — a lead
  /// becomes a customer when it is first invoiced, and approval is what makes
  /// the invoice inevitable. Doing it here rather than at order-taking keeps
  /// unapproved prospects out of the customer master entirely.
  ///
  /// The customer this same lead became already is reused first (3 Dec 2026),
  /// found by the `lead_name` both apps write on it: a lead with two lead
  /// orders and no GSTIN would otherwise become two customers, and an approval
  /// tried again after its Sales Order was refused would make one more each
  /// time.
  ///
  /// GSTIN is the join key after that, when there is one. Accounts will create
  /// the same party in SAP by hand afterwards, and the eventual sync matches
  /// ERPNext to SAP on the GST number — so two customers sharing one GSTIN
  /// would make that match ambiguous. An existing customer with the same GSTIN
  /// is therefore reused rather than duplicated.
  ///
  /// A lead with no GSTIN (allowed since 3 Dec 2026) skips that lookup: a
  /// filter on a blank GSTIN would hand back whichever unregistered customer
  /// came first and file this order under a stranger.
  ///
  /// [lead] is the Lead when the caller has read and checked it already. What
  /// a new customer carries is `customerFromLead`
  /// (shared/fixtures/lead_conversion.json).
  ///
  /// Returns the customer's name.
  static Future<String> _convertLeadToCustomerNow(String leadName,
      {Map<String, dynamic>? lead}) async {
    final doc = lead ?? await _convertibleLead(leadName);

    var existing = await _list('Customer',
        fields: '["name"]',
        filters: '[["lead_name","=","$leadName"]]',
        limit: 1);
    final gstin = leadGstin(doc['custom_gstin']);
    if (existing.isEmpty && gstin.isNotEmpty) {
      existing = await _list('Customer',
          fields: '["name"]',
          filters: '[["custom_gstin","=","$gstin"]]',
          limit: 1);
    }
    if (existing.isNotEmpty) {
      await _put('Lead', leadName, {'status': 'Converted'});
      return '${existing.first['name']}';
    }

    // customer_group is mandatory and the lead has none, so fall back to
    // whatever the site's first group is rather than failing the conversion.
    String? group;
    try {
      final groups = await getCustomerGroups();
      if (groups.isNotEmpty) group = groups.first;
    } catch (_) {}

    final r = await Session.I.dio.post(_res('Customer'),
        data: customerFromLead(leadName, doc,
            approverRep: Session.I.salesPerson, customerGroup: group));
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
    final created = '${r.data['data']['name']}';
    await _put('Lead', leadName, {'status': 'Converted'});
    return created;
  }

  /// The lead, refused when an invoice could not be made out to it.
  static Future<Map<String, dynamic>> _convertibleLead(String leadName) async {
    final lead = await getLeadDoc(leadName);
    final missing = missingLeadDetails(lead);
    if (missing.isNotEmpty) {
      throw Exception(
          'Lead is missing ${missing.join(', ')} — cannot convert.');
    }
    return lead;
  }

  /// Approves a lead order: converts the lead, then raises the real Sales Order.
  ///
  /// The third step is the one that was missing. A Lead Order is an app-only
  /// record — the production dashboard reads Sales Orders and nothing else — so
  /// an approved lead order used to be a dead end: the lead became a customer,
  /// the order said Approved, and the factory never heard about it. Approval
  /// now produces the Sales Order that carries the work to the floor.
  ///
  /// The sequence is deliberate. Everything that can refuse is asked first,
  /// the unit included (3 Dec 2026): an order with no unit never reaches SAP,
  /// and refusing it once the customer was made would leave that customer
  /// behind. Convert next, because a Sales Order needs a customer to belong
  /// to; raise the order then; mark the lead order approved last, so its
  /// status is only ever set once there is something real behind it. A
  /// failure part-way leaves the lead order pending and re-approvable — which
  /// is recoverable, unlike an order marked approved with nothing downstream —
  /// and approving it again finds the customer the first attempt made.
  ///
  /// The Sales Order is asked for approved and may be held by the server (see
  /// [_salesOrderFromLeadOrder]). What comes back is what the Manager is told:
  /// the customer, the order, and whether it waits for approval and why.
  static Future<Map<String, dynamic>?> _approveLeadOrderNow(
      String name, bool approve) async {
    if (!approve) {
      await _put('Lead Order', name, {'status': 'Rejected'});
      return null;
    }

    final doc = await getLeadOrder(name);
    // Asked of the stored order: a second approval raises a second Sales
    // Order, and the screen that offered it may be stale or on another device.
    if (orderSignedOff(doc, isLead: true)) {
      throw Exception('This lead order is already approved. Refresh to see '
          'where it is now.');
    }
    final leadName = '${doc['lead'] ?? ''}'.trim();
    // Approving one with no lead used to mark it approved with nothing behind
    // it; the dashboard could not approve it at all. Both refuse it now.
    if (!_isSet(leadName)) {
      throw Exception('Not approved - this lead order names no lead, so there '
          'is no one to make a customer of. Nothing was made.');
    }
    final lead = await _convertibleLead(leadName);

    // The rep's unit, as on every order the rep raises; else the approver's
    // own, which for a manager who is no Sales Person is their team's.
    final rep = '${doc['sales_person'] ?? ''}'.trim();
    Object? repUnit;
    if (_isSet(rep)) {
      final row = await _list('Sales Person',
          fields: '["custom_company"]',
          filters: '[["name","=","$rep"]]',
          limit: 1);
      if (row.isNotEmpty) repUnit = row.first['custom_company'];
    }
    final unit = leadOrderUnit(
        repUnit, leadOrderUnit(Session.I.company, Session.I.managedTeamCompany));
    if (unit == null) {
      throw Exception('Not approved - this order could not reach SAP: neither '
          'the rep nor you belong to a unit. Ask the office to set the '
          "rep's unit, then approve again.");
    }

    // Asked before the customer exists, so a lead order with nothing to raise
    // is refused while there is nothing to undo. Until 3 Dec 2026 the phone
    // made the customer and marked the lead order approved with no order.
    if (salesOrderFromLeadOrder(doc,
            customer: '',
            unit: unit,
            approverRep: Session.I.salesPerson,
            today: today(),
            now: nowStamp()) ==
        null) {
      throw Exception('Not approved - no line on this lead order has both an '
          'item and a quantity, so there is no order to raise. Nothing was '
          'made.');
    }

    final customer = await _convertLeadToCustomerNow(leadName, lead: lead);
    final raised = await _salesOrderFromLeadOrder(doc, customer, unit);
    final held = raised?.held ?? false;

    await _put('Lead Order', name, {
      'status': 'Approved',
      'sales_order': ?raised?.name,
      'approval_remarks': 'Converted to customer $customer'
          '${raised == null ? '' : ', raised as ${raised.name}'}'
          '${held ? ', which waits for approval' : ''}',
    });
    return {
      'customer': customer,
      'sales_order': raised?.name,
      'held': held,
      'held_message': raised?.heldMessage,
    };
  }

  /// Raises the Sales Order behind an approved lead order, and reads back
  /// whether the server let it stand approved.
  ///
  /// Asked for approved, because the manager approving the lead order is the
  /// same decision they would make on a Sales Order — sending it back to their
  /// own queue would ask them to approve the same order twice. The server has
  /// the last word (manna_sap_ready_on_approval, 3 Dec 2026): an order PASS M
  /// would refuse is saved at 'Pending Approval' instead, in the Manager's
  /// queue where the sync does not look. For a customer this conversion has
  /// just made that is every order, until the office creates them in SAP and
  /// sets their Manna Treads code. So SAP is asked for the order only when it
  /// stayed approved, and a held one comes back with the server's reason.
  ///
  /// It carries what PASS M needs: the unit, and the per-family breakdown
  /// `Lead Order Item` holds as `Sales Order Item` does, so the order reaches
  /// production knowing it is 12 rolls and 3 loose belts, not a quantity of
  /// 12.75 (`salesOrderFromLeadOrder`, shared/fixtures/lead_conversion.json).
  /// Null when no line is left to raise.
  static Future<({String name, bool held, String? heldMessage})?>
      _salesOrderFromLeadOrder(
          Map<String, dynamic> leadOrder, String customer, String unit) async {
    final body = salesOrderFromLeadOrder(leadOrder,
        customer: customer,
        unit: unit,
        approverRep: Session.I.salesPerson,
        // The live day, not today(): ERPNext dates the order the day it lands,
        // and an approval kept with no signal and sent a day later would
        // otherwise ask for delivery before it, and be refused after the
        // customer was made.
        today: ServerClock.I.liveNow().toIso8601String().substring(0, 10),
        now: nowStamp());
    // An order with no usable lines would create an empty Sales Order that
    // production could do nothing with.
    if (body == null) return null;

    final r = await Session.I.dio.post(_res('Sales Order'), data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
    final saved = _map(r.data is Map ? r.data['data'] : null);
    final created = '${saved['name']}';
    if (heldByServer(saved['custom_po_status'])) {
      return (
        name: created,
        held: true,
        heldMessage: _serverSaid(r) ?? kLeadOrderHeldFallback,
      );
    }
    // Still approved, so it goes to SAP exactly as an approved order does —
    // see approveSalesOrderPO.
    _askSapForApprovedOrder(created);
    return (name: created, held: false, heldMessage: null);
  }

  /// The text of the `_server_messages` a write that went through came back
  /// with, read as [_frappeError] reads them; null when it has none to read.
  static String? _serverSaid(Response r) {
    final d = r.data;
    if (d is! Map || d['_server_messages'] == null) return null;
    final said = _frappeError(r).trim();
    // _frappeError's own last resort when the messages would not parse.
    return said.isEmpty || said == 'HTTP ${r.statusCode}' ? null : said;
  }

  static Future<void> _approveLeadOrderPONow(String name, bool approve) => _put(
      'Lead Order',
      name,
      {'status': approve ? 'PO Approved - Ready for SAP' : 'Rejected'});

  /// The manager's decision on an order.
  ///
  /// Approving also stamps `custom_rate_approved`, which is what locks the
  /// manually typed rates on the rep's phone — approving an order *is*
  /// approving what it is being sold at.
  ///
  /// The approved value is still `PO Approved - Ready for SAP`. Nothing scans a
  /// purchase order any more, but that string is what the production dashboard,
  /// the monthly sales figures and every existing record already key off, so it
  /// is left alone and only the label the rep sees has changed.
  /// How the sales manager decided one line will be served.
  ///
  /// The decision belongs to the line, not the order: an order can hold six
  /// products that are all in stock, and the manager may want two of them off
  /// the shelf now and the rest made to order.
  ///
  /// It is a **note for production**, and nothing more. It used to book and
  /// release stock as it was switched; SAP commits stock against its own sales
  /// order now, so the shelf moves when the order reaches SAP and not when the
  /// manager labels a line.
  ///
  /// Works for an order against a customer or against a lead — the same
  /// decision either way.
  static Future<void> _setLineFulfilmentModeNow({
    required String orderName,
    required String itemCode,
    required String mode,
    bool isLead = false,
  }) async {
    final ref = OrderRef(orderName, isLead: isLead);
    final order = isLead ? await getLeadOrder(orderName) : await getOrder(orderName);
    // Checked against the order as stored, not as the screen last saw it.
    //
    // Approval is the lock: where a line is served from only matters when
    // production receives the order, and approval is that moment. Dispatch is
    // a backstop for a state that should not be reachable without approval.
    //
    // A lead order has no approval status of this kind, so the gate applies to
    // Sales Orders.
    if (isOrderComplete(order)) {
      throw Exception('This order has been dispatched. Where its lines were '
          'served from can no longer be changed.');
    }
    if (!isLead && orderApproved(order)) {
      throw Exception('This order is approved and production is working to it. '
          'Where its lines are served from can no longer be changed.');
    }
    final items = ((order['items'] as List?) ?? [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();

    for (final it in items) {
      if ('${it['item_code']}' == itemCode) it['custom_fulfilment_mode'] = mode;
    }

    await _put(ref.doctype, orderName, {'items': items});
  }

  /*
   * `setLineDiscount` stood here until 17 September 2026.
   *
   * The sales manager could put a percentage off any line, or take it off with
   * zero, and it was written the moment it was confirmed rather than held
   * until approval. It refused once the rates were approved — the rule the
   * manager was told at approval, "nobody, including you, can change them
   * afterwards", and a discount is a change to the rate whatever it is called.
   *
   * The whole feature is gone from both apps. The sales team types the rate
   * AFTER discount, so a line carries one figure instead of three, and that is
   * what reaches SAP: `Sync-SapOrders.ps1` sends `amount / custom_total_weight`
   * with DiscountPercent always 0.
   *
   * Lines saved before that keep whatever `discount_percentage` they were
   * written with. Nothing displays or re-applies it, and their `amount` was
   * always the net figure, so they still price correctly.
   */

  /// Whether this login may take [decision] on [order] as stored, by the rule
  /// in `core/credit_commitment.dart` the dashboard also enforces.
  ///
  /// The customer is only read when the answer depends on it — a sales
  /// manager's approve or escalate — and if it cannot be read the decision is
  /// refused. A retry costs a tap; an over-limit order sent to SAP on nobody's
  /// authority costs the credit decision the GM exists to make.
  static Future<void> _checkOrderDecision(
      Map<String, dynamic> order, String decision) async {
    final role = orderRoleOf(
        isGM: Session.I.isGM, isManager: Session.I.isManager);
    var overLimit = false;
    // Once the GM has approved, the credit is decided: the push does not
    // depend on the customer's figures, so they are not read.
    final gmApproved = '${order['custom_po_status'] ?? ''}' == kPoFinalApproval;
    if (role == 'sales_manager' && decision != 'reject' && !gmApproved) {
      // Since 17 Nov 2026 the server decides where an order goes (the 10-day
      // payment commitment ladder, payment_commitment.json): only its 'gm'
      // route takes Approve away. An order that needs a commitment may be
      // approved with one; manna_payment_commitment_order refuses the save
      // without it. Unreadable: refused, never guessed at.
      Map<String, dynamic>? route;
      try {
        route = await getOrderRoute('${order['name']}');
      } catch (_) {
        // Refused below.
      }
      if (route == null) {
        throw Exception("Could not read the customer's credit position, so "
            'this was not saved. Try again.');
      }
      overLimit = '${route['route']}' == 'gm';
    }
    final acts = orderActions(
        role: role, poStatus: order['custom_po_status'], overLimit: overLimit);
    final allowed = switch (decision) {
      'approve' => acts.approve,
      'gm_approve' => acts.gmApprove,
      'gm_push' => acts.gmPush,
      'escalate' => acts.escalate,
      _ => acts.reject,
    };
    if (!allowed) {
      throw Exception(decision == 'approve' && role == 'general_manager'
          ? kGmDoesNotPush
          : decision == 'approve' && overLimit
              ? kSalesManagerCannotApprove
              : 'This order is not yours to decide in its current state. '
                  'Refresh it to see where it is.');
    }
  }

  /// [rateEdits]: the reviewer's rate corrections, per kg, keyed by line row
  /// name (3 Dec 2026, as the dashboard's `decideSalesOrder`). Ignored when
  /// the sales manager pushes an order the GM approved: that goes at the GM's
  /// figures.
  static Future<void> _approveSalesOrderPONow(String name, bool approve,
      {Map<String, double> rateEdits = const {}}) async {
    final body = <String, dynamic>{
      'custom_po_status': approve ? 'PO Approved - Ready for SAP' : 'Rejected',
      'custom_rate_approved': approve ? 1 : 0,
    };

    // Asked of the order as stored, not of what the screen loaded, and never
    // swallowed by the fallback below: a sales manager may not approve an
    // over-limit order however they reached this call.
    final stored = await getOrder(name);
    await _checkOrderDecision(stored, approve ? 'approve' : 'reject');

    // Approval is per line as well as per order. Stamping each line is what
    // lets the app tell an approved price from one the rep added afterwards,
    // and it is the only reason a new line can still be typed into an order
    // whose other rates are frozen.
    if (approve) {
      try {
        final order = stored;
        final items = (order['items'] as List?) ?? [];
        final atGmFigures =
            '${stored['custom_po_status']}'.trim() == kPoFinalApproval &&
                !Session.I.isGM;
        body['items'] = applyRateEdits(
            items, atGmFigures ? const {} : rateEdits,
            isGm: Session.I.isGM, lock: true);
      } catch (_) {
        // Falling back to the order-level flag alone still locks the rates —
        // it just cannot distinguish a line added later. Better than refusing
        // to record the manager's decision.
      }
    }

    // A rejection means any GM approval no longer stands, so its stamp goes.
    if (!approve) {
      body['custom_gm_approved_by'] = '';
      body['custom_gm_approved_on'] = null;
    }

    await _put('Sales Order', name, body);

    // An approval is what puts an order in front of the factory, so it asks
    // SAP to pick it up at once. Until 24 Sep 2026 only the dashboard did
    // this and a phone approval waited for a 15-minute sweep; the sweep is
    // gone, so without this a phone-approved order would never reach SAP.
    if (approve) _askSapForApprovedOrder(name);

    // A GM who rejects — including one withdrawing their own approval before
    // the push — leaves nothing owed. Closing is the GM's act alone, and this
    // is the GM acting. Best-effort: the rejection already stands.
    if (!approve && Session.I.isGM) await _closeOrderConditions(name);
  }

  // `releaseProforma` went on 26 Sep 2026 with the sales manager's proforma
  // release (see getPendingProformaReleases above).

  // Approve a captured customer location: copy captured coords into the
  // verified fields so the 2 km check-in works against them. Reject sends
  // it back to "Not Captured" so the rep can re-capture.
  static Future<void> _approveLocationNow(
      String name, bool approve, dynamic lat, dynamic lng) {
    if (approve) {
      return _put('Customer', name, {
        'custom_location_status': 'Verified',
        'custom_verified_latitude': lat,
        'custom_verified_longitude': lng,
      });
    }
    return _put('Customer', name, {'custom_location_status': 'Not Captured'});
  }

  /// [recapture] carries the same meaning as on [captureCustomerLocation]:
  /// the pin on record is wrong and must stop outranking the new one.
  static Future<void> _captureLeadLocationNow({
    required String lead,
    required String salesPerson,
    required double lat,
    required double lng,
    bool recapture = false,
    double? existingLat,
    double? existingLng,
  }) async {
    final verdict = checkCapture(
        selfVerifying: _selfVerifies,
        lat: lat,
        lng: lng,
        existingLat: existingLat,
        existingLng: existingLng);
    if (!verdict.allowed) throw CaptureRefused(verdict);

    await _put('Lead', lead, {
      'custom_latitude': lat,
      'custom_longitude': lng,
      'custom_location_status': _capturedStatus,
      'custom_location_captured_by': salesPerson,
      if (_selfVerifies) ...{
        'custom_verified_latitude': lat,
        'custom_verified_longitude': lng,
      } else if (recapture) ...{
        'custom_verified_latitude': null,
        'custom_verified_longitude': null,
      },
    });
  }

  static Future<List<Map<String, dynamic>>>
  getPendingLeadLocationVerifications() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    return _list('Lead',
        fields:
        '["name","lead_name","custom_location_captured_by","custom_latitude","custom_longitude","custom_banner_photo"]',
        filters:
        '[["custom_location_status","=","Pending Verification"],["custom_location_captured_by","in",${_inList(team)}]]',
        orderBy: 'modified desc');
  }

  static Future<void> _approveLeadLocationNow(
      String name, bool approve, dynamic lat, dynamic lng) {
    if (approve) {
      return _put('Lead', name, {
        'custom_location_status': 'Verified',
        'custom_verified_latitude': lat,
        'custom_verified_longitude': lng,
      });
    }
    return _put('Lead', name, {'custom_location_status': 'Rejected'});
  }

  // -------- Targets --------
  //
  // Read through the `manna_sales_targets` Server Script (app/server/
  // sales_targets.py), which decides both whose targets this login sees and
  // what counts as achieved: lines SAP has invoiced in that month, nothing
  // else. `Sales Order Item` answers 403 to the phone, so the invoice lines
  // could not be read from here anyway.

  /// Targets and invoiced achievement for [month] (`Jan`..`Dec`) of [year].
  /// A rep gets their own row; a team manager their team's.
  static Future<TargetMonth> getTargetMonth(String month, int year) async {
    final r = await Session.I.dio.get('/api/method/manna_sales_targets',
        queryParameters: {'month': month, 'year': year});
    final m = r.data is Map ? r.data['message'] : null;
    if (r.statusCode != 200 || m is! Map) throw Exception(_frappeError(r));
    return TargetMonth.fromJson(m);
  }

  // The dashboard's Team Targets columns and its rep drill-down, on the phone
  // since 3 Dec 2026: the month's orders by rep, one rep's orders and
  // customers, and SAP's own invoices. Reads only; lib/core/rep_customers.dart
  // joins them, as client/src/api/salesTargets.ts and repCustomers.ts do.

  /// Every rep's orders placed in [from]..[to] (`yyyy-MM-dd`), counted and
  /// added up before GST. A cancelled or rejected order is not counted.
  static Future<Map<String, RepMonthTotals>> getMonthOrdersByRep(
          String from, String to) async =>
      monthTotalsByRep(await _list('Sales Order',
          fields: '["custom_sales_person","net_total"]',
          filters: '[["transaction_date","between",${jsonEncode([from, to])}],'
              '["docstatus","!=",2],["custom_po_status","!=","Rejected"]]'));

  /// One rep's orders placed in [from]..[to], newest first, on the same
  /// terms as [getMonthOrdersByRep] so the list and the drill-down agree.
  static Future<List<RepMonthOrder>> getRepMonthOrders(
      String rep, String from, String to) async {
    final rows = await _list('Sales Order',
        fields: '["name","customer","customer_name","transaction_date",'
            '"net_total","custom_sap_invoice","custom_sap_sales_order",'
            '"custom_mt_sales_order"]',
        filters: '[["custom_sales_person","=",${jsonEncode(rep)}],'
            '["transaction_date","between",${jsonEncode([from, to])}],'
            '["docstatus","!=",2],["custom_po_status","!=","Rejected"]]',
        orderBy: 'transaction_date desc');
    return rows.map(RepMonthOrder.fromJson).toList();
  }

  /// The customers assigned to [reps] today, with what SAP says each owes.
  /// Disabled ones included, as the dashboard reads them: a disabled
  /// customer can still owe money.
  static Future<List<Map<String, dynamic>>> getCustomersOfReps(
          List<String> reps) =>
      _listIn('Customer', kFieldCustomerOwner, reps,
          fields: jsonEncode([
            'name',
            'customer_name',
            kFieldCustomerOwner,
            ...kOutstandingFields,
          ]),
          orderBy: 'customer_name asc');

  /// SAP's invoices to [customers], with what was paid against each.
  ///
  /// Empty when `SAP Invoice` is not on the site yet, holds nothing, or this
  /// login cannot read it; the screens then fall back to the invoiced order
  /// lines from `manna_sales_targets` and show paid as not known.
  static Future<List<SapInvoice>> getSapInvoices(List<String> customers) async {
    try {
      final rows = await _listIn('SAP Invoice', 'customer', customers,
          fields: jsonEncode(kSapInvoiceFields), orderBy: 'posting_date desc');
      return rows.map(SapInvoice.fromJson).toList();
    } catch (_) {
      return const [];
    }
  }

  // -------- Item requests --------
  //
  // Through the `manna_item_request` Server Script (app/server/item_request.py):
  // a rep submits and sees their own; their manager (or the GM) approves it on
  // to the accountant (12 Nov 2026), who answers on the dashboard.

  static Future<List<ItemRequest>> getItemRequests() async {
    final r = await Session.I.dio.post('/api/method/manna_item_request', data: {'action': 'list'});
    final m = r.data is Map ? r.data['message'] : null;
    if (r.statusCode != 200 || m is! List) throw Exception(_frappeError(r));
    return m.whereType<Map>().map(ItemRequest.fromJson).toList();
  }

  /// Submits a request; [photoPath] is uploaded first and linked by its URL.
  static Future<void> submitItemRequest(Map<String, dynamic> fields, {String? photoPath}) async {
    String? photo;
    if (photoPath != null) {
      photo = await _uploadFileGetUrlNow(filePath: photoPath, filename: 'item_request.jpg');
    }
    final r = await Session.I.dio.post('/api/method/manna_item_request',
        data: {...fields, 'action': 'submit', 'photo': ?photo});
    if (r.statusCode != 200) throw Exception(_frappeError(r));
  }

  /// The manager's decision: approve on to the accountant, or reject with
  /// [note] (the server refuses a rejection without one).
  static Future<void> approveItemRequest(String name, {required bool approve, String note = ''}) async {
    final r = await Session.I.dio.post('/api/method/manna_item_request', data: {
      'action': 'approve',
      'name': name,
      'decision': approve ? 'Approve' : 'Reject',
      'note': note,
    });
    if (r.statusCode != 200) throw Exception(_frappeError(r));
  }

  // -------- Credit-period requests (16 Nov 2026) --------
  //
  // Through the `manna_credit_period_request` Server Script
  // (app/server/credit_period_request.py): a rep asks for a customer's new
  // SAP payment term; the manager decides up to 30 days and pushes it to SAP,
  // the GM from 31 to 40. See core/credit_period_request.dart.

  /// The requests this login may see: a rep's own, a manager's team's, all
  /// for the GM. [customer] narrows to one customer.
  static Future<List<CreditPeriodRequest>> getCreditPeriodRequests({String? customer}) async {
    final r = await Session.I.dio.post('/api/method/manna_credit_period_request',
        data: {'action': 'list', 'customer': ?customer});
    final m = r.data is Map ? r.data['message'] : null;
    if (r.statusCode != 200 || m is! List) throw Exception(_frappeError(r));
    return m.whereType<Map>().map(CreditPeriodRequest.fromJson).toList();
  }

  /// SAP's payment terms, as the credit sync last copied them.
  static Future<List<SapPaymentTerm>> getSapPaymentTerms() async {
    final r = await Session.I.dio.post('/api/method/manna_credit_period_request', data: {'action': 'terms'});
    final m = r.data is Map ? r.data['message'] : null;
    if (r.statusCode != 200 || m is! List) throw Exception(_frappeError(r));
    return m.whereType<Map>().map(SapPaymentTerm.fromJson).toList();
  }

  /// A rep's request. Kept on the phone with no signal; the server judges
  /// it when it is sent (one open request per customer, 40 days at most).
  static Future<bool> submitCreditPeriodRequest({
    required String customer,
    required String customerName,
    required SapPaymentTerm term,
    String reason = '',
  }) =>
      sendOrQueue(
        kind: 'credit_period_request',
        label: 'Credit period — $customerName: ${term.name}',
        args: {'customer': customer, 'term_code': term.code, 'reason': reason},
      );

  static Future<void> _submitCreditPeriodRequestNow(Map<String, dynamic> a) async {
    final r = await Session.I.dio.post('/api/method/manna_credit_period_request',
        data: {'action': 'submit', 'customer': a['customer'], 'term_code': a['term_code'], 'reason': a['reason'] ?? ''});
    if (r.statusCode != 200) throw Exception(_frappeError(r));
  }

  /// A manager's or the GM's step on a request: decide (approve / reject),
  /// escalate, or push to SAP. The server re-checks it when it arrives.
  static Future<bool> creditPeriodAction(
    String name,
    String action, {
    String note = '',
    String customerName = '',
  }) {
    final what = switch (action) {
      'approve' => 'approved',
      'reject' => 'rejected',
      'escalate' => 'sent to the GM',
      _ => 'pushed to SAP',
    };
    return sendOrQueue(
      kind: 'credit_period_action',
      label: 'Credit period $name${customerName.isEmpty ? '' : ' ($customerName)'} $what',
      args: {'name': name, 'action': action, 'note': note},
    );
  }

  static Future<void> _creditPeriodActionNow(Map<String, dynamic> a) async {
    final action = '${a['action']}';
    final data = <String, dynamic>{'name': a['name'], 'note': a['note'] ?? ''};
    if (action == 'approve' || action == 'reject') {
      data['action'] = 'decide';
      data['decision'] = action == 'approve' ? 'Approve' : 'Reject';
    } else {
      data['action'] = action;
    }
    final r = await Session.I.dio.post('/api/method/manna_credit_period_request', data: data);
    if (r.statusCode != 200) throw Exception(_frappeError(r));
  }

  // -------- The 10-day payment commitment ladder (17 Nov 2026) --------
  //
  // Through the `manna_payment_commitment` Server Script
  // (app/server/payment_commitment.py); see core/payment_commitment.dart.

  static Future<dynamic> _pc(Map<String, dynamic> data) async {
    final r = await Session.I.dio.post('/api/method/manna_payment_commitment', data: data);
    if (r.statusCode != 200) throw Exception(_frappeError(r));
    return r.data is Map ? r.data['message'] : null;
  }

  /// What an order needs, where it goes (manager | manager_commitment | gm),
  /// the GM lock, the authority and cap, and its commitment if any.
  static Future<Map<String, dynamic>> getOrderRoute(String salesOrder) async {
    final m = await _pc({'action': 'route', 'sales_order': salesOrder});
    if (m is! Map) throw Exception('Could not read where this order goes.');
    return m.cast<String, dynamic>();
  }

  /// Entered with the approval and sent just before it; it becomes Running
  /// when the approval saves. Kept for later with no signal, ahead of the
  /// approval it belongs to.
  static Future<bool> givePaymentCommitment(String salesOrder, String commitmentDate, String remarks,
          {String customerName = ''}) =>
      sendOrQueue(
        kind: 'payment_commitment',
        label: 'Payment commitment${customerName.isEmpty ? '' : ' - $customerName'} ($salesOrder)',
        args: {'sales_order': salesOrder, 'commitment_date': commitmentDate, 'remarks': remarks},
      );

  /// Every commitment this login may see, newest first.
  static Future<List<Map<String, dynamic>>> getPaymentCommitments() async {
    final m = await _pc({'action': 'list'});
    if (m is! List) throw Exception('Could not read the payment commitments.');
    return m.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  /// One customer's whole commitment history, with the counts.
  static Future<Map<String, dynamic>> getCommitmentHistory(String customer) async {
    final m = await _pc({'action': 'history', 'customer': customer});
    if (m is! Map) throw Exception('Could not read the history.');
    return m.cast<String, dynamic>();
  }

  /// Each order's live commitment and SAP state, for the manager's list.
  static Future<Map<String, dynamic>> getOrdersCommitments(List<String> orders) async {
    if (orders.isEmpty) return const {};
    final m = await _pc({'action': 'orders', 'names': jsonEncode(orders), 'customers': '[]'});
    return m is Map ? m.cast<String, dynamic>() : const {};
  }

  /// This login's notifications about commitments and orders sent to the GM.
  static Future<List<Map<String, dynamic>>> getLadderAlerts() async {
    final m = await _pc({'action': 'alerts'});
    if (m is! List) return const [];
    return m.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  /// Not kept for later with no signal: an alert shown unread again is harmless.
  static Future<void> markLadderAlertsSeen() async {
    try {
      await _pc({'action': 'seen'});
    } catch (_) {}
  }

  // -------- Push notifications (2 Dec 2026) --------
  //
  // Through the `manna_push_register` Server Script (app/server/
  // push_register.py). See services/push_service.dart.

  static Future<void> registerPushToken(String token, {String appVersion = ''}) async {
    final r = await Session.I.dio.post('/api/method/manna_push_register', data: {
      'action': 'register',
      'token': token,
      'platform': 'android',
      'app_version': appVersion,
    });
    if (r.statusCode != 200) throw Exception(_frappeError(r));
  }

  static Future<void> unregisterPushToken(String token) async {
    final r = await Session.I.dio.post('/api/method/manna_push_register',
        data: {'action': 'unregister', 'token': token});
    if (r.statusCode != 200) throw Exception(_frappeError(r));
  }

  // -------- Temporary credit extensions (16 Nov 2026) --------
  //
  // Through the `manna_credit_extension` Server Script
  // (app/server/credit_extension.py). A separate workflow from order approval:
  // see core/credit_extension.dart.

  static Future<dynamic> _xt(Map<String, dynamic> data) async {
    final r = await Session.I.dio.post('/api/method/manna_credit_extension', data: data);
    if (r.statusCode != 200) throw Exception(_frappeError(r));
    return r.data is Map ? r.data['message'] : null;
  }

  /// Extensions this login may see: a rep's own, a manager's team's, all for the GM.
  static Future<List<CreditExtension>> getCreditExtensions({String? salesOrder}) async {
    final m = await _xt({'action': 'list', 'sales_order': ?salesOrder});
    if (m is! List) throw Exception('Could not read the temporary credit extensions.');
    return m.whereType<Map>().map(CreditExtension.new).toList();
  }

  /// This login's notifications about extensions (17 Nov 2026): the Server
  /// Script writes them to Frappe's Notification Log, which nothing read.
  static Future<List<Map<String, dynamic>>> getExtensionAlerts() async {
    final m = await _xt({'action': 'alerts'});
    if (m is! List) return const [];
    return m.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  /// Marks them read. Not kept for later with no signal: an alert shown
  /// unread once more is harmless.
  static Future<void> markExtensionAlertsSeen() async {
    try {
      await _xt({'action': 'seen'});
    } catch (_) {}
  }

  /// The approval authority and the manager cap. Everyone may read them, so a
  /// manager knows their own figure; `can_edit` says whether this login may
  /// change them (the GM only).
  static Future<Map<String, dynamic>> getExtensionSettings() async {
    final m = await _xt({'action': 'settings'});
    if (m is! Map) throw Exception('Could not read the approval authority.');
    return m.cast<String, dynamic>();
  }

  /// The GM's change to the authority and the cap, on the phone since
  /// 3 Dec 2026 (the dashboard's `saveExtensionSettings`). The server refuses
  /// anyone but the GM and keeps every change in the settings' version
  /// history. [authorities] are managers' own figures, by user; a manager
  /// left out takes the default percentage.
  static Future<void> _saveExtensionSettingsNow({
    required double authorityPercent,
    required int capCount,
    required int capDays,
    required Map<String, double> authorities,
  }) async {
    await _xt({
      'action': 'settings',
      'save': 1,
      'manager_authority_percent': authorityPercent,
      'manager_cap_count': capCount,
      'manager_cap_days': capDays,
      'authorities': jsonEncode([
        for (final e in authorities.entries)
          {'manager': e.key, 'max_amount': e.value}
      ]),
    });
  }

  static Future<void> saveExtensionSettings({
    required double authorityPercent,
    required int capCount,
    required int capDays,
    required Map<String, double> authorities,
  }) =>
      writeOrQueue(
          kind: 'authority_settings',
          label: 'Approval authority',
          args: {
            'percent': authorityPercent,
            'cap_count': capCount,
            'cap_days': capDays,
            'authorities': authorities,
          });

  /// Orders waiting for approval that take their customer past the credit limit.
  static Future<List<EligibleOrder>> getExtensionEligibleOrders() async {
    final m = await _xt({'action': 'eligible'});
    if (m is! List) throw Exception('Could not read the orders.');
    return m.whereType<Map>().map(EligibleOrder.new).toList();
  }

  /// One extension with the customer's figures, payments, audit history and
  /// the customer's whole extension history.
  static Future<Map<String, dynamic>> getCreditExtensionDetail(String name) async {
    final m = await _xt({'action': 'detail', 'name': name});
    if (m is! Map) throw Exception('Could not read the extension.');
    return m.cast<String, dynamic>();
  }

  static Future<bool> requestCreditExtension(String salesOrder, String customerName, String reason) => sendOrQueue(
        kind: 'credit_extension_request',
        label: 'Temporary credit — $customerName ($salesOrder)',
        args: {'sales_order': salesOrder, 'reason': reason},
      );

  /// approve (and push to SAP) | reject | escalate | retry. The server
  /// re-checks every rule when it arrives.
  static Future<bool> creditExtensionAction(String name, String action,
          {double? amount, String? commitmentDate, String reason = '', String remarks = '', String customerName = ''}) =>
      sendOrQueue(
        kind: 'credit_extension_action',
        label: 'Temporary credit $name${customerName.isEmpty ? '' : ' ($customerName)'}: $action',
        args: {
          'name': name,
          'action': action,
          'amount': ?amount,
          'commitment_date': ?commitmentDate,
          'reason': reason,
          'remarks': remarks,
        },
      );

  // -------- Pick lists --------
  //
  // Through the `manna_pick_lists` / `manna_pick_list_submit` Server Scripts
  // (app/server/): the doctypes are System Manager's only, and the submit
  // refuses an unapproved order or a product not on it. See core/pick_list.dart.

  /// Pick lists this login may see, newest first: a rep's own orders', a
  /// manager's team's. [salesOrder] narrows to one order.
  static Future<List<PickList>> getPickLists({String? salesOrder}) async {
    final r = await Session.I.dio.get('/api/method/manna_pick_lists',
        queryParameters: {'sales_order': ?salesOrder});
    final m = r.data is Map ? r.data['message'] : null;
    if (r.statusCode != 200 || m is! List) throw Exception(_frappeError(r));
    return m.whereType<Map>().map(PickList.fromJson).toList();
  }

  /// The rep's own Sales Orders placed on [day] (yyyy-mm-dd), whole - with
  /// their `items` - for the Pick List page (7 Nov 2026). Cancelled orders
  /// are left out; every other status comes back, approved or not, because
  /// the page shows all that was ordered that day and picks from the
  /// approved ones only.
  static Future<List<Map<String, dynamic>>> getMyOrdersOn(String day) async {
    final rep = Session.I.salesPerson;
    final v = (rep == null || rep.isEmpty) ? '__none__' : rep;
    final rows = await _list('Sales Order',
        fields: '["name"]',
        filters: jsonEncode([
          ['custom_sales_person', '=', v],
          ['transaction_date', '=', day],
          ['docstatus', '<', 2],
        ]),
        orderBy: 'creation asc');
    return Future.wait(rows.map((r) => getOrder('${r['name']}')));
  }

  /// Submits a pick list for [salesOrder]; returns its name (`PICK-00001`).
  /// Each line is `{sales_order_item, picked_qty, available_qty}`.
  static Future<String> _submitPickListNow(
      String salesOrder, List<Map<String, dynamic>> lines) async {
    final r = await Session.I.dio.post('/api/method/manna_pick_list_submit',
        data: {'sales_order': salesOrder, 'lines': jsonEncode(lines)});
    final m = r.data is Map ? r.data['message'] : null;
    if (r.statusCode != 200 || m is! Map) throw Exception(_frappeError(r));
    return '${m['name']}';
  }

  // UAE team (Renjith) targets in AED; India teams (Saneesh/Pareeth) in INR.
  static String get teamCurrency =>
      Session.I.managedTeam == 'Renjith' ? 'AED' : 'INR';

  static Future<void> _upsertTargetNow({
    required String salesPerson,
    required String month,
    required int year,
    required double amount,
    required String unit,
  }) async {
    final existing = await _list('Sales Target',
        fields: '["name"]',
        filters:
        '[["sales_person","=","$salesPerson"],["month","=","$month"],["year","=",$year]]',
        limit: 1);
    if (existing.isNotEmpty) {
      await _put('Sales Target', existing.first['name'] as String,
          {'target_amount': amount, 'target_unit': unit});
    } else {
      final r = await Session.I.dio.post(_res('Sales Target'), data: {
        'sales_person': salesPerson,
        'month': month,
        'year': year,
        'target_amount': amount,
        'target_unit': unit,
        'set_by': Session.I.managedTeam,
      });
      if (r.statusCode != 200 && r.statusCode != 201) {
        throw Exception(_frappeError(r));
      }
    }
  }

  static Future<double> getMonthCollections(String rep) async {
    final list = await _list('Collection Entry',
        fields: '["amount"]',
        filters:
        '[["sales_person","=","$rep"],["collection_date","Timespan","this month"]]');
    double t = 0;
    for (final e in list) {
      t += ((e['amount'] ?? 0) as num).toDouble();
    }
    return t;
  }

  // Rep's total outstanding = sum of outstanding across customers assigned to
  // that rep. `custom_assigned_reps` is a Link to Sales Person.
  static Future<double> getRepOutstanding(String rep) async {
    final list = await _list('Customer',
        fields: '["custom_outstanding_balance"]',
        filters: '[["custom_assigned_reps","=","$rep"]]',
        limit: 0);
    double t = 0;
    for (final e in list) {
      t += ((e['custom_outstanding_balance'] ?? 0) as num).toDouble();
    }
    return t;
  }

  static Future<double> getRepOutstandingLimit(String rep) async {
    final l = await _list('Sales Person',
        fields: '["custom_outstanding_limit"]',
        filters: '[["name","=","$rep"]]',
        limit: 1);
    if (l.isEmpty) return 0;
    return ((l.first['custom_outstanding_limit'] ?? 0) as num).toDouble();
  }

  static Future<double> getCustomerOutstanding(String customer) async {
    final l = await _list('Customer',
        fields: '["custom_outstanding_balance"]',
        filters: '[["name","=","$customer"]]',
        limit: 1);
    if (l.isEmpty) return 0;
    return ((l.first['custom_outstanding_balance'] ?? 0) as num).toDouble();
  }

  /// Every credit field of one customer (`kOutstandingFields`), as the rules in
  /// core/credit.dart read them. Empty when the customer is not found.
  /// Each customer's outstanding, read the way the credit rule reads it, in
  /// one call - for the manager's order list (17 Nov 2026).
  static Future<Map<String, double>> getCustomersOutstanding(List<String> customers) async {
    final names = customers.where((c) => c.isNotEmpty).toSet().toList();
    if (names.isEmpty) return const {};
    final l = await _list('Customer',
        fields: jsonEncode(['name', ...kOutstandingFields]),
        filters: jsonEncode([
          ['name', 'in', names]
        ]),
        limit: names.length);
    return {for (final r in l) '${r['name']}': agingOf(r).total};
  }

  static Future<Map<String, dynamic>> getCustomerCreditRow(
      String customer) async {
    final l = await _list('Customer',
        fields: jsonEncode(kOutstandingFields),
        filters: '[["name","=","$customer"]]',
        limit: 1);
    return l.isEmpty ? <String, dynamic>{} : l.first;
  }

  static Future<double> getCustomerCreditLimit(String customer) async {
    final l = await _list('Customer',
        fields: '["custom_credit_limit"]',
        filters: '[["name","=","$customer"]]',
        limit: 1);
    if (l.isEmpty) return 0;
    return ((l.first['custom_credit_limit'] ?? 0) as num).toDouble();
  }

  static Future<void> _upsertOutstandingLimitNow(String rep, double amount) =>
      _put('Sales Person', rep, {'custom_outstanding_limit': amount});

  // Escalation: the order takes the customer past their credit limit, so it
  // needs the General Manager before it can go to SAP. Checked against the
  // order as stored, like approval — see [_checkOrderDecision].
  static Future<void> _escalateSalesOrderPOToGMNow(String name,
      {Map<String, double> rateEdits = const {}}) async {
    final stored = await getOrder(name);
    await _checkOrderDecision(stored, 'escalate');
    await _put('Sales Order', name, {
      'custom_po_status': 'Pending GM Approval',
      // The manager's corrections go with the escalation, so the GM decides
      // on the figures the manager would have approved.
      if (rateEdits.isNotEmpty)
        'items': applyRateEdits((stored['items'] as List?) ?? const [],
            rateEdits, isGm: Session.I.isGM),
    });
  }

  /// The GM's approval of an escalated order, and the condition it makes.
  ///
  /// **It is the push to SAP** (7 Dec 2026, the user: once the GM or the
  /// Manager has approved, the order goes to SAP whatever happens). Until
  /// then a plain approval moved the order to [kPoFinalApproval] and back to
  /// the sales manager, and SAL-ORD-2026-00195 sat there, out of SAP, from
  /// 3 to 7 Dec.
  ///
  /// With the rep's commitment on the order the condition is required — the
  /// GM may reword it but not drop it — and that is refused here, before
  /// anything is written, so no approved order loses its promise on the way.
  ///
  /// The condition is written AFTER the approval and cannot undo it: an
  /// approval the GM believes they gave, reversed because a condition would
  /// not save, is the worse failure. Returns whether it landed — null when
  /// there was none to write — so the screen can say so.
  /// The order goes to 'PO Approved - Ready for SAP', its rates lock and SAP
  /// is asked for it, as the sales manager's push does. [push] is ignored:
  /// it was the choice between the two approvals, and phones still hold
  /// 'gm_approve' writes kept without it, which must go to SAP too.
  static Future<bool?> _approveEscalatedOrderNow(
    String name, {
    String? condition,
    String? dueDateIso,
    bool push = false,
    Map<String, double> rateEdits = const {},
  }) async {
    final stored = await getOrder(name);
    await _checkOrderDecision(stored, 'gm_push');
    final problem = approvalConditionProblem(
        stored['custom_credit_commitment'], condition);
    if (problem != null) throw Exception(problem);

    await _put('Sales Order', name, {
      'custom_po_status': 'PO Approved - Ready for SAP',
      'custom_rate_approved': 1,
      // Whole lines, as the sales manager's push sends them: a row with only
      // some fields would lose the rest. The GM's rate corrections are
      // written in, and the push locks the rates.
      'items': applyRateEdits(
          (stored['items'] as List?) ?? const [], rateEdits,
          isGm: true, lock: true),
      // Whose approval the sales manager is acting on when they push.
      'custom_gm_approved_by': Session.I.salesPersonLabel ??
          Session.I.salesPerson ??
          Session.I.email,
      'custom_gm_approved_on': nowStamp(),
    });
    await OfflineCache.clear();
    _askSapForApprovedOrder(name);

    final terms = (condition ?? '').trim();
    if (terms.isEmpty) return null;
    return _upsertOrderCondition(
      salesOrder: name,
      customer: '${stored['customer']}',
      salesPerson: '${stored['custom_sales_person']}',
      condition: terms,
      // `due_date` is mandatory on the doctype, so an empty one falls back to
      // what the GM was offered rather than failing the save.
      dueDateIso: (dueDateIso ?? '').isNotEmpty
          ? dueDateIso!
          : defaultConditionDue(
              stored['custom_credit_commitment_due'], serverNow()),
    );
  }

  /// Conditions made from one order, whatever their state.
  static Future<List<Map<String, dynamic>>> _orderConditions(String order) =>
      _list('Manna Credit Condition',
          fields: '["name","status"]',
          filters: '[["sales_order","=","$order"]]');

  /// One condition per order, however many times the GM approves it.
  ///
  /// An order the GM approved and someone then edited goes back to the GM,
  /// who approves it again. A second condition for the same order would have
  /// the rep owing the same promise twice, so a live one is reused: reworded
  /// and redated while the rep has not answered it, left alone once they
  /// have. The dashboard does the same in `upsertOrderCondition`.
  static Future<bool> _upsertOrderCondition({
    required String salesOrder,
    required String customer,
    required String salesPerson,
    required String condition,
    required String dueDateIso,
  }) async {
    try {
      final live = (await _orderConditions(salesOrder))
          .where((c) => '${c['status']}' != 'Closed')
          .toList();
      if (live.isNotEmpty) {
        final c = live.first;
        if ('${c['status']}' == 'Open') {
          await _put('Manna Credit Condition', '${c['name']}', {
            'condition': condition,
            'due_date': dueDateIso,
            'set_by': Session.I.salesPersonLabel ??
                Session.I.salesPerson ??
                Session.I.email,
            'set_on': nowStamp(),
          });
        }
        return true;
      }
    } catch (_) {
      // Could not look — fall through and make one. A duplicate the GM can
      // close beats an approval with no condition behind it.
    }
    final made = await _addCreditConditionNow(
      customer: customer,
      salesPerson: salesPerson,
      condition: condition,
      dueDateIso: dueDateIso,
      salesOrder: salesOrder,
    );
    return made != null;
  }

  /// Close whatever is still owed on an order the GM has rejected.
  static Future<void> _closeOrderConditions(String salesOrder) async {
    try {
      final live = (await _orderConditions(salesOrder))
          .where((c) => '${c['status']}' != 'Closed');
      for (final c in live) {
        await _decideConditionNow('${c['name']}',
            closed: true,
            note: 'The GM rejected the order, so nothing is owed on it.');
      }
    } catch (e) {
      debugPrint('Rejected $salesOrder, but could not close its condition: $e');
    }
  }

  static Future<void> _escalateLeadOrderPOToGMNow(String name) =>
      _put('Lead Order', name, {'status': 'Pending GM Approval'});

  // GM queues: anything sitting at "Pending GM Approval".
  static Future<List<Map<String, dynamic>>> getPendingGMSalesOrderPOs() =>
      _withTrackFields((extra) => _list('Sales Order',
          fields:
          '["name","customer","customer_name","transaction_date","custom_sales_person",'
          '"grand_total","custom_po_status","custom_credit_commitment",'
          '"custom_credit_commitment_due","custom_mt_sales_order",'
          '"delivery_date","custom_sap_sales_order","custom_sap_sales_order_status",'
          '"custom_sap_invoice"$extra]',
          filters: '[["custom_po_status","=","Pending GM Approval"]]',
          orderBy: 'creation desc'));

  // -------- Where an order stands in SAP (2 Dec 2026) --------
  //
  // The order track (core/order_track.dart) on the GM's and sales managers'
  // screens reads these besides what a list already has. The dashboard's
  // order lists read every one of them on the live site. Read-only.

  static const String _trackFields =
      ',"custom_gm_approved_by","custom_gm_approved_on",'
      '"custom_mt_sales_order","custom_mt_sync_error","custom_mt_invoice",'
      '"custom_sap_order_status","custom_sap_sync_error"';

  /// [read] with the track's fields, or — if the site refuses them — without,
  /// each row marked `_track_unreadable` so no track is drawn from fields
  /// that were never read. A list must not vanish over a status line, and a
  /// track built on missing fields would say "Not in SAP yet" about an order
  /// SAP has. Rounds towards saying nothing.
  static Future<List<Map<String, dynamic>>> _withTrackFields(
      Future<List<Map<String, dynamic>>> Function(String extra) read) async {
    try {
      return await read(_trackFields);
    } catch (e) {
      if (isNetworkFailure(e)) rethrow;
      final rows = await read('');
      for (final r in rows) {
        r['_track_unreadable'] = true;
      }
      return rows;
    }
  }

  /// Every pick list this login may see (`manna_pick_lists` scopes them: the
  /// GM all, a sales manager their team's), or one order's; null when they
  /// could not be read — the track then says "Not known", never "No pick
  /// list".
  static Future<List<PickList>?> pickListsOrNull({String? salesOrder}) async {
    try {
      final all = await getPickLists(salesOrder: salesOrder);
      return salesOrder == null
          ? all
          : all.where((l) => l.salesOrder == salesOrder).toList();
    } catch (_) {
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>> getPendingGMLeadOrderPOs() =>
      _list('Lead Order',
          fields: '["name","lead_name","sales_person","total_amount","status"]',
          filters: '[["status","=","Pending GM Approval"]]',
          orderBy: 'creation desc');


  // `item_group` is what sorts an Item into a product family, and the custom
  // fields alongside it are what each family's order row needs to turn rolls
  // and belts into a weight. `standard_rate` is still read, but only ever as a
  // hint on screen — reps price every line by hand.
  /// Sellable items, narrowed to the ones this rep's unit actually sells.
  ///
  /// Manna Treads, Manna Tyre Retreads and Manna Tyres UAE do not share a
  /// catalogue, and a rep shown another unit's products will eventually sell
  /// one. The unit list lives on the Item as a pipe-wrapped string — one item
  /// can be sold by several units, so it cannot be a Link. (`custom_assigned_reps`
  /// on Customer used to follow the same convention and is now a Link, so do
  /// not take it as the example any more.)
  ///
  /// Filtering happens here rather than in the query because an item with no
  /// units set has to stay visible to everyone — that is the state every
  /// existing item is in today, and dropping them would empty the catalogue.
  static Future<List<Map<String, dynamic>>> getItems() async {
    // The catalogue is the slowest-changing thing the app reads and the thing
    // every order screen needs, so it is cached under one key for all units —
    // the per-unit filter below is applied after, on whatever copy we have.
    final all = await _cachedRows(
        CacheKeys.items,
        () => _list('Item',
            fields:
                '["name","item_name","stock_uom","standard_rate","item_group",'
                    '"custom_units","custom_avg_weight_per_roll",'
                    '"custom_belts_per_roll","custom_weight_per_roll",'
                    '"custom_pack_litres","custom_old_packing"]',
            filters: '[["disabled","=",0],["is_sales_item","=",1]]',
            orderBy: 'item_name asc'));
    final unit = Session.I.company;
    if (unit == null || unit.trim().isEmpty) return all;
    return all.where((it) => sellsInUnit(it['custom_units'], unit)).toList();
  }

  /// Manna Treads' SAP rates for [party] — a customer, or a lead when [lead].
  /// An item with one is sold at it, in a locked rate box (25-26 Sep 2026).
  ///
  /// Worked out by the Server Script `manna_customer_rates` from the copy of
  /// Manna Treads' SAP kept in ERPNext: this dealer's special price where SAP
  /// holds one, otherwise Price List 01 — per kg, GST-inclusive as SAP holds it.
  /// A lead is always given Price List 01, and the answer says so
  /// ([SapRates.listOnly]): lead orders are taken at the list price.
  /// The script answers only the party's own rep (or a manager), only for
  /// Manna Treads, for every item in the snapshot (11 Nov 2026; only item
  /// group ZZ - Test before). Kept on the phone like every read (net_cache),
  /// and read ahead for every customer and lead (_prewarmDetails, 14 Nov
  /// 2026), so a dead zone still shows the price; a kept order is re-priced
  /// from SAP the day it is sent, so the copy is never what is charged.
  static Future<SapRates> getSapRates(String party, {bool lead = false}) async {
    final r = await Session.I.dio.get('/api/method/manna_customer_rates',
        queryParameters: {lead ? 'lead' : 'customer': party});
    final m = r.data is Map ? r.data['message'] : null;
    if (m is Map) return SapRates.fromMessage(Map<String, dynamic>.from(m));
    throw Exception(_frappeError(r));
  }

  /// True when an item belongs to [unit]. An item with no units recorded
  /// belongs to all of them, so an incomplete product import degrades to the
  /// old behaviour rather than to an empty product list.
  static bool sellsInUnit(dynamic units, String unit) {
    final s = '${units ?? ''}'.trim();
    if (s.isEmpty || s == 'null') return true;
    return s.toLowerCase().contains('|${unit.trim().toLowerCase()}|');
  }

  // ------------------------------------------------------------- stock ---
  //
  // Read-only. Booking used to live here — `reserveMinimumStock`,
  // `releaseReservations`, the production-run counters — and every one of
  // those wrote to doctypes this app no longer uses. SAP commits stock against
  // its own sales orders and the stock sync brings back what is left, so there
  // is nothing for the app to reserve and no counter for it to keep. See the
  // note at the top of `services/stock_service.dart`.

  /// What every item has available to promise, straight from SAP.
  static Future<Map<String, MinStock>> getMinimumStock() =>
      StockService.load();

  /// The same figures with each item's product record alongside.
  ///
  /// The product join runs through [getItems], so the same unit filter applies
  /// — a rep is not shown another unit's stock position any more than they are
  /// shown its catalogue. A stocked item with no matching product record is
  /// dropped rather than rendered as a bare code.
  static Future<List<MinStockDetail>> getMinimumStockDetailed() async {
    final results = await Future.wait([StockService.load(), getItems()]);
    final stock = results[0] as Map<String, MinStock>;
    if (stock.isEmpty) return [];
    final items = results[1] as List<Map<String, dynamic>>;

    final out = <MinStockDetail>[];
    for (final doc in items) {
      final s = stock['${doc['name']}'];
      if (s != null) out.add(MinStockDetail(stock: s, product: Product(doc)));
    }

    // Alphabetical, because the rep is looking something up rather than being
    // steered. This sorted worst-moving first until 21 August 2026 — the point
    // of the aging list was to float items drifting towards dead stock to the
    // top, and with that feature gone the ordering was a ranking of a thing
    // nobody is shown.
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  static Future<List<String>> getCustomerGroups() async {
    final l = await _list('Customer Group',
        fields: '["name"]',
        filters: '[["is_group","=",0]]',
        orderBy: 'name asc');
    return l.map((e) => e['name'] as String).toList();
  }

  // Routes (leaf Territories) a rep should actually be offered.
  //
  // Territory is a tree, and the UAE routes hang off a different top-level
  // group than the Indian ones — so listing every leaf drops both regions into
  // one dropdown. Anchor instead on the routes the rep's own customers and
  // leads already sit on, walk each up to its top-level group, and keep only
  // the leaves under those groups. A Kerala rep never sees a Dubai route, and
  // routes in their own region that they have not worked yet still show up.
  //
  // Pass [forRep] to scope to someone else — the day map does this so a
  // manager viewing a UAE rep gets that rep's routes, not their own.
  // ---- What sits on a sales route, for the Day Map ----
  //
  // Matched on `custom_sales_route`, never on `territory`. Routes moved to
  // their own doctype, and the Day Map was left listing Territories and
  // matching parties on the territory field — so every customer and lead
  // created since, which carries a route and no territory at all, was missing
  // from the map of its own route, and the picker offered territories nobody
  // had assigned anything to in months. The Customers screen already filtered
  // by the route field; the map simply disagreed with it. See
  // `core/visibility.dart` for the field.

  /// Every customer on one route, regardless of which rep owns them — a route
  /// on the map is the whole run, not one rep's share of it. The verified pair
  /// travels with the captured one so a legacy row with only the former still
  /// gets a pin; see `core/party_location.dart`.
  static Future<List<Map<String, dynamic>>> getCustomersOnRoute(String route) =>
      _list('Customer',
          fields: '["name","customer_name","customer_group",'
              '"$kFieldPartyRoute","custom_latitude","custom_longitude",'
              '"custom_verified_latitude","custom_verified_longitude",'
              '"custom_phone"]',
          filters: '[["$kFieldPartyRoute","=",${jsonEncode(route)}]]',
          orderBy: 'customer_name asc');

  /// Every site put on one route. A customer's godown can be on a different
  /// run from their shop, and the van has to reach the godown.
  static Future<List<Map<String, dynamic>>> getSitesOnRoute(String route) =>
      _list('Customer Site',
          fields: '["name","site_name","customer","lead","route","latitude",'
              '"longitude","verified_latitude","verified_longitude",'
              '"location_status"]',
          filters: '[["route","=",${jsonEncode(route)}]]',
          orderBy: 'site_name asc');

  /// Leads that have had their location captured — the day map draws these
  /// as an overlay. Pass a route to narrow it to that route's leads.
  static Future<List<Map<String, dynamic>>> getLeadsWithLocation(
      {String? route}) {
    final f = <String>['["custom_latitude","is","set"]'];
    if (route != null && route.isNotEmpty) {
      f.add('["$kFieldPartyRoute","=",${jsonEncode(route)}]');
    }
    return _list('Lead',
        fields: '["name","lead_name","company_name","$kFieldPartyRoute",'
            '"status","custom_latitude","custom_longitude",'
            '"custom_verified_latitude","custom_verified_longitude",'
            '"custom_location_status"]',
        filters: '[${f.join(',')}]',
        orderBy: 'lead_name asc');
  }

  /// Every Sales Person in one business unit.
  ///
  /// The unit is the team: `Manna Treads`, `Manna Tyre Retreads`,
  /// `Manna Tyres UAE`. It lives on the Sales Person, and a lead or customer
  /// belongs to whichever unit its rep does.
  static Future<List<String>> _repsInUnit(String unit) async {
    if (unit.isEmpty) return const [];
    final rows = await _list('Sales Person',
        fields: '["name"]',
        filters: '[["custom_company","=","$unit"],["is_group","=",0]]');
    return rows.map((e) => '${e['name']}').toList();
  }

  /// Leads and customers already on record within [radiusMetres] of a point,
  /// belonging to **another rep in the caller's own business unit**.
  ///
  /// Two exclusions, for two different reasons:
  ///
  /// *Other units* do not count. Manna Treads and Manna Tyre Retreads sell
  /// different things to the same trade, so one tyre shop is legitimately a
  /// customer of both, and neither record is a duplicate of the other.
  ///
  /// *The caller's own records* do not count either. A rep who has already put
  /// a shop on the map and walks next door is doing their job — and if the two
  /// really are the same place, they are the one person who can see that.
  ///
  /// What is left is the thing this exists to stop: two different reps on one
  /// team both claiming the same customer.
  ///
  /// A record whose rep has no unit set belongs to no team and blocks nobody.
  ///
  /// Two stages, because neither alone is right. The backend narrows by a
  /// latitude/longitude box, which SQL can do against an index; the box is a
  /// square around a circle, so it over-selects the corners. The exact
  /// haversine distance then trims it back to a true radius here.
  ///
  /// Throws rather than returning empty if the query fails. An empty list means
  /// "nothing is nearby", and a lookup that could not run must never be able to
  /// say that — see the callers, which refuse to proceed on an error.
  static Future<List<NearbyPlace>> nearbyPlaces({
    required double lat,
    required double lng,
    double radiusMetres = kDuplicateRadiusMetres,
    Set<String> exclude = const {},
  }) async {
    if (!isRealCoordinate(lat, lng)) {
      throw Exception('No usable GPS fix — cannot check what is nearby.');
    }
    final unit = '${Session.I.company ?? ''}'.trim();
    final me = '${Session.I.salesPerson ?? ''}'.trim();
    // The caller's own records are not a conflict with anybody.
    //
    // A rep who has already put one shop on the map and walks next door is
    // doing their job, not duplicating themselves — and if the two really are
    // the same shop they are the one person who can see that. This rule
    // exists to stop *two* reps claiming one customer, so the only records
    // that can block are other people's.
    final mates =
        (await _repsInUnit(unit)).where((r) => r != me).toList();
    // Nobody else on the team means nothing can clash. Blocking on every
    // record in the country would be worse than letting this through: it
    // would stop a rep working over a clash with a team they are not on.
    if (mates.isEmpty) return const [];

    final dLat = latSpanForMetres(radiusMetres);
    final dLng = lngSpanForMetres(radiusMetres, lat);
    String box(String latField, String lngField) => '["$latField",">=",'
        '${lat - dLat}],["$latField","<=",${lat + dLat}],'
        '["$lngField",">=",${lng - dLng}],["$lngField","<=",${lng + dLng}]';
    final team = _inList(mates);

    final results = await Future.wait([
      _list('Lead',
          fields: '["name","lead_name","company_name","custom_sales_person",'
              '"custom_latitude","custom_longitude"]',
          filters: '[${box('custom_latitude', 'custom_longitude')},'
              '["custom_sales_person","in",$team]]',
          orderBy: 'modified desc'),
      _list('Customer',
          fields: '["name","customer_name","custom_assigned_reps",'
              '"custom_latitude","custom_longitude"]',
          filters: '[${box('custom_latitude', 'custom_longitude')},'
              '["custom_assigned_reps","in",$team]]',
          orderBy: 'modified desc'),
    ]);

    double n(dynamic v) =>
        v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);

    NearbyPlace? place(Map<String, dynamic> d, String kind) {
      final la = n(d['custom_latitude']), lo = n(d['custom_longitude']);
      // A record whose coordinates were never captured reads as (0, 0), which
      // is a real point in the Atlantic. Skipped rather than measured.
      if (!isRealCoordinate(la, lo)) return null;
      final label = '${d[kind == 'Lead' ? 'lead_name' : 'customer_name'] ?? ''}'
          .trim();
      return NearbyPlace(
        name: '${d['name']}',
        label: label.isEmpty ? '${d['name']}' : label,
        kind: kind,
        owner: '${d[kind == 'Lead' ? 'custom_sales_person' : 'custom_assigned_reps'] ?? ''}'
            .trim(),
        metres: metresBetween(lat, lng, la, lo),
      );
    }

    final makers = <NearbyPlace Function()>[];
    for (final d in results[0]) {
      final p = place(d, 'Lead');
      if (p != null) makers.add(() => p);
    }
    for (final d in results[1]) {
      final p = place(d, 'Customer');
      if (p != null) makers.add(() => p);
    }

    return placesWithin(
      lat: lat,
      lng: lng,
      radiusMetres: radiusMetres,
      candidates: makers,
      excludeNames: exclude,
    );
  }

  static Future<String> _createCustomerNow({
    required String name,
    required String group,
    required String territory,
    String? phone,
  }) async {
    final rep = Session.I.salesPerson;
    final body = <String, dynamic>{
      'customer_name': name,
      'customer_type': 'Company',
      'customer_group': group,
      'territory': territory,
      if (rep != null && rep.isNotEmpty) 'custom_assigned_reps': rep,
      'custom_location_status': 'Not Captured',
    };
    if (phone != null && phone.trim().isNotEmpty) {
      body['custom_phone'] = phone.trim();
    }
    final r = await Session.I.dio.post(_res('Customer'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  // Restrict a list to the logged-in person's own sales_person.
  // If somehow no rep is resolved, force an impossible match (show nothing)
  // rather than leaking everyone's data.
  static String _mineFilter([String field = 'sales_person']) {
    final rep = Session.I.salesPerson;
    final v = (rep == null || rep.isEmpty) ? '__none__' : rep;
    return '[["$field","=","$v"]]';
  }

  // A visit is punched in against either a Customer or a Lead, so every visit
  // list pulls both party fields — otherwise lead visits come back nameless.
  static const _visitFields =
      '"name","customer","custom_lead","visit_date","visit_status"';

  /// True when the visit was punched in against a Lead rather than a Customer.
  static bool isLeadVisit(Map<String, dynamic> v) =>
      '${v['custom_lead'] ?? ''}'.isNotEmpty;

  /// Who the visit was to: the customer, else the lead, else the doc id.
  static String visitParty(Map<String, dynamic> v) {
    final c = '${v['customer'] ?? ''}';
    if (c.isNotEmpty) return c;
    final l = '${v['custom_lead_name'] ?? v['custom_lead'] ?? ''}';
    if (l.isNotEmpty) return l;
    return '${v['name'] ?? ''}';
  }

  /// Fills `custom_lead_name` on visits that point at a Lead so lists can show
  /// the lead's name instead of its document id. Cosmetic — on failure the
  /// rows keep the id and still display.
  static Future<List<Map<String, dynamic>>> _withLeadNames(
      List<Map<String, dynamic>> visits) async {
    final ids = visits
        .map((v) => '${v['custom_lead'] ?? ''}')
        .where((s) => s.isNotEmpty)
        .toSet();
    if (ids.isEmpty) return visits;
    try {
      final rows = await _list('Lead',
          fields: '["name","lead_name","company_name"]',
          filters: '[["name","in",["${ids.join('","')}"]]]',
          limit: 0);
      final byId = <String, String>{
        for (final r in rows)
          '${r['name']}':
              '${r['lead_name'] ?? r['company_name'] ?? r['name']}',
      };
      for (final v in visits) {
        final id = '${v['custom_lead'] ?? ''}';
        if (id.isNotEmpty) v['custom_lead_name'] = byId[id] ?? id;
      }
    } catch (_) {}
    return visits;
  }

  // My own visits — customer and lead alike — with the GPS they were checked
  // in at, so the map can plot where I have actually been.
  static Future<List<Map<String, dynamic>>> getMyVisitsWithLocation(
      {int days = 30}) async {
    final me = Session.I.salesPerson;
    if (me == null || me.isEmpty) return [];
    final from = DateTime.now().subtract(Duration(days: days));
    final fromStr =
        '${from.year}-${from.month.toString().padLeft(2, '0')}-${from.day.toString().padLeft(2, '0')}';
    return _withLeadNames(await _list('Sales Visit',
        fields:
            '[$_visitFields,"check_in_time","check_in_latitude","check_in_longitude"]',
        filters:
            '[["sales_person","=","$me"],["visit_date",">=","$fromStr"]]',
        orderBy: 'visit_date desc',
        limit: 0));
  }

  static Future<List<Map<String, dynamic>>> getMyVisits() async =>
      _withLeadNames(await _list('Sales Visit',
          fields: '[$_visitFields]', filters: _mineFilter(), limit: 50));

  // ---- Trip tagging + visit linking (Sub-chunk 4) ----
  /// Every trip of this rep's that has not been ended.
  ///
  /// Unbounded on purpose. The old `limit: 1` here is what let a second Active
  /// trip hide: it answered with the newest and the older one kept running,
  /// unrecorded, until somebody noticed it on the Trips list weeks later. See
  /// `core/trip_rules.dart`.
  static Future<List<RunningTrip>> getActiveTrips() async {
    final me = Session.I.salesPerson;
    if (me == null) return const [];
    final rows = await _list('Trip',
        fields: '["name","trip_date","purpose"]',
        filters: '[["sales_person","=","$me"],["status","=","Active"]]',
        orderBy: 'creation desc',
        limit: 0);
    return rows
        .map((r) => RunningTrip(
              name: '${r['name']}',
              date: '${r['trip_date'] ?? ''}',
              purpose: '${r['purpose'] ?? ''}',
            ))
        .toList();
  }

  static Future<Map<String, dynamic>?> getActiveTrip() async {
    final me = Session.I.salesPerson;
    if (me == null) return null;
    final list = await _list('Trip',
        fields: '["name","trip_date","purpose"]',
        filters: '[["sales_person","=","$me"],["status","=","Active"]]',
        orderBy: 'creation desc',
        limit: 1);
    return list.isNotEmpty ? list.first : null;
  }

  static Future<List<Map<String, dynamic>>> getAllSalesPersons() =>
      _list('Sales Person',
          fields: '["name"]', orderBy: 'name asc', limit: 0);

  static Future<List<Map<String, dynamic>>> getVisitsForTrip(
      String tripName) async =>
      _withLeadNames(await _list('Sales Visit',
          fields:
              '[$_visitFields,"sales_person","check_in_time","check_in_latitude","check_in_longitude"]',
          filters: '[["custom_trip","=","$tripName"]]',
          orderBy: 'creation desc',
          limit: 0));

  static Future<void> _saveTripTaggedRepsNow(
      String tripName, List<String> reps) async {
    final rows = reps.map((r) => {'sales_person': r}).toList();
    final csv = reps.isEmpty ? '' : '|${reps.join('|')}|';
    await _put('Trip', tripName, {'tagged_reps': rows, 'tagged_csv': csv});
  }

  static Future<List<String>> _tripsTaggedForMe() async {
    final me = Session.I.salesPerson;
    if (me == null) return [];
    final rows = await _list('Trip',
        fields: '["name"]',
        filters: '[["tagged_csv","like","%|$me|%"]]',
        limit: 0);
    return rows.map((r) => '${r['name']}').toList();
  }

  // My visits + visits on trips I'm tagged on (auto-shared).
  static Future<List<Map<String, dynamic>>> getMyVisitsIncludingTagged() async {
    // Cached as one composed list rather than per-query: the merge of a rep's
    // own visits with the ones tagged to them through a shared trip is what the
    // screen actually shows, and half of it would be misleading.
    return _cachedRows(CacheKeys.visits, () async {
      const f = '[$_visitFields,"sales_person","custom_trip"]';
      final own = await _list('Sales Visit',
          fields: f, filters: _mineFilter(), limit: 50);
      final byName = <String, Map<String, dynamic>>{};
      for (final v in own) {
        byName['${v['name']}'] = v;
      }
      final tagged = await _tripsTaggedForMe();
      if (tagged.isNotEmpty) {
        final inClause = '["${tagged.join('","')}"]';
        final shared = await _list('Sales Visit',
            fields: f,
            filters: '[["custom_trip","in",$inClause]]',
            limit: 50);
        for (final v in shared) {
          byName['${v['name']}'] = v;
        }
      }
      final list = byName.values.toList();
      list.sort((a, b) => '${b['visit_date']}'.compareTo('${a['visit_date']}'));
      return _withLeadNames(list);
    });
  }

  /// Every order this rep has raised — against customers and against leads.
  ///
  /// A lead order is an order. Leaving it out of My Orders meant a rep could
  /// take one and then have nowhere to see what became of it, which is the
  /// screen's whole job.
  ///
  /// The two doctypes are mapped onto one shape here rather than in the widget:
  /// a Lead Order names its party in `lead_name` and its state in `status`,
  /// where a Sales Order uses `customer` and `custom_po_status`.
  /// One customer's latest Sales Orders, whoever took them - for the
  /// payment-due list (14 Nov 2026), where a manager sees the team's
  /// customers. Cancelled orders are left out. Kept for no signal like
  /// every read (services/net_cache.dart).
  static Future<List<Map<String, dynamic>>> getCustomerOrders(String customer) =>
      _list('Sales Order',
          fields: '["name","customer","grand_total","transaction_date",'
              '"delivery_date","custom_po_status","custom_sales_person",'
              '"custom_sap_sales_order","custom_sap_invoice","docstatus",'
              '"custom_mt_sales_order"]',
          filters: '[["customer","=",${jsonEncode(customer)}],["docstatus","!=",2]]',
          orderBy: 'transaction_date desc',
          limit: 20);

  /// True when the last live [getMyOrders] read the customer orders but not
  /// the lead orders, so the list it returned is missing them.
  static bool myLeadOrdersUnread = false;

  static Future<List<Map<String, dynamic>>> getMyOrders() => _cachedRows(
        CacheKeys.orders,
        () async {
          final results = await Future.wait([
            _list('Sales Order',
                fields:
                    '["name","customer","grand_total","transaction_date","delivery_date","custom_proforma_status","custom_proforma_required","custom_order_placed_at","custom_po_status","custom_production_status","custom_production_finish_date","custom_combined_order","custom_duplicate_of","custom_duplicate_ignored","custom_edit_count","docstatus",'
                    // What SAP says about it: the order number that proves it
                    // reached the factory, and the invoice that says it has
                    // gone. These two fields MUST exist in ERPNext before this
                    // build ships - Frappe rejects an unknown field in a list
                    // query, and this list is the rep's whole order history.
                    '"custom_sap_sales_order",'
                    '"custom_sap_invoice","custom_sap_invoice_date",'
                    '"custom_sap_synced_at","custom_sap_sync_error",'
                    // Manna Treads' number and the GM's stamp, for the Sent to SAP
                    // chips (core/sap_sent.dart). Both fields exist on the site.
                    '"custom_mt_sales_order","custom_gm_approved_by",'
                    // Where it is in SAP, for the SAP status chip (26 Nov
                    // 2026). Both exist on the site.
                    '"custom_sap_order_status","custom_sap_sales_order_status",'
                    // Over the credit limit: the list says whose desk it is on.
                    '"custom_credit_commitment"]',
                filters: _mineFilter('custom_sales_person'),
                limit: 50),
            // A rep's own lead orders. Failing here must not cost them their
            // customer orders, so it is caught rather than propagated - but
            // not silently: My Orders says the lead orders are missing
            // (myLeadOrdersUnread). A dropped signal is rethrown, so the whole
            // read falls back to the last full copy; swallowing it saved a
            // copy with every lead order gone and the rep took them for lost
            // (4 Dec 2026).
            _list('Lead Order',
                fields:
                    '["name","lead","lead_name","order_date","delivery_date","total_amount","status","custom_order_placed_at","sales_person"]',
                filters: _mineFilter('sales_person'),
                limit: 50).then((rows) {
              myLeadOrdersUnread = false;
              return rows;
            }, onError: (Object e) {
              if (isNetworkFailure(e)) throw e;
              myLeadOrdersUnread = true;
              return <Map<String, dynamic>>[];
            }),
          ]);

          final rows = <Map<String, dynamic>>[...results[0]];
          for (final l in results[1]) {
            rows.add({
              ...l,
              'is_lead': true,
              'customer': l['lead_name'] ?? l['lead'],
              'transaction_date': l['order_date'],
              'grand_total': l['total_amount'],
            });
          }
          final collapsed = await _collapseIntoGroups(rows);
          // Newest first across all of them, so the list reads as one history
          // rather than as several lists stapled together.
          collapsed.sort((a, b) => '${b['transaction_date'] ?? ''}'
              .compareTo('${a['transaction_date'] ?? ''}'));
          return collapsed;
        },
      );

  /// Replaces each week's grouped orders with the one combined order holding
  /// them.
  ///
  /// Once the production manager has closed a week, a customer's four orders
  /// are one order as far as everybody afterwards is concerned — that is the
  /// point of grouping. Listing both the group and its members would show the
  /// same money twice and leave the rep counting it twice.
  ///
  /// Ungrouped orders are untouched, so a week still running reads exactly as
  /// it did before it was closed.
  static Future<List<Map<String, dynamic>>> _collapseIntoGroups(
      List<Map<String, dynamic>> rows) async {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      final g = '${r['custom_combined_order'] ?? ''}'.trim();
      if (g.isEmpty || g == 'null') continue;
      groups.putIfAbsent(g, () => []).add(r);
    }
    if (groups.isEmpty) return rows;

    // The combined orders are read rather than reconstructed from the members:
    // the header carries the week and the totals for *every* order in the
    // group, including any raised by another rep, and a rep looking at their
    // customer's week should see the whole week.
    List<Map<String, dynamic>> heads = const [];
    try {
      heads = await _list('Combined Order',
          fields: '["name","customer","customer_name","week_start","week_end",'
              '"custom_dispatch","status","order_count","total_amount"]',
          filters: '[["name","in",${_inList(groups.keys.toList())}]]');

      // The van, for the groups a dispatch made. The rep is asked "when did
      // it come and on what", and the combined order holds only the link —
      // so the vehicle and date are read from the dispatch itself rather
      // than copied onto the group, where they would go stale if the van
      // or the date changed before it left.
      final dispatchIds = <String>{
        for (final h in heads)
          if ('${h['custom_dispatch'] ?? ''}'.trim().isNotEmpty &&
              '${h['custom_dispatch']}'.trim() != 'null')
            '${h['custom_dispatch']}'.trim()
      };
      if (dispatchIds.isNotEmpty) {
        // Best-effort: a group with no readable dispatch still lists, it just
        // shows no van. Losing the row entirely would be far worse.
        try {
          final vans = await _list('Manna Dispatch',
              fields: '["name","vehicle","dispatch_date"]',
              filters: '[["name","in",${_inList(dispatchIds.toList())}]]');
          final byId = {for (final v in vans) '${v['name']}': v};
          heads = [
            for (final h in heads)
              {
                ...h,
                if (byId['${h['custom_dispatch']}'] != null) ...{
                  'vehicle': byId['${h['custom_dispatch']}']!['vehicle'],
                  'dispatch_date': byId['${h['custom_dispatch']}']!
                      ['dispatch_date'],
                }
              }
          ];
        } catch (_) {
          // Leave the groups without their van details.
        }
      }
    } catch (_) {
      // If the headers cannot be read, leave the individual orders showing.
      // A rep seeing their orders un-grouped is a worse list; a rep seeing
      // neither the group nor its members has lost work off their screen.
      return rows;
    }
    return collapseIntoGroups(rows, heads);
  }

  /// The swap itself, given the headers. Separated from fetching them because
  /// this is where an order could go missing, and that is worth testing without
  /// a network.
  @visibleForTesting
  static List<Map<String, dynamic>> collapseIntoGroups(
      List<Map<String, dynamic>> rows, List<Map<String, dynamic>> heads) {
    if (heads.isEmpty) return rows;
    final found = {for (final h in heads) '${h['name']}'};

    // Only members of a group that was actually read are dropped. An order
    // pointing at a combined order that could not be found stays on the list:
    // losing it from the rep's screen is far worse than showing it ungrouped.
    final out = <Map<String, dynamic>>[
      for (final r in rows)
        if (!found.contains('${r['custom_combined_order'] ?? ''}'.trim())) r
    ];
    for (final h in heads) {
      out.add({
        ...h,
        'is_combined': true,
        // Mapped onto the same shape the list already speaks, so the row sorts
        // and renders beside ordinary orders instead of needing its own path.
        'customer': h['customer_name'] ?? h['customer'],
        // Dated by the van where there was one, falling back to the week for
        // the older groups "Close the week" made. This is what the row sorts
        // on, so a dispatch group must not date itself from an empty week.
        'transaction_date':
            h['dispatch_date'] ?? h['week_end'] ?? h['week_start'],
        'grand_total': h['total_amount'],
      });
    }
    return out;
  }

  static Future<Map<String, dynamic>> getOrder(String name) async {
    final r = await Session.I.dio.get(_res('Sales Order') + '/$name');
    final d = (r.data is Map) ? r.data['data'] : null;
    if (d is Map<String, dynamic>) return d;
    throw Exception(_frappeError(r));
  }

  static Future<Map<String, dynamic>> getLeadDoc(String name) async {
    final r = await Session.I.dio.get('${_res('Lead')}/$name');
    final d = (r.data is Map) ? r.data['data'] : null;
    if (d is Map<String, dynamic>) return d;
    throw Exception(_frappeError(r));
  }

  static Future<Map<String, dynamic>> getCustomerDoc(String name) async {
    final r = await Session.I.dio.get(_res('Customer') + '/$name');
    final d = (r.data is Map) ? r.data['data'] : null;
    if (d is Map<String, dynamic>) return d;
    throw Exception(_frappeError(r));
  }

  static Future<void> _setOrderFieldNow(
      String name, Map<String, dynamic> body) async {
    final r =
    await Session.I.dio.put(_res('Sales Order') + '/$name', data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  /// Replaces an order's lines and re-books whatever minimum stock the new
  /// line-up needs.
  ///
  /// Customers change their minds, and until the order is approved or sent to
  /// the GM it is still theirs to change, so the whole line-up is rewritten
  /// rather than patched — adding, removing and requantifying are one
  /// operation as far as the rep is concerned.
  ///
  /// [returnForApproval] is set when the order had already been approved.
  /// Anything the rep changes after that point — a quantity, a new product, the
  /// delivery date — means what the manager signed off is not what will ship,
  /// so it goes back to them.
  ///
  /// The two `custom_rate_approved` flags do different jobs and are cleared
  /// differently. The **order-level** one means "this order has a decision on
  /// it" and is cleared here, so a re-submitted order shows up to the manager
  /// as something to decide rather than as already approved. The **per-line**
  /// ones mean "this price is final", are carried through untouched, and are
  /// what keep an approved rate locked while the order goes round again.
  /*
   * `_keepDiscounts` stood here until 17 September 2026.
   *
   * A Frappe child table is replaced rather than merged, and the rep's editor
   * knew nothing about discounts — it built each line from the rate per kg the
   * rep typed. So without it, a rep opening a pending order to fix a quantity
   * silently took back a discount their manager had already given, and the
   * manager approved a full-price order believing it was still on.
   *
   * There are no discounts to carry now: the rep types the rate after
   * discount, so the figure their editor builds is already the whole price.
   */

  static Future<void> _updateOrderLinesNow({
    required String orderName,
    required List<Map<String, dynamic>> items,
    required bool returnForApproval,
    String? deliveryDate,
    bool isLead = false,
    String? commitment,
    String? commitmentDue,
    String? deliveryMode,
    String? transportMode,
  }) async {
    final ref = OrderRef(orderName, isLead: isLead);

    /*
     * Checked against the order AS STORED, not against what the screen loaded.
     *
     * This had no gate at all until 17 September 2026 — the screen was the
     * only thing standing between a rep and a write, and on this site there is
     * no Server Script behind it to say no. A rep sitting on an order screen
     * while their manager approves it could save straight over the approval.
     *
     * An approved order belongs to SAP. Nothing here can reach it — the sync
     * only ever creates a SAP order, never updates one — so a write accepted
     * at this point would change the ERPNext document, show the rep a new
     * quantity, and leave the factory building the old one.
     *
     * Since 26 Sep 2026 the same goes for escalation: with the GM, only the GM
     * may change it; once the GM has approved it, nobody may
     * (order_locked_after_approval.json, `by_role`). Until then a change to a
     * GM-approved order sent it back to the GM with the approval cleared;
     * that can no longer happen, so the branch that did it is gone.
     *
     * A lead order is checked the same way, off its own `status` (found in
     * review, 26 Sep 2026: an approved lead order — already a Sales Order with
     * the factory — was still saved over here).
     */
    final stored = isLead ? await getLeadOrder(orderName) : await getOrder(orderName);
    final storedStatus = editStatusOf(
        isLead ? {...stored, 'doctype': 'Lead Order'} : stored);
    if (orderApproved(stored) ||
        storedStatus == 'PO Approved - Ready for SAP' ||
        !statusAllowsEdit(storedStatus, editRole())) {
      throw Exception(
          orderLockReason(isLead ? {...stored, 'doctype': 'Lead Order'} : stored));
    }

    final body = <String, dynamic>{
      'items': items,
    };
    if (deliveryDate != null) body['delivery_date'] = deliveryDate;
    if (deliveryModeOf(deliveryMode) case final m?) body[kFieldDeliveryMode] = m;
    if (transportModeOf(transportMode) case final m?) body[kFieldTransportMode] = m;
    // Correcting a rejected order is sending it again: it goes back to the
    // sales manager, as the dashboard's `saveOrderLines` does. Until 26 Sep
    // 2026 the phone left it at Rejected, where nobody would look at it.
    if (storedStatus == 'Rejected') {
      if (isLead) {
        body['status'] = 'Pending Approval';
      } else {
        body['custom_po_status'] = 'Pending Approval';
      }
    }
    // Only ever added, never cleared by an edit: an edit that takes the order
    // over the limit asks for one, and one already given stands.
    if (!isLead && (commitment ?? '').trim().isNotEmpty) {
      body['custom_credit_commitment'] = commitment!.trim();
      if ((commitmentDue ?? '').isNotEmpty) {
        body['custom_credit_commitment_due'] = commitmentDue;
      }
    }
    if (returnForApproval) {
      body['custom_rate_approved'] = 0;
      if (isLead) {
        // A lead order is not visible to production — it does not become a
        // Sales Order until it is approved — so there is no floor to warn and
        // nothing to acknowledge. It simply goes back in the queue.
        body['status'] = 'Pending Approval';
      } else {
        body['custom_po_status'] = 'Pending Rate Approval';
        // Production has already seen this order. A change nobody tells the
        // floor about is a batch made to the wrong spec, so the order is
        // flagged until the production manager acknowledges it.
        body['custom_changed_after_approval'] = 1;
      }
    }
    final r = await Session.I.dio
        .put('${_res(ref.doctype)}/$orderName', data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }

    /*
     * Both of these run AFTER the save and neither can fail it. A rep who was
     * told their edit did not go through, when it did, would key it again.
     *
     * Lead orders are excluded: the count and the duplicate check are about
     * Sales Orders, and a Lead Order has neither field.
     */
    if (!isLead) {
      await bumpEditCount(orderName);
      await refreshDuplicateFlag(orderName);
    }
  }

  /// Frappe hands numbers back as num or as a string, depending on the path.
  static double _toNum(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse('${v ?? ''}'.trim()) ?? 0);

  static int _toInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse('${v ?? ''}'.trim()) ?? 0);

  // -------- Credit conditions (GM approval) --------
  //
  // When the GM lets an over-limit order through, the approval can carry a
  // condition — "clear the 60-day outstanding by the 15th" — owned by the rep
  // who raised the order. Before this the GM's yes left no trace of what was
  // promised in return, and nobody was accountable for it afterwards.
  //
  // Deliberately toothless: nothing here refuses an order. A condition is
  // shown, chased and closed, and a rule that blocked a sale on one that had
  // been forgotten would stop a rep selling in front of a customer.

  /// Attach a condition to a customer, owned by [salesPerson].
  ///
  /// Written after the approval, never before, and never able to fail it: an
  /// approval the GM believes they gave and the rep cannot see is worse than
  /// a condition nobody recorded.
  static Future<String?> _addCreditConditionNow({
    required String customer,
    required String salesPerson,
    required String condition,
    required String dueDateIso,
    String? salesOrder,
  }) async {
    try {
      final r = await Session.I.dio.post(
        _res('Manna Credit Condition'),
        data: {
          'customer': customer,
          'sales_person': salesPerson,
          'condition': condition,
          'due_date': dueDateIso,
          'status': 'Open',
          if (salesOrder != null && salesOrder.isNotEmpty) 'sales_order': salesOrder,
          // A display name, matching custom_approved_by and the other
          // who-did-this fields on this site, which are Data and not Links.
          'set_by': Session.I.salesPersonLabel ?? Session.I.salesPerson ?? Session.I.email,
          'set_on': nowStamp(),
        },
      );
      if (r.statusCode == 200 || r.statusCode == 201) {
        await OfflineCache.clear();
        return r.data['data']['name'] as String;
      }
    } catch (_) {
      // Swallowed on purpose — see the doc comment.
    }
    return null;
  }

  /// Every condition on a customer, open ones first and oldest deadline first.
  ///
  /// Closed ones are kept and shown: the record of what was demanded and
  /// whether it was met is the point, and hiding them would leave the tab
  /// looking empty for a customer with a long history of them.
  static Future<List<Map<String, dynamic>>> creditConditions(
      String customer) async {
    return _list('Manna Credit Condition',
        fields: '["name","customer","sales_person","sales_order","condition",'
            '"due_date","status","set_by","set_on","response","responded_on",'
            '"close_note","closed_by","closed_on"]',
        filters: '[["customer","=","$customer"]]',
        orderBy: 'status asc, due_date asc');
  }

  // -------- The SAP credit-limit refresh --------
  //
  // Frappe Cloud cannot reach the SAP LAN, so nothing here speaks to SAP. The
  // button raises a flag on the `SAP Sync Control` Single; a watcher on the
  // office server reads the flags every 15 seconds, runs the sync and writes
  // the outcome back. From 24 Sep 2026 nothing runs on a timer.
  //
  // Every request is accepted. Inside the short cooldown after a run, or while
  // one is running, the flag is still raised and the run follows as soon as it
  // may — a tap is delayed, never dropped. The cooldown is kept by the office
  // poller, where nothing on a phone can reach it.

  /// The sync state. Polled every 3 seconds while a run is in flight.
  static Future<Map<String, dynamic>> sapSyncStatus() async {
    final r = await Session.I.dio.post('/api/method/manna_sap_get_status');
    final m = r.data is Map ? r.data['message'] : null;
    return m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};
  }

  /// Ask for a refresh. Always queued: `message` is the sentence to show, and
  /// says when a request that has to wait will run (`reason` is `running` or
  /// `cooldown` then, empty when it starts now).
  ///
  /// Only the Manna Treads team, and System Manager, may ask — the script
  /// tests the Sales Person's company, not a role, and throws for anyone else,
  /// which is why the button is offered only to [Session.isTreadsUnit].
  static Future<Map<String, dynamic>> _requestSapSyncNow() async {
    final r = await Session.I.dio.post('/api/method/manna_sap_request_sync');
    final m = r.data is Map ? r.data['message'] : null;
    if (m is Map) return Map<String, dynamic>.from(m);
    throw Exception(_frappeError(r));
  }

  // -------- The SAP order sync and the stock fetch --------
  //
  // The same mechanism as the credit refresh above: each raises a flag on its
  // own ERPNext Single and a watcher on the office server, checking every 15
  // seconds, runs whichever sync is flagged. From 24 September 2026 nothing
  // syncs on a timer — these, pressed from the Sync button on every screen,
  // and an approval raising the order flag, are the only way SAP is read.
  //
  // Every request script always raises its flag, even inside the cooldown:
  // the poller defers a flagged run until the cooldown has passed, so a press
  // is delayed, never dropped. The dashboard's twins are in client.ts.

  /// Ask for the order sync: push approved orders, pull invoices. Anyone may.
  static Future<Map<String, dynamic>> _requestOrderSyncNow() async {
    final r = await Session.I.dio.post('/api/method/manna_sap_order_request_sync');
    final m = r.data is Map ? r.data['message'] : null;
    if (m is Map) return Map<String, dynamic>.from(m);
    throw Exception(_frappeError(r));
  }

  /// Where the order sync has got to: `status` and `sync_requested`.
  static Future<Map<String, dynamic>> orderSyncStatus() async {
    final r = await Session.I.dio.get('/api/method/manna_sap_order_get_status');
    final m = r.data is Map ? r.data['message'] : null;
    return m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};
  }

  /// Ask for a stock fetch from SAP. Offered to the Treads team only, like the
  /// credit refresh: the stock lands in Manna Treads' warehouse.
  static Future<Map<String, dynamic>> _requestStockSyncNow() async {
    final r = await Session.I.dio.post('/api/method/manna_stock_request_sync');
    final m = r.data is Map ? r.data['message'] : null;
    if (m is Map) return Map<String, dynamic>.from(m);
    throw Exception(_frappeError(r));
  }

  /// Where the stock fetch has got to. `status` reads Queued while a request
  /// is waiting, so it answers "still going?" on its own.
  static Future<Map<String, dynamic>> stockSyncStatus() async {
    final r = await Session.I.dio.post('/api/method/manna_stock_get_status');
    final m = r.data is Map ? r.data['message'] : null;
    return m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};
  }

  /// Asks SAP for the latest stock and waits until the office server has
  /// fetched it. For a screen that has to SHOW the new figures — the order
  /// screen's reload — not just ask for them (11 Oct 2026).
  ///
  /// The same run sends any packing figure typed in the app into SAP's two
  /// UDFs where SAP had none (`Sync-HitechProductsToTreads.ps1 -PushPacking`).
  ///
  /// Returns once the fetch has finished. Throws, with a sentence for the
  /// rep, when it failed or when the office server has not picked it up
  /// within [giveUpAfter]; the request stays saved and runs when it does.
  static Future<void> syncStockAndWait({
    Duration pollEvery = const Duration(seconds: 4),
    Duration giveUpAfter = const Duration(minutes: 4),
  }) async {
    // Kept with no signal: there is nothing to wait for until it is asked,
    // and the order screen carries on with the stock it already has.
    if ((await requestStockSync())['kept'] == true) return;
    final since = DateTime.now();
    while (true) {
      await Future<void>.delayed(pollEvery);
      final status = '${(await stockSyncStatus())['status'] ?? ''}';
      if (status == 'Failed') {
        throw Exception('The stock sync with SAP did not finish cleanly. '
            'Try again in a minute.');
      }
      if (status != 'Queued' && status != 'Running') return;
      if (DateTime.now().difference(since) > giveUpAfter) {
        throw Exception('Still waiting on the office server for stock. Your '
            'request is saved and will run when it picks it up.');
      }
    }
  }

  /// Raise the order flag after an order becomes approved, without holding
  /// the caller up.
  ///
  /// The approval is already saved and must stand whether this lands or not,
  /// so it is not awaited. But nothing sweeps approved orders up on a timer any
  /// more, so a failure is logged rather than eaten: the order then waits for
  /// the next press of Sync. The dashboard does the same in `decideOrder`.
  static void _askSapForApprovedOrder(String what) {
    unawaited(_requestOrderSyncNow().then<void>((_) {}).catchError((Object e) {
      debugPrint('$what: approved, but SAP could not be asked to pick it up - press Sync. $e');
    }));
  }

  /// Every condition this rep owes, across all their customers.
  ///
  /// The customer screen shows one shop's conditions; this is the rep's own
  /// list, which is the only view that answers "what do I still owe?". A rep
  /// with an obligation on a shop they are not visiting today would otherwise
  /// never see it until the deadline had passed.
  ///
  /// Open and Awaiting Review first, soonest deadline first — what is still
  /// owed, in the order it falls due. Closed ones are kept but sink to the
  /// bottom: the record of what was demanded and whether it was met is the
  /// point of keeping them.
  static Future<List<Map<String, dynamic>>> myCreditConditions() async {
    final rep = Session.I.salesPerson;
    if (rep == null || rep.isEmpty) return const [];
    return _list('Manna Credit Condition',
        fields: '["name","customer","customer.customer_name as customer_name",'
            '"sales_person","sales_order","condition",'
            '"due_date","status","set_by","set_on","response","responded_on",'
            '"close_note","closed_by","closed_on"]',
        filters: '[["sales_person","=","$rep"]]',
        orderBy: 'status asc, due_date asc');
  }

  /// A manager opened an order waiting for them: the rep sees a double tick.
  /// The manna_order_seen Server Script decides who may and writes it once.
  /// Best effort — a missed tick must never stop the manager reading it.
  static void markOrderSeen(String order, String poStatus) {
    const waiting = {
      'Pending Approval',
      'PO Uploaded - Pending Approval',
      'Pending Rate Approval',
    };
    if (!waiting.contains(poStatus)) return;
    Session.I.dio
        .post('/api/method/manna_order_seen', data: {'order': order})
        .then((_) {}, onError: (_) {});
  }

  /// The rep's answer. Moves it to Awaiting Review — the rep says what they
  /// did, the GM decides whether that settles it.
  ///
  /// The answer is also written to the order's thread (25 Sep 2026), so it
  /// arrives on the order in the GM's follow-up and every answer is kept —
  /// the condition's `response` only ever holds the latest. Best-effort after
  /// the answer itself is saved: the rep must not be told their answer failed
  /// when it reached the condition.
  static Future<void> respondToCondition(String name, String response,
      {String? salesOrder, String? customer, String? respondedOn}) async {
    await _put('Manna Credit Condition', name, {
      'response': response,
      // When the rep answered, when it is sent later from the outbox.
      'responded_on': respondedOn ?? nowStamp(),
      'status': 'Awaiting Review',
    });
    await _postThreadComment(
        salesOrder: salesOrder,
        customer: customer,
        role: 'rep',
        text: response);
    await OfflineCache.clear();
  }

  /// One entry on an order's thread, as `role`. Swallows its own failure —
  /// every caller has already saved the thing that matters.
  static Future<void> _postThreadComment({
    required String? salesOrder,
    required String? customer,
    required String role,
    required String text,
  }) async {
    final order = (salesOrder ?? '').trim();
    final authorRole = commentAuthorRole(role);
    if (order.isEmpty || order == 'null' || authorRole == null) return;
    try {
      await Session.I.dio.post(_res('Manna Credit Comment'), data: {
        'sales_order': order,
        if ((customer ?? '').isNotEmpty && customer != 'null')
          'customer': customer,
        'author': Session.I.salesPersonLabel ??
            Session.I.salesPerson ??
            Session.I.email,
        'author_role': authorRole,
        'posted_on': nowStamp(),
        'comment': text.trim(),
      });
    } catch (e) {
      debugPrint('Saved, but could not add it to the order thread: $e');
    }
  }

  /// The GM's decision. [closed] false sends it back to the rep.
  ///
  /// Only the GM closes one. The person under an obligation declaring it
  /// satisfied is not accountability, and this is the door that enforces it —
  /// the screen hides the button, and there is no Server Script behind it.
  ///
  /// A note given when sending one back also goes on the order's thread, so
  /// the rep reads why under the condition — the card only ever showed a
  /// note on closing (credit_commitment.json → follow_up).
  static Future<void> _decideConditionNow(String name,
      {required bool closed,
      String? note,
      String? salesOrder,
      String? customer}) async {
    if (!Session.I.isGM) {
      throw Exception('Only the general manager can close a credit condition.');
    }
    await _put('Manna Credit Condition', name, {
      'status': closed ? 'Closed' : 'Open',
      if (note != null && note.trim().isNotEmpty) 'close_note': note.trim(),
      'closed_by': closed ? (Session.I.salesPersonLabel ?? Session.I.salesPerson ?? Session.I.email) : '',
      'closed_on': closed ? nowStamp() : '',
    });
    if (!closed && note != null && note.trim().isNotEmpty) {
      await _postThreadComment(
          salesOrder: salesOrder,
          customer: customer,
          role: 'general_manager',
          text: 'Sent back: ${note.trim()}');
    }
    await OfflineCache.clear();
  }

  // -------- Comments on the rep's commitment --------
  //
  // While an over-limit order waits, the sales manager and the GM may add what
  // they know beside the rep's commitment. The GM reads them before deciding,
  // and the rep reads them under the condition the approval makes. One
  // `Manna Credit Comment` each, so two managers writing at once cannot
  // overwrite each other. The dashboard's twins are in client.ts.

  /// `_list` with an `in` filter over a list that grows with the data.
  ///
  /// Frappe Cloud refuses a request line over about 4 KB with a bare nginx
  /// 400 before Frappe is consulted — the dashboard's stock page went blank on
  /// exactly that on 18 September 2026 (see `listDocsIn` in client.ts). Order
  /// names are about twenty characters each once quoted, so sixty to a request
  /// stays well clear.
  static Future<List<Map<String, dynamic>>> _listIn(
      String doctype, String field, List<String> values,
      {required String fields, String orderBy = 'creation desc'}) async {
    final ids = values.where((s) => s.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return const [];
    const size = 60;
    final chunks = [
      for (var i = 0; i < ids.length; i += size)
        ids.sublist(i, i + size < ids.length ? i + size : ids.length),
    ];
    final pages = await Future.wait([
      for (final chunk in chunks)
        _list(doctype,
            fields: fields,
            filters: '[["$field","in",${_inList(chunk)}]]',
            orderBy: orderBy),
    ]);
    return [for (final p in pages) ...p];
  }

  /// Every comment on these orders, oldest first — a conversation reads
  /// forwards. Chunks come back each in order but not with each other, so the
  /// sort is done here, on the naming series, which only ever counts up.
  static Future<List<Map<String, dynamic>>> creditComments(
      List<String> salesOrders) async {
    final rows = await _listIn('Manna Credit Comment', 'sales_order', salesOrders,
        fields: '["name","sales_order","customer","author","author_role",'
            '"posted_on","comment"]',
        orderBy: 'creation asc');
    return [...rows]..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
  }

  /// Who may comment is `orderActions(...).comment`, asked here of the order
  /// as stored: the sales manager and the GM, until the order is approved.
  static Future<void> _addCreditCommentNow({
    required String salesOrder,
    required String comment,
  }) async {
    final text = comment.trim();
    if (text.isEmpty) throw Exception(kCommentEmpty);
    final order = await getOrder(salesOrder);
    final role =
        orderRoleOf(isGM: Session.I.isGM, isManager: Session.I.isManager);
    if (!orderActions(
            role: role, poStatus: order['custom_po_status'], overLimit: false)
        .comment) {
      throw Exception('Comments close once an order is approved — anything '
          'more belongs on the condition.');
    }
    final r = await Session.I.dio.post(_res('Manna Credit Comment'), data: {
      'sales_order': salesOrder,
      'customer': order['customer'],
      'author': Session.I.salesPersonLabel ??
          Session.I.salesPerson ??
          Session.I.email,
      'author_role':
          role == 'general_manager' ? 'General Manager' : 'Sales Manager',
      'posted_on': nowStamp(),
      'comment': text,
    });
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  // -------- The GM's follow-up (2 Dec 2026) --------
  //
  // The dashboard's `listFollowUps` and `addFollowUpNote` in client.ts, read
  // the same way: every order the GM approved (`custom_gm_approved_by` set,
  // which a rejection or an edit clears), plus any order a condition points
  // at, so one approved before the stamp still shows its history. How the
  // screen sorts them is core/follow_up.dart.

  static const String _followUpOrderFields =
      '["name","customer","customer_name","custom_sales_person",'
      '"custom_company","grand_total","transaction_date","custom_po_status",'
      '"custom_order_placed_at","custom_credit_commitment",'
      '"custom_credit_commitment_due","custom_gm_approved_by",'
      '"custom_gm_approved_on","custom_sap_sales_order",'
      '"custom_sap_sales_order_status","custom_sap_invoice",'
      '"custom_sap_invoice_date","custom_mt_sales_order","delivery_date",'
      '"custom_mt_sync_error","custom_mt_invoice","custom_sap_order_status",'
      '"custom_sap_sync_error"]';

  static const String _conditionFields =
      '["name","customer","sales_person","sales_order","condition",'
      '"due_date","status","set_by","set_on","response","responded_on",'
      '"close_note","closed_by","closed_on"]';

  /// Every order to follow up, with its conditions and its thread. Each row
  /// is `{order, conditions, comments}`.
  static Future<List<Map<String, dynamic>>> getFollowUps() async {
    final res = await Future.wait([
      _list('Sales Order',
          fields: _followUpOrderFields,
          filters: '[["custom_gm_approved_by","is","set"]]',
          orderBy: 'custom_gm_approved_on desc'),
      _list('Manna Credit Condition',
          fields: _conditionFields, orderBy: 'status asc, due_date asc'),
    ]);
    final approved = res[0];
    final conditions = res[1];
    final have = {for (final r in approved) '${r['name']}'};
    final missing = {
      for (final c in conditions)
        if (_isSet(c['sales_order']) && !have.contains('${c['sales_order']}'))
          '${c['sales_order']}',
    }.toList();
    final extra = missing.isEmpty
        ? const <Map<String, dynamic>>[]
        : await _listIn('Sales Order', 'name', missing,
            fields: _followUpOrderFields);
    final rows = [...approved, ...extra];
    final comments = await creditComments([for (final r in rows) '${r['name']}'])
        .catchError((_) => const <Map<String, dynamic>>[]);
    return [
      for (final r in rows)
        {
          'order': r,
          'conditions': [
            for (final c in conditions)
              if ('${c['sales_order']}' == '${r['name']}') c,
          ],
          'comments': [
            for (final c in comments)
              if ('${c['sales_order']}' == '${r['name']}') c,
          ],
        },
    ];
  }

  /// One order's follow-up: the order, its conditions and its thread.
  static Future<Map<String, dynamic>> getFollowUp(String salesOrder) async {
    final res = await Future.wait([
      _list('Sales Order',
          fields: _followUpOrderFields,
          filters: '[["name","=","$salesOrder"]]',
          limit: 1),
      _list('Manna Credit Condition',
          fields: _conditionFields,
          filters: '[["sales_order","=","$salesOrder"]]',
          orderBy: 'creation asc'),
      creditComments([salesOrder]),
    ]);
    if (res[0].isEmpty) throw Exception('That order could not be found.');
    return {'order': res[0].first, 'conditions': res[1], 'comments': res[2]};
  }

  /// Only the GM writes follow-up notes, and at any stage — after SAP has the
  /// order too (credit_commitment.json → follow_up). The screen hides the box
  /// from anyone else; this refuses them.
  static Future<void> _addFollowUpNoteNow({
    required String salesOrder,
    required String comment,
    String? customer,
  }) async {
    final text = comment.trim();
    if (text.isEmpty) throw Exception(kCommentEmpty);
    final role =
        orderRoleOf(isGM: Session.I.isGM, isManager: Session.I.isManager);
    if (!mayAddFollowUpNote(role)) {
      throw Exception('Only the general manager adds follow-up notes.');
    }
    // The screen hands over the customer it already read. Reading it again
    // here broke a note made with no signal (2 Dec 2026 review): getOrder is
    // never kept for the GM's follow-ups, so the rehearsal stopped before the
    // POST and the note did not show until it was sent. A kept note without
    // one asks the server when it is sent, with a signal.
    final cust = _isSet(customer)
        ? customer!.trim()
        : '${(await getOrder(salesOrder))['customer'] ?? ''}';
    final r = await Session.I.dio.post(_res('Manna Credit Comment'), data: {
      'sales_order': salesOrder,
      'customer': cust,
      'author': Session.I.salesPersonLabel ??
          Session.I.salesPerson ??
          Session.I.email,
      'author_role': commentAuthorRole(role),
      'posted_on': nowStamp(),
      'comment': text,
    });
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  // -------- The GM's Product Sales (2 Dec 2026) --------
  //
  // The dashboard's `getSoldLines` (client/src/api/productSales.ts): every
  // order line raised between two dates, less cancelled and Rejected. The
  // lines come in the same request as the orders, because `Sales Order Item`
  // answers 403 on its own endpoint (§4).

  static Future<List<SoldLine>> getSoldLines(String from, String to) async {
    const child = '`tabSales Order Item`';
    final rows = await _list('Sales Order',
        fields: json.encode([
          'name',
          'transaction_date',
          'custom_company',
          'custom_sales_person',
          '$child.item_code',
          '$child.item_name',
          '$child.amount',
          '$child.custom_total_weight',
          '$child.custom_rolls',
          '$child.qty',
          '$child.uom',
          '$child.rate',
          '$child.custom_rate_per_kg',
        ]),
        filters: json.encode([
          ['transaction_date', 'between', [from, to]],
          ['docstatus', '!=', 2],
          ['custom_po_status', '!=', 'Rejected'],
        ]),
        orderBy: '`tabSales Order`.transaction_date asc');
    // A refused field list comes back as parent rows with no lines; say so
    // rather than show a month with nothing sold.
    if (rows.isNotEmpty && rows.every((r) => !r.containsKey('item_code'))) {
      throw Exception('The order lines could not be read for this login.');
    }
    return [
      for (final r in rows)
        if (_isSet(r['item_code'])) SoldLine.fromRow(r),
    ];
  }

  /// The conditions made from one order, for the follow-up line on the
  /// order's own screen. The conversation itself is read on My Conditions —
  /// the order screen only says where things stand and links there.
  static Future<List<Map<String, dynamic>>> conditionsForOrder(
      String salesOrder) {
    if (salesOrder.isEmpty) return Future.value(const []);
    return _list('Manna Credit Condition',
        fields: '["name","customer","sales_person","sales_order","condition",'
            '"due_date","status","set_by","response","responded_on",'
            '"close_note","closed_on"]',
        filters: '[["sales_order","=","$salesOrder"]]',
        orderBy: 'creation asc');
  }

  /// The rep's own words on each of these orders, keyed by order.
  ///
  /// The condition the GM approved may be reworded; this is what the rep
  /// originally wrote, shown beside it so they can see what changed.
  static Future<Map<String, String>> commitmentsFor(
      List<String> salesOrders) async {
    final rows = await _listIn('Sales Order', 'name', salesOrders,
        fields: '["name","custom_credit_commitment"]');
    return {
      for (final r in rows)
        if (hasCommitment(r['custom_credit_commitment']))
          '${r['name']}': '${r['custom_credit_commitment']}'.trim(),
    };
  }

  // -------- Duplicate orders, edit count, deletion --------
  //
  // All three were asked for on 21 August 2026. The rule behind the first is in
  // core/duplicate_order.dart and pinned by shared/fixtures/duplicate_order.json.

  /// Item codes on the customer's other OPEN orders, keyed by order name.
  ///
  /// One document read per order, because `Sales Order Item` cannot be listed
  /// directly on this site — it answers 403, see CLAUDE.md section 4. That is
  /// why this runs when an order is SAVED and not while a list renders.
  ///
  /// Capped at the ten most recent. A customer with more open orders than that
  /// has a bigger problem than a duplicate warning, and ten document reads is
  /// already the most a rep should wait through on a shop counter.
  static Future<Map<String, List<String>>> _openOrderItems({
    required String customer,
    required String excluding,
  }) async {
    if (customer.isEmpty) return {};
    final heads = await _list('Sales Order',
        fields: '["name","custom_production_status","docstatus",'
            '"custom_sap_sales_order","custom_sap_invoice"]',
        filters: '[["customer","=","$customer"]]',
        orderBy: 'creation desc',
        limit: 40);

    final out = <String, List<String>>{};
    for (final h in heads) {
      if (out.length >= 10) break;
      final name = '${h['name']}';
      if (name == excluding) continue;
      // Cancelled is docstatus 2. Dispatched is done with — which, once SAP
      // has the order, means invoiced (see isOrderComplete). Both are filtered
      // here rather than in the query: an unset status reads back three
      // different ways and a SQL "!=" would silently drop those rows, which
      // are exactly the open orders this is looking for.
      if (_toInt(h['docstatus']) == 2) continue;
      if (isOrderComplete(h)) continue;

      try {
        final doc = await getOrder(name);
        final items = ((doc['items'] as List?) ?? const [])
            .cast<Map<String, dynamic>>();
        out[name] = items.map((i) => '${i['item_code'] ?? ''}').toList();
      } catch (_) {
        // One unreadable order is not a reason to give up on the warning.
      }
    }
    return out;
  }

  /// Work out whether [orderName] repeats a customer's open order, and store it.
  ///
  /// Best-effort and never rethrows: this runs after the order has already been
  /// saved, and a warning that could not be computed must not surface as a
  /// failure to save. The rep would have no idea what had actually happened to
  /// their order.
  static Future<void> refreshDuplicateFlag(String orderName) async {
    try {
      final doc = await getOrder(orderName);
      final mine = ((doc['items'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map((i) => '${i['item_code'] ?? ''}')
          .toList();

      final others = await _openOrderItems(
          customer: '${doc['customer'] ?? ''}', excluding: orderName);
      final found = findDuplicate(mine: mine, otherOpenOrders: others);

      final was = '${doc['custom_duplicate_of'] ?? ''}'.trim();
      final now = found?.order ?? '';
      if (was == now) return;

      await _put('Sales Order', orderName, {
        'custom_duplicate_of': now,
        // A dismissal covers the overlap the rep actually looked at. Pointing
        // at a DIFFERENT order is new information and deserves a fresh look;
        // re-flagging the same one would nag somebody who already decided.
        'custom_duplicate_ignored': 0,
      });
      await OfflineCache.clear();
    } catch (_) {
      // Left as it was. The order itself is saved, which is what matters.
    }
  }

  /// The rep has seen the duplicate warning and wants it gone.
  ///
  /// Stored on the order, not the phone, so it stays dismissed on every device
  /// and survives a reinstall.
  static Future<void> _ignoreDuplicateNow(String orderName) async {
    await _put('Sales Order', orderName, {'custom_duplicate_ignored': 1});
    await OfflineCache.clear();
  }

  /// Count one more rep edit against the order.
  ///
  /// Read-then-write rather than a server-side increment, because this site has
  /// no Server Scripts. Two edits racing would lose one count, which is a price
  /// worth paying for a figure that exists to say "this has been changed a lot".
  static Future<void> bumpEditCount(String orderName) async {
    try {
      final doc = await getOrder(orderName);
      final n = _toInt(doc['custom_edit_count']);
      await _put('Sales Order', orderName, {'custom_edit_count': n + 1});
    } catch (_) {
      // Never the reason an edit fails.
    }
  }

  /// Delete an order the rep raised and no longer wants.
  ///
  /// Nothing has to be released first any more. A draft order holds no stock:
  /// it is not in SAP until it is approved, and it is SAP that commits stock
  /// against an order. Deleting one leaves nothing behind.
  ///
  /// The caller decides who may do this; [canDeleteOrder] in core/order_rules
  /// is the rule.
  static Future<void> _deleteOrderNow(String orderName) async {
    // Checked against the order as stored, like an edit (26 Sep 2026): the
    // sales manager may have sent it to the GM while this screen sat open, and
    // an escalated or GM-approved order is not the rep's to throw away.
    // The same holds for a delete kept while the phone had no signal: it is
    // only asked here, when it is sent, so an order approved or sent to SAP
    // in the meantime is refused on the server's figures (14 Dec 2026, when
    // the sales manager gained the right to delete).
    final stored = await getOrder(orderName);
    final refusal = orderDeleteRefusal(stored);
    if (refusal.isNotEmpty) throw Exception(refusal);
    final r = await Session.I.dio.delete('${_res('Sales Order')}/$orderName');
    if (r.statusCode != 200 && r.statusCode != 202) {
      throw Exception(_frappeError(r));
    }
    await OfflineCache.clear();
  }

  // -------- Leads --------
  static Future<List<Map<String, dynamic>>> getLeads() {
    return _cachedRows(
        CacheKeys.leads,
        () => _visibleRows(
            'Lead', kFieldLeadOwner,
            // The location fields belong here even though the list does not
            // draw them. The detail screen is built from this row, so leaving
            // them out made a captured location vanish the moment a rep left
            // the screen and came back — it read the absent status as "Not
            // Captured" and asked them to do it again.
            //
            // The owner too: a manager's list holds the whole team's leads
            // (14 Nov 2026), and a lead with no name on it is a lead nobody
            // can be asked about (11 Dec 2026).
            fields:
                '["name","lead_name","company_name","mobile_no","email_id","custom_gstin","custom_address","custom_payment_terms","territory","custom_sales_route","status","custom_location_status","custom_latitude","custom_longitude","custom_verified_latitude","custom_verified_longitude","modified","$kFieldLeadOwner"]'))
        .then((rows) => LocalCaptures.overlay('Lead', rows));
  }

  /// Sets who a lead belongs to. UAE only (see `core/visibility.dart`) —
  /// callers must check `canAssignOwner` first; this does not re-check it.
  static Future<void> _assignLeadOwnerNow(String leadName, String rep) async {
    await _put('Lead', leadName, {kFieldLeadOwner: rep});
    await OfflineCache.clear();
  }

  static Future<String> _createLeadNow({
    required String leadName,
    String? company,
    String? mobile,
    String? email,
    String? gstin,
    String? address,
    String? paymentTerms,
    String? territory,
    String? salesRoute,
  }) async {
    final body = <String, dynamic>{
      'lead_name': leadName,
      'custom_sales_person': Session.I.salesPerson,
      'status': 'Lead',
    };
    void put(String key, String? v) {
      if (v != null && v.trim().isNotEmpty) body[key] = v.trim();
    }
    put('company_name', company);
    put('mobile_no', mobile);
    put('email_id', email);
    put('custom_gstin', gstin);
    put('custom_address', address);
    put('custom_payment_terms', paymentTerms);
    put('territory', territory);
    put('custom_sales_route', salesRoute);
    final r = await Session.I.dio.post(_res('Lead'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  /// Edits an existing lead. Blank values clear the field, so the whole
  /// editable set is sent every time.
  static Future<Map<String, dynamic>> updateLead({
    required String name,
    required String leadName,
    String? company,
    String? mobile,
    String? email,
    String? gstin,
    String? address,
    String? paymentTerms,
    String? territory,
    String? salesRoute,
  }) async {
    final body = <String, dynamic>{'lead_name': leadName.trim()};
    void put(String key, String? v) => body[key] = (v ?? '').trim();
    put('company_name', company);
    put('mobile_no', mobile);
    put('email_id', email);
    put('custom_gstin', gstin);
    put('custom_address', address);
    put('custom_payment_terms', paymentTerms);
    put('territory', territory);
    put('custom_sales_route', salesRoute);
    final r = await Session.I.dio.put(_res('Lead') + '/$name', data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      final d = (r.data is Map) ? r.data['data'] : null;
      return d is Map<String, dynamic> ? d : body;
    }
    throw Exception(_frappeError(r));
  }

  static Future<List<Map<String, dynamic>>> getLeadOrders({String? lead}) {
    final rep = Session.I.salesPerson;
    final f = <String>[];
    if (rep != null && rep.isNotEmpty) f.add('["sales_person","=","$rep"]');
    if (lead != null) f.add('["lead","=","$lead"]');
    final filters = f.isEmpty ? null : '[${f.join(',')}]';
    return _list('Lead Order',
        fields: '["name","lead","lead_name","order_date","delivery_date",'
            '"total_amount","status","po_number","custom_rate_approved",'
            '"custom_order_placed_at","sales_person"]',
        filters: filters,
        orderBy: 'creation desc');
  }

  static Future<Map<String, dynamic>> getLeadOrder(String name) async {
    final r = await Session.I.dio.get(_res('Lead Order') + '/$name');
    final d = (r.data is Map) ? r.data['data'] : null;
    if (d is Map<String, dynamic>) return d;
    throw Exception(_frappeError(r));
  }

  static Future<String> _createLeadOrderNow({
    required String lead,
    required List<Map<String, dynamic>> items,
    required double total,
  }) async {
    final body = {
      'lead': lead,
      'sales_person': Session.I.salesPerson,
      'status': 'Pending Approval',
      'items': items,
      'total_amount': total,
    };
    final r = await Session.I.dio.post(_res('Lead Order'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<void> _uploadLeadOrderPONow({
    required String name,
    required String filePath,
    String? poNumber,
  }) async {
    await _uploadPhotoNow(
        docname: name,
        fieldname: 'po_attachment',
        filePath: filePath,
        doctype: 'Lead Order',
        filename: 'signed_po.jpg');
    final body = <String, dynamic>{'status': 'PO Uploaded'};
    if (poNumber != null && poNumber.trim().isNotEmpty) {
      body['po_number'] = poNumber.trim();
    }
    final r = await Session.I.dio.put(_res('Lead Order') + '/$name', data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  static Future<List<Map<String, dynamic>>> getMyCollections() =>
      _cachedRows(
          CacheKeys.collections,
          () => _list('Collection Entry',
              fields:
                  '["name","customer","amount","mode_of_payment","collection_date"]',
              filters: _mineFilter(),
              limit: 50));

  // -------- What SAP says is to collect (27 Nov 2026) --------
  //
  // Manna Treads' A/R invoices and incoming payments, mirrored by B1iF into
  // `SAP Invoice` and `SAP Payment` (sap-b1if/erpnext/manna_sap_invoices.py,
  // manna_sap_payments.py). Read-only here; Sales User may read both.

  static const _sapInvoiceFields =
      '["name","customer","invoice_no","posting_date","due_date","total",'
      '"paid","balance","status"]';

  /// The open invoices of [customers] - what is left to collect.
  static Future<List<Map<String, dynamic>>> getOpenSapInvoices(
      List<String> customers) async {
    if (customers.isEmpty) return const [];
    return _list('SAP Invoice',
        fields: _sapInvoiceFields,
        filters: '[["customer","in",${_inList(customers)}],'
            '["status","=","Open"]]',
        orderBy: 'due_date asc',
        limit: 500);
  }

  /// One customer's invoices, newest first, open and closed.
  static Future<List<Map<String, dynamic>>> getSapInvoicesFor(
          String customer) =>
      _list('SAP Invoice',
          fields: _sapInvoiceFields,
          filters: '[["customer","=",${jsonEncode(customer)}]]',
          orderBy: 'posting_date desc',
          limit: 30);

  /// One customer's invoices for the customer screen and its statement PDF:
  /// EVERY open one, however old, plus the 30 newest of any status.
  ///
  /// Two reads, not [getSapInvoicesFor]'s one: that stops at the 30 newest,
  /// and the mirror still holds invoices from 2023 that are open - exactly
  /// the ones a statement must not leave off. Both are GETs, so both are kept
  /// for no signal like every other read.
  static Future<List<Map<String, dynamic>>> getSapInvoicesForStatement(
      String customer) async {
    final c = jsonEncode(customer);
    final open = await _list('SAP Invoice',
        fields: _sapInvoiceFields,
        filters: '[["customer","=",$c],["status","=","Open"]]',
        orderBy: 'due_date asc',
        limit: 500);
    final recent = await _list('SAP Invoice',
        fields: _sapInvoiceFields,
        filters: '[["customer","=",$c]]',
        orderBy: 'posting_date desc',
        limit: 30);
    final seen = <String>{};
    return [
      for (final r in [...open, ...recent])
        if (seen.add('${r['name']}')) r,
    ];
  }

  /// One customer's payments received in SAP, newest first.
  static Future<List<Map<String, dynamic>>> getSapPaymentsFor(
          String customer) =>
      _list('SAP Payment',
          fields: '["name","payment_no","posting_date","amount","mode",'
              '"status","invoices"]',
          filters: '[["customer","=",${jsonEncode(customer)}]]',
          orderBy: 'posting_date desc',
          limit: 20);

  /// The ERPNext Company this rep's orders belong to.
  ///
  /// This used to return whichever Company was created most recently, which
  /// meant every rep — Treads, Retreads and UAE alike — booked into the same
  /// one. On a site with an Indian company and a UAE company that quietly ran
  /// rupee orders through a dirham conversion and into the wrong cost centre.
  /// It follows the rep's unit now.
  ///
  /// The fallbacks matter: if the expected company has been renamed the app
  /// should still take the order rather than refuse to sell.
  /// The company the rep's orders are raised in. Kept for use with no signal
  /// (11 Nov 2026): the order screen loads it with the catalogue, and with no
  /// saved copy it failed the whole screen — no order could be typed offline.
  static Future<String> getCompany() async {
    // Never read on this phone yet and no signal: the unit names its company.
    // An order kept on the phone is sent later through this again anyway.
    final Cached<String> cached;
    try {
      cached = await _readCompany();
    } catch (e) {
      final guess = companyForUnit(Session.I.company);
      if (isNetworkFailure(e) && guess.isNotEmpty) return guess;
      rethrow;
    }
    return cached.value;
  }

  static Future<Cached<String>> _readCompany() {
    return OfflineCache.read<String>(
      'company:${Session.I.company ?? ''}',
      () async {
        final list = await _list('Company', fields: '["name"]');
        final names = list.map((e) => e['name'] as String).toList();
        if (names.isEmpty) return '';
        final wanted = companyForUnit(Session.I.company);
        return names.firstWhere(
          (n) => n == wanted,
          orElse: () => names.firstWhere(
              (n) => !n.toLowerCase().contains('demo'),
              orElse: () => names.first),
        );
      },
      decode: (j) => '${j ?? ''}',
    );
  }

  static Future<List<String>> getModesOfPayment() async {
    try {
      final list = await _list('Mode of Payment', fields: '["name"]');
      final modes = list.map((e) => e['name'] as String).toList();
      if (modes.isNotEmpty) return modes;
    } catch (_) {}
    return const ['Cash', 'Cheque', 'Credit Card', 'Wire Transfer', 'Bank Draft'];
  }

  static Future<String> _createSalesVisitNow({
    required String customer,
    required String salesPerson,
    required double lat,
    required double lng,
    String purpose = 'General',
    String? trip,
    String? site,
  }) async {
    final stamp =
    nowStamp();
    final body = {
      'visit_date': stamp.substring(0, 10),
      'sales_person': salesPerson,
      'customer': customer,
      'visit_purpose': purpose,
      'visit_status': 'Checked In',
      'check_in_time': stamp,
      'check_in_latitude': lat,
      'check_in_longitude': lng,
      if (trip != null && trip.isNotEmpty) 'custom_trip': trip,
      if (site != null && site.isNotEmpty) 'custom_site': site,
    };
    final r = await Session.I.dio.post(_res('Sales Visit'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<Map<String, dynamic>?> getOpenVisit(
      {String? customer, String? lead}) async {
    final rep = Session.I.salesPerson;
    if (rep == null) return null;
    // The server's day, as the visit was stamped with — not the phone's.
    final day = today();
    final party = customer != null
        ? '["customer","=","$customer"]'
        : '["custom_lead","=","$lead"]';
    final list = await _list('Sales Visit',
        fields:
        '["name","check_in_time","check_in_latitude","check_in_longitude"]',
        filters:
        '[["sales_person","=","$rep"],["visit_date","=","$day"],["check_out_time","is","not set"],$party]',
        orderBy: 'check_in_time desc',
        limit: 1);
    return list.isEmpty ? null : list.first;
  }

  /// This rep's last finished visit at one party today, or null.
  ///
  /// What the visit card shows once the rep has punched out. It used to hold
  /// the minutes in the screen's own memory, so leaving the shop's screen and
  /// coming back wiped them — and a rep who had just punched out was told
  /// "Not on a visit" with no trace of the visit, and reasonably took it as
  /// lost.
  static Future<Map<String, dynamic>?> getLastClosedVisit(
      {String? customer, String? lead}) async {
    final rep = Session.I.salesPerson;
    if (rep == null) return null;
    final party = customer != null
        ? '["customer","=","$customer"]'
        : '["custom_lead","=","$lead"]';
    final list = await _list('Sales Visit',
        fields:
        '["name","check_in_time","check_out_time","custom_duration_minutes"]',
        filters:
        '[["sales_person","=","$rep"],["visit_date","=","${today()}"],["check_out_time","is","set"],$party]',
        orderBy: 'check_out_time desc',
        limit: 1);
    return list.isEmpty ? null : list.first;
  }

  /// This rep's open visit anywhere, or null when they are not on one.
  ///
  /// A rep can only be in one shop at a time, so only one visit may be open.
  /// Leaving one running while starting another produces two overlapping
  /// visits, and the first then reads as however long it took the rep to
  /// notice — which is not how long they were in the shop.
  ///
  /// Restricted to today for the same reason the per-party lookup is: a visit
  /// somebody forgot to close last week should not stop them working this
  /// morning. Those are cleaned up separately.
  ///
  /// [withLabel] false skips the second round trip that resolves the party's
  /// readable name — for a caller that only needs the docname, such as the
  /// customer list pinning the row, and already has every name in hand.
  ///
  /// With no signal it answers with the last open visit the phone saw today,
  /// rather than throwing. A rep who punched in at one shop and lost signal
  /// on the way to the next must still be told they are checked in at the
  /// first — the punch queue relies on it, since an offline punch-in is
  /// otherwise judged against nothing. Yesterday's copy is never served.
  static Future<Map<String, dynamic>?> getAnyOpenVisit(
      {bool withLabel = true}) async {
    final rep = Session.I.salesPerson;
    if (rep == null) return null;
    // The server's day: a visit is stamped off its clock, and a phone set to
    // the wrong date would otherwise never find the one it just opened.
    final day = today();
    final cached = await OfflineCache.read<Map<String, dynamic>?>(
      CacheKeys.openVisit(rep),
      () async {
        final list = await _list('Sales Visit',
            fields: '["name","check_in_time","customer","custom_lead"]',
            filters: '[["sales_person","=","$rep"],["visit_date","=","$day"],'
                '["check_out_time","is","not set"]]',
            orderBy: 'check_in_time desc',
            limit: 1);
        if (list.isEmpty) return null;
        if (withLabel) return _withPartyLabel(list.first);
        // This answer is also the offline copy, which the punch card quotes
        // as "still checked in at …". Keep the label an earlier read put on
        // the same visit, or the customer list's unlabelled read leaves a
        // lead's docname in that sentence.
        final prev = (await OfflineCache.peek<Map<String, dynamic>>(
                CacheKeys.openVisit(rep), decodeDoc))
            ?.value;
        final label = prev?['party_label'];
        return (label != null && prev?['name'] == list.first['name'])
            ? {...list.first, 'party_label': label}
            : list.first;
      },
      decode: (j) => j is Map ? Map<String, dynamic>.from(j) : null,
    );
    final v = cached.value;
    if (v == null) return null;
    final checkedIn = '${v['check_in_time'] ?? ''}';
    return checkedIn.startsWith(day) ? v : null;
  }

  /// Put a readable party name on a visit, under `party_label`.
  ///
  /// A visit stores the party as a **docname**, and for a lead that is
  /// `CRM-LEAD-2026-02014`. Telling a rep they are "still checked in at
  /// CRM-LEAD-2026-02014" names nothing they can recognise while they are
  /// standing in front of the next customer, which is the moment this message
  /// exists for.
  ///
  /// Resolved once here so the three places that say it — the punch-in guard,
  /// the still-checked-in dialog and the checked-in-elsewhere banner — cannot
  /// each fall back differently.
  ///
  /// Falls back to the docname on any failure. An ugly identifier still tells
  /// a rep WHICH place to go and punch out of; no name at all does not.
  static Future<Map<String, dynamic>> _withPartyLabel(
      Map<String, dynamic> visit) async {
    final customer = '${visit['customer'] ?? ''}'.trim();
    final lead = '${visit['custom_lead'] ?? ''}'.trim();
    final id = customer.isNotEmpty ? customer : lead;
    if (id.isEmpty || id == 'null') return visit;

    visit['party_label'] = id;
    try {
      final rows = customer.isNotEmpty
          ? await _list('Customer',
              fields: '["name","customer_name"]',
              filters: '[["name","=","$customer"]]',
              limit: 1)
          : await _list('Lead',
              fields: '["name","lead_name","company_name"]',
              filters: '[["name","=","$lead"]]',
              limit: 1);
      if (rows.isNotEmpty) {
        final r = rows.first;
        final label = customer.isNotEmpty
            ? '${r['customer_name'] ?? ''}'
            : '${r['lead_name'] ?? r['company_name'] ?? ''}';
        if (label.trim().isNotEmpty && label.trim() != 'null') {
          visit['party_label'] = label.trim();
        }
      }
    } catch (_) {
      // Keeps the docname set above.
    }
    return visit;
  }

  /// Every place a visit to this party may legitimately be punched at.
  ///
  /// The party's own registered pin, plus each of its sites — a customer with
  /// a shop and a godown is two drops, and a rep at the godown is not in the
  /// wrong place.
  ///
  /// Verified coordinates are preferred, falling back to the captured ones.
  /// A rep's capture waits on their manager, and refusing every punch until
  /// that queue is cleared would stop the work the queue exists to record.
  static Future<List<RegisteredPlace>> registeredPlacesFor(
      {String? customer, String? lead}) async {
    final out = <RegisteredPlace>[];

    // Read as the maps read it, so the pin a rep is judged by is the pin
    // they are shown — see core/party_location.dart.
    void addFrom(Map<String, dynamic> d, String label, String prefix) {
      final p = partyLatLng(d, prefix: prefix);
      if (p != null) out.add(RegisteredPlace(label, p.lat, p.lng));
    }

    try {
      if (customer != null && customer.isNotEmpty) {
        addFrom(await getCustomerDoc(customer), customer, 'custom_');
        for (final s in await getCustomerSites(customer)) {
          addFrom(s, '${s['site_name'] ?? 'site'}', '');
        }
      } else if (lead != null && lead.isNotEmpty) {
        final d = await getLeadDoc(lead);
        addFrom(d, '${d['lead_name'] ?? lead}', 'custom_');
        for (final s in await getLeadSites(lead)) {
          addFrom(s, '${s['site_name'] ?? 'site'}', '');
        }
      }
    } catch (_) {
      // Whatever was gathered before the failure still counts. An empty list
      // reads as "cannot tell", which the caller treats as permission rather
      // than refusal.
    }
    return out;
  }

  /// [at] is the moment of the punch, `yyyy-MM-dd HH:mm:ss`; omitted, it is
  /// now. A punch sent from the queue passes its own, so it records when the
  /// rep was there. [trip] likewise: the trip running at the punch, not
  /// whichever is running when it arrives.
  ///
  /// Stamped off the server's clock. This took `DateTime.now()` — the one
  /// punch in the app the rep's own clock decided.
  static Future<String> punchInVisit(
      {String? customer,
        String? lead,
        required double lat,
        required double lng,
        String? at,
        String? trip}) async {
    final rep = Session.I.salesPerson!;

    // One visit at a time. The screen checks this first and explains it
    // properly; this is the backstop, so a second visit cannot be opened by a
    // draft synced later or by a screen added in future that forgets.
    final open = await getAnyOpenVisit();
    if (open != null) {
      // The readable name, not the docname — see _withPartyLabel.
      final where = '${open['party_label'] ?? open['customer'] ?? open['custom_lead'] ?? ''}'
          .trim();
      throw Exception('You are still checked in'
          '${where.isEmpty ? '' : ' at $where'}. '
          'Punch out there before starting another visit.');
    }

    final stamp = at ?? nowStamp();
    // Link to the trip that's running, so the visit shows on the trip.
    if (trip == null) {
      try {
        trip = (await getActiveTrip())?['name'] as String?;
      } catch (_) {}
    }
    final body = {
      'visit_date': stamp.substring(0, 10),
      'sales_person': rep,
      if (customer != null) 'customer': customer,
      if (lead != null) 'custom_lead': lead,
      if (trip != null && trip.isNotEmpty) 'custom_trip': trip,
      'visit_status': 'Checked In',
      'check_in_time': stamp,
      'check_in_latitude': lat,
      'check_in_longitude': lng,
    };
    final r = await Session.I.dio.post(_res('Sales Visit'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      final name = r.data['data']['name'] as String;
      // What getAnyOpenVisit answers with when the signal goes next — the
      // shop the rep is now checked in at.
      await OfflineCache.write(CacheKeys.openVisit(rep), {
        'name': name,
        'check_in_time': stamp,
        'customer': customer,
        'custom_lead': lead,
      });
      return name;
    }
    throw Exception(_frappeError(r));
  }

  /// [at] as on [punchInVisit]. The minutes are measured from the check-in to
  /// [at], not to now — a punch-out sent an hour late must not add the hour
  /// spent looking for a signal to the time in the shop.
  static Future<double> punchOutVisit(
      {required String name,
        required double lat,
        required double lng,
        required String checkInTime,
        String? at}) async {
    final stamp = at ?? nowStamp();
    double mins = 0;
    try {
      final inT = DateTime.parse(checkInTime.replaceFirst(' ', 'T'));
      final outT = DateTime.parse(stamp.replaceFirst(' ', 'T'));
      mins = outT.difference(inT).inSeconds / 60.0;
      if (mins < 0) mins = 0;
    } catch (_) {}
    await _put('Sales Visit', name, {
      'check_out_time': stamp,
      'check_out_latitude': lat,
      'check_out_longitude': lng,
      'custom_duration_minutes': double.parse(mins.toStringAsFixed(1)),
      'visit_status': 'Completed',
    });
    // The open visit is cached for offline use; it is not open any more.
    await OfflineCache.write(CacheKeys.openVisit(Session.I.salesPerson), null);
    return mins;
  }

  /// Sends one order from the phone's queue and returns its number. The sender
  /// behind [PendingOrders.sendAll], for the home screen's automatic send and
  /// the Unsent Orders button alike.
  ///
  /// Lines saved with no signal take SAP's price now ([PendingOrders.
  /// priceFromSap]); a product SAP has no price for refuses the draft. A lost
  /// signal on the way propagates as a network failure, and the draft waits.
  /// Told when a kept order was sent at a SAP price other than the one the
  /// rep saw when they took it: (customer, total then, total sent).
  static void Function(String customer, double before, double after)?
      onRepriced;

  static Future<String> sendPendingOrder(PendingOrder saved) =>
      NetCache.liveOnly(() => _sendPendingOrderLive(saved));

  static Future<String> _sendPendingOrderLive(PendingOrder saved) async {
    // Against a lead made in the same dead zone: with its real name.
    final draft =
        PendingOrder.fromJson(await Outbox.resolve(saved.toJson())) ?? saved;
    var items = draft.items;
    if (draft.sapPending.isNotEmpty) {
      // SAP's price now, not the one on the phone when the order was taken
      // (the user, 13 Nov 2026). Read live: NetCache.liveOnly.
      final rates = await getSapRates(draft.customer, lead: draft.isLead);
      items = PendingOrders.priceFromSap(draft, rates);
    }
    final total = PendingOrders.totalOf(items);
    if (!draft.isLead) {
      // Credit judged again on the customer as they stand now. An order
      // taken under the limit on what the phone last saw may be over it
      // today, and an over-limit order does not go without the customer's
      // commitment — not with a signal, and not without one.
      final customer = await getCustomerDoc(draft.customer);
      if (commitmentRequired(customer, total) &&
          !hasCommitment(draft.commitment)) {
        throw const OrderRefused(kNeedsCommitmentNow);
      }
    }
    final before = PendingOrders.pricedTotal(draft);
    if (before != null && (before - total).abs() >= 0.5) {
      onRepriced?.call(draft.customerName, before, total);
    }
    if (draft.isLead) {
      return placeLeadOrder(
        lead: draft.customer,
        items: items,
        deliveryDate: draft.deliveryDate,
        total: total,
        deliveryMode: draft.deliveryMode,
        transportMode: draft.transportMode,
      );
    }
    final company = await getCompany();
    return placeOrder(
      customer: draft.customer,
      company: company,
      items: items,
      deliveryDate: draft.deliveryDate,
      commitment: draft.commitment,
      commitmentDue: draft.commitmentDue,
      deliveryMode: draft.deliveryMode,
      transportMode: draft.transportMode,
    );
  }

  /// Sends a field write now, or keeps it in the outbox when there is no
  /// signal (11 Nov 2026). True when it reached the server, false when it was
  /// kept; any other failure is thrown, as the write itself would have.
  ///
  /// Sent through [sendOutboxItem], the same function the outbox uses later,
  /// so the two paths cannot do different things.
  static Future<bool> sendOrQueue({
    required String kind,
    required String label,
    required Map<String, dynamic> args,
    Map<String, String> files = const {},
  }) async =>
      (await writeOrQueue(
              kind: kind,
              label: label,
              args: Map<String, dynamic>.from(args),
              files: files))
          .sent;

  // ------------------------------------------ every write, with or without --
  //
  // The user, 13 Nov 2026: "When the net is gone they must still be able to do
  // everything in the app ... once the net comes back it should send by
  // itself." Every write a screen can make is below. Each is sent at once when
  // it can be; when it cannot it is kept in the outbox, rehearsed on the phone
  // (see `DryRun` in net_cache.dart) so the screen carries on as it would
  // have, and sent later by the same `_...Now` function the live path runs —
  // its rules checked again against what the server says then.
  //
  // The kinds are stored on the phone. Renaming one strands whatever a phone
  // is holding under the old name, so add, never rename.

  /// Reads every list a screen opens on, so each one has a copy on the phone
  /// before the signal goes (13 Nov 2026). A screen first opened in a dead
  /// zone has nothing else to show. Called when the app has a signal — after
  /// sign-in and whenever what was kept has been sent — and at most every
  /// [_prewarmGap], one read at a time so a rep on one bar is not swamped.
  ///
  /// Every failure is ignored: this only fills the copies `NetCache` keeps.
  static Future<void> prewarm({bool force = false}) {
    final now = DateTime.now();
    if (!force &&
        _lastPrewarm != null &&
        now.difference(_lastPrewarm!) < _prewarmGap) {
      return Future.value();
    }
    if (_prewarming != null) return _prewarming!;
    _lastPrewarm = now;
    return _prewarming = _prewarm().whenComplete(() => _prewarming = null);
  }

  static const Duration _prewarmGap = Duration(minutes: 30);
  static DateTime? _lastPrewarm;
  static Future<void>? _prewarming;

  static Future<void> _prewarm() async {
    if (NetState.knownOffline || Session.I.email.isEmpty) return;
    final s = Session.I;
    final reads = <Future<Object?> Function()>[
      getCompany,
      getCustomers,
      getItems,
      getMyOrders,
      getLeads,
      getMyVisitsIncludingTagged,
      getMyTrips,
      getActiveTrips,
      getMyLeaves,
      getMyCollections,
      getMyExpenses,
      getModesOfPayment,
      getCustomerGroups,
      getMySalesRoutes,
      getMinimumStock,
      getItemRequests,
      getCreditPeriodRequests,
      getSapPaymentTerms,
      getTripRates,
      myCreditConditions,
      if (kPickListsReleased) getPickLists,
      if (s.salesPerson != null) () => getTodayAttendance(s.salesPerson!),
      if (s.salesPerson != null) () => getLeaveBalance(s.salesPerson!),
      // This month's calendar and target (13 Nov 2026): opened for the first
      // time in a dead zone, the calendar had nothing kept and showed every
      // day red, and the home card said the target could not load.
      // ServerClock, as the calendar and the home card use, so the month kept
      // is the month they ask for.
      if (s.salesPerson != null) ...[
        () => getAttendanceForMonth(s.salesPerson!, ServerClock.I.now().year, ServerClock.I.now().month),
        () => getRegularizationsForMonth(s.salesPerson!, ServerClock.I.now().year, ServerClock.I.now().month),
        () => getLeavesForMonth(s.salesPerson!, ServerClock.I.now().year, ServerClock.I.now().month),
      ],
      () => getTargetMonth(kTargetMonths[ServerClock.I.now().month - 1], ServerClock.I.now().year),
      if (s.isManager) ...[
        getPendingLeadOrderApprovals,
        getPendingLeadOrderPOs,
        getPendingSalesOrderPOs,
        getTeamWaitingOrders,
        getTeamCustomers,
        getTeamLeads,
        getPendingLocationVerifications,
        getPendingSiteVerifications,
        getPendingLeaveForManager,
      ],
      if (s.isGM) ...[getPendingGMSalesOrderPOs, getPendingGMLeadOrderPOs],
      if (s.isHR) ...[
        getPendingLeaveForHR,
        getPendingRegularizationsForHR,
        getTeamLeavesForHR,
        getAllTripsForHR,
      ],
      if (s.isProductionManager) getApprovedPOsForProduction,
    ];
    for (final read in reads) {
      if (NetState.knownOffline) return;
      try {
        await read();
      } catch (_) {}
    }
    await _prewarmDetails();
  }

  /// How many of the newest orders and trips are kept whole on the phone.
  static const int kPrewarmOrders = 60;
  static const int kPrewarmTrips = 20;

  /// SAP prices are read for every customer and lead at most this often: one
  /// call per party, so a rep with 150 shops is 150 calls - fine twice a day,
  /// not every half hour.
  static const Duration _ratesGap = Duration(hours: 6);
  static DateTime? _lastRatesPrewarm;

  /// The pages a list only links to, kept before a dead zone (14 Nov 2026).
  ///
  /// The lists were kept, but an order, a trip or a party's SAP prices was
  /// kept only once it had been opened with signal - so in a dead zone an
  /// order the rep had not opened that day said "Not loaded yet", a trip
  /// "Could not load trip", and a lead's order screen showed no price at all
  /// ("Price from SAP when it is sent"). Each is read here exactly as its
  /// screen reads it, so the kept copy is found under the same key.
  static Future<void> _prewarmDetails() async {
    Future<void> each(Iterable<Future<Object?> Function()> reads) async {
      for (final read in reads) {
        if (NetState.knownOffline) return;
        try {
          await read();
        } catch (_) {}
      }
    }

    List<Map<String, dynamic>> orders = const [];
    try {
      orders = await getMyOrders();
    } catch (_) {}
    final orderNames = [
      for (final r in orders)
        if (r['is_lead'] != true && r['is_combined'] != true && '${r['name'] ?? ''}'.isNotEmpty) '${r['name']}',
    ].take(kPrewarmOrders).toList();
    final customers = {for (final r in orders) '${r['customer'] ?? ''}'}..removeWhere((c) => c.isEmpty || c == 'null');
    await each([
      for (final n in orderNames) ...[
        () => getOrder(n),
        () => conditionsForOrder(n),
        () => creditComments([n]),
      ],
      for (final c in customers) () => getCustomerDoc(c),
    ]);

    List<Map<String, dynamic>> trips = const [];
    try {
      trips = await getMyTrips();
    } catch (_) {}
    await each([
      for (final t in trips.take(kPrewarmTrips)) ...[
        () => getTrip('${t['name']}'),
        () => getVisitsForTrip('${t['name']}'),
      ],
    ]);

    final now = DateTime.now();
    if (!Session.I.isTreadsUnit ||
        (_lastRatesPrewarm != null && now.difference(_lastRatesPrewarm!) < _ratesGap)) {
      return;
    }
    List<Map<String, dynamic>> shops = const [];
    List<Map<String, dynamic>> leads = const [];
    try {
      shops = await getCustomers();
    } catch (_) {}
    try {
      leads = await getLeads();
    } catch (_) {}
    if (NetState.knownOffline) return;
    await each([
      for (final c in shops)
        if ('${c['name'] ?? ''}'.isNotEmpty) () => getSapRates('${c['name']}'),
      for (final l in leads)
        if ('${l['name'] ?? ''}'.isNotEmpty) () => getSapRates('${l['name']}', lead: true),
    ]);
    if (!NetState.knownOffline) _lastRatesPrewarm = now;
  }

  /// Sends [kind] now, or keeps it on the phone. [result] is what the write
  /// returned — or, when kept, what it returned when rehearsed: a local name
  /// for anything it creates ([creates] guarantees one), which later writes
  /// may carry until the server gives the real one.
  ///
  /// A refusal by one of the write's own rules is thrown either way, exactly
  /// as with a signal. Only the network failing keeps it.
  static Future<({bool sent, dynamic result})> writeOrQueue({
    required String kind,
    required String label,
    required Map<String, dynamic> args,
    Map<String, String> files = const {},
    bool creates = false,
  }) async {
    final item = OutboxItem(
      id: 'now',
      kind: kind,
      label: label,
      args: args,
      files: files,
      salesPerson: Session.I.salesPerson ?? '',
      savedAt: serverNow(),
    );
    if (await _canSendNow(args)) {
      try {
        final resolved = await Outbox.resolve(Map<String, dynamic>.from(args));
        item.args
          ..clear()
          ..addAll(resolved);
        return (sent: true, result: await _runItem(item));
      } catch (e) {
        if (!isNetworkFailure(e)) rethrow;
      }
    }

    final dry = DryRun();
    dynamic result;
    try {
      result = await dry.run(() => _runItem(item, rehearsal: true));
    } on Exception catch (e) {
      // A rule said no on what the phone last saw: the rep is told now, as
      // they would have been with a signal, and nothing is kept.
      if (!isNetworkFailure(e)) rethrow;
      // A read the write needs has never been made with a signal, so it
      // could not be rehearsed. Kept all the same; the server decides.
    } catch (_) {
      // An Error, not a refusal: the rehearsal tripped on an answer it did
      // not expect. Rounded towards keeping — losing what the rep typed is
      // worse than a screen that does not show it until it is sent.
    }
    if (creates && !isLocalName(result is String ? result : null)) {
      result = Outbox.newLocalName();
    }
    await Outbox.add(
      kind: kind,
      label: label,
      // item.args carries a first step already done (`created`), if any.
      args: item.args,
      files: files,
      effects: dry.effects,
      localName: result is String && isLocalName(result) ? result : null,
    );
    AppBus.I.bump();
    unawaited(SyncEngine.I.kick());
    return (sent: false, result: result);
  }

  /// Whether a write may go straight to the server. Not while anything older
  /// is still waiting: it is sent first, so writes land in the order they
  /// were made — a lead before the order against it.
  static Future<bool> _canSendNow(Map<String, dynamic> args) async {
    if (NetState.knownOffline) return false;
    // An app opened with no signal has no CSRF token until its sign-in is
    // re-confirmed; a write before that is refused by the server and would be
    // lost. Not re-confirmed yet means not really back: keep it.
    if (Session.I.offlineStart && !await recoverAfterOfflineStart()) {
      return false;
    }
    try {
      await Outbox.resolve(Map<String, dynamic>.from(args));
    } on OutboxRefused {
      return false;
    }
    if (await Outbox.autoCount() > 0) {
      await SyncEngine.I.sendNow();
      if (await Outbox.autoCount() > 0) return false;
    }
    return true;
  }

  /// Runs one item's write, as of when it was made (`ServerClock.at`), and
  /// records the real name of anything it created under the local one.
  static Future<dynamic> _runItem(OutboxItem item,
      {bool rehearsal = false}) async {
    Future<dynamic> run() => ServerClock.at(item.savedAt, () => _dispatch(item));
    final result = rehearsal ? await run() : await NetCache.liveOnly(run);
    if (!rehearsal &&
        item.localName != null &&
        result is String &&
        result.isNotEmpty &&
        !isLocalName(result)) {
      await Outbox.recordName(item.localName!, result);
    }
    return result;
  }

  /// Refuses a kept write that would put a place on the map where one is
  /// already on record — the check `ensureNothingNearby` makes at the
  /// counter, made again when the write is finally sent.
  static Future<void> _refuseIfDuplicate(
      double lat, double lng, Set<String> exclude) async {
    final near = await nearbyPlaces(lat: lat, lng: lng, exclude: exclude);
    if (near.isEmpty) return;
    throw OutboxRefused('Not saved: ${near.first.label} is already on record '
        'here. Use that one, or ask the office.');
  }

  static List<Map<String, dynamic>> _maps(dynamic v) => [
        for (final e in (v as List? ?? const []))
          if (e is Map) Map<String, dynamic>.from(e)
      ];
  static List<String> _strs(dynamic v) =>
      [for (final e in (v as List? ?? const [])) '$e'];
  static Map<String, dynamic> _map(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  static double? _dn(dynamic v) => v is num ? v.toDouble() : null;
  static String? _sn(dynamic v) => v == null ? null : '$v';

  /// Unset reads back as null, '' or 'null' (§4); all three are unset.
  static bool _isSet(dynamic v) {
    final t = '${v ?? ''}'.trim();
    return t.isNotEmpty && t != 'null';
  }

  /// The senders of every kind added on 13 Nov 2026, by kind.
  static final Map<String, Future<dynamic> Function(Map<String, dynamic> a, OutboxItem i)>
      _senders = {
    'credit_period_request': (a, _) => _submitCreditPeriodRequestNow(a),
    'credit_extension_request': (a, _) =>
        _xt({'action': 'submit', 'sales_order': a['sales_order'], 'reason': a['reason'] ?? ''}),
    'credit_extension_action': (a, _) => _xt({...a, 'action': a['action']}),
    'payment_commitment': (a, _) => _pc({...a, 'action': 'approve'}),
    'credit_period_action': (a, _) => _creditPeriodActionNow(a),
    'assign_customer_owner': (a, _) =>
        _assignCustomerOwnerNow('${a['customer']}', '${a['rep']}'),
    'undo_order_rejection': (a, _) => _undoOrderRejectionNow('${a['name']}'),
    'assign_route': (a, _) => _assignRouteNow(
        lead: a['lead'] == true, name: '${a['name']}', route: '${a['route']}'),
    'convert_lead': (a, _) => _convertLeadToCustomerNow('${a['lead']}'),
    'approve_lead_order': (a, _) =>
        _approveLeadOrderNow('${a['name']}', a['approve'] == true),
    'approve_lead_order_po': (a, _) =>
        _approveLeadOrderPONow('${a['name']}', a['approve'] == true),
    'line_fulfilment': (a, _) => _setLineFulfilmentModeNow(
        orderName: '${a['order_name']}',
        itemCode: '${a['item_code']}',
        mode: '${a['mode']}',
        isLead: a['is_lead'] == true),
    'approve_sales_order': (a, _) => _approveSalesOrderPONow(
        '${a['name']}', a['approve'] == true,
        rateEdits: _rateEditsOf(a['rate_edits'])),
    'approve_location': (a, _) => _approveLocationNow(
        '${a['name']}', a['approve'] == true, a['lat'], a['lng']),
    'lead_location': (a, i) async {
      // Kept with no signal, the duplicate check may not have been able to
      // run at the counter (proximity_gate.dart lets it through then). It
      // runs here, on the server's records, before the pin is written.
      if (i.id != 'now') {
        await _refuseIfDuplicate(
            _dn(a['lat']) ?? 0, _dn(a['lng']) ?? 0, {'${a['lead']}'});
      }
      return _captureLeadLocationNow(
        lead: '${a['lead']}',
        salesPerson: '${a['sales_person']}',
        lat: _dn(a['lat']) ?? 0,
        lng: _dn(a['lng']) ?? 0,
        recapture: a['recapture'] == true,
        existingLat: _dn(a['existing_lat']),
        existingLng: _dn(a['existing_lng']));
    },
    'approve_lead_location': (a, _) => _approveLeadLocationNow(
        '${a['name']}', a['approve'] == true, a['lat'], a['lng']),
    'upsert_target': (a, _) => _upsertTargetNow(
        salesPerson: '${a['sales_person']}',
        month: '${a['month']}',
        year: (a['year'] as num).toInt(),
        amount: _dn(a['amount']) ?? 0,
        unit: '${a['unit']}'),
    'outstanding_limit': (a, _) =>
        _upsertOutstandingLimitNow('${a['rep']}', _dn(a['amount']) ?? 0),
    'escalate_order': (a, _) => _escalateSalesOrderPOToGMNow('${a['name']}',
        rateEdits: _rateEditsOf(a['rate_edits'])),
    'gm_approve': (a, _) => _approveEscalatedOrderNow('${a['name']}',
        condition: _sn(a['condition']),
        dueDateIso: _sn(a['due']),
        push: a['push'] == true,
        rateEdits: _rateEditsOf(a['rate_edits'])),
    'escalate_lead_order': (a, _) =>
        _escalateLeadOrderPOToGMNow('${a['name']}'),
    'revoke_regularization': (a, _) =>
        _revokeRegularizationNow('${a['name']}'),
    'authority_settings': (a, _) => _saveExtensionSettingsNow(
        authorityPercent: (a['percent'] as num).toDouble(),
        capCount: (a['cap_count'] as num).toInt(),
        capDays: (a['cap_days'] as num).toInt(),
        authorities: _rateEditsOf(a['authorities'])),
    'create_customer': (a, _) => _createCustomerNow(
        name: '${a['name']}',
        group: '${a['group']}',
        territory: '${a['territory']}',
        phone: _sn(a['phone'])),
    'trip_tagged': (a, _) =>
        _saveTripTaggedRepsNow('${a['trip']}', _strs(a['reps'])),
    'order_field': (a, _) => _setOrderFieldNow('${a['name']}', _map(a['body'])),
    'order_lines': (a, _) => _updateOrderLinesNow(
        orderName: '${a['order_name']}',
        items: _maps(a['items']),
        returnForApproval: a['return_for_approval'] == true,
        deliveryDate: _sn(a['delivery_date']),
        isLead: a['is_lead'] == true,
        commitment: _sn(a['commitment']),
        commitmentDue: _sn(a['commitment_due']),
        deliveryMode: _sn(a['delivery_mode']),
        transportMode: _sn(a['transport_mode'])),
    'credit_condition': (a, _) => _addCreditConditionNow(
        customer: '${a['customer']}',
        salesPerson: '${a['sales_person']}',
        condition: '${a['condition']}',
        dueDateIso: '${a['due']}',
        salesOrder: _sn(a['sales_order'])),
    'decide_condition': (a, _) => _decideConditionNow('${a['name']}',
        closed: a['closed'] == true,
        note: _sn(a['note']),
        salesOrder: _sn(a['sales_order']),
        customer: _sn(a['customer'])),
    'credit_comment': (a, _) => _addCreditCommentNow(
        salesOrder: '${a['sales_order']}', comment: '${a['comment']}'),
    'follow_up_note': (a, _) => _addFollowUpNoteNow(
        salesOrder: '${a['sales_order']}',
        comment: '${a['comment']}',
        customer: _sn(a['customer'])),
    'ignore_duplicate': (a, _) => _ignoreDuplicateNow('${a['order']}'),
    'delete_order': (a, _) => _deleteOrderNow('${a['order']}'),
    'assign_lead_owner': (a, _) =>
        _assignLeadOwnerNow('${a['lead']}', '${a['rep']}'),
    'create_lead': (a, _) => _createLeadNow(
        leadName: '${a['lead_name']}',
        company: _sn(a['company']),
        mobile: _sn(a['mobile']),
        email: _sn(a['email']),
        gstin: _sn(a['gstin']),
        address: _sn(a['address']),
        paymentTerms: _sn(a['payment_terms']),
        territory: _sn(a['territory']),
        salesRoute: _sn(a['sales_route'])),
    'create_lead_order': (a, _) => _createLeadOrderNow(
        lead: '${a['lead']}',
        items: _maps(a['items']),
        total: _dn(a['total']) ?? 0),
    'lead_order_po': (a, i) => _uploadLeadOrderPONow(
        name: '${a['name']}',
        filePath: i.files['file'] ?? '${a['file']}',
        poNumber: _sn(a['po_number'])),
    'create_visit': (a, _) => _createSalesVisitNow(
        customer: '${a['customer']}',
        salesPerson: '${a['sales_person']}',
        lat: _dn(a['lat']) ?? 0,
        lng: _dn(a['lng']) ?? 0,
        purpose: _sn(a['purpose']) ?? 'General',
        trip: _sn(a['trip']),
        site: _sn(a['site'])),
    'pick_list': (a, _) =>
        _submitPickListNow('${a['sales_order']}', _maps(a['lines'])),
    'create_trip': (a, _) => _createTripNow(
        tripDate: '${a['trip_date']}',
        purpose: '${a['purpose']}',
        route: _sn(a['route']),
        startOdometer: _dn(a['start_odometer']) ?? 0,
        lat: _dn(a['lat']),
        lng: _dn(a['lng'])),
    'end_trip': (a, _) => _endTripNow(
        name: '${a['name']}', lat: _dn(a['lat']), lng: _dn(a['lng'])),
    'cancel_trip': (a, _) => _cancelTripNow('${a['name']}'),
    'update_trip': (a, _) => _updateTripNow('${a['name']}', _map(a['body'])),
    'trip_rates': (a, _) => _saveTripRatesNow(_map(a['body'])),
    'trip_legs': (a, _) => _saveTripLegsNow('${a['trip']}', _maps(a['legs'])),
    'trip_expenses': (a, _) =>
        _saveTripExpensesNow('${a['trip']}', _maps(a['expenses'])),
    'trip_start': (a, _) => _createTripStartNow(
        salesPerson: '${a['sales_person']}',
        vehicleNo: '${a['vehicle_no']}',
        startOdo: _dn(a['start_odo']) ?? 0,
        lat: _dn(a['lat']) ?? 0,
        lng: _dn(a['lng']) ?? 0),
    'trip_end': (a, _) => _tripEndNow(
        tripName: '${a['trip_name']}',
        startOdo: _dn(a['start_odo']) ?? 0,
        endOdo: _dn(a['end_odo']) ?? 0,
        lat: _dn(a['lat']) ?? 0,
        lng: _dn(a['lng']) ?? 0),
    'upload_photo': (a, i) => _uploadPhotoNow(
        docname: '${a['docname']}',
        fieldname: '${a['fieldname']}',
        filePath: i.files['file'] ?? '${a['file']}',
        doctype: '${a['doctype']}',
        filename: '${a['filename']}'),
    'upload_file': (a, i) => _uploadFileGetUrlNow(
        filePath: i.files['file'] ?? '${a['file']}',
        doctype: _sn(a['doctype']),
        docname: _sn(a['docname']),
        filename: '${a['filename']}'),
    'approve_regularization': (a, _) =>
        _approveRegularizationNow(_map(a['reg']), a['approve'] == true),
    'approve_leave': (a, _) =>
        _approveLeaveNow('${a['name']}', a['approve'] == true),
    'hr_leave': (a, _) => _hrCreateLeaveNow(
        rep: '${a['rep']}',
        leaveDate: '${a['leave_date']}',
        halfDay: a['half_day'] == true,
        halfPeriod: _sn(a['half_period']),
        reason: '${a['reason'] ?? ''}'),
    'site_route': (a, _) => _setSiteRouteNow('${a['site']}', '${a['route']}'),
    'delete_site': (a, _) => _deleteSiteNow('${a['name']}'),
    'approve_site': (a, _) => _approveSiteNow(
        '${a['name']}', a['approve'] == true, a['lat'], a['lng']),
    'ungroup_order': (a, _) => _ungroupOrderNow('${a['order']}'),
    'production_date': (a, _) =>
        _setProductionDeliveryDateNow('${a['order']}', '${a['date']}'),
    'item_packing': (a, _) => _saveItemPackingNow(
        itemCode: '${a['item_code']}',
        weightPerRoll: _dn(a['weight_per_roll']),
        beltsPerRoll: (a['belts_per_roll'] as num?)?.toInt(),
        packLitres: _dn(a['pack_litres'])),
    'delete_visit': (a, _) => _deleteVisitNow('${a['name']}'),
    'delete_lead': (a, _) => _deleteLeadNow('${a['name']}'),
    'create_route': (a, _) => _createSalesRouteNow('${a['area']}'),
    'delete_route': (a, _) => _deleteSalesRouteNow('${a['name']}'),
    'ack_order_change': (a, _) => _acknowledgeOrderChangeNow('${a['order']}'),
    'retread_proforma': (a, _) => _createRetreadProformaNow(
        customer: '${a['customer']}',
        customerName: _sn(a['customer_name']),
        rates: _maps(a['rates']),
        notes: _sn(a['notes'])),
    'supersede_proforma': (a, _) => _supersedeProformaNow('${a['name']}'),
    'retread_order': (a, _) => _placeRetreadOrderNow(_strs(a['tyres']), {
          for (final e in _map(a['rates']).entries)
            e.key: (e.value as num).toDouble()
        }),
    'sap_sync': (a, _) => _requestSapSyncNow(),
    'order_sync': (a, _) => _requestOrderSyncNow(),
    'stock_sync': (a, _) => _requestStockSyncNow(),
  };

  // -- the public faces: what every screen calls --------------------------

  static Future<void> assignCustomerOwner(String customerName, String rep) =>
      writeOrQueue(
          kind: 'assign_customer_owner',
          label: '$customerName given to $rep',
          args: {'customer': customerName, 'rep': rep});

  static Future<void> undoOrderRejection(String name) => writeOrQueue(
      kind: 'undo_order_rejection',
      label: 'Rejection of $name taken back',
      args: {'name': name});

  static Future<void> assignRoute(
          {required bool lead, required String name, required String route}) =>
      writeOrQueue(
          kind: 'assign_route',
          label: '$name put on route $route',
          args: {'lead': lead, 'name': name, 'route': route});

  static Future<String> convertLeadToCustomer(String leadName) async =>
      '${(await writeOrQueue(kind: 'convert_lead', label: 'Lead $leadName made a customer', args: {'lead': leadName}, creates: true)).result}';

  /// Whether the order was held is the server's word, read back from the
  /// Sales Order it saved. An approval kept on the phone was only rehearsed,
  /// and a rehearsal cannot know what the server will hold, so it reads as
  /// not held until it is sent.
  static Future<LeadApproval> approveLeadOrder(String name, bool approve) async {
    final r = await writeOrQueue(
        kind: 'approve_lead_order',
        label: 'Lead order $name ${approve ? 'approved' : 'rejected'}',
        args: {'name': name, 'approve': approve});
    final m = _map(r.result);
    final held = r.sent && m['held'] == true;
    return (
      customer: _sn(m['customer']),
      salesOrder: _sn(m['sales_order']),
      held: held,
      heldMessage: held ? _sn(m['held_message']) : null,
    );
  }

  static Future<void> approveLeadOrderPO(String name, bool approve) =>
      writeOrQueue(
          kind: 'approve_lead_order_po',
          label: 'Lead order $name ${approve ? 'approved' : 'rejected'}',
          args: {'name': name, 'approve': approve});

  static Future<void> setLineFulfilmentMode({
    required String orderName,
    required String itemCode,
    required String mode,
    bool isLead = false,
  }) =>
      writeOrQueue(
          kind: 'line_fulfilment',
          label: '$orderName: $itemCode set to $mode',
          args: {
            'order_name': orderName,
            'item_code': itemCode,
            'mode': mode,
            'is_lead': isLead,
          });

  static Future<void> approveSalesOrderPO(String name, bool approve,
          {Map<String, double> rateEdits = const {}}) =>
      writeOrQueue(
          kind: 'approve_sales_order',
          label: 'Order $name ${approve ? 'approved' : 'rejected'}',
          args: {
            'name': name,
            'approve': approve,
            if (approve && rateEdits.isNotEmpty) 'rate_edits': rateEdits,
          });

  /// A kept write's rate corrections, back from JSON.
  static Map<String, double> _rateEditsOf(dynamic v) => v is Map
      ? {
          for (final e in v.entries)
            if (e.value is num) '${e.key}': (e.value as num).toDouble()
        }
      : const {};

  static Future<void> approveLocation(
          String name, bool approve, dynamic lat, dynamic lng) =>
      writeOrQueue(
          kind: 'approve_location',
          label: 'Location of $name ${approve ? 'verified' : 'sent back'}',
          args: {'name': name, 'approve': approve, 'lat': lat, 'lng': lng});

  static Future<void> captureLeadLocation({
    required String lead,
    required String salesPerson,
    required double lat,
    required double lng,
    bool recapture = false,
    double? existingLat,
    double? existingLng,
  }) async {
    await writeOrQueue(kind: 'lead_location', label: 'Location of $lead', args: {
      'lead': lead,
      'sales_person': salesPerson,
      'lat': lat,
      'lng': lng,
      'recapture': recapture,
      'existing_lat': existingLat,
      'existing_lng': existingLng,
    });
    // Sent or kept, the lists must show it captured from now on
    // (services/local_captures.dart).
    await LocalCaptures.record(
        doctype: 'Lead',
        name: lead,
        status: _capturedStatus,
        lat: lat,
        lng: lng,
        selfVerified: _selfVerifies,
        recapture: recapture);
  }

  static Future<void> approveLeadLocation(
          String name, bool approve, dynamic lat, dynamic lng) =>
      writeOrQueue(
          kind: 'approve_lead_location',
          label: 'Location of $name ${approve ? 'verified' : 'rejected'}',
          args: {'name': name, 'approve': approve, 'lat': lat, 'lng': lng});

  static Future<void> upsertTarget({
    required String salesPerson,
    required String month,
    required int year,
    required double amount,
    required String unit,
  }) =>
      writeOrQueue(
          kind: 'upsert_target',
          label: 'Target for $salesPerson, $month $year',
          args: {
            'sales_person': salesPerson,
            'month': month,
            'year': year,
            'amount': amount,
            'unit': unit,
          });

  static Future<void> upsertOutstandingLimit(String rep, double amount) =>
      writeOrQueue(
          kind: 'outstanding_limit',
          label: 'Outstanding limit for $rep',
          args: {'rep': rep, 'amount': amount});

  static Future<void> escalateSalesOrderPOToGM(String name,
          {Map<String, double> rateEdits = const {}}) =>
      writeOrQueue(
          kind: 'escalate_order',
          label: 'Order $name sent to the GM',
          args: {
            'name': name,
            if (rateEdits.isNotEmpty) 'rate_edits': rateEdits,
          });

  static Future<bool?> approveEscalatedOrder(
    String name, {
    String? condition,
    String? dueDateIso,
    // Kept for its callers; every GM approval is the push since 7 Dec 2026.
    bool push = true,
    Map<String, double> rateEdits = const {},
  }) async {
    final r = await writeOrQueue(
        kind: 'gm_approve',
        label: 'Order $name approved by the GM and pushed to SAP',
        args: {
          'name': name,
          'condition': condition,
          'due': dueDateIso,
          'push': true,
          if (rateEdits.isNotEmpty) 'rate_edits': rateEdits,
        });
    final v = r.result;
    return v is bool ? v : null;
  }

  static Future<void> escalateLeadOrderPOToGM(String name) => writeOrQueue(
      kind: 'escalate_lead_order',
      label: 'Lead order $name sent to the GM',
      args: {'name': name});

  static Future<String> createCustomer({
    required String name,
    required String group,
    required String territory,
    String? phone,
  }) async =>
      '${(await writeOrQueue(kind: 'create_customer', label: 'New customer $name', args: {
        'name': name,
        'group': group,
        'territory': territory,
        'phone': phone,
      }, creates: true)).result}';

  static Future<void> saveTripTaggedReps(String tripName, List<String> reps) =>
      writeOrQueue(
          kind: 'trip_tagged',
          label: 'Who was on trip $tripName',
          args: {'trip': tripName, 'reps': reps});

  static Future<void> setOrderField(String name, Map<String, dynamic> body) =>
      writeOrQueue(
          kind: 'order_field',
          label: 'Order $name changed',
          args: {'name': name, 'body': body});

  static Future<void> updateOrderLines({
    required String orderName,
    required List<Map<String, dynamic>> items,
    required bool returnForApproval,
    String? deliveryDate,
    bool isLead = false,
    String? commitment,
    String? commitmentDue,
    String? deliveryMode,
    String? transportMode,
  }) =>
      writeOrQueue(
          kind: 'order_lines',
          label: 'Order $orderName edited',
          args: {
            'order_name': orderName,
            'items': items,
            'return_for_approval': returnForApproval,
            'delivery_date': deliveryDate,
            'is_lead': isLead,
            'commitment': commitment,
            'commitment_due': commitmentDue,
            'delivery_mode': deliveryMode,
            'transport_mode': transportMode,
          });

  static Future<String?> addCreditCondition({
    required String customer,
    required String salesPerson,
    required String condition,
    required String dueDateIso,
    String? salesOrder,
  }) async =>
      _sn((await writeOrQueue(
              kind: 'credit_condition',
              label: 'Condition for $customer',
              args: {
                'customer': customer,
                'sales_person': salesPerson,
                'condition': condition,
                'due': dueDateIso,
                'sales_order': salesOrder,
              }))
          .result);

  static Future<void> decideCondition(String name,
          {required bool closed,
          String? note,
          String? salesOrder,
          String? customer}) =>
      writeOrQueue(
          kind: 'decide_condition',
          label: 'Condition $name ${closed ? 'closed' : 'sent back'}',
          args: {
            'name': name,
            'closed': closed,
            'note': note,
            'sales_order': salesOrder,
            'customer': customer,
          });

  static Future<void> addCreditComment({
    required String salesOrder,
    required String comment,
  }) =>
      writeOrQueue(
          kind: 'credit_comment',
          label: 'Comment on $salesOrder',
          args: {'sales_order': salesOrder, 'comment': comment});

  /// The GM's note on an order they approved, at any stage (follow_up.dart).
  static Future<void> addFollowUpNote({
    required String salesOrder,
    required String comment,
    String? customer,
  }) =>
      writeOrQueue(
          kind: 'follow_up_note',
          label: 'Follow-up note on $salesOrder',
          args: {
            'sales_order': salesOrder,
            'comment': comment,
            if (_isSet(customer)) 'customer': customer,
          });

  static Future<void> ignoreDuplicate(String orderName) => writeOrQueue(
      kind: 'ignore_duplicate',
      label: 'Order $orderName kept as not a duplicate',
      args: {'order': orderName});

  static Future<void> deleteOrder(String orderName) => writeOrQueue(
      kind: 'delete_order',
      label: 'Order $orderName deleted',
      args: {'order': orderName});

  static Future<void> assignLeadOwner(String leadName, String rep) =>
      writeOrQueue(
          kind: 'assign_lead_owner',
          label: 'Lead $leadName given to $rep',
          args: {'lead': leadName, 'rep': rep});

  static Future<String> createLead({
    required String leadName,
    String? company,
    String? mobile,
    String? email,
    String? gstin,
    String? address,
    String? paymentTerms,
    String? territory,
    String? salesRoute,
  }) async =>
      '${(await writeOrQueue(kind: 'create_lead', label: 'New lead $leadName', args: {
        'lead_name': leadName,
        'company': company,
        'mobile': mobile,
        'email': email,
        'gstin': gstin,
        'address': address,
        'payment_terms': paymentTerms,
        'territory': territory,
        'sales_route': salesRoute,
      }, creates: true)).result}';

  static Future<String> createLeadOrder({
    required String lead,
    required List<Map<String, dynamic>> items,
    required double total,
  }) async =>
      '${(await writeOrQueue(kind: 'create_lead_order', label: 'Lead order for $lead', args: {
        'lead': lead,
        'items': items,
        'total': total,
      }, creates: true)).result}';

  static Future<void> uploadLeadOrderPO({
    required String name,
    required String filePath,
    String? poNumber,
  }) =>
      writeOrQueue(
          kind: 'lead_order_po',
          label: 'Purchase order for $name',
          args: {'name': name, 'file': filePath, 'po_number': poNumber},
          files: {'file': filePath});

  static Future<String> createSalesVisit({
    required String customer,
    required String salesPerson,
    required double lat,
    required double lng,
    String purpose = 'General',
    String? trip,
    String? site,
  }) async =>
      '${(await writeOrQueue(kind: 'create_visit', label: 'Visit to $customer', args: {
        'customer': customer,
        'sales_person': salesPerson,
        'lat': lat,
        'lng': lng,
        'purpose': purpose,
        'trip': trip,
        'site': site,
      }, creates: true)).result}';

  static Future<String> submitPickList(
          String salesOrder, List<Map<String, dynamic>> lines) async =>
      '${(await writeOrQueue(kind: 'pick_list', label: 'Pick list for $salesOrder', args: {
        'sales_order': salesOrder,
        'lines': lines,
      }, creates: true)).result}';

  static Future<String> createTrip({
    required String tripDate,
    required String purpose,
    String? route,
    double startOdometer = 0,
    double? lat,
    double? lng,
  }) async =>
      '${(await writeOrQueue(kind: 'create_trip', label: 'Trip started, $tripDate', args: {
        'trip_date': tripDate,
        'purpose': purpose,
        'route': route,
        'start_odometer': startOdometer,
        'lat': lat,
        'lng': lng,
      }, creates: true)).result}';

  static Future<void> endTrip({
    required String name,
    double? lat,
    double? lng,
  }) =>
      writeOrQueue(
          kind: 'end_trip',
          label: 'Trip ended',
          args: {'name': name, 'lat': lat, 'lng': lng});

  static Future<void> cancelTrip(String name) => writeOrQueue(
      kind: 'cancel_trip', label: 'Trip cancelled', args: {'name': name});

  static Future<void> updateTrip(String name, Map<String, dynamic> body) =>
      writeOrQueue(
          kind: 'update_trip',
          label: 'Trip changed',
          args: {'name': name, 'body': body});

  static Future<void> saveTripRates(Map<String, dynamic> body) => writeOrQueue(
      kind: 'trip_rates', label: 'Trip rates', args: {'body': body});

  static Future<void> saveTripLegs(
          String tripName, List<Map<String, dynamic>> legs) =>
      writeOrQueue(
          kind: 'trip_legs',
          label: 'Trip legs',
          args: {'trip': tripName, 'legs': legs});

  /// Saves a trip's expenses. With a signal and a [modified], only if nobody
  /// has saved the trip since it was read: false means someone has, and the
  /// caller re-applies its change to their copy (see `_saveTripExpensesNow`).
  /// With no signal it is kept and sent later as it was before tagged reps
  /// could add expenses — a kept save cannot re-read the trip, and losing the
  /// rep's own expense would be worse than the rare overwrite.
  static Future<bool> saveTripExpenses(
      String tripName, List<Map<String, dynamic>> expenses,
      {String? modified}) async {
    if (!NetState.knownOffline) {
      try {
        return await _saveTripExpensesNow(tripName, expenses,
            modified: modified);
      } catch (e) {
        if (!isNetworkFailure(e)) rethrow;
      }
    }
    await writeOrQueue(
        kind: 'trip_expenses',
        label: 'Trip expenses',
        args: {'trip': tripName, 'expenses': expenses});
    return true;
  }

  static Future<String> createTripStart({
    required String salesPerson,
    required String vehicleNo,
    required double startOdo,
    required double lat,
    required double lng,
  }) async =>
      '${(await writeOrQueue(kind: 'trip_start', label: 'Trip started', args: {
        'sales_person': salesPerson,
        'vehicle_no': vehicleNo,
        'start_odo': startOdo,
        'lat': lat,
        'lng': lng,
      }, creates: true)).result}';

  static Future<void> tripEnd({
    required String tripName,
    required double startOdo,
    required double endOdo,
    required double lat,
    required double lng,
  }) =>
      writeOrQueue(kind: 'trip_end', label: 'Trip ended', args: {
        'trip_name': tripName,
        'start_odo': startOdo,
        'end_odo': endOdo,
        'lat': lat,
        'lng': lng,
      });

  static Future<void> uploadPhoto({
    required String docname,
    required String fieldname,
    required String filePath,
    String doctype = 'Trip Log',
    String filename = 'photo.jpg',
  }) =>
      writeOrQueue(
          kind: 'upload_photo',
          label: 'Photo',
          args: {
            'docname': docname,
            'fieldname': fieldname,
            'file': filePath,
            'doctype': doctype,
            'filename': filename,
          },
          files: {'file': filePath});

  /// Kept with no signal, this answers a local name in place of the URL; a
  /// write that stores it is sent after the upload, with the real one.
  static Future<String?> uploadFileGetUrl({
    required String filePath,
    String? doctype,
    String? docname,
    String filename = 'bill.jpg',
  }) async =>
      _sn((await writeOrQueue(
              kind: 'upload_file',
              label: 'Photo',
              args: {
                'file': filePath,
                'doctype': doctype,
                'docname': docname,
                'filename': filename,
              },
              files: {'file': filePath},
              creates: true))
          .result);

  static Future<void> approveRegularization(
          Map<String, dynamic> reg, bool approve) =>
      writeOrQueue(
          kind: 'approve_regularization',
          label: 'Regularization ${approve ? 'approved' : 'rejected'}',
          args: {'reg': reg, 'approve': approve});

  static Future<void> approveLeave(String name, bool approve) => writeOrQueue(
      kind: 'approve_leave',
      label: 'Leave ${approve ? 'approved' : 'rejected'}',
      args: {'name': name, 'approve': approve});

  static Future<String> hrCreateLeave({
    required String rep,
    required String leaveDate,
    required bool halfDay,
    String? halfPeriod,
    required String reason,
  }) async =>
      '${(await writeOrQueue(kind: 'hr_leave', label: 'Leave for $rep, $leaveDate', args: {
        'rep': rep,
        'leave_date': leaveDate,
        'half_day': halfDay,
        'half_period': halfPeriod,
        'reason': reason,
      }, creates: true)).result}';

  static Future<void> setSiteRoute(String siteName, String route) =>
      writeOrQueue(
          kind: 'site_route',
          label: '$siteName put on route $route',
          args: {'site': siteName, 'route': route});

  static Future<void> deleteSite(String name) => writeOrQueue(
      kind: 'delete_site', label: 'Site $name deleted', args: {'name': name});

  static Future<void> approveSite(
          String name, bool approve, dynamic lat, dynamic lng) =>
      writeOrQueue(
          kind: 'approve_site',
          label: 'Site $name ${approve ? 'verified' : 'rejected'}',
          args: {'name': name, 'approve': approve, 'lat': lat, 'lng': lng});

  static Future<void> ungroupOrder(String orderName) => writeOrQueue(
      kind: 'ungroup_order',
      label: 'Order $orderName taken out of its group',
      args: {'order': orderName});

  static Future<void> setProductionDeliveryDate(
          String orderName, String deliveryDate) =>
      writeOrQueue(
          kind: 'production_date',
          label: 'Delivery date of $orderName',
          args: {'order': orderName, 'date': deliveryDate});

  static Future<Map<String, dynamic>> saveItemPacking({
    required String itemCode,
    double? weightPerRoll,
    int? beltsPerRoll,
    double? packLitres,
  }) async =>
      _map((await writeOrQueue(
              kind: 'item_packing',
              label: 'Packing of $itemCode',
              args: {
                'item_code': itemCode,
                'weight_per_roll': weightPerRoll,
                'belts_per_roll': beltsPerRoll,
                'pack_litres': packLitres,
              }))
          .result);

  static Future<void> deleteVisit(String name) => writeOrQueue(
      kind: 'delete_visit', label: 'Visit $name deleted', args: {'name': name});

  static Future<void> deleteLead(String name) => writeOrQueue(
      kind: 'delete_lead', label: 'Lead $name deleted', args: {'name': name});

  static Future<String> createSalesRoute(String area) async =>
      '${(await writeOrQueue(kind: 'create_route', label: 'New route $area', args: {'area': area}, creates: true)).result}';

  static Future<void> deleteSalesRoute(String name) => writeOrQueue(
      kind: 'delete_route', label: 'Route $name deleted', args: {'name': name});

  static Future<void> acknowledgeOrderChange(String orderName) => writeOrQueue(
      kind: 'ack_order_change',
      label: 'Change to $orderName seen',
      args: {'order': orderName});

  static Future<String> createRetreadProforma({
    required String customer,
    String? customerName,
    required List<Map<String, dynamic>> rates,
    String? notes,
  }) async =>
      '${(await writeOrQueue(kind: 'retread_proforma', label: 'Proforma for ${customerName ?? customer}', args: {
        'customer': customer,
        'customer_name': customerName,
        'rates': rates,
        'notes': notes,
      }, creates: true)).result}';

  static Future<void> supersedeProforma(String name) => writeOrQueue(
      kind: 'supersede_proforma',
      label: 'Proforma $name replaced',
      args: {'name': name});

  static Future<void> placeRetreadOrder(
          List<String> tyreNames, Map<String, double> rateByName) =>
      writeOrQueue(
          kind: 'retread_order',
          label: 'Retread order, ${tyreNames.length} tyres',
          args: {'tyres': tyreNames, 'rates': rateByName});

  /// The Sync buttons. Kept with no signal like anything else, and asked for
  /// when the signal is back. `kept` is true in the answer when it was kept,
  /// so the button does not sit waiting for a run that has not been asked.
  static Future<Map<String, dynamic>> requestSapSync() =>
      _sync('sap_sync', 'Credit sync with SAP');
  static Future<Map<String, dynamic>> requestOrderSync() =>
      _sync('order_sync', 'Order sync with SAP');
  static Future<Map<String, dynamic>> requestStockSync() =>
      _sync('stock_sync', 'Stock sync with SAP');

  static Future<Map<String, dynamic>> _sync(String kind, String label) async {
    final r = await writeOrQueue(kind: kind, label: label, args: {});
    if (r.sent) return _map(r.result);
    return {'message': 'Sync requested.', 'kept': true};
  }

  /// Sends one outbox item: the write its [OutboxItem.kind] names, with its
  /// arguments. The sender behind [Outbox.flush] and [sendOrQueue].
  static Future<void> sendOutboxItem(OutboxItem item) => _runItem(item);

  static Future<dynamic> _dispatch(OutboxItem item) async {
    final a = item.args;
    final sender = _senders[item.kind];
    if (sender != null) return sender(a, item);
    String? s(String k) {
      final v = a[k];
      return v == null ? null : '$v';
    }

    double d(String k) => (a[k] as num?)?.toDouble() ?? 0;
    double? dn(String k) => (a[k] as num?)?.toDouble();

    switch (item.kind) {
      case 'collection':
        await createCollectionEntry(
          customer: s('customer')!,
          salesPerson: s('sales_person')!,
          amount: d('amount'),
          mode: s('mode')!,
          referenceNo: s('reference_no'),
          lat: d('lat'),
          lng: d('lng'),
          date: s('date'),
        );
      case 'expense':
        await createExpense(
          salesPerson: s('sales_person')!,
          category: s('category')!,
          amount: d('amount'),
          remarks: s('remarks'),
          date: s('date'),
        );
      case 'complaint':
        await createComplaint(
          customer: s('customer')!,
          complaintType: s('complaint_type')!,
          description: s('description')!,
        );
      case 'leave':
        await createLeaveRequest(
          leaveDate: s('leave_date')!,
          halfDay: a['half_day'] == true,
          halfPeriod: s('half_period'),
          reason: s('reason') ?? '',
        );
      case 'regularization':
        await createRegularization(
          attendanceDate: s('attendance_date')!,
          punchIn: s('punch_in'),
          punchOut: s('punch_out'),
          reason: s('reason') ?? '',
        );
      case 'item_request':
        await submitItemRequest(Map<String, dynamic>.from(a['fields'] as Map),
            photoPath: item.files['photo']);
      case 'condition_answer':
        await respondToCondition(s('name')!, s('response')!,
            salesOrder: s('sales_order'),
            customer: s('customer'),
            respondedOn: s('at'));
      case 'customer_location':
        if (a['done'] != true) {
          await captureCustomerLocation(
            customer: s('customer')!,
            salesPerson: s('sales_person')!,
            lat: d('lat'),
            lng: d('lng'),
            recapture: a['recapture'] == true,
            existingLat: dn('existing_lat'),
            existingLng: dn('existing_lng'),
          );
          a['done'] = true;
        }
        final photo = item.files['photo'];
        if (photo != null) {
          await _uploadPhotoNow(
            doctype: 'Customer',
            docname: s('customer')!,
            fieldname: 'custom_banner_photo',
            filePath: photo,
            filename: 'banner.jpg',
          );
        }
      case 'customer_site':
        // Two steps: a resend after the photo failed must not make a second
        // site, so the first step's answer is kept in the args.
        var site = s('created');
        if (site == null) {
          site = await createCustomerSite(
            customer: s('customer'),
            lead: s('lead'),
            siteName: s('site_name')!,
            lat: d('lat'),
            lng: d('lng'),
          );
          a['created'] = site;
        }
        final photo = item.files['photo'];
        if (photo != null) {
          await _uploadPhotoNow(
            doctype: 'Customer Site',
            docname: site,
            fieldname: 'banner_photo',
            filePath: photo,
            filename: 'site_banner.jpg',
          );
        }
      case 'customer_update':
        await updateCustomer(
          name: s('name')!,
          salesRoute: s('sales_route'),
          customerGroup: s('customer_group'),
          phone: s('phone'),
          address: s('address'),
          gstin: s('gstin'),
          state: s('state'),
        );
      case 'lead_update':
        await updateLead(
          name: s('name')!,
          leadName: s('lead_name')!,
          company: s('company'),
          mobile: s('mobile'),
          email: s('email'),
          gstin: s('gstin'),
          address: s('address'),
          paymentTerms: s('payment_terms'),
          territory: s('territory'),
          salesRoute: s('sales_route'),
        );
      default:
        throw OutboxRefused('This app cannot send "${item.kind}".');
    }
  }

  /// Sends one punch from the phone's queue and returns the document it
  /// created or closed. The sender behind [PendingPunches.flush].
  ///
  /// **Every punch-in looks for itself first.** A send whose answer was lost
  /// may well have been saved, and the queue sends it again; without this the
  /// second send would make a second Attendance Log or a second visit. So the
  /// server is asked for the record this punch would have made, and if it is
  /// there that record is the answer. A punch-out needs no such look: writing
  /// the same close twice changes nothing.
  ///
  /// A lead visit whose duplicate check could not run at the punch runs it
  /// here, before anything is written, and is refused if it fails — see
  /// `pending_punches.dart`.
  static Future<String?> sendPendingPunch(PendingPunch saved) =>
      NetCache.liveOnly(() => _sendPendingPunchLive(saved));

  static Future<String?> _sendPendingPunchLive(PendingPunch saved) async {
    // At a lead or customer made in the same dead zone: with its real name.
    final p = PendingPunch.fromJson(await Outbox.resolve(saved.toJson())) ??
        saved;
    switch (p.kind) {
      case PunchKind.attendanceIn:
        final existing = await _list('Attendance Log',
            fields: '["name","punch_in_time"]',
            filters: jsonEncode([
              ['sales_person', '=', p.salesPerson],
              ['attendance_date', '=', p.date],
            ]),
            limit: 1);
        // Already punched in that day, from this punch's lost answer or from
        // another phone. The server's time stands; this one stands down.
        if (existing.isNotEmpty) return '${existing.first['name']}';
        return punchIn(
            salesPerson: p.salesPerson, lat: p.lat, lng: p.lng, at: p.at);

      case PunchKind.attendanceOut:
        final name = p.docName;
        if (name == null || name.isEmpty) {
          throw Exception('This punch-out has no attendance record to close.');
        }
        // Hours run from the punch-in the record actually holds. When the
        // queued punch-in stood down to one already on the server — another
        // phone, or Desk — that time is not the one this punch-out carries,
        // and measuring from the phone's copy would write hours that do not
        // match the record's own punch-in.
        final rec = await _list('Attendance Log',
            fields: '["punch_in_time"]',
            filters: jsonEncode([
              ['name', '=', name]
            ]),
            limit: 1);
        final serverIn =
            rec.isEmpty ? '' : '${rec.first['punch_in_time'] ?? ''}';
        await punchOut(
            name: name,
            punchInTime: serverIn.isEmpty || serverIn == 'null'
                ? (p.punchInAt ?? '')
                : serverIn,
            lat: p.lat,
            lng: p.lng,
            at: p.at);
        return name;

      case PunchKind.visitIn:
        final existing = await _list('Sales Visit',
            fields: '["name"]',
            filters: jsonEncode([
              ['sales_person', '=', p.salesPerson],
              ['check_in_time', '=', p.at],
              if (p.customer != null) ['customer', '=', p.customer],
              if (p.lead != null) ['custom_lead', '=', p.lead],
            ]),
            limit: 1);
        if (existing.isNotEmpty) return '${existing.first['name']}';

        if (p.checkNearby && p.lead != null) {
          final near = await nearbyPlaces(
              lat: p.lat, lng: p.lng, exclude: {p.lead!});
          if (near.isNotEmpty) {
            final n = near.first;
            throw PunchRefused(
                '${n.label} (${n.kind.toLowerCase()} of ${n.ownerLabel}) is '
                'already on record ${n.distanceLabel}, so this visit was not '
                'recorded. Discard it, or ask your manager to remove the '
                'duplicate.');
          }
        }
        return punchInVisit(
            customer: p.customer,
            lead: p.lead,
            lat: p.lat,
            lng: p.lng,
            at: p.at,
            trip: p.trip);

      case PunchKind.visitOut:
        final name = p.docName;
        if (name == null || name.isEmpty) {
          throw Exception('This punch-out has no visit to close.');
        }
        await punchOutVisit(
            name: name,
            lat: p.lat,
            lng: p.lng,
            checkInTime: p.punchInAt ?? '',
            at: p.at);
        return name;
    }
  }

  /// Raises a Sales Order.
  ///
  /// Reps are no longer asked whether they want a proforma. Raising the order
  /// sends it for approval, and a proforma is something they print afterwards
  /// if the customer wants one — so it is a button on the order, not a
  /// decision to make before the order exists.
  ///
  /// The placed-at stamp used to be written by a Before Save script so that it
  /// could not come off a phone. Without server scripts the app has to write
  /// it, so it is taken from [nowStamp] — the server's clock as last seen on a
  /// response header, not the handset's. That keeps a rep with a wrong date
  /// from backdating their own order, but it is no longer *impossible* to
  /// forge, and nothing now stops a later edit from moving it.
  static Future<String> createSalesOrder({
    required String customer,
    required String company,
    required List<Map<String, dynamic>> items,
    String? deliveryDate,
    String? commitment,
    String? commitmentDue,
    String? deliveryMode,
    String? transportMode,
  }) async {
    final body = {
      if (deliveryModeOf(deliveryMode) case final m?) kFieldDeliveryMode: m,
      if (transportModeOf(transportMode) case final m?) kFieldTransportMode: m,
      // What the customer promised, in the rep's words, when this order takes
      // them past their credit limit. The GM decides the order on it and the
      // approval turns it into the rep's condition — credit_commitment.json.
      if ((commitment ?? '').trim().isNotEmpty)
        'custom_credit_commitment': commitment!.trim(),
      if ((commitmentDue ?? '').isNotEmpty)
        'custom_credit_commitment_due': commitmentDue,
      'customer': customer,
      'company': company,
      'custom_sales_person': Session.I.salesPerson,
      if (Session.I.company != null && Session.I.company!.isNotEmpty)
        'custom_company': Session.I.company,
      'delivery_date': deliveryDate ??
          DateTime.now()
              .add(const Duration(days: 7))
              .toIso8601String()
              .substring(0, 10),
      'custom_proforma_required': 1,
      'custom_proforma_status': 'Ready',
      // Straight into the manager's queue. Reps used to have to get the
      // proforma signed and scan it back before an order counted as pending;
      // that step is gone, so raising the order is the request for approval.
      'custom_po_status': 'Pending Approval',
      'custom_rate_approved': 0,
      'custom_order_placed_at': nowStamp(),
      'items': items,
    };
    final r = await Session.I.dio.post(_res('Sales Order'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  /// Raises an order and books its minimum-stock lines.
  ///
  /// These used to commit together inside one server transaction. Without
  /// server scripts they cannot, so the order is written first and the stock
  /// booked immediately after — and if any booking is refused, the order is
  /// unwound rather than left standing against stock it never got.
  ///
  /// The order of the two matters. A reservation has to name the order it is
  /// held against, so the order has to exist first; the alternative is stock
  /// held against nothing, which nobody would ever notice was stranded.
  /// Refuses to raise an order for a party with no delivery route.
  ///
  /// The screens check this before letting a rep start, which is where a rep
  /// should meet it. This is the backstop: the route is what production is
  /// given in place of the customer's name, so an order without one is one the
  /// floor cannot deliver, and it must not be creatable through any path — an
  /// unsent draft synced later, or a screen added in future that forgets.
  static Future<void> _requireRoute(String doctype, String name) async {
    final rows = await _list(doctype,
        fields: '["name","custom_sales_route"]',
        filters: '[["name","=","$name"]]',
        limit: 1);
    final route =
        rows.isEmpty ? '' : '${rows.first['custom_sales_route'] ?? ''}'.trim();
    if (route.isEmpty || route == 'null') {
      throw Exception('No delivery route is set for this '
          '${doctype == 'Lead' ? 'lead' : 'customer'}. '
          'Set the route first — the factory has nothing else telling it where '
          'the order goes.');
    }
  }

  static Future<String> placeOrder({
    required String customer,
    required String company,
    required List<Map<String, dynamic>> items,
    required String deliveryDate,
    String? commitment,
    String? commitmentDue,
    String? deliveryMode,
    String? transportMode,
  }) async {
    await _requireRoute('Customer', customer);
    final name = await createSalesOrder(
        customer: customer,
        company: company,
        items: items,
        deliveryDate: deliveryDate,
        commitment: commitment,
        commitmentDue: commitmentDue,
        deliveryMode: deliveryMode,
        transportMode: transportMode);

    // Best-effort — see refreshDuplicateFlag.
    await refreshDuplicateFlag(name);
    return name;
  }

  /// Raises an order against a lead.
  ///
  /// Identical in every respect that matters to [placeOrder]. A lead is a
  /// customer who has not been invoiced yet, not a different kind of order.
  static Future<String> placeLeadOrder({
    required String lead,
    required List<Map<String, dynamic>> items,
    required String deliveryDate,
    required double total,
    String? deliveryMode,
    String? transportMode,
  }) async {
    await _requireRoute('Lead', lead);
    final body = {
      if (deliveryModeOf(deliveryMode) case final m?) kFieldDeliveryMode: m,
      if (transportModeOf(transportMode) case final m?) kFieldTransportMode: m,
      'lead': lead,
      'sales_person': Session.I.salesPerson,
      'status': 'Pending Approval',
      'delivery_date': deliveryDate,
      // Off the server clock, for the same reason a Sales Order's is: this is
      // what settles who ordered first when stock is short.
      'custom_order_placed_at': nowStamp(),
      'custom_rate_approved': 0,
      'items': items,
      'total_amount': total,
    };
    final r = await Session.I.dio.post(_res('Lead Order'), data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
    return r.data['data']['name'] as String;
  }

  static Future<String> createComplaint({
    required String customer,
    required String complaintType,
    required String description,
  }) async {
    final body = {
      'customer': customer,
      'sales_person': Session.I.salesPerson,
      'complaint_type': complaintType,
      'description': description,
      'status': 'Open',
    };
    final r = await Session.I.dio.post(_res('Customer Complaint'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<String> createCollectionEntry({
    required String customer,
    required String salesPerson,
    required double amount,
    required String mode,
    String? referenceNo,
    required double lat,
    required double lng,
    // The day it was collected, when it is sent later from the outbox.
    String? date,
  }) async {
    final body = {
      'collection_date': date ?? today(),
      'sales_person': salesPerson,
      'customer': customer,
      'amount': amount,
      'mode_of_payment': mode,
      if (referenceNo != null && referenceNo.isNotEmpty)
        'reference_no': referenceNo,
      'latitude': lat,
      'longitude': lng,
      'status': 'Collected',
    };
    final r = await Session.I.dio.post(_res('Collection Entry'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  // -------- Trips (rich model) --------
  static Future<List<Map<String, dynamic>>> getMyTrips() async {
    // Own trips merged with ones this rep was tagged into — cached together for
    // the same reason visits are: either half alone reads as a missing trip.
    return _cachedRows(CacheKeys.trips, () async {
      final me = Session.I.salesPerson;
      const f =
          '["name","trip_date","purpose","status","total_distance_km","odometer_distance_km","primary_mode","start_odometer","end_odometer","sales_person"]';
      final owned = await _list('Trip',
          fields: f,
          filters: '[["sales_person","=","$me"],["status","!=","Cancelled"]]',
          orderBy: 'trip_date desc',
          limit: 100);
      final byName = <String, Map<String, dynamic>>{};
      for (final t in owned) {
        t['_shared'] = false;
        byName['${t['name']}'] = t;
      }
      final shared = await _list('Trip',
          fields: f,
          filters:
              '[["tagged_csv","like","%|$me|%"],["status","!=","Cancelled"]]',
          orderBy: 'trip_date desc',
          limit: 100);
      for (final t in shared) {
        final n = '${t['name']}';
        if (!byName.containsKey(n)) {
          t['_shared'] = true;
          byName[n] = t;
        }
      }
      final list = byName.values.toList();
      list.sort((a, b) => '${b['trip_date']}'.compareTo('${a['trip_date']}'));
      return list;
    });
  }

  static Future<Map<String, dynamic>?> getTrip(String name) async {
    final r =
    await Session.I.dio.get('${_res('Trip')}/${Uri.encodeComponent(name)}');
    if (r.data is Map && r.data['data'] is Map) {
      return Map<String, dynamic>.from(r.data['data']);
    }
    return null;
  }

  static Future<String> _createTripNow({
    required String tripDate,
    required String purpose,
    String? route,
    double startOdometer = 0,
    double? lat,
    double? lng,
  }) async {
    // One trip at a time. The screen checks this first and explains it
    // properly; this is the backstop, so a second trip cannot be opened by a
    // double tap on Start Trip or by a screen added in future that forgets.
    // Nothing on the ERPNext side will refuse it — there are no Server Scripts
    // on this plan — so if this check is not here there is no check at all.
    final refusal = tripStartRefusal(await getActiveTrips());
    if (refusal != null) throw Exception(refusal);

    final now =
    nowStamp();
    final body = {
      'sales_person': Session.I.salesPerson,
      'trip_date': tripDate,
      'purpose': purpose,
      'status': 'Active',
      'start_time': now,
      'start_odometer': startOdometer,
      if (route != null && route.isNotEmpty) 'route': route,
      if (lat != null) 'start_latitude': lat,
      if (lng != null) 'start_longitude': lng,
    };
    final r = await Session.I.dio.post(_res('Trip'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<void> _endTripNow({
    required String name,
    double? lat,
    double? lng,
  }) async {
    final now =
    nowStamp();
    final body = {
      'status': 'Completed',
      'end_time': now,
      if (lat != null) 'end_latitude': lat,
      if (lng != null) 'end_longitude': lng,
    };
    await _put('Trip', name, body);
  }

  static Future<void> _cancelTripNow(String name) async {
    final now =
    nowStamp();
    await _put('Trip', name, {'status': 'Cancelled', 'end_time': now});
  }

  static Future<void> _updateTripNow(String name, Map<String, dynamic> body) =>
      _put('Trip', name, body);

  // ---- Trip rates (office-controlled, single-doctype) ----
  static Future<Map<String, dynamic>> getTripRates() async {
    final r = await Session.I.dio
        .get('${_res('Trip Rate Settings')}/Trip Rate Settings');
    if (r.data is Map && r.data['data'] is Map) {
      return Map<String, dynamic>.from(r.data['data']);
    }
    return {};
  }

  static Future<void> _saveTripRatesNow(Map<String, dynamic> body) =>
      _put('Trip Rate Settings', 'Trip Rate Settings', body);

  static double rateForMode(Map<String, dynamic> rates, String? mode) {
    double g(String k) => (rates[k] is num) ? (rates[k] as num).toDouble() : 0.0;
    switch (mode) {
      case 'Own Vehicle':
        return g('rate_own_car');
      case 'Bike':
        return g('rate_own_bike');
      case 'Company Vehicle (Car)':
        return g('rate_company_car');
      case 'Company Vehicle (Bike)':
        return g('rate_company_bike');
      case 'Company Vehicle': // legacy
        return g('rate_company_car');
      case 'Bus':
      case 'Taxi':
      case 'Mixed':
        return 0;
      default:
        return 0;
    }
  }

  static double _legDist(Map l) {
    double n(String k) => (l[k] is num) ? (l[k] as num).toDouble() : 0.0;
    return legKmFromReadings(
      hasOdometer: (l['has_odometer'] ?? 1) == 1,
      start: n('start_odometer'),
      end: n('end_odometer'),
      storedKm: n('leg_distance_km'),
    );
  }

  // Replace the trip's vehicle legs and recompute distance + cost estimate.
  static Future<void> _saveTripLegsNow(
      String tripName, List<Map<String, dynamic>> legs) async {
    final rates = await getTripRates();
    final forTotals = <TripLegInput>[];
    final clean = <Map<String, dynamic>>[];
    for (final l in legs) {
      final d = _legDist(l);
      // Collected for the shared rule rather than totalled here — the
      // dashboard writes trips too, and the two must agree exactly on what a
      // rep is paid. See core/trip_totals.dart and
      // shared/fixtures/trip_totals.json.
      forTotals.add(TripLegInput(
        mode: l['mode'] as String?,
        km: d,
        hasOdometer: (l['has_odometer'] ?? 1) == 1,
        claimedAmount: ((l['claimed_amount'] ?? 0) as num).toDouble(),
      ));
      clean.add({
        if (l['name'] != null) 'name': l['name'],
        'mode': l['mode'],
        'vehicle_no': l['vehicle_no'],
        'has_odometer': l['has_odometer'] ?? 1,
        'start_odometer': l['start_odometer'] ?? 0,
        'end_odometer': l['end_odometer'] ?? 0,
        'leg_distance_km': d,
        'claimed_amount': l['claimed_amount'] ?? 0,
        'custom_approved_amount': l['custom_approved_amount'] ?? 0,
        'status': l['status'] ?? 'Pending',
        'custom_approval_remarks': l['custom_approval_remarks'],
        'custom_not_verified': l['custom_not_verified'] ?? 0,
        'custom_actual_start_odometer': l['custom_actual_start_odometer'] ?? 0,
        'custom_actual_end_odometer': l['custom_actual_end_odometer'] ?? 0,
        'start_odometer_photo': l['start_odometer_photo'],
        'end_odometer_photo': l['end_odometer_photo'],
        'custom_end_time': l['custom_end_time'],
        'remarks': l['remarks'],
      });
    }
    final totals =
        tripTotalsFromLegs(forTotals, (m) => rateForMode(rates, m));
    final body = <String, dynamic>{
      'legs': clean,
      'odometer_distance_km': totals.odometerKm,
      'total_distance_km': totals.totalKm,
      'estimated_cost': totals.cost,
      'primary_mode': totals.primaryMode,
      'cost_basis': totals.costBasis,
    };
    await _put('Trip', tripName, body);
  }

  // Upload a file attached to a parent doc, return its file_url (for child rows).
  static Future<String?> _uploadFileGetUrlNow({
    required String filePath,
    String? doctype,
    String? docname,
    String filename = 'bill.jpg',
  }) async {
    // A name nobody else has, so the file can be found again if the reply is
    // lost. On a weak signal Frappe often stores the photo and the answer never
    // reaches the phone; the leg was then saved with no link and HR saw
    // "No photo" beside a file that was sitting on the Trip all along (Sep 2026:
    // TRP-00427, 00481, 00521, 00523, 00555).
    final dot = filename.lastIndexOf('.');
    final stem = dot > 0 ? filename.substring(0, dot) : filename;
    final ext = dot > 0 ? filename.substring(dot) : '.jpg';
    final unique = '${stem}_${DateTime.now().millisecondsSinceEpoch}$ext';

    final map = <String, dynamic>{
      'file': await MultipartFile.fromFile(filePath, filename: unique),
      'is_private': 1,
    };
    if (doctype != null) map['doctype'] = doctype;
    if (docname != null) map['docname'] = docname;

    Object? failure;
    try {
      // The session-wide 20 s receive timeout is meant for JSON. A photo on one
      // bar of signal can take longer than that just to leave the phone, and
      // Frappe then stores it after the phone has already given up and saved
      // the leg without it (TRP-00615: 14 s late, TRP-00630: 32 s). Two minutes
      // each way; the dialog shows "Uploading…" for all of it.
      final r = await Session.I.dio.post('/api/method/upload_file',
          data: FormData.fromMap(map),
          options: Options(
            sendTimeout: const Duration(minutes: 2),
            receiveTimeout: const Duration(minutes: 2),
          ));
      if (r.statusCode == 200 || r.statusCode == 201) {
        final d = r.data;
        if (d is Map && d['message'] is Map) {
          final url = d['message']['file_url'] as String?;
          if (url != null && url.isNotEmpty) return url;
        }
      }
    } catch (e) {
      failure = e;
    }

    // No usable answer. Before calling it a failure, ask whether the server
    // kept the file anyway. Only possible when it was attached to a document.
    if (doctype != null && docname != null) {
      final stemOnly = unique.substring(0, unique.length - ext.length);
      // Up to ~20 s: long enough for a file still being written when the
      // reply was lost. One that lands later still reaches the leg — the
      // manna_file_odometer_photo Server Script links it (app/server/).
      for (var i = 0; i < 5; i++) {
        try {
          final rows = await _list('File',
              fields: '["file_url"]',
              filters: jsonEncode([
                ['attached_to_doctype', '=', doctype],
                ['attached_to_name', '=', docname],
                ['file_name', 'like', '$stemOnly%'],
              ]),
              limit: 1);
          if (rows.isNotEmpty) {
            final url = rows.first['file_url'] as String?;
            if (url != null && url.isNotEmpty) return url;
          }
        } catch (_) {
          // Still no signal — try again shortly, then give up honestly.
        }
        await Future<void>.delayed(const Duration(seconds: 4));
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  /// Rewrites a trip's expense table.
  ///
  /// [modified] is the trip's `modified` as it was read. Sent with the write,
  /// Frappe refuses it if anyone has saved the trip since, and this returns
  /// false. That matters because the table is replaced wholesale: since tagged
  /// reps can add their own expenses, the owner and a passenger can both be
  /// writing, and an unconditional save from a stale copy silently deletes
  /// whatever the other one added. A kept save replayed by the sync engine
  /// carries no [modified] and writes as it always did.
  static Future<bool> _saveTripExpensesNow(
      String tripName, List<Map<String, dynamic>> expenses,
      {String? modified}) async {
    double total = 0;
    // Built by `tripExpenseRow`, which is the single place that knows which
    // fields a row carries. A whitelist inline here is what silently dropped
    // `custom_for_person` on every save.
    final clean = expenses.map((e) {
      if (e['amount'] is num) total += (e['amount'] as num).toDouble();
      return tripExpenseRow(e);
    }).toList();
    final stamp = (modified ?? '').trim();
    final r = await Session.I.dio.put(
        '${_res('Trip')}/${Uri.encodeComponent(tripName)}',
        data: {
          if (stamp.isNotEmpty && stamp != 'null') 'modified': stamp,
          'expenses': clean,
          'total_expenses': total,
        });
    final sc = r.statusCode ?? 0;
    if (sc >= 200 && sc < 300) return true;
    final text = '${r.data}'.toLowerCase();
    if (sc == 409 ||
        text.contains('timestampmismatch') ||
        text.contains('has been modified')) {
      return false;
    }
    throw Exception(_frappeError(r));
  }

  /// This rep's trips between two dates, with distance and expenses.
  ///
  /// Both the trips they own and the ones they were tagged onto, because a rep
  /// riding with a colleague still travelled the distance and a summary that
  /// omitted those days would read as time off.
  ///
  /// Each row carries `_mine`, false when the trip belongs to a colleague who
  /// tagged this rep onto it. Whether the cost is *shared* is read off
  /// `tagged_csv` by `isSharedTrip` rather than flagged here, so one definition
  /// serves both the totals and the row.
  static Future<List<Map<String, dynamic>>> getExpenseSummary({
    required String from,
    required String to,
  }) async {
    final me = Session.I.salesPerson;
    if (me == null) return [];
    const f = '["name","trip_date","purpose","status","sales_person",'
        '"total_distance_km","odometer_distance_km","total_expenses",'
        '"estimated_cost","final_cost","tagged_csv"]';
    final range = '["trip_date",">=","$from"],["trip_date","<=","$to"],'
        '["status","!=","Cancelled"]';

    final results = await Future.wait([
      _list('Trip',
          fields: f,
          filters: '[$range,["sales_person","=","$me"]]',
          orderBy: 'trip_date desc',
          limit: 0),
      // Trips somebody else raised and tagged this rep onto.
      _list('Trip',
              fields: f,
              filters: '[$range,["tagged_csv","like","%|$me|%"]]',
              orderBy: 'trip_date desc',
              limit: 0)
          .catchError((_) => <Map<String, dynamic>>[]),
    ]);

    final byName = <String, Map<String, dynamic>>{};
    for (final t in results[0]) {
      t['_mine'] = true;
      byName['${t['name']}'] = t;
    }
    for (final t in results[1]) {
      // A trip this rep owns *and* is tagged on is still one trip.
      final n = '${t['name']}';
      if (byName.containsKey(n)) continue;
      t['_mine'] = false;
      byName[n] = t;
    }

    final list = byName.values.toList()
      ..sort((a, b) => '${b['trip_date']}'.compareTo('${a['trip_date']}'));
    return list;
  }

  // HR: all trips with expense totals + tagged members.
  static Future<List<Map<String, dynamic>>> getAllTripsForHR() => _list('Trip',
      fields:
      '["name","trip_date","purpose","status","sales_person","estimated_cost","final_cost","total_expenses","total_distance_km","tagged_csv"]',
      orderBy: 'trip_date desc',
      limit: 200);

  static Future<List<Map<String, dynamic>>> getTrips() => _list('Trip Log',
      fields:
      '["name","sales_person","vehicle_no","trip_date","start_odometer","end_odometer","distance_km"]',
      filters: _mineFilter(),
      limit: 50);

  static Future<String> _createTripStartNow({
    required String salesPerson,
    required String vehicleNo,
    required double startOdo,
    required double lat,
    required double lng,
  }) async {
    final stamp =
    nowStamp();
    final body = {
      'trip_date': stamp.substring(0, 10),
      'sales_person': salesPerson,
      'vehicle_no': vehicleNo,
      'start_time': stamp,
      'start_odometer': startOdo,
      'start_latitude': lat,
      'start_longitude': lng,
    };
    final r = await Session.I.dio.post(_res('Trip Log'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<void> _tripEndNow({
    required String tripName,
    required double startOdo,
    required double endOdo,
    required double lat,
    required double lng,
  }) async {
    final stamp =
    nowStamp();
    final body = {
      'end_time': stamp,
      'end_odometer': endOdo,
      'distance_km': endOdo - startOdo,
      'end_latitude': lat,
      'end_longitude': lng,
    };
    final r = await Session.I.dio
        .put('${_res('Trip Log')}/${Uri.encodeComponent(tripName)}', data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  /// Whether this login's own capture stands without anyone checking it.
  ///
  /// Only a sales manager's does. They are the person the queue would send it
  /// to, so routing their own capture into their own inbox asks them to
  /// approve themselves — and the photo exists solely for that check, which is
  /// why they are not asked for one either.
  ///
  /// A rep's capture still goes through both. The photograph is the only
  /// evidence that the coordinates belong to the shop rather than to wherever
  /// the phone happened to be, and it is a manager who says so.
  ///
  /// Decided here rather than on each screen, so no caller can forget it and
  /// quietly let a rep self-verify.
  static bool get _selfVerifies => Session.I.isManager;

  static String get _capturedStatus =>
      _selfVerifies ? 'Verified' : 'Pending Verification';

  /// True when this login must photograph the place it is capturing.
  /// Read by the capture screens; the same rule as [_selfVerifies], inverted.
  static bool get locationPhotoRequired => !_selfVerifies;

  /// [recapture] is a rep saying the pin already on record is in the wrong
  /// place, having stood at the shop and found they cannot punch in.
  static Future<void> captureCustomerLocation({
    required String customer,
    required String salesPerson,
    required double lat,
    required double lng,
    bool recapture = false,
    double? existingLat,
    double? existingLng,
  }) async {
    // Checked here rather than on the screen so no future caller can write a
    // verified pair without passing it. A rep's capture is never refused by
    // this — see `capture_rules.dart`.
    final verdict = checkCapture(
        selfVerifying: _selfVerifies,
        lat: lat,
        lng: lng,
        existingLat: existingLat,
        existingLng: existingLng);
    if (!verdict.allowed) throw CaptureRefused(verdict);

    final stamp =
    nowStamp();
    final body = {
      'custom_latitude': lat,
      'custom_longitude': lng,
      'custom_location_status': _capturedStatus,
      'custom_location_captured_by': salesPerson,
      'custom_location_captured_on': stamp,
      // A self-verified capture has to write the verified pair as well.
      // Nothing else will: there is no queue entry for anyone to approve, and
      // those are the coordinates every later check reads.
      if (_selfVerifies) ...{
        'custom_verified_latitude': lat,
        'custom_verified_longitude': lng,
      }
      // Clearing the old pair is the whole point of a re-capture. A rep's
      // capture only writes the unverified pair, and `registeredPlacesFor`
      // prefers the verified one — so leaving a wrong pin there would let it
      // go on refusing the punch no matter how many times the rep re-captured.
      // Frappe reads the cleared field back as 0, which `isRealCoordinate`
      // already discards, so the fallback to the captured pair is what runs.
      else if (recapture) ...{
        'custom_verified_latitude': null,
        'custom_verified_longitude': null,
      },
    };
    final r = await Session.I.dio.put(
        '${_res('Customer')}/${Uri.encodeComponent(customer)}',
        data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  static Future<void> _uploadPhotoNow({
    required String docname,
    required String fieldname,
    required String filePath,
    String doctype = 'Trip Log',
    String filename = 'photo.jpg',
  }) async {
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath, filename: filename),
      'doctype': doctype,
      'docname': docname,
      'fieldname': fieldname,
      'is_private': 1,
    });
    // The session-wide 20 s timeout is sized for JSON, and a banner photo on
    // one bar of signal cannot clear it — the capture then threw and the rep
    // was told it failed while the file was still uploading. Two minutes each
    // way, the same allowance `uploadFileGetUrl` already gives trip and bill
    // photos (the 11 Oct release fixed those and missed this path).
    final r = await Session.I.dio.post('/api/method/upload_file',
        data: form,
        options: Options(
          sendTimeout: const Duration(minutes: 2),
          receiveTimeout: const Duration(minutes: 2),
        ));
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
    // `fieldname` only records which field the file is for; Frappe attaches
    // it and leaves the field itself empty. Every site photo captured before
    // 11 Oct 2026 sat attached to its site with `banner_photo` blank, and the
    // manager verified sites without ever seeing one. Best effort: the file
    // is attached either way, and [attachedPhotos] finds it from there.
    final d = r.data;
    final url = d is Map && d['message'] is Map ? d['message']['file_url'] : null;
    if (url is String && url.isNotEmpty) {
      try {
        await _put(doctype, docname, {fieldname: url});
      } catch (_) {}
    }
  }

  /// Photos attached to [names] of [doctype] for [field], by document name.
  /// For records whose photo field was never filled in — see [uploadPhoto].
  /// The newest attachment wins when a place was captured more than once.
  static Future<Map<String, String>> attachedPhotos(
      String doctype, String field, List<String> names) async {
    if (names.isEmpty) return {};
    final rows = await _list('File',
        fields: '["attached_to_name","file_url"]',
        filters: jsonEncode([
          ['attached_to_doctype', '=', doctype],
          ['attached_to_field', '=', field],
          ['attached_to_name', 'in', names],
        ]),
        orderBy: 'creation asc');
    return {
      for (final f in rows)
        if ('${f['file_url'] ?? ''}'.isNotEmpty)
          '${f['attached_to_name']}': '${f['file_url']}'
    };
  }

  // -------- Attendance --------
  /// Today's Attendance Log, falling back to the last copy the phone saw
  /// today when there is no signal — so a rep who punched in this morning and
  /// lost signal is still shown Punch Out, not Punch In. Keyed by the day, so
  /// yesterday's row can never be served as today's.
  static Future<List<Map<String, dynamic>>> getTodayAttendance(
      String salesPerson) {
    final day = today();
    return _cachedRows(
        CacheKeys.attendance(salesPerson, day),
        () => _list('Attendance Log',
            fields:
            '["name","sales_person","attendance_date","status","punch_in_time","punch_out_time","working_hours"]',
            filters:
            '[["sales_person","=","$salesPerson"],["attendance_date","=","$day"]]',
            limit: 1));
  }

  // ---- Attendance calendar + regularization ----
  static String _monthBounds(int year, int month, bool last) {
    final y = year.toString().padLeft(4, '0');
    final m = month.toString().padLeft(2, '0');
    if (!last) return '$y-$m-01';
    final lastDay = DateTime(year, month + 1, 0).day;
    return '$y-$m-${lastDay.toString().padLeft(2, '0')}';
  }

  static Future<List<Map<String, dynamic>>> getAttendanceForMonth(
      String rep, int year, int month) {
    return _list('Attendance Log',
        fields:
        '["name","attendance_date","punch_in_time","punch_out_time","working_hours","status"]',
        filters:
        '[["sales_person","=","$rep"],["attendance_date","between",["${_monthBounds(year, month, false)}","${_monthBounds(year, month, true)}"]]]',
        orderBy: 'attendance_date asc');
  }

  static Future<List<Map<String, dynamic>>> getRegularizationsForMonth(
      String rep, int year, int month) {
    return _list('Attendance Regularization',
        fields:
        '["name","attendance_date","status","requested_punch_in","requested_punch_out","reason"]',
        filters:
        '[["sales_person","=","$rep"],["attendance_date","between",["${_monthBounds(year, month, false)}","${_monthBounds(year, month, true)}"]]]',
        orderBy: 'attendance_date asc');
  }

  static Future<String> myTeamManager() async {
    final me = Session.I.salesPerson;
    if (me == null) return '';
    final sp = await _list('Sales Person',
        fields: '["custom_team_manager"]',
        filters: '[["name","=","$me"]]',
        limit: 1);
    return sp.isNotEmpty
        ? (sp.first['custom_team_manager'] ?? '').toString()
        : '';
  }

  static Future<void> createRegularization({
    required String attendanceDate,
    required String? punchIn,
    required String? punchOut,
    required String reason,
  }) async {
    final isMgr = Session.I.isManager;
    final body = {
      'sales_person': Session.I.salesPerson,
      'attendance_date': attendanceDate,
      'requested_punch_in': punchIn,
      'requested_punch_out': punchOut,
      'reason': reason,
      'requester_is_manager': isMgr ? 1 : 0,
      'team_manager': await myTeamManager(),
      'approver_type': isMgr ? 'HR' : 'Sales Manager',
      'status': 'Pending Approval',
    };
    final r =
    await Session.I.dio.post(_res('Attendance Regularization'), data: body);
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
  }

  static Future<List<Map<String, dynamic>>>
  getPendingRegularizationsForManager() {
    final team = Session.I.managedTeam;
    if (team == null || team.isEmpty) return Future.value([]);
    return _list('Attendance Regularization',
        fields:
        '["name","sales_person","attendance_date","requested_punch_in","requested_punch_out","reason","status"]',
        filters:
        '[["status","=","Pending Approval"],["approver_type","=","Sales Manager"],["team_manager","=","$team"]]',
        orderBy: 'attendance_date asc');
  }

  /// Corrections already decided, newest first: the dashboard's Decided tab,
  /// where a decision can be taken back (on the phone since 3 Dec 2026).
  static Future<List<Map<String, dynamic>>> getDecidedRegularizations(
      {required bool forHR}) {
    final team = Session.I.managedTeam;
    if (!forHR && (team == null || team.isEmpty)) return Future.value([]);
    return _list('Attendance Regularization',
        fields:
            '["name","sales_person","attendance_date","requested_punch_in","requested_punch_out","reason","status","decided_by","decision_remarks","completion_status"]',
        filters: forHR
            ? '[["status","!=","Pending Approval"],["approver_type","=","HR"]]'
            : '[["status","!=","Pending Approval"],["approver_type","=","Sales Manager"],["team_manager","=","$team"]]',
        orderBy: 'attendance_date desc',
        limit: 100);
  }

  /// Takes a correction back to pending, so it can be decided again. The
  /// dashboard's `revokeRegularization`: `completion_status` is left alone,
  /// because un-approving does not un-rewrite an attendance log already
  /// changed, and clearing the flag would hide that the two disagree.
  static Future<void> _revokeRegularizationNow(String name) =>
      _put('Attendance Regularization', name, {
        'status': 'Pending Approval',
        'decided_by': '',
        'decision_remarks':
            'Decision revoked by ${Session.I.salesPersonLabel ?? Session.I.email}',
      });

  static Future<void> revokeRegularization(String name) => writeOrQueue(
      kind: 'revoke_regularization',
      label: 'Regularization decision revoked',
      args: {'name': name});

  static Future<List<Map<String, dynamic>>> getPendingRegularizationsForHR() {
    return _list('Attendance Regularization',
        fields:
        '["name","sales_person","attendance_date","requested_punch_in","requested_punch_out","reason","status"]',
        filters:
        '[["status","=","Pending Approval"],["approver_type","=","HR"]]',
        orderBy: 'attendance_date asc');
  }

  static Future<void> _approveRegularizationNow(
      Map<String, dynamic> reg, bool approve) async {
    final name = reg['name'] as String;
    if (!approve) {
      await _put('Attendance Regularization', name,
          {'status': 'Rejected', 'decided_by': Session.I.email});
      return;
    }
    final rep = reg['sales_person'] as String;
    final date = reg['attendance_date'] as String;
    final pin = reg['requested_punch_in'];
    final pout = reg['requested_punch_out'];
    double hours = 0;
    try {
      if (pin != null && pout != null) {
        final a = DateTime.parse('$pin'.replaceFirst(' ', 'T'));
        final b = DateTime.parse('$pout'.replaceFirst(' ', 'T'));
        hours = b.difference(a).inMinutes / 60.0;
        if (hours < 0) hours = 0;
      }
    } catch (_) {}
    hours = double.parse(hours.toStringAsFixed(2));
    final logBody = {
      'punch_in_time': pin,
      'punch_out_time': pout,
      'working_hours': hours,
      'status': pout != null ? 'Punched Out' : 'Punched In',
    };
    final existing = await _list('Attendance Log',
        fields: '["name"]',
        filters: '[["sales_person","=","$rep"],["attendance_date","=","$date"]]',
        limit: 1);
    if (existing.isNotEmpty) {
      await _put('Attendance Log', existing.first['name'] as String, logBody);
    } else {
      await Session.I.dio.post(_res('Attendance Log'),
          data: {'sales_person': rep, 'attendance_date': date, ...logBody});
    }
    await _put('Attendance Regularization', name,
        {'status': 'Approved', 'decided_by': Session.I.email});
  }

  /// What was actually punched on the days these corrections are for, keyed
  /// `rep|date`. A day with no log is simply absent from the map.
  ///
  /// The approver was shown only what the rep asked for, and could not tell a
  /// forgotten punch-out from a day nobody punched at all.
  static Future<Map<String, Map<String, dynamic>>> attendanceLogsFor(
      List<Map<String, dynamic>> regs) async {
    final reps = {for (final r in regs) '${r['sales_person'] ?? ''}'}
      ..remove('');
    final dates = {for (final r in regs) '${r['attendance_date'] ?? ''}'}
      ..remove('');
    if (reps.isEmpty || dates.isEmpty) return {};
    final rows = await _list('Attendance Log',
        fields:
            '["sales_person","attendance_date","punch_in_time","punch_out_time"]',
        filters: '[["sales_person","in",${_inList(reps.toList())}],'
            '["attendance_date","in",${_inList(dates.toList())}]]');
    return {
      for (final l in rows) '${l['sales_person']}|${l['attendance_date']}': l
    };
  }

  /// `yyyy-MM-dd HH:mm:ss`, the shape Frappe wants for a Datetime field.
  static String _stamp(DateTime t) =>
      t.toIso8601String().substring(0, 19).replaceFirst('T', ' ');

  /// The inverse of [_stamp], or null for nothing or for junk — which the
  /// callers read as "now".
  static DateTime? _parseStamp(String? s) =>
      (s == null || s.isEmpty) ? null : DateTime.tryParse(s.replaceFirst(' ', 'T'));

  /// [at] is the moment of the punch, `yyyy-MM-dd HH:mm:ss`; omitted, it is
  /// now on the server's clock. The window is judged on [at], not on when the
  /// write happens to go: a punch taken at 08:55 with no signal and sent at
  /// noon was a punch at 08:55.
  static Future<String> punchIn({
    required String salesPerson,
    required double lat,
    required double lng,
    String? at,
  }) async {
    final now = _parseStamp(at) ?? ServerClock.I.now();
    if (minuteOfDay(now) < kPunchInFromMinute) {
      throw const AttendanceWindowError(
          'Punch-in opens at 5:00 AM. If you started before that, punch in now '
          'and request a regularization for the earlier time.');
    }
    final stamp = _stamp(now);
    // One record a day. A punch-in on a day that already has one — the home
    // card had not loaded it yet, another phone, a reply that was lost — is
    // that record, not a second one beside it (13 Nov 2026). Two records for
    // a day left HR reading whichever came first, and a punch-out on the
    // other one read as the rep's day ending early. The queued path did this
    // already; now the direct one does too.
    final existing = await _list('Attendance Log',
        fields: '["name"]',
        filters: jsonEncode([
          ['sales_person', '=', salesPerson],
          ['attendance_date', '=', stamp.substring(0, 10)],
        ]),
        limit: 1);
    if (existing.isNotEmpty) return '${existing.first['name']}';
    final body = {
      'attendance_date': stamp.substring(0, 10),
      'sales_person': salesPerson,
      'status': 'Punched In',
      'punch_in_time': stamp,
      'punch_in_latitude': lat,
      'punch_in_longitude': lng,
    };
    final r = await Session.I.dio.post(_res('Attendance Log'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  /// Records the moment the rep finished. Punching out a second time is
  /// allowed and simply replaces the first — the last one is the official
  /// punch-out, and the hours are recomputed from it.
  ///
  /// Throws [AttendanceWindowError] when [now] is past the punch-out cut-off.
  /// The one copy of that rule: [punchOut] runs it, and so does a punch-out
  /// queued behind a punch-in that is itself still on the phone, which
  /// nothing else checks before it waits.
  static void checkPunchOutWindow(DateTime now) {
    if (minuteOfDay(now) > kPunchOutUntilMinute) {
      throw AttendanceWindowError(
        'Punch-out closed at 9:30 PM. Request a regularization for today and '
        'your manager can set the time you actually finished.',
        regularizeDate: DateTime(now.year, now.month, now.day),
      );
    }
  }

  /// [at] as on [punchIn]. The hours run to [at], so a punch-out sent late
  /// does not pay the rep for the drive back into coverage.
  static Future<double> punchOut({
    required String name,
    required String punchInTime,
    required double lat,
    required double lng,
    String? at,
  }) async {
    final now = _parseStamp(at) ?? ServerClock.I.now();
    checkPunchOutWindow(now);
    double hours = 0;
    try {
      final tin = DateTime.parse(punchInTime.replaceFirst(' ', 'T'));
      hours = now.difference(tin).inMinutes / 60.0;
      if (hours < 0) hours = 0;
    } catch (_) {}
    hours = double.parse(hours.toStringAsFixed(2));
    final body = {
      'punch_out_time': _stamp(now),
      'punch_out_latitude': lat,
      'punch_out_longitude': lng,
      'working_hours': hours,
      'status': 'Punched Out',
    };
    final r = await Session.I.dio.put(
        '${_res('Attendance Log')}/${Uri.encodeComponent(name)}',
        data: body);
    if (r.statusCode == 200 || r.statusCode == 201) return hours;
    throw Exception(_frappeError(r));
  }

  // -------- Expenses --------
  static Future<List<Map<String, dynamic>>> getMyExpenses() => _list(
      'Expense Entry',
      fields:
      '["name","sales_person","expense_date","category","amount","status","remarks"]',
      filters: _mineFilter(),
      limit: 50);

  static Future<String> createExpense({
    required String salesPerson,
    required String category,
    required double amount,
    String? remarks,
    // The day it was spent, when it is sent later from the outbox.
    String? date,
  }) async {
    final body = {
      'expense_date': date ?? today(),
      'sales_person': salesPerson,
      'category': category,
      'amount': amount,
      'status': 'Pending',
      if (remarks != null && remarks.isNotEmpty) 'remarks': remarks,
    };
    final r = await Session.I.dio.post(_res('Expense Entry'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  // -------- Day map (rep's day plotted on a map) --------
  // Read-only: uses coordinate fields already written by check-in, punch and
  // trip start/end. No backend changes needed.
  static Future<List<Map<String, dynamic>>> getVisitsForDay(
      String rep, String date) async =>
      _withLeadNames(await _list('Sales Visit',
          fields:
          '[$_visitFields,"check_in_time","check_in_latitude","check_in_longitude"]',
          filters: '[["sales_person","=","$rep"],["visit_date","=","$date"]]',
          orderBy: 'check_in_time asc'));

  static Future<List<Map<String, dynamic>>> getAttendanceForDay(
      String rep, String date) =>
      _list('Attendance Log',
          fields:
          '["name","attendance_date","punch_in_time","punch_out_time","punch_in_latitude","punch_in_longitude","punch_out_latitude","punch_out_longitude"]',
          filters:
          '[["sales_person","=","$rep"],["attendance_date","=","$date"]]',
          limit: 10);

  static Future<List<Map<String, dynamic>>> getTripsForDay(
      String rep, String date) =>
      _list('Trip',
          fields:
          '["name","purpose","trip_date","start_time","end_time","start_latitude","start_longitude","end_latitude","end_longitude"]',
          filters: '[["sales_person","=","$rep"],["trip_date","=","$date"]]',
          orderBy: 'creation asc');

  // Reps the current user may view on the day map.
  // HR / GM: everyone. Plain manager: their team (plus self if they're a rep).
  static Future<List<Map<String, dynamic>>> getPickableReps() async {
    if (Session.I.isHR || Session.I.isGM) {
      final list = await _list('Sales Person',
          fields: '["name","sales_person_name"]',
          filters: '[["is_group","=",0]]',
          orderBy: 'name asc');
      return list
          .map((e) => {
        'name': e['name'],
        'label': (e['sales_person_name'] ?? e['name']),
      })
          .toList();
    }
    final me = Session.I.salesPerson;
    final reps = <Map<String, dynamic>>[];
    if (me != null && me.isNotEmpty && !Session.I.teamReps.contains(me)) {
      reps.add({'name': me, 'label': Session.I.salesPersonLabel ?? me});
    }
    reps.addAll(Session.I.teamReps.map((r) => {'name': r, 'label': r}));
    return reps;
  }

  // Append one GPS point to a trip's route (read-modify-write the child list,
  // same pattern as legs/expenses). Used by the 20-min route tracker.
  /// Appends a batch of recorded points to a trip in one write.
  ///
  /// A batch rather than one call per point, because a phone coming back into
  /// signal after an hour has a dozen waiting, and each one otherwise re-reads
  /// the whole trip and rewrites the whole child table.
  ///
  /// Each point carries the time it was actually taken. Stamping them on
  /// arrival would draw the route through wherever the rep happened to regain
  /// signal rather than where they had been.
  static Future<void> appendTripGpsPoints(
          String tripName, List<TripPoint> points) =>
      NetCache.liveOnly(() => _appendTripGpsPointsLive(tripName, points));

  // Live only: the points already on the trip are read and written back
  // whole, so a kept copy of the trip would write the newer points away.
  static Future<void> _appendTripGpsPointsLive(
      String tripName, List<TripPoint> points) async {
    if (points.isEmpty) return;
    // A trip started with no signal is drawn once the server has it; until
    // then its points wait (refused here, kept and retried by TripPoints).
    tripName = await Outbox.realName(tripName);
    if (isLocalName(tripName)) {
      throw const OutboxRefused('Waiting for the trip to be sent first.');
    }
    final trip = await getTrip(tripName);
    final existing =
        ((trip?['gps_points'] as List?) ?? []).cast<Map<String, dynamic>>();
    final rows = existing
        .map((p) => {
              if (p['name'] != null) 'name': p['name'],
              'timestamp': p['timestamp'],
              'latitude': p['latitude'],
              'longitude': p['longitude'],
            })
        .toList();
    final seen = <String>{
      for (final r in rows) '${r['timestamp']}|${r['latitude']}|${r['longitude']}'
    };
    for (final p in points) {
      // A flush that half-succeeded and was retried would otherwise double the
      // route back on itself.
      final key = '${p.at}|${p.lat}|${p.lng}';
      if (!seen.add(key)) continue;
      rows.add({'timestamp': p.at, 'latitude': p.lat, 'longitude': p.lng});
    }
    await _put('Trip', tripName, {'gps_points': rows});
  }

  static Future<void> appendTripGpsPoint(
          String tripName, double lat, double lng) =>
      appendTripGpsPoints(
          tripName, [TripPoint(tripName, lat, lng, nowStamp())]);

  // -------- Leave (financial-year allowance of 12 days) --------
  static Future<List<Map<String, dynamic>>> getMyLeaves() => _cachedRows(
      CacheKeys.leaves,
      () => _list('Leave Request',
          fields:
              '["name","leave_date","half_day","half_day_period","leave_days","reason","status","approver_type","is_hr_entry"]',
          filters: _mineFilter('sales_person'),
          orderBy: 'leave_date desc',
          limit: 100));

  /// What paid leave this rep has left.
  ///
  /// A running accrual, not an annual allowance: a balance carried forward
  /// from before the scheme started, plus one day a month since, less what has
  /// been approved. This used to hand everybody a flat twelve days per
  /// financial year, which was wrong in shape as well as in number — nobody
  /// has twelve, and the balances carry forward rather than resetting each
  /// April. See core/leave_balance.dart.
  ///
  /// Returns [LeaveBalance.none] for anybody not on the scheme. That is a
  /// different answer from zero and every caller has to keep it different:
  /// five reps carry a zero balance and still accrue.
  static Future<LeaveBalance> getLeaveBalance(String rep) async {
    // The scheme itself, off the rep's own record so HR can change a balance
    // in Desk without an app release.
    String? from;
    double opening = 0;
    try {
      final rows = await _list('Sales Person',
          fields:
              '["name","custom_leave_opening_balance","custom_leave_accrual_from"]',
          filters: '[["name","=","$rep"]]',
          limit: 1);
      if (rows.isNotEmpty) {
        from = '${rows.first['custom_leave_accrual_from'] ?? ''}';
        opening = _toNum(rows.first['custom_leave_opening_balance']);
      }
    } catch (_) {
      // Unreadable reads as "not on the scheme" rather than as twelve days.
      // Inventing an entitlement is the one failure that costs money.
      return LeaveBalance.none;
    }
    final start = (from ?? '').trim();
    if (start.isEmpty || start == 'null') return LeaveBalance.none;

    // Only leave since accrual began. The opening balance is already net of
    // anything taken before then — counting it twice would charge a rep for
    // the same days again.
    final list = await _cachedRows(
        CacheKeys.leaveBalance,
        () => _list('Leave Request',
            fields: '["leave_days","status","leave_date"]',
            filters:
                '[["sales_person","=","$rep"],["leave_date",">=","${start.substring(0, 10)}"]]',
            limit: 0));

    double taken = 0, pending = 0;
    for (final e in list) {
      final d = _toNum(e['leave_days']);
      switch ('${e['status']}') {
        case 'Approved':
          taken += d;
        case 'Pending Approval':
          pending += d;
      }
    }

    return leaveBalanceFor(
      accrualFrom: start,
      opening: opening,
      taken: taken,
      pending: pending,
      asOf: ServerClock.I.now(),
    );
  }

  static Future<String> createLeaveRequest({
    required String leaveDate,
    required bool halfDay,
    String? halfPeriod,
    required String reason,
  }) async {
    final isMgr = Session.I.isManager;
    final body = {
      'sales_person': Session.I.salesPerson,
      'leave_date': leaveDate,
      'half_day': halfDay ? 1 : 0,
      if (halfDay) 'half_day_period': halfPeriod ?? 'Morning',
      'leave_days': halfDay ? 0.5 : 1,
      'reason': reason,
      'status': 'Pending Approval',
      'approver_type': isMgr ? 'HR' : 'Sales Manager',
      'team_manager': await myTeamManager(),
      'requester_is_manager': isMgr ? 1 : 0,
    };
    final r = await Session.I.dio.post(_res('Leave Request'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<List<Map<String, dynamic>>> getPendingLeaveForManager() {
    final team = Session.I.managedTeam;
    if (team == null || team.isEmpty) return Future.value([]);
    return _list('Leave Request',
        fields:
        '["name","sales_person","leave_date","half_day","half_day_period","leave_days","reason","status"]',
        filters:
        '[["status","=","Pending Approval"],["approver_type","=","Sales Manager"],["team_manager","=","$team"]]',
        orderBy: 'leave_date asc');
  }

  static Future<List<Map<String, dynamic>>> getPendingLeaveForHR() =>
      _list('Leave Request',
          fields:
          '["name","sales_person","leave_date","half_day","half_day_period","leave_days","reason","status"]',
          filters:
          '[["status","=","Pending Approval"],["approver_type","=","HR"]]',
          orderBy: 'leave_date asc');

  // Rep leaves (decided by their sales manager) - HR sees these read-only.
  static Future<List<Map<String, dynamic>>> getTeamLeavesForHR() => _list(
      'Leave Request',
      fields:
      '["name","sales_person","leave_date","half_day","half_day_period","leave_days","reason","status","team_manager"]',
      filters: '[["approver_type","=","Sales Manager"]]',
      orderBy: 'leave_date desc',
      limit: 40);

  static Future<void> _approveLeaveNow(String name, bool approve) => _put(
      'Leave Request',
      name,
      {'status': approve ? 'Approved' : 'Rejected', 'decided_by': Session.I.email});

  static Future<String> _hrCreateLeaveNow({
    required String rep,
    required String leaveDate,
    required bool halfDay,
    String? halfPeriod,
    required String reason,
  }) async {
    final body = {
      'sales_person': rep,
      'leave_date': leaveDate,
      'half_day': halfDay ? 1 : 0,
      if (halfDay) 'half_day_period': halfPeriod ?? 'Morning',
      'leave_days': halfDay ? 0.5 : 1,
      'reason': reason,
      'status': 'Approved',
      'approver_type': 'HR',
      'is_hr_entry': 1,
      'decided_by': Session.I.email,
    };
    final r = await Session.I.dio.post(_res('Leave Request'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<List<Map<String, dynamic>>> getLeavesForMonth(
      String rep, int year, int month) {
    return _list('Leave Request',
        fields:
        '["leave_date","half_day","half_day_period","leave_days","status"]',
        filters:
        '[["sales_person","=","$rep"],["status","=","Approved"],["leave_date","between",["${_monthBounds(year, month, false)}","${_monthBounds(year, month, true)}"]]]',
        orderBy: 'leave_date asc');
  }

  // -------- Customer sites (multiple verified locations per customer) --------
  static Future<List<Map<String, dynamic>>> getCustomerSites(
      String customer) =>
      _list('Customer Site',
          fields:
          '["name","site_name","route","latitude","longitude","verified_latitude","verified_longitude","location_status"]',
          filters: '[["customer","=","$customer"]]',
          orderBy: 'creation asc',
          limit: 0);

  /// Sites belonging to a lead. A lead can have several premises before it is
  /// ever converted, and each one is a separate drop with its own route.
  static Future<List<Map<String, dynamic>>> getLeadSites(String lead) =>
      _list('Customer Site',
          fields:
          '["name","site_name","route","latitude","longitude","verified_latitude","verified_longitude","location_status"]',
          filters: '[["lead","=","$lead"]]',
          orderBy: 'creation asc',
          limit: 0);

  /// Every location that is captured can carry its own route, because every
  /// one of them is a separate place a van has to reach. A customer's second
  /// yard may be on an entirely different run from their office.
  static Future<void> _setSiteRouteNow(String siteName, String route) =>
      _put('Customer Site', siteName, {'route': route});

  static Future<String> createCustomerSite({
    String? customer,
    String? lead,
    required String siteName,
    required double lat,
    required double lng,
    String? route,
  }) async {
    final body = {
      if (customer != null && customer.isNotEmpty) 'customer': customer,
      if (lead != null && lead.isNotEmpty) 'lead': lead,
      'site_name': siteName,
      'latitude': lat,
      'longitude': lng,
      if (route != null && route.isNotEmpty) 'route': route,
      'location_status': 'Pending Verification',
      'captured_by': Session.I.salesPerson,
      'captured_on': nowStamp(),
    };
    final r = await Session.I.dio.post(_res('Customer Site'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  /// Removes a site captured by mistake — the wrong premises, or a duplicate
  /// of one already on the list.
  ///
  /// Deleted rather than disabled: a site that was never a real drop should not
  /// keep appearing in a route list for somebody to plan a van around.
  static Future<void> _deleteSiteNow(String name) async {
    final r = await Session.I.dio
        .delete('${_res('Customer Site')}/${Uri.encodeComponent(name)}');
    if (r.statusCode != 200 && r.statusCode != 202) {
      throw Exception(_frappeError(r));
    }
  }

  static Future<List<Map<String, dynamic>>> getPendingSiteVerifications() {
    final team = Session.I.teamReps;
    if (team.isEmpty) return Future.value([]);
    return _list('Customer Site',
        // `lead` as well as `customer`: a site can belong to either, and a
        // verification card headed by a blank customer tells the manager
        // nothing about what they are approving.
        fields:
        '["name","site_name","customer","lead","captured_by","latitude","longitude","banner_photo"]',
        filters:
        '[["location_status","=","Pending Verification"],["captured_by","in",${_inList(team)}]]',
        orderBy: 'modified desc');
  }

  static Future<void> _approveSiteNow(
      String name, bool approve, dynamic lat, dynamic lng) {
    if (approve) {
      return _put('Customer Site', name, {
        'location_status': 'Verified',
        'verified_latitude': lat,
        'verified_longitude': lng,
      });
    }
    return _put('Customer Site', name, {'location_status': 'Rejected'});
  }

  // Approved POs (ready for SAP) for the logged-in production manager's unit.
  /// Approved orders for the production floor, with the destination route and
  /// the rep who sold each — and NOT the customer.
  ///
  /// 26 Sep 2026, the user: production sees "only the orders and the sales
  /// user who put the orders, just like in SAP". The customer is read to find
  /// the route and then removed from every row, so no screen can show it by
  /// accident. (It was withheld until 19 Aug 2026, shown from then for
  /// dispatch planning, which is parked.) The dashboard's twin is
  /// `listProductionQueue` in client/src/api/client.ts.
  static Future<List<Map<String, dynamic>>> getApprovedPOsForProduction() async {
    final unit = Session.I.productionCompany;
    if (unit == null || unit.isEmpty) return [];
    // The SAP fields are what the row's tick reads (orderProgress). Without
    // them it fell back to the in-app custom_production_status, which only the
    // stage picker wrote — removed 25 September 2026, so it would never move.
    final orders = await _list('Sales Order',
        fields: '["name","customer","grand_total","transaction_date",'
            '"delivery_date","custom_sales_person","custom_production_status",'
            '"custom_production_finish_date","custom_changed_after_approval",'
            '"custom_sap_sales_order","custom_sap_sales_order_status",'
            '"custom_sap_invoice","custom_sap_invoice_date",'
            '"custom_mt_sales_order"]',
        filters:
            '[["custom_company","=","$unit"],["custom_po_status","=","PO Approved - Ready for SAP"]]',
        orderBy: 'transaction_date desc',
        limit: 100);
    if (orders.isEmpty) return orders;

    final codes = orders
        .map((o) => '${o['customer'] ?? ''}')
        .where((c) => c.isNotEmpty)
        .toSet();
    final routes = <String, String>{};
    if (codes.isNotEmpty) {
      final rows = await _list('Customer',
          fields: '["name","custom_sales_route","territory"]',
          filters: '[["name","in",${_inList(codes.toList())}]]');
      for (final r in rows) {
        routes['${r['name']}'] = destinationOf(r);
      }
    }
    for (final o in orders) {
      final code = '${o['customer'] ?? ''}';
      o['destination'] = routes[code] ?? 'No route set';
      withholdCustomer(o);
    }
    return orders;
  }

  /// Everything on a Sales Order that names or reaches the customer.
  static const customerFields = [
    'customer',
    'customer_name',
    'address_display',
    'customer_address',
    'shipping_address',
    'shipping_address_name',
    'contact_person',
    'contact_display',
    'contact_mobile',
    'contact_phone',
    'contact_email',
    'territory',
  ];

  /// Removes the customer from an order before it reaches a production
  /// screen — see [getApprovedPOsForProduction].
  static Map<String, dynamic> withholdCustomer(Map<String, dynamic> o) {
    for (final f in customerFields) {
      o.remove(f);
    }
    return o;
  }

  /// Where an order is going, as production should see it.
  ///
  /// The Sales Route, or nothing. Territory used to stand in when no route was
  /// set, from a time when the routes were still being drawn up — but every
  /// customer sits in the single territory "India", so what reached the floor
  /// was "India (no route set)", which reads like a destination, sorts like a
  /// destination, and tells nobody anything. A blank is more use than a
  /// plausible wrong answer: it cannot be mistaken for somewhere to drive.
  ///
  /// New orders cannot be raised without a route at all — see [_requireRoute] —
  /// so this only speaks for orders taken before that rule existed.
  static String destinationOf(Map<String, dynamic> customer) {
    final route = '${customer['custom_sales_route'] ?? ''}'.trim();
    if (route.isNotEmpty && route != 'null') return route;
    return 'No route set';
  }

  /// One order for the production floor, with the customer stripped out the
  /// same way. Returns the raw document plus a `destination`, less every
  /// field in [customerFields].
  static Future<Map<String, dynamic>> getOrderForProduction(String name) async {
    final o = await getOrder(name);

    final code = '${o['customer'] ?? ''}';
    var destination = 'No route set';
    if (code.isNotEmpty) {
      try {
        final rows = await _list('Customer',
            fields: '["name","custom_sales_route","territory"]',
            filters: '[["name","=","$code"]]',
            limit: 1);
        if (rows.isNotEmpty) destination = destinationOf(rows.first);
      } catch (_) {}
    }
    o['destination'] = destination;
    o.remove('company_address_display');
    return withholdCustomer(o);
  }

  /// True once every line on an order has been dispatched.
  ///
  /// Derived, never stored. A separate "complete" flag would be one more thing
  /// that can disagree with the floor — ticked on an order still being made, or
  /// left unticked on one long gone.
  ///
  /// Once SAP has the order, dispatched means invoiced: the sync writes the
  /// order's `custom_sap_invoice` only when every line has been. Before that,
  /// the in-app status. See `orderProgress` and the `order_progress` cases in
  /// shared/fixtures/sap_order_state.json — the dashboard's tick reads the same.
  /// The order needs `custom_sap_sales_order` and `custom_sap_invoice` fetched.
  static bool isOrderComplete(Map<String, dynamic> order) =>
      orderProgress(SapOrderState.fromOrder(order),
          order['custom_production_status']) ==
      kSapDispatched;

  static Future<List<Map<String, dynamic>>> getCombinedOrders({
    String? customer,
    String? weekStartIso,
  }) {
    final f = <String>[];
    if (customer != null && customer.isNotEmpty) {
      f.add('["customer","=","$customer"]');
    }
    if (weekStartIso != null && weekStartIso.isNotEmpty) {
      f.add('["week_start","=","$weekStartIso"]');
    }
    return _list('Combined Order',
        fields: '["name","customer","customer_name","week_start","week_end",'
            '"status","order_count","total_amount","grouped_by"]',
        filters: f.isEmpty ? null : '[${f.join(',')}]',
        orderBy: 'week_start desc, customer_name asc');
  }

  /// The individual orders inside one combined order.
  ///
  /// Read from the Sales Orders rather than from a list held on the combined
  /// order itself. With membership stored in one place there is nothing to keep
  /// in step, so a combined order can never claim to hold an order that does
  /// not point back at it.
  static Future<List<Map<String, dynamic>>> ordersInCombined(String name) =>
      _list('Sales Order',
          // The SAP pair is what OrderCompleteTick reads once SAP has the
          // order; without it every row would fall back to the in-app status.
          fields: '["name","customer","customer_name","transaction_date",'
              '"grand_total","custom_production_status","custom_sales_person",'
              '"custom_sap_sales_order","custom_sap_invoice",'
              '"custom_mt_sales_order"]',
          filters: '[["custom_combined_order","=","$name"]]',
          orderBy: 'transaction_date asc');

  /// Takes one order back out of its group.
  static Future<void> _ungroupOrderNow(String orderName) async {
    await _put('Sales Order', orderName, {'custom_combined_order': ''});
    await OfflineCache.clear();
  }

  /// One coarse status for a whole order, from its items' stages.
  ///
  /// `custom_production_status` is a Select and accepts only these four values,
  /// so the per-item stage cannot be copied into it — writing "Curing" there is
  /// rejected outright. That split is right anyway: the floor works in fine
  /// stages, the sales side only needs to know whether an order has started,
  /// is running, is ready, or has gone.
  ///
  /// Ready and Dispatched are decided by the **slowest** line — an order is not
  /// ready to ship because one of its lines is packed. Started is decided by
  /// the fastest: once the floor has touched anything, work is under way.
  @visibleForTesting
  static String rollUpStage(List<Map<String, dynamic>> items) =>
      _rollUpStage(items);

  static String _rollUpStage(List<Map<String, dynamic>> items) {
    if (items.isEmpty) return 'Not Started';

    var allDispatched = true;
    var allPackedOrBetter = true;
    var anyStarted = false;

    // A line used to be split in two — the part covered by a shelf
    // reservation, which only had to be picked and packed, and the part being
    // made, which ran the full cycle — and each half was weighed on its own
    // sequence. Reservations are gone, so no line reports a shelf half any
    // more and every line is weighed once, on its own product's sequence.
    void weigh(List<String> stages, String current) {
      // A stage no longer in the sequence counts as unknown rather than as
      // finished, so revising the stage list cannot make an order look done.
      final rank = current.isEmpty ? 0 : stageIndex(stages, current);
      final effective = rank < 0 ? 0 : rank;

      if (effective > 0) anyStarted = true;
      if (current != kStageDispatched) allDispatched = false;
      // "Packed" is the last stage before Dispatched in every family.
      if (effective < stages.length - 2) allPackedOrBetter = false;
    }

    for (final it in items) {
      weigh(stagesForItem(it), '${it['custom_production_stage'] ?? ''}');
    }

    if (allDispatched) return 'Dispatched';
    if (allPackedOrBetter) return 'Ready';
    return anyStarted ? 'In Production' : 'Not Started';
  }

  /// The production manager moving a delivery date, forwards or back.
  ///
  /// The date the customer originally asked for is captured the first time it
  /// moves, and never overwritten after that. Without it the new date is just
  /// a number — nobody, including the person who moved it, can see that it was
  /// moved or what from.
  ///
  /// Only the delivery date is sent. `custom_order_placed_at` never is: the
  /// moment the order was raised is not production's to move, and it is what
  /// every deadline on the order is measured from.
  static Future<void> _setProductionDeliveryDateNow(
      String orderName, String deliveryDate) async {
    final order = await getOrder(orderName);
    final body = <String, dynamic>{'delivery_date': deliveryDate};

    final original = '${order['custom_original_delivery_date'] ?? ''}';
    if (original.isEmpty || original == 'null') {
      final current = '${order['delivery_date'] ?? ''}';
      if (current.isNotEmpty && current != 'null') {
        body['custom_original_delivery_date'] = current.substring(0, 10);
      }
    }
    await _put('Sales Order', orderName, body);
  }

  /// The routes a rep can put a customer on.
  ///
  /// Sales Route replaces Territory as the routing unit. Routes are named per
  /// rep ("Jaimon D - Adoor"), so a rep is offered their own — but they are
  /// still being created, and a rep with none yet would otherwise be shown an
  /// empty dropdown and be unable to set a route at all. In that case every
  /// active route is offered instead.
  /// Cached, because a route list that will not load blocks the rep from
  /// saving a customer at all — and routes change about once a quarter.
  static Future<List<String>> getSalesRoutes({String? forRep}) async {
    Future<List<Map<String, dynamic>>> fetch(String filters) => _list(
        'Sales Route',
        fields: '["name"]',
        filters: filters,
        orderBy: 'name asc');

    final cached = await OfflineCache.read<List<String>>(
      'routes:${forRep ?? 'all'}',
      () async {
        if (forRep != null && forRep.isNotEmpty) {
          /*
           * A pooled unit shares its routes as well as its customers. Without
           * this a rep covering a colleague's leave can see the customer and
           * then cannot set the round it belongs to — half a cover is worse
           * than none, because the order gets raised against the wrong route.
           */
          final clause = Session.I.unitPeers.contains(forRep)
              ? _visibleFilter(kFieldRouteOwner)
              : '["$kFieldRouteOwner","=","$forRep"]';
          if (clause != null) {
            final mine = await fetch('[["is_active","=",1],$clause]');
            if (mine.isNotEmpty) {
              return mine.map((e) => '${e['name']}').toList();
            }
          }
        }
        final all = await fetch('[["is_active","=",1]]');
        return all.map((e) => '${e['name']}').toList();
      },
      decode: (j) => (j as List? ?? []).map((e) => '$e').toList(),
    );
    return cached.value;
  }

  /// Fills in the packing details an Item was imported without.
  ///
  /// A rep standing in front of the product knows what a roll weighs and how
  /// many belts come off it; waiting for the office to fill that in is a sale
  /// lost. So they can supply it once, here.
  ///
  /// **Only ever sends fields that are currently empty.** A packing figure that
  /// has been set is not editable from the app at all — it decides what the
  /// customer is charged, and a number that can be changed after orders have
  /// been priced against it is a number nobody can reconcile. Corrections go
  /// through Desk.
  ///
  /// Returns the fields that were actually written, so the caller can update
  /// its copy without a re-fetch.
  static Future<Map<String, dynamic>> _saveItemPackingNow({
    required String itemCode,
    double? weightPerRoll,
    int? beltsPerRoll,
    double? packLitres,
  }) async {
    // Re-read rather than trusting the caller's copy: another rep may have
    // filled the same item in since this screen loaded, and their figure wins.
    final r = await Session.I.dio
        .get('${_res('Item')}/${Uri.encodeComponent(itemCode)}');
    final doc = (r.data is Map) ? r.data['data'] : null;
    if (doc is! Map) throw Exception('Could not read $itemCode.');

    double num0(dynamic v) =>
        v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);

    final body = <String, dynamic>{};
    if (weightPerRoll != null &&
        weightPerRoll > 0 &&
        num0(doc['custom_weight_per_roll']) <= 0) {
      body['custom_weight_per_roll'] = weightPerRoll;
    }
    if (beltsPerRoll != null &&
        beltsPerRoll > 0 &&
        num0(doc['custom_belts_per_roll']) <= 0) {
      body['custom_belts_per_roll'] = beltsPerRoll;
    }
    if (packLitres != null &&
        packLitres > 0 &&
        num0(doc['custom_pack_litres']) <= 0) {
      body['custom_pack_litres'] = packLitres;
    }
    // What the item ends up with either way: whatever was already on it, plus
    // whatever this rep is adding. Returned even when there is nothing to
    // write, so a row that lost the race still prices off the winner's figures
    // instead of sitting there claiming the item is incomplete.
    final effective = <String, dynamic>{
      for (final f in const [
        'custom_weight_per_roll',
        'custom_belts_per_roll',
        'custom_pack_litres',
      ])
        if (num0(doc[f]) > 0) f: doc[f],
      ...body,
    };

    if (body.isEmpty) return effective;

    try {
      await _put('Item', itemCode, body);
    } on DioException catch (e) {
      // Reps are read-only on Item under stock ERPNext permissions. Said in
      // terms of what to do about it, because the rep cannot grant it and
      // needs to know who can.
      if (e.response?.statusCode == 403) {
        throw Exception('Your login cannot edit the product master. Ask the '
            'office to add the packing details, or to give your role write '
            'access to Item.');
      }
      rethrow;
    }
    // The catalogue is cached for offline use; a stale copy would keep telling
    // the rep the item is incomplete.
    await OfflineCache.clear();
    return effective;
  }

  /// Removes a visit the rep logged by mistake.
  ///
  /// Deleted rather than cancelled: a visit recorded against the wrong shop is
  /// not a thing that happened, and leaving it as a cancelled row would still
  /// count it on the day map and in the visit totals.
  static Future<void> _deleteVisitNow(String name) async {
    final r = await Session.I.dio
        .delete('${_res('Sales Visit')}/${Uri.encodeComponent(name)}');
    if (r.statusCode != 200 && r.statusCode != 202) {
      throw Exception(_frappeError(r));
    }
    await OfflineCache.clear();
  }

  /// What stands in the way of deleting this lead.
  ///
  /// Asked BEFORE the delete, not inferred from the failure afterwards. Frappe
  /// answers a blocked delete with a LinkExistsError naming an internal
  /// doctype — true, and useless to a rep standing in a shop. Reading the
  /// links first is what lets the app say "2 visits are logged against this
  /// lead" instead.
  ///
  /// A failure to read them is reported as a blocker of its own rather than as
  /// "nothing in the way": not knowing what points at a record is not the same
  /// as nothing pointing at it, and only one of those is safe to act on.
  static Future<LeadDeleteBlockers> getLeadDeleteBlockers(
      Map<String, dynamic> lead) async {
    final name = '${lead['name'] ?? ''}';
    final owner = '${lead[kFieldLeadOwner] ?? ''}';
    final me = Session.I.salesPerson ?? '';

    // Ownership first: it decides whether the rest is even worth asking.
    if (owner.isNotEmpty && owner != me) {
      return LeadDeleteBlockers(ownedBy: owner);
    }

    final converted = '${lead['customer'] ?? ''}';

    final visits = await _list('Sales Visit',
        fields: '["name"]', filters: '[["custom_lead","=","$name"]]', limit: 50);
    final orders = await _list('Lead Order',
        fields: '["name"]', filters: '[["lead","=","$name"]]', limit: 50);

    return LeadDeleteBlockers(
      visits: visits.length,
      leadOrders: orders.map((e) => '${e['name']}').toList(),
      customer: converted.isEmpty || converted == 'null' ? null : converted,
    );
  }

  /// Removes a lead the rep captured by mistake.
  ///
  /// Deleted rather than closed: a shop keyed twice, or captured at the wrong
  /// door, is not a lead that went cold — it is a row that should never have
  /// existed, and leaving it as "Do Not Contact" would keep it in every count
  /// of what the territory holds.
  ///
  /// The caller is expected to have checked [getLeadDeleteBlockers] first. This
  /// re-reads the lead and checks again anyway, because there are no Server
  /// Scripts here and the gap between asking and acting is where a colleague's
  /// visit lands.
  static Future<void> _deleteLeadNow(String name) async {
    final fresh = await getLeadDoc(name);
    final blockers = await getLeadDeleteBlockers(fresh);
    final refusal = leadDeleteRefusal(blockers);
    if (refusal != null) throw Exception(refusal);

    final r = await Session.I.dio
        .delete('${_res('Lead')}/${Uri.encodeComponent(name)}');
    if (r.statusCode != 200 && r.statusCode != 202) {
      throw Exception(_frappeError(r));
    }
    await OfflineCache.clear();
  }

  /// The rep's own routes, with enough detail to manage them.
  static Future<List<Map<String, dynamic>>> getMySalesRoutes() {
    final rep = Session.I.salesPerson;
    if (rep == null || rep.isEmpty) return Future.value([]);
    return _list('Sales Route',
        fields: '["name","route_name","sales_person","is_active","visit_day"]',
        filters: '[["sales_person","=","$rep"]]',
        orderBy: 'route_name asc');
  }

  /// Adds a route for this rep.
  ///
  /// Named `Rep - Area`, which is the convention every existing route already
  /// follows and what makes a route list readable when a manager sees several
  /// reps' routes at once. The rep supplies the area only; prefixing their own
  /// name is not their job to remember.
  static Future<String> _createSalesRouteNow(String area) async {
    final rep = Session.I.salesPerson;
    if (rep == null || rep.isEmpty) {
      throw Exception('No sales person linked to this login.');
    }
    final trimmed = area.trim();
    if (trimmed.isEmpty) throw Exception('Enter an area name.');

    final name = trimmed.startsWith('$rep -') ? trimmed : '$rep - $trimmed';
    final r = await Session.I.dio.post(_res('Sales Route'), data: {
      'route_name': name,
      'sales_person': rep,
      'is_active': 1,
    });
    if (r.statusCode != 200 && r.statusCode != 201) {
      throw Exception(_frappeError(r));
    }
    // The route list is cached for offline use, so it has to be dropped or the
    // rep adds a route and cannot see it.
    await OfflineCache.clear();
    return '${r.data['data']['name']}';
  }

  /// Removes a route.
  ///
  /// Frappe refuses this while any customer, lead or site still points at it,
  /// which is the behaviour we want — deleting a route out from under a
  /// customer would leave production with nothing to plan a delivery by. The
  /// refusal surfaces as a readable message rather than being pre-empted here,
  /// because the app cannot see every doctype that might link to it.
  static Future<void> _deleteSalesRouteNow(String name) async {
    final r = await Session.I.dio
        .delete('${_res('Sales Route')}/${Uri.encodeComponent(name)}');
    if (r.statusCode != 200 && r.statusCode != 202) {
      throw Exception(_frappeError(r));
    }
    await OfflineCache.clear();
  }

  /// Updates the details a rep can correct in the field.
  ///
  /// The sales route is the important one: it is the only thing production is
  /// given to plan a delivery by. An order taken against a customer with no
  /// route reaches the floor as "No route set".
  static Future<void> updateCustomer({
    required String name,
    String? salesRoute,
    String? customerGroup,
    String? phone,
    String? address,
    String? gstin,
    String? state,
  }) async {
    final body = <String, dynamic>{};
    if (salesRoute != null && salesRoute.isNotEmpty) {
      body['custom_sales_route'] = salesRoute;
    }
    if (customerGroup != null && customerGroup.isNotEmpty) {
      body['customer_group'] = customerGroup;
    }
    if (phone != null) body['custom_phone'] = phone.trim();
    if (address != null) body['custom_address'] = address.trim();
    if (gstin != null) body['custom_gstin'] = gstin.trim().toUpperCase();
    if (state != null) body['custom_state'] = state.trim();
    if (body.isEmpty) return;
    await _put('Customer', name, body);
  }

  /// The production manager confirming they have seen a post-approval change.
  static Future<void> _acknowledgeOrderChangeNow(String orderName) =>
      _put('Sales Order', orderName, {'custom_changed_after_approval': 0});

  static Future<String> _createRetreadProformaNow({
    required String customer,
    String? customerName,
    required List<Map<String, dynamic>> rates,
    String? notes,
  }) async {
    final body = <String, dynamic>{
      'customer': customer,
      if (customerName != null && customerName.isNotEmpty)
        'customer_name': customerName,
      'sales_rep': Session.I.salesPerson,
      'proforma_date': today(),
      'status': 'Shared',
      'rates': rates,
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
    };
    final r = await Session.I.dio.post(_res('Retread Proforma'), data: body);
    if (r.statusCode == 200 || r.statusCode == 201) {
      return r.data['data']['name'] as String;
    }
    throw Exception(_frappeError(r));
  }

  static Future<List<Map<String, dynamic>>> getMyRetreadProformas() {
    final me = Session.I.salesPerson;
    if (me == null) return Future.value([]);
    return _list('Retread Proforma',
        fields: '["name","customer","customer_name","proforma_date","status"]',
        filters: '[["sales_rep","=","$me"]]',
        orderBy: 'proforma_date desc');
  }

  static Future<Map<String, dynamic>> getRetreadProforma(String name) async {
    final r = await Session.I.dio.get('${_res('Retread Proforma')}/$name');
    return (r.data['data'] as Map).cast<String, dynamic>();
  }

  static Future<void> _supersedeProformaNow(String name) =>
      _put('Retread Proforma', name, {'status': 'Superseded'});

  static Future<List<Map<String, dynamic>>> getMyReadyTyres() {
    final me = Session.I.salesPerson;
    if (me == null) return Future.value([]);
    return _list('Retread Tyre',
        fields:
        '["name","customer","customer_name","tyre_size","tyre_brand","retread_type","tread_pattern","tyre_number","proforma"]',
        filters: '[["sales_rep","=","$me"],["status","=","Ready"]]',
        orderBy: 'customer asc');
  }

  static Future<void> _placeRetreadOrderNow(
      List<String> tyreNames, Map<String, double> rateByName) async {
    final orderRef = 'RO-${DateTime.now().millisecondsSinceEpoch}';
    final orderDate = today();
    for (final n in tyreNames) {
      await _put('Retread Tyre', n, {
        'status': 'Ordered',
        'rate': rateByName[n] ?? 0,
        'order_ref': orderRef,
        'order_date': orderDate,
      });
    }
  }

  static Future<List<Map<String, dynamic>>> getMyRetreadOrderedTyres() {
    final me = Session.I.salesPerson;
    if (me == null) return Future.value([]);
    return _list('Retread Tyre',
        fields:
        '["name","customer","customer_name","tyre_size","retread_type","tyre_number","rate","status","order_ref","order_date","delivery_date","vehicle"]',
        filters:
        '[["sales_rep","=","$me"],["status","in",["Ordered","Scheduled","Delivered","Invoiced"]]]',
        orderBy: 'order_date desc');
  }

  static String _frappeError(Response r) {
    try {
      final d = r.data;
      if (d is Map &&
          d['exception'] != null &&
          d['_server_messages'] == null) {
        var ex = d['exception'].toString();
        if (ex.contains(':')) ex = ex.split(':').last.trim();
        return ex.length > 160 ? ex.substring(0, 160) : ex;
      }
      if (d is Map && d['_server_messages'] != null) {
        final msgs = jsonDecode(d['_server_messages']) as List;
        return msgs.map((m) => jsonDecode(m)['message']).join('\n');
      }
    } catch (_) {}
    return 'HTTP ${r.statusCode}';
  }
}
