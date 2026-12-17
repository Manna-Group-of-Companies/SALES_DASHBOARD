/** The item request printout (17 Dec 2026): what accounts print once the item exists. */
import { describe, expect, it } from 'vitest';
import type { ItemRequest } from '@/api/itemRequests';
import { itemRequestPrintHtml, printDate } from '../itemRequestPrint';

const done: ItemRequest = {
  name: 'IREQ-01200',
  status: 'Done',
  productLine: 'Manna Blue (Platinum)',
  itemType: 'Hot',
  pattern: '',
  size: '64*20-2 roll',
  customerName: 'A <b>Tyres</b> & Co',
  quantity: 20,
  unit: 'Rolls',
  note: '',
  photo: '',
  salesPerson: 'Anoop',
  requestedOn: '2026-12-17 09:14:47.31',
  itemCode: 'HMB001370',
  reply: 'Created',
  decidedOn: '2026-12-18 11:05:00',
  managerNote: '',
  approvedOn: '2026-12-17 10:00:00',
  approvedBy: 'manager@example.com',
  decidedBy: 'accounts@example.com',
  canApprove: false,
  itemDescription: 'HOT MANNA BLUE 64X20',
  plantNote: 'Please check',
  plantSharedOn: '2026-12-17 12:00:00',
  plantBom: 'BOM-HMB-0042',
  plantRollWeight: 12.5,
  plantSize: '64 x 20',
  plantRemarks: '',
  plantBy: 'plant@example.com',
  plantOn: '2026-12-18 09:30:00',
  canPlant: false,
};

describe('item request printout', () => {
  const html = itemRequestPrintHtml(done, new Date(2026, 11, 18));

  it('is one A4 page', () => {
    expect(html).toContain('@page { size: A4;');
  });

  it('carries the request, the plant data and the created item', () => {
    for (const s of ['IREQ-01200', 'HMB001370', 'HOT MANNA BLUE 64X20', 'BOM-HMB-0042', '12.5 kg', '64 x 20', 'Anoop', '20 Rolls'])
      expect(html).toContain(s);
    expect(html).toContain('18 Dec 2026 09:30');
    expect(html).toContain('Printed 18 Dec 2026');
  });

  it('escapes what people typed', () => {
    expect(html).not.toContain('<b>Tyres</b>');
    expect(html).toContain('A &lt;b&gt;Tyres&lt;/b&gt; &amp; Co');
  });

  it('leaves out what is empty', () => {
    expect(html).not.toContain('<th>Remarks</th>');
    expect(html).not.toContain('<th>Pattern</th>');
  });

  it('reads dates with and without the time', () => {
    expect(printDate('2026-12-17 09:14:47')).toBe('17 Dec 2026');
    expect(printDate('2026-12-17 09:14:47', true)).toBe('17 Dec 2026 09:14');
    expect(printDate('')).toBe('');
  });
});
