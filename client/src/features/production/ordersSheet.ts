/**
 * Production's order sheet, in the user's own format (26 Dec 2026, "Excel
 * Sales App Format.xlsx"): a band with each order's number and customer, its
 * items A to Z under it, and columns for rolls, belts, weight per belt,
 * quantity and stock.
 *
 * Each item row is coloured by its TRP grade - Black Pearl, Platinum, Poly
 * Gold, and so on, from `productGrade` - with the grade's full colour on the
 * item number and a light tint of it across the row, so the sheet still reads
 * when printed. An item with no grade stays white.
 */

import type { PlantLine, PlantOrder } from '@/domain/plantBoard';
import { productMark } from '@/domain/productGrade';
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
const BAND: CellStyle = { font: 'Cascadia Mono', size: 14, align: 'left', border: true };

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

/** How many belts a line comes to, and what one weighs; blank for rubber not made in belts. */
function beltCells(l: PlantLine, belts: OrdersSheetInput['belts']): [string | number | null, string | number | null] {
  if (l.family !== 'tread') return [null, null];
  if (!belts) return [NOT_READ, NOT_READ];
  const facts = belts.get(l.itemCode);
  if (!facts?.beltsPerRoll) return [null, null];
  const count = (l.rolls ?? 0) * facts.beltsPerRoll + l.looseBelts;
  return [count > 0 ? round2(count) : null, facts.weightPerBelt === null ? null : round2(facts.weightPerBelt)];
}

function itemRow(l: PlantLine, belts: OrdersSheetInput['belts'], stock: OrdersSheetInput['stock']): StyledRow {
  const mark = productMark(l.itemName, l.itemGroup, l.family);
  const cell: CellStyle = { size: 14, border: true, fill: mark?.tint };
  const centred: CellStyle = { ...cell, align: 'center' };
  const [beltCount, beltWeight] = beltCells(l, belts);
  return {
    height: 18,
    cells: [
      { value: l.itemCode, style: mark ? { ...cell, fill: mark.color, color: 'FFFFFF', bold: true } : cell },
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
  for (const o of orders) {
    const note = o.lines === null ? 'items not read' : warning(o);
    rows.push({
      height: 19.8,
      band: true,
      cells: [{ value: `${o.id} - ${o.customerName}${note ? ` (${note})` : ''}`, style: BAND }],
    });
    const lines = [...(o.lines ?? [])].sort((a, b) => a.itemName.localeCompare(b.itemName, 'en', { numeric: true }));
    for (const l of lines) rows.push(itemRow(l, belts, stock));
  }
  // At 14 point a name needs about 1.3 of a column's characters each.
  const longest = Math.max(0, ...orders.flatMap((o) => (o.lines ?? []).map((l) => l.itemName.length)));
  const widths = COLUMNS.map((c, i) => (i === 1 ? Math.max(c.width, Math.ceil(longest * 1.3)) : c.width));
  return { name, widths, rows, headerRow: true, fitWidth: 'portrait' };
}
