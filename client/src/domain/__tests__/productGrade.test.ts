/**
 * A product's grade and colour. The cases are the phone's own
 * (`app/test/product_grade_test.dart`), so the two read a name alike.
 */
import { describe, expect, it } from 'vitest';
import { productGrade, productMark } from '../productGrade';

describe('the grade is read from either naming style', () => {
  it("SAP's names, grade in brackets", () => {
    expect(productGrade('PCTR MANNA DOUBLE BLUE MSR 140 93 (BLACK PEARL)')).toBe('BLACK PEARL');
    expect(productGrade('PCTR VERDO AJAX 102 60 (POLY GOLD)')).toBe('POLY GOLD');
    expect(productGrade('PCTR ROX AJAX 102 60 (SILVER)')).toBe('SILVER');
  });

  it('the old names, grade in the middle, spelt any way', () => {
    expect(productGrade('TREAD RUBBER  PRECURED BLACK PEARL 130 SL 90"')).toBe('BLACK PEARL');
    expect(productGrade('TREAD RUBBER PRECURED POLYGOLD 140 MSR 93""')).toBe('POLY GOLD');
    expect(productGrade('TREAD RUBBER HOT POLYCOLD 34*12')).toBe('POLY GOLD');
    expect(productGrade('Tread Rubber Precured Diamond 130 SL 90')).toBe('DIAMOND');
  });

  it('the TRP item group is used when the name says nothing', () => {
    expect(productGrade('220 MXM 128 (MANNA)', 'FG - TRP - Platinum')).toBe('PLATINUM');
  });

  it('no grade, or two, is no grade: never a guess', () => {
    expect(productGrade('BONDING GUM 1KG')).toBeNull();
    expect(productGrade('SILVER PLATINUM MIX 34 12')).toBeNull();
    expect(productGrade('SILVER PLATINUM MIX 34 12', 'FG - TRP - Platinum')).toBeNull();
  });
});

describe('the colour that goes with it', () => {
  it('a grade has its own, gum and solution their family\'s, anything else none', () => {
    expect(productMark('HOT MANNA BLUE 40 14 (PLATINUM)', undefined, 'tread')?.color).toBe('1565C0');
    expect(productMark('BG MANNA 240 04', undefined, 'gum')?.label).toBe('BONDING GUM');
    expect(productMark('VULCANIZING SOLUTION MANNA 30', undefined, 'solution')?.label).toBe('SOLUTION');
    expect(productMark('TYRE RETREADING TOOLS', 'FG', 'tread')).toBeNull();
  });
});
