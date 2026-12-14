import 'dart:async';

import 'package:flutter/material.dart';
import 'package:manna_field_sales/core/lead_duplicate.dart';

import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/services/outbox.dart';
import 'package:manna_field_sales/widgets/route_picker.dart';

class AddLeadScreen extends StatefulWidget {
  /// Pass an existing lead row to edit it; omit it to create a new one.
  final Map<String, dynamic>? lead;
  const AddLeadScreen({super.key, this.lead});
  @override
  State<AddLeadScreen> createState() => _AddLeadScreenState();
}

class _AddLeadScreenState extends State<AddLeadScreen> {
  final _name = TextEditingController();
  final _company = TextEditingController();
  final _mobile = TextEditingController();
  final _email = TextEditingController();
  final _gstin = TextEditingController();
  final _address = TextEditingController();
  String? _terms;
  String? _territory;
  String? _route;
  List<String> _routes = [];
  bool _busy = false;

  bool get _editing => widget.lead != null;

  @override
  void initState() {
    super.initState();
    final l = widget.lead;
    _route = ((l?['custom_sales_route'] ?? '').toString().isEmpty ||
            '${l?['custom_sales_route']}' == 'null')
        ? null
        : '${l!['custom_sales_route']}';
    // A lead needs a route for the same reason a customer does: once it starts
    // ordering, production has nothing else to plan a delivery by.
    loadSalesRoutes(current: _route).then((r) {
      if (mounted) setState(() => _routes = r);
    });
    if (l != null) {
      String s(String k) => (l[k] ?? '').toString();
      _name.text = s('lead_name');
      _company.text = s('company_name');
      _mobile.text = s('mobile_no');
      _email.text = s('email_id');
      _gstin.text = s('custom_gstin');
      _address.text = s('custom_address');
      _terms = s('custom_payment_terms').isEmpty
          ? null
          : s('custom_payment_terms');
      _territory = s('territory').isEmpty ? null : s('territory');
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m), duration: const Duration(seconds: 4)));

  /// Asks before making a lead for a shop that looks like a customer
  /// already (core/lead_duplicate.dart, 14 Dec 2026). True to go on.
  Future<bool> _notAlreadyACustomer() async {
    List<Map<String, dynamic>> customers;
    try {
      customers = (await Api.peekCustomers())?.value ?? await Api.getCustomers();
    } catch (_) {
      return true; // No list to check against: never stop a rep for it.
    }
    final like = customersLike(_name.text, _mobile.text, customers);
    if (like.isEmpty || !mounted) return true;
    final names = like
        .take(3)
        .map((c) => '• ${c['customer_name'] ?? c['name']}')
        .join('\n');
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Already a customer?'),
        content: Text('This looks like a customer you already have:\n\n$names\n\n'
            'Take the order from Customers instead. An order on a new lead '
            'makes a second customer, which SAP does not know, and the order '
            'will not reach SAP.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Different shop - add lead')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Go back')),
        ],
      ),
    );
    return go == true;
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      _snack('Enter a lead name.');
      return;
    }
    setState(() => _busy = true);
    try {
      if (_editing) {
        // Kept on the phone with no signal (11 Nov 2026). The lead's screen
        // shows the edit either way: the same fields updateLead writes.
        final changes = <String, dynamic>{
          'lead_name': _name.text.trim(),
          'company_name': _company.text.trim(),
          'mobile_no': _mobile.text.trim(),
          'email_id': _email.text.trim(),
          'custom_gstin': _gstin.text.trim(),
          'custom_address': _address.text.trim(),
          'custom_payment_terms': (_terms ?? '').trim(),
          'territory': (_territory ?? '').trim(),
          'custom_sales_route': (_route ?? '').trim(),
        };
        final sent = await Api.sendOrQueue(
          kind: 'lead_update',
          label: 'Edit — ${_name.text.trim()}',
          args: {
            'name': widget.lead!['name'] as String,
            'lead_name': _name.text.trim(),
            'company': _company.text,
            'mobile': _mobile.text,
            'email': _email.text,
            'gstin': _gstin.text,
            'address': _address.text,
            'payment_terms': _terms,
            'territory': _territory,
            'sales_route': _route,
          },
        );
        _snack(sent ? 'Lead updated ✓' : kSavedOffline);
        await Future.delayed(const Duration(milliseconds: 500));
        if (mounted) Navigator.pop(context, changes);
      } else {
        if (!await _notAlreadyACustomer()) return;
        final n = await Api.createLead(
            leadName: _name.text.trim(),
            company: _company.text,
            mobile: _mobile.text,
            email: _email.text,
            gstin: _gstin.text,
            address: _address.text,
            paymentTerms: _terms,
            territory: _territory,
            salesRoute: _route);
        _snack('Lead created ✓  $n');
        await Future.delayed(const Duration(milliseconds: 500));
        if (mounted) Navigator.pop(context, true);
      }
    } catch (e) {
      _snack(humanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_editing ? 'Edit Lead' : 'Add Lead')),
      // No Territory fetch. The territory dropdown went when routes moved to
      // their own doctype; the query behind it stayed, pulling the whole
      // Territory tree every time this screen opened for a list nothing drew.
      // `_territory` is still carried through on save so editing a lead does
      // not wipe whatever it already had.
      body: Builder(
        builder: (context) {
          final terms = ['Cash', 'Net 15', 'Net 30'];
          if (_terms != null && !terms.contains(_terms)) {
            terms.insert(0, _terms!);
          }
          return ListView(padding: const EdgeInsets.all(16), children: [
            TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                    labelText: 'Name *',
                    border: OutlineInputBorder())),
            const SizedBox(height: 14),
            TextField(
                controller: _company,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                    labelText: 'Company',
                    border: OutlineInputBorder())),
            const SizedBox(height: 14),
            TextField(
                controller: _mobile,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                    labelText: 'Mobile',
                    border: OutlineInputBorder())),
            const SizedBox(height: 14),
            TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                    labelText: 'Email',
                    border: OutlineInputBorder())),
            const SizedBox(height: 14),
            TextField(
                controller: _gstin,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                    labelText: 'GST number',
                    border: OutlineInputBorder())),
            const SizedBox(height: 14),
            TextField(
                controller: _address,
                minLines: 2,
                maxLines: 3,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                    labelText: 'Address',
                    border: OutlineInputBorder())),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              value: _terms,
              isExpanded: true,
              decoration: const InputDecoration(
                  labelText: 'Terms of payment',
                  border: OutlineInputBorder()),
              items: terms
                  .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                  .toList(),
              onChanged: (v) => setState(() => _terms = v),
            ),
            const SizedBox(height: 14),
            SalesRouteField(
              value: _route,
              routes: _routes,
              enabled: !_busy,
              emptyHint:
                  'Production plans deliveries from this once the lead orders',
              onChanged: (v) => setState(() => _route = v),
            ),
            const SizedBox(height: 12),
            if (!_editing)
              Text(
                  'Lead is assigned to you (${Session.I.salesPersonLabel ?? 'you'}). Take an order next — your manager approves it before you can send the proforma.',
                  style: const TextStyle(fontSize: 13, color: Colors.black54)),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: _busy
                    ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                    : Text(_editing ? 'Save Changes' : 'Save Lead'),
              ),
            ),
          ]);
        },
      ),
    );
  }
}

