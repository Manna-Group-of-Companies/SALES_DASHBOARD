import { describe, expect, it } from 'vitest';
import { repColours } from '../repColour';

const FOUR = ['Amjad Pr', 'Sirajudheen Kasim', 'Prashanth', 'Jaimon D'];
const OTHERS = ['Bibin Balaravi', 'Kailas Babu', 'Manikandan', 'Netto M Dominic', 'Nikhil Tk', 'Prasad V', 'Rajeev S', 'Renjith'];

describe("a sales rep's colour", () => {
  it('is the same whoever else is on the sheet, for the reps who place orders', () => {
    const all = repColours([...OTHERS, ...FOUR]);
    for (const rep of FOUR) expect(repColours([rep]).get(rep)).toBe(all.get(rep));
  });

  it('is not shared, up to twelve reps', () => {
    expect(new Set(repColours([...FOUR, ...OTHERS]).values()).size).toBe(12);
  });

  it('does not depend on the order of the orders', () => {
    const a = repColours(OTHERS);
    const b = repColours([...OTHERS].reverse());
    for (const rep of OTHERS) expect(a.get(rep)).toBe(b.get(rep));
  });

  it('repeats rather than fails when there are more reps than colours', () => {
    const many = Array.from({ length: 30 }, (_, i) => `Rep ${i}`);
    expect(repColours(many).size).toBe(30);
  });

  it('is none without a rep, and otherwise light but never near white', () => {
    expect(repColours(['', ' ']).size).toBe(0);
    for (const c of repColours([...FOUR, ...OTHERS]).values()) {
      const rgb = [0, 2, 4].map((i) => parseInt(c.slice(i, i + 2), 16));
      expect(Math.min(...rgb), c).toBeGreaterThan(150);
      expect(Math.min(...rgb), c).toBeLessThan(225);
    }
  });
});
