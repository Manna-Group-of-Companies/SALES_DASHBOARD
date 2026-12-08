// Payment commitments on the phone (17 Nov 2026): every 10-day payment
// commitment given on an order, by the Manager or the GM, and what became of
// it - the customer-wise history the user asked for, with this login's alerts
// on top. Commitments are given on the order itself (the manager's review, the
// GM's approval); this is where they are followed. It replaces the temporary
// credit extension screens: the two merged on the user's choice. See
// core/payment_commitment.dart.

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/payment_commitment.dart';
import 'package:manna_field_sales/screens/manager/manager_order_review_screen.dart';
import 'package:manna_field_sales/services/api.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _date(Object? v) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch('${v ?? ''}');
  return m == null ? '' : '${m[3]} ${_months[int.parse(m[2]!) - 1]} ${m[1]}';
}

String _rs(Object? v) => 'Rs ${((v is num) ? v : num.tryParse('$v') ?? 0).round()}';

String _s(Object? v) {
  final s = '${v ?? ''}'.trim();
  return s == 'null' ? '' : s;
}

(String, Color) _status(Map r) {
  final st = _s(r['status']);
  if (st == kPcKept) return ('Kept', const Color(0xFF2E7D32));
  if (st == kPcMissed) return (_s(r['cleared_on']).isEmpty ? 'Missed' : 'Missed · cleared', Colors.red.shade700);
  if (st == kPcCancelled) return ('Cancelled', Colors.black45);
  if (st == kPcUnchecked) return ('Payment pending · not yet checked', const Color(0xFFB26A00));
  return ('Payment pending', const Color(0xFFB26A00));
}

Widget _badge(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
    );

class PaymentCommitmentsScreen extends StatefulWidget {
  const PaymentCommitmentsScreen({super.key});
  @override
  State<PaymentCommitmentsScreen> createState() => _PaymentCommitmentsScreenState();
}

class _PaymentCommitmentsScreenState extends State<PaymentCommitmentsScreen> {
  late Future<List<Map<String, dynamic>>> _future = Api.getPaymentCommitments();
  List<Map<String, dynamic>> _alerts = const [];

  /// 'pending', 'missed' or 'all' - the dashboard's three tabs. Missed was
  /// web-only until 3 Dec 2026, and it is the one that sends a customer's
  /// orders to the GM.
  String _tab = 'pending';
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadAlerts();
  }

  // An alert that fails to load must not hide the commitments.
  Future<void> _loadAlerts() async {
    try {
      final a = await Api.getLadderAlerts();
      if (mounted) setState(() => _alerts = a);
    } catch (_) {}
  }

  void _reload() {
    setState(() => _future = Api.getPaymentCommitments());
    _loadAlerts();
  }

  Widget _alertsCard() {
    final unread = _alerts.where((a) => a['read'] != 1).toList();
    if (unread.isEmpty) return const SizedBox.shrink();
    return Card(
      color: const Color(0xFFFFF4E5),
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Alerts (${unread.length})', style: const TextStyle(fontWeight: FontWeight.bold))),
            TextButton(
                onPressed: () async {
                  await Api.markLadderAlertsSeen();
                  _loadAlerts();
                },
                child: const Text('Mark read')),
          ]),
          for (final a in unread.take(10))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text('${_date(a['at'])}  ·  ${a['subject']}', style: const TextStyle(fontSize: 13)),
            ),
        ]),
      ),
    );
  }

  Widget _card(Map<String, dynamic> r) {
    final (label, color) = _status(r);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xFFE5E7EB))),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.push(context,
            MaterialPageRoute(builder: (_) => CommitmentHistoryScreen(customer: _s(r['customer']), name: _s(r['customer_name'])))),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                  child: Text(_s(r['customer_name']).isEmpty ? _s(r['customer']) : _s(r['customer_name']),
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
              _badge(label, color),
            ]),
            const SizedBox(height: 4),
            Text('Pays by ${_date(r['commitment_date'])}  ·  ${r['days']} days  ·  ${_s(r['approver_role']) == 'gm' ? 'GM' : 'Manager'}',
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(
                [
                  _s(r['sales_order']),
                  _rs(r['order_amount']),
                  'given ${_date(r['approved_on'])}',
                  'owed ${_rs(r['outstanding_at'])}, overdue ${_rs(r['overdue_at'])}',
                ].join('  ·  '),
                style: const TextStyle(fontSize: 12.5, color: Colors.black54)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Payment Commitments'), actions: [
        // Each manager's authority and the cap (the dashboard's Approval
        // authority button): read by all, changed by the GM only.
        IconButton(
          tooltip: 'Approval authority',
          icon: const Icon(Icons.admin_panel_settings_outlined),
          onPressed: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => const ApprovalAuthorityScreen())),
        ),
      ]),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError) {
            return Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(humanError(snap.error), textAlign: TextAlign.center)));
          }
          final q = _query.trim().toLowerCase();
          final all = snap.data!
              .where((r) =>
                  q.isEmpty ||
                  '${_s(r['customer_name'])} ${_s(r['customer'])} ${_s(r['sales_order'])}'
                      .toLowerCase()
                      .contains(q))
              .toList();
          final open = all.where((r) => r['status'] == kPcRunning || r['status'] == kPcUnchecked).toList();
          final missed = all.where((r) => r['status'] == kPcMissed).toList();
          final shown = _tab == 'pending'
              ? open
              : _tab == 'missed'
                  ? missed
                  : all;
          ChoiceChip chip(String key, String label) => ChoiceChip(
              label: Text(label),
              selected: _tab == key,
              onSelected: (_) => setState(() => _tab = key));
          return RefreshIndicator(
            onRefresh: () async => _reload(),
            child: ListView(padding: const EdgeInsets.all(12), children: [
              _alertsCard(),
              TextField(
                decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Customer or order',
                    isDense: true,
                    border: OutlineInputBorder()),
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 4, children: [
                chip('pending', 'Payment pending (${open.length})'),
                chip('missed', 'Missed (${missed.length})'),
                chip('all', 'All (${all.length})'),
              ]),
              const SizedBox(height: 8),
              if (shown.isEmpty)
                const Padding(padding: EdgeInsets.all(24), child: Text('No payment commitments.', textAlign: TextAlign.center)),
              for (final r in shown) Padding(padding: const EdgeInsets.only(bottom: 8), child: _card(r)),
            ]),
          );
        },
      ),
    );
  }
}

