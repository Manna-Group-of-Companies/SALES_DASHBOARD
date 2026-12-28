/**
 * Production's order sheet, checked on the file itself: built, then read back
 * the way Excel would.
 */
import { inflateRawSync } from 'node:zlib';
import { describe, expect, it } from 'vitest';
import * as XLSX from 'xlsx';
import type { PlantLine, PlantOrder } from '@/domain/plantBoard';
import { buildWorkbook, columnName, plainSheet, workbookParts } from '@/features/reports/styledWorkbook';
import { crc32 } from '@/features/reports/zip';
import { beltsFromCode, ordersSheet, type OrdersSheetInput } from '../ordersSheet';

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

  it("puts a whole order, heading and items, in its rep's light colour, with the rep's name", () => {
    const lines = [line({}), line({ itemName: 'HOT MANNA BLUE 40 14 (PLATINUM)' }), line({ itemName: 'BG MANNA 240 04', family: 'gum' })];
    const orders = ['Amjad Pr', 'Jaimon D', 'Amjad Pr', ''].map((rep) => order({ rep, lines }));
    const rows = ordersSheet(input({ orders })).rows.slice(1);
    const fillsOf = (i: number) => [...new Set(rows.slice(i * 4, i * 4 + 4).flatMap((r) => r.cells.map((c) => c.style?.fill)))];
    expect([0, 1, 2, 3].map(fillsOf)).toEqual([['FFD9B3'], ['FAD1E0'], ['FFD9B3'], [undefined]]);
    expect(rows[0]!.cells[0]!.value).toBe('SAL-ORD-2026-00241 - Royal Tyres · Rep: Amjad Pr');
    expect(rows[12]!.cells[0]!.value).toBe('SAL-ORD-2026-00241 - Royal Tyres');
    const rejected = values(input({ orders: [order({ rep: 'Jaimon D' })], warning: () => 'Rejected' }));
    expect(rejected[1]).toEqual(['SAL-ORD-2026-00241 - Royal Tyres (Rejected) · Rep: Jaimon D']);
  });

  it('counts belts from the item master, and loose belts with them', () => {
    const row = (l: Partial<PlantLine>, belts = input({}).belts) => values(input({ belts, orders: [order({ lines: [line(l)] })] }))[2]!;
    expect(row({ rolls: 3, looseBelts: 1 }).slice(2, 5)).toEqual([3, 7, 11.6]);
    expect(row({ rolls: null, looseBelts: 1 }).slice(2, 5)).toEqual([null, 1, 11.6]);
  });

  it('shows No of Belt on every line: from the code when the master is empty, else why there is none', () => {
    const none = new Map([['PMD00204004', { beltsPerRoll: 0, weightPerBelt: null }]]);
    const row = (l: Partial<PlantLine>, belts: OrdersSheetInput['belts'] = none) =>
      values(input({ belts, orders: [order({ lines: [line(l)] })] }))[2]!.slice(3, 5);
    expect(row({ itemCode: 'PMD00204004', rolls: 2, weight: 48 })).toEqual([8, 6]);
    expect(row({ itemCode: 'PMD00204004', rolls: 2, weight: 48 }, null)).toEqual([8, 6]);
    expect(row({ itemCode: 'I-10067', itemName: 'TREAD RUBBER PRECURED BLACK PEARL 156 AJAX 99' })).toEqual(['not set', 'not set']);
    expect(row({ itemCode: 'HMD001340', itemName: 'HOT MANNA DOUBLE BLUE 60 20 (BLACK PEARL)' })).toEqual(['-', '-']);
    expect(row({ itemCode: 'SM030001', family: 'solution', rolls: null, unit: 'L', weight: 60 })).toEqual(['-', '-']);
  });

  it('reads belts per roll off a precured code only', () => {
    expect(['PMB02511002', 'PMD02001003', 'PV001100004', 'PMD01003008', 'PMD01003010'].map(beltsFromCode)).toEqual([2, 3, 4, 8, 10]);
    expect(['I-11671', 'HMD001340', 'HMBT01005', 'SM030001', 'BM02400504', ''].map(beltsFromCode)).toEqual([null, null, null, null, null, null]);
  });

  it('says what could not be read rather than leaving a blank', () => {
    const old = input({ belts: null, stock: null, orders: [order({ lines: [line({ itemCode: 'I-11671' })] })] });
    expect(values(old)[2]!.slice(3)).toEqual(['not read', 'not read', 23.2, 'not read']);
    expect(values(input({ orders: [order({ lines: null })] }))).toHaveLength(2);
    expect(values(input({ orders: [order({ lines: null })] }))[1]).toEqual(['SAL-ORD-2026-00241 - Royal Tyres (items not read)']);
  });

  it('marks an order that is not approved', () => {
    expect(values(input({ warning: () => 'Rejected' }))[1]).toEqual(['SAL-ORD-2026-00241 - Royal Tyres (Rejected)']);
  });
});

describe('the file', () => {
  it('opens, with both tabs, the merged band and the numbers as numbers', async () => {
    const bytes = await buildWorkbook([ordersSheet(input({ orders: [order({ rep: 'Amjad Pr' })] })), plainSheet('Details', [{ Order: 'A', Kg: 1.5 }, { Order: 'B', Note: 'x' }])]);
    const wb = XLSX.read(bytes, { cellStyles: true });
    expect(wb.SheetNames).toEqual(['Orders 2026-12-26', 'Details']);
    const ws = wb.Sheets['Orders 2026-12-26']!;
    expect(ws['!merges']).toEqual([{ s: { r: 1, c: 0 }, e: { r: 1, c: 6 } }]);
    expect(ws.F3).toMatchObject({ t: 'n', v: 23.2 });
    expect(ws.A3.s.fgColor.rgb).toBe('FFD9B3');
    expect(XLSX.utils.sheet_to_json(wb.Sheets.Details!, { header: 1 })).toEqual([['Order', 'Kg', 'Note'], ['A', 1.5], ['B', , 'x']]);
  });

  it('is packed as Excel packs one: content types first, real dates, sound contents', async () => {
    const when = new Date(2026, 11, 26, 18, 30, 10);
    const bytes = await buildWorkbook([ordersSheet(input({}))], when);
    const view = new DataView(bytes.buffer);
    const seen: string[] = [];
    let at = 0;
    while (view.getUint32(at, true) === 0x04034b50) {
      const [size, nameLength] = [view.getUint32(at + 18, true), view.getUint16(at + 26, true)];
      const name = new TextDecoder().decode(bytes.slice(at + 30, at + 30 + nameLength));
      const body = bytes.slice(at + 30 + nameLength, at + 30 + nameLength + size);
      const date = view.getUint16(at + 12, true);
      expect([date >> 9, (date >> 5) & 15, date & 31], name).toEqual([46, 12, 26]);
      const data = new Uint8Array(inflateRawSync(body));
      expect(view.getUint32(at + 14, true), name).toBe(crc32(data));
      expect(view.getUint32(at + 22, true), name).toBe(data.length);
      seen.push(name);
      at += 30 + nameLength + size;
    }
    expect(seen).toEqual([
      '[Content_Types].xml', '_rels/.rels', 'xl/workbook.xml', 'xl/_rels/workbook.xml.rels', 'xl/worksheets/sheet1.xml',
      'xl/styles.xml', 'xl/sharedStrings.xml', 'docProps/core.xml', 'docProps/app.xml',
    ]);
    expect(crc32(new TextEncoder().encode('123456789'))).toBe(0xcbf43926);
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
