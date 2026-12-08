import 'dart:async';

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/attendance_rules.dart';
import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/services/api.dart';

class RegularizationApprovalsScreen extends StatefulWidget {
  final bool forHR;
  const RegularizationApprovalsScreen({super.key, required this.forHR});
  @override
  State<RegularizationApprovalsScreen> createState() =>
      _RegularizationApprovalsScreenState();
}

class _RegularizationApprovalsScreenState
    extends State<RegularizationApprovalsScreen> {
  late Future<List<Map<String, dynamic>>> _future;
  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  /// The day's real punches, keyed `rep|date`; null when they could not be
  /// read, so nothing claims a rep punched nothing when nobody checked.
  Map<String, Map<String, dynamic>>? _logs;

  /// The dashboard's Decided tab (3 Dec 2026): what was already approved or
  /// rejected, with Revoke, since a wrong decision moves a rep's pay.
  bool _decided = false;

  Future<List<Map<String, dynamic>>> _load() async {
    final list = await (_decided
        ? Api.getDecidedRegularizations(forHR: widget.forHR)
        : widget.forHR
            ? Api.getPendingRegularizationsForHR()
            : Api.getPendingRegularizationsForManager());
    try {
      _logs = await Api.attendanceLogsFor(list);
    } catch (_) {
      _logs = null;
    }
    return list;
  }

  String _actual(Map<String, dynamic> r) {
    final logs = _logs;
    if (logs == null) return 'Actual:  could not be read';
    final a = actualPunchOf(logs['${r['sales_person']}|${r['attendance_date']}']);
    final times = 'In ${_fmt(a.punchIn)}   ·   Out ${_fmt(a.punchOut)}';
    return switch (a.kind) {
      ActualPunchKind.none => 'Actual:  nothing punched',
      ActualPunchKind.complete => 'Actual:  $times',
      _ => 'Actual:  $times  (${a.label.toLowerCase()})',
    };
  }

  void _reload() => setState(() {
    _future = _load();
  });

  String _fmt(dynamic dt) {
    if (dt == null) return '—';
    final d = DateTime.tryParse('$dt'.replaceFirst(' ', 'T'));
    if (d == null) return '$dt';
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _act(Map<String, dynamic> reg, bool approve) async {
    try {
      await Api.approveRegularization(reg, approve);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                '${approve ? 'Approved' : 'Rejected'} ${reg['employee_name'] ?? ''}'.trim())));
      }
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(humanError(e))));
      }
    }
  }

  Future<void> _revoke(Map<String, dynamic> reg) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revoke this decision?'),
        content: Text(
            'It goes back to pending, to be decided again.'
            '${'${reg['completion_status'] ?? ''}' == 'Completed' ? ' The attendance log was already changed; revoking does not change it back.' : ''}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Revoke')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.revokeRegularization('${reg['name']}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Decision revoked. Back to pending.')));
      }
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(humanError(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: const Text('Attendance Regularizations'),
          actions: [
            IconButton(icon: const Icon(Icons.refresh), onPressed: _reload)
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(48),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                ChoiceChip(
                    label: const Text('Pending'),
                    selected: !_decided,
                    onSelected: (_) => setState(() {
                          _decided = false;
                          _future = _load();
                        })),
                const SizedBox(width: 8),
                ChoiceChip(
                    label: const Text('Decided'),
                    selected: _decided,
                    onSelected: (_) => setState(() {
                          _decided = true;
                          _future = _load();
                        })),
              ]),
            ),
          )),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(child: Text(humanError(snap.error)));
          }
          final items = snap.data ?? [];
          if (items.isEmpty) {
            return Center(
                child: Text(_decided
                    ? 'Nothing decided yet.'
                    : 'No pending regularizations 🎉'));
          }
          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: items.length,
            itemBuilder: (_, i) {
              final r = items[i];
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${r['sales_person']} · ${r['attendance_date']}',
                            style:
                            const TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 6),
                        Text(_actual(r),
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600)),
                        Text(
                            'Requested:  In ${_fmt(r['requested_punch_in'])}   ·   Out ${_fmt(r['requested_punch_out'])}',
                            style: const TextStyle(fontSize: 13)),
                        if ('${r['reason'] ?? ''}'.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text('Reason: ${r['reason']}',
                                style: const TextStyle(
                                    fontSize: 12, color: Colors.black54)),
                          ),
                        const SizedBox(height: 10),
                        if (_decided)
                          Row(children: [
                            Expanded(
                              child: Text(
                                  [
                                    '${r['status']}',
                                    if ('${r['decided_by'] ?? ''}'.isNotEmpty &&
                                        '${r['decided_by']}' != 'null')
                                      'by ${r['decided_by']}',
                                  ].join(' '),
                                  style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: '${r['status']}' == 'Approved'
                                          ? Colors.green.shade700
                                          : Colors.red.shade700)),
                            ),
                            TextButton.icon(
                                onPressed: () => _revoke(r),
                                icon: const Icon(Icons.undo, size: 18),
                                label: const Text('Revoke')),
                          ])
                        else
                        Row(children: [
                          Expanded(
                              child: FilledButton.icon(
                                  onPressed: () => _act(r, true),
                                  icon: const Icon(Icons.check),
                                  label: const Text('Approve'))),
                          const SizedBox(width: 8),
                          Expanded(
                              child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.red),
                                  onPressed: () => _act(r, false),
                                  icon: const Icon(Icons.close),
                                  label: const Text('Reject'))),
                        ]),
                      ]),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

