/**
 * The plant screen: approved orders on a display at the factory, laid out by
 * the day they are to be delivered (asked for 3 Dec 2026).
 *
 * WHAT IS ON IT
 *
 * **Approved orders only** — `custom_po_status = PO Approved - Ready for SAP`,
 * from the moment of approval, whether or not SAP has the order yet (the
 * user's choice, 3 Dec 2026). An order SAP was sent before approval (18 and
 * 23 Nov 2026) is not approved and is not shown.
 *
 * **By delivery date, not by the day it was booked.** An order booked today
 * for next Tuesday sits under next Tuesday. Open orders whose day has passed
 * are gathered under Overdue at the top; orders with no delivery date at the
 * bottom.
 *
 * **Each order's status**, read only from fields SAP and the sync write —
 * nothing inferred, as `orderTrack.ts` (the managers asked for that on
 * 21 Nov 2026). The display adds no rule about money, approval or stock; it
 * only decides which approved orders one screen lists and how.
 *
 * A finished order (dispatched or cancelled) stays under its own day while
 * that day is still ahead, greyed, so the floor sees it has gone; once its
 * day has passed it leaves the board.
 *
 * Each order shows the customer's name and the sales rep (the user,
 * 3 Dec 2026). This differs from the production queue, which still hides the
 * customer (26 Sep 2026) — the plant screen was asked for with names.
 */
import type { OrderApprovals } from './orderApprovals';
import { PO_STATUS } from './orderStatus';
import { cancelledInSap } from './sapOrderState';
import { addDays, fromIso, isoDate, mondayOf } from './weeks';

export interface PlantLine {
  itemCode: string;
  itemName: string;
  itemGroup?: string;
  /** Tread, bonding gum or solution, from the line's category. */
  family: 'tread' | 'gum' | 'solution';
  /** Whole rolls of tread; null on gum, solution and rubber sold by the kilo. */
  rolls: number | null;
  looseBelts: number;
  /** "4 rolls", "2 boxes + 1 roll", "6 cans", or '' (sold by the kilo). */
  packs: string;
  /** The line's weight: kilos, or litres on a solution line. */
  weight: number;
  unit: 'kg' | 'L';
  packingNote?: string;
}

export interface PlantOrder {
  id: string;
  /** `customer_name`, else the customer's ID. */
  customerName: string;
  rep: string;
  route: string;
  unit?: string;
  placedOn: string;
  /**
   * When the order was saved - its `creation`, in the site's time (IST), as
   * Frappe gives it: "2026-12-15 10:28:31.123456". Read only where shown.
   */
  placedAt?: string;
  deliveryDate?: string;
  poStatus: string;
  /** Manna Treads SAP DocNum. */
  mtSalesOrder?: string;
  /** Hi-Tech SAP DocNum. */
  sapSalesOrder?: string;
  sapSalesOrderStatus?: string;
  /** B1iF's: In SAP, Partially Picked, Picked, Partially Dispatched, Dispatched, Cancelled. */
  sapOrderStatus?: string;
  sapInvoice?: string;
  mtInvoice?: string;
  sapSyncError?: string;
  mtSyncError?: string;
  changedAfterApproval: boolean;
  /** The GM's approval stamp: a display name, and when (site time). */
  gmApprovedBy?: string;
  gmApprovedOn?: string;
  /** `modified`, to know when what was read about the order is stale. */
  modified?: string;
  /**
   * The manager's and the GM's approval, read for Orders by Date only;
   * absent elsewhere.
   */
  approvals?: OrderApprovals;
  /** `null` when the lines could not be read. */
  lines: PlantLine[] | null;
}

export type PlantStatus =
  | 'waiting_sap'
  | 'sap_failed'
  | 'in_sap'
  | 'part_picked'
  | 'picked'
  | 'part_dispatched'
  | 'dispatched'
  | 'cancelled';

export const PLANT_STATUS_LABEL: Record<PlantStatus, string> = {
  waiting_sap: 'Approved · going to SAP',
  sap_failed: 'SAP sync failed',
  in_sap: 'In SAP',
  part_picked: 'Partly picked',
  picked: 'Picked',
  part_dispatched: 'Partly dispatched',
  dispatched: 'Dispatched',
  cancelled: 'Cancelled',
};

export type PlantTone = 'new' | 'wait' | 'bad' | 'work' | 'done' | 'off';

export const PLANT_STATUS_TONE: Record<PlantStatus, PlantTone> = {
  waiting_sap: 'wait',
  sap_failed: 'bad',
  in_sap: 'work',
  part_picked: 'work',
  picked: 'work',
  part_dispatched: 'work',
  dispatched: 'done',
  cancelled: 'off',
};

const clean = (v: string | null | undefined): string => {
  const s = (v ?? '').trim();
  return s === 'null' || s === 'undefined' ? '' : s;
};