/// One customer's commitment record in a few lines, for the order review:
/// given (by whom), kept, missed, pending, and whether a missed one still
/// sends their orders to the GM. Taps through to the full history. Shows
/// nothing for a customer who never had one, and nothing if it cannot load.
class CommitmentRecordCard extends StatelessWidget {
  final String customer;
  const CommitmentRecordCard({super.key, required this.customer});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>>(
      future: Api.getCommitmentHistory(customer),
      builder: (context, snap) {
        final h = snap.data;
        if (h == null) return const SizedBox.shrink();
        final given = (h['commitments_given'] as num?) ?? 0;
        final locked = h['gm_lock'] == true;
        if (given == 0 && !locked) return const SizedBox.shrink();
        final rows = ((h['rows'] as List?) ?? const []).whereType<Map>().toList();
        // The latest by date, whatever order the server sent them in.
        final last = rows.isEmpty
            ? null
            : rows.reduce((a, b) => _s(b['approved_on']).compareTo(_s(a['approved_on'])) > 0 ? b : a);
        return Card(
          color: locked ? Colors.red.shade50 : const Color(0xFFF5F5F5),
          elevation: 0,
          margin: EdgeInsets.zero,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => CommitmentHistoryScreen(customer: customer))),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Expanded(
                      child: Text('Payment commitments', style: TextStyle(fontWeight: FontWeight.bold))),
                  const Icon(Icons.chevron_right, size: 18, color: Colors.black45),
                ]),
                const SizedBox(height: 4),
                Text(
                    '$given given (${h['by_manager']} Manager, ${h['by_gm']} GM) · '
                    'kept ${h['kept']} · missed ${h['missed']} · pending ${h['running']}',
                    style: const TextStyle(fontSize: 12.5)),
                if (last != null)
                  Text(
                      'Last: ${_date(last['approved_on'])}, ${last['days']} days, '
                      '${_status(last).$1.toLowerCase()}',
                      style: const TextStyle(fontSize: 12, color: Colors.black54)),
                if (locked)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('A missed commitment is not cleared: orders go to the GM.',
                        style: TextStyle(fontSize: 12.5, color: Colors.red.shade800)),
                  ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// Each manager's approval authority and the manager cap (the dashboard's
