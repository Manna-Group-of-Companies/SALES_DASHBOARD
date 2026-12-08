// Team Targets on the phone: the per-rep Orders, Paid and Status, and one
// rep's customers when the rep is opened (3 Dec 2026). The same joins as the
// dashboard's client/src/features/targets/repCustomers.ts; display only.

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/credit.dart';
import 'package:manna_field_sales/core/rep_customers.dart';
import 'package:manna_field_sales/core/sales_target.dart';
import 'package:manna_field_sales/core/visibility.dart' show kFieldCustomerOwner;

Map<String, dynamic> customer(String id, String name,
        {double owes = 0,
        double overdue = 0,
        double overdueDays = 0,
        String rep = 'Asha',
        String terms = ''}) =>
    {
      'name': id,
      'customer_name': name,
      kFieldCustomerOwner: rep,
      kFieldOutstandingTotal: owes,
      kFieldOverduePastTerms: overdue,
      kFieldOverdueDays: overdueDays,
      kFieldPaymentTerms: terms,
    };

RepMonthOrder order(String id, String customer, String name,
        {double net = 1000, String on = '2026-12-02', String invoice = ''}) =>
    RepMonthOrder(
        id: id,
        customer: customer,
        customerName: name,
        placedOn: on,
        netTotal: net,
        sapInvoice: invoice);

InvoicedLine line(String order, String customerName, String invoice,
        {double amount = 500}) =>
    InvoicedLine(
        order: order,
        customerName: customerName,
        itemName: 'Tread rubber',
        invoice: invoice,
        invoiceDate: '2026-12-03',
        amount: amount,
        kg: 10);

TargetRow targetRow({double outstanding = 0, double overdue = 0}) => TargetRow(
    salesPerson: 'Asha',
    targetAmount: 0,
    unit: 'Currency',
    invoicedAmount: 0,
    invoicedKg: 0,
    outstanding: outstanding,
    overdue: overdue);

