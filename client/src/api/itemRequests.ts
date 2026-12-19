/**
 * Item requests (10 Nov 2026): a rep asks on the phone for a product that is
 * not in the catalogue; the accountant answers here with the item code made in
 * SAP, or a reason. Read and written through the manna_item_request Server
 * Script (app/server/item_request.py), which decides who may do what.
 *
 * The rep's manager approves first (12 Nov 2026): 'Pending Manager', then
 * 'Pending' with the accountant. shared/fixtures/item_request_flow.json pins
 * the stage names and when the accountant may answer; the phone's copy is
 * app/lib/core/item_request.dart.
 *
 * Share to Plant (17 Dec 2026, the user): accounts share an approved request
 * to the plant ('With Plant'); Manna Treads' production manager fills in
 * section 1 of the New Item Addition Request Form - E Brochure and shares it
 * back ('Plant Done'); accounts create the item in SAP, fill section 3 and
 * answer Done, which is when the rep may order it. The server's next_status
 * decides every step; plantAnswerProblem and doneProblem are its
 * plant_answer_problem and done_problem, pinned by the same fixture.
 */
import { callMethod } from './client';

export type ItemRequestStatus = 'Pending Manager' | 'Pending' | 'With Plant' | 'Plant Done' | 'Done' | 'Rejected';

export const WITH_MANAGER: ItemRequestStatus = 'Pending Manager';
export const WITH_ACCOUNTANT: ItemRequestStatus = 'Pending';
export const WITH_PLANT: ItemRequestStatus = 'With Plant';
export const BACK_FROM_PLANT: ItemRequestStatus = 'Plant Done';
const KNOWN: ItemRequestStatus[] = [WITH_MANAGER, WITH_ACCOUNTANT, WITH_PLANT, BACK_FROM_PLANT, 'Done', 'Rejected'];

/**
 * What a request's stage is called. Anything not known reads as still with the
 * manager: it offers nobody an answer, the safe way for an unknown status to fall.
 */
export function itemRequestLabel(status: string): string {
  switch (status) {
    case WITH_ACCOUNTANT:
      return 'With accountant';
    case WITH_PLANT:
      return 'With plant';
    case BACK_FROM_PLANT:
      return 'Back from plant';
    case 'Done':
      return 'Done';
    case 'Rejected':
      return 'Rejected';
    default:
      return 'With manager';
  }
}

/**
 * Whether accounts have a step to take: once the manager has approved, create
 * the item or share it to the plant first (their choice, 19 Dec 2026); and
 * create it once the plant has shared it back.
 */
export const accountantAnswers = (status: string) => status === WITH_ACCOUNTANT || status === BACK_FROM_PLANT;

/**
 * The plant is Manna Treads' production manager (17 Dec 2026), as the server's
 * is_plant reads it: Saju (Manna Tyre Retreads) and Renjith (Manna Tyres UAE)
 * carry the same role and are not it.
 */
export const PLANT_UNIT = 'Manna Treads';
export const isItemRequestPlant = (user: { role?: string; productionUnit?: string } | null | undefined) =>
  user?.role === 'production_manager' && user.productionUnit === PLANT_UNIT;

/** Whether the plant has a step to take: fill in its data and share it back. */
export const plantAnswers = (status: string) => status === WITH_PLANT;

/**
 * How many requests wait on this login now - the count on the Item Requests
 * menu item, which is how a manager's approval reaches the accountant (17 Nov
 * 2026, the user: show the accountant when the manager has approved). The
 * accounts staff: approved by a manager and not yet answered. A manager or
 * the GM: waiting for their approval (the server's `can_approve`). The
 * production manager: with the plant. Anyone else, HR included, only reads
 * the list: 0.
 */
export function itemRequestsWaitingOn(
  role: string | undefined,
  rows: Pick<ItemRequest, 'status' | 'canApprove'>[],
): number {
  if (role === 'accounts_staff') return rows.filter((r) => accountantAnswers(r.status)).length;
  // The plant: what accounts shared to it and it has not shared back (17 Dec 2026).
  if (role === 'production_manager') return rows.filter((r) => plantAnswers(r.status)).length;
  if (role === 'sales_manager' || role === 'general_manager') {
    return rows.filter((r) => r.status === WITH_MANAGER && r.canApprove).length;
  }
  return 0;
}

