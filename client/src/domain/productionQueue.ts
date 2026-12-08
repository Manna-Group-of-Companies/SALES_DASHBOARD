/**
 * What the production manager's queue holds, and how each order reads on it.
 *
 * DECIDED 7 DECEMBER 2026
 *
 * **Every APPROVED order is in the queue**, from the moment of approval,
 * whether or not SAP has it yet (`custom_po_status = PO Approved - Ready for
 * SAP`, the plant screen's rule). The user first asked for every order from
 * the app, then the same day settled on approved ones only. From 24 September
 * 2026 until that day an order was listed only once SAP had it, so an
 * approved order whose push was slow or had failed was invisible to the
 * floor. An order SAP was sent before approval (18 and 23 Nov 2026) is not
 * approved and is not listed.
 *
 * **Earliest delivery first.** The list is ordered by the day the order is to
 * be delivered, not by when it was raised: whatever has to leave soonest is at
 * the top, an overdue order above today's. Orders with no delivery date come
 * after the dated ones. Finished orders (dispatched, cancelled) sit below
 * everything still to deliver, latest delivery first.
 *
 * **An order SAP cancels stays in the queue, marked Cancelled in SAP.** It
 * does not vanish. A production manager who planned for it needs to see that
 * it has gone, and a row that silently disappears reads as a glitch.
 *
 * The states are read only from fields the apps, the sync and B1iF write, with
 * the plant screen's precedence (`plantBoard.ts`): cancelled outranks
 * everything, then an invoice means Dispatched (a delivery is not dispatch —
 * `sap_order_state.json`), then whether either SAP has the order, and only
 * then the approval status. This file adds no rule of its own about money,
 * approval or stock — only which rows one dashboard screen lists, and in what
 * order.
 */

import { PO_STATUS } from './orderStatus';
import { cancelledInSap } from './sapOrderState';
import { addDays, fromIso, isoDate } from './weeks';

export type QueueState = 'to_approve' | 'approved' | 'in_sap' | 'dispatched' | 'cancelled' | 'rejected';

export const QUEUE_STATE_LABEL: Record<QueueState, string> = {
  to_approve: 'Waiting for approval',
  approved: 'Approved · going to SAP',
  in_sap: 'Pushed to SAP',
  dispatched: 'Dispatched',
  cancelled: 'Cancelled in SAP',
  rejected: 'Rejected',
};

/** What the queue reads about one order. All of it the order's own fields. */
export interface QueueFacts {
  /** `custom_po_status`. */
  poStatus?: string | null;
  sap: {
    /** Hi-Tech SAP's DocNum. */
    salesOrder?: string | null;
    salesOrderStatus?: string | null;
    invoice?: string | null;
    /** Manna Treads SAP's DocNum. */
    mtSalesOrder?: string | null;
    mtInvoice?: string | null;
    /** B1iF's: In SAP, Partially Picked, Picked, Partially Dispatched, Dispatched, Cancelled. */
    orderStatus?: string | null;
  };
}

const clean = (v: string | null | undefined): string => {
  const s = (v ?? '').trim();
  return s === 'null' || s === 'undefined' ? '' : s;
};

/** Whether an order belongs in the production queue at all: approved in ERPNext. */
export function inProductionQueue(o: Pick<QueueFacts, 'poStatus'>): boolean {
  return clean(o.poStatus) === PO_STATUS.approved;
}

/**
 * How an order reads. The queue only ever holds approved orders, so
 * `to_approve` and `rejected` are seen on an order's own page alone (it can be
 * opened by its link whatever its status).
 *
 *
 * Cancellation first: it is the later fact and the terminal one, and a
 * cancelled order may still carry fields from before. Then the invoice, then
 * SAP having the order at all (either company) — SAP is what the floor works
 * from, so an order SAP holds reads Pushed to SAP whatever ERPNext's approval
 * status says. Before SAP, the approval status decides.
 */
export function queueState(o: QueueFacts): QueueState {
  const b1if = clean(o.sap.orderStatus);
  if (cancelledInSap({ salesOrderStatus: o.sap.salesOrderStatus }) || b1if === 'Cancelled') return 'cancelled';
  if (clean(o.sap.invoice) || clean(o.sap.mtInvoice) || b1if === 'Dispatched') return 'dispatched';
  if (clean(o.sap.salesOrder) || clean(o.sap.mtSalesOrder)) return 'in_sap';
  const po = clean(o.poStatus);
  if (po === PO_STATUS.rejected) return 'rejected';
  if (po === PO_STATUS.approved) return 'approved';
  return 'to_approve';
}

