/**
 * The product list, for adding a line to an order.
 *
 * Sourced from the ERPNext `Item` master — around a thousand sellable items —
 * so it is a search and a set of filters rather than a dropdown. A `<select>`
 * of a thousand options is a scroll, not a choice.
 *
 * Three things a manager needs to narrow by, and each is a different question:
 *
 *   - **Category** — precured, hot rubber, gum, solution. What it *is*.
 *   - **Stock** — is it in the minimum-stock pool, and is any of it free? That
 *     decides whether the customer waits a day or a fortnight, so it is the
 *     filter that changes the answer they get given.
 *   - **Words** — the codes are long and share most of their tokens.
 *
 * Each result shows the packing figures the price depends on: belts per roll,
 * the per-belt average for precured, the exact roll weight for hot rubber.
 * They are on the row rather than a tooltip because they are what tells a
 * manager whether "20 rolls" is 600 kg or 60 kg.
 *
 * An item whose master has no weights cannot be priced — it would bill at
 * `rate x 0` and look ordinary on the proforma — so it is shown, marked, and
 * refused. Hiding it would leave someone searching for something that is there.
 */

import { useEffect, useMemo, useState } from 'react';
import type { ItemOption, MinStockLine, Product, ProductCategory } from '@/domain/types';
import { CATEGORY_LABEL } from '@/domain/types';
import { isMisconfigured, rollWeight, beltWeight, soldByKg } from '@/domain/productRules';
import { NONE, poolByItem, shelfAvailable, type Qty } from '@/domain/minimumStock';
import { Badge, Empty, Input, Segmented, Select } from '@/components/ui';
import { loadOrderCounts, searchPastFilters, timesOrdered } from '@/domain/productSearch';
import { readOrderCounts } from '@/api/client';
import './orders.css';

/**
 * Free on the shelf — what the batch holds, less what is already booked.
 *
 * Loose belts count. An item with no whole roll left but four free belts can
 * still be sold today, and calling it "none free" would send the customer to a
 * production run they do not need to wait for.
 */
function freeOf(s: MinStockLine | undefined): Qty {
  return s ? shelfAvailable(s) : NONE;
}

const has = (q: Qty) => q.rolls > 0 || q.belts > 0;

function qtyLabel(q: Qty): string {
  const parts: string[] = [];
  if (q.rolls) parts.push(`${q.rolls} roll${q.rolls === 1 ? '' : 's'}`);
  if (q.belts) parts.push(`${q.belts} belt${q.belts === 1 ? '' : 's'}`);
  return parts.join(' + ') || '0';
}

/**
 * The pricing rules all speak `Product`, so the picker's `ItemOption` is
 * converted once here rather than at each of the three call sites.
 */
export function asProduct(item: ItemOption): Product {
  return {
    code: item.code,
    name: item.name,
    category: item.category,
    weightPerBelt: item.weightPerBelt,
    beltsPerRoll: item.beltsPerRoll,
    weightPerRoll: item.weightPerRoll,
    tinSize: item.packLitres === 10 || item.packLitres === 30 ? item.packLitres : undefined,
    active: true,
  };
}

function blockedReason(item: ItemOption): string | null {
  return isMisconfigured(asProduct(item));
}

/**
 * The four places a roll can come from, kept apart on purpose.
 *
 * "In minimum stock" and "on a production run" are **different pools with
 * different counters** and they answer different questions: one is on the shelf
 * today, the other arrives when the run is received. Merging them into one
 * "available" figure is how a customer gets promised same-day stock that is
 * still in the press.
 */
/**
 * `pooled` and `run` were two of these until 17 September 2026 — "in the
 * minimum-stock pool" and "on a production run", the run being a second pool
 * with its own counter that a rep could claim against. Both pools are gone;
 * an item is either stocked in SAP or it is made to order.
 */
type Stock = 'all' | 'stocked' | 'available' | 'make';

/** Shown at once. High enough to browse a category, low enough not to stall. */
const PAGE = 80;

