/**
 * How every product search box matches a product — the order item picker,
 * Take order, Products and Stock. The phone has the same rule in
 * app/lib/core/product_search.dart, and both are held to
 * shared/fixtures/product_search.json.
 *
 * The user, 19 Nov 2026 and again 12 Dec 2026: whatever product is searched,
 * however it is typed, it must come up — but "bl 34 12" must still show the
 * 34*12 item alone, not 134*12, 34*14 or 34*120. So the search is tried at
 * five levels, strictest first, and a list shows only the products found at
 * the strictest level that found any. A precise search gets the precise
 * answer; a loose one still gets something rather than an empty list, which
 * would read as "we do not make it".
 *
 *  0. Exact: a number is a whole number in the name; letters start a word of
 *     the name (its spaces ignored: "blackpearl", and "tread rubber" for
 *     TREADRUBBER), or stand for a grade through the short forms.
 *  1. Loose: a number is inside a number ("13" → 130); letters are anywhere,
 *     or a short word with two letters swapped starts a word ("mp" → PM,
 *     12 Dec 2026: the reps type the pattern either way round).
 *  2. Joined: the whole search, spaces and symbols dropped, is in the name the
 *     same way, from the start of a word to the end of one ("3412" → 34*12,
 *     not 34*120).
 *  3. Joined anywhere ("341" on the way to 3412).
 *  4. Near: a word of four letters or more may have one letter wrong, missing,
 *     extra or swapped — two from eight letters — at the start of a word of
 *     the name. Numbers are never guessed at: 34*14 is a different item.
 *
 * Until 12 Dec 2026 the dashboard matched what was typed as one piece of
 * text, so "bp", "platnum" or "silver ajax" found nothing here.
 */

/**
 * Short form → what it stands for, lower case. "POLYCOLD" is how some Poly
 * Gold items were imported. Change it with the phone's and the fixture's.
 */
export const SEARCH_SHORT_FORMS: Record<string, string[]> = {
  pl: ['platinum'],
  bp: ['black pearl'],
  bg: ['bonding gum'],
  si: ['silver'],
  md: ['medium'],
  pg: ['poly gold', 'polycold'],
  dm: ['diamond'],
  // A pattern whose short code is not its initials (12 Dec 2026): the SAP
  // names say VIKING, the older Hi-Tech names say VK. Initials ("sl" for SEMI
  // LUG) need no entry - see productSearchLevel.
  vk: ['viking'],
  viking: ['vk'],
};

const RUNS = /[a-z]+|\d+/g;
const NUMBER = /^\d+$/;
/** The words between two sizes that only separate them: 34x12, 34 by 12. */
const SIZE_SEPARATORS = new Set(['x', 'by']);

const runsOf = (s: string): string[] => s.toLowerCase().match(RUNS) ?? [];
const isNumber = (w: string) => NUMBER.test(w);

/** The search as words, size separators dropped — a trailing one too ("34x"). */
function queryWords(query: string): string[] {
  const r = runsOf(query);
  return r.filter(
    (w, i) =>
      !(SIZE_SEPARATORS.has(w) && i > 0 && isNumber(r[i - 1]) && (i === r.length - 1 || isNumber(r[i + 1]))),
  );
}

const slack = (w: string) => (w.length >= 8 ? 2 : w.length >= 4 ? 1 : 0);

/** Fewest single-letter edits (changed, dropped, added, two swapped) turning w into the start of s. */
function editsToStartOf(w: string, s: string): number {
  const n = w.length;
  const m = Math.min(s.length, n + 2);
  const d: number[][] = Array.from({ length: n + 1 }, (_, i) =>
    Array.from({ length: m + 1 }, (_, j) => (i === 0 ? j : j === 0 ? i : 0)),
  );
  for (let i = 1; i <= n; i++) {
    for (let j = 1; j <= m; j++) {
      const cost = w[i - 1] === s[j - 1] ? 0 : 1;
      let best = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost);
      if (i > 1 && j > 1 && w[i - 1] === s[j - 2] && w[i - 2] === s[j - 1]) {
        best = Math.min(best, d[i - 2][j - 2] + 1);
      }
      d[i][j] = best;
    }
  }
  return Math.min(...d[n]);
}

