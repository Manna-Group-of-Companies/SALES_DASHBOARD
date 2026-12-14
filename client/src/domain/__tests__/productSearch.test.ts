/**
 * Every product search box, held to `shared/fixtures/product_search.json`
 * (app/test/product_search_test.dart reads the same cases). 12 Dec 2026, the
 * user: whatever product is searched, however it is typed, it must come up.
 */

import { describe, expect, it } from 'vitest';
import fixture from '../../../../shared/fixtures/product_search.json';
import { SEARCH_PINS, SEARCH_SHORT_FORMS, bestSearchMatches, searchPastFilters } from '../productSearch';

type Item = { code: string; name: string };
const catalogue: Item[] = fixture.catalogue;
const codes = (xs: Item[]) => xs.map((x) => x.code);

describe('shared/fixtures/product_search.json', () => {
  it('the short forms are the ones the phone knows', () => {
    expect(SEARCH_SHORT_FORMS).toEqual(fixture.short_forms);
  });

  for (const c of fixture.cases) {
    it(`"${c.query}": ${c.why}`, () => {
      expect(codes(bestSearchMatches(c.query, catalogue, (i) => i.name, (i) => i.code))).toEqual(c.shown);
    });
  }

  // 14 Dec 2026, the user: "pm" should bring up the PM item ordered most.
  const counts: Record<string, number> = fixture.most_ordered_first.counts;
  for (const c of fixture.most_ordered_first.cases) {
    it(`most ordered first, "${c.query}": ${c.why}`, () => {
      const shown = bestSearchMatches(c.query, catalogue, (i) => i.name, (i) => i.code, (i) => counts[i.code] ?? 0);
      expect(codes(shown)).toEqual(c.shown);
    });
  }

  // 14 Dec 2026, the user: "pm" must bring up PM 210 130 first.
  it('the pins are the ones the phone knows', () => {
    expect(SEARCH_PINS).toEqual(fixture.pinned_first.pins);
  });
  const pinCounts: Record<string, number> = fixture.pinned_first.counts;
  for (const c of fixture.pinned_first.cases) {
    it(`pinned first, "${c.query}": ${c.why}`, () => {
      const shown = bestSearchMatches(c.query, fixture.pinned_first.catalogue, (i) => i.name, (i) => i.code, (i) => pinCounts[i.code] ?? 0);
      expect(codes(shown)).toEqual(c.shown);
    });
  }
});

describe('a search the filters leave nothing', () => {
  const gum = catalogue.filter((i) => i.name.includes('GUM'));
  const find = (q: string, filtered: Item[]) => searchPastFilters(q, catalogue, filtered, (i) => i.name, (i) => i.code);

  it('searches everything instead, and says so', () => {
    expect(find('bp 130', gum)).toEqual({ items: [catalogue[5]], pastFilters: true });
  });

  it('stays inside the filters when they hold a match', () => {
    expect(find('gum', gum)).toEqual({ items: gum, pastFilters: false });
  });

  it('still finds nothing for something in no name', () => {
    expect(find('zzz', gum)).toEqual({ items: [], pastFilters: false });
  });
});
