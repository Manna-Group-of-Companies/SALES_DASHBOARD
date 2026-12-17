/**
 * Role-aware application shell.
 *
 * The navigation is generated from the signed-in user's role, so a Stock
 * Manager simply has no route to the approval queue and a Production Manager
 * has none to the customer list. Counts on the nav items are live, which is
 * most of what "always be able to see current status without having to ask
 * around" needs.
 */

import { isItemRequestPlant, itemRequestsWaitingOn, listItemRequests } from '@/api/itemRequests';
import { useEffect, useState } from 'react';
import { NavLink, Outlet, useLocation } from 'react-router-dom';
import type { Role } from '@/domain/types';
import { ROLE_LABEL } from '@/domain/types';
import { canOpenAs, type ManagerScreen } from '@/domain/sales';
import { USE_MOCK, MIN_STOCK_POLL_MS } from '@/api/config';
import { useAppDispatch, useAppSelector } from '@/store/hooks';
import {
  selectActiveEmployees,
  selectPendingAcks,
  selectPendingLeave,
  selectUnreadCount,
  selectUser,
  selectVisibleOrders,
} from '@/store/selectors';
import { loadNotifications, togglePanel } from '@/store/slices/notificationsSlice';
import { loadOrders } from '@/store/slices/ordersSlice';
import { refreshMinStock } from '@/store/slices/minStockSlice';
import { loadCatalog } from '@/store/slices/catalogSlice';
import { loadHr } from '@/store/slices/hrSlice';
import { signOut } from '@/store/slices/authSlice';
import { onDbChange } from '@/api/mock/db';
import { Button, Icon, type IconName } from '@/components/ui';
import { initials } from '@/components/common/format';
import { useTheme } from '@/app/theme';
import { useNewBuild } from '@/app/newBuild';
import { NotificationPanel } from '@/features/notifications/NotificationPanel';
import { ToastHost } from '@/features/notifications/ToastHost';
import { useSapSentWatch } from '@/features/notifications/useSapSentWatch';
import { Api } from '@/api/client';
import { COND_AWAITING } from '@/domain/creditCondition';
import logoInk from '@/assets/manna-logo.png';
import logoWhite from '@/assets/manna-logo-white.png';
import './layout.css';

/** Every role there is, for an entry every login has. */
const ALL_ROLES = Object.keys(ROLE_LABEL) as Role[];

interface NavItem {
  to: string;
  label: string;
  icon: IconName;
  roles: Role[];
  /**
   * Sales screens are gated on the team this login manages, not on the role.
   *
   * Saneesh and Renjith run party records only; Pareeth has the order pipeline
   * as well. `screensFor` in `domain/sales.ts` holds that, so the decision
   * lives in one place rather than across half a dozen `roles:` arrays.
   */
  screen?: ManagerScreen;
  /** Live count shown on the right of the item. */
  count?: number;
  urgent?: boolean;
  group: string;
}

