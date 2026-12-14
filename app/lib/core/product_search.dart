// How every product search box matches a product — the order screen, Add
// products, the stock list and the product-sales list. The dashboard has the
// same rule in client/src/domain/productSearch.ts, and both are held to
// shared/fixtures/product_search.json.
//
// What the user asked for, on 19 Nov 2026 and again on 12 Dec 2026, which
// pulls two ways:
//
//  * "bl 34 12" must show the 34*12 item only — not 134*12, 34*14, 34*120.
//  * Whatever product is searched, however it is typed, it must come up:
//    half a number while typing ("13" on the way to 130), no spaces ("3412",
//    "bp130", "blackpearl"), "34x12", "34*12", capitals, a short form for the
//    grade, a spelling mistake ("platnum"), a grade spelt another way in the
//    item master ("polygold" for POLYCOLD).
//
// So the search is tried at five levels, strictest first, and the list shows
// only the products found at the strictest level that found anything
// ([productSearchLevel]). A precise search gets the precise answer; a loose
// one still gets something rather than an empty screen, which would tell the
// rep the product does not exist.
//
//  0. Exact: a number is a whole number in the name; letters start a word of
//     the name (the name's spaces ignored, so "blackpearl" and "hotblack"
//     find "BLACK PEARL" and "HOT BLACK", and "tread rubber" finds
//     "TREADRUBBER"), or stand for a grade through the short forms below.
//  1. Loose: a number is inside a number ("13" → 130, 113); letters are
//     anywhere in the name, or a short word with two letters swapped starts
//     a word ("mp" → PM, 12 Dec 2026: the reps type the pattern either way
//     round).
//  2. Joined: the whole search, spaces and symbols dropped, is in the name
//     the same way, from the start of a word to the end of one ("3412" →
//     34*12, not 34*120).
//  3. Joined anywhere ("341" on the way to 3412).
//  4. Near: a word of four letters or more may have one letter wrong,
//     missing, extra or swapped — two from eight letters — at the start of a
//     word of the name. Numbers are never guessed at: 34*14 is a different
//     item from 34*12, and showing it for "34 12" sells the wrong thing.
//
// The name and the search are both cut into runs of letters and runs of
// digits, so "34*12", "34 X 12", "34x12" and "130VK" all read the same way.

/// Short form → what it stands for, lower case. A grade spelt more than one
/// way in the item master gets every spelling: "POLYCOLD" is how some
/// Poly Gold items were imported. Add a grade here when the reps start using
/// a new abbreviation — and in shared/fixtures/product_search.json and the
/// dashboard's copy, which are tested against this one.
const Map<String, List<String>> kSearchShortForms = {
  'pl': ['platinum'],
  'bp': ['black pearl'],
  'bg': ['bonding gum'],
  'si': ['silver'],
  'md': ['medium'],
  'pg': ['poly gold', 'polycold'],
  'dm': ['diamond'],
  // A pattern whose short code is not its initials (12 Dec 2026): the SAP
  // names say VIKING, the older Hi-Tech names say VK. Initials ("sl" for SEMI
  // LUG, "jt" for JET TRACK) need no entry - see [productSearchLevel].
  'vk': ['viking'],
  'viking': ['vk'],
};

/// A search, as typed in full, whose answer starts with these item codes,
/// in this order, whatever the order counts say - when the search finds them
/// at all (14 Dec 2026, the user: "pm" must bring up PCTR MANNA BLUE PM 210
/// 130 first; it had no orders yet, so most-ordered-first put it last). Keyed
/// by the search's words joined by a space, lower case. Kept the same as the
/// dashboard's and shared/fixtures/product_search.json, which are tested
/// against this one.
const Map<String, List<String>> kSearchPins = {
  'pm': ['PMB00806502'],
};

final RegExp _runs = RegExp(r'[a-z]+|\d+');
final RegExp _digits = RegExp(r'^\d+$');

List<String> _runsOf(String s) =>
    _runs.allMatches(s.toLowerCase()).map((m) => m.group(0)!).toList();

bool _isNumber(String w) => _digits.hasMatch(w);

/// The words between two sizes that only separate them: "34x12", "34 X 12",
/// "34 by 12".
const _sizeSeparators = {'x', 'by'};

/// The search as words, with the size separators dropped — the one at the
/// end too, since "34x" is a rep half way through "34x12".
List<String> _queryWords(String query) {
  final r = _runsOf(query);
  return [
    for (var i = 0; i < r.length; i++)
      if (!(_sizeSeparators.contains(r[i]) &&
          i > 0 &&
          _isNumber(r[i - 1]) &&
          (i == r.length - 1 || _isNumber(r[i + 1]))))
        r[i],
  ];
}

/// How many letters a word may have wrong and still be read as meant.
int _slack(String w) => w.length >= 8 ? 2 : (w.length >= 4 ? 1 : 0);

