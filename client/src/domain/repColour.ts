/**
 * A colour for each sales rep, for their orders in production's Excel sheet
 * (the user, 26 Dec 2026): the heading and every item under it.
 *
 * Light, at the user's word, so black text prints well on them. White means an
 * order with no rep, so none of these is near white.
 */

/**
 * The reps who place the app's orders, each with a colour of their own, so it
 * is the same on every day's sheet. By the Sales Person record's name, which
 * is what an order carries. On 26 Dec 2026 every real order was one of theirs.
 */
const OWN: Record<string, string> = {
  'Amjad Pr': 'FFD9B3', // orange
  'Sirajudheen Kasim': 'CDEBC5', // green
  Prashanth: 'C5E1F7', // blue
  'Jaimon D': 'FAD1E0', // pink
};

/** For anyone else: picked by name, so it is usually the same colour each day too. */
const OTHERS = ['FFF2A8', 'D9CBF7', 'A9E5DC', 'FFC2BA', 'DFCBB2', 'DDEB9A', 'F2C2F4', 'D3D7DC'];

/**
 * Rep -> RRGGBB for the reps on one sheet. Two reps share a colour only when
 * there are more of them than colours. An order with no rep has none.
 */
export function repColours(reps: readonly string[]): Map<string, string> {
  const colours = new Map<string, string>();
  const taken = new Set<number>();
  // Sorted, so the answer does not depend on the order of the orders.
  for (const rep of [...new Set(reps.map((r) => r.trim()))].filter(Boolean).sort()) {
    if (Object.hasOwn(OWN, rep)) {
      colours.set(rep, OWN[rep]!);
      continue;
    }
    if (taken.size === OTHERS.length) taken.clear();
    let slot = [...rep].reduce((n, ch) => (n * 31 + ch.charCodeAt(0)) % 9973, 0) % OTHERS.length;
    while (taken.has(slot)) slot = (slot + 1) % OTHERS.length;
    taken.add(slot);
    colours.set(rep, OTHERS[slot]!);
  }
  return colours;
}