/**
 * The strictest level (0 to 5) at which `query` finds this product, or null
 * when it does not find it. An empty search finds everything at level 0.
 */
export function productSearchLevel(query: string, name: string, code: string): number | null {
  const words = queryWords(query);
  if (!words.length) return 0;

  const runs = runsOf(`${name} ${code}`);
  const squashed = runs.join('');
  const starts = new Set<number>();
  const ends = new Set<number>();
  let at = 0;
  for (const r of runs) {
    starts.add(at);
    at += r.length;
    ends.add(at);
  }

  const startsAWord = (w: string) => [...starts].some((s) => squashed.startsWith(w, s));
  const shortForm = (w: string) =>
    (SEARCH_SHORT_FORMS[w] ?? []).some((l) => squashed.includes(l.replace(/ /g, '')));
  const nearAWord = (w: string) => {
    const k = slack(w);
    return k > 0 && [...starts].some((s) => editsToStartOf(w, squashed.slice(s)) <= k);
  };
  /** A word of two or three letters with two neighbouring letters swapped
   * ("mp" for the PM pattern) starts a word of the name. */
  const swappedStartsAWord = (w: string) => {
    if (w.length < 2 || w.length > 3) return false;
    for (let i = 0; i + 1 < w.length; i++) {
      const v = w.slice(0, i) + w[i + 1] + w[i] + w.slice(i + 2);
      if (v !== w && startsAWord(v)) return true;
    }
    return false;
  };
  /** The letter word before word i glued to it ("tread rubber" → "treadrubber"). */
  const glued = (i: number) => (i > 0 && !isNumber(words[i - 1]) ? words[i - 1] + words[i] : null);
  const numberLoose = (w: string) => runs.some((r) => isNumber(r) && r.includes(w));
  /**
   * A pattern by its initials, either way round (12 Dec 2026, the user: every
   * pattern must be found however it is searched). The SAP names spell it out
   * (SEMI LUG, JET TRACK, MANNA DOUBLE BLUE); the older names and the reps use
   * its initials. A search word of two to four letters that is the first
   * letters of consecutive words of the name ("sl" -> SEMI LUG), never a
   * short form's key ("bp" is Black Pearl, not BLUE PM).
   */
  const initialsOfName = (w: string) => {
    if (w.length < 2 || w.length > 4 || w in SEARCH_SHORT_FORMS) return false;
    for (let i = 0; i + w.length <= runs.length; i++) {
      let ok = true;
      for (let k = 0; k < w.length && ok; k++) ok = !isNumber(runs[i + k]) && runs[i + k][0] === w[k];
      if (ok) return true;
    }
    return false;
  };
  /** The other way: consecutive search words whose first letters are a word of the name ("semi lug" -> SL). */
  const spelledOut = new Set<number>();
  for (let i = 0; i < words.length; i++) {
    for (let n = 2; n <= 4 && i + n <= words.length; n++) {
      const group = words.slice(i, i + n);
      if (group.some(isNumber)) break;
      if (runs.includes(group.map((g) => g[0]).join(''))) for (let k = i; k < i + n; k++) spelledOut.add(k);
    }
  }
  const pattern = (w: string, i: number) => initialsOfName(w) || spelledOut.has(i);
  const all = (test: (w: string, g: string | null, i: number) => boolean) =>
    words.every((w, i) => test(w, glued(i), i));

  const exact = (w: string, g: string | null) =>
    isNumber(w) ? runs.includes(w) : startsAWord(w) || (g != null && startsAWord(g)) || shortForm(w);
  if (all((w, g) => exact(w, g))) return 0;

  // Initials and swapped letters only when the words as typed find nothing
  // (12 Dec 2026): "pm" is the PM pattern, and must not also bring up every
  // PCTR MANNA item, whose initials it is.
  if (all((w, g, i) => exact(w, g) || (!isNumber(w) && (pattern(w, i) || swappedStartsAWord(w))))) return 1;

  if (
    all((w, _g, i) =>
      isNumber(w) ? numberLoose(w) : squashed.includes(w) || shortForm(w) || swappedStartsAWord(w) || pattern(w, i),
    )
  )
    return 2;

  const joined = words.join('');
  for (let i = squashed.indexOf(joined); i >= 0; i = squashed.indexOf(joined, i + 1)) {
    if (starts.has(i) && ends.has(i + joined.length)) return 3;
  }
  if (squashed.includes(joined)) return 4;

  if (
    all((w, g, i) =>
      isNumber(w)
        ? numberLoose(w)
        : squashed.includes(w) ||
          shortForm(w) ||
          swappedStartsAWord(w) ||
          pattern(w, i) ||
          nearAWord(w) ||
          (g != null && nearAWord(g)),
    )
  )
    return 5;
  return null;
}

