// Whether a lead a rep is about to make is a shop that is already a customer
// (14 Dec 2026, the user). A lead order is approved onto the customer that
// lead already became, or one with the lead's GSTIN, and otherwise onto a new
// customer. A shop that was a customer before the lead, with no GSTIN on the
// lead, therefore becomes a second customer - with no SAP BP code, so its
// order never reaches SAP. The rep is told before the lead is made, and is
// still let through: two different shops can share a name, and a wrong match
// must not stop a rep in a shop with nobody to ask.
//
// Read off the customer list the phone already keeps, so it works with no
// signal. Errs towards asking: a wrong "is this them?" costs one tap; a
// missed one costs an order stuck before SAP.

/// Words every shop name carries, dropped before names are compared.
const _common = {
  'tyre', 'tyres', 'tire', 'tires', 'retread', 'retreads', 'retreading',
  'the', 'and', 'co', 'company', 'enterprises', 'traders', 'agency', 'agencies',
  'shop', 'centre', 'center', 'works', 'gst', 'pvt', 'ltd',
};

/// A phone number's last ten digits, or '' when it has fewer.
String phoneKey(String? s) {
  final d = (s ?? '').replaceAll(RegExp(r'\D'), '');
  return d.length < 10 ? '' : d.substring(d.length - 10);
}

/// A shop name reduced to the words that tell shops apart, joined:
/// "Hi tech Tyres - Kondotty" and "Hi Tech Kondotty" both read "hitechkondotty".
String nameKey(String? s) => RegExp(r'[a-z0-9]+')
    .allMatches((s ?? '').toLowerCase())
    .map((m) => m.group(0)!)
    .where((w) => !_common.contains(w))
    .join();

/// The customers a new lead called [leadName], with [mobile], may already
/// be: the same phone number, or the same name once the common words are
/// gone (one inside the other, when the shorter has six letters or more).
List<Map<String, dynamic>> customersLike(
    String leadName, String mobile, List<Map<String, dynamic>> customers) {
  final phone = phoneKey(mobile);
  final name = nameKey(leadName);
  return [
    for (final c in customers)
      if ((phone.isNotEmpty && phoneKey('${c['custom_phone'] ?? ''}') == phone) ||
          _sameName(name, nameKey('${c['customer_name'] ?? c['name'] ?? ''}')))
        c
  ];
}

bool _sameName(String a, String b) {
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;
  final (short, long) = a.length <= b.length ? (a, b) : (b, a);
  return short.length >= 6 && long.contains(short);
}
