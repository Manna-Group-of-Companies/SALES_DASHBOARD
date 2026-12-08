// The count on a home tile (3 Dec 2026): what waits behind the GM's Follow-up
// and Item Request Approvals, as the dashboard's menu shows it beside them.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manna_field_sales/widgets/home_tile.dart';

Future<void> _pumpTile(WidgetTester tester, int? count) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(720, 1600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: GridView.count(
        crossAxisCount: 2,
        padding: const EdgeInsets.all(16),
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        children: [
          HomeTile(
              label: 'Item Request Approvals',
              icon: Icons.add_box_outlined,
              onTap: () {},
              count: count),
        ],
      ),
    ),
  ));
}

/// Every text on the tile: its label, and its count when one is drawn.
Iterable<String?> _texts(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(
        of: find.byType(HomeTile), matching: find.byType(Text)))
    .map((t) => t.data);

void main() {
  testWidgets('a tile with something waiting behind it shows how many',
      (tester) async {
    await _pumpTile(tester, 3);
    expect(_texts(tester), unorderedEquals(['Item Request Approvals', '3']));
  });

  testWidgets('a tile shows no count when nothing waits, or when the count is not known',
      (tester) async {
    for (final n in [0, null]) {
      await _pumpTile(tester, n);
      expect(_texts(tester), ['Item Request Approvals'], reason: 'count $n');
    }
  });

  testWidgets('the count leaves the icon centred above the label at 360 dp',
      (tester) async {
    await _pumpTile(tester, 12);
    expect(tester.takeException(), isNull);
    final tile = find.ancestor(
        of: find.text('Item Request Approvals'), matching: find.byType(Card));
    final icon = find.descendant(of: tile, matching: find.byType(Icon));
    final label = find.text('Item Request Approvals');
    expect((tester.getCenter(icon).dx - tester.getCenter(tile).dx).abs(),
        lessThan(1));
    expect((tester.getCenter(label).dx - tester.getCenter(tile).dx).abs(),
        lessThan(1));
  });
}