export interface ItemRequest {
  name: string;
  status: ItemRequestStatus;
  productLine: string;
  itemType: string;
  pattern: string;
  size: string;
  customerName: string;
  quantity: number;
  unit: string;
  note: string;
  photo: string;
  salesPerson: string;
  requestedOn: string;
  itemCode: string;
  reply: string;
  decidedOn: string;
  managerNote: string;
  approvedOn: string;
  approvedBy: string;
  decidedBy: string;
  /** The server's word that this login may approve it now. */
  canApprove: boolean;
  /** The SAP item's description, with the code on Done (17 Dec 2026). */
  itemDescription: string;
  /** Accounts' note to the plant, and when they shared it. */
  plantNote: string;
  plantSharedOn: string;
  /** Section 1 of the form, as the plant filled it in, and when. */
  plantItemDescription: string;
  plantUom: string;
  plantHsn: string;
  plantTaxRate: number;
  /** Per unit of plantUom, GST-inclusive as SAP holds prices. */
  plantPrice: number;
  plantWeightStd: number;
  plantWidth: string;
  plantBaseThickness: string;
  plantCompanies: string;
  plantRemarks: string;
  plantBy: string;
  plantOn: string;
  /** Section 3: accounts' answer beside the code. */
  brochureUpdated: string;
  brochureRef: string;
  systemRemarks: string;
  /** Full names for the form (the server resolves them). */
  approvedByName: string;
  plantByName: string;
  decidedByName: string;
  /** The server's word that this login may answer for the plant now. */
  canPlant: boolean;
}

const s = (v: unknown) => (v == null || v === 'null' ? '' : String(v).trim());

function toItemRequest(m: Record<string, unknown>): ItemRequest {
  const st = s(m.status);
  return {
    name: s(m.name),
    status: (KNOWN as string[]).includes(st) ? (st as ItemRequestStatus) : WITH_MANAGER,
    productLine: s(m.product_line),
    itemType: s(m.item_type),
    pattern: s(m.pattern),
    size: s(m.size),
    customerName: s(m.customer_name) || s(m.customer),
    quantity: Number(m.quantity) || 0,
    unit: s(m.unit),
    note: s(m.note),
    photo: s(m.photo),
    salesPerson: s(m.sales_person),
    requestedOn: s(m.requested_on),
    itemCode: s(m.item_code),
    reply: s(m.reply),
    decidedOn: s(m.decided_on),
    managerNote: s(m.manager_note),
    approvedOn: s(m.approved_on),
    approvedBy: s(m.approved_by),
    decidedBy: s(m.decided_by),
    canApprove: s(m.can_approve) === '1' || m.can_approve === true,
    itemDescription: s(m.item_description),
    plantNote: s(m.plant_note),
    plantSharedOn: s(m.plant_shared_on),
    plantItemDescription: s(m.plant_item_description),
    plantUom: s(m.plant_uom),
    plantHsn: s(m.plant_hsn),
    plantTaxRate: Number(m.plant_tax_rate) || 0,
    plantPrice: Number(m.plant_price) || 0,
    plantWeightStd: Number(m.plant_weight_std) || 0,
    plantWidth: s(m.plant_width),
    plantBaseThickness: s(m.plant_base_thickness),
    plantCompanies: s(m.plant_companies),
    plantRemarks: s(m.plant_remarks),
    brochureUpdated: s(m.brochure_updated),
    brochureRef: s(m.brochure_ref),
    systemRemarks: s(m.system_remarks),
    approvedByName: s(m.approved_by_name) || s(m.approved_by),
    plantByName: s(m.plant_by_name) || s(m.plant_by),
    decidedByName: s(m.decided_by_name) || s(m.decided_by),
    plantBy: s(m.plant_by),
    plantOn: s(m.plant_on),
    canPlant: s(m.can_plant) === '1' || m.can_plant === true,
  };
}

export async function listItemRequests(): Promise<ItemRequest[]> {
  const rows = await callMethod<Record<string, unknown>[]>('/api/method/manna_item_request', { action: 'list' });
  return (rows ?? []).map(toItemRequest);
}

/** The manager's decision: on to the accountant, or rejected with a reason the rep sees. */
export async function approveItemRequest(name: string, approve: boolean, note: string): Promise<void> {
  await callMethod('/api/method/manna_item_request', {
    action: 'approve',
    name,
    decision: approve ? 'Approve' : 'Reject',
    note,
  });
}

