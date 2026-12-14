// The Statement card on a customer's screen: what is owed and overdue, from
// SAP's invoices, and the button to the Statement page where each invoice is
// a PDF to share or download (the user, 14 Dec 2026). Figures are SAP's, from
// the `SAP Invoice` mirror - see core/sap_invoices.dart.

import 'package:flutter/material.dart';

import 'package:manna_field_sales/core/credit.dart' show inr;
import 'package:manna_field_sales/core/sap_invoices.dart';
import 'package:manna_field_sales/core/utils.dart' show today;
import 'package:manna_field_sales/screens/customers/statement_screen.dart';
import 'package:manna_field_sales/services/api.dart';

const _red = Color(0xFFC62828);

class CustomerInvoicesSection extends StatefulWidget {
  final Map<String, dynamic> customer;
  const CustomerInvoicesSection({super.key, required this.customer});
  @override
  State<CustomerInvoicesSection> createState() =>
      _CustomerInvoicesSectionState();
}

class _CustomerInvoicesSectionState extends State<CustomerInvoicesSection> {
  late final Future<List<Map<String, dynamic>>> _f =
      Api.getSapInvoicesForStatement('${widget.customer['name']}');

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _f,
      builder: (_, snap) {
        // Quiet while loading and when it cannot be read: nothing may say the
        // network is gone, and the credit figures above still stand.
        if (!snap.hasData) return const SizedBox.shrink();
        final rows = snap.data!;
        final now = today();
        final overdue = overdueInvoices(rows, now);
        final open = rows.where(invoiceOpen).length;
        return Card(
          child: ListTile(
            leading: const Icon(Icons.receipt_long, color: Color(0xFFF46A21)),
            title: const Text('Statement',
                style: TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text(
                rows.isEmpty
                    ? 'No invoice from SAP for this customer.'
                    : overdue.isNotEmpty
                        ? 'Overdue ${inr(overdueOf(rows, now))} in '
                            '${overdue.length} invoice${overdue.length == 1 ? '' : 's'}'
                        : '${inr(toCollect(rows))} open in $open '
                            'invoice${open == 1 ? '' : 's'} · nothing overdue',
                style: TextStyle(color: overdue.isNotEmpty ? _red : null)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => StatementScreen(
                    customer: widget.customer, invoices: rows))),
          ),
        );
      },
    );
  }
}