export function AppShell() {
  const dispatch = useAppDispatch();
  const location = useLocation();
  /** A deploy since this tab opened: reload on the next screen change (24 Nov 2026). */
  const build = useNewBuild(location.pathname);
  const user = useAppSelector(selectUser);
  const unread = useAppSelector(selectUnreadCount);
  const pendingAcks = useAppSelector(selectPendingAcks);
  const panelOpen = useAppSelector((s) => s.notifications.panelOpen);
  // Orders reaching SAP, for the sales managers and the GM (26 Nov 2026).
  useSapSentWatch(user);

  const myOrders = useAppSelector(selectVisibleOrders);
  const headcount = useAppSelector(selectActiveEmployees).length;
  const pendingLeave = useAppSelector(selectPendingLeave);

  const [navOpen, setNavOpen] = useState(false);
  const [theme, toggleTheme] = useTheme();

  // HR works on an entirely different set of records — loading the product
  // catalogue and the order book for them would be pure waste.
  // Accounts staff read the same records, on a few of HR's pages (11 Nov 2026).
  const isHr = user?.role === 'hr' || user?.role === 'accounts_staff';
  // Nor for the accountant (26 Sep 2026): his screen reads its own orders, and
  // his ERPNext role, Accounts User, cannot read Bin — the stock poll would
  // fail every minute.
  const isAccountant = user?.role === 'accountant';

  // Initial load for whoever just signed in.
  useEffect(() => {
    if (!user) return;
    if (isHr) {
      void dispatch(loadHr());
    } else if (!isAccountant) {
      void dispatch(loadCatalog(user.salesPerson));
      void dispatch(loadOrders(undefined));
      void dispatch(refreshMinStock());
    }
    void dispatch(loadNotifications(user));
  }, [dispatch, user, isHr, isAccountant]);

  // Keep the shared stock ledger fresh so one rep's booking shows up on
  // another rep's screen (1.2). In mock mode the storage event makes this
  // near-instant across tabs; the poll is the backstop.
  useEffect(() => {
    if (!user) return;
    const id = setInterval(() => {
      if (isHr) void dispatch(loadHr());
      else if (!isAccountant) void dispatch(refreshMinStock());
      void dispatch(loadNotifications(user));
    }, MIN_STOCK_POLL_MS);
    return () => clearInterval(id);
  }, [dispatch, user, isHr, isAccountant]);

  // Mock mode only: react immediately when another tab writes to the shared DB.
  useEffect(() => {
    if (!USE_MOCK || !user) return;
    return onDbChange(() => {
      if (isHr) {
        void dispatch(loadHr());
      } else if (!isAccountant) {
        void dispatch(refreshMinStock());
        void dispatch(loadOrders(undefined));
      }
      void dispatch(loadNotifications(user));
    });
  }, [dispatch, user, isHr, isAccountant]);

  useEffect(() => {
    setNavOpen(false);
  }, [location.pathname]);

  /*
   * How many reps have answered a condition and are waiting on the GM — the
   * badge on Follow-up, which is how an answer typed on a phone "arrives".
   * Re-read on every page change: the GM closing one should clear it without
   * a reload, and one small list is cheap.
   */
  const [repAnswers, setRepAnswers] = useState(0);
  useEffect(() => {
    if (user?.role !== 'general_manager') return;
    let live = true;
    Api.sales
      .listCreditConditions()
      .then((rows) => live && setRepAnswers(rows.filter((c) => c.status === COND_AWAITING).length))
      .catch(() => {});
    return () => {
      live = false;
    };
  }, [user?.role, location.pathname]);

  /*
   * Item requests waiting on this login - for the accounts staff, the ones a
   * manager has just approved (17 Nov 2026). The bell has no store on the
   * live site, so the menu count is the notification: read on every page
   * change and every minute, so an approval shows without a reload.
   */
  const [waitingRequests, setWaitingRequests] = useState(0);
  const role = user?.role;
  const readsRequests =
    role === 'accounts_staff' || role === 'sales_manager' || role === 'general_manager' || isItemRequestPlant(user);
  useEffect(() => {
    if (!readsRequests) return;
    let live = true;
    const read = () =>
      listItemRequests()
        .then((rows) => live && setWaitingRequests(itemRequestsWaitingOn(role, rows)))
        .catch(() => {});
    read();
    const t = window.setInterval(read, 60_000);
    return () => {
      live = false;
      window.clearInterval(t);
    };
  }, [role, readsRequests, location.pathname]);

  if (!user) return null;

  const items: NavItem[] = [
    // No sales-side dashboard: every role opens on the screen it works in, so
    // "/" only ever redirects. HR keeps its people overview.
    { to: '/', label: 'HR Dashboard', icon: 'grid', roles: ['hr'], group: 'Overview' },

    // The GM's two screens — see `screensForUser`. What waits on their
    // decision, and what their decisions set in motion (25 Sep 2026).
    { to: '/gm', label: 'Escalated to You', icon: 'inbox', roles: ['general_manager'], group: 'Overview' },
    { to: '/follow-up', label: 'Follow-up', icon: 'listChecks', roles: ['general_manager'], count: repAnswers, urgent: repAnswers > 0, group: 'Overview' },
    // The GM approves item requests of reps with no team, and may any.
    { to: '/item-requests', label: 'Item Requests', icon: 'inbox', roles: ['general_manager'], count: waitingRequests, urgent: waitingRequests > 0, group: 'Overview' },
    // 31-40 days come to the GM; the GM decides for reps with no team (16 Nov 2026).
    { to: '/credit-periods', label: 'Credit Periods', icon: 'clock', roles: ['general_manager'], group: 'Overview' },
    // The 10-day payment commitments and their history (17 Nov 2026).
    { to: '/payment-commitments', label: 'Payment Commitments', icon: 'rupee', roles: ['general_manager'], group: 'Overview' },
    // Every team's targets, read-only (5 Nov 2026).
    { to: '/targets', label: 'Team Targets', icon: 'chart', roles: ['general_manager'], group: 'Overview' },
    // Which products sell most (5 Nov 2026).
    { to: '/product-sales', label: 'Product Sales', icon: 'package', roles: ['general_manager'], group: 'Overview' },
    // The MD's one screen (25 Sep 2026): quality-wise rates for Hi-Tech Pretreads.
    { to: '/rates', label: 'Rates & Dealer Prices', icon: 'rupee', roles: ['managing_director'], group: 'Overview' },
    // The accountant's one screen: every order at Hi-Tech with its real customer (8 Oct 2026).
    { to: '/manna-treads', label: 'Orders at Hi-Tech', icon: 'file', roles: ['accountant'], group: 'Accounts' },
    { to: '/customers', label: 'Customers', icon: 'users', roles: ['sales_manager'], screen: 'customers', group: 'Sales' },
    // Team Analysis is hidden until SAP's sales history is wired in — see the
    // note on its route in routes.tsx.
    { to: '/leads', label: 'Leads', icon: 'userPlus', roles: ['sales_manager'], screen: 'leads', group: 'Sales' },
    { to: '/orders', label: 'Team Orders', icon: 'clipboard', roles: ['sales_manager'], screen: 'orders', count: myOrders.length, group: 'Sales' },
    // What reps picked, view only.
    { to: '/pick-lists', label: 'Pick Lists', icon: 'listChecks', roles: ['sales_manager'], screen: 'orders', group: 'Sales' },
    // The manager approves a new product before the accountant makes it (12 Nov 2026).
    { to: '/item-requests', label: 'Item Requests', icon: 'inbox', roles: ['sales_manager'], count: waitingRequests, urgent: waitingRequests > 0, group: 'Sales' },
    // A customer's new payment term: up to 30 days the manager decides and pushes it to SAP (16 Nov 2026).
    { to: '/credit-periods', label: 'Credit Periods', icon: 'clock', roles: ['sales_manager'], screen: 'credit', group: 'Sales' },
    // The 10-day payment commitments given on the team's orders (17 Nov 2026).
    { to: '/payment-commitments', label: 'Payment Commitments', icon: 'rupee', roles: ['sales_manager'], group: 'Sales' },
    { to: '/locations', label: 'Location Checks', icon: 'pin', roles: ['sales_manager'], screen: 'locations', group: 'Sales' },
    { to: '/team/regularizations', label: 'Attendance Corrections', icon: 'clock', roles: ['sales_manager'], screen: 'regularizations', group: 'Sales' },
    // Monthly targets against SAP invoices, every team (3 Nov 2026).
    { to: '/targets', label: 'Team Targets', icon: 'chart', roles: ['sales_manager'], screen: 'targets', group: 'Sales' },
    // Approvals and Combined Orders were here until 11 October 2026 — see the
    // note on `ManagerScreen`. Sites are verified in Location Checks; the
    // week rollup is gone.

    { to: '/production', label: 'Production Queue', icon: 'factory', roles: ['production_manager'], group: 'Production' },
    // Every order of a chosen day, with an Excel sheet (12 Dec 2026).
    { to: '/orders-by-date', label: 'Orders by Date', icon: 'calendar', roles: ['production_manager'], group: 'Production' },
    // The plant's part of an item request: Share to Plant (17 Dec 2026).
    ...(isItemRequestPlant(user)
      ? [{ to: '/item-requests', label: 'Item Requests', icon: 'inbox', roles: ['production_manager'], count: waitingRequests, urgent: waitingRequests > 0, group: 'Production' } as NavItem]
      : []),
    // The floor's display (Plant Screen, 3 Dec 2026) was hidden on 12 Dec 2026
    // at the user's request; /plant now opens the Production Queue.
    // Dispatch Planning was here. Parked on 24 September 2026 on instruction —
    // SAP's invoice is dispatch for now. The page is kept; see routes.tsx.

    /*
      One stock screen now, reached two ways. There were four entries —
      production's Minimum Stock, sales' Minimum Stock, the stock manager's
      Ledger and their Replenishment — and all but this one read the
      minimum-stock doctypes, removed 17 September 2026. The Ledger's urgent
      count came from `selectLowStockItems`, which measured every item against
      a minimum that was zero on all 129 rows, so it could never have fired.

      Two entries because the gates differ and cannot be expressed in one.
      Sales-side access is by managed team (`screen`), which is what keeps a
      manager running party records only out of the order pipeline. The other
      two roles have no managed team at all, so they are gated on the role —
      and without that a stock manager would be locked out of the only stock
      page left in the app. Exactly one of the two shows for any login.
    */
    { to: '/stock', label: 'Stock', icon: 'package', roles: ['sales_manager'], screen: 'stock', group: 'Sales' },
    { to: '/stock', label: 'Stock', icon: 'package', roles: ['production_manager', 'stock_manager'], group: 'Stock' },
    // What the reps' app shows, for every login (17 Dec 2026, the user's request).
    { to: '/app-stock', label: 'App Stock', icon: 'package', roles: ALL_ROLES, group: 'Stock' },

    { to: '/hr/employees', label: 'Employees', icon: 'user', roles: ['hr'], count: headcount, group: 'People' },
    { to: '/hr/leave', label: 'Leave Requests', icon: 'calendarMinus', roles: ['hr'], count: pendingLeave.length, urgent: pendingLeave.length > 0, group: 'People' },
    { to: '/hr/regularizations', label: 'Regularizations', icon: 'clock', roles: ['hr'], group: 'People' },
    // Accounts staff have these three, the two reports and the item requests
    // (11 Nov 2026).
    { to: '/hr/calendar', label: 'Monthly Calendar', icon: 'calendar', roles: ['hr', 'accounts_staff'], group: 'People' },
    { to: '/hr/odometer', label: 'Odometer Check', icon: 'gauge', roles: ['hr', 'accounts_staff'], group: 'People' },
    { to: '/hr/trips', label: 'Trips & Routes', icon: 'map', roles: ['hr', 'accounts_staff'], group: 'People' },
    // What the reps asked for, read-only; the accountant answers (10 Nov 2026).
    { to: '/item-requests', label: 'Item Requests', icon: 'inbox', roles: ['hr', 'accounts_staff'], count: role === 'accounts_staff' ? waitingRequests : undefined, urgent: role === 'accounts_staff' && waitingRequests > 0, group: 'People' },

    { to: '/reports/expenses', label: 'Monthly Expenses', icon: 'receipt', roles: ['hr', 'accounts_staff'], group: 'Reports' },
    { to: '/reports/summary', label: 'Range Summary', icon: 'chart', roles: ['hr', 'accounts_staff'], group: 'Reports' },

    // Stock manager only since 11 October 2026 — nothing is imported from the
    // sales manager's side, so the entry was an invitation to break things.
    { to: '/import', label: 'Data Import', icon: 'upload', roles: ['stock_manager'], group: 'Admin' },
  ];

  /*
   * Two gates, deliberately.
   *
   * `roles` is what the login mainly is. `screen` is what this particular
   * manager's team is asked to work — Saneesh and Renjith get party records
   * only. A user who manages a team reaches those screens whatever their role
   * says: Renjith is flagged a production manager AND runs the UAE sales team,
   * and without this he would have no route to his own reps.
   */
  const visible = items.filter((i) => {
    // `canOpenAs` is role-aware as well as team-aware: it gives the GM no team
    // screen at all, so the GM's sidebar is the escalation queue alone.
    if (i.screen) return canOpenAs(user.role, user.managedTeam, i.screen);
    return i.roles.includes(user.role);
  });
  const groups = [...new Set(visible.map((i) => i.group))];

  // Matched against the visible items, not all of them: "/" is the Dashboard
  // for most roles and the HR Dashboard for HR. A page under a nav item — the
  // GM's review of one order — takes its parent's name rather than "Sales".
  //
  // The longest matching prefix wins, so `/production/pick-lists` is Pick
  // Lists and `/production/SO-123` is still the Production Queue.
  const current =
    visible.find((i) => i.to === location.pathname) ??
    visible
      .filter((i) => i.to !== '/' && location.pathname.startsWith(`${i.to}/`))
      .sort((a, b) => b.to.length - a.to.length)[0];
  const title = current?.label ?? 'Sales';

  return (
    <div className="shell">
      <nav className={`sidebar ${navOpen ? 'is-open' : ''}`}>
        <div className="sidebar__brand">
          <img className="sidebar__logo-img" src={logoWhite} alt="Manna Group" />
          <div className="sidebar__sub">Sales Dashboard</div>
        </div>

        <div className="sidebar__nav">
          {groups.map((group) => (
            <div key={group}>
              <div className="sidebar__group">{group}</div>
              {visible
                .filter((i) => i.group === group)
                .map((item) => (
                  <NavLink
                    key={`${item.to}-${item.label}`}
                    to={item.to}
                    end={item.to === '/'}
                    // One item lit, the one `current` picked — not every
                    // prefix (`/production` under `/production/pick-lists`).
                    className={() => `navlink ${current?.to === item.to ? 'is-active' : ''}`}
                  >
                    <Icon name={item.icon} className="navlink__icon" />
                    <span className="navlink__label grow">{item.label}</span>
                    {item.count != null && item.count > 0 && (
                      <span className={`navlink__badge ${item.urgent ? '' : 'navlink__badge--muted'}`}>
                        {item.count}
                      </span>
                    )}
                  </NavLink>
                ))}
            </div>
          ))}
        </div>

        <div className="sidebar__footer">
          <div className="user-chip" aria-live="polite">
            <div className="avatar">{initials(user.name)}</div>
            <div className="grow" style={{ minWidth: 0 }}>
              <div className="user-chip__name">{user.name}</div>
              <div className="user-chip__role">{ROLE_LABEL[user.role]}</div>
            </div>
            <Button
              size="sm"
              variant="ghost"
              iconOnly
              className="user-chip__out"
              onClick={() => dispatch(signOut())}
              aria-label="Sign out"
              title="Sign out"
            >
              <Icon name="logout" />
            </Button>
          </div>
        </div>
      </nav>

      <div className="main">
        <header className="header">
          {/* Shown only under 860px, where the sidebar collapses off-canvas. */}
          <Button
            variant="ghost"
            size="sm"
            iconOnly
            className="nav-toggle"
            onClick={() => setNavOpen((v) => !v)}
            aria-label="Toggle navigation"
          >
            <Icon name="menu" size={18} />
          </Button>
          <div className="header__lead grow">
            {/* The sidebar carries the logo; these stand in when it collapses. */}
            <img className="header__logo header__logo--ink" src={logoInk} alt="Manna Group" />
            <img className="header__logo header__logo--white" src={logoWhite} alt="" />
            <div className="header__title">{title}</div>
            {/* An "N orders freeze within 24 hours" line stood here until
                11 Oct 2026. The 1 pm cutoff it counted down to is gone:
                approval alone ends editing. */}
          </div>

          {/* The header's "Sync with SAP" button (SyncAllButton) was removed on
              13 Nov 2026 at the user's request: SAP is meant to be followed by
              the watchers, not by a press. An approved order still raises the
              order flag by itself (decideOrder). */}

          <button
            className="bell"
            onClick={toggleTheme}
            aria-label={theme === 'dark' ? 'Switch to light theme' : 'Switch to dark theme'}
            title={theme === 'dark' ? 'Light theme' : 'Dark theme'}
          >
            <Icon name={theme === 'dark' ? 'sun' : 'moon'} size={17} />
          </button>

          <button
            className={`bell ${pendingAcks.length ? 'bell--urgent' : ''} ${panelOpen ? 'is-active' : ''}`}
            onClick={() => dispatch(togglePanel())}
            aria-label={`Notifications${unread ? `, ${unread} unread` : ''}`}
            title="Notifications"
          >
            <Icon name="bell" size={17} />
            {unread > 0 && <span className="bell__count">{unread > 99 ? '99+' : unread}</span>}
          </button>
        </header>

        {/*
          Unacknowledged post-approval changes are not merely listed — they take
          over the top of the Production Manager's screen until acknowledged (3.3).
        */}
        {user.role === 'production_manager' && pendingAcks.length > 0 && (
          <div className="ack-banner">
            <Icon name="alert" className="ack-banner__icon" />
            <span className="ack-banner__text grow">
              {pendingAcks.length} post-approval order change{pendingAcks.length === 1 ? '' : 's'}{' '}
              awaiting acknowledgement
            </span>
            <Button size="sm" variant="danger" onClick={() => dispatch(togglePanel(true))}>
              Review
            </Button>
          </div>
        )}

        <main className="content">
          {build.stale && (
            <div className="newbuild" role="status">
              <span>A new version of the dashboard is ready.</span>
              <button type="button" className="btn btn--sm btn--primary" onClick={build.reload}>
                Reload
              </button>
            </div>
          )}
          <Outlet />
        </main>
      </div>

      {panelOpen && <NotificationPanel />}
      <ToastHost />
    </div>
  );
}