/** Accounts share an approved request to the plant, with an optional note. */
export async function shareItemRequestToPlant(name: string, note: string): Promise<void> {
  await callMethod('/api/method/manna_item_request', { action: 'share_plant', name, note });
}

/** The units and companies section 1 offers - the server's own lists. */
export const PLANT_UOMS = ['Kgs', 'Rolls', 'Nos', 'Litre'];
export const PLANT_COMPANIES = ['Manna Treads', 'Hi-Tech Pretreads'];

/** Section 1 of the New Item Addition Request Form, as the plant fills it in. */
export interface PlantAnswer {
  itemDescription: string;
  uom: string;
  hsn: string;
  taxRate: string;
  /** Per unit of `uom`, including GST. */
  price: string;
  weightStd: string;
  width: string;
  baseThickness: string;
  companies: string[];
  remarks: string;
}

/** Why the plant's form cannot be shared back yet, or null - the server's plant_answer_problem. */
export function plantAnswerProblem(
  a: Pick<PlantAnswer, 'itemDescription' | 'uom' | 'hsn' | 'taxRate' | 'price' | 'weightStd' | 'companies'>,
): string | null {
  if (!a.itemDescription.trim()) return 'Enter the item description.';
  if (!PLANT_UOMS.includes(a.uom)) return 'Choose the unit of measurement.';
  if (!a.hsn.trim()) return 'Enter the HSN code.';
  const tax = a.taxRate.trim() === '' ? NaN : Number(a.taxRate);
  if (!Number.isFinite(tax)) return 'Enter the tax rate.';
  if (tax < 0 || tax > 100) return 'The tax rate is a percentage, 0 to 100.';
  const price = a.price.trim() === '' ? 0 : Number(a.price);
  if (!(price > 0)) return 'Enter the price per unit, including GST.';
  const w = a.weightStd.trim() === '' ? 0 : Number(a.weightStd);
  if (!(w > 0)) return 'Enter the weight & packing standard.';
  if (a.companies.length === 0 || a.companies.some((c) => !PLANT_COMPANIES.includes(c))) {
    return 'Choose the company the item is to be created in.';
  }
  return null;
}

/** The plant fills in section 1 and shares it back to accounts. */
export async function answerItemRequestForPlant(name: string, a: PlantAnswer): Promise<void> {
  await callMethod('/api/method/manna_item_request', {
    action: 'plant_reply',
    name,
    item_description: a.itemDescription.trim(),
    uom: a.uom,
    hsn: a.hsn.trim(),
    tax_rate: a.taxRate.trim(),
    price: a.price.trim(),
    weight_std: a.weightStd.trim(),
    width: a.width.trim(),
    base_thickness: a.baseThickness.trim(),
    companies: a.companies.join(','),
    remarks: a.remarks.trim(),
  });
}

/** Section 3, accounts' answer once the item is in SAP. */
export interface DoneAnswer {
  itemCode: string;
  itemDescription: string;
  brochureUpdated: string;
  brochureRef: string;
  systemRemarks: string;
}

/**
 * Why accounts cannot answer Done yet, or null - the server's done_problem.
 * A request never shared to the plant needs only the code (Reply, 19 Dec 2026).
 */
export function doneProblem(
  a: Pick<DoneAnswer, 'itemCode' | 'itemDescription' | 'brochureUpdated'>,
  viaPlant: boolean,
): string | null {
  if (!a.itemCode.trim()) return 'Enter the item code created in SAP.';
  if (!viaPlant) return null;
  if (!a.itemDescription.trim()) return 'Enter the item description as it is in SAP.';
  if (a.brochureUpdated !== 'Yes' && a.brochureUpdated !== 'No') return 'Say whether the brochure is updated.';
  return null;
}

export async function decideItemRequest(
  name: string,
  status: 'Done' | 'Rejected',
  itemCode: string,
  reply: string,
  done?: DoneAnswer,
): Promise<void> {
  await callMethod('/api/method/manna_item_request', {
    action: 'decide',
    name,
    status,
    item_code: done ? done.itemCode.trim() : itemCode,
    item_description: done?.itemDescription.trim() ?? '',
    brochure_updated: done?.brochureUpdated ?? '',
    brochure_ref: done?.brochureRef.trim() ?? '',
    system_remarks: done?.systemRemarks.trim() ?? '',
    reply,
  });
}
