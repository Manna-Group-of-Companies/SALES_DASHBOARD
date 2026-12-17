/**
 * Routing.
 *
 * `RoleRoute` is the second half of the permission story: `orderRules` decides
 * what a user may *do*, this decides what they may even open. A Production
 * Manager typing /approvals into the address bar lands back on their dashboard
 * rather than on a screen full of customer names.
 *
 * There is no Sales Rep route set here at all — reps raise orders in the
 * field-sales app and have no login for this one.
 */

import { lazy, Suspense, type ReactElement } from 'react';
import { Navigate, Route, Routes } from 'react-router-dom';
import type { Role } from '@/domain/types';
import { canOpen, canOpenAs, type ManagerScreen } from '@/domain/sales';
import { useAppSelector } from '@/store/hooks';
import { selectUser } from '@/store/selectors';
import { AppShell } from '@/components/layout/AppShell';
import { LoginPage } from '@/features/auth/LoginPage';
import { CustomersPage } from '@/features/customers/CustomersPage';
import { LeadsPage } from '@/features/customers/LeadsPage';
import { TakeOrderPage } from '@/features/orders/TakeOrderPage';
import { OrdersListPage } from '@/features/orders/OrdersListPage';
import { OrderDetailPage } from '@/features/orders/OrderDetailPage';
import { LeadOrderPage } from '@/features/orders/LeadOrderPage';
import { GmQueuePage } from '@/features/orders/GmQueuePage';
import { GmOrderPage } from '@/features/orders/GmOrderPage';
import { GmFollowUpPage } from '@/features/orders/GmFollowUpPage';
import { RatesPage } from '@/features/rates/RatesPage';
import { GmFollowUpOrderPage } from '@/features/orders/GmFollowUpOrderPage';
import { MannaTreadsOrdersPage } from '@/features/accounts/MannaTreadsOrdersPage';
import { ItemRequestsPage } from '@/features/accounts/ItemRequestsPage';
import { CreditPeriodRequestsPage } from '@/features/credit/CreditPeriodRequestsPage';
import { PaymentCommitmentsPage } from '@/features/credit/PaymentCommitmentsPage';
import { LocationVerificationPage } from '@/features/approvals/LocationVerificationPage';
import { TeamRegularizationsPage } from '@/features/approvals/TeamRegularizationsPage';
import { ProductionQueuePage } from '@/features/production/ProductionQueuePage';
import { OrdersByDatePage } from '@/features/production/OrdersByDatePage';
import { ProductionOrderPage } from '@/features/production/ProductionOrderPage';
import { SalesStockPage } from '@/features/stock/SalesStockPage';
import { TargetsPage } from '@/features/targets/TargetsPage';
import { ProductSalesPage } from '@/features/products/ProductSalesPage';
import { ProductsListPage } from '@/features/products/ProductsListPage';
import { ProductDetailPage } from '@/features/products/ProductDetailPage';
import { SalesPickListsPage } from '@/features/picklists/SalesPickListsPage';
import { SalesDashboardPage } from '@/features/dashboard/SalesDashboardPage';
import { HrDashboardPage } from '@/features/hr/HrDashboardPage';
import { EmployeesPage } from '@/features/hr/EmployeesPage';
import { LeaveRequestsPage } from '@/features/hr/LeaveRequestsPage';
import { CalendarPage } from '@/features/hr/CalendarPage';
import { OdometerVerificationPage } from '@/features/hr/OdometerVerificationPage';
import { TripDetailPage } from '@/features/hr/TripDetailPage';
import { TripsPage } from '@/features/hr/TripsPage';
import { RegularizationsPage } from '@/features/hr/RegularizationsPage';
import { MonthlyExpensePage } from '@/features/reports/MonthlyExpensePage';
import { RangeSummaryPage } from '@/features/reports/RangeSummaryPage';

// The importer pulls in the whole spreadsheet parser, which nobody needs until
// they actually open it — so it loads on demand rather than in the main bundle.
const ImportPage = lazy(() =>
  import('@/features/import/ImportPage').then((m) => ({ default: m.ImportPage })),
);

function RoleRoute({ allow, children }: { allow: Role[]; children: ReactElement }) {
  const user = useAppSelector(selectUser);
  if (!user) return <Navigate to="/login" replace />;
  if (!allow.includes(user.role)) return <Navigate to="/" replace />;
  return children;
}

