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
 * to the plant ('With Plant'); the production manager fills in the BOM, roll
 * weight, size and remarks and shares it back ('Plant Done'); then accounts
 * create the item in SAP and answer Done with its code and description, which
 * is when the rep may order it. The server's next_status decides every step.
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
 * Whether accounts have a step to take: share it to the plant once the manager
 * has approved, and create the item once the plant has shared it back.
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
  /** What the plant filled in, and when. */
  plantBom: string;
  plantRollWeight: number;
  plantSize: string;
  plantRemarks: string;
  plantBy: string;
  plantOn: string;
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
    plantBom: s(m.plant_bom),
    plantRollWeight: Number(m.plant_roll_weight) || 0,
    plantSize: s(m.plant_size),
    plantRemarks: s(m.plant_remarks),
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

export interface PlantAnswer {
  bom: string;
  rollWeight: number;
  size: string;
  remarks: string;
}

/** Why the plant's answer cannot be shared back yet, or null - the server's own test. */
export function plantAnswerProblem(a: PlantAnswer): string | null {
  if (!a.bom.trim() && !a.remarks.trim()) return 'Enter the BOM, or say in the remarks why there is none.';
  if (a.rollWeight < 0) return 'The roll weight cannot be negative.';
  return null;
}

/** The plant fills in its data and shares it back to accounts. */
export async function answerItemRequestForPlant(name: string, a: PlantAnswer): Promise<void> {
  await callMethod('/api/method/manna_item_request', {
    action: 'plant_reply',
    name,
    bom: a.bom.trim(),
    roll_weight: a.rollWeight,
    size: a.size.trim(),
    remarks: a.remarks.trim(),
  });
}

export async function decideItemRequest(
  name: string,
  status: 'Done' | 'Rejected',
  itemCode: string,
  reply: string,
  itemDescription = '',
): Promise<void> {
  await callMethod('/api/method/manna_item_request', {
    action: 'decide',
    name,
    status,
    item_code: itemCode,
    item_description: itemDescription,
    reply,
  });
}
