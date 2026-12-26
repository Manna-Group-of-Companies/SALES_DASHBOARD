/**
 * Orders by Date (12 Dec 2026, the user): pick a day and see every order of
 * it, and take the day as an Excel sheet.
 *
 * Every order of the unit raised on that day - or, switched, due for
 * delivery on it - whatever its status, with its lines. The customer is
 * shown, as on the plant screen (the user, 3 Dec 2026), which this page
 * replaced on the menu the same day the plant screen was hidden.
 *
 * The Excel file has two tabs. The first is production's own format (the
 * user, 26 Dec 2026): each order as a band with its items under it, in the
 * sales rep's colour - `ordersSheet`. The second, Details, is what is on screen: one
 * row per line, the order's facts repeated on each, so it sorts and filters
 * without merged cells.
 */

import { useEffect, useMemo, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { Api } from '@/api/client';
import { UNITS } from '@/api/endpoints';
import { formatDate } from '@/domain/orderRules';
import { PO_STATUS, statusPill } from '@/domain/orderStatus';
import { PLANT_STATUS_LABEL, placedTime, plantStatus, sapNumbers, type PlantOrder } from '@/domain/plantBoard';
import { stampDay, type ApprovalStamp, type OrderApprovals } from '@/domain/orderApprovals';
import { frappeToday } from '@/domain/serverClock';
import { useAppSelector } from '@/store/hooks';
import { selectUser } from '@/store/selectors';
import { Alert, Empty, Input, Segmented, Select } from '@/components/ui';
import { describeReading, stockReading } from '@/domain/stockView';
import { ExportButton, type SheetRow } from '@/features/reports/ExportButton';
import type { StyledSheet } from '@/features/reports/styledWorkbook';
import { ordersSheet } from './ordersSheet';
import '@/components/layout/layout.css';
import '@/features/hr/attendance.css';

type By = 'placed' | 'delivery';

/** An order's state in words: the plant screen's once approved, else its approval status. */
function stateOf(o: PlantOrder): string {
  if ((o.poStatus ?? '').trim() === PO_STATUS.approved) return PLANT_STATUS_LABEL[plantStatus(o)];
  const pill = statusPill(o.poStatus);
  return pill.text.charAt(0) + pill.text.slice(1).toLowerCase();
}

/** What the Excel sheet says beside an order not to be made as it stands; '' once approved. */
function warningOf(o: PlantOrder): string {
  const approved = (o.poStatus ?? '').trim() === PO_STATUS.approved;
  return approved && plantStatus(o) !== 'cancelled' ? '' : stateOf(o);
}

/**
 * Why an order has not reached SAP, in the sync's own words - e.g. a customer
 * with no Manna Treads code. Shown only while SAP does not have it.
 */
function remarkOf(o: PlantOrder): string {
  if (plantStatus(o) !== 'sap_failed') return '';
  return [o.mtSyncError, o.sapSyncError].map((e) => (e ?? '').trim()).filter(Boolean).join(' ');
}

type Step = 'manager' | 'gm';

const UNKNOWN: Record<NonNullable<OrderApprovals['managerUnknown']>, string> = {
  unread: 'Not read',
  too_old: 'Not in history',
};

/**
 * The manager's or the GM's approval in the Excel sheet: "2026-12-19 11:06 am",
 * or "Sent to GM 2026-12-19 11:06 am" for the manager's escalation; '' for a
 * step the order did not take, "Not in history" where the trail is too short.
 */
function stampCell(a: OrderApprovals | undefined, step: Step): string {
  if (!a) return '';
  const s = a[step];
  if (!s) return step === 'manager' && a.managerUnknown ? UNKNOWN[a.managerUnknown] : '';
  const when = `${stampDay(s.at)} ${placedTime(s.at)}`.trim();
  return s.kind === 'sent_to_gm' ? `Sent to GM ${when}` : when;
}

/**
 * One approval in the table: the time, the day too when it was not the
 * order's own day, and who. A step the order did not take is a dash.
 */
function StampCell({ stamp, placedOn, unknown }: { stamp: ApprovalStamp | null; placedOn: string; unknown?: string }) {
  if (!stamp) {
    return unknown ? <span className="tiny dim">{unknown}</span> : <span className="dim">—</span>;
  }
  const day = stampDay(stamp.at);
  return (
    <>
      <div>{placedTime(stamp.at) || '—'}</div>
      {day && day !== placedOn && <div className="tiny dim">{formatDate(day)}</div>}
      {stamp.kind === 'sent_to_gm' && <div className="tiny dim">Sent to GM</div>}
      {stamp.by && <div className="tiny dim">{stamp.by}</div>}
    </>
  );
}

const kg = (n: number) => (Number.isFinite(n) ? Math.round(n * 100) / 100 : 0);

export function OrdersByDatePage() {
  const user = useAppSelector(selectUser);
  const navigate = useNavigate();
  const [day, setDay] = useState(() => frappeToday());
  const [by, setBy] = useState<By>('placed');
  const [unit, setUnit] = useState<string>(user?.productionUnit ?? '');
  const [orders, setOrders] = useState<PlantOrder[]>([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) return;
    let live = true;
    setLoading(true);
    setError(null);
    Api.production
      .listOrdersForDay(day, by, unit || undefined)
      .then((r) => live && setOrders(r))
      .catch((e: unknown) => live && setError(e instanceof Error ? e.message : 'Could not read the orders.'))
      .finally(() => live && setLoading(false));
    return () => {
      live = false;
    };
  }, [day, by, unit]);

  const totalKg = useMemo(
    () => orders.reduce((n, o) => n + (o.lines ?? []).filter((l) => l.unit === 'kg').reduce((m, l) => m + l.weight, 0), 0),
    [orders],
  );

  const detailRows = (): SheetRow[] =>
    orders.flatMap((o) => {
      const head = {
        Order: o.id,
        'SAP order': sapNumbers(o),
        'Order date': o.placedOn,
        'Order time': placedTime(o.placedAt),
        'Manager approved': stampCell(o.approvals, 'manager'),
        'Manager approved by': o.approvals?.manager?.by ?? '',
        'GM approved': stampCell(o.approvals, 'gm'),
        'GM approved by': o.approvals?.gm?.by ?? '',
        'Delivery date': o.deliveryDate ?? '',
        Customer: o.customerName,
        Rep: o.rep,
        Route: o.route,
        Unit: o.unit ?? '',
        Status: stateOf(o),
        Remark: remarkOf(o),
      };
      const lines = o.lines ?? [];
      if (!lines.length) return [{ ...head, 'Item No.': '', Item: o.lines === null ? '(items not read)' : '' }];
      return lines.map((l) => ({
        ...head,
        'Item No.': l.itemCode,
        Item: l.itemName,
        Packed: l.packs || undefined,
        Kg: l.unit === 'kg' ? kg(l.weight) : undefined,
        Litres: l.unit === 'L' ? kg(l.weight) : undefined,
        'Packing note': l.packingNote || undefined,
      }));
    });

  // The belts and the stock are read when the button is pressed. Either may
  // fail without losing the sheet: its cells then say "not read".
  const workbook = async (): Promise<StyledSheet[]> => {
    const codes = orders.flatMap((o) => (o.lines ?? []).map((l) => l.itemCode)).filter(Boolean);
    const [belts, shelf, { plainSheet }] = await Promise.all([
      Api.production.listBeltFacts(codes).catch(() => null),
      Api.sales.listMinimumStock().catch(() => null),
      import('@/features/reports/styledWorkbook'),
    ]);
    const stock =
      shelf &&
      new Map(
        shelf.map((s): [string, string] => {
          const r = stockReading(s, user?.role);
          return [s.itemCode, r ? describeReading(r) : ''];
        }),
      );
    return [
      ordersSheet({ name: `Orders ${day}`, orders, belts, stock, warning: warningOf }),
      plainSheet('Details', detailRows()),
    ];
  };

  return (
    <div>
      <div className="page-head">
        <div className="page-head__title grow">Orders by Date</div>
        <div className="cal__nav">
          <ExportButton
            label="Excel"
            filename={`orders-${by === 'delivery' ? 'due' : 'raised'}-${day}${unit ? `-${unit.replace(/\s+/g, '-')}` : ''}.xlsx`}
            workbook={workbook}
            disabled={loading || orders.length === 0}
          />
        </div>
      </div>

      <div className="cal__toolbar" style={{ display: 'flex', gap: 10, flexWrap: 'wrap', alignItems: 'center', marginBottom: 14 }}>
        <Input
          type="date"
          compact
          value={day}
          onChange={(e) => setDay(e.target.value)}
          aria-label="Date"
        />
        <Segmented<By>
          ariaLabel="Which date"
          value={by}
          onChange={setBy}
          options={[
            { value: 'placed', label: 'Order date' },
            { value: 'delivery', label: 'Delivery date' },
          ]}
        />
        <Select compact value={unit} onChange={(e) => setUnit(e.target.value)} aria-label="Unit">
          <option value="">Every unit</option>
          {UNITS.map((u) => (
            <option key={u} value={u}>
              {u}
            </option>
          ))}
        </Select>
        {!loading && orders.length > 0 && (
          <span className="small dim">
            {orders.length} {orders.length === 1 ? 'order' : 'orders'}
            {totalKg > 0 ? ` · ${kg(totalKg).toLocaleString('en-IN')} kg` : ''}
          </span>
        )}
      </div>

      {error && (
        <Alert tone="danger" title="Could not read the orders">
          {error}
        </Alert>
      )}

      {loading && <Empty icon="◔" title="Loading…" />}

      {!loading && !error && orders.length === 0 && (
        <Empty
          icon="—"
          title={`No orders ${by === 'delivery' ? 'due on' : 'raised on'} ${formatDate(day)}`}
        />
      )}

      {!loading && orders.length > 0 && (
        <div className="table-wrap">
          <table className="table">
            <thead>
              <tr>
                <th>Order</th>
                <th>Placed</th>
                <th>Manager approved</th>
                <th>GM approved</th>
                <th>Customer</th>
                <th>Rep · Route</th>
                <th>Delivery</th>
                <th>Status</th>
                <th>Items</th>
              </tr>
            </thead>
            <tbody>
              {orders.map((o) => (
                <tr key={o.id} style={{ cursor: 'pointer' }} onClick={() => navigate(`/production/${encodeURIComponent(o.id)}`)}>
                  <td>
                    <div className="mono">{o.id}</div>
                    {sapNumbers(o) && <div className="tiny dim">{sapNumbers(o)}</div>}
                  </td>
                  {/* The time it came in (the user, 15 Dec 2026); the day too
                      when the page is listing a delivery date. */}
                  <td style={{ whiteSpace: 'nowrap' }}>
                    <div>{placedTime(o.placedAt) || '—'}</div>
                    {by === 'delivery' && <div className="tiny dim">{formatDate(o.placedOn)}</div>}
                  </td>
                  {/* When the manager and the GM approved it (the user,
                      19 Dec 2026), from orderApprovals. */}
                  <td style={{ whiteSpace: 'nowrap' }}>
                    <StampCell
                      stamp={o.approvals?.manager ?? null}
                      placedOn={o.placedOn}
                      unknown={o.approvals?.managerUnknown && UNKNOWN[o.approvals.managerUnknown]}
                    />
                  </td>
                  <td style={{ whiteSpace: 'nowrap' }}>
                    <StampCell stamp={o.approvals?.gm ?? null} placedOn={o.placedOn} />
                  </td>
                  <td>{o.customerName}</td>
                  <td>
                    <div>{o.rep}</div>
                    <div className="tiny dim">{o.route}</div>
                  </td>
                  <td>{formatDate(o.deliveryDate ?? '')}</td>
                  <td style={{ maxWidth: 240 }}>
                    <div>{stateOf(o)}</div>
                    {remarkOf(o) && <div className="tiny" style={{ color: 'var(--danger)' }}>{remarkOf(o)}</div>}
                  </td>
                  <td>
                    {o.lines === null ? (
                      <span className="tiny dim">Items could not be read</span>
                    ) : (
                      o.lines.map((l, i) => (
                        <div key={i} className="small">
                          {l.itemName}
                          <span className="dim">
                            {l.packs ? ` · ${l.packs}` : ''} · {kg(l.weight)} {l.unit}
                          </span>
                        </div>
                      ))
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