/**
 * A sales screen, gated on the team the login manages rather than on its role.
 *
 * Enforced here and not only in the sidebar: hiding a nav item is tidiness, not
 * access control, and a URL typed into the address bar has to meet the same
 * rule.
 *
 * This is also what lets Renjith in at all. His login carries
 * `custom_is_production_manager = 1` *and* manages the UAE sales team, and the
 * production flag wins role resolution — so judged on role alone he would have
 * no route to his own five reps.
 */
function TeamRoute({ screen, children }: { screen: ManagerScreen; children: ReactElement }) {
  const user = useAppSelector(selectUser);
  if (!user) return <Navigate to="/login" replace />;
  if (!canOpenAs(user.role, user.managedTeam, screen)) return <Navigate to="/" replace />;
  return children;
}

/**
 * The stock view, which is gated two different ways.
 *
 * Sales-side access is by managed team, as every other sales screen is. The
 * production and stock managers have no managed team at all, so a plain
 * `TeamRoute` would bounce them — and since 17 September 2026 this is the only
 * stock page in the app, theirs having been removed with the minimum-stock
 * doctypes. They are let in on the role instead.
 */
function StockRoute({ children }: { children: ReactElement }) {
  const user = useAppSelector(selectUser);
  if (!user) return <Navigate to="/login" replace />;
  const byRole = user.role === 'stock_manager' || user.role === 'production_manager';
  if (!byRole && !canOpen(user.managedTeam, 'stock')) return <Navigate to="/" replace />;
  return children;
}

/** Team Targets: a team's manager, or the GM read-only. */
function TargetsRoute({ children }: { children: ReactElement }) {
  const user = useAppSelector(selectUser);
  if (!user) return <Navigate to="/login" replace />;
  if (user.role !== 'general_manager' && !canOpenAs(user.role, user.managedTeam, 'targets')) {
    return <Navigate to="/" replace />;
  }
  return children;
}

/**
 * Credit-period requests (16 Nov 2026): a team's manager (manager scope
 * 'credit'), or the GM, who decides 31-40 days and has no team screens.
 */
function CreditRoute({ children }: { children: ReactElement }) {
  const user = useAppSelector(selectUser);
  if (!user) return <Navigate to="/login" replace />;
  if (user.role !== 'general_manager' && !canOpenAs(user.role, user.managedTeam, 'credit')) {
    return <Navigate to="/" replace />;
  }
  return children;
}

/**
 * Every role opens onto its own landing page rather than straight into a work
 * screen. These replace an earlier set of tiles that were removed because they
 * had become a second place to act on an order — so the rule this time is that
 * a dashboard summarises and navigates and never decides. There is no Approve,
 * no stage move and no acknowledgement on any of them; every number links to
 * the single screen that owns that decision.
 */

function RoleHome() {
  const user = useAppSelector(selectUser);
  if (!user) return <Navigate to="/login" replace />;

  /*
   * A manager whose team runs party records only has no order pipeline to
   * summarise, so the sales dashboard would open on a page of empty tiles.
   * Send them to the customer list, which is the work.
   */
  if (user.managedTeam && !canOpenAs(user.role, user.managedTeam, 'orders')) {
    return <Navigate to="/customers" replace />;
  }

  switch (user.role) {
    case 'hr':
      return <HrDashboardPage />;
    case 'sales_manager':
      return <SalesDashboardPage />;
    // The GM opens on what is waiting for them and nothing else. Sent to
    // `/gm` rather than drawn here, so the sidebar marks where they are and an
    // order opened from the queue sits under it.
    case 'general_manager':
      return <Navigate to="/gm" replace />;
    // The Managing Director's login is the rates screen (25 Sep 2026).
    case 'managing_director':
      return <Navigate to="/rates" replace />;
    // The accountant's login is the Manna Treads orders screen (26 Sep 2026).
    case 'accountant':
      return <Navigate to="/manna-treads" replace />;
    // Accounts staff have no dashboard of HR's; the calendar is the first page
    // of theirs (11 Nov 2026).
    case 'accounts_staff':
      return <Navigate to="/hr/calendar" replace />;
    /*
     * The production manager lands straight on the queue (B1), not on a
     * summary. The old dashboard is fed by the Redux order slice, which is the
     * fixture-era path and never reaches the live Sales Orders — so it showed
     * an empty screen with no sign that anything was wrong. The queue is the
     * production manager's actual job, and it reads the live site.
     */
    case 'production_manager':
      return <ProductionQueuePage />;
    /*
     * The stock manager lands on the same read-only stock view the sales side
     * gets. They had their own dashboard until 17 September 2026 — fill meters
     * against each item's minimum, a low-stock list, a live reservation
     * count — and every figure on it came from the fixture-era ledger. It had
     * no minimums to measure against (all 129 rows held zero) and no holds to
     * count once SAP took over booking.
     *
     * Receiving replenishment runs onto the shelf was this role's other job,
     * and that has gone the same way: stock arrives in SAP now.
     */
    case 'stock_manager':
      return <SalesStockPage />;
  }
}