/** Approved in ERPNext — the only orders the plant screen shows. */
export function plantApproved(o: Pick<PlantOrder, 'poStatus'>): boolean {
  return clean(o.poStatus) === PO_STATUS.approved;
}

/**
 * One order's status. Cancellation first (the later, terminal fact), then an
 * invoice — `custom_sap_invoice` is written once every line is invoiced,
 * `custom_mt_invoice` is Manna Treads' invoice to the customer, and B1iF's
 * `Dispatched` means every line invoiced — then B1iF's picking states, then
 * whether either SAP has the order. A delivery is not dispatch
 * (`sap_order_state.json`).
 */
export function plantStatus(o: PlantOrder): PlantStatus {
  const b1if = clean(o.sapOrderStatus);
  if (cancelledInSap({ salesOrderStatus: o.sapSalesOrderStatus }) || b1if === 'Cancelled') return 'cancelled';
  if (clean(o.sapInvoice) || clean(o.mtInvoice) || b1if === 'Dispatched') return 'dispatched';
  if (b1if === 'Partially Dispatched') return 'part_dispatched';
  if (b1if === 'Picked') return 'picked';
  if (b1if === 'Partially Picked') return 'part_picked';
  if (clean(o.mtSalesOrder) || clean(o.sapSalesOrder)) return 'in_sap';
  if (clean(o.sapSyncError) || clean(o.mtSyncError)) return 'sap_failed';
  return 'waiting_sap';
}

/** Dispatched or cancelled: nothing left for the floor. */
export function plantFinished(s: PlantStatus): boolean {
  return s === 'dispatched' || s === 'cancelled';
}

/** "MT 588 · HT 551", or '' before SAP has it. */
export function sapNumbers(o: Pick<PlantOrder, 'mtSalesOrder' | 'sapSalesOrder'>): string {
  return [clean(o.mtSalesOrder) && `MT ${clean(o.mtSalesOrder)}`, clean(o.sapSalesOrder) && `HT ${clean(o.sapSalesOrder)}`]
    .filter(Boolean)
    .join(' · ');
}

const ymd = (v: string | null | undefined): string => /^\d{4}-\d{2}-\d{2}/.exec(clean(v))?.[0] ?? '';

/**
 * Whether an approved order belongs on the board `today` (`yyyy-mm-dd`, the
 * server's day). Open orders always do; a finished one only while its
 * delivery day is today or ahead.
 */
export function onPlantBoard(o: PlantOrder, today: string): boolean {
  if (!plantApproved(o)) return false;
  if (!plantFinished(plantStatus(o))) return true;
  const d = ymd(o.deliveryDate);
  return d !== '' && d >= today;
}

export type GroupKind = 'overdue' | 'day' | 'none';

export interface PlantGroup {
  /** 'overdue', 'none', or the `yyyy-mm-dd` of the day. */
  key: string;
  kind: GroupKind;
  /** "Overdue", "Today", "Tomorrow", "Mon 7 Dec", "No delivery date". */
  title: string;
  /** "Thu 3 Dec" under Today and Tomorrow; '' otherwise. */
  date: string;
  /** "This week", "Next week", or '' for later and for the two odd groups. */
  week: string;
  orders: { order: PlantOrder; status: PlantStatus }[];
  /** Orders in the group still to go. */
  open: number;
}

const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** `2026-12-07` → "Mon 7 Dec". */
export function dayLabel(iso: string): string {
  const d = fromIso(iso);
  return `${DAYS[d.getDay()]} ${d.getDate()} ${MONTHS[d.getMonth()]}`;
}

/** "This week", "Next week", or '' — Monday-to-Sunday weeks, as everywhere else. */
export function weekTag(iso: string, today: string): string {
  const thisMonday = isoDate(mondayOf(fromIso(today)));
  const nextMonday = isoDate(addDays(fromIso(thisMonday), 7));
  const after = isoDate(addDays(fromIso(thisMonday), 14));
  if (iso >= thisMonday && iso < nextMonday) return 'This week';
  if (iso >= nextMonday && iso < after) return 'Next week';
  return '';
}

/**
 * The board, grouped. Overdue first (oldest day first), then each delivery
 * day from today on, then orders with no delivery date. Within a group the
 * open orders come before the finished ones, then the newest arrival first
 * when `firstSeen` is given, then by order number.
 */