/// ApprovalAuthorityModal, on the phone since 3 Dec 2026). The authority is
/// how far over the credit limit a manager may approve with a commitment; the
/// cap how many commitments a manager may give one customer in the window.
/// Everyone reads it, so a manager knows their own figure; only the GM may
/// change it, which the server enforces.
class ApprovalAuthorityScreen extends StatefulWidget {
  const ApprovalAuthorityScreen({super.key});
  @override
  State<ApprovalAuthorityScreen> createState() => _ApprovalAuthorityScreenState();
}

class _ApprovalAuthorityScreenState extends State<ApprovalAuthorityScreen> {
  Map<String, dynamic>? _v;
  String? _error;
  bool _busy = false;
  final _def = TextEditingController();
  final _capCount = TextEditingController();
  final _capDays = TextEditingController();
  final Map<String, TextEditingController> _own = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [_def, _capCount, _capDays, ..._own.values]) {
      c.dispose();
    }
    super.dispose();
  }

  static String _fig(Object? v) {
    final n = v is num ? v : num.tryParse('${v ?? ''}');
    if (n == null) return '';
    return n == n.roundToDouble() ? '${n.round()}' : '$n';
  }

  Future<void> _load() async {
    try {
      final v = await Api.getExtensionSettings();
      if (!mounted) return;
      final own = <String, Object?>{
        for (final a in ((v['authorities'] as List?) ?? const []).whereType<Map>())
          '${a['manager']}': a['max_amount'],
      };
      setState(() {
        _v = v;
        _error = null;
        _def.text = v['manager_authority_percent'] == null ? '10' : _fig(v['manager_authority_percent']);
        _capCount.text = _fig(v['manager_cap_count']);
        _capDays.text = _fig(v['manager_cap_days']);
        for (final m in ((v['managers'] as List?) ?? const []).whereType<Map>()) {
          final user = '${m['user']}';
          (_own[user] ??= TextEditingController()).text = _fig(own[user]);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = humanError(e));
    }
  }

  Future<void> _save() async {
    double? num(String t) => double.tryParse(t.replaceAll(',', '').trim());
    final def = num(_def.text), count = num(_capCount.text), days = num(_capDays.text);
    final own = <String, double>{};
    var bad = def == null || count == null || days == null || def < 0 || count < 0;
    for (final e in _own.entries) {
      if (e.value.text.trim().isEmpty) continue;
      final n = num(e.value.text);
      if (n == null || n < 0) bad = true; else own[e.key] = n;
    }
    if (bad) return setState(() => _error = 'Enter figures of 0 or more.');
    if (days! < 1) return setState(() => _error = 'The window must be at least one day.');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Api.saveExtensionSettings(
          authorityPercent: def!,
          capCount: count!.floor(),
          capDays: days.floor(),
          authorities: own);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved.')));
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = humanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _v;
    return Scaffold(
      appBar: AppBar(title: const Text('Approval authority')),
      body: v == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Padding(padding: const EdgeInsets.all(20), child: Text(_error!, textAlign: TextAlign.center)))
          : ListView(padding: const EdgeInsets.all(12), children: [
              Builder(builder: (_) {
                final edit = v['can_edit'] == true || v['can_edit'] == 1;
                final managers = ((v['managers'] as List?) ?? const []).whereType<Map>().toList();
                final pct = _fig(v['manager_authority_percent'] ?? 10);
                final mine = v['my_authority'] == null
                    ? ''
                    : v['my_own_authority'] != null
                        ? ' Your authority: ${_rs(v['my_own_authority'])}.'
                        : ' Your authority: $pct% of the order.';
                InputDecoration deco(String label, {String? hint}) => InputDecoration(
                    labelText: label, hintText: hint, isDense: true, border: const OutlineInputBorder());
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(
                      'A manager approves extra credit up to their authority, with a payment commitment of at most '
                      '${_fig(v['max_days'] ?? 10)} days, and at most ${_fig(v['manager_cap_count'])} for one customer '
                      'in ${_fig(v['manager_cap_days'])} days. Anything past that goes to the GM.$mine',
                      style: const TextStyle(fontSize: 12.5, color: Colors.black54)),
                  if (_error != null)
                    Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(_error!, style: TextStyle(color: Colors.red.shade700))),
                  const SizedBox(height: 14),
                  TextField(
                      controller: _def,
                      enabled: edit && !_busy,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: deco('Every manager\'s authority, % of the order (0 = none)')),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                        child: TextField(
                            controller: _capCount,
                            enabled: edit && !_busy,
                            keyboardType: TextInputType.number,
                            decoration: deco('Commitments per customer'))),
                    const SizedBox(width: 8),
                    Expanded(
                        child: TextField(
                            controller: _capDays,
                            enabled: edit && !_busy,
                            keyboardType: TextInputType.number,
                            decoration: deco('in this many days'))),
                  ]),
                  if (managers.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(edit ? 'Own authority, Rs (blank = the default)' : 'Authority',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    for (final m in managers)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(_s(m['name']).isEmpty ? _s(m['user']) : _s(m['name'])),
                              Text(_s(m['team']), style: const TextStyle(fontSize: 12, color: Colors.black54)),
                            ]),
                          ),
                          SizedBox(
                            width: 140,
                            child: edit
                                ? TextField(
                                    controller: _own[_s(m['user'])],
                                    enabled: !_busy,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    decoration: deco('Rs', hint: 'default $pct%'))
                                : Text(m['own'] != null ? _rs(m['own']) : '$pct% of the order',
                                    textAlign: TextAlign.right),
                          ),
                        ]),
                      ),
                  ],
                  if (edit) ...[
                    const SizedBox(height: 8),
                    FilledButton(
                        onPressed: _busy ? null : _save,
                        child: Padding(
                            padding: const EdgeInsets.all(8), child: Text(_busy ? 'Saving…' : 'Save'))),
                  ],
                ]);
              }),
            ]),
    );
  }
}

