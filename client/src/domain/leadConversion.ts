/**
 * What a lead order becomes when a Manager approves it: the customer the lead
 * turns into, and the Sales Order the order sync can take to SAP.
 *
 * Until 3 Dec 2026 the dashboard raised that order with no unit and no
 * per-line breakdown, so the sync's PASS M — which takes only Manna Treads
 * orders, and needs each line's kilos — never took it; and it dated the order,
 * and its delivery, the day the lead order was taken.
 *
 * Whether the order stays approved is not decided here.
 * `manna_sap_ready_on_approval` (app/server/sap_ready_on_approval.py) saves it
 * at 'Pending Approval' when PASS M would refuse it, which it always does for
 * a customer this same conversion has just made: the office has not given it
 * a Manna Treads code yet. So the saved status is read back (`held`), SAP is
 * asked for the order only when it stayed approved, and otherwise the Manager
 * is told it waits (`heldMessage`).
 *
 * **Paired with `app/lib/core/lead_conversion.dart`.** Both are pinned by
 * `shared/fixtures/lead_conversion.json`, which both test suites read.
 */

import { PO_STATUS } from './orderStatus';

type Doc = Record<string, unknown>;

/**
 * A text field as the conversion reads it, '' when blank. An unset field
 * reads back as null, '', spaces or the word 'null', and none of them is a
 * name, a phone or a route.
 */
function text(v: unknown): string {
  const s = v == null ? '' : String(v).trim();
  return s === 'null' ? '' : s;
}

/**
 * Anything that is not a number reads as 0, which drops a line rather than
 * guessing its quantity.
 */
function num(v: unknown): number {
  const n = Number(v ?? 0);
  return Number.isFinite(n) ? n : 0;
}

// --------------------------------------------------------------- the unit ---

/**
 * Which unit the order is for: the rep's, as on every order the rep raises;
 * else the approving Manager's; null when neither has one, and then nothing is
 * converted — an order with no unit is never PASS M's, and PASS A would send
 * it straight to Hi-Tech.
 */
export function unit(repUnit: unknown, approverUnit: unknown): string | null {
  return text(repUnit) || text(approverUnit) || null;
}

/**
 * The ERPNext Company a unit books into. The two carry different currencies,
 * so a wrong one does not just misfile the order, it converts it.
 */
export function company(unitName: string): string {
  return text(unitName) === 'Manna Tyres UAE'
    ? 'Manna Rubber UAE'
    : 'Manna Rubber Products Private Limited';
}

// ----------------------------------------------------------- the customer ---

/**
 * The lead's GSTIN as SAP and the GST portal write it; '' when it has none.
 * None is never looked up: a blank filter matches every unregistered customer
 * (the GST number is optional since 3 Dec 2026).
 */
export function gstin(value: unknown): string {
  const g = text(value).toUpperCase();
  return g === 'NULL' ? '' : g;
}

/**
 * The Customer a lead becomes, made only when the lead has not become one
 * already. `lead_name` is what finds it again: a lead with two lead orders
 * and no GSTIN would otherwise become two customers.
 *
 * The location the rep captured comes across, so the shop is not captured a
 * second time because the record changed type. `custom_assigned_reps` is a
 * Link, so it is a bare Sales Person name or absent: the word 'null' read
 * back from an unset field is no Sales Person, and fails the link check.
 * `customer_group` is mandatory and a lead has none; the caller passes the
 * site's first.
 */
export function customerFromLead(
  leadDoc: string,
  lead: Doc,
  approverRep: unknown,
  customerGroup: unknown,
): Doc {
  const tax = gstin(lead.custom_gstin);
  const rep = text(lead.custom_sales_person) || text(approverRep);
  const territory = text(lead.territory);
  const group = text(customerGroup);
  return {
    customer_name: text(lead.company_name) || text(lead.lead_name),
    customer_type: 'Company',
    lead_name: leadDoc,
    ...(tax ? { custom_gstin: tax } : {}),
    custom_address: text(lead.custom_address),
    custom_sales_route: text(lead.custom_sales_route),
    custom_phone: text(lead.mobile_no),
    ...(rep ? { custom_assigned_reps: rep } : {}),
    custom_latitude: lead.custom_latitude ?? null,
    custom_longitude: lead.custom_longitude ?? null,
    custom_verified_latitude: lead.custom_verified_latitude ?? null,
    custom_verified_longitude: lead.custom_verified_longitude ?? null,
    custom_location_status: text(lead.custom_location_status) || 'Not Captured',
    ...(territory ? { territory } : {}),
    ...(group ? { customer_group: group } : {}),
  };
}

// -------------------------------------------------------------- the order ---

/** `s` when it is a real calendar day, `yyyy-MM-dd`; else ''. */
function dayOf(s: string): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (!m) return '';
  const t = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
  return new Date(t).toISOString().slice(0, 10) === s ? s : '';
}

/** In UTC calendar days, so no time zone can move the answer by one. */
function plusDays(day: string, n: number): string {
  const [y, m, d] = day.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
}

/**
 * The order's delivery date: the day the rep agreed with the customer while
 * it is still ahead; today once it has passed — the order is late already,
 * and ERPNext refuses an order delivered before the day it is raised; a week
 * from today when the lead order has none.
 */
