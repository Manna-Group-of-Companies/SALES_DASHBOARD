/**
 * When the manager and the GM approved an order (the user, 19 Dec 2026:
 * Orders by Date shows both beside the time the order was placed).
 *
 * WHERE EACH COMES FROM
 *
 * **The GM** stamps the order: `custom_gm_approved_by` (a display name) and
 * `custom_gm_approved_on` (site time), written by the GM's approval on both
 * the dashboard (`decideSalesOrder`) and the phone, and cleared by a
 * rejection or a fresh escalation - so a stamp is an approval that stands.
 *
 * **The manager** stamps nothing. Their approval only moves
 * `custom_po_status` to `PO Approved - Ready for SAP` (and locks the rates),
 * so the only record of when, and by whom, is ERPNext's own version trail
 * for the order: the save whose changes include that move, its `creation`
 * and its `owner`.
 *
 * Since 7 Dec 2026 the GM's approval is also the push to SAP, so on an order
 * the manager escalated the move to approved is the GM's save, not the
 * manager's (it carries `custom_gm_approved_on` in the same change). The
 * manager's step on such an order was sending it to the GM, and that is
 * what is shown for them - never the GM's push passed off as the manager's.
 * Before 7 Dec the GM handed the order back and the manager pushed it; that
 * push is the manager's approval.
 *
 * Nothing is guessed: a step with no record shows nothing.
 */
import { PO_STATUS } from './orderStatus';

/** One row of Frappe's `Version` for the order, as `get_docinfo` lists it. */
export interface VersionEntry {
  owner: string;
  /** Site time, "2026-12-19 11:06:12.345678". */
  creation: string;
  /** JSON (string or parsed): `{ changed: [[field, from, to], ...], ... }`. */
  data: unknown;
}

export interface ApprovalStamp {
  /** Site time, "2026-12-19 11:06:12". */
  at: string;
  /** A display name, or '' when not recorded. */
  by: string;
  /** `sent_to_gm`: the manager's step on an order the GM then approved. */
  kind: 'approved' | 'sent_to_gm';
}

export interface OrderApprovals {
  manager: ApprovalStamp | null;
  gm: ApprovalStamp | null;
  /**
   * Why the manager's step is unknown rather than not taken: the trail could
   * not be read (`unread`), or the order is approved but the save that
   * approved it is older than the versions read (`too_old`) - ERPNext hands
   * back only the most recent few.
   */
  managerUnknown?: 'unread' | 'too_old';
}

/** How many versions `get_docinfo` returns at most (Frappe's `get_versions`). */
export const DOCINFO_VERSION_LIMIT = 10;

const PO_FIELD = 'custom_po_status';
const GM_ON_FIELD = 'custom_gm_approved_on';

type Change = [string, unknown, unknown];

function changesOf(data: unknown): Change[] {
  let d = data;
  if (typeof d === 'string') {
    try {
      d = JSON.parse(d);
    } catch {
      return [];
    }
  }
  const changed = (d as { changed?: unknown } | null)?.changed;
  return Array.isArray(changed) ? changed.filter((c): c is Change => Array.isArray(c) && c.length >= 3) : [];
}

const text = (v: unknown) => String(v ?? '').trim();

/**
 * The manager's and the GM's approval of one order.
 *
 * `versions` null means the trail could not be read: the GM's stamp, which is
 * on the order, is still given. `nameOf` turns a version's `owner` (the login)
 * into a display name.
 */
export function orderApprovals(
  order: { poStatus: string; gmApprovedBy?: string; gmApprovedOn?: string },
  versions: VersionEntry[] | null,
  nameOf: (owner: string) => string = (o) => o,
): OrderApprovals {
  const gmOn = text(order.gmApprovedOn);
  const gm: ApprovalStamp | null = gmOn
    ? { at: gmOn, by: text(order.gmApprovedBy), kind: 'approved' }
    : null;

  if (versions === null) return { manager: null, gm, managerUnknown: 'unread' };

  // Oldest first, each with the status move it made, if it made one.
  const moves = versions
    .map((v) => {
      const changes = changesOf(v.data);
      const po = changes.find((c) => c[0] === PO_FIELD);
      return {
        at: text(v.creation),
        owner: text(v.owner),
        to: po ? text(po[2]) : null,
        gmSave: changes.some((c) => c[0] === GM_ON_FIELD && text(c[2]) !== ''),
      };
    })
    .filter((m) => m.to !== null && m.at)
    .sort((a, b) => a.at.localeCompare(b.at));

  const stamp = (m: (typeof moves)[number], kind: ApprovalStamp['kind']): ApprovalStamp => ({
    at: m.at,
    by: m.owner ? nameOf(m.owner) : '',
    kind,
  });
  const lastTo = (status: string, before?: string) =>
    [...moves].reverse().find((m) => m.to === status && (before === undefined || m.at <= before));

  const status = text(order.poStatus);

  // Approved now: the latest move to approved is the approval that stands.
  if (status === PO_STATUS.approved) {
    const push = lastTo(PO_STATUS.approved);
    if (push && !push.gmSave) return { manager: stamp(push, 'approved'), gm };
    if (push && push.gmSave) {
      // The GM pushed it; the manager's step was the escalation before.
      const sent = lastTo(PO_STATUS.pendingGm, push.at);
      return { manager: sent ? stamp(sent, 'sent_to_gm') : null, gm };
    }
    // Approved, but the approving save is older than what was read.
    return versions.length >= DOCINFO_VERSION_LIMIT
      ? { manager: null, gm, managerUnknown: 'too_old' }
      : { manager: null, gm };
  }

  // With the GM, or back from the GM awaiting the manager's push (before
  // 7 Dec 2026): the manager has sent it on, not approved it.
  if (status === PO_STATUS.pendingGm || status === PO_STATUS.finalApproval) {
    const sent = lastTo(PO_STATUS.pendingGm);
    return { manager: sent ? stamp(sent, 'sent_to_gm') : null, gm };
  }

  // Not approved (waiting, rejected, not sent): no approval stands.
  return { manager: null, gm };
}

/** A stamp's day, "2026-12-19", to compare with the order's own date. */
export function stampDay(at: string): string {
  return /^\d{4}-\d{2}-\d{2}/.exec(at)?.[0] ?? '';
}

/** A version owner (a login, usually an email) as a name, when nothing better is known. */
export function ownerName(owner: string): string {
  const o = owner.trim();
  if (!o.includes('@')) return o;
  const local = o.split('@')[0].replace(/[._-]+/g, ' ').trim();
  return local.replace(/\b\w/g, (c) => c.toUpperCase());
}
