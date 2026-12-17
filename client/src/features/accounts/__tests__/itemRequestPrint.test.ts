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
  itemDescription: 'HOT MANNA BLUE 38 44 16 (PLATINUM)',
  plantNote: 'Please check',
  plantSharedOn: '2026-12-17 12:00:00',
  plantItemDescription: 'HOT MANNA BLUE 38 44 16 (PLATINUM)',
  plantUom: 'Kgs',
  plantHsn: '40.08.2940',
  plantTaxRate: 18,
  plantPrice: 1449.5,
  plantWeightStd: 30,
  plantWidth: '',
  plantBaseThickness: '16',
  plantCompanies: 'Hi-Tech Pretreads, Manna Treads',
  plantRemarks: '',
  brochureUpdated: 'Yes',
  brochureRef: 'Page 12',
  systemRemarks: 'Created in both',
  approvedByName: 'KB PAREETH',
  plantByName: 'Ajith',
  decidedByName: 'Nikhil Sabu',
  plantBy: 'plant@example.com',
  plantOn: '2026-12-18 09:30:00',
  canPlant: false,
};

describe('item request printout: the New Item Addition Request Form - E Brochure', () => {
  const html = itemRequestPrintHtml(done, new Date(2026, 11, 18));

  it('is one A4 page with the form\'s title and three sections', () => {
    expect(html).toContain('@page { size: A4;');
    expect(html).toContain('NEW ITEM ADDITION REQUEST FORM - E BROCHURE');
    expect(html).toContain('1. ITEM REQUEST DETAILS');
    expect(html).toContain('2. APPROVAL WORKFLOW');
    expect(html).toContain('3. BROCHURE INCLUSION &amp; ITEM CODE CREATION');
  });

  it("carries the plant's details, the approval and accounts' answer", () => {
    for (const s of ['HOT MANNA BLUE 38 44 16 (PLATINUM)', '40.08.2940', '>18<', '>30<', '>16<', 'Hi-Tech Pretreads, Manna Treads',
      'Anoop', '17 Dec 2026', 'KB PAREETH / 17 Dec 2026', 'HMB001370', 'Nikhil Sabu', '18 Dec 2026', 'Page 12', 'Created in both', '₹ 1449.5 per Kgs'])
      expect(html).toContain(s);
    expect(html).toContain('Printed 18 Dec 2026');
  });

  it('leaves room to sign the approval by hand', () => {
    expect(html).toContain('<span class="sig">Signature:</span>');
  });

  it('escapes what people typed', () => {
    expect(html).not.toContain('<b>Tyres</b>');
    expect(html).toContain('A &lt;b&gt;Tyres&lt;/b&gt; &amp; Co');
  });

  it('leaves section 3 blank until the item is Done', () => {
    const back = itemRequestPrintHtml({ ...done, status: 'Plant Done', itemCode: '', decidedByName: '', brochureUpdated: '' });
    expect(back).not.toContain('Nikhil Sabu');
    expect(back).toContain('HOT MANNA BLUE 38 44 16 (PLATINUM)');
  });

  it('reads dates with and without the time', () => {
    expect(printDate('2026-12-17 09:14:47')).toBe('17 Dec 2026');
    expect(printDate('2026-12-17 09:14:47', true)).toBe('17 Dec 2026 09:14');
    expect(printDate('')).toBe('');
  });
});
