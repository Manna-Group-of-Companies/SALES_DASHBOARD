// Products still in the old packing standard (14 Dec 2026): ticked on the
// Item in Desk ("Old Packing Standard", custom_old_packing) and tagged on the
// product card.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/models/product_category.dart';
import 'package:manna_field_sales/screens/orders/product_row.dart';

Product _p({Object? oldPacking}) => Product({
      'name': 'PMB-1',
      'item_name': 'PCTR MANNA BLUE AJAX 102 60 (PLATINUM)',
      'item_group': 'Precured',
      'custom_weight_per_roll': 22.0,
      'custom_belts_per_roll': 4,
      'custom_old_packing': ?oldPacking,
    });

Future<void> _show(WidgetTester tester, Product p) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ProductRow(
            line: OrderLine(product: p, rate: 300),
            stock: null,
            showMinimumStock: false,
            onChanged: () {},
          ),
        ),
      ),
    ));

void main() {
  group('Product.oldPacking', () {
    test('a ticked item is in the old packing standard', () {
      expect(_p(oldPacking: 1).oldPacking, isTrue);
      expect(_p(oldPacking: '1').oldPacking, isTrue);
    });

    test('an unticked item is not', () {
      expect(_p(oldPacking: 0).oldPacking, isFalse);
    });

    test('an item read before the field existed shows no tag, not a guess',
        () {
      expect(_p().oldPacking, isFalse);
      expect(_p(oldPacking: 'null').oldPacking, isFalse);
      expect(_p(oldPacking: '').oldPacking, isFalse);
    });
  });

  testWidgets('an old-packing product card is tagged OLD PACKING',
      (tester) async {
    await _show(tester, _p(oldPacking: 1));
    expect(find.text('OLD PACKING'), findsOneWidget);
  });

  testWidgets('a product in the current packing carries no tag',
      (tester) async {
    await _show(tester, _p(oldPacking: 0));
    expect(find.text('OLD PACKING'), findsNothing);
  });
}
