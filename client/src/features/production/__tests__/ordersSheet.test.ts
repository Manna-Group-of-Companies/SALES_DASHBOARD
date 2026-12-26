/**
 * Production's order sheet, checked on the file itself: built, then read back
 * the way Excel would.
 */
import { describe, expect, it } from 'vitest';
import * as XLSX from 'xlsx';
import type { PlantLine, PlantOrder } from '@/domain/plantBoard';
import { buildWorkbook, columnName, plainSheet, workbookParts } from '@/features/reports/styledWorkbook';
import { ordersSheet, type OrdersSheetInput } from '../ordersSheet';

const line = (over: Partial<PlantLine>): PlantLine => ({
  itemCode: 'PMD03504002',
  itemName: 'PCTR MANNA DOUBLE BLUE BDY 220 130 (BLACK PEARL)',
  family: 'tread',
  rolls: 1,
  looseBelts: 0,
  packs: '1 roll',
  weight: 23.2,
  unit: 'kg',
  ...over,
});

const order = (over: Partial<PlantOrder>): PlantOrder => ({
  id: 'SAL-ORD-2026-00241',
  customerName: 'Royal Tyres',
  rep: '',
  route: '',
  placedOn: '2026-12-26',
  poStatus: 'PO Approved - Ready for SAP',
  changedAfterApproval: false,
  lines: [line({})],
  ...over,
});

const input = (over: Partial<OrdersSheetInput>): OrdersSheetInput => ({
  name: 'Orders 2026-12-26',
  orders: [order({})],
  belts: new Map([['PMD03504002', { beltsPerRoll: 2, weightPerBelt: 11.6 }]]),
  stock: new Map([['PMD03504002', '3 rolls + 1 belt']]),
  warning: () => '',
  ...over,
});

const values = (i: OrdersSheetInput) => ordersSheet(i).rows.map((r) => r.cells.map((c) => c.value ?? null));

describe("production's order sheet", () => {
  it('has the format the user drew: headings, a band per order, its items under it', () => {
    expect(values(input({}))).toEqual([
      ['Item No.', 'Item Description', 'No of Rolls', 'No of Belt', 'Weight Per Belt', 'Quantity', 'Stock'],
      ['SAL-ORD-2026-00241 - Royal Tyres'],
      ['PMD03504002', 'PCTR MANNA DOUBLE BLUE BDY 220 130 (BLACK PEARL)', 1, 2, 11.6, 23.2, '3 rolls + 1 belt'],
    ]);
  });

  it('lists the items A to Z, sizes in number order', () => {
    const names = ['VULCANIZING SOLUTION MANNA 30', 'HOT VERDO 110 14', 'HOT VERDO 40 14'];
    const rows = values(input({ orders: [order({ lines: names.map((itemName) => line({ itemName })) })] }));
    expect(rows.slice(2).map((r) => r[1])).toEqual(['HOT VERDO 40 14', 'HOT VERDO 110 14', 'VULCANIZING SOLUTION MANNA 30']);
  });

  it('colours each item by its TRP grade, and leaves one with no grade white', () => {
    const fills = (itemName: string, family: PlantLine['family'] = 'tread') =>
      ordersSheet(input({ orders: [order({ lines: [line({ itemName, family })] })] })).rows[2]!.cells.slice(0, 2).map((c) => c.style?.fill);
    expect(fills('HOT MANNA BLUE 40 14 (PLATINUM)')).toEqual(['1565C0', 'CFE2F7']);
    expect(fills('PCTR VERDO DR 145 93 (POLY GOLD)')).toEqual(['C79100', 'FFEBB0']);
    expect(fills('BG MANNA 240 04', 'gum')).toEqual(['795548', 'EBDDD6']);
    expect(fills('HOT MANNA BLUE TRACTOR 40 14')).toEqual([undefined, undefined]);
  });

  it('counts belts from the item master, and loose belts with them', () => {
    const row = (l: Partial<PlantLine>, belts = input({}).belts) => values(input({ belts, orders: [order({ lines: [line(l)] })] }))[2]!;
    expect(row({ rolls: 3, looseBelts: 1 }).slice(2, 5)).toEqual([3, 7, 11.6]);
    expect(row({ rolls: null, looseBelts: 1 }).slice(2, 5)).toEqual([null, 1, 11.6]);
    // Hot rubber: no belts in the master, so blank, not 0.
    expect(row({ itemCode: 'HMD001340' }).slice(2, 5)).toEqual([1, null, null]);
    expect(row({ family: 'solution', rolls: null, unit: 'L', weight: 60 }).slice(2, 6)).toEqual([null, null, null, 60]);
  });

  it('says what could not be read rather than leaving a blank', () => {
    expect(values(input({ belts: null, stock: null }))[2]!.slice(3)).toEqual(['not read', 'not read', 23.2, 'not read']);
    expect(values(input({ orders: [order({ lines: null })] }))).toHaveLength(2);
    expect(values(input({ orders: [order({ lines: null })] }))[1]).toEqual(['SAL-ORD-2026-00241 - Royal Tyres (items not read)']);
  });

  it('marks an order that is not approved', () => {
    expect(values(input({ warning: () => 'Rejected' }))[1]).toEqual(['SAL-ORD-2026-00241 - Royal Tyres (Rejected)']);
  });
});

describe('the file', () => {
  it('opens, with both tabs, the merged band and the numbers as numbers', async () => {
    const bytes = await buildWorkbook([ordersSheet(input({})), plainSheet('Details', [{ Order: 'A', Kg: 1.5 }, { Order: 'B', Note: 'x' }])]);
    const wb = XLSX.read(bytes, { cellStyles: true });
    expect(wb.SheetNames).toEqual(['Orders 2026-12-26', 'Details']);
    const ws = wb.Sheets['Orders 2026-12-26']!;
    expect(ws['!merges']).toEqual([{ s: { r: 1, c: 0 }, e: { r: 1, c: 6 } }]);
    expect(ws.F3).toMatchObject({ t: 'n', v: 23.2 });
    expect(ws.A3.s.fgColor.rgb).toBe('212121');
    expect(XLSX.utils.sheet_to_json(wb.Sheets.Details!, { header: 1 })).toEqual([['Order', 'Kg', 'Note'], ['A', 1.5], ['B', , 'x']]);
  });

  it('takes any customer name: symbols, a leading "=", a control character', async () => {
    const customerName = '=A&B <Tyres> "Ltd"\u0007';
    const wb = XLSX.read(await buildWorkbook([ordersSheet(input({ orders: [order({ customerName })] }))]));
    const cell = wb.Sheets[wb.SheetNames[0]!]!.A2;
    expect(cell.v).toBe('SAL-ORD-2026-00241 - =A&B <Tyres> "Ltd"');
    expect(cell.f).toBeUndefined();
  });

  it('cleans a tab name Excel would refuse', () => {
    const xml = workbookParts([plainSheet("a/b:c [2026] 'and a very long name indeed'", [{ A: 1 }])])['xl/workbook.xml']!;
    expect(/<sheet name="([^"]*)"/.exec(xml)![1]).toBe("a-b-c -2026- 'and a very long n");
  });

  it('names columns past Z', () => {
    expect([0, 25, 26, 51, 52].map(columnName)).toEqual(['A', 'Z', 'AA', 'AZ', 'BA']);
  });
});
