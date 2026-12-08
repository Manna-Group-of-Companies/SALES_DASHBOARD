/**
 * The production manager's queue: what is in it, how it reads, and its order.
 *
 * Decided 7 December 2026 — every approved order is in the queue, the one to
 * be delivered soonest at the top. See `domain/productionQueue.ts`.
 */

import { describe, expect, it } from 'vitest';
import { inProductionQueue, inQueueView, queueGroups, queueOpen, queueOverdue, queueState, sortQueue, type QueueState } from '../productionQueue';

const APPROVED = 'PO Approved - Ready for SAP';

describe('what the queue holds', () => {
  it('an approved order is in it, whether or not SAP has it yet', () => {
    expect(inProductionQueue({ poStatus: APPROVED })).toBe(true);
  });

  it('an order not yet approved, or rejected, is not', () => {
    expect(inProductionQueue({ poStatus: 'Pending Approval' })).toBe(false);
    expect(inProductionQueue({ poStatus: 'Pending GM Approval' })).toBe(false);
    expect(inProductionQueue({ poStatus: 'Pending Final Approval' })).toBe(false);
    expect(inProductionQueue({ poStatus: 'Rejected' })).toBe(false);
    expect(inProductionQueue({ poStatus: '' })).toBe(false);
    expect(inProductionQueue({})).toBe(false);
  });
});

describe('how an order reads', () => {
  it('before SAP, the approval status decides', () => {
    expect(queueState({ poStatus: 'Pending Approval', sap: {} })).toBe('to_approve');
    expect(queueState({ poStatus: 'Pending GM Approval', sap: {} })).toBe('to_approve');
    expect(queueState({ poStatus: 'Pending Final Approval', sap: {} })).toBe('to_approve');
    expect(queueState({ poStatus: 'No PO Yet', sap: {} })).toBe('to_approve');
    expect(queueState({ poStatus: '', sap: {} })).toBe('to_approve');
    expect(queueState({ poStatus: 'Rejected', sap: {} })).toBe('rejected');
    expect(queueState({ poStatus: APPROVED, sap: {} })).toBe('approved');
  });

  it("an unset link read back as the string 'null' is not a SAP number", () => {
    expect(queueState({ poStatus: APPROVED, sap: { salesOrder: 'null', mtSalesOrder: 'null' } })).toBe('approved');
  });

  it('reads Pushed to SAP once either SAP company has it', () => {
    expect(queueState({ poStatus: APPROVED, sap: { salesOrder: '379', salesOrderStatus: 'bost_Open' } })).toBe('in_sap');
    expect(queueState({ poStatus: APPROVED, sap: { mtSalesOrder: '588' } })).toBe('in_sap');
    // Sent to SAP before approval (18 and 23 Nov 2026): SAP has it, so the floor sees it as in SAP.
    expect(queueState({ poStatus: 'Pending GM Approval', sap: { mtSalesOrder: '578' } })).toBe('in_sap');
  });

  it('a delivery alone is not dispatch — a closed, uninvoiced order still reads Pushed to SAP', () => {
    expect(queueState({ poStatus: APPROVED, sap: { salesOrder: '381', salesOrderStatus: 'bost_Close' } })).toBe('in_sap');
    expect(queueState({ poStatus: APPROVED, sap: { mtSalesOrder: '588', orderStatus: 'Partially Dispatched' } })).toBe(
      'in_sap',
    );
  });

  it('reads Dispatched once the order is invoiced, by either company or by B1iF', () => {
    expect(queueState({ poStatus: APPROVED, sap: { salesOrder: '379', invoice: '5021' } })).toBe('dispatched');
    expect(queueState({ poStatus: APPROVED, sap: { mtSalesOrder: '588', mtInvoice: '77' } })).toBe('dispatched');
    expect(queueState({ poStatus: APPROVED, sap: { mtSalesOrder: '588', orderStatus: 'Dispatched' } })).toBe('dispatched');
  });

  it('reads Cancelled in SAP, whatever else the order carries', () => {
    expect(queueState({ poStatus: APPROVED, sap: { salesOrder: '412', salesOrderStatus: 'bost_Cancelled' } })).toBe(
      'cancelled',
    );
    expect(
      queueState({ poStatus: APPROVED, sap: { salesOrder: '412', salesOrderStatus: 'bost_Cancelled', invoice: '9' } }),
    ).toBe('cancelled');
    expect(queueState({ poStatus: APPROVED, sap: { mtSalesOrder: '588', orderStatus: 'Cancelled' } })).toBe('cancelled');
  });
});

