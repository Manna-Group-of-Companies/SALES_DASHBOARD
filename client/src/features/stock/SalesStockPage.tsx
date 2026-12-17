/**
 * What is in stock, and what can be promised.
 *
 * The only stock screen left. There were four — this one, the production
 * manager's "what should we make next", the stock manager's ledger and their
 * replenishment page — and the other three read the minimum-stock doctypes,
 * removed on 17 September 2026. This one reads SAP.
 *
 * Six columns became two, and the four that went are worth naming so nobody
 * puts them back:
 *
 *   - **On the shelf** and **Booked** were gross stock and what reps had
 *     reserved off it. SAP reports *available to promise* — on hand, less what
 *     it has committed to open orders — so the two are already netted. Showing
 *     a booked figure beside it invites the reader to subtract it twice.
 *   - **Minimum** was the level the shelf was meant to hold. All 129 rows on
 *     the site carried zero, so the column, the "Minimum held" tile and the
 *     alarms built on it had never had anything to say.
 *   - **Being made** was a production run recorded against the pool. Runs are
 *     raised in SAP against a sales order now, and the sync brings the stage
 *     back onto the order's own lines, where the person waiting on it looks.
 *
 * WHO SEES WHAT (24 September 2026)
 *
 * An item with both weight UDFs reads as rolls and belts to everyone. An item
 * missing either reads in kilograms to a sales manager and is left off this
 * page for every other role — see `domain/stockView.ts` for why. The manager
 * is also the one who can get the UDFs filled in, so the page tells them how
 * many items their reps cannot see.
 *
 * It is read-only apart from "Reload from SAP", which only asks the office
 * server to fetch; it writes no stock itself.
 *
 * APP STOCK (17 December 2026)
 *
 * With `asPhone` this is the "App Stock" page every login has: the items and
 * stock a Manna Treads rep's phone shows, no more — `listPhoneStock` drops
 * what the phone's catalogue does not hold and every item in kilograms only,
 * whoever is looking, so nobody has the kilogram filter or tile here.
 */

import { useEffect, useMemo, useState } from 'react';
import type { MinStockLine } from '@/domain/types';
import { parseItemName, distinctOf, worthOffering } from '@/domain/itemNaming';
import { describeReading, hasStock, seesUnweighedStock, stockReading, type StockReading } from '@/domain/stockView';
import { serverNow } from '@/domain/serverClock';
import { Api } from '@/api/client';
import { useAppSelector } from '@/store/hooks';
import { selectUser } from '@/store/selectors';
import { Alert, Badge, Card, Empty, Input, Segmented, Select } from '@/components/ui';
import { Tile } from '@/components/common/Tile';
import { RefreshButton } from '@/components/common/RefreshButton';
import { SapRefreshPanel, type SapRefreshTarget } from '@/components/common/SapRefreshPanel';
import { ExportButton } from '@/features/reports/ExportButton';
import { bestSearchMatches } from '@/domain/productSearch';
import '@/components/layout/layout.css';
import '@/features/hr/attendance.css';
import '@/features/orders/orders.css';
import '@/features/production/production.css';

type Filter = 'sellable' | 'none_left' | 'by_weight' | 'all';

interface Row {
  s: MinStockLine;
  r: StockReading;
  /** The item name when it has one; quality and pattern are parsed from it. */
  label: string;
}

