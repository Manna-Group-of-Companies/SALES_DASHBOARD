/**
 * The accountant's view of an order at Hi-Tech (8 October 2026).
 *
 * Every approved order goes to Hi-Tech Pretreads' SAP on the inter-company
 * customer, Manna Treads (10118), so the production floor never sees the real
 * customer. The accountant has to. This decides, for one order, what the
 * accountant is shown:
 *
 *   - once Hi-Tech has issued ANY delivery against the sales order, the
 *     delivery's contents, and only those: the items and kilos that left, at
 *     the approved rate. The sales order is no longer what matters, because
 *     what was delivered is what the customer is billed for;
 *   - until then, the sales order's contents as approved.
 *
 * The delivered kilos and the delivery numbers are written onto each order
 * line by the office order sync (PASS B: `custom_hitech_delivered_kg`,
 * `custom_hitech_delivery_refs`), counting only deliveries SAP has not
 * cancelled. One order's deliveries are shown together, line by line, as the
 * sync records them.
 *
 * The kilos and rate for a delivered order are `billableLines`' — the shared
 * Manna Treads rule (`shared/fixtures/manna_treads_reorder.json`) — so what the
 * accountant sees here is exactly what that rule would bill.
 *
 * Read only. Raising the order in Manna Treads' SAP from this screen is off
 * for now (user, 8 October 2026); the sync's PASS C and the
 * `manna_mt_so_request` Server Script are left in place, unused.
 */

import { approvedRate, billableLines, roundTo, type MtLineInput } from './mannaTreadsReorder';
import { isSolutionCategory } from './solutionLine';
import { BG_KG_PER_BOX, BG_KG_PER_ROLL } from './productRules';

const SAP_CLOSED = 'bost_close';
const SAP_CANCELLED = 'bost_cancelled';

export interface AcctLineInput extends MtLineInput {
  item_name: string;
  /** `custom_rolls`, else ERPNext `qty`. Rolls on a tread line only. */
  rolls: number;
  /**
   * `custom_product_category`, either spelling: `Bonding Gum` / `BG`,
   * `Vulcanizing Solution` / `VS`, `CTR`, `PCTR`. Blank on older lines, which
   * are read as tread.
   */
  category?: string;
  /** ERPNext `qty`. The can count on a solution line. */
  qty?: number;
}

export interface AcctOrderInput {
  /** Hi-Tech's DocNum. */
  sap_sales_order: string;
  /** Hi-Tech's status, verbatim: bost_Open / bost_Close / bost_Cancelled. */
  sap_status: string;
  lines: AcctLineInput[];
  /** Delivery refs as the sync writes them, per line, e.g. "DN 6 (26-09-2026)". */
  delivery_refs: string[];
}

/**
 * - `delivered`: Hi-Tech has closed the order and delivered against it.
 * - `part_delivered`: delivered against, and the order is still open.
 * - `awaiting`: open, nothing delivered yet.
 * - `invoiced`: invoiced straight from the sales order, no delivery note.
 * - `closed`: closed by Hi-Tech with nothing delivered or invoiced.
 * - `cancelled`: cancelled by Hi-Tech.
 */
export type AcctState = 'delivered' | 'part_delivered' | 'awaiting' | 'invoiced' | 'closed' | 'cancelled';

/** Which document the lines are read from. */
export type AcctDocument = 'delivery' | 'sales_order';

export interface AcctLine {
  item: string;
  itemName: string;
  /** The weight, in `unit`: litres on a solution line, kilos on the rest. */
  kg: number;
  unit: 'kg' | 'L';
  /**
   * Rolls of tread, from the sales order. Null on gum, solution, hot rubber
   * sold by the kilo, and a delivery.
   */
  rolls: number | null;
  /**
   * How the line is packed, in words: "4 rolls", "2 boxes", "2 cans". Blank
   * on a delivery, which is in kilos only.
   */
  packs: string;
  /** Per kilo, GST-inclusive — what the manager approved. */
  rate: number;
  amount: number;
}