void main() {
  group('The month\'s orders by rep', () {
    test('each rep\'s orders are counted and added up before GST', () {
      final t = monthTotalsByRep([
        {'custom_sales_person': 'Asha', 'net_total': 1000},
        {'custom_sales_person': 'Asha', 'net_total': '250.5'},
        {'custom_sales_person': 'Binu', 'net_total': 400},
      ]);
      expect(t['Asha']!.orders, 2);
      expect(t['Asha']!.ordered, closeTo(1250.5, 1e-9));
      expect(t['Binu']!.orders, 1);
    });

    test('an order with no rep on it is nobody\'s and is not counted', () {
      final t = monthTotalsByRep([
        {'custom_sales_person': null, 'net_total': 1000},
        {'custom_sales_person': 'null', 'net_total': 1000},
        {'custom_sales_person': '', 'net_total': 1000},
      ]);
      expect(t, isEmpty);
    });
  });

  group('Paid by rep', () {
    test('paid is not known until SAP has any invoices, so it is not zero', () {
      expect(paidByRep([customer('C1', 'Drona')], const []), isNull);
    });

    test('paid adds up every SAP invoice of the customers assigned to the rep',
        () {
      final paid = paidByRep([
        customer('C1', 'Drona'),
        customer('C2', 'Kerala Tyres'),
        customer('C3', 'Binu\'s shop', rep: 'Binu'),
      ], const [
        SapInvoice(customer: 'C1', invoiceNo: '1', postingDate: '2026-11-01', total: 100, paid: 60, balance: 40),
        SapInvoice(customer: 'C2', invoiceNo: '2', postingDate: '2026-12-01', total: 50, paid: 50, balance: 0),
        SapInvoice(customer: 'C3', invoiceNo: '3', postingDate: '2026-12-01', total: 70, paid: 70, balance: 0),
        // Nobody's customer here: not counted against any rep.
        SapInvoice(customer: 'C9', invoiceNo: '9', postingDate: '2026-12-01', total: 10, paid: 10, balance: 0),
      ])!;
      expect(paid['Asha'], 110);
      expect(paid['Binu'], 70);
      expect(paid.length, 2);
    });
  });

  group('A rep\'s payment status', () {
    test('overdue over a rupee is Overdue, whatever else is owed', () {
      expect(repPayStatus(targetRow(outstanding: 900, overdue: 1.5)),
          RepPayStatus.overdue);
    });
    test('owed but within terms is Not due', () {
      expect(repPayStatus(targetRow(outstanding: 900, overdue: 1)),
          RepPayStatus.notDue);
    });
    test('a rupee left is rounding, so the rep reads Fully paid', () {
      expect(repPayStatus(targetRow(outstanding: 1, overdue: 0)),
          RepPayStatus.fullyPaid);
    });
  });

  group('One rep\'s customers', () {
    test('an order lands under its own customer id, not a namesake', () {
      final rows = buildRepCustomers([
        customer('C1', 'Drona Tyres'),
        customer('C2', 'Drona Tyres'),
      ], [
        order('SO-1', 'C2', 'Drona Tyres', net: 800),
      ], const []);
      final c2 = rows.firstWhere((r) => r.id == 'C2');
      final c1 = rows.firstWhere((r) => r.id == 'C1');
      expect(c2.orders.single.id, 'SO-1');
      expect(c2.ordered, 800);
      expect(c1.orders, isEmpty);
    });

    test('a customer not assigned to the rep still shows, owing not known',
        () {
      final rows = buildRepCustomers(const [], [
        order('SO-1', 'C7', 'Elsewhere Tyres'),
      ], const []);
      final r = rows.single;
      expect(r.assigned, isFalse);
      expect(r.outstanding, isNull);
      expect(statusOf(r), CustomerPayStatus.unknown);
      expect(statusLabelOf(r), 'Not assigned');
    });

    test('invoiced lines join the order they came from, one row per invoice',
        () {
      final rows = buildRepCustomers([
        customer('C1', 'Drona Tyres'),
        customer('C2', 'Drona Tyres'),
      ], [
        order('SO-1', 'C2', 'Drona Tyres'),
      ], [
        line('SO-1', 'Drona Tyres', 'INV-9', amount: 300),
        line('SO-1', 'Drona Tyres', 'INV-9', amount: 200),
      ]);
      final c2 = rows.firstWhere((r) => r.id == 'C2');
      expect(c2.invoices.single.invoice, 'INV-9');
      expect(c2.invoices.single.amount, 500);
      expect(c2.invoices.single.orders, ['SO-1']);
      expect(c2.invoiced, 500);
      expect(rows.firstWhere((r) => r.id == 'C1').invoiced, 0);
    });

    test('a line from an order of another month finds its customer by name',
        () {
      final rows = buildRepCustomers([
        customer('C1', 'Kerala Tyres'),
      ], const [], [
        line('SO-OLD', '  kerala tyres ', 'INV-1', amount: 700),
      ]);
      expect(rows.single.id, 'C1');
      expect(rows.single.invoiced, 700);
    });

    test('what is owed comes from the stored total, as the customer page shows',
        () {
      final r = buildRepCustomers([
        customer('C1', 'Drona', owes: 5000, overdue: 1200, overdueDays: 12.6),
      ], const [], const []).single;
      expect(r.outstanding, 5000);
      expect(statusOf(r), CustomerPayStatus.overdue);
      expect(statusLabelOf(r), 'Overdue 13d');
    });

    test('a rupee owed is rounding: the customer reads Fully paid', () {
      final r = buildRepCustomers([customer('C1', 'Drona', owes: 1)],
          const [], const []).single;
      expect(statusOf(r), CustomerPayStatus.clear);
    });

    test('most active first: invoiced, then ordered, then what they owe', () {
      final rows = buildRepCustomers([
        customer('A', 'Owes most', owes: 9000),
        customer('B', 'Ordered'),
        customer('C', 'Invoiced'),
        customer('D', 'Quiet'),
      ], [
        order('SO-1', 'B', 'Ordered', net: 100),
        order('SO-2', 'C', 'Invoiced', net: 100),
      ], [
        line('SO-2', 'Invoiced', 'INV-1', amount: 50),
      ]);
      expect(rows.map((r) => r.id), ['C', 'B', 'A', 'D']);
    });

    test('an order already on an invoice line is not also pending', () {
      final r = buildRepCustomers([
        customer('C1', 'Drona'),
      ], [
        order('SO-1', 'C1', 'Drona', net: 400),
        order('SO-2', 'C1', 'Drona', net: 600),
        order('SO-3', 'C1', 'Drona', net: 50, invoice: 'INV-7'),
      ], [
        line('SO-1', 'Drona', 'INV-5'),
      ]).single;
      expect(r.pendingOrders.map((o) => o.id), ['SO-2']);
      // Not invoiced counts by SAP's invoice number on the order itself.
      expect(r.notInvoiced, 1000);
      expect(r.lastOrder, '2026-12-02');
    });
  });

  group('An SAP invoice', () {
    const due = SapInvoice(
        customer: 'C1',
        invoiceNo: '77',
        postingDate: '2026-11-01',
        dueDate: '2026-11-20',
        total: 1000,
        paid: 400,
        balance: 600);

    test('is late only past its due date, by whole days', () {
      expect(due.daysLate('2026-11-20'), 0);
      expect(due.daysLate('2026-12-03'), 13);
    });

    test('settled to a rupee is paid, and never late', () {
      const settled = SapInvoice(
          customer: 'C1',
          invoiceNo: '78',
          postingDate: '2026-11-01',
          dueDate: '2026-11-02',
          total: 1000,
          paid: 999.5,
          balance: 0.5);
      expect(settled.isPaid, isTrue);
      expect(settled.daysLate('2026-12-03'), 0);
    });

    test('a sync that leaves out the balance still gives one', () {
      final i = SapInvoice.fromJson(
          {'customer': 'C1', 'invoice_no': '9', 'total': 1000, 'paid': 250});
      expect(i.balance, 750);
    });
  });

  test('a month runs from its first day to its last, leap years included', () {
    expect(monthRange(2028, 1), (from: '2028-02-01', to: '2028-02-29'));
    expect(monthRange(2026, 11), (from: '2026-12-01', to: '2026-12-31'));
  });
}