export function SalesStockPage({ asPhone = false }: { asPhone?: boolean }) {
  const user = useAppSelector(selectUser);
  const managerView = !asPhone && seesUnweighedStock(user?.role);

  const [pool, setPool] = useState<MinStockLine[]>([]);
  const [filter, setFilter] = useState<Filter>('sellable');
  const [quality, setQuality] = useState('');
  const [pattern, setPattern] = useState('');
  const [query, setQuery] = useState('');
  const [tick, setTick] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  /*
   * Memoised, and it has to be: the panel's polling loop depends on
   * `onSynced`, and a new function every render would restart — and so stop —
   * that loop once a second.
   */
  const stockSync = useMemo<SapRefreshTarget>(
    () => ({
      title: 'SAP Stock',
      kind: 'stock',
      getStatus: Api.sales.getStockSyncStatus,
      request: Api.sales.requestStockSync,
      noun: 'item',
      busyNote: 'Syncing with SAP…',
      onSynced: () => setTick((t) => t + 1),
    }),
    [],
  );

  useEffect(() => {
    let live = true;
    setLoading(true);
    setError(null);
    (asPhone ? Api.sales.listPhoneStock() : Api.sales.listMinimumStock())
      .then((p) => {
        if (live) setPool(p);
      })
      .catch((e: unknown) => {
        if (live) setError(e instanceof Error ? e.message : 'Could not read stock.');
      })
      .finally(() => {
        if (live) setLoading(false);
      });
    return () => {
      live = false;
    };
  }, [tick, asPhone]);

  const now = useMemo(() => serverNow(), [tick]);

  /** Every row this viewer may see. The rest never reach a filter or a count. */
  const visible = useMemo<Row[]>(() => {
    const out: Row[] = [];
    for (const s of pool) {
      const r = stockReading(s, user?.role);
      if (r) out.push({ s, r, label: s.itemName || s.itemCode });
    }
    return out;
  }, [pool, user?.role]);

  const counts = useMemo(
    () => ({
      sellable: visible.filter((x) => hasStock(x.r)).length,
      noneLeft: visible.filter((x) => !hasStock(x.r)).length,
      byWeight: visible.filter((x) => x.r.kind === 'weight').length,
      all: visible.length,
    }),
    [visible],
  );

  const qualities = useMemo(
    () => distinctOf(visible.map((x) => x.label), (n) => n.quality),
    [visible],
  );
  const patterns = useMemo(
    () => distinctOf(visible.map((x) => x.label), (n) => n.pattern),
    [visible],
  );

  const rows = useMemo(() => {
    let list = visible;
    if (filter === 'sellable') list = list.filter((x) => hasStock(x.r));
    if (filter === 'none_left') list = list.filter((x) => !hasStock(x.r));
    if (filter === 'by_weight') list = list.filter((x) => x.r.kind === 'weight');

    if (quality) list = list.filter((x) => parseItemName(x.label).quality === quality);
    if (pattern) list = list.filter((x) => parseItemName(x.label).pattern === pattern);

    // The one product search both apps use (domain/productSearch.ts), as the
    // phone's stock list does.
    list = bestSearchMatches(query, list, (x) => x.label, (x) => x.s.itemCode);

    /*
     * By name, because the reader is looking something up. This sorted oldest
     * first until 21 August 2026, when the dead-stock feature was removed:
     * ordering the list by an age nobody is shown ranks it against a rule the
     * reader cannot see.
     */
    return [...list].sort((a, b) => a.label.localeCompare(b.label));
  }, [visible, filter, quality, pattern, query]);

  const totals = useMemo(() => {
    let rolls = 0;
    let kg = 0;
    for (const x of visible) {
      if (x.r.kind === 'rolls') rolls += x.r.rolls;
      else if (x.r.uom === 'kg') kg += x.r.qty;
    }
    return { rolls, kg };
  }, [visible]);

  if (!user) return null;

  return (
    <div>
      <div className="page-head">
        <div className="grow">
          <div className="page-head__title">{asPhone ? 'App Stock' : 'Stock'}</div>
          {asPhone && (
            <div className="page-head__sub">The items and stock the reps' app shows, as rolls and belts.</div>
          )}
        </div>
        <div className="cal__nav">
          <ExportButton
            filename={`${asPhone ? 'app-stock' : 'stock'}-${now.toISOString().slice(0, 10)}.xlsx`}
            sheet="Stock"
            disabled={rows.length === 0}
            rows={() =>
              rows.map((x) => ({
                Item: x.label,
                Code: x.s.itemCode,
                'Available (rolls)': x.r.kind === 'rolls' ? x.r.rolls : '',
                'Available (loose belts)': x.r.kind === 'rolls' ? x.r.belts : '',
                ...(managerView
                  ? {
                      'Available (by weight)': x.r.kind === 'weight' ? x.r.qty : '',
                      Unit: x.r.kind === 'weight' ? x.r.uom : '',
                    }
                  : {}),
              }))
            }
          />
          <RefreshButton onClick={() => setTick((t) => t + 1)} loading={loading} />
        </div>
      </div>

      <div style={{ marginBottom: 14 }}>
        <SapRefreshPanel target={stockSync} />
      </div>

      {error && (
        <Alert tone="danger" title="Could not load stock">
          {error}
        </Alert>
      )}

      {/*
        Only the sales manager is told, because only the sales manager is shown
        these rows — and saying who cannot see them is what stops the manager
        assuming a rep has the same list in front of them.
      */}
      {managerView && !loading && counts.byWeight > 0 && (
        <div style={{ marginBottom: 14 }}>
          <Alert tone="warn" title={`${counts.byWeight} items shown in kg only`}>
            Belts per roll and weight per roll are missing in SAP. Reps cannot see these items.
          </Alert>
        </div>
      )}

      <div className="tiles" style={{ marginBottom: 14 }}>
        <Tile
          label="Available to promise"
          value={`${totals.rolls.toLocaleString('en-IN')} rolls`}
          tone="ok"
        />
        <Tile
          label="Out of stock"
          value={String(counts.noneLeft)}
          tone={counts.noneLeft ? 'warn' : undefined}
          foot="Items"
        />
        {managerView && (
          <Tile
            label="By weight only"
            value={`${Math.round(totals.kg).toLocaleString('en-IN')} kg`}
            foot={`${counts.byWeight} items`}
          />
        )}
      </div>

      <div className="cal__toolbar">
        <Segmented
          ariaLabel="Filter"
          value={filter}
          onChange={setFilter}
          options={[
            { value: 'sellable', label: `Available (${counts.sellable})` },
            { value: 'none_left', label: `Out of stock (${counts.noneLeft})` },
            ...(managerView
              ? [{ value: 'by_weight' as const, label: `By weight only (${counts.byWeight})` }]
              : []),
            { value: 'all', label: `All (${counts.all})` },
          ]}
        />
        {worthOffering(qualities) && (
          <Select value={quality} onChange={(e) => setQuality(e.target.value)} aria-label="Quality">
            <option value="">All qualities</option>
            {qualities.map((q) => (
              <option key={q} value={q}>
                {q}
              </option>
            ))}
          </Select>
        )}
        {worthOffering(patterns) && (
          <Select value={pattern} onChange={(e) => setPattern(e.target.value)} aria-label="Pattern">
            <option value="">All patterns</option>
            {patterns.map((p) => (
              <option key={p} value={p}>
                {p}
              </option>
            ))}
          </Select>
        )}
        <Input
          placeholder="Search item"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          aria-label="Search stock"
        />
      </div>

      {loading && <Empty icon="◔" title="Loading…" />}

      {!loading && !error && rows.length === 0 && (
        <Empty
          icon="—"
          title={filter === 'sellable' && !query && !quality && !pattern ? 'No stock available' : 'No items'}
        />
      )}

      {!loading && rows.length > 0 && (
        <Card flush>
          <div className="scroll-x">
            <table className="table">
              <thead>
                <tr>
                  <th>Item</th>
                  <th className="right">Available to promise</th>
                </tr>
              </thead>
              <tbody>
                {rows.map((x) => {
                  const p = parseItemName(x.label);
                  return (
                    <tr key={x.s.itemCode}>
                      <td>
                        <div>{x.label}</div>
                        <div className="tiny dim">
                          {x.s.itemCode}
                          {p.quality ? ` · ${p.quality}` : ''}
                          {p.width ? ` · ${p.width}` : ''}
                          {p.pattern ? ` · ${p.pattern}` : ''}
                        </div>
                      </td>
                      <td className="right num">
                        {!hasStock(x.r) ? (
                          <Badge tone="warn">None</Badge>
                        ) : x.r.kind === 'weight' ? (
                          <b title="No roll weight in SAP">{describeReading(x.r)}</b>
                        ) : (
                          <b className="ok">{describeReading(x.r)}</b>
                        )}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </Card>
      )}
    </div>
  );
}