const GM: Role[] = ['general_manager'];
const MD: Role[] = ['managing_director'];
// Accountant only: `manna_mt_so_request` admits nobody else short of System
// Manager, so another role here would see a Create button that is refused.
const ACCOUNTANT: Role[] = ['accountant'];
const HR: Role[] = ['hr'];
// HR's pages that accounts staff have too (11 Nov 2026): the monthly calendar,
// odometer check, trips and routes, and the two reports.
const HR_SHARED: Role[] = ['hr', 'accounts_staff'];
// The accountant answers; HR and accounts staff read them (10-11 Nov 2026).
// Managers and the GM approve new requests before the accountant sees them (12 Nov 2026).
// Not the accountant since 12 Nov 2026 (the user): the accounts staff answer them now.
// The production manager is the plant in Share to Plant (17 Dec 2026).
const ITEM_REQUESTS: Role[] = ['hr', 'accounts_staff', 'sales_manager', 'general_manager', 'production_manager'];
// Temporary credit extensions (16 Nov 2026): every manager and the GM; the server decides the rest.
const CREDIT_EXTENSIONS: Role[] = ['sales_manager', 'general_manager'];

export function AppRoutes() {
  const user = useAppSelector(selectUser);

  if (!user) {
    return (
      <Routes>
        <Route path="/login" element={<LoginPage />} />
        <Route path="*" element={<Navigate to="/login" replace />} />
      </Routes>
    );
  }

  return (
    <Routes>
      <Route path="/login" element={<Navigate to="/" replace />} />

      {/*
        The plant screen (3 Dec 2026), a display left running on the factory
        floor, was hidden on 12 Dec 2026 at the user's request; an old link
        or bookmark lands on the Production Queue. The page is kept: to bring
        it back, render `PlantBoardPage` (features/production) here again,
        outside the shell, and restore its menu entry in AppShell.tsx.
      */}
      <Route path="plant" element={<Navigate to="/production" replace />} />

      <Route element={<AppShell />}>
        <Route index element={<RoleHome />} />

        <Route
          path="customers"
          element={
            <TeamRoute screen="customers">
              <CustomersPage />
            </TeamRoute>
          }
        />
        {/*
          Team Analysis (11 Oct 2026) is built but hidden: it was shown on
          invented figures, and is only worth having once SAP's sales history
          reaches ERPNext. The page, its sample data and the domain module are
          untouched in features/analysis/ and domain/repAnalysis.ts. To bring it
          back, render <RepAnalysisPage /> here inside
          <TeamRoute screen="customers"> (a manager who may see their team's
          customers may see what those customers bought), swap sampleData.ts
          for a real loader, and restore its nav item in AppShell.tsx.
        */}
        <Route path="analysis" element={<Navigate to="/" replace />} />
        {/* Sales manager: approved orders → generate pick lists. */}
        <Route
          path="pick-lists"
          element={
            <TeamRoute screen="orders">
              <SalesPickListsPage />
            </TeamRoute>
          }
        />
        {/*
          The GM opens it too, read-only (5 Nov 2026): every team's targets,
          orders and what is owed. The GM has no team screens otherwise
          (screensForUser), so they are let in on the role here; the server
          gives the GM nothing to edit.
        */}
        <Route
          path="targets"
          element={
            <TargetsRoute>
              <TargetsPage />
            </TargetsRoute>
          }
        />
        <Route
          path="leads"
          element={
            <TeamRoute screen="leads">
              <LeadsPage />
            </TeamRoute>
          }
        />

        <Route
          path="orders/new/:customerId"
          element={
            <TeamRoute screen="orders">
              <TakeOrderPage />
            </TeamRoute>
          }
        />
        {/*
          Orders carry the customer's name, so these are SALES only — not
          `ALL`. A production manager reaching /orders would see exactly the
          identity that B0 exists to keep from them, and a route that merely
          hides it in the UI is not the same as one they cannot open.
        */}
        <Route
          path="orders"
          element={
            <TeamRoute screen="orders">
              <OrdersListPage />
            </TeamRoute>
          }
        />
        <Route
          path="orders/:orderId"
          element={
            <TeamRoute screen="orders">
              <OrderDetailPage />
            </TeamRoute>
          }
        />
        <Route
          path="lead-orders/:leadOrderId"
          element={
            <TeamRoute screen="orders">
              <LeadOrderPage />
            </TeamRoute>
          }
        />
        {/*
          Removed 11 October 2026. Redirected rather than deleted: both were
          in the sidebar for weeks and are sitting in people's bookmarks and
          browser history. A dead path would bounce them to their role home
          with no explanation; this lands them where the work actually moved.
        */}
        <Route path="combined" element={<Navigate to="/orders" replace />} />

        <Route
          path="gm"
          element={
            <RoleRoute allow={GM}>
              <GmQueuePage />
            </RoleRoute>
          }
        />
        {/*
          The GM's own review of an escalated order. Not `orders/:orderId`:
          that is the sales manager's review, and it offered the GM Send to GM
          on an order already escalated to them.
        */}
        <Route
          path="gm/orders/:orderId"
          element={
            <RoleRoute allow={GM}>
              <GmOrderPage />
            </RoleRoute>
          }
        />
        {/*
          The GM's follow-up — every order they approved, after the approval
          (asked for 25 Sep 2026). Its own path rather than under `gm/`, so the
          sidebar marks one of the two GM screens and not both.
        */}
        <Route
          path="follow-up"
          element={
            <RoleRoute allow={GM}>
              <GmFollowUpPage />
            </RoleRoute>
          }
        />
        {/* Quality-wise list prices and dealer prices, Hi-Tech Pretreads (SAP), as DTW files. */}
        <Route
          path="rates"
          element={
            <RoleRoute allow={MD}>
              <RatesPage />
            </RoleRoute>
          }
        />
        {/* Which products sell most, and the best and slowest days (5 Nov 2026). */}
        <Route
          path="product-sales"
          element={
            <RoleRoute allow={GM}>
              <ProductSalesPage />
            </RoleRoute>
          }
        />
        <Route
          path="product-sales/products"
          element={
            <RoleRoute allow={GM}>
              <ProductsListPage />
            </RoleRoute>
          }
        />
        <Route
          path="product-sales/products/:code"
          element={
            <RoleRoute allow={GM}>
              <ProductDetailPage />
            </RoleRoute>
          }
        />
        <Route
          path="follow-up/:orderId"
          element={
            <RoleRoute allow={GM}>
              <GmFollowUpOrderPage />
            </RoleRoute>
          }
        />
        {/* Every order at Hi-Tech with its real customer, and the delivery once there is one. */}
        <Route
          path="manna-treads"
          element={
            <RoleRoute allow={ACCOUNTANT}>
              <MannaTreadsOrdersPage />
            </RoleRoute>
          }
        />
        <Route
          path="credit-periods"
          element={
            <CreditRoute>
              <CreditPeriodRequestsPage />
            </CreditRoute>
          }
        />
        {/* The temporary credit extension merged into the payment commitment
            ladder (17 Nov 2026); its old address still lands there. */}
        <Route
          path="payment-commitments"
          element={
            <RoleRoute allow={CREDIT_EXTENSIONS}>
              <PaymentCommitmentsPage />
            </RoleRoute>
          }
        />
        <Route path="credit-extensions" element={<Navigate to="/payment-commitments" replace />} />
        <Route
          path="item-requests"
          element={
            <RoleRoute allow={ITEM_REQUESTS}>
              <ItemRequestsPage />
            </RoleRoute>
          }
        />

        {/*
          Its own screen, not a tab in the approvals inbox. 74 locations against
          a handful of proformas means one queue would bury the other.
        */}
        <Route
          path="locations"
          element={
            <TeamRoute screen="locations">
              <LocationVerificationPage />
            </TeamRoute>
          }
        />

        {/*
          A rep's attendance correction is their MANAGER's to decide, not HR's
          — `arQueueFor` encodes that split. HR keeps its own screen, for
          managers' own corrections.
        */}
        <Route
          path="team/regularizations"
          element={
            <TeamRoute screen="regularizations">
              <TeamRegularizationsPage />
            </TeamRoute>
          }
        />

        {/* Sites are verified in Location Checks now — see the note above. */}
        <Route path="approvals" element={<Navigate to="/locations" replace />} />

        <Route
          path="production"
          element={
            <RoleRoute allow={['production_manager']}>
              <ProductionQueuePage />
            </RoleRoute>
          }
        />
        {/*
          Dispatch planning is parked (24 September 2026) — SAP's invoice is
          dispatch for now. The path is kept as a redirect rather than dropped:
          without it, `production/:orderId` below would take "dispatch" for an
          order number and an old bookmark would open an error. To bring the
          page back, render `DispatchPlanningPage` here again (the file is
          untouched) and restore its nav item in AppShell.tsx.
        */}
        <Route path="production/dispatch" element={<Navigate to="/production" replace />} />
        {/* Orders by Date (12 Dec 2026). */}
        <Route
          path="orders-by-date"
          element={
            <RoleRoute allow={['production_manager']}>
              <OrdersByDatePage />
            </RoleRoute>
          }
        />
        {/* Pick lists are not approved any more. Static path, so it outranks `production/:orderId`. */}
        <Route path="production/pick-lists" element={<Navigate to="/production" replace />} />
        <Route
          path="production/:orderId"
          element={
            <RoleRoute allow={['production_manager']}>
              <ProductionOrderPage />
            </RoleRoute>
          }
        />

        {/*
          One stock view, read-only, for everybody who needs one: what SAP has
          and what can be promised.

          There were three. `/production/stock` answered "what should we make
          next" off the minimum-stock pool, `/stock/ledger` was the stock
          manager's fixture-era ledger, and `/stock/replenish` raised and
          received replenishment runs. All three read doctypes that no longer
          exist, and the first two were measuring against minimums that were
          zero on every row. Removed 17 September 2026.
        */}
        <Route path="stock" element={<StockRoute><SalesStockPage /></StockRoute>} />
        {/* The reps' items and stock, for every login (17 Dec 2026). */}
        <Route path="app-stock" element={<SalesStockPage asPhone />} />

        <Route
          path="hr/employees"
          element={
            <RoleRoute allow={HR}>
              <EmployeesPage />
            </RoleRoute>
          }
        />
        <Route
          path="hr/leave"
          element={
            <RoleRoute allow={HR}>
              <LeaveRequestsPage />
            </RoleRoute>
          }
        />
        <Route
          path="hr/calendar"
          element={
            <RoleRoute allow={HR_SHARED}>
              <CalendarPage />
            </RoleRoute>
          }
        />
        <Route
          path="hr/regularizations"
          element={
            <RoleRoute allow={HR}>
              <RegularizationsPage />
            </RoleRoute>
          }
        />
        <Route
          path="hr/odometer"
          element={
            <RoleRoute allow={HR_SHARED}>
              <OdometerVerificationPage />
            </RoleRoute>
          }
        />
        <Route
          path="hr/trips"
          element={
            <RoleRoute allow={HR_SHARED}>
              <TripsPage />
            </RoleRoute>
          }
        />
        <Route
          path="hr/trips/:tripId"
          element={
            <RoleRoute allow={HR_SHARED}>
              <TripDetailPage />
            </RoleRoute>
          }
        />
        <Route
          path="reports/expenses"
          element={
            <RoleRoute allow={HR_SHARED}>
              <MonthlyExpensePage />
            </RoleRoute>
          }
        />
        <Route
          path="reports/summary"
          element={
            <RoleRoute allow={HR_SHARED}>
              <RangeSummaryPage />
            </RoleRoute>
          }
        />

        {/* Stock manager only since 11 October 2026 — nothing is imported
            from the sales side. */}
        <Route
          path="import"
          element={
            <RoleRoute allow={['stock_manager']}>
              <Suspense fallback={<div className="muted">Loading importer…</div>}>
                <ImportPage />
              </Suspense>
            </RoleRoute>
          }
        />

        <Route path="*" element={<Navigate to="/" replace />} />
      </Route>
    </Routes>
  );
}
