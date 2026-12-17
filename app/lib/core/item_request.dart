// Item requests (10 Nov 2026): a rep asks for a product that is not in the
// catalogue; the accountant creates it in SAP and answers with its code, or
// rejects it. Read and written only through the manna_item_request Server
// Script (app/server/item_request.py), which decides who may do what.
//
// The rep's manager approves first (12 Nov 2026): 'Pending Manager', then
// 'Pending' with the accountant. shared/fixtures/item_request_flow.json pins
// the stage names and when the accountant may answer; the dashboard's copy is
// client/src/api/itemRequests.ts.
//
// Share to Plant (17 Dec 2026, the user): accounts share an approved request
// to the plant ('With Plant'); Manna Treads' production manager fills in the
// BOM, roll weight, size and remarks and shares it back ('Plant Done'); then
// accounts create the item in SAP and answer Done with its code and
// description - only then does the rep order it. Done on the dashboard.

const String kItemRequestWithManager = 'Pending Manager';
const String kItemRequestWithAccountant = 'Pending';
const String kItemRequestWithPlant = 'With Plant';
const String kItemRequestBackFromPlant = 'Plant Done';

/// What a request's stage is called, to the rep and to the manager.
/// Anything not known reads as still with the manager: it offers nobody an
/// answer, which is the safe way for an unknown status to fall.
String itemRequestLabel(String status) => switch (status) {
      kItemRequestWithAccountant => 'With accountant',
      kItemRequestWithPlant => 'With plant',
      kItemRequestBackFromPlant => 'Back from plant',
      'Done' => 'Done',
      'Rejected' => 'Rejected',
      _ => 'With manager',
    };

/// Whether accounts have a step to take: share it to the plant once the
/// manager has approved, and create the item once the plant shared it back.
bool accountantAnswers(String status) => status == kItemRequestWithAccountant || status == kItemRequestBackFromPlant;

/// Whether the plant has a step to take: fill in its data and share it back.
bool plantAnswers(String status) => status == kItemRequestWithPlant;

/// How many requests wait on this login: the dashboard's count beside Item
/// Requests (17 Nov 2026). The accounts staff: approved, not yet answered. A
/// manager or the GM: waiting for their approval (the server's can_approve).
/// Anyone else only reads the list. [role] is the dashboard's role name, as
/// `orderRoleOf` gives it. The phone has no accounts staff; their case is
/// kept so the two copies agree.
int itemRequestsWaitingOn(String? role, Iterable<ItemRequest> rows) {
  if (role == 'accounts_staff') {
    return rows.where((r) => accountantAnswers(r.status)).length;
  }
  // The plant (17 Dec 2026). The phone has none; kept so the copies agree.
  if (role == 'production_manager') {
    return rows.where((r) => plantAnswers(r.status)).length;
  }
  if (role == 'sales_manager' || role == 'general_manager') {
    // By label: the dashboard reads a status it does not know as still with
    // the manager, where this build keeps it as it came.
    final withManager = itemRequestLabel(kItemRequestWithManager);
    return rows.where((r) => r.canApprove && r.label == withManager).length;
  }
  return 0;
}

/// The product lines a rep picks from: the new names on management's price
/// list (14 Nov 2026), each with the old quality in brackets so a rep who
/// still thinks in the old names finds it (17 Nov 2026, the user: "Manna
/// Double Blue (Black Pearl)"). Precured or Hot is the separate Type.
/// manna_item_request still accepts the old names too, for requests already
/// queued on a phone (app/server/item_request.py LINES).
///
/// 14 Dec 2026, the user: Verdo split into Polygold and Diamond ("Erdo" for
/// the Diamond line the same morning, renamed Verdo (Diamond) that afternoon),
/// ROX gets SF, Surya stands
/// alone. Other needs a description ([kItemRequestOther]).
const List<String> kItemRequestLines = [
  'Manna Double Blue (Black Pearl)',
  'Manna Blue (Platinum)',
  'Verdo (Polygold)',
  'Verdo (Diamond)',
  'ROX (Silver)',
  'ROX (SF)',
  'Surya',
  'Bonding Gum',
  'Solution',
  kItemRequestOther,
];

/// The line, or the type, with no name of its own: the rep must say what it
/// is, in the note (14 Dec 2026, the user: the line first, then the type).
/// The server refuses either without one too.
const String kItemRequestOther = 'Other';

/// Whether the request needs a description: Other as its line or its type.
bool itemRequestNeedsDescription(String line, String type) => line == kItemRequestOther || type == kItemRequestOther;

/// Why a new request cannot be sent yet, or null when it can.
String? itemRequestProblem(
    {required String line, String type = '', required String pattern, required String size, required String note}) {
  if (itemRequestNeedsDescription(line, type)) {
    return note.trim().isEmpty ? 'Describe the item: Other needs a description.' : null;
  }
  return pattern.trim().isEmpty && size.trim().isEmpty ? 'Enter a pattern or a size.' : null;
}
const List<String> kItemRequestTypes = ['Precured', 'Hot', 'Bonding Gum', 'Solution', 'Other'];
const List<String> kItemRequestUnits = ['Rolls', 'Kg', 'Nos', 'Litre'];

String _s(Object? v) {
  final s = '${v ?? ''}'.trim();
  return s == 'null' ? '' : s;
}

class ItemRequest {
  final String name;
  final String status;
  final String productLine;
  final String itemType;
  final String pattern;
  final String size;
  final String customerName;
  final double quantity;
  final String unit;
  final String note;
  final String requestedOn;
  final String itemCode;
  final String reply;
  final String salesPerson;
  final String managerNote;
  /// The SAP item's description, with the code on Done (17 Dec 2026).
  final String itemDescription;
  /// The server's word that this user may approve it now (item_request.py).
  final bool canApprove;

  const ItemRequest({
    required this.name,
    required this.status,
    required this.productLine,
    required this.itemType,
    required this.pattern,
    required this.size,
    required this.customerName,
    required this.quantity,
    required this.unit,
    required this.note,
    required this.requestedOn,
    required this.itemCode,
    required this.reply,
    this.salesPerson = '',
    this.managerNote = '',
    this.itemDescription = '',
    this.canApprove = false,
  });

  factory ItemRequest.fromJson(Map m) => ItemRequest(
        name: _s(m['name']),
        status: _s(m['status']).isEmpty ? kItemRequestWithManager : _s(m['status']),
        productLine: _s(m['product_line']),
        itemType: _s(m['item_type']),
        pattern: _s(m['pattern']),
        size: _s(m['size']),
        customerName: _s(m['customer_name']).isNotEmpty ? _s(m['customer_name']) : _s(m['customer']),
        quantity: m['quantity'] is num ? (m['quantity'] as num).toDouble() : double.tryParse(_s(m['quantity'])) ?? 0,
        unit: _s(m['unit']),
        note: _s(m['note']),
        requestedOn: _s(m['requested_on']),
        itemCode: _s(m['item_code']),
        reply: _s(m['reply']),
        salesPerson: _s(m['sales_person']),
        managerNote: _s(m['manager_note']),
        itemDescription: _s(m['item_description']),
        canApprove: _s(m['can_approve']) == '1' || m['can_approve'] == true,
      );

  String get label => itemRequestLabel(status);

  /// "Black Pearl · VIKING · 215 x 135": what was asked for, in one line.
  String get title => [productLine, pattern, size].where((s) => s.isNotEmpty).join(' · ');
}
