import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart' show XFile;

import 'package:manna_field_sales/core/errors.dart';
import 'package:manna_field_sales/core/order_rules.dart';
import 'package:manna_field_sales/core/party_location.dart';
import 'package:manna_field_sales/core/proximity.dart' show RegisteredPlace;
import 'package:manna_field_sales/core/session.dart';
import 'package:manna_field_sales/screens/leads/add_lead_screen.dart';
import 'package:manna_field_sales/screens/leads/lead_order_detail_screen.dart';
import 'package:manna_field_sales/models/order_ref.dart';
import 'package:manna_field_sales/screens/orders/order_screen.dart';
import 'package:manna_field_sales/services/api.dart';
import 'package:manna_field_sales/widgets/photo_source_sheet.dart';
import 'package:manna_field_sales/widgets/sites_section.dart';
import 'package:manna_field_sales/services/location_service.dart';
import 'package:manna_field_sales/services/map_service.dart' show navigateTo;
import 'package:manna_field_sales/widgets/route_required_gate.dart';
import 'package:manna_field_sales/widgets/proximity_gate.dart';
import 'package:manna_field_sales/widgets/visit_punch_card.dart';

class LeadDetailScreen extends StatefulWidget {
  final Map<String, dynamic> lead;
  const LeadDetailScreen({super.key, required this.lead});
  @override
  State<LeadDetailScreen> createState() => _LeadDetailScreenState();
}

class _LeadDetailScreenState extends State<LeadDetailScreen> {
  late Future<List<Map<String, dynamic>>> _ordersFut;
  late Map<String, dynamic> _l;
  bool _busy = false;
  @override
  void initState() {
    super.initState();
    _l = Map<String, dynamic>.from(widget.lead);
    _ordersFut = Api.getLeadOrders(lead: widget.lead['name'] as String);
  }