export interface AcctView {
  state: AcctState;
  shows: AcctDocument;
  lines: AcctLine[];
  /** Kilos only. Solution is in litres and is never added to them. */
  totalKg: number;
  totalLitres: number;
  total: number;
  /** The deliveries behind `lines` when `shows` is 'delivery'; else empty. */
  deliveries: string[];
}

const clean = (v: unknown) => String(v ?? '').trim();
const status = (s: string) => clean(s).toLowerCase();

export type Kind = 'tread' | 'gum' | 'solution';

export function kindOf(category: unknown): Kind {
  if (isSolutionCategory(category)) return 'solution';
  const t = clean(category).toLowerCase();
  return t === 'bg' || t.includes('gum') ? 'gum' : 'tread';
}

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

/**
 * A tread line's rolls, or null when it has none.
 *
 * `rolls` is `custom_rolls`, else `qty`. Hot rubber sold by the kilo is saved
 * with no `custom_rolls` and its kilos in `qty`, so 600 kg of CTR read "600
 * rolls" (SAL-ORD-2026-00162). A count equal to the line's kilos is those
 * kilos: no roll of tread weighs one kilo.
 */
function treadRolls(l: AcctLineInput, kg: number): number | null {
  const rolls = Number(l.rolls) || 0;
  return kg > 0 && Math.abs(rolls - kg) < 0.0005 ? null : rolls;
}

/**
 * "4 rolls", "2 boxes", "2 cans".
 *
 * Gum has no roll count of its own: its `qty` is kilos, and reading that as
 * rolls showed 40 kg of gum as "40 rolls" on SAL-ORD-2026-00185. Its boxes
 * and rolls come from the kilos, as the order screens work them out.
 */
function packsOf(l: AcctLineInput, kind: Kind, kg: number): string {
  if (kind === 'solution') {
    const cans = Number(l.qty) || Number(l.rolls) || 0;
    return cans > 0 ? plural(cans, 'can', 'cans') : '';
  }
  if (kind === 'gum') {
    const boxes = Math.floor(kg / BG_KG_PER_BOX);
    const rolls = Math.round((kg % BG_KG_PER_BOX) / BG_KG_PER_ROLL);
    const parts: string[] = [];
    if (boxes) parts.push(plural(boxes, 'box', 'boxes'));
    if (rolls) parts.push(plural(rolls, 'roll', 'rolls'));
    return parts.join(' + ');
  }
  const rolls = treadRolls(l, kg) ?? 0;
  return rolls > 0 ? plural(rolls, 'roll', 'rolls') : '';
}

/**
 * How one order line is packed, in words, by the same rule the accountant's
 * screen uses: "4 rolls", "2 boxes + 1 roll", "6 cans", or '' when the line
 * has no pack count (hot rubber sold by the kilo). `rolls` is `custom_rolls`,
 * else ERPNext `qty`; `kg` is the line's weight. Used by the plant screen.
 */
export function packsText(l: { rolls: number; qty?: number; category?: string }, kg: number): string {
  return packsOf(l as AcctLineInput, kindOf(l.category), kg);
}

/**
 * The same rule as a number: a tread line's rolls, or null on gum, solution
 * and hot rubber sold by the kilo. Used by production's Excel sheet.
 */
export function rollCount(l: { rolls: number; category?: string }, kg: number): number | null {
  if (kindOf(l.category) !== 'tread') return null;
  return treadRolls(l as AcctLineInput, kg) || null;
}

function totals(shown: AcctLine[]) {
  const sum = (u: AcctLine['unit']) =>
    roundTo(shown.filter((l) => l.unit === u).reduce((s, l) => s + l.kg, 0), 3);
  return { totalKg: sum('kg'), totalLitres: sum('L') };
}