/// The fewest single-letter edits (a letter changed, dropped, added, or two
/// swapped) that turn [w] into the start of [s].
int _editsToStartOf(String w, String s) {
  final n = w.length;
  final m = s.length < n + 2 ? s.length : n + 2;
  // d[i][j]: edits from w[0..i) to s[0..j).
  final d = List.generate(n + 1, (i) => List<int>.filled(m + 1, 0));
  for (var i = 0; i <= n; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j <= m; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i <= n; i++) {
    for (var j = 1; j <= m; j++) {
      final cost = w.codeUnitAt(i - 1) == s.codeUnitAt(j - 1) ? 0 : 1;
      var best = d[i - 1][j] + 1;
      if (d[i][j - 1] + 1 < best) best = d[i][j - 1] + 1;
      if (d[i - 1][j - 1] + cost < best) best = d[i - 1][j - 1] + cost;
      if (i > 1 &&
          j > 1 &&
          w.codeUnitAt(i - 1) == s.codeUnitAt(j - 2) &&
          w.codeUnitAt(i - 2) == s.codeUnitAt(j - 1) &&
          d[i - 2][j - 2] + 1 < best) {
        best = d[i - 2][j - 2] + 1;
      }
      d[i][j] = best;
    }
  }
  var least = d[n][0];
  for (var j = 1; j <= m; j++) {
    if (d[n][j] < least) least = d[n][j];
  }
  return least;
}

/// The strictest level (0 to 5) at which [query] finds this product, or
/// null when it does not find it at all. An empty search finds everything at
/// level 0.
int? productSearchLevel(String query, String name, String code) {
  final words = _queryWords(query);
  if (words.isEmpty) return 0;

  final runs = _runsOf('$name $code');
  final squashed = runs.join();
  // Where each word of the name starts, and where each ends, in [squashed].
  final starts = <int>{};
  final ends = <int>{};
  var at = 0;
  for (final r in runs) {
    starts.add(at);
    at += r.length;
    ends.add(at);
  }

  bool startsAWord(String w) {
    for (final s in starts) {
      if (squashed.startsWith(w, s)) return true;
    }
    return false;
  }

  bool shortForm(String w) =>
      kSearchShortForms[w]
          ?.any((l) => squashed.contains(l.replaceAll(' ', ''))) ??
      false;

  bool nearAWord(String w) {
    final slack = _slack(w);
    if (slack == 0) return false;
    for (final s in starts) {
      if (_editsToStartOf(w, squashed.substring(s)) <= slack) return true;
    }
    return false;
  }

  /// A word of two or three letters with two neighbouring letters swapped
  /// ("mp" for the PM pattern) starts a word of the name.
  bool swappedStartsAWord(String w) {
    if (w.length < 2 || w.length > 3) return false;
    for (var i = 0; i + 1 < w.length; i++) {
      final v = w.substring(0, i) + w[i + 1] + w[i] + w.substring(i + 2);
      if (v != w && startsAWord(v)) return true;
    }
    return false;
  }

  /// The letter word before word [i] in the search, glued to it — "tread
  /// rubber" read as "treadrubber" — or null when the word before is a
  /// number or there is none.
  String? gluedToPrevious(int i) =>
      i > 0 && !_isNumber(words[i - 1]) ? words[i - 1] + words[i] : null;

  bool numberLoose(String w) =>
      runs.any((r) => _isNumber(r) && r.contains(w));

  // A pattern by its initials, either way round (12 Dec 2026, the user:
  // every pattern must be found however it is searched). The SAP names spell
  // a pattern out (SEMI LUG, JET TRACK, MANNA DOUBLE BLUE) where the older
  // names and the reps use its initials (SL, JT, MDB).
  //
  // A search word of two to four letters that is the first letters of
  // consecutive words of the name: "sl" -> SEMI LUG. Not a short form's
  // key: "bp" is Black Pearl, never BLUE PM.
  bool initialsOfName(String w) {
    if (w.length < 2 || w.length > 4 || kSearchShortForms.containsKey(w)) {
      return false;
    }
    for (var i = 0; i + w.length <= runs.length; i++) {
      var ok = true;
      for (var k = 0; k < w.length && ok; k++) {
        final r = runs[i + k];
        ok = !_isNumber(r) && r.codeUnitAt(0) == w.codeUnitAt(k);
      }
      if (ok) return true;
    }
    return false;
  }

  // The other way: consecutive search words whose first letters are a word
  // of the name - "semi lug" -> SL. Marks every word of the group.
  final spelledOut = <int>{};
  for (var i = 0; i < words.length; i++) {
    for (var n = 2; n <= 4 && i + n <= words.length; n++) {
      final group = words.sublist(i, i + n);
      if (group.any(_isNumber)) break;
      if (runs.contains(group.map((g) => g[0]).join())) {
        for (var k = i; k < i + n; k++) {
          spelledOut.add(k);
        }
      }
    }
  }

  bool pattern(String w, int i) => initialsOfName(w) || spelledOut.contains(i);

  bool all(bool Function(String w, String? glued, int i) test) {
    for (var i = 0; i < words.length; i++) {
      if (!test(words[i], gluedToPrevious(i), i)) return false;
    }
    return true;
  }

  bool exact(String w, String? glued) =>
      _isNumber(w)
          ? runs.contains(w)
          : (startsAWord(w) ||
              (glued != null && startsAWord(glued)) ||
              shortForm(w));

  if (all((w, glued, _) => exact(w, glued))) return 0;

  // Initials and swapped letters only when the words as typed find nothing
  // (12 Dec 2026): "pm" is the PM pattern, and must not also bring up every
  // PCTR MANNA item, whose initials it is.
  if (all((w, glued, i) =>
      exact(w, glued) ||
      (!_isNumber(w) && (pattern(w, i) || swappedStartsAWord(w))))) {
    return 1;
  }

  if (all((w, _, i) => _isNumber(w)
      ? numberLoose(w)
      : (squashed.contains(w) ||
          shortForm(w) ||
          swappedStartsAWord(w) ||
          pattern(w, i)))) {
    return 2;
  }

  final joined = words.join();
  for (var i = squashed.indexOf(joined);
      i >= 0;
      i = squashed.indexOf(joined, i + 1)) {
    if (starts.contains(i) && ends.contains(i + joined.length)) return 3;
  }
  if (squashed.contains(joined)) return 4;

  if (all((w, glued, i) => _isNumber(w)
      ? numberLoose(w)
      : (squashed.contains(w) ||
          shortForm(w) ||
          swappedStartsAWord(w) ||
          pattern(w, i) ||
          nearAWord(w) ||
          (glued != null && nearAWord(glued))))) {
    return 5;
  }
  return null;
}

