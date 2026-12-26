/**
 * Which grade a tread-rubber product is, and the colour that goes with it.
 *
 * The twin of the phone's `app/lib/core/product_grade.dart` and the grade
 * colours in `product_row.dart`, so Black Pearl is the same colour on the
 * reps' order screen and in production's Excel sheet (26 Dec 2026). The sheet
 * went over to the sales reps' colours the same evening (`repColour`), so
 * nothing on the dashboard uses this now.
 *
 * No field holds the grade. The item names carry it in two styles - "TREAD
 * RUBBER PRECURED BLACK PEARL 140 MSR 93" and SAP's own "PCTR MANNA DOUBLE
 * BLUE MSR 140 93 (BLACK PEARL)" - and the item group often does too ("FG -
 * TRP - Black Pearl", the TRP groups). Spellings vary ("POLY GOLD",
 * "POLYGOLD", "POLYCOLD"), so names are compared with spaces and punctuation
 * squeezed out. A name with no grade, or two, has none: no colour rather than
 * a guessed one.
 */

/** Squeezed spelling -> the grade's name. */
const GRADE_SPELLINGS: Record<string, string> = {
  BLACKPEARL: 'BLACK PEARL',
  PLATINUM: 'PLATINUM',
  POLYGOLD: 'POLY GOLD',
  POLYCOLD: 'POLY GOLD',
  SILVER: 'SILVER',
  DIAMOND: 'DIAMOND',
  MEDIUM: 'MEDIUM',
};

function gradesIn(text: string): string[] {
  const s = text.toUpperCase().replace(/[^A-Z]/g, '');
  const found = Object.entries(GRADE_SPELLINGS).filter(([spelling]) => s.includes(spelling));
  return [...new Set(found.map(([, grade]) => grade))];
}

/** The one grade a product is in, from its name, else its item group; else null. */
export function productGrade(name: string, itemGroup?: string): string | null {
  const byName = gradesIn(name);
  if (byName.length) return byName.length === 1 ? byName[0]! : null;
  const byGroup = gradesIn(itemGroup ?? '');
  return byGroup.length === 1 ? byGroup[0]! : null;
}

export interface ProductMark {
  label: string;
  /** The phone's colour, RRGGBB. Dark enough for white text. */
  color: string;
  /** The same colour light enough to print black text on. */
  tint: string;
}

const GRADE_MARK: Record<string, ProductMark> = {
  'BLACK PEARL': { label: 'BLACK PEARL', color: '212121', tint: 'DEDEDE' },
  PLATINUM: { label: 'PLATINUM', color: '1565C0', tint: 'CFE2F7' },
  SILVER: { label: 'SILVER', color: '8E8E8E', tint: 'F3F3F3' },
  'POLY GOLD': { label: 'POLY GOLD', color: 'C79100', tint: 'FFEBB0' },
  DIAMOND: { label: 'DIAMOND', color: '00A3BF', tint: 'CDF1F7' },
  MEDIUM: { label: 'MEDIUM', color: '558B2F', tint: 'DCEBCF' },
};

const GUM_MARK: ProductMark = { label: 'BONDING GUM', color: '795548', tint: 'EBDDD6' };
const SOLUTION_MARK: ProductMark = { label: 'SOLUTION', color: '5E35B1', tint: 'E3D9F5' };

/** A product's colour: its grade's, or its family's for gum and solution, which have no grade. */
export function productMark(name: string, itemGroup?: string, family?: 'tread' | 'gum' | 'solution'): ProductMark | null {
  const grade = productGrade(name, itemGroup);
  if (grade) return GRADE_MARK[grade] ?? null;
  if (family === 'gum') return GUM_MARK;
  if (family === 'solution') return SOLUTION_MARK;
  return null;
}