/// One customer's whole commitment history: the counts, then every commitment.
class CommitmentHistoryScreen extends StatelessWidget {
  final String customer;
  final String name;
  const CommitmentHistoryScreen({super.key, required this.customer, this.name = ''});

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 150, child: Text(k, style: const TextStyle(color: Colors.black54))),
          Expanded(child: Text(v)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(name.isEmpty ? customer : name)),
      body: FutureBuilder<Map<String, dynamic>>(
        future: Api.getCommitmentHistory(customer),
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError) {
            return Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(humanError(snap.error), textAlign: TextAlign.center)));
          }
          final h = snap.data!;
          final rows = ((h['rows'] as List?) ?? const []).cast<Map>();
          return ListView(padding: const EdgeInsets.all(12), children: [
            if (h['gm_lock'] == true)
              Card(
                color: Colors.red.shade50,
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('Orders go to the GM: a missed commitment is not cleared yet.'),
                ),
              ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _row('Commitments given', '${h['commitments_given']} (${h['by_manager']} Manager, ${h['by_gm']} GM)'),
                  _row('Total days given', '${h['total_days']}'),
                  _row('Kept / missed / pending', '${h['kept']} / ${h['missed']} / ${h['running']}'),
                  _row('Outstanding now', _rs(h['outstanding_now'])),
                  if (((h['overdue_now'] as num?) ?? 0) > 1)
                    _row('Overdue now', '${_rs(h['overdue_now'])}, oldest ${h['overdue_days_now']} days late'),
                ]),
              ),
            ),
            for (final r in rows)
              Card(
                elevation: 0,
                child: ListTile(
                  // The order the commitment was given on, as the dashboard's
                  // row links to it: for an order the GM approved and nobody
                  // pushed, that is where Push and Withdraw are.
                  onTap: _s(r['sales_order']).isEmpty
                      ? null
                      : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => ManagerOrderReviewScreen(
                                  orderName: _s(r['sales_order'])))),
                  title: Text('${_s(r['sales_order'])} · ${_rs(r['order_amount'])}'),
                  subtitle: Text([
                    '${_s(r['approver_role']) == 'gm' ? 'GM' : 'Manager'} (${_s(r['approved_by'])}) on ${_date(r['approved_on'])}',
                    '${r['days']} days, pays by ${_date(r['commitment_date'])}',
                    'Owed ${_rs(r['outstanding_at'])}, overdue ${_rs(r['overdue_at'])} (${r['overdue_days_at']} days)',
                    if (_s(r['remarks']).isNotEmpty) '"${_s(r['remarks'])}"',
                  ].join('\n')),
                  isThreeLine: true,
                  trailing: Builder(builder: (_) {
                    final (label, color) = _status(r);
                    return _badge(label, color);
                  }),
                ),
              ),
          ]);
        },
      ),
    );
  }
}
