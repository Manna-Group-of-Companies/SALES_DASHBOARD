import { describe, expect, it } from 'vitest';
import {
  isNew,
  NEW_FOR_MS,
  noteSeen,
  onPlantBoard,
  plantCounts,
  plantGroups,
  placedTime,
  plantStatus,
  sapNumbers,
  weekTag,
  type PlantOrder,
} from '../plantBoard';
import { PO_STATUS } from '../orderStatus';
import { packsText } from '../accountantView';

const order = (over: Partial<PlantOrder> = {}): PlantOrder => ({
  id: 'SAL-ORD-1',
  customerName: 'Drona Tyres',
  rep: 'Anil',
  route: 'Kottayam',
  placedOn: '2026-12-01',
  deliveryDate: '2026-12-05',
  poStatus: PO_STATUS.approved,
  changedAfterApproval: false,
  lines: [],
  ...over,
});

// Thursday 3 December 2026.
const TODAY = '2026-12-03';

describe('plantStatus', () => {
  it('reads approved-but-not-in-SAP as going to SAP, and a sync error as failed', () => {
    expect(plantStatus(order())).toBe('waiting_sap');
    expect(plantStatus(order({ mtSyncError: 'BP not found' }))).toBe('sap_failed');
  });

  it('is In SAP once either SAP has it, error or not', () => {
    expect(plantStatus(order({ mtSalesOrder: '588' }))).toBe('in_sap');
    expect(plantStatus(order({ sapSalesOrder: '551', sapSyncError: 'old' }))).toBe('in_sap');
  });

  it("takes B1iF's picking states", () => {
    expect(plantStatus(order({ sapSalesOrder: '551', sapOrderStatus: 'Partially Picked' }))).toBe('part_picked');
    expect(plantStatus(order({ sapSalesOrder: '551', sapOrderStatus: 'Picked' }))).toBe('picked');
    expect(plantStatus(order({ sapSalesOrder: '551', sapOrderStatus: 'Partially Dispatched' }))).toBe('part_dispatched');
  });

  it('is Dispatched on any whole-order invoice, and Cancelled above everything', () => {
    expect(plantStatus(order({ sapInvoice: '500' }))).toBe('dispatched');
    expect(plantStatus(order({ mtInvoice: '9565' }))).toBe('dispatched');
    expect(plantStatus(order({ sapOrderStatus: 'Dispatched' }))).toBe('dispatched');
    expect(plantStatus(order({ sapInvoice: '500', sapSalesOrderStatus: 'bost_Cancelled' }))).toBe('cancelled');
    expect(plantStatus(order({ sapOrderStatus: 'Cancelled' }))).toBe('cancelled');
  });

  it('does not take the string "null" for a SAP number', () => {
    expect(plantStatus(order({ mtSalesOrder: 'null' }))).toBe('waiting_sap');
    expect(sapNumbers({ mtSalesOrder: 'null', sapSalesOrder: '551' })).toBe('HT 551');
  });
});

describe('onPlantBoard', () => {
  it('shows approved orders only', () => {
    expect(onPlantBoard(order(), TODAY)).toBe(true);
    for (const s of [PO_STATUS.pending, PO_STATUS.pendingGm, PO_STATUS.finalApproval, PO_STATUS.rejected, '']) {
      // An order SAP was sent before approval is still not approved.
      expect(onPlantBoard(order({ poStatus: s, mtSalesOrder: '600' }), TODAY)).toBe(false);
    }
  });

  it('keeps open orders whatever their date, finished ones only while their day is ahead', () => {
    expect(onPlantBoard(order({ deliveryDate: '2026-11-20' }), TODAY)).toBe(true);
    expect(onPlantBoard(order({ deliveryDate: undefined }), TODAY)).toBe(true);
    expect(onPlantBoard(order({ sapInvoice: '1', deliveryDate: TODAY }), TODAY)).toBe(true);
    expect(onPlantBoard(order({ sapInvoice: '1', deliveryDate: '2026-12-02' }), TODAY)).toBe(false);
    expect(onPlantBoard(order({ sapInvoice: '1', deliveryDate: undefined }), TODAY)).toBe(false);
  });
});

