/**
 * Phase 1 — order taking (spec 1.1 – 1.7).
 *
 * The rep picks a customer, keys quantities against the product list, and
 * raises the order. Three things are happening under the surface:
 *
 *  - Minimum-stock lines are *booked as you type*. The hold hits the shared
 *    ledger immediately, so another rep's screen shows the reduced availability
 *    within one poll and the same rolls cannot be sold twice (1.2).
 *  - Aged stock used to be offered alongside the requested item, to clear old
 *    inventory first. That panel went with the dead-stock feature on 21 Aug
 *    2026 — see domain/stockLevels.ts.
 *  - A proforma is optional: the order can be raised for approval with or
 *    without one (1.3).
 */

import { useCallback, useEffect, useMemo, useState } from 'react';
import { useNavigate, useParams } from 'react-router-dom';
import { canStartOrder, NO_ROUTE_MESSAGE } from '@/domain/sales';
import { loadOrderCounts, searchPastFilters, timesOrdered } from '@/domain/productSearch';
import { readOrderCounts } from '@/api/client';
import type { OrderItem, Product, ProductCategory } from '@/domain/types';
import { CATEGORY_LABEL } from '@/domain/types';
import {
  computeLine,
  uomFor,
  validateLine,
  type LineInput,
} from '@/domain/productRules';
import { todayIso } from '@/domain/orderRules';
import { useAppDispatch, useAppSelector } from '@/store/hooks';
import {
  selectCustomers,
  selectMinStockByCode,
  selectMinStockItems,
  selectProducts,
  selectUser,
} from '@/store/selectors';
import { createOrder } from '@/store/slices/ordersSlice';
import { shelfAvailable } from '@/domain/minimumStock';
import { pushToast } from '@/store/slices/notificationsSlice';
import { Alert, Button, Card, Field, Input, Segmented, Empty, Modal } from '@/components/ui';
import { money } from '@/components/common/format';
import { ProductRow, hasQuantity } from './ProductRow';
import { ProformaDocument } from './ProformaDocument';
import './orders.css';

type CategoryTab = ProductCategory | 'ALL';

const TABS: Array<{ id: CategoryTab; label: string }> = [
  { id: 'ALL', label: 'All' },
  { id: 'PCTR', label: 'PCTR' },
  { id: 'CTR', label: 'CTR' },
  { id: 'BG', label: 'Bonding Gum' },
  { id: 'VS', label: 'Vulcanizing Sol.' },
];

