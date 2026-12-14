// The product lines a rep picks from (17 Nov 2026): the new price-list names
// with the old quality in brackets. manna_item_request refuses any line not in
// its LINES list, so every one the phone offers must be there - and the old
// names must stay, for requests already queued on a phone.
//
// 14 Dec 2026, the user: Verdo and Erdo split, ROX (SF), Surya alone, and
// Other must carry a description.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:manna_field_sales/core/item_request.dart';

void main() {
  final server = File('server/item_request.py').readAsStringSync();
  final linesBlock = RegExp(r'LINES = \[([\s\S]*?)\]').firstMatch(server)!.group(1)!;
  final accepted = RegExp(r'"([^"]+)"').allMatches(linesBlock).map((m) => m.group(1)!).toSet();
  final doctype = File('server/item_request_doctypes.json').readAsStringSync();

  test('every line the phone offers is one the server accepts', () {
    for (final l in kItemRequestLines) {
      expect(accepted, contains(l), reason: l);
    }
  });

  test('every line the server accepts is an option of the doctype field, or the insert fails', () {
    final options = RegExp(r'"fieldname": "product_line".*?"options": "([^"]*)"').firstMatch(doctype)!.group(1)!.split(r'\n');
    for (final l in accepted) {
      expect(options, contains(l), reason: l);
    }
  });

  test('the lines are the ones the user listed, in that order', () {
    expect(kItemRequestLines, [
      'Manna Double Blue (Black Pearl)',
      'Manna Blue (Platinum)',
      'Verdo (Polygold)',
      'Verdo (Diamond)',
      'ROX (Silver)',
      'ROX (SF)',
      'Surya',
      'Bonding Gum',
      'Solution',
      'Other',
    ]);
  });

  test('the old names are still accepted, for requests queued before the update', () {
    expect(
        accepted,
        containsAll([
          'Verdo (Polygold & Diamond)', 'Rox (Silver)', 'Surya (SF)',
          'Black Pearl', 'Platinum', 'Silver', 'Polygold', 'Diamond', 'Hot',
        ]));
  });

  test('Other cannot be sent without a description', () {
    expect(itemRequestProblem(line: 'Other', pattern: 'VIKING', size: '205 x 129', note: '  '), isNotNull);
    expect(itemRequestProblem(line: 'Other', pattern: '', size: '', note: 'Cushion gum 2 mm'), isNull);
  });

  test('Other as the type cannot be sent without a description either', () {
    expect(itemRequestNeedsDescription('Surya', 'Other'), isTrue);
    expect(itemRequestProblem(line: 'Surya', type: 'Other', pattern: 'VIKING', size: '205', note: ''), isNotNull);
    expect(itemRequestProblem(line: 'Surya', type: 'Other', pattern: '', size: '', note: 'Tread liner'), isNull);
  });

  test('a named line and type need a pattern or a size, never a description', () {
    expect(itemRequestNeedsDescription('Surya', 'Precured'), isFalse);
    expect(itemRequestProblem(line: 'Surya', type: 'Precured', pattern: '', size: '', note: ''), isNotNull);
    expect(itemRequestProblem(line: 'Surya', type: 'Hot', pattern: 'VIKING', size: '', note: ''), isNull);
    expect(itemRequestProblem(line: 'ROX (SF)', type: 'Precured', pattern: '', size: '205 x 129', note: ''), isNull);
  });

  test('the server refuses Other, as line or type, without a description too', () {
    expect(server, contains('if (line == "Other" or typ == "Other") and not note:'));
  });
}