  void _reload() => setState(() {
        _ordersFut = Api.getLeadOrders(lead: widget.lead['name'] as String);
      });

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m), duration: const Duration(seconds: 4)));

  static double _num(dynamic v) =>
      (v is num) ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  String get _locStatus =>
      (_l['custom_location_status'] ?? 'Not Captured').toString();
  bool get _submitted => _locStatus == 'Pending Verification';
  bool get _verified => _locStatus == 'Verified';

  /// A visit can only start once the location is on record. Awaiting the
  /// manager's verification is enough -- the rep is not blocked by that queue.
  /// 'Rejected' does not count: that location has to be captured again.
  bool get _locationCaptured => _submitted || _verified;

  /// Lets a UAE rep set or change who this lead belongs to. Any pool member
  /// may pick any pool member, including themselves, which is exactly what
  /// lets a freshly imported, unowned lead be claimed by whoever gets to it
  /// first.
  Future<void> _assignRep() async {
    final current = '${_l['custom_sales_person'] ?? ''}';
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Assign to'),
        children: [
          for (final name in Session.I.unitPeers)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, name),
              child: Row(children: [
                Icon(
                    name == current
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: const Color(0xFF1A56A8)),
                const SizedBox(width: 10),
                Text(name),
              ]),
            ),
        ],
      ),
    );
    if (chosen == null || chosen == current || !mounted) return;

    setState(() => _busy = true);
    try {
      await Api.assignLeadOwner(_l['name'] as String, chosen);
      if (!mounted) return;
      setState(() => _l['custom_sales_person'] = chosen);
      _snack('Assigned to $chosen.');
    } catch (e) {
      if (mounted) _snack(humanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// One-time location capture for the lead. This never logs a visit —
  /// punching in on the visit card is the only thing that creates a visit.
  ///
  /// A rep photographs the place and their capture waits for the manager to
  /// confirm the coordinates belong to it. A manager's own capture skips both
  /// -- they are the person who would be checking it.
  ///
  /// [recapture] is the rep correcting a pin that is in the wrong place, which
  /// is otherwise a dead end: a wrong pin puts the lead outside the punch-in
  /// radius for good. Confirmed first — taken from the road, it would move the
  /// place to the road.
  Future<void> _capture({bool recapture = false}) async {
    final rep = Session.I.salesPerson;
    if (rep == null) return _snack('No rep linked to this login.');
    if (recapture && !await _confirmRecapture()) return;
    if (!mounted) return;
    setState(() => _busy = true);
    _snack('Getting GPS...');
    try {
      final pos = await getCurrentLocation(requireAccurate: true);
      if (!mounted) return;
      // The lead being captured sits at zero metres from itself, so it is
      // excluded — otherwise the first capture would always block.
      final clear = await ensureNothingNearby(
        context,
        lat: pos.latitude,
        lng: pos.longitude,
        subject: 'put this lead on the map',
        exclude: {_l['name'] as String},
      );
      if (!clear || !mounted) return;

      // Asked for after the duplicate check, not before. Photographing a
      // shopfront and only then being told the shop is already on record
      // wastes the one part of this that costs the rep time.
      XFile? img;
      if (Api.locationPhotoRequired) {
        img = await pickPhoto(context, title: 'Location / banner photo');
        if (img == null) return _snack('A location/banner photo is required.');
      }

      await Api.captureLeadLocation(
        lead: _l['name'] as String,
        salesPerson: rep,
        lat: pos.latitude,
        lng: pos.longitude,
        recapture: recapture,
        existingLat: _num(_l['custom_verified_latitude']),
        existingLng: _num(_l['custom_verified_longitude']),
      );
      if (img != null) {
        await Api.uploadPhoto(
          doctype: 'Lead',
          docname: _l['name'] as String,
          fieldname: 'custom_banner_photo',
          filePath: img.path,
          filename: 'lead_banner.jpg',
        );
      }
      final selfVerified = !Api.locationPhotoRequired;
      setState(() {
        _l['custom_location_status'] =
            selfVerified ? 'Verified' : 'Pending Verification';
        _l['custom_latitude'] = pos.latitude;
        _l['custom_longitude'] = pos.longitude;
        if (selfVerified) {
          _l['custom_verified_latitude'] = pos.latitude;
          _l['custom_verified_longitude'] = pos.longitude;
        } else if (recapture) {
          // Mirrors what the write just cleared on the server, so the punch
          // card measures against the new pin without a reload.
          _l['custom_verified_latitude'] = null;
          _l['custom_verified_longitude'] = null;
        }
      });
      _snack(selfVerified
          ? 'Location captured ✓'
          : recapture
              ? 'Location corrected — you can punch in now.'
              : 'Captured — sent for manager verification.');
    } catch (e) {
      _snack(humanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Confirms a re-capture, naming the one thing that makes it wrong: the rep
  /// must be at the place. Everything else is recoverable — the manager still
  /// verifies it — but a pin taken from the road replaces a good location with
  /// a worse one, and nothing downstream can tell.
  Future<bool> _confirmRecapture() async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Correct this location?'),
          content: const Text('Save where you are now as the location? Your manager will verify it.',
            style: TextStyle(fontSize: 13.5, height: 1.4),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('I am at the place')),
          ],
        ),
      ) ??
      false;

  Future<void> _edit() async {
    final updated = await Navigator.push<Map<String, dynamic>>(context,
        MaterialPageRoute(builder: (_) => AddLeadScreen(lead: _l)));
    if (updated != null && mounted) setState(() => _l.addAll(updated));
  }

  /// What this lead still owes before an order against it can be approved.
  ///
  /// Tapping it opens the edit form, because the point is to fix it now rather
  /// than to be told about it.
  Widget _missingCard(List<String> missing) => Card(
        color: const Color(0xFFFFF1F0),
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _busy ? null : _edit,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Row(children: [
                Icon(Icons.report_problem_outlined,
                    size: 18, color: Color(0xFFB3261E)),
                SizedBox(width: 8),
                Expanded(
                  child: Text('Details missing',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                Icon(Icons.edit, size: 16, color: Color(0xFFB3261E)),
              ]),
              const SizedBox(height: 6),
              Text(
                'Missing: ${missing.join(', ')}.',
                style: const TextStyle(fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 4),
              const Text('Tap to fill them in.',
                  style: TextStyle(fontSize: 12, color: Colors.black54)),
            ]),
          ),
        ),
      );

  static String _text(Object? v) {
    final s = '${v ?? ''}'.trim();
    return s == 'null' ? '' : s;
  }

  /// The lead's particulars as the customer page shows a customer's (14 Nov
  /// 2026, the user: the same style on leads): route, company, phone with a
  /// call button, and the location with a way to navigate there in Google
  /// Maps once it has been captured.
  Widget _detailsCard(Map<String, dynamic> l) {
    final route = _text(l['custom_sales_route']);
    final phone = _text(l['mobile_no']);
    final pos = partyLatLng(l);

    Widget row(IconData ic, String label, String value, {Widget? action}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Icon(ic, size: 18, color: Colors.black45),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: const TextStyle(
                            fontSize: 11, color: Colors.black45)),
                    Text(value,
                        style: TextStyle(
                            fontSize: 14,
                            // Shown even when unset, in orange: a lead that
                            // converts with no route leaves production
                            // unable to plan its first delivery.
                            color: label == 'Route' && route.isEmpty
                                ? Colors.orange.shade800
                                : null)),
                  ]),
            ),
            ?action,
          ]),
        );

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(children: [
          row(Icons.alt_route, 'Route', route.isEmpty ? 'Not set' : route),
          if (_text(l['company_name']).isNotEmpty)
            row(Icons.storefront_outlined, 'Company', _text(l['company_name'])),
          row(Icons.phone, 'Phone', phone.isEmpty ? '—' : phone,
              action: phone.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Call',
                      icon: const Icon(Icons.call, color: Colors.green),
                      onPressed: () =>
                          launchUrl(Uri.parse('tel:$phone')))),
          row(
              Icons.location_on_outlined,
              'Location',
              pos == null
                  ? 'Not captured'
                  : '${pos.lat.toStringAsFixed(5)}, ${pos.lng.toStringAsFixed(5)}',
              action: pos == null
                  ? null
                  : IconButton(
                      tooltip: 'Open in Google Maps',
                      icon: const Icon(Icons.directions, color: Colors.blue),
                      onPressed: () => navigateTo(pos.lat, pos.lng))),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = _l;
    return Scaffold(
      appBar: AppBar(title: Text(l['lead_name'] ?? l['name']), actions: [
        IconButton(
            icon: const Icon(Icons.edit),
            tooltip: 'Edit lead',
            onPressed: _busy ? null : _edit),
      ]),
      // The whole page scrolls. It used to be a fixed header above a scrolling
      // order list, which was fine when the header was a name and a phone
      // number — but it has since gained the route, the missing-details card,
      // the location card, the visit timer, the order button and the sites
      // list, and everything past the fold became unreachable.
      body: SingleChildScrollView(
        child: Column(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l['lead_name'] ?? l['name'],
                style:
                const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            if (_text(l['company_name']).isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(_text(l['company_name']),
                  style: const TextStyle(fontSize: 15, color: Colors.black54)),
            ],
            const SizedBox(height: 12),
            _detailsCard(l),
            // UAE only (see core/visibility.dart) — everywhere else a lead
            // has always belonged to one rep and reassignment is not
            // offered.
            if (Session.I.sharesUnit) ...[
              const SizedBox(height: 6),
              InkWell(
                onTap: _busy ? null : _assignRep,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                      '${l['custom_sales_person'] ?? ''}'.isEmpty
                          ? Icons.person_off_outlined
                          : Icons.person_outline,
                      size: 15,
                      color: '${l['custom_sales_person'] ?? ''}'.isEmpty
                          ? Colors.orange.shade700
                          : Colors.black54),
                  const SizedBox(width: 4),
                  Text(
                      '${l['custom_sales_person'] ?? ''}'.isEmpty
                          ? 'Unassigned — tap to assign'
                          : 'Assigned to ${l['custom_sales_person']} · tap to change',
                      style: TextStyle(
                          fontSize: 12.5,
                          color: '${l['custom_sales_person'] ?? ''}'.isEmpty
                              ? Colors.orange.shade700
                              : Colors.black54)),
                ]),
              ),
            ]
            // A manager's list holds the team's leads; the lead says whose
            // it is here too (11 Dec 2026). Read-only: reassigning is UAE's.
            else if (Session.I.seesOthers &&
                '${l['custom_sales_person'] ?? ''}'.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.person_outline,
                    size: 15, color: Colors.black54),
                const SizedBox(width: 4),
                Text(
                    l['custom_sales_person'] == Session.I.salesPerson
                        ? 'My lead'
                        : '${l['custom_sales_person']}’s lead',
                    style: const TextStyle(
                        fontSize: 12.5, color: Colors.black54)),
              ]),
            ],
            if ('${l['email_id'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('✉ ${l['email_id']}',
                    style: const TextStyle(fontSize: 13, color: Colors.black87)),
              ),
            if ('${l['custom_address'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('${l['custom_address']}',
                    style: const TextStyle(fontSize: 13, color: Colors.black87)),
              ),
            if ('${l['custom_gstin'] ?? ''}'.isNotEmpty ||
                '${l['custom_payment_terms'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text([
                  if ('${l['custom_gstin'] ?? ''}'.isNotEmpty)
                    'GST ${l['custom_gstin']}',
                  if ('${l['custom_payment_terms'] ?? ''}'.isNotEmpty)
                    'Terms: ${l['custom_payment_terms']}',
                ].join('  ·  '),
                    style: const TextStyle(fontSize: 13, color: Colors.black54)),
              ),
            // What the manager will refuse to approve on, said here instead of
            // at the far end of the process. A rep standing in the shop can ask
            // for the GST number; a rep back in the van two days later cannot.
            if (missingLeadDetails(l).isNotEmpty) ...[
              const SizedBox(height: 12),
              _missingCard(missingLeadDetails(l)),
            ],
            const SizedBox(height: 16),
            Card(
              color: const Color(0xFFFFF3E0),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        const Icon(Icons.location_on,
                            color: Color(0xFFF46A21)),
                        const SizedBox(width: 8),
                        Expanded(
                            child: Text('Location: $_locStatus',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600))),
                      ]),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: (_busy || _submitted || _verified)
                              ? null
                              : _capture,
                          icon: Icon(_verified
                              ? Icons.verified
                              : _submitted
                                  ? Icons.hourglass_top
                                  : Icons.my_location),
                          label: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(_verified
                                ? 'Location captured'
                                : _submitted
                                    ? 'Captured'
                                    : (_locStatus == 'Rejected'
                                        ? 'Re-capture Location'
                                        : 'Capture Location')),
                          ),
                        ),
                      ),
                      // The way back from a pin in the wrong place. Without
                      // it the button above stays disabled for good and the
                      // lead can never be punched in at.
                      if (_submitted || _verified)
                        TextButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _capture(recapture: true),
                          icon: const Icon(Icons.edit_location_alt_outlined,
                              size: 18),
                          label: const Text('Location wrong? Re-capture'),
                        ),
                    ]),
              ),
            ),
            const SizedBox(height: 12),
            VisitPunchCard(
                lead: l['name'] as String,
                locationCaptured: _locationCaptured,
                onLocationWrong: () => _capture(recapture: true),
                partyLabel: '${l['lead_name'] ?? l['company_name'] ?? l['name']}',
                fallbackPlaces: [
                  if (partyLatLng(l) case final p?)
                    RegisteredPlace(
                        '${l['lead_name'] ?? l['name']}', p.lat, p.lng),
                ]),
            const SizedBox(height: 12),
            SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  // The same order screen a customer gets. A lead sells the
                  // same products in the same units against the same minimum
                  // stock, so it takes the same order — the difference shows up
                  // once, at approval.
                  onPressed: () async {
                    // A lead may be missing everything else and still be
                    // ordered from — the manager catches the rest at approval.
                    // The route is the exception: it cannot be added after the
                    // order exists and has already reached the floor.
                    final party = OrderParty.lead(l);
                    if (!await ensureRouteSet(context, party)) return;
                    if (!context.mounted) return;
                    await Navigator.push(context,
                        MaterialPageRoute(
                            builder: (_) => OrderScreen(party: party)));
                    _reload();
                  },
                  icon: const Icon(Icons.add_shopping_cart),
                  label: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('Take Order from Lead')),
                )),
            const SizedBox(height: 12),
            // A lead can have several premises before it is ever converted —
            // a shop and a godown are two drops on two runs. Captured here so
            // the routes are already right on the day it becomes a customer,
            // rather than being redone from scratch afterwards.
            SitesSection(lead: l['name'] as String),
            const SizedBox(height: 12),
            const Text('Lead Orders',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ]),
        ),
        FutureBuilder<List<Map<String, dynamic>>>(
            future: _ordersFut,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()));
              }
              if (snap.hasError) {
                return Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text(humanError(snap.error))));
              }
              final rows = snap.data!;
              if (rows.isEmpty) {
                return const Padding(
                    padding: EdgeInsets.all(24),
                    child:
                        Center(child: Text('No orders for this lead yet.')));
              }
              // Shrink-wrapped and non-scrolling: the page scrolls as one, and
              // a list with its own scroll inside a scrolling page traps the
              // gesture — which is what made everything above it unreachable.
              return ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: rows.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (ctx, i) {
                  final r = rows[i];
                  return ListTile(
                    leading: const Icon(Icons.receipt_long),
                    title: Text('Lead order  ·  Rs ${(r['total_amount'] ?? 0)}'),
                    subtitle:
                    Text('${r['order_date'] ?? ''}  ·  ${r['status'] ?? ''}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                        ctx,
                        MaterialPageRoute(
                            builder: (_) => LeadOrderDetailScreen(
                                orderName: r['name'] as String,
                                lead: widget.lead)))
                        .then((_) => _reload()),
                  );
                },
              );
            },
          ),
      ]),
      ),
    );
  }
}