/** Whether the search has anything in it to look for. */
export const isSearching = (query: string) => queryWords(query).length > 0;

/**
 * The items `query` finds, keeping only those found at the strictest level
 * that found any. Everything, in its own order, when the search is empty.
 * Always a new array.
 */
export function bestSearchMatches<T>(
  query: string,
  items: readonly T[],
  name: (t: T) => string,
  code: (t: T) => string,
  ordered?: (t: T) => number,
): T[] {
  if (!isSearching(query)) return [...items];
  const levels = items.map((i) => productSearchLevel(query, name(i), code(i)));
  const found = levels.filter((l): l is number => l != null);
  if (!found.length) return [];
  const best = Math.min(...found);
  let kept = items.filter((_, k) => levels[k] === best);
  // Most ordered first (14 Dec 2026, the user: "pm" should bring up the PM
  // item ordered most); Array.prototype.sort is stable, so ties keep the
  // list's own order.
  if (ordered) {
    kept = kept
      .map((t) => ({ t, n: ordered(t) }))
      .sort((a, b) => b.n - a.n)
      .map((x) => x.t);
  }
  const pins = SEARCH_PINS[queryWords(query).join(' ')];
  if (pins) {
    // A pin outranks every count; `code` may carry more than the item code
    // (the item picker adds the SAP code and group), so by word.
    const pinOf = (t: T) => {
      const words = code(t).toUpperCase().split(/\s+/);
      const at = pins.findIndex((p) => words.includes(p));
      return at < 0 ? pins.length : at;
    };
    kept = kept
      .map((t) => ({ t, p: pinOf(t) }))
      .sort((a, b) => a.p - b.p)
      .map((x) => x.t);
  }
  return kept;
}

/**
 * A search, as typed in full, whose answer starts with these item codes
 * whatever the order counts say, when the search finds them at all (14 Dec
 * 2026, the user: "pm" must bring up PCTR MANNA BLUE PM 210 130 first; it had
 * no orders yet). Keyed by the search's words joined by a space, lower case.
 * The same as the phone's `kSearchPins` and the fixture's `pins`.
 */
export const SEARCH_PINS: Record<string, string[]> = {
  pm: ['PMB00806502'],
};

/**
 * How many order lines each item code has had lately, from the server's
 * `manna_item_order_counts` (app/server/item_order_counts.py). Read once per
 * page load; empty - the list's own order - until then or if it fails.
 */
let orderCounts: Record<string, number> = {};
let countsRead: Promise<void> | null = null;

export const timesOrdered = (itemCode: string): number => orderCounts[itemCode] ?? 0;

export function loadOrderCounts(read: () => Promise<Record<string, number>>): Promise<void> {
  countsRead ??= read()
    .then((c) => {
      orderCounts = c;
    })
    .catch(() => {
      countsRead = null;
    });
  return countsRead;
}

/**
 * The search with filters, and past them when they leave it nothing.
 *
 * 12 Dec 2026, the user: whatever product is searched, it must come up. A
 * category left on from the last order hid what was being typed, and "No
 * items" read as "we do not make it". So when the filters leave a search
 * nothing, it searches everything it was given instead and says so.
 */
export function searchPastFilters<T>(
  query: string,
  all: readonly T[],
  filtered: readonly T[],
  name: (t: T) => string,
  code: (t: T) => string,
  ordered?: (t: T) => number,
): { items: T[]; pastFilters: boolean } {
  const found = bestSearchMatches(query, filtered, name, code, ordered);
  if (found.length || !isSearching(query) || filtered.length === all.length) return { items: found, pastFilters: false };
  const everywhere = bestSearchMatches(query, all, name, code, ordered);
  return { items: everywhere, pastFilters: everywhere.length > 0 };
}
