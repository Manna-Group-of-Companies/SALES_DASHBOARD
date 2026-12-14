// 14 Dec 2026: a rep made a lead for a shop that was already a customer, and
// a lead with no GSTIN becomes a second customer on approval - one with no
// SAP BP code, whose order never reaches SAP.

import 'package:flutter_test/flutter_test.dart';

import 'package:manna_field_sales/core/lead_duplicate.dart';

void main() {
  final customers = [
    {'name': 'Hi Tech Kondotty', 'customer_name': 'Hi tech Tyres - Kondotty', 'custom_phone': '+91 98470 12345'},
    {'name': 'Drona Tyres', 'customer_name': 'Drona Tyres', 'custom_phone': ''},
    {'name': 'Star Tyres Koodaranhi', 'customer_name': 'Star Tyres Koodaranhi', 'custom_phone': null},
  ];
  List<String> like(String name, [String mobile = '']) =>
      [for (final c in customersLike(name, mobile, customers)) '${c['name']}'];

  test('the same shop under the words every shop name carries is found', () {
    expect(like('Hi Tech Kondotty'), ['Hi Tech Kondotty']);
    expect(like('HI-TECH TYRES KONDOTTY'), ['Hi Tech Kondotty']);
    expect(like('Hi Tech'), ['Hi Tech Kondotty'], reason: 'part of a name, six letters or more');
    expect(like('Kondo'), isEmpty, reason: 'part of a name, too short to stand for one');
    expect(like('Drona Tyres'), ['Drona Tyres']);
  });

  test('the same phone number is found whatever the name', () {
    expect(like('Some New Name', '9847012345'), ['Hi Tech Kondotty']);
    expect(like('Some New Name', '098470 12345'), ['Hi Tech Kondotty']);
  });

  test('a new shop is not taken for one of them', () {
    expect(like('Bhima Manjeri', '9744308759'), isEmpty);
    expect(like('Star Retreads Kondotty'), isEmpty);
  });

  test('a blank name or a short number matches nothing', () {
    expect(like('   ', '123'), isEmpty);
    expect(like('Tyres'), isEmpty, reason: 'only common words');
  });
}
