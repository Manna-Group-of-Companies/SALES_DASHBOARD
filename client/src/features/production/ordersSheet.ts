/**
 * Production's order sheet, in the user's own format (26 Dec 2026, "Excel
 * Sales App Format.xlsx"): a band with each order's number and customer, its
 * items A to Z under it, and columns for rolls, belts, weight per belt,
 * quantity and stock.
 *
 * A whole order, band and items, is in its sales rep's light colour, from
 * `repColours`. The items were coloured by TRP grade for a few hours; the user
 * chose the rep's colour alone (26 Dec 2026). The band ends with the rep's
 * name, so a black-and-white print still says whose it is.
 */

import type { PlantLine, PlantOrder } from '@/domain/plantBoard';
import { repColours } from '@/domain/repColour';
import type { BeltFacts } from '@/api/client';
import type { CellStyle, StyledRow, StyledSheet } from '@/features/reports/styledWorkbook';

const COLUMNS: { title: string; width: number }[] = [
  { title: 'Item No.', width: 19.8 },
  { title: 'Item Description', width: 71.4 },
  { title: 'No of Rolls', width: 14.7 },
  { title: 'No of Belt', width: 14.7 },
  { title: 'Weight Per Belt', width: 14.7 },
  { title: 'Quantity', width: 14.7 },
  { title: 'Stock', width: 24 },
];

const HEADER: CellStyle = { size: 14, bold: true, align: 'center', wrap: true, border: true };
const BAND: CellStyle = { font: 'Cascadia Mono', size: 14, bold: true, align: 'left', border: true };

/** Shown where a read failed, so a gap is not taken for "none". */
const NOT_READ = 'not read';

const round2 = (n: number) => Math.round(n * 100) / 100;

export interface OrdersSheetInput {
  name: string;
  orders: PlantOrder[];
  /** Belts per roll and weight per belt by item code; null when they could not be read. */
  belts: ReadonlyMap<string, BeltFacts> | null;
  /** Stock in words by item code, as the Stock page says it; null when it could not be read. */
  stock: ReadonlyMap<string, string> | null;
  /**
   * What to say beside an order the floor should not make as it stands
   * ("Rejected", "Pending approval"); '' for an approved one.
   */
  warning: (o: PlantOrder) => string;
}

/** Hot rubber, gum and solution are not made in belts. */
const NO_BELTS = '-';
/** A precured item nobody has given a belt count, in the master or its code. */
const NOT_SET = 'not set';

/**
 * Belts per roll as SAP's precured codes carry it: the last two digits, so
 * PMB02511002 is 2 and PMD00810004 is 4. Checked on 26 Dec 2026 against every
 * item with such a code and a belt count: 826 of 826 agree. Used only where
 * the item master is empty (21 items that day). The old I-xxxxx codes say
 * nothing, and give null.
 */
export function beltsFromCode(code: string): number | null {
  const m = /^P[A-Z]{1,2}\d+(\d{2})$/.exec(code.trim());
  return m && code.trim().length === 11 ? Number(m[1]) || null : null;
}

/**
 * How many belts a line comes to, and what one weighs. The user wants the
 * belts on every line (26 Dec 2026), so no cell here is ever blank: a line
 * with no count says why.
 */
function beltCells(l: PlantLine, belts: OrdersSheetInput['belts']): [string | number, string | number] {
  const facts = belts?.get(l.itemCode);
  const perRoll = facts?.beltsPerRoll || beltsFromCode(l.itemCode);
  if (l.family !== 'tread') return [NO_BELTS, NO_BELTS];
  if (!perRoll) {
    if (!belts) return [NOT_READ, NOT_READ];
    const why = /\b(PCTR|PRECURED)\b/i.test(l.itemName) ? NOT_SET : NO_BELTS;
    return [why, why];
  }
  const count = (l.rolls ?? 0) * perRoll + l.looseBelts;
  if (count <= 0) return [NOT_SET, NOT_SET];
  // The master's weight of a belt, else this line's own kilos over its belts.
  return [round2(count), round2(facts?.weightPerBelt ?? l.weight / count)];
}

function itemRow(l: PlantLine, belts: OrdersSheetInput['belts'], stock: OrdersSheetInput['stock'], fill?: string): StyledRow {
  const cell: CellStyle = { size: 14, border: true, fill };
  const centred: CellStyle = { ...cell, align: 'center' };
  const [beltCount, beltWeight] = beltCells(l, belts);
  return {
    height: 18,
    cells: [
      { value: l.itemCode, style: cell },
      { value: l.itemName, style: cell },
      { value: l.rolls, style: centred },
      { value: beltCount, style: centred },
      { value: beltWeight, style: centred },
      { value: round2(l.weight), style: { ...cell, align: 'right' } },
      { value: stock ? stock.get(l.itemCode) : NOT_READ, style: centred },
    ],
  };
}

export function ordersSheet({ name, orders, belts, stock, warning }: OrdersSheetInput): StyledSheet {
  const rows: StyledRow[] = [{ height: 35.4, cells: COLUMNS.map((c) => ({ value: c.title, style: HEADER })) }];
  const colours = repColours(orders.map((o) => o.rep));
  for (const o of orders) {
    const rep = o.rep.trim();
    const fill = colours.get(rep);
    const note = o.lines === null ? 'items not read' : warning(o);
    rows.push({
      height: 19.8,
      band: true,
      cells: [{ value: `${o.id} - ${o.customerName}${note ? ` (${note})` : ''}${rep ? ` · Rep: ${rep}` : ''}`, style: { ...BAND, fill } }],
    });
    const lines = [...(o.lines ?? [])].sort((a, b) => a.itemName.localeCompare(b.itemName, 'en', { numeric: true }));
    for (const l of lines) rows.push(itemRow(l, belts, stock, fill));
  }
  // At 14 point a name needs about 1.3 of a column's characters each.
  const longest = Math.max(0, ...orders.flatMap((o) => (o.lines ?? []).map((l) => l.itemName.length)));
  const widths = COLUMNS.map((c, i) => (i === 1 ? Math.max(c.width, Math.ceil(longest * 1.3)) : c.width));
  return { name, widths, rows, headerRow: true, fitWidth: 'portrait' };
}
