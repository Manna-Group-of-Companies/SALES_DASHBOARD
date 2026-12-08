/**
 * What a lead order becomes when a Manager approves it, against
 * `shared/fixtures/lead_conversion.json` — the cases the phone's suite reads
 * too.
 *
 * Bodies are compared with `toStrictEqual`: a key the fixture leaves out must
 * be absent, not present and undefined. A blank sent to ERPNext is a value;
 * an absent key is the site's default.
 */

import { describe, expect, it } from 'vitest';
import fixture from '../../../../shared/fixtures/lead_conversion.json';
import {
  company,
  customerFromLead,
  deliveryDate,
  gstin,
  held,
  HELD_FALLBACK,
  heldMessage,
  salesOrderFromLeadOrder,
  unit,
} from '../leadConversion';

describe('every rule the fixture states is held to here', () => {
  it('no section of the fixture goes unchecked by the dashboard', () => {
    const sections = Object.keys(fixture).filter((k) => k !== '_about').sort();
    expect(sections).toEqual(
      ['company', 'customer', 'delivery_date', 'gstin', 'held', 'orders', 'unit'].sort(),
    );
  });
});

describe('which unit a converted order is for', () => {
  for (const c of fixture.unit.cases) {
    it(c.why, () => {
      expect(unit(c.rep_unit, c.approver_unit)).toBe(c.expect);
    });
  }
});

describe('the company a unit books into', () => {
  for (const c of fixture.company.cases) {
    it(c.why, () => {
      expect(company(c.unit)).toBe(c.expect);
    });
  }
});

describe("the lead's GSTIN as the conversion uses it", () => {
  for (const c of fixture.gstin.cases) {
    it(c.why, () => {
      expect(gstin(c.value)).toBe(c.expect);
    });
  }
});

describe('the customer a lead becomes', () => {
  for (const c of fixture.customer.cases) {
    it(c.why, () => {
      expect(customerFromLead(c.lead_doc, c.lead, c.approver_rep, c.customer_group)).toStrictEqual(
        c.expect,
      );
    });
  }
});

describe('when the converted order is due', () => {
  for (const c of fixture.delivery_date.cases) {
    it(c.why, () => {
      expect(deliveryDate(c.lead_order, c.today)).toBe(c.expect);
    });
  }
});

describe('the Sales Order a lead order raises', () => {
  for (const c of fixture.orders.cases) {
    it(c.why, () => {
      expect(
        salesOrderFromLeadOrder(c.lead_order, c.customer, c.unit, c.approver_rep, c.today, c.now),
      ).toStrictEqual(c.expect);
    });
  }
});

describe('whether the server held the order', () => {
  for (const c of fixture.held.cases) {
    it(c.why, () => {
      expect(held(c.saved_status)).toBe(c.expect);
    });
  }
});

describe('what the Manager is told about a held order', () => {
  const reason =
    'Raised, but not approved - this order would not go to SAP: the customer has no Manna ' +
    'Treads SAP code (the office sets it on the customer). It waits for approval; approve it ' +
    'once that is fixed.';

  it("the server's own reason, as it rode back on the insert", () => {
    const serverMessages = JSON.stringify([
      JSON.stringify({ message: reason, indicator: 'orange' }),
    ]);
    expect(heldMessage(serverMessages)).toBe(reason);
  });

  it('every reason the server gave, in its order', () => {
    const serverMessages = JSON.stringify([
      JSON.stringify({ message: '<b>First</b> reason.' }),
      JSON.stringify({ message: 'Second reason.' }),
    ]);
    expect(heldMessage(serverMessages)).toBe('First reason. Second reason.');
  });

  it('a server that gave no reason still leaves the Manager told why it waits', () => {
    expect(heldMessage(undefined)).toBe(HELD_FALLBACK);
    expect(heldMessage('[]')).toBe(HELD_FALLBACK);
    expect(heldMessage(JSON.stringify([JSON.stringify({ message: '  ' })]))).toBe(HELD_FALLBACK);
  });

  it('a reason that cannot be read is passed over, never shown as code', () => {
    expect(heldMessage('not json')).toBe(HELD_FALLBACK);
    expect(heldMessage(JSON.stringify([JSON.stringify({ title: 'Message' })]))).toBe(HELD_FALLBACK);
  });
});