/** Still to be delivered: not dispatched, cancelled or rejected. */
export function queueOpen(s: QueueState): boolean {
  return s === 'to_approve' || s === 'approved' || s === 'in_sap';
}

/** The views the screen offers. `open` is what the floor has to deliver. */
export type QueueView = 'open' | 'dispatched' | 'closed' | 'all';

export const QUEUE_VIEWS: QueueView[] = ['open', 'dispatched', 'closed', 'all'];

export const QUEUE_VIEW_LABEL: Record<QueueView, string> = {
  open: 'To deliver',
  dispatched: 'Dispatched',
  closed: 'Cancelled',
  all: 'All',
};

export function inQueueView(s: QueueState, view: QueueView): boolean {
  if (view === 'all') return true;
  if (view === 'open') return queueOpen(s);
  if (view === 'dispatched') return s === 'dispatched';
  return s === 'cancelled' || s === 'rejected';
}

const ymd = (v: string | null | undefined): string => /^\d{4}-\d{2}-\d{2}/.exec(clean(v))?.[0] ?? '';

/** Open, and its delivery day is before `today` (`yyyy-mm-dd`, the server's day). */
export function queueOverdue(s: QueueState, deliveryDate: string | null | undefined, today: string): boolean {
  const d = ymd(deliveryDate);
  return queueOpen(s) && d !== '' && today !== '' && d < today;
}

export interface QueueSortRow {
  id: string;
  placedOn?: string | null;
  deliveryDate?: string | null;
  state: QueueState;
}

/**
 * The queue's order. Orders still to deliver first, earliest delivery day at
 * the top, the undated after the dated; orders due the same day in the order
 * they were raised. Then the finished ones, latest delivery day first.
 */
export function sortQueue<T extends QueueSortRow>(rows: T[]): T[] {
  const cmp = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);
  return [...rows].sort((a, b) => {
    const oa = queueOpen(a.state);
    const ob = queueOpen(b.state);
    if (oa !== ob) return oa ? -1 : 1;
    const da = ymd(a.deliveryDate);
    const db = ymd(b.deliveryDate);
    if (da !== db) {
      if (!da) return 1;
      if (!db) return -1;
      return oa ? cmp(da, db) : cmp(db, da);
    }
    return cmp(ymd(a.placedOn), ymd(b.placedOn)) || cmp(a.id, b.id);
  });
}

// ----------------------------------------------------------- day groups ---

export type QueueGroupKind = 'overdue' | 'today' | 'day' | 'none' | 'finished';

export interface QueueGroup<T> {
  /** 'overdue', 'none', 'finished', or the `yyyy-mm-dd` of the day. */
  key: string;
  kind: QueueGroupKind;
  /** "Overdue", "Today", "Tomorrow", "Thu 10 Dec", "No delivery date", "Dispatched and cancelled". */
  title: string;
  /** "Tue 8 Dec" beside Today and Tomorrow; '' otherwise. */
  date: string;
  rows: T[];
}

const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const dayLabel = (iso: string): string => {
  const d = fromIso(iso);
  return `${DAYS[d.getDay()]} ${d.getDate()} ${MONTHS[d.getMonth()]}`;
};

/**
 * The queue under one heading per delivery day, in `sortQueue`'s order:
 * Overdue, Today, Tomorrow, each later day, No delivery date, and last the
 * finished orders together. `today` is the server's day; while it is not
 * known ('') nothing is called overdue, today or tomorrow.
 */
export function queueGroups<T extends QueueSortRow>(rows: T[], today: string): QueueGroup<T>[] {
  const tomorrow = today ? isoDate(addDays(fromIso(today), 1)) : '';
  const out: QueueGroup<T>[] = [];
  for (const row of sortQueue(rows)) {
    const d = ymd(row.deliveryDate);
    let g: Omit<QueueGroup<T>, 'rows'>;
    if (!queueOpen(row.state)) g = { key: 'finished', kind: 'finished', title: 'Dispatched and cancelled', date: '' };
    else if (!d) g = { key: 'none', kind: 'none', title: 'No delivery date', date: '' };
    else if (today && d < today) g = { key: 'overdue', kind: 'overdue', title: 'Overdue', date: '' };
    else if (d === today) g = { key: d, kind: 'today', title: 'Today', date: dayLabel(d) };
    else if (d === tomorrow) g = { key: d, kind: 'day', title: 'Tomorrow', date: dayLabel(d) };
    else g = { key: d, kind: 'day', title: dayLabel(d), date: '' };
    const last = out[out.length - 1];
    if (last && last.key === g.key) last.rows.push(row);
    else out.push({ ...g, rows: [row] });
  }
  return out;
}