export function deliveryDate(leadOrderDate: unknown, today: string): string {
  const asked = dayOf(text(leadOrderDate).slice(0, 10));
  const now = dayOf(text(today).slice(0, 10));
  if (!now) return asked || today;
  if (!asked) return plusDays(now, 7);
  return asked < now ? now : asked;
}

/** The two values the freight Select takes; anything else would refuse the whole order. */
const DELIVERY_MODES: readonly string[] = ['Paid', 'To Pay'];
/** The three values the mode-of-delivery Select takes. */
const TRANSPORT_MODES: readonly string[] = ['By Road', 'By KSRTC', 'By Railway'];

/**
 * What PASS M reads off each line — without the kilos every line "has no
 * weight" — carried across as the rep entered them.
 */
const BREAKDOWN = [
  'custom_product_category',
  'custom_rolls',
  'custom_loose_belts',
  'custom_boxes',
  'custom_cans',
  'custom_total_weight',
  'custom_rate_per_kg',
  'custom_packing_note',
  'custom_fulfilment_mode',
] as const;

/**
 * The Sales Order a lead order raises, asking for 'PO Approved - Ready for
 * SAP': the Manager approving the lead order is making the decision they would
 * make on the Sales Order, and its own queue would ask them to make it twice.
 * Null when no line has an item and a quantity — there is no order to raise.
 *
 * No `transaction_date`: ERPNext dates the order the day it is raised.
 * `custom_order_placed_at` is the rep's moment, not the Manager's, because it
 * settles who ordered first when stock is short.
 */
export function salesOrderFromLeadOrder(
  leadOrder: Doc,
  customer: string,
  unitName: string,
  approverRep: unknown,
  today: string,
  now: string,
): Doc | null {
  const rows = Array.isArray(leadOrder.items) ? (leadOrder.items as unknown[]) : [];
  const items: Doc[] = [];
  for (const row of rows) {
    if (!row || typeof row !== 'object') continue;
    const r = row as Doc;
    const code = text(r.item_code);
    const qty = num(r.qty);
    if (!code || qty <= 0) continue;
    const rate = num(r.rate);
    const line: Doc = {
      item_code: code,
      qty,
      rate,
      // The rep types the rate after discount (since 17 Sep 2026), so it is
      // the list price too; zeroed discounts stop ERPNext deriving one.
      price_list_rate: rate,
      discount_percentage: 0,
      discount_amount: 0,
    };
    for (const f of BREAKDOWN) line[f] = r[f] ?? null;
    if (r.custom_aged_batch != null) line.custom_aged_batch = r.custom_aged_batch;
    line.custom_rate_approved = 1;
    items.push(line);
  }
  if (!items.length) return null;

  const rep = text(leadOrder.sales_person) || text(approverRep);
  const freight = text(leadOrder.custom_delivery_mode);
  const transport = text(leadOrder.custom_transport_mode);
  const placedAt =
    text(leadOrder.custom_order_placed_at) || text(leadOrder.creation) || text(now);
  return {
    customer,
    company: company(unitName),
    ...(rep ? { custom_sales_person: rep } : {}),
    custom_company: unitName,
    ...(DELIVERY_MODES.includes(freight) ? { custom_delivery_mode: freight } : {}),
    ...(TRANSPORT_MODES.includes(transport) ? { custom_transport_mode: transport } : {}),
    delivery_date: deliveryDate(leadOrder.delivery_date, today),
    custom_proforma_required: 1,
    custom_proforma_status: 'Ready',
    custom_po_status: PO_STATUS.approved,
    custom_rate_approved: 1,
    custom_order_placed_at: placedAt.slice(0, 19),
    items,
  };
}

// ---------------------------------------------------- what the server did ---

/**
 * Whether the server held the order: anything but approved, as saved. The
 * safe side — SAP is never asked for an order the server did not leave
 * approved, and a status that did not come back counts as held.
 */
export function held(savedStatus: unknown): boolean {
  return text(savedStatus) !== PO_STATUS.approved;
}

/** What the Manager is told when the server held the order without saying why. */
export const HELD_FALLBACK =
  'It waits for approval: SAP would not take it as it stands - most often because the new ' +
  'customer has no Manna Treads code yet. Ask the office to create the customer in SAP and ' +
  'set the code, then approve the order.';

/**
 * Why a held order waits, in the server's own words where it gave them.
 *
 * The hold's reasons ride back on the insert as `_server_messages`: a JSON
 * string of a list of JSON strings, each an object with a `message`. Anything
 * unreadable in it is passed over rather than shown, and with nothing left
 * the Manager still gets `HELD_FALLBACK` — never a silent hold.
 */
export function heldMessage(serverMessages: unknown): string {
  const said = messagesOf(serverMessages);
  return said.length ? said.join(' ') : HELD_FALLBACK;
}

function messagesOf(raw: unknown): string[] {
  let list: unknown = raw;
  if (typeof raw === 'string') {
    try {
      list = JSON.parse(raw);
    } catch {
      return [];
    }
  }
  if (!Array.isArray(list)) return [];
  const out: string[] = [];
  for (const entry of list) {
    let e: unknown = entry;
    if (typeof e === 'string') {
      try {
        e = JSON.parse(e);
      } catch {
        // A bare sentence rather than an encoded object: it is the message.
      }
    }
    const m = typeof e === 'string' ? e : (e as { message?: unknown } | null)?.message;
    const s = typeof m === 'string' ? m.replace(/<[^>]*>/g, '').trim() : '';
    if (s) out.push(s);
  }
  return out;
}
