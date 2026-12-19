import { describe, expect, it } from 'vitest';
import { orderApprovals, ownerName, stampDay, type VersionEntry } from '../orderApprovals';
import { PO_STATUS } from '../orderStatus';

const v = (creation: string, owner: string, changed: unknown[][]): VersionEntry => ({
  creation,
  owner,
  // As Frappe stores it: a JSON string.
  data: JSON.stringify({ added: [], changed, removed: [], row_changed: [] }),
});
const po = (from: string, to: string) => ['custom_po_status', from, to];
const names = (o: string) => ({ 'mgr@manna.test': 'Sales Manager', 'gm@manna.test': 'General Manager' })[o] ?? o;

describe('orderApprovals', () => {
  it("a manager's own approval: their save's time and name, no GM", () => {
    const a = orderApprovals(
      { poStatus: PO_STATUS.approved },
      [
        // Newest first, as get_docinfo returns them.
        v('2026-12-19 11:20:00.1', 'Administrator', [['custom_mt_sales_order', null, '679']]),
        v('2026-12-19 11:06:12.5', 'mgr@manna.test', [po(PO_STATUS.pending, PO_STATUS.approved), ['custom_rate_approved', 0, 1]]),
      ],
      names,
    );
    expect(a.manager).toEqual({ at: '2026-12-19 11:06:12.5', by: 'Sales Manager', kind: 'approved' });
    expect(a.gm).toBeNull();
    expect(a.managerUnknown).toBeUndefined();
  });

  it('the latest approval stands when the order was approved twice', () => {
    const a = orderApprovals(
      { poStatus: PO_STATUS.approved },
      [
        v('2026-12-19 10:00:00', 'mgr@manna.test', [po(PO_STATUS.pending, PO_STATUS.approved)]),
        v('2026-12-19 12:00:00', 'rep@manna.test', [po(PO_STATUS.approved, PO_STATUS.pending)]),
        v('2026-12-20 09:15:00', 'mgr@manna.test', [po(PO_STATUS.pending, PO_STATUS.approved)]),
      ],
      names,
    );
    expect(a.manager?.at).toBe('2026-12-20 09:15:00');
  });

  it("since 7 Dec the GM's approval is the push: the manager's step is sending it on", () => {
    const a = orderApprovals(
      { poStatus: PO_STATUS.approved, gmApprovedBy: 'Paul', gmApprovedOn: '2026-12-19 15:30:00' },
      [
        v('2026-12-19 15:30:00.9', 'gm@manna.test', [
          po(PO_STATUS.pendingGm, PO_STATUS.approved),
          ['custom_gm_approved_by', null, 'Paul'],
          ['custom_gm_approved_on', null, '2026-12-19 15:30:00'],
        ]),
        v('2026-12-19 11:10:00', 'mgr@manna.test', [po(PO_STATUS.pending, PO_STATUS.pendingGm)]),
      ],
      names,
    );
    expect(a.manager).toEqual({ at: '2026-12-19 11:10:00', by: 'Sales Manager', kind: 'sent_to_gm' });
    expect(a.gm).toEqual({ at: '2026-12-19 15:30:00', by: 'Paul', kind: 'approved' });
  });

  it("before 7 Dec the manager pushed after the GM: that push is the manager's approval", () => {
    const a = orderApprovals(
      { poStatus: PO_STATUS.approved, gmApprovedBy: 'Paul', gmApprovedOn: '2026-11-20 10:00:00' },
      [
        v('2026-11-19 17:00:00', 'mgr@manna.test', [po(PO_STATUS.pending, PO_STATUS.pendingGm)]),
        v('2026-11-20 10:00:01', 'gm@manna.test', [
          po(PO_STATUS.pendingGm, PO_STATUS.finalApproval),
          ['custom_gm_approved_on', null, '2026-11-20 10:00:00'],
        ]),
        v('2026-11-20 12:45:00', 'mgr@manna.test', [po(PO_STATUS.finalApproval, PO_STATUS.approved)]),
      ],
      names,
    );
    expect(a.manager).toEqual({ at: '2026-11-20 12:45:00', by: 'Sales Manager', kind: 'approved' });
    expect(a.gm?.at).toBe('2026-11-20 10:00:00');
  });

  it('with the GM: the manager sent it, the GM has not approved', () => {
    const a = orderApprovals(
      { poStatus: PO_STATUS.pendingGm },
      [v('2026-12-19 11:10:00', 'mgr@manna.test', [po(PO_STATUS.pending, PO_STATUS.pendingGm)])],
      names,
    );
    expect(a.manager?.kind).toBe('sent_to_gm');
    expect(a.gm).toBeNull();
  });

  it('waiting or rejected: no approval stands, and none is guessed', () => {
    for (const status of [PO_STATUS.pending, PO_STATUS.rejected, PO_STATUS.none]) {
      const a = orderApprovals(
        { poStatus: status },
        [v('2026-12-19 10:00:00', 'mgr@manna.test', [po(PO_STATUS.pending, PO_STATUS.approved)])],
        names,
      );
      expect(a.manager).toBeNull();
      expect(a.gm).toBeNull();
      expect(a.managerUnknown).toBeUndefined();
    }
  });

  it('approved, but the approving save is older than the ten versions read: unknown, not skipped', () => {
    const busy = Array.from({ length: 10 }, (_, i) =>
      v(`2026-12-2${i % 10} 09:00:00`, 'Administrator', [['custom_sap_order_status', 'In SAP', 'Picked']]),
    );
    expect(orderApprovals({ poStatus: PO_STATUS.approved }, busy).managerUnknown).toBe('too_old');
    // Fewer than ten: the trail is whole, and there simply was no such save.
    expect(orderApprovals({ poStatus: PO_STATUS.approved }, busy.slice(0, 3)).managerUnknown).toBeUndefined();
  });

  it("an unreadable trail still gives the GM's stamp, which is on the order", () => {
    const a = orderApprovals(
      { poStatus: PO_STATUS.approved, gmApprovedBy: 'Paul', gmApprovedOn: '2026-12-19 15:30:00' },
      null,
    );
    expect(a.manager).toBeNull();
    expect(a.managerUnknown).toBe('unread');
    expect(a.gm?.by).toBe('Paul');
  });

  it('takes the data already parsed, and ignores what it cannot read', () => {
    const a = orderApprovals({ poStatus: PO_STATUS.approved }, [
      { creation: '2026-12-19 09:00:00', owner: 'x', data: 'not json' },
      { creation: '2026-12-19 10:00:00', owner: 'mgr@manna.test', data: { changed: [po(PO_STATUS.pending, PO_STATUS.approved)] } },
    ]);
    expect(a.manager?.at).toBe('2026-12-19 10:00:00');
    expect(a.manager?.by).toBe('mgr@manna.test');
  });
});

describe('stampDay / ownerName', () => {
  it('reads the day off the site-time string', () => {
    expect(stampDay('2026-12-20 09:15:00.123')).toBe('2026-12-20');
    expect(stampDay('')).toBe('');
  });
  it('makes a login readable when ERPNext sent no name', () => {
    expect(ownerName('ajith.k@mannarubber.com')).toBe('Ajith K');
    expect(ownerName('Administrator')).toBe('Administrator');
  });
});