/// True when [query] finds this product at any level.
bool productMatchesSearch(String query, String name, String code) =>
    productSearchLevel(query, name, code) != null;

/// The items [query] finds, keeping only those found at the strictest level
/// that found any — what every product search box shows. Everything, in its
/// own order, when the search is empty. Always a new list the caller may
/// sort.
///
/// With [ordered] — how many times an item has been ordered, from
/// [ItemOrderCounts] — the most ordered come first (14 Dec 2026, the user:
/// "pm" should bring up PCTR MANNA BLUE PM 210 130 first). Equal counts keep
/// the list's own order. An empty search is left as it is, so browsing the
/// catalogue keeps its order.
List<T> bestSearchMatches<T>(String query, List<T> items,
    {required String Function(T) name,
    required String Function(T) code,
    int Function(T)? ordered}) {
  if (_queryWords(query).isEmpty) return List.of(items);
  final levels = <int?>[
    for (final i in items) productSearchLevel(query, name(i), code(i))
  ];
  final found = levels.whereType<int>();
  if (found.isEmpty) return <T>[];
  final best = found.reduce((a, b) => a < b ? a : b);
  final kept = [
    for (var k = 0; k < items.length; k++)
      if (levels[k] == best) k
  ];
  if (ordered != null) {
    final n = {for (final k in kept) k: ordered(items[k])};
    // Dart's sort is not stable, so the position breaks a tie.
    kept.sort((a, b) => n[a] != n[b] ? n[b]!.compareTo(n[a]!) : a.compareTo(b));
  }
  final pins = kSearchPins[_queryWords(query).join(' ')];
  if (pins != null) {
    // A pin outranks every count; the code a caller gives may carry more
    // than the item code (the dashboard adds the SAP code), so by word.
    int pinOf(int k) {
      final words = code(items[k]).toUpperCase().split(RegExp(r'\s+'));
      final at = pins.indexWhere(words.contains);
      return at < 0 ? pins.length : at;
    }

    final p = {for (final k in kept) k: pinOf(k)};
    final pos = {for (var i = 0; i < kept.length; i++) kept[i]: i};
    kept.sort((a, b) => p[a] != p[b] ? p[a]!.compareTo(p[b]!) : pos[a]!.compareTo(pos[b]!));
  }
  return [for (final k in kept) items[k]];
}

/// How many order lines each item code has had lately (the server's
/// manna_item_order_counts, app/server/item_order_counts.py). Set once read;
/// empty - every count 0, the list's own order - until then or without
/// signal and nothing kept.
abstract final class ItemOrderCounts {
  static Map<String, int> _counts = const {};

  static void set(Map<String, int> counts) => _counts = Map.unmodifiable(counts);

  static int of(String itemCode) => _counts[itemCode] ?? 0;
}
