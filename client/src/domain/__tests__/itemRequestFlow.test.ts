/**
 * Item requests go to the rep's manager before the accountant (12 Nov 2026).
 *
 * `shared/fixtures/item_request_flow.json` states what each stage is called and
 * when the accountant may answer; this file asserts the dashboard obeys it, and
 * `app/test/item_request_flow_test.dart` asserts the phone does.
 */
import { describe, expect, it } from 'vitest';
import fixture from '../../../../shared/fixtures/item_request_flow.json';
import {
  accountantAnswers,
  doneProblem,
  isItemRequestPlant,
  itemRequestLabel,
  itemRequestsWaitingOn,
  plantAnswerProblem,
  plantAnswers,
} from '../../api/itemRequests';

interface FlowCase {
  why: string;
  status: string;
  label: string;
  accountant_answers: boolean;
  plant_answers: boolean;
}

describe('item request stages (shared fixture)', () => {
  for (const c of fixture.cases as FlowCase[]) {
    it(c.why, () => {
      expect(itemRequestLabel(c.status)).toBe(c.label);
      expect(accountantAnswers(c.status)).toBe(c.accountant_answers);
      expect(plantAnswers(c.status)).toBe(c.plant_answers);
    });
  }
});

describe('the Item Requests count: what waits on this login (17 Nov 2026)', () => {
  const rows = [
    { status: 'Pending Manager' as const, canApprove: true },
    { status: 'Pending Manager' as const, canApprove: false },
    { status: 'Pending' as const, canApprove: false },
    { status: 'Pending' as const, canApprove: false },
    { status: 'Done' as const, canApprove: false },
    { status: 'With Plant' as const, canApprove: false },
    { status: 'Plant Done' as const, canApprove: false },
  ];

  it('accounts are shown what to share to the plant and what the plant shared back', () => {
    expect(itemRequestsWaitingOn('accounts_staff', rows)).toBe(3);
  });

  it('the plant is shown what is with it (17 Dec 2026)', () => {
    expect(itemRequestsWaitingOn('production_manager', rows)).toBe(1);
  });

  it('a manager is shown only what is waiting for their own approval', () => {
    expect(itemRequestsWaitingOn('sales_manager', rows)).toBe(1);
    expect(itemRequestsWaitingOn('general_manager', rows)).toBe(1);
  });

  it('HR only reads the list, so nothing waits on them', () => {
    expect(itemRequestsWaitingOn('hr', rows)).toBe(0);
    expect(itemRequestsWaitingOn(undefined, rows)).toBe(0);
  });
});

describe('Share to Plant (17 Dec 2026)', () => {
  it("the plant is Manna Treads' production manager, not every production login", () => {
    expect(isItemRequestPlant({ role: 'production_manager', productionUnit: 'Manna Treads' })).toBe(true);
    expect(isItemRequestPlant({ role: 'production_manager', productionUnit: 'Manna Tyre Retreads' })).toBe(false);
    expect(isItemRequestPlant({ role: 'production_manager', productionUnit: 'Manna Tyres UAE' })).toBe(false);
    expect(isItemRequestPlant({ role: 'accounts_staff', productionUnit: 'Manna Treads' })).toBe(false);
    expect(isItemRequestPlant(null)).toBe(false);
  });

  interface PlantCase {
    why: string;
    item_description: string;
    uom: string;
    hsn: string;
    tax_rate: string;
    price: string;
    weight_std: string;
    companies: string[];
    ok: boolean;
  }
  for (const c of (fixture as unknown as { plant_answer: PlantCase[] }).plant_answer) {
    it(`plant form: ${c.why}`, () => {
      const got = plantAnswerProblem({
        itemDescription: c.item_description,
        uom: c.uom,
        hsn: c.hsn,
        taxRate: c.tax_rate,
        price: c.price,
        weightStd: c.weight_std,
        companies: c.companies,
      });
      expect(got === null).toBe(c.ok);
    });
  }

  interface DoneCase {
    why: string;
    item_code: string;
    item_description: string;
    brochure_updated: string;
    via_plant: boolean;
    ok: boolean;
  }
  for (const c of (fixture as unknown as { done_answer: DoneCase[] }).done_answer) {
    it(`accounts' form: ${c.why}`, () => {
      const got = doneProblem(
        { itemCode: c.item_code, itemDescription: c.item_description, brochureUpdated: c.brochure_updated },
        c.via_plant,
      );
      expect(got === null).toBe(c.ok);
    });
  }
});
