/**
 * B1 — Production dashboard, the queue.
 *
 * WHAT IS ON IT (7 December 2026)
 *
 * Every approved order, whether or not SAP has it yet, with the order that
 * has to be delivered soonest at the top — see `domain/productionQueue.ts`.
 * From 24 September 2026 until that day it listed only orders SAP had, a week
 * (by the day raised) at a time.
 *
 * Each row carries the order's stage track, the same one the managers see
 * (`orderTrack.ts`): manager approval, GM approval, SAP, pick list, invoice,
 * and who the next step waits on.
 *
 * The read is bounded to orders raised in the last 13 weeks.
 *
 * Dispatch planning is parked, on instruction, so this screen no longer links
 * to it.
 *
 * The order leads each row — its SAP numbers once SAP has it — with the rep
 * who sold it and the route beneath — never the customer (26 Sep 2026, the
 * user: production sees "only the orders and the sales user who put the
 * orders, just like in SAP").
 */

import { useEffect, useMemo, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import type { ProductionOrderRow } from '@/domain/types';
import { formatDate } from '@/domain/orderRules';
import { statusPill } from '@/domain/orderStatus';
import { sapNumbers } from '@/domain/plantBoard';
import {
  inProductionQueue,
  inQueueView,
  queueGroups,
  queueOverdue,
  queueState,
  sortQueue,
  QUEUE_STATE_LABEL,
  QUEUE_VIEWS,
  QUEUE_VIEW_LABEL,
  type QueueState,
  type QueueView,
} from '@/domain/productionQueue';
import { addDays, isoDate } from '@/domain/weeks';
import { frappeToday } from '@/domain/serverClock';
import { OrderTrackLine, usePickListsByOrder } from '@/features/orders/OrderTrack';
import { Api } from '@/api/client';
import { UNITS } from '@/api/endpoints';
import { useAppSelector } from '@/store/hooks';
import { selectUser } from '@/store/selectors';
import { Alert, Badge, Empty, Input, Segmented, Select, type BadgeTone } from '@/components/ui';
import { money } from '@/components/common/format';
import { ORDER_SYNC, SapSyncButton } from '@/components/common/SapSyncButton';
import { WebPushSwitch } from '@/push/WebPushSwitch';
import '@/components/layout/layout.css';
import '@/features/hr/attendance.css';
import '@/components/common/status.css';
import '@/features/orders/orders.css';
import './productionQueue.css';

/** How far back the read goes, by the day the order was raised. */
const WEEKS = 13;

const STATE_TONE: Record<QueueState, BadgeTone> = {
  to_approve: 'warn',
  approved: 'neutral',
  in_sap: 'info',
  dispatched: 'ok',
  cancelled: 'danger',
  rejected: 'danger',
};

interface Row {
  id: string;
  placedOn: string;
  deliveryDate?: string;
  r: ProductionOrderRow;
  state: QueueState;
}

export function ProductionQueuePage() {
  const user = useAppSelector(selectUser);
  const navigate = useNavigate();

  const [rows, setRows] = useState<ProductionOrderRow[]>([]);
  /*
   * Scoped to this manager's own unit by default, from
   * `User.custom_production_company` — Ajith is "Manna Treads", Saju is "Manna
   * Tyre Retreads", Renjith is "Manna Tyres UAE". Defaulting to every unit
   * would put three factories' work on one floor's screen.
   */
  const [unit, setUnit] = useState<string>(user?.productionUnit ?? '');
  const [view, setView] = useState<QueueView>('open');
  /** Today on the server's clock, known once a response has set it. */
  const [today, setToday] = useState('');
  const [query, setQuery] = useState('');
  const [tick, setTick] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    setLoading(true);
    setError(null);
    // A coarse bound on the read, from the browser's clock; a day either way
    // does not matter. "Overdue" is judged on the server's clock, below.
    const since = isoDate(addDays(new Date(), -7 * WEEKS));
    Api.production
      .listQueue(unit || undefined, since)
      .then((r) => {
        if (!live) return;
        setRows(r);
        setToday(frappeToday());
      })
      .catch((e: unknown) => {
        if (live) setError(e instanceof Error ? e.message : 'Could not read the queue.');
      })
      .finally(() => {
        if (live) setLoading(false);
      });
    return () => {
      live = false;
    };
  }, [tick, unit]);

  // A notification (app/server/push_production.py) means a new order: read
  // the queue again so it is on screen when the chime sounds.
  useEffect(() => {
    if (!('serviceWorker' in navigator)) return;
    const onPush = (e: MessageEvent) => {
      if (e.data && e.data.type === 'manna-push') setTick((t) => t + 1);
    };
    navigator.serviceWorker.addEventListener('message', onPush);
    return () => navigator.serviceWorker.removeEventListener('message', onPush);
  }, []);

  /** Every order read, earliest delivery first. Every count and filter works from this. */
  const all = useMemo<Row[]>(
    () =>
      sortQueue(
        rows
          .filter(inProductionQueue)
          .map((r) => ({ id: r.id, placedOn: r.placedOn, deliveryDate: r.deliveryDate, r, state: queueState(r) })),
      ),
    [rows],
  );

  const counts = useMemo(() => {
    const c: Record<QueueView, number> = { open: 0, dispatched: 0, closed: 0, all: all.length };
    for (const x of all) for (const v of QUEUE_VIEWS) if (v !== 'all' && inQueueView(x.state, v)) c[v] += 1;
    return c;
  }, [all]);

  // A change after approval matters only while the order is still to be made.
  const changed = useMemo(
    () => all.filter((x) => (x.state === 'in_sap' || x.state === 'approved') && x.r.changedAfterApproval).length,
    [all],
  );

  const overdue = useMemo(
    () => all.filter((x) => queueOverdue(x.state, x.deliveryDate, today)).length,
    [all, today],
  );

  const shown = useMemo(() => {
    let list = all.filter((x) => inQueueView(x.state, view));
    const q = query.trim().toLowerCase();
    if (q) {
      list = list.filter(
        (x) =>
          x.r.id.toLowerCase().includes(q) ||
          x.r.route.toLowerCase().includes(q) ||
          x.r.rep.toLowerCase().includes(q) ||
          (x.r.sap.salesOrder ?? '').toLowerCase().includes(q) ||
          (x.r.sap.mtSalesOrder ?? '').toLowerCase().includes(q),
      );
    }
    return list;
  }, [all, view, query]);

  /** What is shown, under one heading per delivery day. */
  const groups = useMemo(() => queueGroups(shown, today), [shown, today]);

  const pickLists = usePickListsByOrder(
    useMemo(() => all.map((x) => x.id), [all]),
    tick,
  );

  if (!user) return null;

  return (
    <div>
      <div className="page-head">
        <div className="page-head__title grow">Production</div>
        <div className="cal__nav">
          <SapSyncButton target={ORDER_SYNC} onSynced={() => setTick((t) => t + 1)} />
        </div>
      </div>

      {error && (
        <Alert tone="danger" title="Could not load orders">
          {error}
        </Alert>
      )}

      <WebPushSwitch role={user?.role} />

      {/* State counts are on the filter below; only a change needs a banner. */}
      {overdue > 0 && (
        <div style={{ marginBottom: 14 }}>
          <Alert
            tone="danger"
            title={`${overdue} ${overdue === 1 ? 'order is' : 'orders are'} past the delivery date`}
          />
        </div>
      )}
      {changed > 0 && (
        <div style={{ marginBottom: 14 }}>
          <Alert
            tone="warn"
            title={`${changed} ${changed === 1 ? 'order' : 'orders'} changed after approval`}
          />
        </div>
      )}

      <div className="cal__toolbar">
        <Segmented
          ariaLabel="Orders shown"
          value={view}
          onChange={setView}
          options={QUEUE_VIEWS.map((v) => ({ value: v, label: `${QUEUE_VIEW_LABEL[v]} (${counts[v]})` }))}
        />
        <Select value={unit} onChange={(e) => setUnit(e.target.value)} aria-label="Unit">
          <option value="">All units</option>
          {UNITS.map((u) => (
            <option key={u} value={u}>
              {u}
            </option>
          ))}
        </Select>
        <Input
          placeholder="Search order, SAP no., rep, route"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          aria-label="Search orders"
        />
      </div>

      {loading && <Empty icon="◔" title="Loading…" />}

      {!loading && !error && shown.length === 0 && (
        <Empty icon="—" title={all.length ? 'No matching orders' : 'No orders'} />
      )}

      {!loading && shown.length > 0 && (
        <div className="pq">
          {groups.map((g) => (
            <section key={g.key} className={`pq__group is-${g.kind}`}>
              <h2 className="pq__ghead">
                <span className="pq__gtitle">{g.title}</span>
                {g.date && <span className="pq__gdate">{g.date}</span>}
                <span className="pq__gcount">
                  {g.rows.length} {g.rows.length === 1 ? 'order' : 'orders'}
                </span>
              </h2>

              <div className="orders__list">
                {g.rows.map(({ r, state: s }) => {
                  const sap = sapNumbers({ mtSalesOrder: r.sap.mtSalesOrder, sapSalesOrder: r.sap.salesOrder });
                  const late = queueOverdue(s, r.deliveryDate, today);
                  // Before SAP, say exactly whose approval it waits on.
                  const label =
                    s === 'to_approve' ? statusPill(r.poStatus).text : QUEUE_STATE_LABEL[s].toUpperCase();
                  const open = () => navigate(`/production/${r.id}`);
                  return (
                    <div
                      key={r.id}
                      // A cancelled order stays readable but steps back, so the
                      // live work is what the eye lands on.
                      className={`ordrow pq__row${s === 'cancelled' || s === 'rejected' ? ' is-off' : ''}${late ? ' is-late' : ''}`}
                      role="button"
                      tabIndex={0}
                      onClick={open}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter' || e.key === ' ') {
                          e.preventDefault();
                          open();
                        }
                      }}
                    >
                      <div className="ordrow__top">
                        <span className="ordrow__party">
                          <span className={s === 'cancelled' ? 'pq__struck' : undefined}>
                            {sap ? (
                              <>
                                SAP order <span className="mono">{sap}</span>
                              </>
                            ) : (
                              <span className="mono">{r.id}</span>
                            )}
                          </span>
                          <Badge tone={STATE_TONE[s]}>{label}</Badge>
                          {(s === 'in_sap' || s === 'approved') && r.changedAfterApproval && (
                            <Badge tone="danger">CHANGED</Badge>
                          )}
                        </span>
                        <b className="num">{money(r.total, 0)}</b>
                      </div>

                      <div className="ordrow__meta">
                        {r.rep ? (
                          <>
                            Sold by <b>{r.rep}</b>
                          </>
                        ) : (
                          <span className="dim">No rep</span>
                        )}{' '}
                        · <span className={r.route === 'No route set' ? 'dim' : ''}>{r.route}</span> ·{' '}
                        <span className="mono">{r.id}</span> · Raised {formatDate(r.placedOn)}
                      </div>

                      <div className="pq__due">
                        <span className={`pq__date${late ? ' is-late' : ''}`}>
                          Deliver by {r.deliveryDate ? formatDate(r.deliveryDate) : 'not set'}
                        </span>
                        {late && <Badge tone="danger">OVERDUE</Badge>}
                        <span className="pq__extra">
                          {r.productionFinishDate ? `est. finish ${formatDate(r.productionFinishDate)}` : ''}
                          {r.productionFinishDate && r.editCount > 0 ? ' · ' : ''}
                          {/*
                            How often the rep has changed this order. The floor
                            is building to whatever it says now, and an order
                            rewritten several times is worth checking the spec
                            on rather than trusting from memory. Silent at
                            zero, which is most orders.
                          */}
                          {r.editCount > 0 && `edited ${r.editCount} ${r.editCount === 1 ? 'time' : 'times'}`}
                        </span>
                        {s === 'dispatched' && r.sap.invoice && (
                          <span className="pq__extra">
                            Invoice <b className="mono">{r.sap.invoice}</b>
                            {r.sap.invoiceDate ? ` · ${formatDate(r.sap.invoiceDate)}` : ''}
                          </span>
                        )}
                      </div>

                      {/* Manager, GM, SAP, pick list, invoice — and who the next step waits on. */}
                      <OrderTrackLine order={r.track} lists={pickLists[r.id] ?? null} />
                    </div>
                  );
                })}
              </div>
            </section>
          ))}
        </div>
      )}
    </div>
  );
}