export function accountantView(order: AcctOrderInput): AcctView {
  const lines = order.lines ?? [];
  const sap = status(order.sap_status);
  const names = new Map(lines.map((l) => [clean(l.item), clean(l.item_name) || clean(l.item)]));
  const kinds = new Map(lines.map((l) => [clean(l.item), kindOf(l.category)]));

  const billed = billableLines(lines);
  if (billed.basis === 'delivered' && billed.lines.length > 0) {
    const shown: AcctLine[] = billed.lines.map((l) => ({
      item: l.item,
      itemName: names.get(l.item) ?? l.item,
      kg: l.kg,
      unit: kinds.get(l.item) === 'solution' ? 'L' : 'kg',
      rolls: null,
      packs: '',
      rate: l.rate,
      amount: l.amount,
    }));
    return {
      // Only Hi-Tech says an order is finished; a delivery on an open order may
      // be followed by another.
      state: sap === SAP_CLOSED ? 'delivered' : 'part_delivered',
      shows: 'delivery',
      lines: shown,
      ...totals(shown),
      total: billed.total,
      deliveries: [...new Set((order.delivery_refs ?? []).map(clean).filter(Boolean))],
    };
  }

  const shown: AcctLine[] = lines.map((l) => {
    const kind = kindOf(l.category);
    const kg = roundTo(Number(l.ordered_kg) || 0, 3);
    return {
      item: clean(l.item),
      itemName: names.get(clean(l.item)) ?? clean(l.item),
      kg,
      unit: kind === 'solution' ? 'L' : 'kg',
      rolls: kind === 'tread' ? treadRolls(l, kg) : null,
      packs: packsOf(l, kind, kg),
      rate: approvedRate(l),
      amount: roundTo(Number(l.amount) || 0, 2),
    };
  });
  const invoiced = lines.some((l) => roundTo(Number(l.invoiced_kg) || 0, 3) > 0);
  const state: AcctState =
    sap === SAP_CANCELLED ? 'cancelled' : invoiced ? 'invoiced' : sap === SAP_CLOSED ? 'closed' : 'awaiting';
  return {
    state,
    shows: 'sales_order',
    lines: shown,
    ...totals(shown),
    total: roundTo(shown.reduce((s, l) => s + l.amount, 0), 2),
    deliveries: [],
  };
}

export const ACCT_STATE_LABEL: Record<AcctState, string> = {
  delivered: 'Delivered',
  part_delivered: 'Part delivered',
  awaiting: 'Awaiting delivery',
  invoiced: 'Invoiced, no delivery note',
  closed: 'Closed, not delivered',
  cancelled: 'Cancelled at Hi-Tech',
};

export const ACCT_STATE_TONE: Record<AcctState, 'ok' | 'info' | 'warn' | 'neutral' | 'danger'> = {
  delivered: 'ok',
  part_delivered: 'info',
  awaiting: 'neutral',
  invoiced: 'warn',
  closed: 'neutral',
  cancelled: 'danger',
};

/** The screen's filters. */
export type AcctTab = 'all' | 'delivered' | 'not_delivered' | 'cancelled';

export const ACCT_TABS: AcctTab[] = ['all', 'delivered', 'not_delivered', 'cancelled'];

export const ACCT_TAB_LABEL: Record<AcctTab, string> = {
  all: 'All',
  delivered: 'Delivered',
  not_delivered: 'Not delivered',
  cancelled: 'Cancelled',
};

export function tabOf(state: AcctState): Exclude<AcctTab, 'all'> {
  if (state === 'delivered' || state === 'part_delivered') return 'delivered';
  if (state === 'cancelled') return 'cancelled';
  return 'not_delivered';
}

/** Matches a search against what the accountant would type: customer, either order number, a delivery. */
export function matchesSearch(
  q: string,
  o: { customerName: string; customer: string; name: string; sapSalesOrder: string; deliveries: string[] },
): boolean {
  const t = q.trim().toLowerCase();
  if (!t) return true;
  return [o.customerName, o.customer, o.name, o.sapSalesOrder, ...o.deliveries].some((v) =>
    clean(v).toLowerCase().includes(t),
  );
}
