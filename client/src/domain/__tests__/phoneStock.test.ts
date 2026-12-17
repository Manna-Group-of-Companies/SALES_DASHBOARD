/**
 * The "App Stock" page (17 Dec 2026): the website shows the items and stock a
 * Manna Treads rep's phone shows, no more and no fewer. The phone's side is
 * `Api.getMinimumStockDetailed` with `Api.getItems` and `shownAsRollsAndBelts`
 * in app/; these pin the same three cuts.
 */

import { describe, expect, it } from 'vitest';
import type { MinStockLine } from '../types';
import { asOnThePhone, sellsInUnit } from '../stockView';

const line = (itemCode: string, weightsKnown = true): MinStockLine =>
  ({
    itemCode,
    itemName: itemCode,
    itemGroup: '',
    kg: 100,
    uom: 'Kg',
    availableRolls: 2,
    availableBelts: 0,
    beltsPerRoll: 8,
    weightsKnown,
  }) as MinStockLine;

describe('the app stock list', () => {
  it('keeps an enabled sales item sold by Manna Treads', () => {
    const out = asOnThePhone([line('A')], new Map([['A', '|Manna Treads|']]));
    expect(out.map((l) => l.itemCode)).toEqual(['A']);
  });

  it('drops a warehouse row whose item is not in the phone catalogue, such as a hidden BG EXPORT item', () => {
    expect(asOnThePhone([line('BME2401002')], new Map())).toEqual([]);
  });

  it('drops an item sold only by another unit', () => {
    expect(asOnThePhone([line('R')], new Map([['R', '|Manna Tyre Retreads|']]))).toEqual([]);
  });

  it('keeps an item with no units recorded, as the phone does', () => {
    expect(asOnThePhone([line('A')], new Map([['A', null]]))).toHaveLength(1);
    expect(asOnThePhone([line('A')], new Map([['A', 'null']]))).toHaveLength(1);
  });

  it('drops an item read in kilograms only, whoever is looking', () => {
    expect(asOnThePhone([line('K', false)], new Map([['K', '']]))).toEqual([]);
  });

  it('matches the unit without regard to case, and only as a whole unit', () => {
    expect(sellsInUnit('|manna treads|', 'Manna Treads')).toBe(true);
    expect(sellsInUnit('|Manna Treads UAE|', 'Manna Treads')).toBe(false);
  });
});