export function TakeOrderPage() {
  const { customerId } = useParams<{ customerId: string }>();
  const dispatch = useAppDispatch();
  const navigate = useNavigate();

  const user = useAppSelector(selectUser);
  const products = useAppSelector(selectProducts);
  const customers = useAppSelector(selectCustomers);
  const minStockByCode = useAppSelector(selectMinStockByCode);
  const minStockItems = useAppSelector(selectMinStockItems);
  const saving = useAppSelector((s) => s.orders.saving);

  const customer = customers.find((c) => c.id === customerId);

  const [lines, setLines] = useState<Record<string, LineInput>>({});
  const [tab, setTab] = useState<CategoryTab>('ALL');
  const [search, setSearch] = useState('');
  // Most ordered first among what a search finds (14 Dec 2026); the list is
  // usable before the counts arrive, and re-sorts when they do.
  const [countsRead, setCountsRead] = useState(0);
  useEffect(() => {
    void loadOrderCounts(readOrderCounts).then(() => setCountsRead((n) => n + 1));
  }, []);
  const [deliveryDate, setDeliveryDate] = useState('');
  const [notes, setNotes] = useState('');
  const [showProforma, setShowProforma] = useState(false);
  const [submitAttempted, setSubmitAttempted] = useState(false);

  const productByCode = useMemo(
    () => new Map(products.map((p) => [p.code, p])),
    [products],
  );

  /**
   * What can be promised, per item.
   *
   * This used to subtract every OTHER rep's hold from the on-hand figure,
   * excluding this rep's own so the quantity they had just keyed did not come
   * back from the ledger and flag their own row as oversold. SAP nets off
   * every open order itself, so the figure arrives ready to use.
   */
  const stockForMe = useMemo(() => {
    const free = new Map<string, number>();
    minStockItems.forEach((item) => {
      free.set(item.itemCode, shelfAvailable(item).rolls);
    });
    return { free };
  }, [minStockItems]);

  /*
   * Nothing is booked while the order is typed.
   *
   * Each item's hold used to be written — debounced, against a null order id
   * until the order was saved and the holds bound to it — and released again
   * if the manager walked away from a half-typed order. SAP commits the stock
   * when the order reaches it, and an order being typed has not reached it, so
   * there is nothing to write and nothing to release.
   *
   * The cost is a window: two people can be shown the same eight rolls until
   * one of the orders lands in SAP. SAP short-ships the second, which is a
   * worse experience and a better answer than a local refusal made against
   * stock this app could not see.
   */
  const updateLine = useCallback((product: Product, next: LineInput) => {
    setLines((prev) => ({ ...prev, [product.code]: next }));
  }, []);

  // -------------------------------------------------------------- derived ---

  const selected = useMemo(
    () =>
      Object.entries(lines)
        .filter(([, input]) => hasQuantity(input))
        .map(([code, input]) => {
          const product = productByCode.get(code)!;
          return { product, input, computed: computeLine(product, input) };
        })
        .filter((l) => l.product),
    [lines, productByCode],
  );

  const total = selected.reduce((s, l) => s + l.computed.amount, 0);

  const problems = useMemo(() => {
    const list: string[] = [];
    selected.forEach(({ product, input, computed }) => {
      validateLine(product, input).forEach((issue) =>
        list.push(`${product.name}: ${issue.message}`),
      );
      const available = stockForMe.free.get(product.code);
      if (available != null && computed.quantity > available) {
        list.push(
          `${product.name}: only ${round(available)} ${computed.uom} of minimum stock is free — the rest is booked by other reps.`,
        );
      }
    });
    if (!deliveryDate) list.push('Pick a requested delivery date.');
    if (!selected.length) list.push('Add at least one product.');
    return list;
  }, [selected, stockForMe, deliveryDate]);

  // The one product search both apps use (domain/productSearch.ts); a tab
  // that leaves the search nothing is looked past, and the page says so.
  const { items: filtered, pastFilters } = useMemo(
    () =>
      searchPastFilters(
        search,
        products,
        products.filter((p) => tab === 'ALL' || p.category === tab),
        (p) => p.name,
        (p) => `${p.code} ${p.size ?? ''}`,
        (p) => timesOrdered(p.code),
      ),
    [products, tab, search, countsRead],
  );

  const grouped = useMemo(() => {
    const map = new Map<ProductCategory, Product[]>();
    filtered.forEach((p) => {
      const list = map.get(p.category) ?? [];
      list.push(p);
      map.set(p.category, list);
    });
    return [...map.entries()];
  }, [filtered]);

  // --------------------------------------------------------------- submit ---

  const buildItems = (): Array<Omit<OrderItem, 'id' | 'rateLocked'>> =>
    selected.map(({ product, input, computed }) => ({
      itemCode: product.code,
      itemName: product.name,
      category: product.category,
      rolls: input.rolls,
      looseBelts: input.looseBelts,
      kg: input.kg,
      tins: input.tins,
      tinSize: input.tinSize ?? product.tinSize,
      quantity: computed.quantity,
      uom: uomFor(product.category),
      quotedRate: input.rate ?? 0,
    }));

  const submit = async (generateProforma: boolean) => {
    setSubmitAttempted(true);
    if (problems.length || !user || !customer) return;

    const result = await dispatch(
      createOrder({
        customerId: customer.id,
        customerName: customer.name,
        destination: customer.destination,
        deliveryDate,
        items: buildItems(),
        generateProforma,
        notes: notes.trim() || undefined,
        user,
      }),
    );

    if (createOrder.fulfilled.match(result)) {
      dispatch(
        pushToast(
          `${result.payload.orderNo} raised for approval${generateProforma ? ' with proforma' : ''}.`,
          'success',
        ),
      );
      navigate(`/orders/${result.payload.id}`);
    }
  };

  if (!user) return null;
  if (!customer) {
    return (
      <Empty
        icon="👤"
        title="Customer not found"
        action={<Button onClick={() => navigate('/customers')}>Back to customers</Button>}
      >
        Pick a customer to take an order against.
      </Empty>
    );
  }

  /*
   * §7.7 — a party with no sales route cannot be ordered for at all.
   *
   * Refused before the screen opens rather than at submit: letting someone key
   * a full order and then rejecting it wastes the work and teaches nothing
   * about what to fix. The route decides which delivery run the goods go out
   * on, and nothing downstream asks for it again.
   */
  if (!canStartOrder({ route: customer.route })) {
    return (
      <Empty
        icon="🛣"
        title={`${customer.name} has no sales route`}
        action={<Button onClick={() => navigate('/customers')}>Assign a route</Button>}
      >
        {NO_ROUTE_MESSAGE}
      </Empty>
    );
  }

  const showProblems = submitAttempted && problems.length > 0;

  return (
    <div>
      <div className="page-head">
        <div className="grow">
          <div className="page-head__title">Take order — {customer.name}</div>
          <div className="page-head__sub">
            {customer.destination} · GST {customer.gstin || '—'}
          </div>
        </div>
        <Button variant="ghost" onClick={() => navigate('/customers')}>
          ← Customers
        </Button>
      </div>

      <div className="take-order">
        <div>
          <div className="order-toolbar">
            <Input
              placeholder="Search products by name, code or size…"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
              style={{ maxWidth: 300 }}
            />
            <Segmented
              ariaLabel="Product category"
              value={tab}
              onChange={setTab}
              options={TABS.map((t) => ({ value: t.id, label: t.label }))}
            />
            <div className="grow" />
            <div style={{ minWidth: 190 }}>
              <Field
                label="Requested delivery date"
                error={showProblems && !deliveryDate ? 'Required' : undefined}
                hint={deliveryDate ? 'Changes close when the sales manager approves the order' : undefined}
              >
                <Input
                  type="date"
                  compact
                  min={todayIso()}
                  value={deliveryDate}
                  invalid={showProblems && !deliveryDate}
                  onChange={(e) => setDeliveryDate(e.target.value)}
                />
              </Field>
            </div>
          </div>

          <Card flush>
            {pastFilters && <p className="tiny dim">Nothing under this tab, so these are from all products.</p>}
            {grouped.length === 0 && (
              <Empty icon="🔍" title="No matching products">
                Try a different search or category.
              </Empty>
            )}

            {grouped.map(([category, items]) => (
              <div key={category}>
                <div
                  className="row gap-2"
                  style={{
                    padding: '9px 14px',
                    background: 'var(--surface-2)',
                    borderBottom: '1px solid var(--border)',
                    position: 'sticky',
                    top: 0,
                    zIndex: 2,
                  }}
                >
                  <strong className="small">{CATEGORY_LABEL[category]}</strong>
                  <span className="tiny dim">({items.length})</span>
                </div>

                {items.map((product) => (
                  <ProductRow
                    key={product.code}
                    product={product}
                    input={lines[product.code] ?? {}}
                    minStock={minStockByCode.get(product.code)}
                    freeQty={stockForMe.free.get(product.code) ?? null}
                    onChange={(next) => updateLine(product, next)}
                  />
                ))}
              </div>
            ))}
          </Card>
        </div>

        {/* ------------------------------------------------------ cart --- */}
        <div className="cart stack gap-3">
          <Card title={`Order summary (${selected.length})`}>
            {selected.length === 0 ? (
              <p className="small dim">Key a quantity against any product to start.</p>
            ) : (
              <>
                {selected.map(({ product, computed }) => (
                  <div key={product.code} className="cart__line">
                    <div className="grow">
                      <div className="cart__name">{product.name}</div>
                      <div className="cart__detail">{computed.breakdown}</div>
                      <div className="cart__detail">
                        {computed.quantity.toLocaleString('en-IN', { maximumFractionDigits: 3 })}{' '}
                        {computed.uom}
                        {minStockByCode.has(product.code) && ' · booked from min stock'}
                      </div>
                    </div>
                    <div className="cart__amount">{money(computed.amount, 2)}</div>
                  </div>
                ))}

                <div className="cart__total">
                  <span className="small muted">Order value</span>
                  <span className="cart__total-value">{money(total, 2)}</span>
                </div>
              </>
            )}

            <div style={{ marginTop: 12 }}>
              <Field label="Notes (optional)">
                <Input
                  placeholder="Anything the manager should know"
                  value={notes}
                  onChange={(e) => setNotes(e.target.value)}
                />
              </Field>
            </div>

            {showProblems && (
              <div style={{ marginTop: 12 }}>
                <Alert tone="danger" title="Fix before raising">
                  <ul style={{ margin: '4px 0 0', paddingLeft: 16 }}>
                    {problems.map((p) => (
                      <li key={p} className="small">
                        {p}
                      </li>
                    ))}
                  </ul>
                </Alert>
              </div>
            )}

            <div className="stack gap-2" style={{ marginTop: 14 }}>
              <Button
                variant="primary"
                block
                loading={saving}
                onClick={() => void submit(true)}
              >
                Generate proforma &amp; raise
              </Button>
              {/* Proforma is optional — 1.3. */}
              <Button block loading={saving} onClick={() => void submit(false)}>
                Raise without proforma
              </Button>
              <Button
                block
                variant="ghost"
                disabled={!selected.length || !deliveryDate}
                onClick={() => setShowProforma(true)}
              >
                Preview proforma
              </Button>
            </div>
          </Card>

          {/*
            An "Aged stock" panel offering substitutions stood here until
            21 August 2026, and went with the rest of the dead-stock feature.
          */}
        </div>
      </div>

      {showProforma && (
        <Modal
          title="Proforma preview"
          width="wide"
          onClose={() => setShowProforma(false)}
          footer={
            <>
              <Button onClick={() => setShowProforma(false)}>Close</Button>
              <Button variant="primary" onClick={() => window.print()}>
                Print
              </Button>
            </>
          }
        >
          <ProformaDocument
            customer={customer}
            deliveryDate={deliveryDate}
            proformaNo="PF-DRAFT"
            lines={selected.map(({ product, input, computed }) => ({
              itemName: product.name,
              quantity: computed.quantity,
              uom: computed.uom,
              rate: input.rate ?? 0,
              amount: computed.amount,
              category: product.category,
              // The packing counts are columns on the proforma now, so they
              // have to reach it as numbers rather than inside `breakdown`.
              rolls: input.rolls,
              belts: input.looseBelts,
              tins: input.tins,
              // `quantity` IS the billable amount in `uom` — kg for tread rubber
              // and gum, litres for solution.
              weight: computed.quantity,
              ratePerKg: input.rate,
            }))}
          />
        </Modal>
      )}
    </div>
  );
}

function round(n: number): number {
  return Math.round(n * 100) / 100;
}