export function ItemPicker({
  items,
  pool,
  loading,
  onPick,
  onClose,
}: {
  items: ItemOption[];
  /** The minimum-stock pool, for the stock filter. Empty is treated as unknown. */
  pool?: MinStockLine[];
  loading: boolean;
  onPick: (item: ItemOption) => void;
  onClose: () => void;
}) {
  const [query, setQuery] = useState('');
  // Most ordered first among what a search finds (14 Dec 2026); the list is
  // usable before the counts arrive, and re-sorts when they do.
  const [countsRead, setCountsRead] = useState(0);
  useEffect(() => {
    void loadOrderCounts(readOrderCounts).then(() => setCountsRead((n) => n + 1));
  }, []);
  const [category, setCategory] = useState<ProductCategory | ''>('');
  const [stock, setStock] = useState<Stock>('all');
  const [shown, setShown] = useState(PAGE);

  const byItem = useMemo(() => poolByItem(pool ?? []), [pool]);
  const knowStock = (pool?.length ?? 0) > 0;

  /** How many items sit in each category, so the dropdown shows the shape. */
  const perCategory = useMemo(() => {
    const m = new Map<string, number>();
    for (const i of items) m.set(i.category, (m.get(i.category) ?? 0) + 1);
    return m;
  }, [items]);

  const counts = useMemo(() => {
    let stocked = 0;
    let available = 0;
    for (const i of items) {
      const s = byItem.get(i.code);
      if (!s) continue;
      stocked += 1;
      if (has(freeOf(s))) available += 1;
    }
    return { stocked, available, make: items.length - stocked };
  }, [items, byItem]);

  const { items: results, pastFilters } = useMemo(() => {
    let list = items;

    if (category) list = list.filter((i) => i.category === category);

    if (knowStock && stock !== 'all') {
      list = list.filter((i) => {
        const s = byItem.get(i.code);
        if (stock === 'make') return !s;
        if (!s) return false;
        if (stock === 'available') return has(freeOf(s));
        return true;
      });
    }

    // The one product search both apps use (domain/productSearch.ts):
    // short forms, sizes however written, a spelling mistake. When the
    // category or stock filter leaves it nothing, it looks past them.
    return searchPastFilters(
      query,
      items,
      list,
      (i) => i.name,
      (i) => `${i.code} ${i.sapCode ?? ''} ${i.itemGroup ?? ''}`,
      (i) => timesOrdered(i.code),
    );
  }, [items, category, stock, knowStock, byItem, query, countsRead]);

  /** Reset paging whenever the filters change, or page 3 of nothing shows. */
  const visible = useMemo(() => results.slice(0, shown), [results, shown]);
  const narrow = (fn: () => void) => {
    fn();
    setShown(PAGE);
  };

  return (
    <div className="pick">
      <div className="pick__head">
        <Input
          autoFocus
          placeholder="Search by code, name or SAP code"
          value={query}
          onChange={(e) => narrow(() => setQuery(e.target.value))}
          aria-label="Search items"
          onKeyDown={(e) => e.key === 'Escape' && onClose()}
        />
        <button type="button" className="btn btn--ghost btn--sm" onClick={onClose}>
          Cancel
        </button>
      </div>

      <div className="pick__filters">
        <Select
          compact
          value={category}
          onChange={(e) => narrow(() => setCategory(e.target.value as ProductCategory | ''))}
          aria-label="Category"
        >
          <option value="">All categories ({items.length})</option>
          {(Object.keys(CATEGORY_LABEL) as ProductCategory[])
            .filter((c) => perCategory.get(c))
            .map((c) => (
              <option key={c} value={c}>
                {CATEGORY_LABEL[c]} ({perCategory.get(c)})
              </option>
            ))}
        </Select>

        {/*
          Only offered when the pool was actually read. With no pool loaded,
          "made to order" would label every item on the site — a filter that
          lies is worse than one that is missing.
        */}
        {knowStock && (
          <Segmented
            ariaLabel="Stock"
            value={stock}
            onChange={(v) => narrow(() => setStock(v))}
            options={[
              { value: 'all', label: `All (${items.length})` },
              { value: 'available', label: `In stock (${counts.available})` },
              { value: 'stocked', label: `Stocked in SAP (${counts.stocked})` },
              { value: 'make', label: `Made to order (${counts.make})` },
            ]}
          />
        )}
      </div>

      {loading && <Empty icon="◔" title="Loading items…" />}

      {!loading && results.length === 0 && <Empty icon="—" title="No matching items" />}

      {!loading && pastFilters && (
        <p className="tiny dim">Nothing under the chosen filters, so these are from all items.</p>
      )}

      {!loading && results.length > 0 && (
        <div className="pick__list">
          {visible.map((i) => {
            const blocked = blockedReason(i);
            const perRoll = rollWeight(asProduct(i));
            const perBelt = beltWeight(asProduct(i));
            const s = byItem.get(i.code);
            const free = freeOf(s);
            return (
              <button
                type="button"
                key={i.code}
                className="pick__row"
                disabled={!!blocked}
                title={blocked ?? `Add ${i.name} to this order`}
                onClick={() => !blocked && onPick(i)}
              >
                <span className="pick__name">
                  <span>{i.name}</span>
                  <span className="tiny dim mono">
                    {i.itemGroup ?? '—'}
                    {i.sapCode ? ` · SAP ${i.sapCode}` : ''}
                  </span>

                  {/*
                    The stock position, spelled out rather than left to a badge.
                    This is what decides whether the customer is told "tomorrow"
                    or "next fortnight", so the manager should not have to open
                    the stock screen in another tab to find it.

                    It read "shelf X · booked Y · minimum Z" off the pool's
                    stored counters until 17 September 2026. There is no
                    minimum and no booked figure any more: SAP has taken every
                    open order off what it reports, so one number is the whole
                    truth and a second would be double-counting it.
                  */}
                  {knowStock && s && (
                    <span className="tiny dim num pick__stock">
                      {s.weightsKnown ? `In stock: ${qtyLabel(free)}` : 'Weights not set'}
                    </span>
                  )}
                </span>
                <span className="pick__facts">
                  <Badge tone="neutral">{i.category}</Badge>

                  {/* Where it would come from, at the moment of choosing. */}
                  {knowStock &&
                    (s ? (
                      <Badge
                        tone={!s.weightsKnown ? 'neutral' : has(free) ? 'ok' : 'warn'}
                        title={
                          !s.weightsKnown
                            ? 'No roll weight in the item master'
                            : has(free)
                              ? `${qtyLabel(free)} available to promise, net of open orders`
                              : 'Stocked in SAP, none available to promise'
                        }
                      >
                        {!s.weightsKnown
                          ? 'Not set up'
                          : has(free)
                            ? `${qtyLabel(free)} free`
                            : 'None free'}
                      </Badge>
                    ) : (
                      <Badge tone="neutral" title="Not stocked, made to order">
                        To make
                      </Badge>
                    ))}

                  {blocked ? (
                    <Badge tone="warn" title={blocked}>
                      No weights
                    </Badge>
                  ) : i.category === 'VS' ? (
                    <span className="tiny dim">{i.packLitres} L tin</span>
                  ) : i.category === 'BG' || soldByKg(asProduct(i)) ? (
                    <span className="tiny dim">Per kg</span>
                  ) : (
                    <span className="tiny dim num">
                      {i.beltsPerRoll ? `${i.beltsPerRoll} belts/roll · ` : ''}
                      {perRoll ? `${perRoll} kg/roll` : ''}
                      {perBelt && i.category === 'PCTR' ? ` · ${perBelt} kg/belt (avg)` : ''}
                    </span>
                  )}
                </span>
              </button>
            );
          })}
        </div>
      )}

      {!loading && results.length > visible.length && (
        <button
          type="button"
          className="btn btn--ghost btn--sm pick__more"
          onClick={() => setShown((n) => n + PAGE)}
        >
          Show {Math.min(PAGE, results.length - visible.length)} more ({visible.length} of{' '}
          {results.length})
        </button>
      )}

      {/*
        An item marked "No weights" has nothing in its master to price against
        — it would bill at zero — so it cannot be added until the master is
        fixed. Its badge carries the reason on hover.
      */}
      {!loading && results.length > 0 && (
        <p className="note pick__foot">
          {visible.length} of {results.length} items
        </p>
      )}
    </div>
  );
}