export function plantGroups(
  orders: PlantOrder[],
  today: string,
  firstSeen: Record<string, number> = {},
): PlantGroup[] {
  const tomorrow = isoDate(addDays(fromIso(today), 1));
  const groups = new Map<string, PlantGroup>();

  for (const order of orders) {
    if (!onPlantBoard(order, today)) continue;
    const status = plantStatus(order);
    const d = ymd(order.deliveryDate);
    let key: string;
    let g: Omit<PlantGroup, 'orders' | 'open'>;
    if (!d) {
      key = 'none';
      g = { key, kind: 'none', title: 'No delivery date', date: '', week: '' };
    } else if (d < today) {
      key = 'overdue';
      g = { key, kind: 'overdue', title: 'Overdue', date: '', week: '' };
    } else {
      key = d;
      const title = d === today ? 'Today' : d === tomorrow ? 'Tomorrow' : dayLabel(d);
      g = { key, kind: 'day', title, date: d === today || d === tomorrow ? dayLabel(d) : '', week: weekTag(d, today) };
    }
    const group = groups.get(key) ?? { ...g, orders: [], open: 0 };
    group.orders.push({ order, status });
    if (!plantFinished(status)) group.open += 1;
    groups.set(key, group);
  }

  const seen = (id: string) => firstSeen[id] ?? 0;
  for (const g of groups.values()) {
    g.orders.sort((a, b) => {
      const fa = plantFinished(a.status) ? 1 : 0;
      const fb = plantFinished(b.status) ? 1 : 0;
      if (fa !== fb) return fa - fb;
      if (g.kind === 'overdue') {
        const da = ymd(a.order.deliveryDate);
        const db = ymd(b.order.deliveryDate);
        if (da !== db) return da < db ? -1 : 1;
      }
      if (seen(a.order.id) !== seen(b.order.id)) return seen(b.order.id) - seen(a.order.id);
      return a.order.id < b.order.id ? -1 : a.order.id > b.order.id ? 1 : 0;
    });
  }

  const rank = (g: PlantGroup) => (g.kind === 'overdue' ? 0 : g.kind === 'day' ? 1 : 2);
  return [...groups.values()].sort((a, b) => rank(a) - rank(b) || (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
}

// ------------------------------------------------------------------ new ---

/** How long an order is marked NEW after it first reaches the board. */
export const NEW_FOR_MS = 3 * 3600_000;

/**
 * When each order on the board was first seen there, kept by the screen
 * between refreshes (and in the browser across reloads).
 *
 * ERPNext keeps no approval time on the order, so "new" is "first seen on
 * this screen". On a screen's very first load there is nothing to compare
 * with: orders booked today count as new then, older ones do not, so a
 * freshly switched-on display does not flag the whole board. Orders that
 * have left the board are forgotten.
 */
export function noteSeen(
  prev: Record<string, number>,
  orders: Pick<PlantOrder, 'id' | 'placedOn'>[],
  now: number,
  today: string,
  firstLoad: boolean,
): { seen: Record<string, number>; arrived: string[] } {
  const seen: Record<string, number> = {};
  const arrived: string[] = [];
  for (const o of orders) {
    if (prev[o.id] != null) {
      seen[o.id] = prev[o.id];
    } else if (firstLoad) {
      seen[o.id] = ymd(o.placedOn) === today ? now : 0;
    } else {
      seen[o.id] = now;
      arrived.push(o.id);
    }
  }
  return { seen, arrived };
}

export function isNew(id: string, seen: Record<string, number>, now: number): boolean {
  const at = seen[id];
  return at != null && at > 0 && now - at < NEW_FOR_MS;
}

/** The counts across the top of the screen. Open orders only. */
export function plantCounts(groups: PlantGroup[], seen: Record<string, number>, now: number, today: string) {
  const tomorrow = isoDate(addDays(fromIso(today), 1));
  let fresh = 0;
  let overdue = 0;
  let dueToday = 0;
  let dueTomorrow = 0;
  let thisWeek = 0;
  let nextWeek = 0;
  for (const g of groups) {
    for (const { order, status } of g.orders) {
      if (isNew(order.id, seen, now)) fresh += 1;
      if (plantFinished(status)) continue;
      if (g.kind === 'overdue') overdue += 1;
      if (g.key === today) dueToday += 1;
      if (g.key === tomorrow) dueTomorrow += 1;
      if (g.week === 'This week') thisWeek += 1;
      if (g.week === 'Next week') nextWeek += 1;
    }
  }
  return { fresh, overdue, dueToday, dueTomorrow, thisWeek, nextWeek };
}

/**
 * The time of day an order was placed, "10:28 am", from its `creation`
 * (the user, 15 Dec 2026: Orders by Date shows when each order came in).
 *
 * Read off the string, not through `Date`: Frappe writes the site's own time
 * (IST) with no zone, and a browser would read it as its own local time. ''
 * when there is no time to show.
 */
export function placedTime(creation: string | undefined): string {
  const m = /^\d{4}-\d{2}-\d{2}[ T](\d{2}):(\d{2})/.exec(creation ?? '');
  if (!m) return '';
  const h = Number(m[1]);
  return `${h % 12 || 12}:${m[2]} ${h < 12 ? 'am' : 'pm'}`;
}