describe('what is still to deliver', () => {
  it('waiting, approved and in-SAP orders are open; the rest are not', () => {
    expect((['to_approve', 'approved', 'in_sap'] as QueueState[]).every(queueOpen)).toBe(true);
    expect((['dispatched', 'cancelled', 'rejected'] as QueueState[]).some(queueOpen)).toBe(false);
  });

  it('the views split the queue', () => {
    expect(inQueueView('to_approve', 'open')).toBe(true);
    expect(inQueueView('dispatched', 'open')).toBe(false);
    expect(inQueueView('dispatched', 'dispatched')).toBe(true);
    expect(inQueueView('rejected', 'closed')).toBe(true);
    expect(inQueueView('cancelled', 'closed')).toBe(true);
    expect(inQueueView('cancelled', 'all')).toBe(true);
  });

  it('overdue is an open order whose delivery day has passed', () => {
    expect(queueOverdue('in_sap', '2026-12-06', '2026-12-07')).toBe(true);
    expect(queueOverdue('in_sap', '2026-12-07', '2026-12-07')).toBe(false);
    expect(queueOverdue('dispatched', '2026-12-01', '2026-12-07')).toBe(false);
    expect(queueOverdue('in_sap', undefined, '2026-12-07')).toBe(false);
    expect(queueOverdue('in_sap', '2026-12-06', '')).toBe(false);
  });
});

describe('the order of the queue', () => {
  const row = (id: string, deliveryDate: string | undefined, state: QueueState, placedOn = '2026-12-01') => ({
    id,
    deliveryDate,
    state,
    placedOn,
  });
  const ids = (rows: { id: string }[]) => rows.map((r) => r.id);

  it('earliest delivery first, not the order they were raised in', () => {
    const rows = [
      row('A', '2026-12-15', 'in_sap', '2026-12-01'),
      row('B', '2026-12-09', 'to_approve', '2026-12-06'),
      row('C', '2026-12-05', 'approved', '2026-12-03'),
    ];
    expect(ids(sortQueue(rows))).toEqual(['C', 'B', 'A']);
  });

  it('orders due the same day go in the order they were raised', () => {
    const rows = [row('B', '2026-12-09', 'in_sap', '2026-12-04'), row('A', '2026-12-09', 'in_sap', '2026-12-02')];
    expect(ids(sortQueue(rows))).toEqual(['A', 'B']);
  });

  it('orders with no delivery date come after the dated ones', () => {
    const rows = [row('A', undefined, 'in_sap'), row('B', '2026-12-20', 'in_sap')];
    expect(ids(sortQueue(rows))).toEqual(['B', 'A']);
  });

  it('finished orders sit below everything still to deliver, latest first', () => {
    const rows = [
      row('D1', '2026-11-20', 'dispatched'),
      row('X', '2026-12-30', 'in_sap'),
      row('D2', '2026-12-02', 'cancelled'),
    ];
    expect(ids(sortQueue(rows))).toEqual(['X', 'D2', 'D1']);
  });
});

describe('the queue under delivery-day headings', () => {
  const row = (id: string, deliveryDate: string | undefined, state: QueueState) => ({
    id,
    deliveryDate,
    state,
    placedOn: '2026-12-01',
  });
  const TODAY = '2026-12-08';

  it('overdue, today, tomorrow, later days, undated, then the finished', () => {
    const groups = queueGroups(
      [
        row('F', '2026-12-09', 'dispatched'),
        row('N', undefined, 'in_sap'),
        row('L', '2026-12-10', 'in_sap'),
        row('T2', '2026-12-08', 'approved'),
        row('O2', '2026-12-05', 'in_sap'),
        row('M', '2026-12-09', 'in_sap'),
        row('O1', '2026-12-01', 'in_sap'),
        row('T1', '2026-12-08', 'in_sap'),
      ],
      TODAY,
    );
    expect(groups.map((g) => [g.title, g.date, g.rows.map((r) => r.id)])).toEqual([
      ['Overdue', '', ['O1', 'O2']],
      ['Today', 'Tue 8 Dec', ['T1', 'T2']],
      ['Tomorrow', 'Wed 9 Dec', ['M']],
      ['Thu 10 Dec', '', ['L']],
      ['No delivery date', '', ['N']],
      ['Dispatched and cancelled', '', ['F']],
    ]);
    expect(groups.map((g) => g.kind)).toEqual(['overdue', 'today', 'day', 'day', 'none', 'finished']);
  });

  it('with the day not yet known, nothing is called overdue or today', () => {
    const groups = queueGroups([row('A', '2026-12-01', 'in_sap'), row('B', '2026-12-08', 'in_sap')], '');
    expect(groups.map((g) => g.title)).toEqual(['Tue 1 Dec', 'Tue 8 Dec']);
  });
});