describe('plantGroups', () => {
  it('groups by delivery day: overdue first, then each day, then no date', () => {
    const groups = plantGroups(
      [
        order({ id: 'A', deliveryDate: '2026-12-08' }),
        order({ id: 'B', deliveryDate: TODAY }),
        order({ id: 'C', deliveryDate: '2026-12-01' }),
        order({ id: 'D', deliveryDate: undefined }),
        order({ id: 'E', deliveryDate: '2026-12-04' }),
        order({ id: 'F', deliveryDate: '2026-11-28' }),
      ],
      TODAY,
    );
    expect(groups.map((g) => g.title)).toEqual(['Overdue', 'Today', 'Tomorrow', 'Tue 8 Dec', 'No delivery date']);
    // Oldest overdue first.
    expect(groups[0].orders.map((x) => x.order.id)).toEqual(['F', 'C']);
    expect(groups[3].week).toBe('Next week');
    expect(groups[1].date).toBe('Thu 3 Dec');
  });

  it('puts an order booked today for next week under next week', () => {
    const groups = plantGroups([order({ placedOn: TODAY, deliveryDate: '2026-12-10' })], TODAY);
    expect(groups).toHaveLength(1);
    expect(groups[0].key).toBe('2026-12-10');
    expect(groups[0].week).toBe('Next week');
  });

  it('lists open orders before finished ones, newest arrival first', () => {
    const groups = plantGroups(
      [
        order({ id: 'done', deliveryDate: TODAY, sapInvoice: '1' }),
        order({ id: 'old', deliveryDate: TODAY }),
        order({ id: 'fresh', deliveryDate: TODAY }),
      ],
      TODAY,
      { old: 100, fresh: 200, done: 300 },
    );
    expect(groups[0].orders.map((x) => x.order.id)).toEqual(['fresh', 'old', 'done']);
    expect(groups[0].open).toBe(2);
  });
});

describe('weekTag', () => {
  it('uses Monday-to-Sunday weeks', () => {
    expect(weekTag('2026-12-06', TODAY)).toBe('This week'); // Sunday
    expect(weekTag('2026-12-07', TODAY)).toBe('Next week'); // Monday
    expect(weekTag('2026-12-13', TODAY)).toBe('Next week');
    expect(weekTag('2026-12-14', TODAY)).toBe('');
  });
});

describe('noteSeen / isNew', () => {
  const now = 1_000_000_000_000;

  it('on a first load marks only orders booked today as new, and reports no arrivals', () => {
    const { seen, arrived } = noteSeen(
      {},
      [order({ id: 'A', placedOn: TODAY }), order({ id: 'B', placedOn: '2026-11-30' })],
      now,
      TODAY,
      true,
    );
    expect(arrived).toEqual([]);
    expect(isNew('A', seen, now)).toBe(true);
    expect(isNew('B', seen, now)).toBe(false);
  });

  it('afterwards marks anything not seen before as arrived, keeps old times, forgets what left', () => {
    const { seen, arrived } = noteSeen({ A: now - 10, gone: now - 10 }, [order({ id: 'A' }), order({ id: 'C' })], now, TODAY, false);
    expect(arrived).toEqual(['C']);
    expect(seen).toEqual({ A: now - 10, C: now });
    expect(isNew('C', seen, now + NEW_FOR_MS - 1)).toBe(true);
    expect(isNew('C', seen, now + NEW_FOR_MS)).toBe(false);
  });

  it('counts open orders by when they are due', () => {
    const groups = plantGroups(
      [
        order({ id: 'o', deliveryDate: '2026-12-01' }),
        order({ id: 't', deliveryDate: TODAY }),
        order({ id: 'd', deliveryDate: TODAY, sapInvoice: '1' }),
        order({ id: 'n', deliveryDate: '2026-12-09' }),
      ],
      TODAY,
    );
    const c = plantCounts(groups, { n: now }, now, TODAY);
    expect(c).toEqual({ fresh: 1, overdue: 1, dueToday: 1, dueTomorrow: 0, thisWeek: 1, nextWeek: 1 });
  });
});

describe('packsText', () => {
  it('reads tread rolls, gum boxes, solution cans, and nothing for hot rubber by the kilo', () => {
    expect(packsText({ rolls: 4, qty: 4, category: 'PCTR' }, 120)).toBe('4 rolls');
    expect(packsText({ rolls: 600, qty: 600, category: 'CTR' }, 600)).toBe('');
    expect(packsText({ rolls: 6, qty: 6, category: 'Vulcanizing Solution' }, 30)).toBe('6 cans');
  });
});

describe('placedTime', () => {
  it('reads the time as the site wrote it, in 12-hour form', () => {
    expect(placedTime('2026-12-15 10:28:31.123456')).toBe('10:28 am');
    expect(placedTime('2026-12-15 18:05:00')).toBe('6:05 pm');
  });

  it('calls midnight and noon 12, never 0', () => {
    expect(placedTime('2026-12-15 00:07:00')).toBe('12:07 am');
    expect(placedTime('2026-12-15 12:30:00')).toBe('12:30 pm');
  });

  it('shows nothing rather than a made-up time when there is none', () => {
    expect(placedTime(undefined)).toBe('');
    expect(placedTime('')).toBe('');
    expect(placedTime('2026-12-15')).toBe('');
  });
});
